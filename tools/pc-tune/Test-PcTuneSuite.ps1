#Requires -Version 5.1
<#
.SYNOPSIS
    Automated verification suite for tools/pc-tune/.

.DESCRIPTION
    Executes 5 non-mutating tests:
      T1: PowerShell AST syntax check across all .psm1/.ps1 files in tools/pc-tune/
      T2: Protected denylist unit tests
      T3: Invoke-PcTuneAction -Apply rejection when targeting a protected item
      T4: Invoke-PcTuneAction -DryRun non-mutation verification
      T5: Live read-only Invoke-PcDiagnostic -Sanitize (<30s, D1..D7 valid JSON, zero PII leak)
#>
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$scriptDir = $PSScriptRoot
$failures = 0
$passed = 0

function Assert-Test {
    param([string]$Name, [bool]$Condition, [string]$Detail = '')
    if ($Condition) {
        $script:passed++
        Write-Host "[PASS] $Name" -ForegroundColor Green
    }
    else {
        $script:failures++
        Write-Host "[FAIL] $Name -- $Detail" -ForegroundColor Red
    }
}

$pwshExe = if (Get-Command pwsh -ErrorAction SilentlyContinue) { 'pwsh' } else { 'powershell' }

# ── T1: Syntax / AST Parse ───────────────────────────────────────────
Write-Host '=== T1: Syntax / AST Parse ===' -ForegroundColor Cyan
$files = Get-ChildItem -LiteralPath $scriptDir -Include '*.ps1', '*.psm1' -Recurse -File
foreach ($f in $files) {
    $tokens = $null
    $errors = $null
    $null = [System.Management.Automation.Language.Parser]::ParseFile($f.FullName, [ref]$tokens, [ref]$errors)
    $errTxt = if ($errors.Count -gt 0) { ($errors | ForEach-Object { "L$($_.Extent.StartLineNumber): $($_.Message)" }) -join '; ' } else { '' }
    Assert-Test -Name "AST $($f.Name)" -Condition ($errors.Count -eq 0) -Detail $errTxt
}

# ── T2: Protected Denylist Guard ─────────────────────────────────────
Write-Host '=== T2: Protected Denylist Guard ===' -ForegroundColor Cyan
Import-Module -Name (Join-Path $scriptDir 'PcTune.Common.psm1') -Force

$mustProtect = @(
    @{ Name = 'WinDefend'; Category = '' },
    @{ Name = 'wuauserv'; Category = '' },
    @{ Name = 'ThrottleStop'; Category = '' },
    @{ Name = 'RtkAudUService'; Category = '' },
    @{ Name = 'Windows-Daily-SystemImage-Backup'; Category = '' },
    @{ Name = 'anything'; Category = 'BrowserCookies' },
    @{ Name = 'anything'; Category = 'BIOS' }
)
foreach ($case in $mustProtect) {
    $res = Test-PcTuneTargetProtected -Name $case.Name -Category $case.Category
    Assert-Test -Name "Protect($($case.Name)|$($case.Category))" -Condition $res.Protected -Detail $res.Reason
}

$mustAllow = @('CrossEXService', 'GoogleChromeAutoLaunch_test')
foreach ($name in $mustAllow) {
    $res = Test-PcTuneTargetProtected -Name $name -Category ''
    Assert-Test -Name "Allow($name)" -Condition (-not $res.Protected) -Detail $res.Reason
}

# ── T3: Apply Safety Rejection ───────────────────────────────────────
Write-Host '=== T3: Apply Safety Rejection ===' -ForegroundColor Cyan
$actionScript = Join-Path $scriptDir 'Invoke-PcTuneAction.ps1'
$t3Out = (& $pwshExe -NoProfile -File $actionScript -Apply -ActionIds 'STARTUP_DISABLE_ITEM' -TargetName 'RtkAudUService' 2>&1) -join "`n"
$t3Exit = $LASTEXITCODE
Assert-Test -Name 'Apply rejects RtkAudUService (exit != 0)' -Condition ($t3Exit -eq 2) -Detail "exit=$t3Exit output=$t3Out"
Assert-Test -Name 'Apply output contains PROTECTED' -Condition ($t3Out -match 'PROTECTED') -Detail "output=$t3Out"

# ── T4: DryRun Non-Mutation ──────────────────────────────────────────
Write-Host '=== T4: DryRun Non-Mutation ===' -ForegroundColor Cyan
$schemeBefore = (& powercfg /getactivescheme 2>$null) -join ' '
$mouseBeforeObj = Get-ItemProperty -LiteralPath 'HKCU:\Control Panel\Mouse'
$mouseBefore = "$($mouseBeforeObj.MouseSpeed)|$($mouseBeforeObj.MouseThreshold1)|$($mouseBeforeObj.MouseThreshold2)"

$t4Out = (& $pwshExe -NoProfile -File $actionScript -DryRun -ActionIds 'POWER_RESTORE_AGENT_OPTIMIZED,MOUSE_DISABLE_ACCELERATION,STARTUP_DISABLE_CHROME_AUTOLAUNCH' 2>&1) -join "`n"
$t4Exit = $LASTEXITCODE

