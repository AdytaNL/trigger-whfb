# Shared helpers for the tests. Dot-source from a test script.
# The tests never run the scripts against the real C:\ProgramData, HKLM or HKCU: they run copies
# with patched paths in a work folder, with mocks for dsregcmd, Start-Process and registry writes.

$RepoDir = Split-Path $PSScriptRoot -Parent
$script:Passed = 0
$script:Failed = 0

function New-TestWorkDir {
    param([string]$WorkDir, [string]$Name)
    if (-not $WorkDir) { $WorkDir = Join-Path ([IO.Path]::GetTempPath()) 'trigger-whfb-tests' }
    $dir = Join-Path $WorkDir $Name
    if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    return $dir
}

function Assert-Test {
    param([string]$Name, [bool]$Condition, [string]$Detail = '')
    if ($Condition) {
        $script:Passed++
        Write-Host "PASS  $Name"
    } else {
        $script:Failed++
        Write-Host "FAIL  $Name  $Detail" -ForegroundColor Red
    }
}

function Write-TestSummary {
    param([string]$Suite)
    Write-Host "RESULT $Suite (PS $($PSVersionTable.PSVersion)): $script:Passed passed, $script:Failed failed"
}

# Copy of a repo script with replacements; throws when a replacement does not apply or when a
# real path the script writes to is still in the copy.
function Copy-Patched {
    param(
        [string]$File, [string]$Destination, [System.Collections.Specialized.OrderedDictionary]$Patches,
        [string[]]$MustNotContain = @()
    )
    $text = Get-Content -LiteralPath (Join-Path $RepoDir $File) -Raw
    $text = $text -replace "`r?`n", "`r`n"
    foreach ($k in $Patches.Keys) {
        $new = $text.Replace($k, $Patches[$k])
        if ($new -eq $text) { throw "Patch not applied in $File`: $k" }
        $text = $new
    }
    foreach ($bad in $MustNotContain) {
        if ($text.Contains($bad)) { throw "Patched $File still contains '$bad'" }
    }
    [IO.File]::WriteAllText($Destination, $text, [Text.UTF8Encoding]::new($true))
}

# Runs a script in a child Windows PowerShell or PowerShell process and waits at most $TimeoutSeconds.
# Returns exit code, elapsed seconds and whether it had to be killed.
function Invoke-TestScript {
    param([string]$Exe, [string]$Script, [int]$TimeoutSeconds = 300, [string]$StdOut)
    $sw = [Diagnostics.Stopwatch]::StartNew()
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.FileName = $Exe
    $psi.Arguments = "-NoProfile -NonInteractive -ExecutionPolicy Bypass -File `"$Script`""
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $p = [Diagnostics.Process]::Start($psi)
    $outTask = $p.StandardOutput.ReadToEndAsync()
    $errTask = $p.StandardError.ReadToEndAsync()
    $killed = $false
    if (-not $p.WaitForExit($TimeoutSeconds * 1000)) { $p.Kill(); $killed = $true; $p.WaitForExit() }
    $sw.Stop()
    if ($StdOut) { Set-Content -LiteralPath $StdOut -Value ($outTask.Result + $errTask.Result) }
    [pscustomobject]@{ ExitCode = $p.ExitCode; Seconds = $sw.Elapsed.TotalSeconds; Killed = $killed; Output = ($outTask.Result + $errTask.Result) }
}

# Windows PowerShell hosts: the trigger and the installers run in Windows PowerShell on a device
$PS64 = Join-Path $env:WINDIR 'System32\WindowsPowerShell\v1.0\powershell.exe'
$PS32 = Join-Path $env:WINDIR 'SysWOW64\WindowsPowerShell\v1.0\powershell.exe'
$HostExe = (Get-Process -Id $PID).Path
