<#
.SYNOPSIS
    Removes the TriggerWHfB Win32 app: the install folder, the HKLM Active Setup entry and the
    install marker. The marker goes last; when something else cannot be removed, the script
    keeps the marker and exits with 1.

.NOTES
    Context : SYSTEM (Intune Win32 app uninstall)
#>

# -----------------------------------------------------------------------
# Settings
# -----------------------------------------------------------------------
$InstallDir      = 'C:\ProgramData\TriggerWHfB'
$MarkerPath      = 'HKLM:\SOFTWARE\TriggerWHfB'
$ActiveSetupPath = 'HKLM:\SOFTWARE\Microsoft\Active Setup\Installed Components\{TriggerWHfB}'

# -----------------------------------------------------------------------
# Logging (Intune-aware: fixed log name when Intune runs the script under a GUID name)
# -----------------------------------------------------------------------
$FixedLogName = 'Uninstall-TriggerWHfB'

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
function Remove-IfPresent {
    param([string]$Path, [string]$Description)
    try {
        if (Test-Path -LiteralPath $Path) {
            Remove-Item -LiteralPath $Path -Recurse -Force -ErrorAction Stop
            Log-Info "$Description removed: $Path"
        } else {
            Log-Info "$Description was already absent: $Path"
        }
        return $true
    } catch {
        Log-Error "Error removing $Description ($Path): $($_.Exception.Message)"
        return $false
    }
}

# -----------------------------------------------------------------------
# Start
# -----------------------------------------------------------------------
Ensure-64Bit

Log-Info "Script started"

# The marker goes last and only when everything else is gone: as long as it stays, Intune still
# detects the app, so a failed uninstall is not reported as done.
$activeSetupRemoved = Remove-IfPresent -Path $ActiveSetupPath -Description 'Active Setup entry'
$folderRemoved      = Remove-IfPresent -Path $InstallDir      -Description 'Install folder'
if (-not ($activeSetupRemoved -and $folderRemoved)) {
    Log-Error "Uninstall incomplete - install marker $MarkerPath kept, so Intune still detects the app"
    exit 1
}
if (-not (Remove-IfPresent -Path $MarkerPath -Description 'Install marker')) {
    exit 1
}

Log-Info "Uninstall finished"
exit 0
