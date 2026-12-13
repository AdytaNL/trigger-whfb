# Runs every test in this PowerShell (run it in Windows PowerShell 5.1 and in PowerShell 7).
# t2 waits for real in two scenarios (about 10 seconds); the whole run takes under a minute.
# Each test runs in its own process, because the tests change environment variables.
param([string]$WorkDir = (Join-Path ([IO.Path]::GetTempPath()) 'trigger-whfb-tests'))
$exe = (Get-Process -Id $PID).Path
foreach ($t in 't1-parse-text', 't2-trigger-flow', 't3-install-uninstall') {
    & $exe -NoProfile -ExecutionPolicy Bypass -File (Join-Path $PSScriptRoot "$t.ps1") -WorkDir $WorkDir |
        Where-Object { $_ -match '^(FAIL|RESULT)' }
}
