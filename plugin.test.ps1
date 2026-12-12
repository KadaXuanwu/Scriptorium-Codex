# Checks plugin.ps1 with logs in the shape of codex-cli 0.177.3's own (shortened real lines): no Codex, no network.
#   powershell -NoProfile -ExecutionPolicy Bypass -File plugin.test.ps1 (prints ok or throws).
$ErrorActionPreference = 'Stop'

function Assert-Equal($actual, $expected, [string] $what) {
    if ("$actual" -ne "$expected") {
        throw "${what}: expected '$expected', got '$actual'"
    }
}

# Loaded as the base loads a plugin (Scriptorium's docs/PLUGINS.md): in a module of its own.
$module = New-Module -ArgumentList (Join-Path $PSScriptRoot 'plugin.ps1') -ScriptBlock {
    param($file)
    $Hooks = . $file
    Export-ModuleMember -Variable Hooks
}
$hooks = & $module { $Hooks }

$said = New-Object System.Collections.ArrayList
$root = Join-Path ([IO.Path]::GetTempPath()) "scriptorium-codex-test-$PID"
$queue = Join-Path $root 'queue'
New-Item -ItemType Directory -Force $queue | Out-Null
function New-Context($fields = @{}) {
    $ctx = @{ Api = 1; Project = $root; Copy = $root; Worker = 1; QueueDir = $queue; Settings = @{}
        Report = { param($text) [void]$said.Add($text) }; Log = { param($text) [void]$said.Add($text) } }
    foreach ($key in $fields.Keys) {
        $ctx[$key] = $fields[$key]
    }
    return $ctx
}

