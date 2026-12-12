# Scriptorium's provider for OpenAI's Codex CLI, `codex` (Scriptorium's docs/PLUGINS.md, A provider): starts a run with
# `codex exec --json`, reads its JSON log, and reads the plan's usage from `codex app-server` (probe.ps1). Checked
# against codex-cli 0.177.3 on Windows with a ChatGPT Plus plan (README.md, Proven and not). Runs in Windows PowerShell
# 5.1 and in PowerShell 7. Only definitions; the last statement is the hooks. Checked by plugin.test.ps1.
#
# The log, one JSON object on each line:
#   {"type":"thread.started","thread_id":"01a2..."}                      the session; a resume prints the same id
#   {"type":"turn.started"}
#   {"type":"item.started"|"item.completed","item":{"id":"item_1","type":"command_execution","command":"...",
#       "aggregated_output":"...","exit_code":0,"status":"completed"|"failed"}}
#   {"type":"item.completed","item":{"type":"agent_message","text":"...","phase":"commentary"|"final_answer"}}
#   {"type":"item.completed","item":{"type":"error","message":"..."}}  a warning: the run goes on
#   {"type":"turn.completed","usage":{"input_tokens":1,"cached_input_tokens":1,"output_tokens":1,...}}
#   {"type":"error","message":"..."} then {"type":"turn.failed","error":{"message":"..."}}
# The log holds no usage windows and no cost.

# The item types that are a tool call of the run.
$ToolItems = 'command_execution|file_change|mcp_tool_call|web_search'

# The path of the codex program to start: an .exe, never the npm shims (`codex.ps1` would open in an editor, and
# `codex.cmd` passes the prompt through cmd, which reads `&` and `|` in it). On Windows with only npm's install, the
# native program inside its package.
function Get-CodexPath {
    $apps = @(Get-Command codex -CommandType Application -All -ErrorAction SilentlyContinue)
    if (-not $apps) {
        throw 'codex is not on the PATH'
    }
    $native = $apps | Where-Object { $_.Extension -eq '.exe' -or -not $_.Extension -and [IO.Path]::DirectorySeparatorChar -eq '/' } | Select-Object -First 1
    if ($native) {
        return $native.Source
    }
    $package = Join-Path (Split-Path $apps[0].Source) 'node_modules/@openai/codex'
    $exe = Get-ChildItem $package -Recurse -Filter 'codex.exe' -File -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($exe) {
        return $exe.FullName
    }
    return $apps[0].Source
}

# The folder of a login: $login, else CODEX_HOME, else ~/.codex.
function Get-LoginDir([string] $login) {
    if ($login) {
        return $login
    }
    if ($env:CODEX_HOME) {
        return $env:CODEX_HOME
    }
    return Join-Path $HOME '.codex'
}

# The variable that names a login for the codex processes: its folder. The command-line login keeps the PC's own
# CODEX_HOME, if it has one.
function Get-LoginEnv([string] $login) {
    return $(if ($login) { @{ CODEX_HOME = $login } } else { @{} })
}

# Runs $block with these environment variables (one with no value is taken away) and puts them back after it.
function Invoke-WithEnv([hashtable] $variables, [scriptblock] $block) {
    $previous = @{}
    foreach ($name in @($variables.Keys)) {
        $previous[$name] = [Environment]::GetEnvironmentVariable($name)
        [Environment]::SetEnvironmentVariable($name, $(if ($null -ne $variables[$name]) { [string]$variables[$name] }))
    }
    try {
        return (& $block)
    } finally {
        foreach ($name in $previous.Keys) {
            [Environment]::SetEnvironmentVariable($name, $previous[$name])
        }
    }
}

# The SHA-256 of a text, in lowercase hex.
function Get-TextHash([string] $text) {
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
        return -join ($sha.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($text)) | ForEach-Object { $_.ToString('x2') })
    } finally {
        $sha.Dispose()
    }
}

# The claims of a JWT (the payload, not checked: the login's own file), $null for a text that is none.
function Read-TokenClaims([string] $token) {
    $parts = $token -split '\.'
    if ($parts.Count -lt 2) {
        return $null
    }
    $payload = $parts[1].Replace('-', '+').Replace('_', '/')
    $payload += '=' * ((4 - $payload.Length % 4) % 4)
    try {
        return [System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String($payload)) | ConvertFrom-Json
    } catch {
        return $null
    }
}

