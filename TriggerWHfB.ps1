<#
.SYNOPSIS
    Starts Windows Hello for Business provisioning with ms-cxh-full://nthaad (full screen).

.DESCRIPTION
    Runs in user context through Active Setup, after the Autopilot overlay has finished.
    Reads the overlay's state.json to decide what to do; never writes to it.

    - Windows Hello already set up for this user (dsregcmd NgcSet : YES): exit, keep the
      HKCU Active Setup key, so Active Setup does not start this script again for this user.
    - Not a Microsoft Entra account (for example a local administrator): Windows Hello for
      Business does not apply. Exit and keep the HKCU key, so it does not start again.
    - Overlay not finished yet: remove the HKCU Active Setup key and exit, so the script
      runs again at the next sign-in.
    - No handler for ms-cxh-full on this Windows build: log it, remove the HKCU key and exit.
    - Otherwise (finished by the overlay or by its watchdog): wait for the PRT (up to
      $PrtMaxWait seconds), start provisioning, and remove the HKCU key, so the next
      sign-in checks again whether Windows Hello was set up.

    Explorer writes the HKCU Active Setup key only after TriggerWHfB.vbs has finished, which
    can be after this script wants to remove it. So the script first waits for the key (up to
    $ActiveSetupWaitSeconds seconds) and then removes it.

.NOTES
    Context : user (Active Setup StubPath, started hidden by TriggerWHfB.vbs)
#>

# -----------------------------------------------------------------------
# Settings
# -----------------------------------------------------------------------
$OverlayRoot     = 'C:\ProgramData\AutopilotOverlay'
$StateFilePath   = Join-Path $OverlayRoot 'state.json'
$CompletedFlagPath = Join-Path $OverlayRoot 'completed.flag'
$ActiveSetupHKCU = 'HKCU:\SOFTWARE\Microsoft\Active Setup\Installed Components\{TriggerWHfB}'
$HelloUri        = 'ms-cxh-full://nthaad'
$UriHandlerKey   = 'Registry::HKEY_CLASSES_ROOT\ms-cxh-full'
$PrtMaxWait      = 60
$PrtInterval     = 10
# Maximum wait for the HKCU Active Setup key before removing it (Explorer writes it after the launcher)
$ActiveSetupWaitSeconds = 60

# -----------------------------------------------------------------------
# Logging (Intune-aware: fixed log name when Intune runs the script under a GUID name)
# -----------------------------------------------------------------------
$FixedLogName = 'TriggerWHfB'

function Test-IsSystemContext {
    try {
        $identity = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        return $identity.IsSystem
    } catch {
        return $false
    }
}

$IsSystem = Test-IsSystemContext

function Test-IsInteractiveSession {
    try {
        return (
            -not $IsSystem -and
            [Environment]::UserInteractive -and
            -not [Console]::IsOutputRedirected
        )
    } catch {
        return $false
    }
}

$IsInteractiveSession = Test-IsInteractiveSession

$ScriptName = if ($PSCommandPath) {
    [System.IO.Path]::GetFileNameWithoutExtension($PSCommandPath)
} elseif ($MyInvocation.ScriptName) {
    [System.IO.Path]::GetFileNameWithoutExtension($MyInvocation.ScriptName)
} else {
    'UnknownScript'
}

$GuidLikePattern          = '^(?:[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}|[0-9a-fA-F]{32})(?:_.+)?$'
$AllZeroGuidPrefixPattern = '^00000000-0000-0000-0000-000000000000_.+$'
$NumericIdPattern         = '^\d+$'

$IsGeneratedName = ($ScriptName -match $GuidLikePattern) -or
                   ($ScriptName -match $AllZeroGuidPrefixPattern) -or
                   ($ScriptName -match $NumericIdPattern)

$BadNames = @('detect','remediate','detection','remediation','install','uninstall','script')
if ($IsGeneratedName -or $ScriptName -eq 'UnknownScript' -or $ScriptName.ToLowerInvariant() -in $BadNames) {
    $ScriptName = $FixedLogName
}

