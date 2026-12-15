# t2: the flow of TriggerWHfB.ps1, on a copy with patched paths and mocks.
# The HKCU Active Setup key, the ms-cxh-full handler key and the overlay folder are folders in the
# work folder. dsregcmd, Start-Process and Remove-Item are mocked; Start-Sleep only records, unless a
# scenario asks for real waiting. Each scenario runs the copy in its own process.
param([string]$WorkDir)
. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
$work = New-TestWorkDir -WorkDir $WorkDir -Name 't2 trigger'   # space on purpose (32-bit relaunch quoting)

$mocks = @'
$ActiveSetupWaitSeconds = [int]$env:T_KEY_WAIT
# ===== TEST MOCKS =====
function global:T-Rec([string]$s) { Add-Content -LiteralPath $env:T_OUT -Value $s }

function global:dsregcmd {
    $n = 0
    if (Test-Path -LiteralPath $env:T_CALLS) { $n = [int](Get-Content -LiteralPath $env:T_CALLS) }
    $n++; Set-Content -LiteralPath $env:T_CALLS -Value $n
    if ($env:T_DSREG_EXIT) { T-Rec "FORCED-EXIT:$($env:T_DSREG_EXIT)"; exit [int]$env:T_DSREG_EXIT }
    # T_PRT_AFTER: number of PRT checks (after the NgcSet call) that still say NO; -1 = never YES
    $prt = 'NO'
    if ([int]$env:T_PRT_AFTER -ge 0 -and ($n - 1) -gt [int]$env:T_PRT_AFTER) { $prt = 'YES' }
    T-Rec "DSREG:$n PRT=$prt"
    "+----+"
    "                    NgcSet : $($env:T_NGC)"
    "                AzureAdPrt : $prt"
}

function global:Start-Process {
    [CmdletBinding()]
    param([Parameter(Position=0)]$FilePath, $ArgumentList, [switch]$Wait, [switch]$PassThru, [switch]$NoNewWindow)
    T-Rec "STARTPROCESS:$FilePath"
    if ($env:T_SP_FAIL -eq '1') { throw "This command cannot be run due to the error: Application not found." }
}

# Records every wait. T_REAL_SLEEP=1: really waits. T_KEY_AFTER=n: creates the HKCU key folder after
# the n-th one-second wait, as Explorer would after the launcher has finished.
function global:Start-Sleep {
    [CmdletBinding()] param([int]$Seconds)
    T-Rec "SLEEP:$Seconds"
    if ($env:T_REAL_SLEEP -eq '1') { Microsoft.PowerShell.Utility\Start-Sleep -Seconds $Seconds }
    if ($env:T_KEY_AFTER -and $Seconds -eq 1) {
        $n = @(Get-Content -LiteralPath $env:T_OUT | Where-Object { $_ -eq 'SLEEP:1' }).Count
        if ($n -eq [int]$env:T_KEY_AFTER) { New-Item -ItemType Directory -Path $env:T_HKCU | Out-Null; T-Rec 'KEY-WRITTEN' }
    }
}

# The script reads no registry values; a read is recorded and fails
function global:Get-ItemPropertyValue { [CmdletBinding()] param([Parameter(Position=0)][string]$Path, [string]$Name) T-Rec "REGREAD:$Path|$Name"; throw 'not expected' }
function global:Get-ItemProperty      { [CmdletBinding()] param([Parameter(Position=0)][string]$Path, [string]$Name) T-Rec "REGREAD:$Path|$Name"; throw 'not expected' }

function global:Remove-Item {
    [CmdletBinding()]
    param([Parameter(Position=0)][string]$Path, [string]$LiteralPath, [switch]$Recurse, [switch]$Force)
    $p = if ($LiteralPath) { $LiteralPath } else { $Path }
    if ($p -match '^(HKLM|HKCU|Registry::|HKEY_)') { throw "SAFETY: test tried to remove real registry path $p" }
    T-Rec "REMOVE:$p"
    Microsoft.PowerShell.Management\Remove-Item -LiteralPath $p -Recurse:$Recurse -Force:$Force -ErrorAction Stop
}
# ===== END MOCKS =====
'@