# A login as its auth.json holds it: @{ SignedIn; Email; Plan; PlanSize; Stamp }, with no process started.
# shortcut: plan sizes are against Plus, from OpenAI's own "Pro has 6x Plus's limits"; set others when a plan is seen.
function Read-Login([string] $dir) {
    $file = Join-Path $dir 'auth.json'
    $auth = $null
    if (Test-Path $file) {
        try {
            $auth = Get-Content $file -Raw -Encoding UTF8 | ConvertFrom-Json
        } catch {
        }
    }
    if (-not $auth -or -not ($auth.tokens.refresh_token -or $auth.OPENAI_API_KEY)) {
        return @{ SignedIn = $false; Email = ''; Plan = ''; PlanSize = 1.0; Stamp = '' }
    }
    $claims = Read-TokenClaims ([string]$auth.tokens.id_token)
    $email = [string]$(if ($claims) { $claims.email })
    $plan = [string]$(if ($claims) { $claims.'https://api.openai.com/auth'.chatgpt_plan_type })
    if (-not $plan -and $auth.OPENAI_API_KEY) {
        $plan = 'api key'
    }
    return @{
        SignedIn = $true; Email = $email
        Plan = $(if ($plan) { $plan.Substring(0, 1).ToUpperInvariant() + $plan.Substring(1) } else { '' })
        PlanSize = $(if ($plan -eq 'pro') { 6.0 } else { 1.0 })
        # The account, not the tokens: they change with each refresh.
        Stamp = Get-TextHash "$email|$($auth.tokens.account_id)|$([bool]$auth.OPENAI_API_KEY)"
    }
}

# Each line of a log that is an event, as an object; a line that is no JSON is left out.
function Read-Events([string] $text) {
    foreach ($line in $text -split "`n") {
        if ($line -match '^\s*\{"type"') {
            try {
                $line | ConvertFrom-Json
            } catch {
            }
        }
    }
}

# The last end of a turn in a log's text (turn.completed or turn.failed), $null without one.
function Read-Result([string] $text) {
    $line = ($text -split "`n") | Where-Object { $_ -match '^\s*\{"type":"turn\.(completed|failed)"' } | Select-Object -Last 1
    if (-not $line) {
        return $null
    }
    try {
        return $line | ConvertFrom-Json
    } catch {
        return $null
    }
}

# Whether the run did work: a turn that ended, or an item that is no warning. A run refused at its first request has
# none.
function Test-Worked($events) {
    return [bool](@($events | Where-Object {
                $_.type -eq 'turn.completed' -or ($_.type -eq 'item.completed' -and $_.item.type -ne 'error') }).Count)
}

# The words of a run's end: the error of a failed turn, else the last message of the run.
function Get-ResultText($result, $events) {
    if ($result.type -eq 'turn.failed') {
        return [string]$result.error.message
    }
    $message = @($events | Where-Object { $_.type -eq 'item.completed' -and $_.item.type -eq 'agent_message' }) | Select-Object -Last 1
    return [string]$(if ($message) { $message.item.text })
}

# Why a run that ended with an error is not its ticket's failure (the base's kinds, Scriptorium's limits.ps1): 'login',
# 'model' (the plan cannot use the model), 'limit' (the plan's usage limit) or 'start' (no work, for a cause the text
# does not name). '' for the run's own failure or no error.
# Seen with 0.177.3: "The 'gpt-nope-9' model is not supported when using Codex with a ChatGPT account." The limit's
# and the login's wordings are from the codex program's own strings ("You've hit your usage limit. ...", "Usage limit
# reached", "Not logged in"), not seen in a run yet.
function Get-Refusal($result, [bool] $worked) {
    if (-not $result -or $result.type -ne 'turn.failed') {
        return ''
    }
    $text = [string]$result.error.message
    if ($text -match 'Not logged in|401 Unauthorized|refresh token|sign in again') {
        return 'login'
    }
    if ($text -match 'model is not supported|model .*does not exist|unknown model') {
        return 'model'
    }
    if ($text -match 'usage limit|out of credits') {
        return 'limit'
    }
    return $(if ($worked) { '' } else { 'start' })
}

# What a run does at one line of its log: the tool it starts. $null for a line that is no step. A command is shown
# without the shell that wraps it (`"...powershell.exe" -Command 'git status'`).
function Get-StepText([string] $line) {
    if ($line -notmatch '^\s*\{"type":"item\.started"') {
        return $null
    }
    try {
        $item = ($line | ConvertFrom-Json).item
    } catch {
        return $null
    }
    switch ([string]$item.type) {
        'command_execution' {
            $command = [string]$item.command
            $inner = [regex]::Match($command, '^"?[^"]*(?:powershell|pwsh|bash|sh|cmd)(?:\.exe)?"? (?:-NoProfile )?(?:-Command|-lc|-c|/c) (.*)$')
            if ($inner.Success) {
                $command = $inner.Groups[1].Value.Trim("'", '"')
            }
            return "command: $command"
        }
        'file_change' {
            return 'edit: ' + (@($item.changes | ForEach-Object { $_.path }) -join ', ')
        }
        'mcp_tool_call' {
            return "$($item.server): $($item.tool)"
        }
        'web_search' {
            return "web search: $($item.query)"
        }
    }
    return $null
}