if ($IsSystem -or [string]::IsNullOrWhiteSpace($env:LOCALAPPDATA)) {
    $LogDir = Join-Path $env:ProgramData 'Microsoft\IntuneManagementExtension\Logs'
} else {
    $LogDir = Join-Path $env:LOCALAPPDATA 'Microsoft\IntuneManagementExtension\Logs'
}

if (-not (Test-Path -LiteralPath $LogDir)) {
    New-Item -Path $LogDir -ItemType Directory -Force | Out-Null
}

$LogFile = Join-Path $LogDir "$ScriptName.log"

function Write-Log {
    param(
        [Parameter(Mandatory)][ValidateSet('INFO','WARNING','ERROR')][string]$Level,
        [Parameter(Mandatory)][string]$Message
    )
    $Timestamp = Get-Date -Format 'yyyy-MM-dd HH:mm:ss'
    $Context = if ($IsSystem) { 'SYSTEM' } else { $env:USERNAME }
    $Line = "$Timestamp [$Level] [$Context] $Message"
    $Line | Out-File -FilePath $LogFile -Append -Encoding utf8
    if ($IsInteractiveSession) {
        switch ($Level) {
            'INFO'    { Write-Host $Line }
            'WARNING' { Write-Host $Line -ForegroundColor Yellow }
            'ERROR'   { Write-Host $Line -ForegroundColor Red }
        }
    }
}
function Log-Info    { param([string]$Message) Write-Log -Level 'INFO'    -Message $Message }
function Log-Warning { param([string]$Message) Write-Log -Level 'WARNING' -Message $Message }
function Log-Error   { param([string]$Message) Write-Log -Level 'ERROR'   -Message $Message }

# -----------------------------------------------------------------------
# 64-bit enforcement
# -----------------------------------------------------------------------
function Ensure-64Bit {
    if ($env:PROCESSOR_ARCHITEW6432) {
        Log-Info "Detected 32-bit PowerShell on 64-bit OS - restarting in 64-bit host."
        $argList = @('-NoProfile', '-NonInteractive', '-NoLogo', '-ExecutionPolicy', 'Bypass', '-File', $PSCommandPath)
        try {
            # Direct call: waits for the 64-bit PowerShell process only. Start-Process -Wait also
            # waits for everything the script starts (such as a program that keeps running) and can hang.
            & "$env:WINDIR\SysNative\WindowsPowerShell\v1.0\PowerShell.exe" @argList
            exit $LASTEXITCODE
        } catch {
            Log-Error "Failed to restart in 64-bit PowerShell: $($_.Exception.Message)"
            exit 1
        }
    }
}

# -----------------------------------------------------------------------
# Helper functions
# -----------------------------------------------------------------------
function Remove-OwnActiveSetupKey {
    # Explorer writes the HKCU key only after the launcher has finished. Removed before that, the key
    # comes back and the script never runs again for this user: wait for it (at most
    # $ActiveSetupWaitSeconds), then remove it.
    $waited = 0
    while (-not (Test-Path -LiteralPath $ActiveSetupHKCU) -and $waited -lt $ActiveSetupWaitSeconds) {
        Start-Sleep -Seconds 1
        $waited++
    }
    if (-not (Test-Path -LiteralPath $ActiveSetupHKCU)) {
        Log-Warning "HKCU Active Setup key did not appear within $ActiveSetupWaitSeconds seconds - not removed; this script may not run again at the next sign-in"
        return
    }
    try {
        Remove-Item -LiteralPath $ActiveSetupHKCU -Recurse -Force -ErrorAction Stop
        Log-Info "HKCU Active Setup entry removed (waited $waited seconds for it) - the next sign-in runs this script again"
    } catch {
        Log-Warning "Removing the HKCU Active Setup entry failed: $($_.Exception.Message)"
    }
}

function Test-Prt {
    return [bool](& dsregcmd /status 2>$null | Where-Object { $_ -match 'AzureAdPrt\s*:\s*YES' })
}