try {
    # The manifest and the model list.
    $manifest = Get-Content (Join-Path $PSScriptRoot 'plugin.json') -Raw | ConvertFrom-Json
    Assert-Equal "$($manifest.name) $($manifest.api) $($manifest.provider) $($manifest.skills) $($manifest.requires)" 'codex 1 True .agents/skills codex' 'the manifest'
    foreach ($picture in @($manifest.card, $manifest.icon)) {
        Assert-Equal (Test-Path (Join-Path $PSScriptRoot $picture) -PathType Leaf) $true "the picture $picture"
    }
    $models = Get-Content (Join-Path $PSScriptRoot 'models.json') -Raw | ConvertFrom-Json
    Assert-Equal (@('low', 'medium', 'high', 'design') | Where-Object { -not $models.complexities.$_ }).Count 0 'the base''s four complexities'
    $picks = @($models.complexities.PSObject.Properties | ForEach-Object { $_.Value.models })
    Assert-Equal @($picks | Where-Object { $model, $effort = $_ -split '@'; -not $models.models.$model -or @($models.efforts) -cnotcontains $effort }).Count 0 'every pick is a listed model and effort'
    # The windows by the names that Get-WindowName gives the probe's 300 and 10080 minutes.
    Assert-Equal "$(@($models.windows.PSObject.Properties | ForEach-Object { "$($_.Name)=$($_.Value.seconds)" }) -join ' ')" 'five_hour=18000 week=604800' 'the 5 hours and the week'

    # A run that did its job: a git command that the sandbox refused, the same one outside it, the last message.
    $log = @(
        '{"type":"thread.started","thread_id":"01a2-t7"}'
        '{"type":"turn.started"}'
        '{"type":"item.completed","item":{"id":"item_0","type":"agent_message","text":"I will add the file.","phase":"commentary"}}'
        '{"type":"item.started","item":{"id":"item_1","type":"command_execution","command":"\"C:\\\\WINDOWS\\\\System32\\\\WindowsPowerShell\\\\v1.0\\\\powershell.exe\" -Command ''git add hello.txt''","aggregated_output":"","exit_code":null,"status":"in_progress"}}'
        '{"type":"item.completed","item":{"id":"item_1","type":"command_execution","command":"\"C:\\\\WINDOWS\\\\System32\\\\WindowsPowerShell\\\\v1.0\\\\powershell.exe\" -Command ''git add hello.txt''","aggregated_output":"fatal: Unable to create ''D:/Work/App-w1/.git/index.lock'': Permission denied\n","exit_code":1,"status":"failed"}}'
        '{"type":"item.completed","item":{"id":"item_2","type":"command_execution","command":"\"C:\\\\WINDOWS\\\\System32\\\\WindowsPowerShell\\\\v1.0\\\\powershell.exe\" -Command ''git add hello.txt''","aggregated_output":"","exit_code":0,"status":"completed"}}'
        '{"type":"item.completed","item":{"id":"item_3","type":"agent_message","text":"The ticket is done.","phase":"final_answer"}}'
        '{"type":"turn.completed","usage":{"input_tokens":39970,"cached_input_tokens":35840,"cache_write_input_tokens":0,"output_tokens":266,"reasoning_output_tokens":0}}'
    )
    $read = & $hooks.ReadRun (New-Context @{ Text = ($log -join "`n") })
    Assert-Equal "$($read.Session) $($read.Ended) $($read.Error) '$($read.Kind)' $($read.Worked) $($read.ContainsKey('Cost')) $($read.Text)" "01a2-t7 True False '' True False The ticket is done." 'a run that did its job'
    Assert-Equal "$($read.Numbers.toolCalls) $($read.Numbers.commands) $($read.Numbers.read)" '2 2 35840' 'its numbers'
    # The same log with Windows line ends and a line that is no JSON (codex writes its notes to stderr, but a log may
    # still hold one).
    $read = & $hooks.ReadRun (New-Context @{ Text = (@('Reading additional input from stdin...') + $log) -join "`r`n" })
    Assert-Equal "$($read.Session) $($read.Ended) $($read.Numbers.toolCalls)" '01a2-t7 True 2' 'Windows line ends and a line that is no event'
    $end = & $hooks.ReadEnd (New-Context @{ Text = ($log -join "`n") })
    Assert-Equal "$($end.Error) '$($end.Detail)' $($end.Text)" "False '' The ticket is done." 'its end'
    Assert-Equal (& $hooks.ReadStep (New-Context @{ Line = $log[3] })) 'command: git add hello.txt' 'a step: the command without its shell'
    Assert-Equal (& $hooks.ReadStep (New-Context @{ Line = $log[4] })) '' 'a step is read where it starts only'

    # A process that died: no end, no session lost.
    $read = & $hooks.ReadRun (New-Context @{ Text = ($log[0..4] -join "`n") })
    Assert-Equal "$($read.Session) $($read.Ended) $($read.Worked)" '01a2-t7 False True' 'a run that has no end'
    Assert-Equal (& $hooks.ReadEnd (New-Context @{ Text = ($log[0..4] -join "`n") })) '' 'no end in the log'

    # A model the plan lacks (seen): the warning item is no work, the turn's error is the model's refusal.
    $refused = @(
        '{"type":"thread.started","thread_id":"01a2-t8"}'
        '{"type":"item.completed","item":{"id":"item_0","type":"error","message":"Model metadata for `gpt-nope-9` not found. Defaulting to fallback metadata; this can degrade performance and cause issues."}}'
        '{"type":"turn.started"}'
        '{"type":"error","message":"The ''gpt-nope-9'' model is not supported when using Codex with a ChatGPT account."}'
        '{"type":"turn.failed","error":{"message":"The ''gpt-nope-9'' model is not supported when using Codex with a ChatGPT account."}}'
    ) -join "`n"
    $read = & $hooks.ReadRun (New-Context @{ Text = $refused })
    Assert-Equal "$($read.Ended) $($read.Error) $($read.Kind) $($read.Worked)" 'True True model False' 'a model the plan lacks'
    # The plan's limit, in the program's own words; a failure with no named cause and no work; one after work.
    foreach ($case in @(
            ,@("You've hit your usage limit. Upgrade to Pro (https://chatgpt.com/explore/pro), visit https://chatgpt.com/settings/usage to purchase more credits or try again at 3:05 PM.", $false, 'limit')
            ,@('Usage limit reached. You''ve reached your usage limit.', $true, 'limit')
            ,@('stream disconnected before completion: error sending request', $false, 'start')
            ,@('stream disconnected before completion: error sending request', $true, '')
        )) {
        $failed = '{"type":"turn.failed","error":{"message":' + (ConvertTo-Json $case[0] -Compress) + '}}'
        $lines = @('{"type":"thread.started","thread_id":"t"}') + $(if ($case[1]) { @($log[2]) } else { @() }) + @($failed)
        $read = & $hooks.ReadRun (New-Context @{ Text = ($lines -join "`n") })
        Assert-Equal "'$($read.Kind)'" "'$($case[2])'" "the refusal of: $($case[0])"
    }

    # The probe's answers (probe.ps1, seen): the 5 hours and the week, and a login that cannot read them.
    $probe = @(
        '{"id":2,"result":{"ordinaryUsageAllowed":true,"rateLimits":{"limitId":"codex","primary":{"usedPercent":41,"windowDurationMins":300,"resetsAt":1797088468},"secondary":{"usedPercent":7,"windowDurationMins":10080,"resetsAt":1797675268},"planType":"plus","rateLimitReachedType":null},"rateLimitsByLimitId":{"codex":{"limitId":"codex","primary":{"usedPercent":41,"windowDurationMins":300,"resetsAt":1797088468},"secondary":{"usedPercent":7,"windowDurationMins":10080,"resetsAt":1797675268},"planType":"plus"}}}}'
        '{"id":3,"result":{"account":{"type":"chatgpt","email":"someone@example.com","planType":"plus"},"requiresOpenaiAuth":true}}'
    ) -join "`r`n"
    $read = & $hooks.ReadProbe (New-Context @{ Text = $probe })
    $windows = $read.Usage.Windows
    Assert-Equal "$($read.Answered) '$($read.Kind)' $($windows.five_hour.Used) $($windows.five_hour.ResetsAt) $($windows.week.Used) '$($read.Usage.Refused)'" "True '' 0.41 1797088468 0.07 ''" 'a probe of a signed-in login'
    $read = & $hooks.ReadProbe (New-Context @{ Text = $probe.Replace('"usedPercent":41', '"usedPercent":100') })
    Assert-Equal "$($read.Kind) $($read.Usage.Refused) $($read.Usage.RefusedResetsAt)" 'limit five_hour 1797088468' 'a probe at the 5 hours'' limit'
    $read = & $hooks.ReadProbe (New-Context @{ Text = '{"error":{"code":-32600,"message":"codex account authentication required to read rate limits"},"id":2}' })
    Assert-Equal "$($read.Answered) $($read.Kind) $([bool]$read.Usage)" 'True login False' 'a probe of a signed-out login'
    $read = & $hooks.ReadProbe (New-Context @{ Text = '' })
    Assert-Equal "$($read.Answered) $([bool]$read.Usage)" 'False False' 'a probe that printed nothing'

    # The login from a folder's auth.json, with no process: a token with the email and the plan; none, signed out.
    $login = Join-Path $root 'login'
    New-Item -ItemType Directory -Force $login | Out-Null
    Assert-Equal (& $hooks.GetLogin (New-Context @{ Login = $login })).SignedIn $false 'a folder with no auth.json'
    $claims = '{"email":"someone@example.com","https://api.openai.com/auth":{"chatgpt_plan_type":"pro"}}'
    $payload = [Convert]::ToBase64String([Text.Encoding]::UTF8.GetBytes($claims)).TrimEnd('=').Replace('+', '-').Replace('/', '_')
    [IO.File]::WriteAllText((Join-Path $login 'auth.json'), '{"auth_mode":"chatgpt","OPENAI_API_KEY":null,"tokens":{"id_token":"e30.' + $payload + '.sig","refresh_token":"r","account_id":"a-1"}}')
    $got = & $hooks.GetLogin (New-Context @{ Login = $login })
    Assert-Equal "$($got.SignedIn) $($got.Email) $($got.Plan) $($got.PlanSize) $($got.Stamp.Length)" 'True someone@example.com Pro 6 64' 'a signed-in folder'

    # The sign-in's link, from the words `codex login` prints.
    $signIn = & $hooks.ReadSignIn (New-Context @{ Text = "Starting local login server on http://localhost:1455.`nIf your browser did not open, navigate to this URL to authenticate:`n`nhttps://auth.openai.com/oauth/authorize?response_type=code&client_id=x&state=y`n" })
    Assert-Equal $signIn.Url 'https://auth.openai.com/oauth/authorize?response_type=code&client_id=x&state=y' 'the sign-in link'

    # The command of a run and of its resume: the same settings, as -c, the session before the prompt.
    $run = @{ Prompt = 'Do the job.'; Session = ''; Model = 'gpt-6.3-astra'; Effort = 'high'; CompactAt = 200000; Login = $login
        Commands = @('git', 'gh'); McpServers = @{}; Dir = $root; AddDirs = @() }
    $codex = Join-Path $root 'codex.exe'
    [IO.File]::WriteAllText($codex, '')
    $previousPath = $env:PATH
    $env:PATH = "$root$([IO.Path]::PathSeparator)$env:PATH"
    try {
        if ([IO.Path]::DirectorySeparatorChar -eq '/') {
            Rename-Item $codex 'codex'
            chmod +x (Join-Path $root 'codex')
        }
        $git = "'$((Join-Path $root '.git').Replace('\', '/'))'"
        $command = & $hooks.GetCommand (New-Context @{ Run = $run })
        Assert-Equal ($command.FilePath -like "$root*") $true 'the codex program on the PATH'
        Assert-Equal ($command.Arguments -join ' ') "exec --json -m gpt-6.3-astra -c approval_policy=on-request -c approvals_reviewer=auto_review -c sandbox_mode=workspace-write -c `"sandbox_workspace_write.writable_roots=[$git]`" -c model_reasoning_effort=high -c model_auto_compact_token_limit=200000 `"Do the job.`"" 'a new run: the checkout''s .git writable'
        Assert-Equal $command.Env.CODEX_HOME $login 'the run''s login'
        $run.Session = '01a2-t7'
        $run.AddDirs = @('D:\Work\App-w1')
        $run.Login = ''
        $command = & $hooks.GetCommand (New-Context @{ Run = $run })
        Assert-Equal ($command.Arguments -join ' ') "exec resume --json -m gpt-6.3-astra -c approval_policy=on-request -c approvals_reviewer=auto_review -c sandbox_mode=workspace-write -c `"sandbox_workspace_write.writable_roots=[$git,'D:/Work/App-w1']`" -c model_reasoning_effort=high -c model_auto_compact_token_limit=200000 01a2-t7 `"Do the job.`"" 'a resume, with the worker copy of a job in another repo'
        Assert-Equal $command.Env.Count 0 'the command-line login keeps the PC''s own CODEX_HOME'
        $probeCommand = & $hooks.GetProbe (New-Context @{ Login = '' })
        Assert-Equal ($probeCommand.Arguments -join ' ') "-NoProfile -ExecutionPolicy Bypass -File `"$(Join-Path $PSScriptRoot 'probe.ps1')`" -Codex `"$($command.FilePath)`"" 'the probe'
    } finally {
        $env:PATH = $previousPath
    }
    Write-Output 'ok'
} finally {
    Remove-Item $root -Recurse -Force -ErrorAction SilentlyContinue
}