# The numbers of one run log for the history. The log has one usage for each turn, not for each request, so the
# context's size is not in it.
function Get-RunNumbers($events) {
    $tools = @($events | Where-Object { $_.type -eq 'item.completed' -and $_.item.type -match "^($ToolItems)$" })
    $read = 0
    foreach ($turn in @($events | Where-Object { $_.type -eq 'turn.completed' })) {
        $read += [long]$turn.usage.cached_input_tokens
    }
    return [ordered]@{
        toolCalls = $tools.Count
        commands = @($tools | Where-Object { $_.item.type -eq 'command_execution' }).Count
        read = $read
    }
}

# The name of a usage window by its length: the 5 hours and the week of models.json, else its minutes. A limit other
# than Codex's own (`rateLimitsByLimitId`) is named with its id before it.
function Get-WindowName([string] $limitId, [long] $minutes) {
    $name = switch ($minutes) { 300 { 'five_hour' } 10080 { 'week' } default { "${minutes}m" } }
    return $(if ($limitId -and $limitId -ne 'codex') { "$limitId-$name" } else { $name })
}

# probe.ps1's answer to the rate limits (its `result`, or its `error` for a login that cannot read them), $null with
# none.
function Read-ProbeAnswer([string] $text) {
    $line = ($text -split "`n") | Where-Object { $_ -notmatch '^\s*\{"method"' -and $_ -match '"id":2[,}]' } | Select-Object -Last 1
    if (-not $line) {
        return $null
    }
    try {
        return $line | ConvertFrom-Json
    } catch {
        return $null
    }
}

# A usage reading from probe.ps1's answers, as the base reads it. $null with no rate limits in them. A window at its
# limit is the refused one.
function Read-UsageText([string] $text) {
    $answer = (Read-ProbeAnswer $text).result
    if (-not $answer) {
        return $null
    }
    $read = @{ Windows = @{}; Refused = ''; RefusedResetsAt = 0 }
    $limits = @($answer.rateLimitsByLimitId.PSObject.Properties | ForEach-Object { $_.Value })
    if (-not $limits) {
        $limits = @($answer.rateLimits)
    }
    foreach ($limit in $limits | Where-Object { $_ }) {
        foreach ($window in @($limit.primary, $limit.secondary) | Where-Object { $_ -and $_.windowDurationMins }) {
            $name = Get-WindowName ([string]$limit.limitId) ([long]$window.windowDurationMins)
            $used = [double]$window.usedPercent / 100
            $resetsAt = [long]$window.resetsAt
            $read.Windows[$name] = @{ Used = $used; ResetsAt = $resetsAt }
            if ($used -ge 1 -and (-not $read.Refused -or $resetsAt -gt $read.RefusedResetsAt)) {
                $read.Refused = $name
                $read.RefusedResetsAt = $resetsAt
            }
        }
    }
    return $read
}