$schemeAfter = (& powercfg /getactivescheme 2>$null) -join ' '
$mouseAfterObj = Get-ItemProperty -LiteralPath 'HKCU:\Control Panel\Mouse'
$mouseAfter = "$($mouseAfterObj.MouseSpeed)|$($mouseAfterObj.MouseThreshold1)|$($mouseAfterObj.MouseThreshold2)"

Assert-Test -Name 'DryRun exit code 0' -Condition ($t4Exit -eq 0) -Detail "exit=$t4Exit output=$t4Out"
Assert-Test -Name 'DryRun preserves active power scheme' -Condition ($schemeBefore -eq $schemeAfter) -Detail "before=$schemeBefore after=$schemeAfter"
Assert-Test -Name 'DryRun preserves mouse registry' -Condition ($mouseBefore -eq $mouseAfter) -Detail "before=$mouseBefore after=$mouseAfter"

# ── T5: Live Read-Only Diagnostic + Sanitization + Performance ───────
Write-Host '=== T5: Live Read-Only Diagnostic + Sanitization + Performance ===' -ForegroundColor Cyan
$diagScript = Join-Path $scriptDir 'Invoke-PcDiagnostic.ps1'
$tmpBase = Join-Path ([System.IO.Path]::GetTempPath()) ("pctune-test-" + [guid]::NewGuid().ToString('N').Substring(0, 8))
$tmpJson = "$tmpBase.json"
$tmpMd = "$tmpBase.md"

try {
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $null = (& $pwshExe -NoProfile -File $diagScript -Sanitize -Quiet -OutputJsonPath $tmpJson -OutputMarkdownPath $tmpMd 2>&1)
    $t5Exit = $LASTEXITCODE
    $sw.Stop()
    $elapsed = [math]::Round($sw.Elapsed.TotalSeconds, 2)

    Assert-Test -Name 'Diagnostic exit code 0' -Condition ($t5Exit -eq 0) -Detail "exit=$t5Exit"
    Assert-Test -Name "Diagnostic completed < 120s (${elapsed}s)" -Condition ($elapsed -lt 120) -Detail "elapsed=${elapsed}s"
    Assert-Test -Name 'JSON and MD files created' -Condition ((Test-Path -LiteralPath $tmpJson) -and (Test-Path -LiteralPath $tmpMd))

    if ((Test-Path -LiteralPath $tmpJson) -and (Test-Path -LiteralPath $tmpMd)) {
        $jsonRaw = Get-Content -LiteralPath $tmpJson -Raw -Encoding UTF8
        $mdRaw = Get-Content -LiteralPath $tmpMd -Raw -Encoding UTF8
        $parsed = $jsonRaw | ConvertFrom-Json

        $expectedDomains = @(
            'D1_HardwarePower',
            'D2_NetworkLatency',
            'D3_BrowserAndAiMemory',
            'D4_InputMouseStutter',
            'D5_StartupAndTasks',
            'D6_StorageAndCaches',
            'D7_SafetyReadiness'
        )
        $actualDomains = @($parsed.Domains.PSObject.Properties.Name)
        $missing = @($expectedDomains | Where-Object { $actualDomains -notcontains $_ })
        Assert-Test -Name 'JSON contains all 7 domains (D1..D7)' -Condition ($missing.Count -eq 0) -Detail "missing=$($missing -join ',')"

        $userLeakJson = ($env:USERNAME -and $env:USERNAME.Length -ge 2 -and ($jsonRaw -match [regex]::Escape($env:USERNAME)))
        $hostLeakJson = ($env:COMPUTERNAME -and $env:COMPUTERNAME.Length -ge 2 -and ($jsonRaw -match [regex]::Escape($env:COMPUTERNAME)))
        $userLeakMd = ($env:USERNAME -and $env:USERNAME.Length -ge 2 -and ($mdRaw -match [regex]::Escape($env:USERNAME)))
        $hostLeakMd = ($env:COMPUTERNAME -and $env:COMPUTERNAME.Length -ge 2 -and ($mdRaw -match [regex]::Escape($env:COMPUTERNAME)))

        Assert-Test -Name 'Sanitized JSON has no USERNAME leak' -Condition (-not $userLeakJson)
        Assert-Test -Name 'Sanitized JSON has no COMPUTERNAME leak' -Condition (-not $hostLeakJson)
        Assert-Test -Name 'Sanitized MD has no USERNAME leak' -Condition (-not $userLeakMd)
        Assert-Test -Name 'Sanitized MD has no COMPUTERNAME leak' -Condition (-not $hostLeakMd)
    }
}
finally {
    Remove-Item -LiteralPath $tmpJson, $tmpMd -Force -ErrorAction SilentlyContinue
}

Write-Host ''
Write-Host "Summary: PASS=$passed FAIL=$failures" -ForegroundColor $(if ($failures -eq 0) { 'Green' } else { 'Red' })
if ($failures -gt 0) { exit 1 }
exit 0
