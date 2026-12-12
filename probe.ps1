# The usage probe of a Codex login, with no model request (plugin.ps1, GetProbe): asks `codex app-server` for the
# plan's rate limits and the account, and prints each answer as one JSON line. CODEX_HOME names the login. The base
# runs it with a time limit, which ends a server that never answers.
#   powershell -NoProfile -ExecutionPolicy Bypass -File probe.ps1 -Codex <codex.exe>
param([Parameter(Mandatory = $true)] [string] $Codex)
$ErrorActionPreference = 'Stop'

$info = New-Object System.Diagnostics.ProcessStartInfo $Codex
$info.Arguments = 'app-server'
$info.UseShellExecute = $false
$info.RedirectStandardInput = $true
$info.RedirectStandardOutput = $true
$info.StandardOutputEncoding = New-Object System.Text.UTF8Encoding $false
$server = [System.Diagnostics.Process]::Start($info)
try {
    $server.StandardInput.WriteLine('{"id":1,"method":"initialize","params":{"clientInfo":{"name":"scriptorium","version":"0.1.0"}}}')
    $server.StandardInput.WriteLine('{"method":"initialized"}')
    $server.StandardInput.WriteLine('{"id":2,"method":"account/rateLimits/read"}')
    $server.StandardInput.WriteLine('{"id":3,"method":"account/read","params":{}}')
    $server.StandardInput.Flush()
    # The server also prints notifications of its own; only the answers to 2 and 3 are wanted.
    $left = 2
    while ($left -gt 0) {
        $line = $server.StandardOutput.ReadLine()
        if ($null -eq $line) {
            break
        }
        if ($line -notmatch '^\{"method"' -and $line -match '"id":[23][,}]') {
            Write-Output $line
            $left--
        }
    }
} finally {
    $server.StandardInput.Close()
    if (-not $server.WaitForExit(5000)) {
        $server.Kill()
    }
}