# The command of a run: @{ FilePath; Arguments; Env }.
# - Codex's own sandbox (workspace-write) with approval on request, and Codex's own reviewer answering each request
#   (`approvals_reviewer=auto_review`, what `--approve-for-me` sets). With nobody to answer and no reviewer, every
#   request to leave the sandbox failed.
# - The checkout's `.git` writable inside the sandbox (Codex keeps it read-only), so the run's local git commands need
#   no request; and the folders of `Run.AddDirs`, where a job in another repo writes its progress. Seen: no stored
#   credential reaches the sandbox (git over https: SEC_E_NO_CREDENTIALS; gh: "the token is invalid"), so `gh` and
#   `git push` and `fetch` run outside it, by a request that the reviewer answers (PLAYBOOK.md, The sandbox). The
#   sandbox's network stays off: nothing in it could use it.
# - The settings as `-c`, not as flags: `codex exec resume` has no --sandbox, --add-dir or --approve-for-me. Paths as
#   TOML's literal strings, so an argument holds no double quote for Windows to split.
# - `Run.Login` is the run's CODEX_HOME: its own auth.json and config.toml.
# shortcut: `Run.Commands` are not handed over as Codex rules (they live in the login's own `rules` folder, which the
#   owner's interactive Codex reads too): the reviewer allows them. Write a rules file of the run when the reviewer's
#   requests cost too much.
# shortcut: the plugins' MCP servers are not handed over (each would be `-c mcp_servers.<name>.*`). Add them when an
#   environment plugin gives a server.
function Get-RunCommand($ctx) {
    $run = $ctx.Run
    if ($run.McpServers -and $run.McpServers.Count) {
        & $ctx.Log "Codex gets no MCP servers from the plugins yet: $(@($run.McpServers.Keys) -join ', ')"
    }
    $roots = @(@(Join-Path ([string]$run.Dir) '.git') + @($run.AddDirs | Where-Object { $_ }) | ForEach-Object { "'$(([string]$_).Replace('\', '/'))'" })
    $options = @('--json', '-m', $run.Model, '-c', 'approval_policy=on-request', '-c', 'approvals_reviewer=auto_review',
        '-c', 'sandbox_mode=workspace-write', '-c', "`"sandbox_workspace_write.writable_roots=[$($roots -join ',')]`"")
    if ($run.Effort) {
        $options += @('-c', "model_reasoning_effort=$($run.Effort)")
    }
    if ($run.CompactAt) {
        $options += @('-c', "model_auto_compact_token_limit=$([long]$run.CompactAt)")
    }
    $prompt = "`"$($run.Prompt)`""
    $arguments = if ($run.Session) { @('exec', 'resume') + $options + @($run.Session, $prompt) } else { @('exec') + $options + @($prompt) }
    return @{ FilePath = (Get-CodexPath); Arguments = $arguments; Env = (Get-LoginEnv ([string]$run.Login)) }
}

@{
    GetCommand = {
        param($ctx)
        return Get-RunCommand $ctx
    }
    # The login of a folder ('' for the command-line login), from its auth.json: no process is started.
    GetLogin = {
        param($ctx)
        return Read-Login (Get-LoginDir ([string]$ctx.Login))
    }
    # `codex login` for the folder. It starts a server on localhost for the sign-in's answer, opens the browser and
    # prints the link; the page's PC is the one whose browser must open it.
    SignIn = {
        param($ctx)
        return @{ Command = 'codex login'; Env = (Get-LoginEnv ([string]$ctx.Login)) }
    }
    ReadSignIn = {
        param($ctx)
        $last = @([string]$ctx.Text -split "`n" | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        return @{ Url = [regex]::Match([string]$ctx.Text, 'https://auth\.openai\.com/oauth/authorize\S*').Value; Message = $(if ($last) { $last[-1] } else { '' }) }
    }
    # Only a folder of its own: the command-line login is the owner's.
    SignOut = {
        param($ctx)
        if ($ctx.Login) {
            $codex = Get-CodexPath
            Invoke-WithEnv (Get-LoginEnv ([string]$ctx.Login)) { & $codex logout | Out-Null }
        }
    }
    # probe.ps1: the plan's rate limits from `codex app-server`, with no model request, so it costs no usage. The base
    # runs it, with a time limit.
    GetProbe = {
        param($ctx)
        $shell = (Get-Process -Id $PID).Path
        $probe = Join-Path $PSScriptRoot 'probe.ps1'
        return @{
            FilePath = $shell; Env = (Get-LoginEnv ([string]$ctx.Login))
            Arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', "`"$probe`"", '-Codex', "`"$(Get-CodexPath)`"")
        }
    }
    ReadProbe = {
        param($ctx)
        $text = [string]$ctx.Text
        $usage = Read-UsageText $text
        $words = [string](Read-ProbeAnswer $text).error.message
        return @{
            Usage = $usage; Answered = [bool](Read-ProbeAnswer $text)
            Kind = $(if ($words -match 'authentication required') { 'login' } elseif ($usage -and $usage.Refused) { 'limit' } else { '' })
            Text = $words
        }
    }
    # The end of a run from its log: the session to resume, the result (its error, its refusal) and the run's numbers
    # for the history. A ChatGPT plan counts no cost in money, so the run has no Cost.
    ReadRun = {
        param($ctx)
        $text = [string]$ctx.Text
        $events = @(Read-Events $text)
        $result = Read-Result $text
        $run = @{
            Session = [regex]::Match($text, '"type":"thread\.started","thread_id":"([^"]+)"').Groups[1].Value
            Ended = [bool]$result; Error = $false; Kind = ''; Window = ''; Capped = $false; Text = ''
            Worked = Test-Worked $events; Numbers = $null
        }
        try {
            $run.Numbers = Get-RunNumbers $events
        } catch {
            & $ctx.Log "run numbers error: $_"
        }
        if ($result) {
            $run.Error = $result.type -eq 'turn.failed'
            $run.Text = Get-ResultText $result $events
            $run.Kind = Get-Refusal $result $run.Worked
        }
        return $run
    }
    ReadStep = {
        param($ctx)
        return Get-StepText ([string]$ctx.Line)
    }
    ReadEnd = {
        param($ctx)
        $text = [string]$ctx.Text
        $result = Read-Result $text
        if (-not $result) {
            return $null
        }
        return @{ Error = ($result.type -eq 'turn.failed'); Detail = ''; Text = (Get-ResultText $result @(Read-Events $text)) }
    }
}
