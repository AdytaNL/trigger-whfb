# t3: Install-TriggerWHfB.ps1 and Uninstall-TriggerWHfB.ps1, on copies with patched paths.
# The install folder is a folder in the work folder. Registry writes (New-Item, Set-ItemProperty,
# Remove-Item on HKLM) are mocked and only recorded; Set-Acl records the descriptor and applies the
# access part to a separate probe folder. Copy-Item is the real cmdlet.
param([string]$WorkDir)
. (Join-Path $PSScriptRoot 'TestHelpers.ps1')
$work = New-TestWorkDir -WorkDir $WorkDir -Name 't3 install'

$mocks = @'
# ===== TEST MOCKS =====
function global:T-Rec([string]$s) { Add-Content -LiteralPath $env:T_OUT -Value $s }
function global:T-IsReg([string]$p) { return ($p -match '^(HKLM|HKCU):' -or $p -match '^Registry::') }
function global:New-Item {
    [CmdletBinding()] param([Parameter(Position=0)][string]$Path, [string]$ItemType, [switch]$Force)
    if (T-IsReg $Path) { T-Rec "REG-NEWKEY:$Path"; return }
    Microsoft.PowerShell.Management\New-Item @PSBoundParameters
}
# T_FAIL_SET=<value name>: a non-terminating error for that value, as the real cmdlet gives
function global:Set-ItemProperty {
    [CmdletBinding()] param([string]$Path, [string]$LiteralPath, [string]$Name, $Value, [string]$Type, [switch]$Force)
    $p = if ($LiteralPath) { $LiteralPath } else { $Path }
    if (-not (T-IsReg $p)) { throw "SAFETY: unexpected Set-ItemProperty on $p" }
    if ($env:T_FAIL_SET -and $Name -eq $env:T_FAIL_SET) {
        Write-Error -Message "Requested registry access is not allowed (simulated for $Name)" -Category PermissionDenied
        return
    }
    T-Rec "REG-SET:$p|$Name=$Value ($Type)"
}
# T_FAIL_COPY=<file name>: a non-terminating error for that file, as the real cmdlet can give
function global:Copy-Item {
    [CmdletBinding()] param([string]$Path, [string]$LiteralPath, [string]$Destination, [switch]$Force)
    if ($env:T_FAIL_COPY -and [IO.Path]::GetFileName($Destination) -eq $env:T_FAIL_COPY) {
        Write-Error -Message "Could not find a part of the path '$Destination' (simulated)" -Category WriteError
        return
    }
    Microsoft.PowerShell.Management\Copy-Item @PSBoundParameters
}
function global:Test-Path {
    [CmdletBinding()] param([Parameter(Position=0)][string]$Path, [string]$LiteralPath)
    $p = if ($LiteralPath) { $LiteralPath } else { $Path }
    if (T-IsReg $p) { T-Rec "REG-TEST:$p"; return ($env:T_REGEXISTS -eq '1') }
    Microsoft.PowerShell.Management\Test-Path -LiteralPath $p
}
function global:Remove-Item {
    [CmdletBinding()] param([Parameter(Position=0)][string]$Path, [string]$LiteralPath, [switch]$Recurse, [switch]$Force)
    $p = if ($LiteralPath) { $LiteralPath } else { $Path }
    if (T-IsReg $p) {
        # T_FAIL_DEL=<text>: a registry key whose path contains it cannot be removed
        if ($env:T_FAIL_DEL -and $p.Contains($env:T_FAIL_DEL)) { Write-Error -Message "Access to $p is denied (simulated)" -Category PermissionDenied; return }
        T-Rec "REG-DELKEY:$p"; return
    }
    T-Rec "FILE-DEL:$p"
    Microsoft.PowerShell.Management\Remove-Item -LiteralPath $p -Recurse:$Recurse -Force:$Force -ErrorAction Stop
}
function global:Set-Acl {
    [CmdletBinding()] param([string]$LiteralPath, $AclObject)
    T-Rec "ACL-TARGET:$LiteralPath"
    T-Rec "ACL-SDDL:$($AclObject.GetSecurityDescriptorSddlForm('All'))"
    if (-not $env:T_ACLPROBE) { return }
    Microsoft.PowerShell.Management\New-Item -Path $env:T_ACLPROBE -ItemType Directory -Force | Out-Null
    # The owner part needs elevation; apply the access part only
    $d = New-Object System.Security.AccessControl.DirectorySecurity
    $d.SetSecurityDescriptorSddlForm($AclObject.GetSecurityDescriptorSddlForm('Access'), 'Access')
    Microsoft.PowerShell.Security\Set-Acl -LiteralPath $env:T_ACLPROBE -AclObject $d -ErrorAction Stop
}
# ===== END MOCKS =====
'@ -replace "`r?`n", "`r`n"

