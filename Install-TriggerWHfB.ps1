<#
.SYNOPSIS
    Installs TriggerWHfB.vbs and TriggerWHfB.ps1 to C:\ProgramData\TriggerWHfB and creates
    the Active Setup entry {TriggerWHfB} in HKLM.

.NOTES
    Context   : SYSTEM (Intune Win32 app, during the deployment)
    Detection : HKLM\SOFTWARE\TriggerWHfB - Version (string) equals $Version
#>

# -----------------------------------------------------------------------
# Settings
# -----------------------------------------------------------------------
$Version            = '1.1'
$InstallDir         = 'C:\ProgramData\TriggerWHfB'
$MarkerPath         = 'HKLM:\SOFTWARE\TriggerWHfB'
$ActiveSetupPath    = 'HKLM:\SOFTWARE\Microsoft\Active Setup\Installed Components\{TriggerWHfB}'
$ActiveSetupVersion = $Version.Replace('.', ',')   # Active Setup compares comma-separated numbers

# -----------------------------------------------------------------------
# Logging (Intune-aware: fixed log name when Intune runs the script under a GUID name)
# -----------------------------------------------------------------------
$FixedLogName = 'Install-TriggerWHfB'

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
# Inheritance off; SYSTEM and Administrators full control, Users read and execute;
# owner Administrators. SIDs, because the account names differ per Windows language.
function Set-InstallDirAcl {
    $acl     = New-Object System.Security.AccessControl.DirectorySecurity
    $inherit = [System.Security.AccessControl.InheritanceFlags]'ContainerInherit, ObjectInherit'
    $acl.SetAccessRuleProtection($true, $false)
    foreach ($rule in @(@('S-1-5-18', 'FullControl'), @('S-1-5-32-544', 'FullControl'), @('S-1-5-32-545', 'ReadAndExecute'))) {
        $sid = New-Object System.Security.Principal.SecurityIdentifier($rule[0])
        $acl.AddAccessRule((New-Object System.Security.AccessControl.FileSystemAccessRule($sid, $rule[1], $inherit, 'None', 'Allow')))
    }
    $acl.SetOwner((New-Object System.Security.Principal.SecurityIdentifier('S-1-5-32-544')))
    Set-Acl -LiteralPath $InstallDir -AclObject $acl -ErrorAction Stop
}

# -----------------------------------------------------------------------
# Start
# -----------------------------------------------------------------------
Ensure-64Bit

Log-Info "Script started (version $Version)"

# -----------------------------------------------------------------------
# Create the install folder and set its permissions
# -----------------------------------------------------------------------
try {
    if (-not (Test-Path -LiteralPath $InstallDir)) {
        New-Item -Path $InstallDir -ItemType Directory -Force -ErrorAction Stop | Out-Null
        Log-Info "Install folder created: $InstallDir"
    } else {
        Log-Info "Install folder already exists: $InstallDir"
    }
    Set-InstallDirAcl
    Log-Info "Permissions set on $InstallDir"
} catch {
    Log-Error "Error preparing the install folder: $($_.Exception.Message)"
    exit 1
}

# -----------------------------------------------------------------------
# Copy the files from the package source folder
# -----------------------------------------------------------------------
foreach ($fileName in @('TriggerWHfB.ps1', 'TriggerWHfB.vbs')) {
    $src = Join-Path $PSScriptRoot $fileName
    $dst = Join-Path $InstallDir $fileName
    try {
        if (-not (Test-Path -LiteralPath $src)) {
            Log-Error "Source file not found: $src"
            exit 1
        }
        Copy-Item -LiteralPath $src -Destination $dst -Force -ErrorAction Stop
        Log-Info "$fileName copied to $dst"
    } catch {
        Log-Error "Error copying $fileName`: $($_.Exception.Message)"
        exit 1
    }
}

# -----------------------------------------------------------------------
# Create the Active Setup entry in HKLM
# -----------------------------------------------------------------------
$VbsPath = Join-Path $InstallDir 'TriggerWHfB.vbs'

try {
    New-Item -Path $ActiveSetupPath -Force -ErrorAction Stop | Out-Null
    Set-ItemProperty -LiteralPath $ActiveSetupPath -Name '(Default)'   -Value 'TriggerWHfB' -Type String -ErrorAction Stop
    Set-ItemProperty -LiteralPath $ActiveSetupPath -Name 'StubPath'    -Value "wscript.exe `"$VbsPath`"" -Type String -ErrorAction Stop
    Set-ItemProperty -LiteralPath $ActiveSetupPath -Name 'Version'     -Value $ActiveSetupVersion -Type String -ErrorAction Stop
    Set-ItemProperty -LiteralPath $ActiveSetupPath -Name 'IsInstalled' -Value 1 -Type DWord -ErrorAction Stop
    Log-Info "Active Setup entry created: {TriggerWHfB}, Version $ActiveSetupVersion"
} catch {
    Log-Error "Error creating the Active Setup entry: $($_.Exception.Message)"
    exit 1
}

# -----------------------------------------------------------------------
# Set the install marker (Intune detection and overlay check)
# -----------------------------------------------------------------------
try {
    New-Item -Path $MarkerPath -Force -ErrorAction Stop | Out-Null
    Set-ItemProperty -LiteralPath $MarkerPath -Name 'Installed' -Value 1        -Type DWord  -ErrorAction Stop
    Set-ItemProperty -LiteralPath $MarkerPath -Name 'Version'   -Value $Version -Type String -ErrorAction Stop
    Log-Info "Install marker set at $MarkerPath (Version $Version)"
} catch {
    Log-Error "Install marker could not be set: $($_.Exception.Message)"
    exit 1
}

Log-Info "Installation finished"
exit 0
