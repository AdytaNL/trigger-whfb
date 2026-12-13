# t1: every script parses without errors, every file is ASCII, and the version is the same everywhere.
param([string]$WorkDir)
. (Join-Path $PSScriptRoot 'TestHelpers.ps1')

$files = Get-ChildItem -LiteralPath $RepoDir -Recurse -File | Where-Object { $_.FullName -notmatch '\\\.git\\' }

foreach ($f in $files | Where-Object Extension -eq '.ps1') {
    $tokens = $null; $errors = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
    Assert-Test "parse $($f.Name)" (@($errors).Count -eq 0) (($errors | ForEach-Object { "$($_.Extent.StartLineNumber): $($_.Message)" }) -join ' | ')
}

foreach ($f in $files) {
    $bytes = [IO.File]::ReadAllBytes($f.FullName)
    $bad = @($bytes | Where-Object { $_ -gt 127 }).Count
    Assert-Test "ASCII only: $($f.Name)" ($bad -eq 0) "$bad non-ASCII bytes"
}

$install = Get-Content -LiteralPath (Join-Path $RepoDir 'Install-TriggerWHfB.ps1') -Raw
$readme  = Get-Content -LiteralPath (Join-Path $RepoDir 'README.md') -Raw
$version = ([regex]::Match($install, "(?m)^\`$Version\s*=\s*'([^']+)'")).Groups[1].Value
Assert-Test 'installer version found' ($version -ne '') $version
Assert-Test 'README detection rule uses the installer version' ($readme -match "operator Equals, value ``$([regex]::Escape($version))``")
Assert-Test 'README marker uses the installer version' ($readme -match "Version = `"$([regex]::Escape($version))`"")
Assert-Test 'README Active Setup example uses the installer version' ($readme -match "e\.g\. $([regex]::Escape($version.Replace('.', ',')))\)")

$trigger = Get-Content -LiteralPath (Join-Path $RepoDir 'TriggerWHfB.ps1') -Raw
Assert-Test 'trigger: $ActiveSetupWaitSeconds = 60 in the settings' ($trigger -match '(?m)^\$ActiveSetupWaitSeconds = 60\s*$')

Write-TestSummary 't1-parse-text'
