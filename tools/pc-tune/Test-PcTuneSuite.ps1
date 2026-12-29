#Requires -Version 5.1
<#
.SYNOPSIS
    Non-mutating automated verification suite for pc-tune v2 (T1..T10).
#>
[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$scriptDir = $PSScriptRoot
$repoRoot  = Split-Path -Path (Split-Path -Path $scriptDir -Parent) -Parent
$commonMod = Join-Path $scriptDir 'PcTune.Common.psm1'
$diagPath  = Join-Path $scriptDir 'Invoke-PcDiagnostic.ps1'
$actPath   = Join-Path $scriptDir 'Invoke-PcTuneAction.ps1'
$profDir   = Join-Path $scriptDir 'profiles'

Import-Module -Name $commonMod -Force
$runner = Get-PowerShellRunner
$powercfgExe = Resolve-SystemExe -Name 'powercfg.exe'

$pass = 0
$fail = 0
function Assert-Check {
    param([string]$Id, [bool]$Condition, [string]$Detail = '')
    if ($Condition) {
        $script:pass++
        Write-Output "[PASS] $Id $Detail"
    } else {
        $script:fail++
        Write-Output "[FAIL] $Id $Detail"
    }
}

# T1: AST syntax check on all .ps1, .psm1, .psd1 files
$allScripts = Get-ChildItem -LiteralPath $scriptDir -Recurse -Include '*.ps1', '*.psm1', '*.psd1' -File
$astErrors = @()
foreach ($f in $allScripts) {
    $tokens = $null; $errs = $null
    [void][System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errs)
    if ($errs -and $errs.Count -gt 0) {
        $astErrors += "$($f.Name): $($errs[0].Message)"
    }
}
Assert-Check 'T1_AST_PARSE' ($astErrors.Count -eq 0) "files=$($allScripts.Count) errors=$($astErrors -join '; ')"

# T2: Profile isolation (desktop vs notebook vs generic fallback)
$deskFp = [pscustomobject]@{ Manufacturer='To Be Filled By O.E.M.'; Model='To Be Filled By O.E.M.'; BoardMaker='ASRock'; BoardProduct='Z170 Gaming K6'; OsMajor=10; FormFactor='Desktop' }
$noteFp = [pscustomobject]@{ Manufacturer='Micro-Star International Co., Ltd.'; Model='GL75 9SDK'; BoardMaker='Micro-Star'; BoardProduct='MS-17E5'; OsMajor=10; FormFactor='Notebook' }
$unkFp  = [pscustomobject]@{ Manufacturer='Acme'; Model='MysteryBox 1'; BoardMaker='Acme'; BoardProduct='XYZ-99'; OsMajor=10; FormFactor='Desktop' }

$pDesk = Import-PcTuneProfile -ProfileId 'auto' -HostFingerprint $deskFp -ProfilesDir $profDir
$pNote = Import-PcTuneProfile -ProfileId 'auto' -HostFingerprint $noteFp -ProfilesDir $profDir
$pUnk  = Import-PcTuneProfile -ProfileId 'auto' -HostFingerprint $unkFp  -ProfilesDir $profDir

Assert-Check 'T2a_PROFILE_DESKTOP' ($pDesk.ProfileId -eq 'desktop-z170') "got=$($pDesk.ProfileId)"
Assert-Check 'T2b_PROFILE_NOTEBOOK' ($pNote.ProfileId -eq 'notebook-gl75') "got=$($pNote.ProfileId)"
Assert-Check 'T2c_PROFILE_GENERIC_FALLBACK' ($pUnk.ProfileId -eq 'generic-win') "got=$($pUnk.ProfileId)"

# Ensure notebook assumptions do NOT leak into desktop or generic profiles!
$deskDeny = Get-PcTuneProtectedDenylist -Profile $pDesk
$noteDeny = Get-PcTuneProtectedDenylist -Profile $pNote
$genDeny  = Get-PcTuneProtectedDenylist -Profile $pUnk

Assert-Check 'T2d_NO_NOTEBOOK_LEAK_DESKTOP' (
    ($deskDeny.ProcessesAndDrivers -notcontains 'ThrottleStop') -and
    ($deskDeny.ScheduledTasks -notcontains 'Fix-WindowsNotifications') -and
    ($pDesk.ReportDir -like 'desktop/*')
) "reportDir=$($pDesk.ReportDir)"
Assert-Check 'T2e_NOTEBOOK_PRESERVES_THROTTLESTOP' ($noteDeny.ProcessesAndDrivers -contains 'ThrottleStop')
Assert-Check 'T2f_GENERIC_CLEAN' ($genDeny.ProcessesAndDrivers -notcontains 'ThrottleStop' -and $genDeny.Services -notcontains 'Killer')

# T3: Base + Extra Denylist & leaf extraction from registry paths
Assert-Check 'T3a_DENY_DEFENDER' (Test-PcTuneTargetProtected -Name 'WinDefend' -Profile $pDesk).Protected
Assert-Check 'T3b_DENY_WU' (Test-PcTuneTargetProtected -Name 'wuauserv' -Profile $pDesk).Protected
Assert-Check 'T3c_DENY_KILLER_DESKTOP' (Test-PcTuneTargetProtected -Name 'Killer Network Service' -Profile $pDesk).Protected
Assert-Check 'T3d_LEAF_NO_FALSE_POSITIVE' (-not (Test-PcTuneTargetProtected -Name 'HKCU:\Software\igfx_test\SafeApp' -Profile $pDesk).Protected)

# T4: -Apply hard-block against protected target via subprocess (-File) expects exit 2
$blkOut = & $runner -NoProfile -ExecutionPolicy Bypass -File $actPath -Apply -ActionIds STARTUP_DISABLE_ITEM -TargetName 'RtkAudUService' -ProfileId 'desktop-z170' 2>&1
$blkExit = $LASTEXITCODE
Assert-Check 'T4_APPLY_PROTECTED_BLOCKED' ($blkExit -eq 2 -and ($blkOut -join ' ') -match 'PROTECTED') "exit=$blkExit"

# T5: -DryRun zero mutation + comma-separated -ActionIds parsing via -File
$beforeScheme = if ($powercfgExe) { (& $powercfgExe /getactivescheme 2>$null) -join ' ' } else { '' }
$beforeMouse  = Get-ItemProperty -LiteralPath 'HKCU:\Control Panel\Mouse' -Name 'MouseSpeed', 'MouseThreshold1', 'MouseThreshold2' -ErrorAction SilentlyContinue
$dryOut = & $runner -NoProfile -ExecutionPolicy Bypass -File $actPath -DryRun -ActionIds 'POWER_APPLY_PROFILE_POLICY,MOUSE_DISABLE_ACCELERATION' 2>&1
$dryExit = $LASTEXITCODE
$afterScheme = if ($powercfgExe) { (& $powercfgExe /getactivescheme 2>$null) -join ' ' } else { '' }
$afterMouse  = Get-ItemProperty -LiteralPath 'HKCU:\Control Panel\Mouse' -Name 'MouseSpeed', 'MouseThreshold1', 'MouseThreshold2' -ErrorAction SilentlyContinue
$dryText = $dryOut -join "`n"
Assert-Check 'T5a_DRYRUN_COMMA_PARSE' ($dryExit -eq 0 -and $dryText -match 'POWER_APPLY_PROFILE_POLICY' -and $dryText -match 'MOUSE_DISABLE_ACCELERATION') "exit=$dryExit"
Assert-Check 'T5b_DRYRUN_ZERO_MUTATION' (
    ($beforeScheme -eq $afterScheme) -and
    ($beforeMouse.MouseSpeed -eq $afterMouse.MouseSpeed) -and
    ($beforeMouse.MouseThreshold1 -eq $afterMouse.MouseThreshold1) -and
    ($beforeMouse.MouseThreshold2 -eq $afterMouse.MouseThreshold2)
)

# T6: Resolve-SystemExe resolves powercfg.exe even with unexpanded %SystemRoot%
Assert-Check 'T6_RESOLVE_SYSTEM_EXE' ($null -ne $powercfgExe -and (Test-Path -LiteralPath $powercfgExe)) "path=$powercfgExe"

# T7: Sanitizer v2 redacts 8.3 short path, email, LAN IP, IPv6, Tailnet IP, and object leaves
$sample = 'C:\Users\KIMYOO~1\AppData\Local user@example.com 192.168.1.42 100.80.12.3 fe80::1ff:fe23:4567:890a d:\D_Workspace_PC\proj'
$san = Protect-SanitizedText -Text $sample
$sanObj = Protect-SanitizedObject -InputObject ([ordered]@{ Nested = [pscustomobject]@{ Val = 'test@foo.io 10.0.0.5' } })
Assert-Check 'T7a_SANITIZE_TEXT' (
    ($san -notmatch 'KIMYOO~1') -and
    ($san -notmatch 'user@example\.com') -and
    ($san -notmatch '192\.168\.1\.42') -and
    ($san -notmatch '100\.80\.12\.3') -and
    ($san -notmatch 'fe80::1ff')
) "san=$san"
Assert-Check 'T7b_SANITIZE_OBJECT' ($sanObj.Nested.Val -notmatch 'test@foo\.io' -and $sanObj.Nested.Val -notmatch '10\.0\.0\.5') "val=$($sanObj.Nested.Val)"

# T8: Cross-BIOS forbidden artifact configured on desktop-z170, NOT on notebook-gl75
Assert-Check 'T8a_DESKTOP_CROSS_BIOS_GUARD' (@($pDesk.ForbiddenArtifacts | Where-Object { $_.FileName -eq 'E17E5IMS.106' }).Count -eq 1)
Assert-Check 'T8b_NOTEBOOK_NO_SELF_BIOS_BLOCK' (@($pNote.ForbiddenArtifacts).Count -eq 0)

# T9: Generated runner detects installed PowerShell (never forces missing pwsh)
Assert-Check 'T9_PS_RUNNER_EXISTS' (-not [string]::IsNullOrWhiteSpace($runner) -and (Test-Path -LiteralPath $runner)) "runner=$runner"

# T10: Live read-only diagnostic run (<120s), D1..D9 present, zero PII leaks in JSON/MD/returned object
$tmpDir = Join-Path $repoRoot '.work\test-diag'
New-Item -ItemType Directory -Path $tmpDir -Force | Out-Null
$tmpJson = Join-Path $tmpDir 'test_diag.json'
$tmpMd   = Join-Path $tmpDir 'test_diag.md'

$sw = [System.Diagnostics.Stopwatch]::StartNew()
$rep = & $diagPath -Sanitize -OutputJsonPath $tmpJson -OutputMarkdownPath $tmpMd -Quiet
$sw.Stop()
$elapsed = [math]::Round($sw.Elapsed.TotalSeconds, 2)

$hasD1toD9 = ($null -ne $rep -and $rep.Domains.Keys.Count -eq 9)
Assert-Check 'T10a_DIAG_RUNTIME_AND_SCHEMA' ($hasD1toD9 -and $elapsed -lt 120 -and (Test-Path -LiteralPath $tmpJson) -and (Test-Path -LiteralPath $tmpMd)) "elapsed=${elapsed}s domains=$($rep.Domains.Keys.Count)"

$jsonRaw = Get-Content -LiteralPath $tmpJson -Raw -Encoding UTF8
$mdRaw   = Get-Content -LiteralPath $tmpMd -Raw -Encoding UTF8
$hostLeak = ($env:COMPUTERNAME -and $env:COMPUTERNAME.Length -ge 3 -and ($jsonRaw -match [regex]::Escape($env:COMPUTERNAME) -or $mdRaw -match [regex]::Escape($env:COMPUTERNAME)))
$userLeak = ($env:USERNAME -and $env:USERNAME.Length -ge 3 -and $env:USERNAME -ine 'Administrator' -and ($jsonRaw -match [regex]::Escape($env:USERNAME) -or $mdRaw -match [regex]::Escape($env:USERNAME)))
Assert-Check 'T10b_DIAG_ZERO_PII_LEAK' (-not $hostLeak -and -not $userLeak) "hostLeak=$hostLeak userLeak=$userLeak"

Write-Output "SUMMARY: PASS=$pass FAIL=$fail"
if ($fail -gt 0) { exit 1 }
exit 0