$TestMarker = 'HKLM:\SOFTWARE\__TriggerWHfBTest'
function New-ScriptCopy {
    param([string]$Name, [string]$Destination, [string]$Version)
    $patches = [ordered]@{
        "`$InstallDir         = 'C:\ProgramData\TriggerWHfB'" = '$InstallDir         = $env:T_INSTALLDIR'
        "`$MarkerPath         = 'HKLM:\SOFTWARE\TriggerWHfB'" = "`$MarkerPath         = '$TestMarker'"
    }
    if ($Name -like 'Uninstall*') {
        $patches = [ordered]@{
            "`$InstallDir      = 'C:\ProgramData\TriggerWHfB'" = '$InstallDir      = $env:T_INSTALLDIR'
            "`$MarkerPath      = 'HKLM:\SOFTWARE\TriggerWHfB'" = "`$MarkerPath      = '$TestMarker'"
            "`$ActiveSetupPath = 'HKLM:\SOFTWARE\Microsoft\Active Setup\Installed Components\{TriggerWHfB}'" = "`$ActiveSetupPath = 'HKLM:\SOFTWARE\Microsoft\Active Setup\Installed Components\{TriggerWHfB}'`r`n$mocks"
        }
    } else {
        $patches["`$ActiveSetupVersion = `$Version.Replace('.', ',')"] = "`$ActiveSetupVersion = `$Version.Replace('.', ',')`r`n$mocks"
        if ($Version) { $patches["`$Version            = '1.1'"] = "`$Version            = '$Version'" }
    }
    Copy-Patched -File $Name -Destination $Destination -Patches $patches -MustNotContain @("'C:\ProgramData\TriggerWHfB'", "'HKLM:\SOFTWARE\TriggerWHfB'")
}

function Invoke-Case {
    param([hashtable]$C)
    $id  = $C.N.Split(' ')[0]
    $pkg = Join-Path $work $(if ($C.NoSpace) { "pkg_$id" } else { "pkg $id" })
    New-Item $pkg -ItemType Directory | Out-Null
    $tgt = Join-Path $work "target $id"
    $out = Join-Path $work "calls_$id.txt"; New-Item $out -ItemType File | Out-Null
    $scriptFile = Join-Path $pkg "$($C.Script)-TriggerWHfB.ps1"
    New-ScriptCopy -Name "$($C.Script)-TriggerWHfB.ps1" -Destination $scriptFile -Version $C.Version
    Copy-Item -LiteralPath (Join-Path $RepoDir 'TriggerWHfB.ps1') -Destination $pkg
    if (-not $C.NoVbs) { Copy-Item -LiteralPath (Join-Path $RepoDir 'TriggerWHfB.vbs') -Destination $pkg }
    if ($C.Pre) {
        New-Item $tgt -ItemType Directory | Out-Null
        Copy-Item -LiteralPath (Join-Path $RepoDir 'TriggerWHfB.ps1'), (Join-Path $RepoDir 'TriggerWHfB.vbs') -Destination $tgt
    }
    $env:T_INSTALLDIR = $tgt; $env:T_OUT = $out; $env:T_FAIL_SET = $C.FailSet; $env:T_FAIL_COPY = $C.FailCopy; $env:T_FAIL_DEL = $C.FailDel; $env:T_REGEXISTS = $C.RegExists
    $env:T_ACLPROBE = if ($C.Acl) { Join-Path $work "aclprobe $id" } else { '' }
    $env:LOCALAPPDATA = Join-Path $work "lad_$id"

    # Lock a file in the install folder: the real Copy-Item or Remove-Item then fails on it
    $lock = $null
    if ($C.LockFile) { $lock = [IO.File]::Open((Join-Path $tgt $C.LockFile), 'Open', 'ReadWrite', 'None') }
    try {
        $exe = if ($C.X86) { $PS32 } else { $HostExe }
        $run = Invoke-TestScript -Exe $exe -Script $scriptFile -TimeoutSeconds 120
    } finally {
        if ($lock) { $lock.Dispose() }
    }
    $calls = Get-Content -LiteralPath $out -Raw
    $log = (Get-ChildItem -LiteralPath (Join-Path $env:LOCALAPPDATA 'Microsoft\IntuneManagementExtension\Logs') -Filter *.log -ErrorAction SilentlyContinue |
            ForEach-Object { Get-Content -LiteralPath $_.FullName }) -join "`n"
    [pscustomobject]@{
        Exit  = $run.ExitCode
        All   = "$calls`n$log"
        Calls = "$calls"
        Files = (Get-ChildItem -LiteralPath $tgt -ErrorAction SilentlyContinue | ForEach-Object Name | Sort-Object) -join ', '
        TargetExists = (Microsoft.PowerShell.Management\Test-Path -LiteralPath $tgt)
        Probe = $env:T_ACLPROBE
        Target = $tgt
    }
}