$patches = [ordered]@{
    "`$OverlayRoot     = 'C:\ProgramData\AutopilotOverlay'"                                                   = '$OverlayRoot     = $env:T_OVERLAY'
    "`$ActiveSetupHKCU = 'HKCU:\SOFTWARE\Microsoft\Active Setup\Installed Components\{TriggerWHfB}'"          = '$ActiveSetupHKCU = $env:T_HKCU'
    "`$UriHandlerKey   = 'Registry::HKEY_CLASSES_ROOT\ms-cxh-full'"                                           = '$UriHandlerKey   = $env:T_HANDLER'
    '$UserSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value'                         = '$UserSid = if ($env:T_SID) { $env:T_SID } else { [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value }'
    '$ActiveSetupWaitSeconds = 60'                                                                            = ($mocks -replace "`r?`n", "`r`n")
}
$TestScript = Join-Path $work 'TriggerWHfB.ps1'
Copy-Patched -File 'TriggerWHfB.ps1' -Destination $TestScript -Patches $patches `
    -MustNotContain @('C:\ProgramData\AutopilotOverlay', 'HKCU:\SOFTWARE', 'HKEY_CLASSES_ROOT')

$stateDone     = '{"installedUtc":"2026-01-01T10:00:00Z","completedUtc":"2026-01-01T10:20:00Z","recoveredUtc":null}'
$stateRec      = '{"installedUtc":"2026-01-01T10:00:00Z","completedUtc":null,"recoveredUtc":"2026-01-01T11:00:00Z"}'
$stateRecEmpty = '{"installedUtc":"2026-01-01T10:00:00Z","completedUtc":"","recoveredUtc":"2026-01-01T11:00:00Z"}'
$stateOpen     = '{"installedUtc":"2026-01-01T10:00:00Z","completedUtc":null,"recoveredUtc":null}'

function Invoke-Scenario {
    param([hashtable]$S)
    $d = Join-Path $work ('s' + $S.N.Substring(0, 2))
    New-Item $d -ItemType Directory | Out-Null
    $ov = Join-Path $d 'AutopilotOverlay'; New-Item $ov -ItemType Directory | Out-Null
    $hk = Join-Path $d 'HKCU-ActiveSetup-TriggerWHfB'
    if (-not $S.NoHkcu) { New-Item $hk -ItemType Directory | Out-Null }
    $hd = Join-Path $d 'HKCR-ms-cxh-full'
    if (-not $S.NoHandler) { New-Item $hd -ItemType Directory | Out-Null }
    if ($S.State) { Set-Content -LiteralPath (Join-Path $ov 'state.json') -Value $S.State -NoNewline }
    if ($S.Flag)  { Set-Content -LiteralPath (Join-Path $ov 'completed.flag') -Value '' }
    $lad = Join-Path $d 'LocalAppData'; New-Item $lad -ItemType Directory | Out-Null
    $out = Join-Path $d 'calls.txt'; New-Item $out -ItemType File | Out-Null

    $env:T_OVERLAY = $ov; $env:T_HKCU = $hk; $env:T_HANDLER = $hd; $env:T_OUT = $out; $env:T_CALLS = Join-Path $d 'n.txt'
    $env:T_NGC = $S.Ngc; $env:T_PRT_AFTER = "$($S.Prt)"; $env:T_SP_FAIL = $S.SpFail; $env:T_DSREG_EXIT = $S.DsregExit
    $env:T_KEY_WAIT = $(if ($S.KeyWait) { "$($S.KeyWait)" } else { '60' })
    $env:T_REAL_SLEEP = $S.RealSleep; $env:T_KEY_AFTER = $S.KeyAfter
    $env:T_SID = $(if ($S.Sid) { $S.Sid } else { 'S-1-12-1-1-2-3-4' })
    $env:LOCALAPPDATA = $lad

    $exe = if ($S.X86) { $PS32 } else { $HostExe }
    $run = Invoke-TestScript -Exe $exe -Script $TestScript -TimeoutSeconds $(if ($S.Timeout) { $S.Timeout } else { 300 }) -StdOut (Join-Path $d 'stdout.txt')
    $calls = @(Get-Content -LiteralPath $out)
    $log = Get-Content -LiteralPath (Join-Path $lad 'Microsoft\IntuneManagementExtension\Logs\TriggerWHfB.log') -Raw -ErrorAction SilentlyContinue
    [pscustomobject]@{
        Exit      = $run.ExitCode
        Seconds   = $run.Seconds
        Killed    = $run.Killed
        Hkcu      = $(if (Test-Path -LiteralPath $hk) { 'kept' } else { 'removed' })
        Hello     = [bool]($calls -match '^STARTPROCESS:ms-cxh-full://nthaad')
        PrtSleeps = @($calls -match '^SLEEP:10$').Count
        KeySleeps = @($calls -match '^SLEEP:1$').Count
        Dsreg     = @($calls -match '^DSREG|^FORCED').Count
        RegReads  = @($calls -match '^REGREAD').Count
        Calls     = $calls
        Log       = "$log"
    }
}

# Exp: exit, HKCU key (kept/removed), Hello started, PRT waits (10 s), key waits (1 s), dsregcmd calls, log regex
$scenarios = @(
    @{ N='01 NgcSet YES';                          Ngc='YES'; State=$stateDone; Prt=0;  Exp=@(0,'kept',$false,0,0,1,'already set up') }
    @{ N='02 Overlay not finished';                Ngc='NO';  State=$stateOpen; Prt=0;  Exp=@(0,'removed',$false,0,0,1,'NotFinished') }
    @{ N='03 No overlay at all';                   Ngc='NO';  Prt=0;                    Exp=@(0,'removed',$false,0,0,1,'NotFinished') }
    @{ N='04 Normal, PRT immediately';             Ngc='NO';  State=$stateDone; Prt=0;  Exp=@(0,'removed',$true,0,0,2,'PRT available after 0 seconds') }
    @{ N='05 Normal, PRT after 2 polls';           Ngc='NO';  State=$stateDone; Prt=2;  Exp=@(0,'removed',$true,2,0,4,'PRT available after 20 seconds') }
    @{ N='06 Normal, PRT never (timeout)';         Ngc='NO';  State=$stateDone; Prt=-1; Exp=@(0,'removed',$true,6,0,8,'PRT not available after 60 seconds - starting provisioning anyway') }
    @{ N='07 completed.flag only';                 Ngc='NO';  Flag=$true; Prt=0;        Exp=@(0,'removed',$true,0,0,2,'Script finished \(FlagCompletion\)') }
    @{ N='08 Corrupt state.json + flag';           Ngc='NO';  State='{not json'; Flag=$true; Prt=0; Exp=@(0,'removed',$true,0,0,2,'FlagCompletion') }
    @{ N='09 Corrupt state.json, no flag';         Ngc='NO';  State='{not json'; Prt=0; Exp=@(0,'removed',$false,0,0,1,'Reading state.json failed') }
    @{ N='10 Recovery, PRT immediately';           Ngc='NO';  State=$stateRec; Prt=0;   Exp=@(0,'removed',$true,0,0,2,'Script finished \(RecoveryCompletion\)') }
    @{ N='11 Recovery, PRT after 2 polls';         Ngc='NO';  State=$stateRec; Prt=2;   Exp=@(0,'removed',$true,2,0,4,'PRT available after 20 seconds') }
    @{ N='12 Recovery, completedUtc empty string'; Ngc='NO';  State=$stateRecEmpty; Prt=0; Exp=@(0,'removed',$true,0,0,2,'RecoveryCompletion') }
    @{ N='13 Start-Process throws';                Ngc='NO';  State=$stateDone; Prt=0; SpFail='1'; Exp=@(0,'removed',$true,0,0,2,'Starting Windows Hello provisioning failed') }
    @{ N='14 32-bit host, normal';                 Ngc='NO';  State=$stateDone; Prt=0; X86=$true; Exp=@(0,'removed',$true,0,0,2,'(?s)restarting in 64-bit host.*Script started.*NormalCompletion') }
    @{ N='15 32-bit host, exit code passthrough';  Ngc='NO';  State=$stateDone; Prt=0; X86=$true; DsregExit='7'; Exp=@(7,'kept',$false,0,0,1,'(?s)restarting in 64-bit host.*Script started') }
    @{ N='16 Handler ms-cxh-full missing';         Ngc='NO';  State=$stateDone; Prt=0; NoHandler=$true; Exp=@(0,'removed',$false,0,0,1,'No handler registered for ms-cxh-full://nthaad') }
    @{ N='17 PRT only at last check (60 s)';       Ngc='NO';  State=$stateDone; Prt=6;  Exp=@(0,'removed',$true,6,0,8,'PRT available after 60 seconds') }
    # The HKCU key written by Explorer after the script started (mocked waits)
    @{ N='18 Key after 3 s, overlay not finished'; Ngc='NO';  State=$stateOpen; Prt=0; NoHkcu=$true; KeyAfter='3'; Exp=@(0,'removed',$false,0,3,1,'(?s)NotFinished.*entry removed \(waited 3 seconds') }
    @{ N='19 Key after 3 s, handler missing';      Ngc='NO';  State=$stateDone; Prt=0; NoHkcu=$true; KeyAfter='3'; NoHandler=$true; Exp=@(0,'removed',$false,0,3,1,'(?s)No handler.*entry removed \(waited 3 seconds') }
    @{ N='20 Key after 3 s, before provisioning';  Ngc='NO';  State=$stateDone; Prt=0; NoHkcu=$true; KeyAfter='3'; Exp=@(0,'removed',$true,0,3,2,'(?s)entry removed \(waited 3 seconds.*Starting Windows Hello provisioning.*Script finished') }
    @{ N='21 Key never appears (default 60 s)';    Ngc='NO';  State=$stateOpen; Prt=0; NoHkcu=$true; Exp=@(0,'removed',$false,0,60,1,'HKCU Active Setup key did not appear within 60 seconds - not removed') }
    # A local account (for example the renamed built-in administrator) has no Entra identity
    @{ N='22 Local account, not Entra';            Ngc='NO';  State=$stateDone; Prt=0; Sid='S-1-5-21-1-2-3-500'; Exp=@(0,'kept',$false,0,0,1,'Not a Microsoft Entra account \(S-1-5-21-1-2-3-500\)') }
)

foreach ($s in $scenarios) {
    $r = Invoke-Scenario -S $s
    $e = $s.Exp
    $got = "exit=$($r.Exit) hkcu=$($r.Hkcu) hello=$($r.Hello) prtSleeps=$($r.PrtSleeps) keySleeps=$($r.KeySleeps) dsreg=$($r.Dsreg) regreads=$($r.RegReads)"
    $ok = ($r.Exit -eq $e[0]) -and ($r.Hkcu -eq $e[1]) -and ($r.Hello -eq $e[2]) -and ($r.PrtSleeps -eq $e[3]) -and
          ($r.KeySleeps -eq $e[4]) -and ($r.Dsreg -eq $e[5]) -and ($r.Log -match $e[6]) -and ($r.RegReads -eq 0) -and
          -not ($r.Log -match 'Script started[\s\S]*Detected 32-bit') -and -not $r.Killed
    Assert-Test "flow $($s.N)" $ok "$got | log: $($r.Log -replace "`r?`n", ' || ')"
}

# Scenario 18: the key is removed only after it was written, never before
$r = Invoke-Scenario -S @{ N='30 Order: written, then removed'; Ngc='NO'; State=$stateOpen; Prt=0; NoHkcu=$true; KeyAfter='3' }
$iw = [array]::IndexOf($r.Calls, 'KEY-WRITTEN')
$ir = [array]::IndexOf($r.Calls, @($r.Calls -match '^REMOVE:')[0])
Assert-Test 'race: removed after the key was written, exactly once' ($iw -ge 0 -and $ir -gt $iw -and @($r.Calls -match '^REMOVE:').Count -eq 1) ($r.Calls -join ' | ')

# Real waiting: the key appears 3 seconds after the wait started and is then removed
$r = Invoke-Scenario -S @{ N='31 Real time: key after 3 s'; Ngc='NO'; State=$stateOpen; Prt=0; NoHkcu=$true; KeyAfter='3'; RealSleep='1'; Timeout=120 }
Assert-Test 'race real time: key removed after it appeared at 3 s' ($r.Exit -eq 0 -and $r.Hkcu -eq 'removed' -and $r.KeySleeps -eq 3 -and $r.Log -match 'entry removed \(waited 3 seconds' -and $r.Seconds -ge 3 -and -not $r.Killed) ("exit=$($r.Exit) hkcu=$($r.Hkcu) keySleeps=$($r.KeySleeps) seconds=$([math]::Round($r.Seconds,1))")

# Real waiting: the key never appears; the wait ends at the limit (5 s here) and is logged
$limit = 5
$r = Invoke-Scenario -S @{ N='32 Real time: key never'; Ngc='NO'; State=$stateOpen; Prt=0; NoHkcu=$true; KeyWait=$limit; RealSleep='1'; Timeout=120 }
Assert-Test "no key, real time: message in the log" ($r.Log -match "HKCU Active Setup key did not appear within $limit seconds - not removed") ($r.Log)
Assert-Test "no key, real time: no hang past the limit ($limit s + 15 s start-up margin)" ($r.Exit -eq 0 -and -not $r.Killed -and $r.Seconds -ge $limit -and $r.Seconds -lt ($limit + 15) -and $r.KeySleeps -eq $limit) ("exit=$($r.Exit) seconds=$([math]::Round($r.Seconds,1)) keySleeps=$($r.KeySleeps)")
Assert-Test 'no key, real time: nothing removed' (@($r.Calls -match '^REMOVE:').Count -eq 0) ($r.Calls -join ' | ')

Write-TestSummary 't2-trigger-flow'