function Wait-ForPrt {
    for ($elapsed = 0; $elapsed -lt $PrtMaxWait; $elapsed += $PrtInterval) {
        if (Test-Prt) {
            Log-Info "PRT available after $elapsed seconds"
            return
        }
        Log-Info "PRT not available yet - waiting $PrtInterval seconds (elapsed: $elapsed sec)"
        Start-Sleep -Seconds $PrtInterval
    }
    # Last check after the final wait
    if (Test-Prt) {
        Log-Info "PRT available after $PrtMaxWait seconds"
        return
    }
    Log-Warning "PRT not available after $PrtMaxWait seconds - starting provisioning anyway"
}

function Start-WhfbProvisioning {
    try {
        Log-Info "Starting Windows Hello provisioning with $HelloUri (full screen)"
        Start-Process $HelloUri
        Log-Info "Windows Hello provisioning returned control (wizard closed or handed off)"
    } catch {
        Log-Warning "Starting Windows Hello provisioning failed: $($_.Exception.Message)"
    }
}

# -----------------------------------------------------------------------
# Start
# -----------------------------------------------------------------------
Ensure-64Bit

Log-Info "Script started"

# -----------------------------------------------------------------------
# Already set up? Then done (the HKCU key stays, so Active Setup does not start this again)
# -----------------------------------------------------------------------
if (& dsregcmd /status 2>$null | Where-Object { $_ -match '^\s*NgcSet\s*:\s*YES' }) {
    Log-Info "Windows Hello is already set up (NgcSet : YES) - nothing to do"
    exit 0
}

# -----------------------------------------------------------------------
# Not a Microsoft Entra account (Entra user SIDs start with S-1-12-1-)? Then Windows Hello for
# Business does not apply: done (the HKCU key stays, so Active Setup does not start this again)
# -----------------------------------------------------------------------
$UserSid = [System.Security.Principal.WindowsIdentity]::GetCurrent().User.Value
if ($UserSid -notlike 'S-1-12-1-*') {
    Log-Info "Not a Microsoft Entra account ($UserSid) - Windows Hello for Business does not apply, nothing to do"
    exit 0
}

# -----------------------------------------------------------------------
# Determine the flow - read state.json directly
# -----------------------------------------------------------------------
$flowReason = $null
$state      = $null

if (Test-Path -LiteralPath $StateFilePath) {
    try {
        $raw   = Get-Content -LiteralPath $StateFilePath -Raw -ErrorAction Stop
        $state = $raw | ConvertFrom-Json -ErrorAction Stop
    } catch {
        Log-Warning "Reading state.json failed: $($_.Exception.Message)"
    }
}

if ($null -ne $state) {
    if (-not [string]::IsNullOrWhiteSpace($state.completedUtc)) {
        $flowReason = 'NormalCompletion'
    } elseif (-not [string]::IsNullOrWhiteSpace($state.recoveredUtc)) {
        $flowReason = 'RecoveryCompletion'
    }
}

# Fallback for overlay versions that only write completed.flag
if ($null -eq $flowReason) {
    if (Test-Path -LiteralPath $CompletedFlagPath) {
        $flowReason = 'FlagCompletion'
        Log-Info "No completion in state.json - falling back to completed.flag"
    }
}

# Overlay not finished yet
if ($null -eq $flowReason) {
    Log-Info "Overlay not finished yet (NotFinished) - removing HKCU key, trying again later"
    Remove-OwnActiveSetupKey
    exit 0
}

Log-Info "Flow: $flowReason"

# -----------------------------------------------------------------------
# No handler for the URI on this Windows build: stop without starting anything
# -----------------------------------------------------------------------
if (-not (Test-Path -LiteralPath $UriHandlerKey)) {
    Log-Warning "No handler registered for $HelloUri ($UriHandlerKey not found) - Windows Hello provisioning not started"
    Remove-OwnActiveSetupKey
    exit 0
}

# -----------------------------------------------------------------------
# Wait for the PRT and start Windows Hello (normal, completed.flag and recovery)
# -----------------------------------------------------------------------
Wait-ForPrt

# Whether the user completes the setup cannot be seen now; check again at the next sign-in.
# Remove the key before the wizard starts: Start-Process can return only when the wizard is
# closed, and a sign-out in between must not leave the key behind.
Remove-OwnActiveSetupKey
Start-WhfbProvisioning

Log-Info "Script finished ($flowReason)"
exit 0