$both = 'TriggerWHfB.ps1, TriggerWHfB.vbs'
$markerSet = [regex]::Escape("REG-SET:$TestMarker|")
$cases = @(
    @{ N='I1 install, 64-bit';                      Script='Install'; Exp=0; Acl=$true; Files=$both
       Must='\|Version=1,1 \(String\)[\s\S]*\|IsInstalled=1 \(DWord\)[\s\S]*__TriggerWHfBTest\|Installed=1 \(DWord\)[\s\S]*__TriggerWHfBTest\|Version=1\.1 \(String\)[\s\S]*Installation finished' }
    @{ N='I2 install, source vbs missing';          Script='Install'; Exp=1; NoVbs=$true; Must='Source file not found'; NoMarker=$true; Files='TriggerWHfB.ps1' }
    @{ N='I3 install, marker write fails';          Script='Install'; Exp=1; FailSet='Installed'; Must='\[ERROR\] \[[^\]]+\] Install marker could not be set'; MustNot='Installation finished' }
    @{ N='I4 install, 32-bit host, path w/ space';  Script='Install'; X86=$true; Exp=0; Must='restarting in 64-bit host[\s\S]*Script started[\s\S]*Installation finished'; Files=$both }
    @{ N='I5 install, 32-bit host, path no space';  Script='Install'; X86=$true; NoSpace=$true; Exp=0; Must='restarting in 64-bit host[\s\S]*Installation finished'; Files=$both }
    @{ N='I6 install, version 1.2 -> Active Setup'; Script='Install'; Version='1.2'; Exp=0; Must='Installed Components\\\{TriggerWHfB\}\|Version=1,2 \(String\)[\s\S]*__TriggerWHfBTest\|Version=1\.2 \(String\)' }
    @{ N='I7 install, folder already exists';       Script='Install'; Pre=$true; Exp=0; Must='Install folder already exists[\s\S]*Permissions set'; Files=$both }
    @{ N='I8 install, Copy-Item fails (locked)';    Script='Install'; Pre=$true; LockFile='TriggerWHfB.vbs'; Exp=1
       Must='\[ERROR\] \[[^\]]+\] Error copying TriggerWHfB\.vbs: '; MustNot='TriggerWHfB\.vbs copied|Active Setup entry created|Installation finished'; NoMarker=$true; NoActiveSetup=$true }
    @{ N='I10 install, Copy-Item non-terminating error'; Script='Install'; FailCopy='TriggerWHfB.vbs'; Exp=1
       Must='\[ERROR\] \[[^\]]+\] Error copying TriggerWHfB\.vbs: '; MustNot='TriggerWHfB\.vbs copied|Active Setup entry created|Installation finished'; NoMarker=$true; NoActiveSetup=$true; Files='TriggerWHfB.ps1' }
    @{ N='I9 install, Active Setup value fails';    Script='Install'; Exp=1; FailSet='StubPath'
       Must='\[ERROR\] \[[^\]]+\] Error creating the Active Setup entry: '; MustNot='Active Setup entry created|Installation finished'; NoMarker=$true }
    @{ N='U1 uninstall, installed';                 Script='Uninstall'; Pre=$true; RegExists='1'; Exp=0; TargetGone=$true
       Must='REG-DELKEY:HKLM:\\SOFTWARE\\Microsoft\\Active Setup[\s\S]*FILE-DEL:[\s\S]*REG-DELKEY:HKLM:\\SOFTWARE\\__TriggerWHfBTest[\s\S]*Uninstall finished' }
    @{ N='U2 uninstall, nothing present';           Script='Uninstall'; RegExists='0'; Exp=0
       Must='Active Setup entry was already absent[\s\S]*Install folder was already absent[\s\S]*Install marker was already absent'; MustNot='REG-DELKEY|FILE-DEL' }
    @{ N='U3 uninstall, 32-bit host, path w/ space'; Script='Uninstall'; X86=$true; Pre=$true; RegExists='1'; Exp=0; TargetGone=$true
       Must='restarting in 64-bit host[\s\S]*Install folder removed[\s\S]*Uninstall finished' }
    @{ N='U4 uninstall, folder removal fails (locked)'; Script='Uninstall'; Pre=$true; RegExists='1'; LockFile='TriggerWHfB.vbs'; Exp=1
       Must='\[ERROR\] \[[^\]]+\] Error removing Install folder[\s\S]*Uninstall incomplete - install marker'; MustNot='Uninstall finished|REG-DELKEY:HKLM:\\SOFTWARE\\__TriggerWHfBTest' }
    @{ N='U5 uninstall, Active Setup removal fails'; Script='Uninstall'; Pre=$true; RegExists='1'; FailDel='{TriggerWHfB}'; Exp=1; TargetGone=$true
       Must='\[ERROR\] \[[^\]]+\] Error removing Active Setup entry[\s\S]*Install folder removed[\s\S]*Uninstall incomplete - install marker'; MustNot='Uninstall finished|REG-DELKEY:HKLM:\\SOFTWARE\\__TriggerWHfBTest' }
    @{ N='U6 uninstall, marker removal fails';      Script='Uninstall'; Pre=$true; RegExists='1'; FailDel='__TriggerWHfBTest'; Exp=1; TargetGone=$true
       Must='Active Setup entry removed[\s\S]*Install folder removed[\s\S]*\[ERROR\] \[[^\]]+\] Error removing Install marker'; MustNot='Uninstall finished' }
)

foreach ($c in $cases) {
    $r = Invoke-Case -C $c
    $ok = ($r.Exit -eq $c.Exp) -and ($r.All -match $c.Must)
    if ($c.MustNot)       { $ok = $ok -and -not ($r.All -match $c.MustNot) }
    if ($c.Files)         { $ok = $ok -and ($r.Files -eq $c.Files) }
    if ($c.TargetGone)    { $ok = $ok -and -not $r.TargetExists }
    if ($c.NoMarker)      { $ok = $ok -and -not ($r.Calls -match $markerSet) -and -not ($r.Calls -match [regex]::Escape("REG-NEWKEY:$TestMarker")) }
    if ($c.NoActiveSetup) { $ok = $ok -and -not ($r.Calls -match 'Active Setup') }
    Assert-Test $c.N $ok "exit=$($r.Exit) files=[$($r.Files)] | $($r.All -replace "`r?`n", ' || ')"

    if ($c.Acl) {
        $sddl  = ([regex]::Match($r.Calls, 'ACL-SDDL:(\S+)')).Groups[1].Value
        $a     = Get-Acl -LiteralPath $r.Probe
        $rules = $a.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]) |
                 ForEach-Object { "$($_.IdentityReference.Value)=$($_.FileSystemRights)/$($_.InheritanceFlags)/inherited:$($_.IsInherited)" }
        $exp   = @('S-1-5-18=FullControl/ContainerInherit, ObjectInherit/inherited:False',
                   'S-1-5-32-544=FullControl/ContainerInherit, ObjectInherit/inherited:False',
                   'S-1-5-32-545=ReadAndExecute, Synchronize/ContainerInherit, ObjectInherit/inherited:False')
        $aclOk = $a.AreAccessRulesProtected -and (@($rules).Count -eq 3) -and -not (Compare-Object @($rules | Sort-Object) $exp) -and
                 ($sddl -match '^O:BA') -and ($r.Calls -match ('ACL-TARGET:' + [regex]::Escape($r.Target)))
        Assert-Test "$($c.N): folder ACL (owner Administrators, 3 rules, inheritance off)" $aclOk "sddl=$sddl rules=[$($rules -join '; ')]"
        # Give the probe folder back to the tester so the work folder can be removed
        $me = [Security.Principal.WindowsIdentity]::GetCurrent().User.Value
        $null = icacls.exe $r.Probe /grant "*${me}:(OI)(CI)F" /T /C
    }
}

Write-TestSummary 't3-install-uninstall'
