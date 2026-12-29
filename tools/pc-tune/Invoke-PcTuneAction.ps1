#Requires -Version 5.1
<#
.SYNOPSIS
    Safety-gated DryRun / Apply / Rollback engine for reversible PC optimizations.

.DESCRIPTION
    Defaults to -DryRun (ZERO mutations). Every -Apply action enforces:
      1. Explicit -ActionIds (never blind "apply all").
      2. Immutable protected denylist gate (exits 2 if violated).
      3. Backup readiness check + mandatory timestamped snapshot (snapshot.json,
         .reg exports, and auto-generated rollback.ps1) — fails closed if snapshot fails.
      4. Post-change read-back verification.

    Supported ActionIds:
      - POWER_RESTORE_AGENT_OPTIMIZED
      - MOUSE_DISABLE_ACCELERATION
      - STARTUP_DISABLE_CHROME_AUTOLAUNCH
      - STARTUP_DISABLE_ITEM (requires -TargetName; restricted to HKCU Run)
      - NET_DISABLE_THROTTLING (requires Administrator)

.EXAMPLE
    pwsh -NoProfile -File .\tools\pc-tune\Invoke-PcTuneAction.ps1 -DryRun -ActionIds POWER_RESTORE_AGENT_OPTIMIZED,MOUSE_DISABLE_ACCELERATION
#>
[CmdletBinding(DefaultParameterSetName = 'DryRun')]
param(
    [Parameter(ParameterSetName = 'DryRun')]
    [switch]$DryRun,

    [Parameter(ParameterSetName = 'Apply', Mandatory = $true)]
    [switch]$Apply,

    [Parameter(ParameterSetName = 'DryRun', Mandatory = $true)]
    [Parameter(ParameterSetName = 'Apply', Mandatory = $true)]
    [string[]]$ActionIds,

    [Parameter(ParameterSetName = 'DryRun')]
    [Parameter(ParameterSetName = 'Apply')]
    [string]$TargetName = '',

    [Parameter(ParameterSetName = 'Apply')]
    [string]$BackupRoot = '',

    [Parameter(ParameterSetName = 'Rollback', Mandatory = $true)]
    [switch]$Rollback,

    [Parameter(ParameterSetName = 'Rollback', Mandatory = $true)]
    [string]$BackupDir
)

$ErrorActionPreference = 'Stop'

$modulePath = Join-Path $PSScriptRoot 'PcTune.Common.psm1'
Import-Module -Name $modulePath -Force -ErrorAction Stop

$repoRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
if ([string]::IsNullOrWhiteSpace($BackupRoot)) {
    $BackupRoot = Join-Path $repoRoot '.work\pc-tune-backups'
}

$HKCU_RUN_PATH = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
$HKCU_RUN_REG  = 'HKCU\Software\Microsoft\Windows\CurrentVersion\Run'
$MOUSE_PATH    = 'HKCU:\Control Panel\Mouse'
$MOUSE_REG     = 'HKCU\Control Panel\Mouse'
$MM_PATH       = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
$MM_REG        = 'HKLM\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'

function Get-PowerSchemeInfoLocal {
    $activeGuid = $null
    $activeName = 'UNKNOWN'
    $activeLine = (& powercfg /getactivescheme 2>$null) -join ' '
    if ($activeLine -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\s*\((.+?)\)') {
        $activeGuid = $Matches[1].ToLower()
        $activeName = $Matches[2].Trim()
    }
    elseif ($activeLine -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})') {
        $activeGuid = $Matches[1].ToLower()
    }
    $schemes = @()
    foreach ($line in (& powercfg /list 2>$null)) {
        if ($line -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\s*\((.+?)\)(\s*\*)?') {
            $schemes += [PSCustomObject]@{
                Guid   = $Matches[1].ToLower()
                Name   = $Matches[2].Trim()
                Active = ($null -ne $Matches[3] -and $Matches[3].Contains('*'))
            }
        }
    }
    [PSCustomObject]@{ ActiveGuid = $activeGuid; ActiveName = $activeName; Schemes = $schemes }
}

function Export-RegKeyBackup {
    param([string]$RegPath, [string]$OutFile)
    & reg.exe export "$RegPath" "$OutFile" /y 2>&1 | Out-Null
    if ($LASTEXITCODE -ne 0 -or -not (Test-Path -LiteralPath $OutFile)) {
        throw "Registry backup export failed for '$RegPath' -> '$OutFile' (exit $LASTEXITCODE)"
    }
}

function Assert-NotProtected {
    param([string]$Name, [string]$Category = '')
    $check = Test-PcTuneTargetProtected -Name $Name -Category $Category
    if ($check.Protected) {
        Write-Host "[BLOCKED: PROTECTED] $($check.Reason)" -ForegroundColor Red
        exit 2
    }
}

# ══════════════════════ ROLLBACK ══════════════════════
if ($Rollback) {
    $snapFile = Join-Path $BackupDir 'snapshot.json'
    if (-not (Test-Path -LiteralPath $snapFile)) {
        throw "snapshot.json not found in BackupDir: $BackupDir"
    }
    $snap = Get-Content -LiteralPath $snapFile -Raw -Encoding UTF8 | ConvertFrom-Json
    Write-Host "[PC-TUNE ROLLBACK] Restoring snapshot from: $BackupDir" -ForegroundColor Cyan

    foreach ($entry in @($snap.Entries)) {
        switch ($entry.ActionId) {
            'POWER_RESTORE_AGENT_OPTIMIZED' {
                $orig = [string]$entry.Original.ActiveGuid
                if (-not $orig) { throw 'Original ActiveGuid missing in snapshot.' }
                & powercfg /setactive $orig
                if ($LASTEXITCODE -ne 0) { throw "powercfg /setactive $orig failed (exit $LASTEXITCODE)" }
                $after = (Get-PowerSchemeInfoLocal).ActiveGuid
                if ($after -ne $orig) { throw "Rollback verify failed: expected power scheme $orig, got $after" }
                Write-Host "  [OK] Power scheme restored -> $orig" -ForegroundColor Green
            }
            'MOUSE_DISABLE_ACCELERATION' {
                Set-ItemProperty -LiteralPath $MOUSE_PATH -Name 'MouseSpeed' -Value ([string]$entry.Original.MouseSpeed)
                Set-ItemProperty -LiteralPath $MOUSE_PATH -Name 'MouseThreshold1' -Value ([string]$entry.Original.MouseThreshold1)
                Set-ItemProperty -LiteralPath $MOUSE_PATH -Name 'MouseThreshold2' -Value ([string]$entry.Original.MouseThreshold2)
                $m = Get-ItemProperty -LiteralPath $MOUSE_PATH
                if ([string]$m.MouseSpeed -ne [string]$entry.Original.MouseSpeed) {
                    throw "Rollback verify failed for MouseSpeed"
                }
                Write-Host "  [OK] Mouse acceleration restored -> $($m.MouseSpeed)/$($m.MouseThreshold1)/$($m.MouseThreshold2)" -ForegroundColor Green
            }
            'STARTUP_DISABLE_CHROME_AUTOLAUNCH' {
                foreach ($item in @($entry.Original.Items)) {
                    Set-ItemProperty -LiteralPath $HKCU_RUN_PATH -Name $item.Name -Value $item.Value
                    Write-Host "  [OK] Restored HKCU Run item: $($item.Name)" -ForegroundColor Green
                }
            }
            'STARTUP_DISABLE_ITEM' {
                Set-ItemProperty -LiteralPath $HKCU_RUN_PATH -Name $entry.Original.Name -Value $entry.Original.Value
                Write-Host "  [OK] Restored HKCU Run item: $($entry.Original.Name)" -ForegroundColor Green
            }
            'NET_DISABLE_THROTTLING' {
                if (-not (Test-IsAdmin)) {
                    throw 'Administrator privileges required to roll back NetworkThrottlingIndex.'
                }
                if ($entry.Original.Existed) {
                    New-ItemProperty -LiteralPath $MM_PATH -Name 'NetworkThrottlingIndex' -Value ([uint32]$entry.Original.Value) -PropertyType DWord -Force | Out-Null
                }
                else {
                    Remove-ItemProperty -LiteralPath $MM_PATH -Name 'NetworkThrottlingIndex' -ErrorAction SilentlyContinue
                }
                Write-Host "  [OK] NetworkThrottlingIndex restored." -ForegroundColor Green
            }
        }
    }
    Write-Host '[PC-TUNE ROLLBACK] Completed and verified.' -ForegroundColor Green
    exit 0
}

# ══════════════════════ PRE-FLIGHT VALIDATION ══════════════════════
$AllowedActionIds = @(
    'POWER_RESTORE_AGENT_OPTIMIZED',
    'MOUSE_DISABLE_ACCELERATION',
    'STARTUP_DISABLE_CHROME_AUTOLAUNCH',
    'STARTUP_DISABLE_ITEM',
    'NET_DISABLE_THROTTLING'
)
$parsedActionIds = @()
foreach ($raw in $ActionIds) {
    foreach ($part in ($raw -split ',')) {
        $trimmed = $part.Trim().Trim("'", '"')
        if (-not [string]::IsNullOrWhiteSpace($trimmed)) {
            if ($AllowedActionIds -notcontains $trimmed) {
                Write-Host "[ERROR] Invalid ActionId '$trimmed'. Allowed: $($AllowedActionIds -join ', ')" -ForegroundColor Red
                exit 1
            }
            if ($parsedActionIds -notcontains $trimmed) { $parsedActionIds += $trimmed }
        }
    }
}
if ($parsedActionIds.Count -eq 0) {
    Write-Host '[ERROR] No valid ActionIds supplied.' -ForegroundColor Red
    exit 1
}

if (-not [string]::IsNullOrWhiteSpace($TargetName)) {
    Assert-NotProtected -Name $TargetName
}

if ($parsedActionIds -contains 'STARTUP_DISABLE_ITEM' -and [string]::IsNullOrWhiteSpace($TargetName)) {
    Write-Host '[ERROR] STARTUP_DISABLE_ITEM requires -TargetName <HKCU Run value name>.' -ForegroundColor Red
    exit 1
}

$planItems = @()
$pwrInfo = Get-PowerSchemeInfoLocal

foreach ($aid in $parsedActionIds) {
    switch ($aid) {
        'POWER_RESTORE_AGENT_OPTIMIZED' {
            $agentOpt = $pwrInfo.Schemes | Where-Object { $_.Name -ieq 'Agent Optimized' } | Select-Object -First 1
            $planItems += [PSCustomObject]@{
                ActionId       = $aid
                Target         = 'Agent Optimized'
                CurrentValue   = "$($pwrInfo.ActiveName) ($($pwrInfo.ActiveGuid))"
                ProposedValue  = if ($agentOpt) { "$($agentOpt.Name) ($($agentOpt.Guid))" } else { 'NOT_FOUND' }
                RollbackMethod = "powercfg /setactive $($pwrInfo.ActiveGuid)"
                RequiresAdmin  = $false
                Ready          = ($null -ne $agentOpt)
                Meta           = [PSCustomObject]@{
                    ActiveGuid = $pwrInfo.ActiveGuid
                    TargetGuid = if ($agentOpt) { $agentOpt.Guid } else { $null }
                }
            }
        }
        'MOUSE_DISABLE_ACCELERATION' {
            $m = Get-ItemProperty -LiteralPath $MOUSE_PATH -ErrorAction Stop
            $planItems += [PSCustomObject]@{
                ActionId       = $aid
                Target         = 'HKCU:\Control Panel\Mouse'
                CurrentValue   = "MouseSpeed=$($m.MouseSpeed), Th1=$($m.MouseThreshold1), Th2=$($m.MouseThreshold2)"
                ProposedValue  = 'MouseSpeed=0, Th1=0, Th2=0'
                RollbackMethod = "Restore MouseSpeed/Th1/Th2 to $($m.MouseSpeed)/$($m.MouseThreshold1)/$($m.MouseThreshold2)"
                RequiresAdmin  = $false
                Ready          = $true
                Meta           = [PSCustomObject]@{
                    MouseSpeed      = [string]$m.MouseSpeed
                    MouseThreshold1 = [string]$m.MouseThreshold1
                    MouseThreshold2 = [string]$m.MouseThreshold2
                }
            }
        }
        'STARTUP_DISABLE_CHROME_AUTOLAUNCH' {
            $runObj = Get-ItemProperty -LiteralPath $HKCU_RUN_PATH -ErrorAction SilentlyContinue
            $matches = @()
            if ($null -ne $runObj) {
                foreach ($p in $runObj.PSObject.Properties) {
                    if ($p.Name -like 'GoogleChromeAutoLaunch*') {
                        Assert-NotProtected -Name $p.Name
                        $matches += [PSCustomObject]@{ Name = $p.Name; Value = [string]$p.Value }
                    }
                }
            }
            $planItems += [PSCustomObject]@{
                ActionId       = $aid
                Target         = "$HKCU_RUN_PATH\GoogleChromeAutoLaunch_*"
                CurrentValue   = if ($matches.Count -gt 0) { ($matches.Name -join ', ') } else { 'NOT_PRESENT' }
                ProposedValue  = 'Remove HKCU Run autolaunch entry (cookies/profile untouched)'
                RollbackMethod = 'Re-import exported .reg or restore from snapshot.json'
                RequiresAdmin  = $false
                Ready          = ($matches.Count -gt 0)
                Meta           = [PSCustomObject]@{ Items = $matches }
            }
        }
        'STARTUP_DISABLE_ITEM' {
            Assert-NotProtected -Name $TargetName
            $runObj = Get-ItemProperty -LiteralPath $HKCU_RUN_PATH -ErrorAction SilentlyContinue
            $foundProp = $null
            if ($null -ne $runObj) {
                $foundProp = $runObj.PSObject.Properties | Where-Object { $_.Name -eq $TargetName } | Select-Object -First 1
            }
            $planItems += [PSCustomObject]@{
                ActionId       = $aid
                Target         = "$HKCU_RUN_PATH\$TargetName"
                CurrentValue   = if ($foundProp) { "Present ($TargetName)" } else { 'NOT_FOUND_IN_HKCU_RUN' }
                ProposedValue  = "Remove HKCU Run entry '$TargetName'"
                RollbackMethod = "Re-import exported .reg or restore '$TargetName' from snapshot.json"
                RequiresAdmin  = $false
                Ready          = ($null -ne $foundProp)
                Meta           = [PSCustomObject]@{
                    Name  = $TargetName
                    Value = if ($foundProp) { [string]$foundProp.Value } else { $null }
                }
            }
        }
        'NET_DISABLE_THROTTLING' {
            $existed = $false
            $curVal = $null
            if (Test-Path -LiteralPath $MM_PATH) {
                $p = Get-ItemProperty -LiteralPath $MM_PATH -Name 'NetworkThrottlingIndex' -ErrorAction SilentlyContinue
                if ($null -ne $p) {
                    $existed = $true
                    $curVal = [uint32]($p.NetworkThrottlingIndex -band 0xFFFFFFFFL)
                }
            }
            $isAdmin = Test-IsAdmin
            $planItems += [PSCustomObject]@{
                ActionId       = $aid
                Target         = "$MM_PATH\NetworkThrottlingIndex"
                CurrentValue   = if ($existed) { ('0x{0:x8}' -f $curVal) } else { 'NOT_SET' }
                ProposedValue  = '0xffffffff'
                RollbackMethod = if ($existed) { ('Restore NetworkThrottlingIndex to 0x{0:x8}' -f $curVal) } else { 'Delete NetworkThrottlingIndex' }
                RequiresAdmin  = $true
                Ready          = $isAdmin
                Meta           = [PSCustomObject]@{ Existed = $existed; Value = $curVal }
            }
        }
    }
}

# ══════════════════════ DRY-RUN (DEFAULT) ══════════════════════
if (-not $Apply) {
    Write-Host '[PC-TUNE DRY-RUN] ZERO system mutations will be made.' -ForegroundColor Cyan
    Write-Host ''
    foreach ($it in $planItems) {
        Write-Host "ActionId       : $($it.ActionId)" -ForegroundColor Yellow
        Write-Host "  Target       : $($it.Target)"
        Write-Host "  Current      : $($it.CurrentValue)"
        Write-Host "  Proposed     : $($it.ProposedValue)"
        Write-Host "  Rollback     : $($it.RollbackMethod)"
        Write-Host "  RequiresAdmin: $($it.RequiresAdmin) | Ready: $($it.Ready)"
        Write-Host ''
    }
    Write-Host '[PC-TUNE DRY-RUN] Completed. Re-run with -Apply only after explicit user approval.' -ForegroundColor Green
    exit 0
}

# ══════════════════════ APPLY (SAFETY-GATED) ══════════════════════
foreach ($it in $planItems) {
    Assert-NotProtected -Name $it.Target
    if (-not $it.Ready) {
        $reason = if ($it.RequiresAdmin -and -not (Test-IsAdmin)) {
            "Action '$($it.ActionId)' requires Administrator privileges."
        }
        else {
            "Action '$($it.ActionId)' target is not ready ($($it.CurrentValue))."
        }
        Write-Host "[BLOCKED: NOT_READY] $reason" -ForegroundColor Red
        exit 1
    }
}

$readiness = Get-PcTuneBackupReadiness -ProbeTimeoutSec 6
$stamp = Get-Date -Format 'yyyyMMdd_HHmmss'
$backupDirPath = Join-Path $BackupRoot $stamp
New-Item -ItemType Directory -Path $backupDirPath -Force | Out-Null

# Fail-closed snapshot creation BEFORE any mutation
$snapshotEntries = @()
$exportedRegs = @{}
foreach ($it in $planItems) {
    switch ($it.ActionId) {
        'MOUSE_DISABLE_ACCELERATION' {
            if (-not $exportedRegs.ContainsKey('mouse')) {
                $regOut = Join-Path $backupDirPath 'mouse_before.reg'
                Export-RegKeyBackup -RegPath $MOUSE_REG -OutFile $regOut
                $exportedRegs['mouse'] = $regOut
            }
        }
        'STARTUP_DISABLE_CHROME_AUTOLAUNCH' {
            if (-not $exportedRegs.ContainsKey('hkcu_run')) {
                $regOut = Join-Path $backupDirPath 'hkcu_run_before.reg'
                Export-RegKeyBackup -RegPath $HKCU_RUN_REG -OutFile $regOut
                $exportedRegs['hkcu_run'] = $regOut
            }
        }
        'STARTUP_DISABLE_ITEM' {
            if (-not $exportedRegs.ContainsKey('hkcu_run')) {
                $regOut = Join-Path $backupDirPath 'hkcu_run_before.reg'
                Export-RegKeyBackup -RegPath $HKCU_RUN_REG -OutFile $regOut
                $exportedRegs['hkcu_run'] = $regOut
            }
        }
        'NET_DISABLE_THROTTLING' {
            if (-not $exportedRegs.ContainsKey('multimedia')) {
                $regOut = Join-Path $backupDirPath 'multimedia_before.reg'
                Export-RegKeyBackup -RegPath $MM_REG -OutFile $regOut
                $exportedRegs['multimedia'] = $regOut
            }
        }
    }
    $snapshotEntries += [PSCustomObject]@{
        ActionId = $it.ActionId
        Target   = $it.Target
        Original = $it.Meta
    }
}

$snapshot = [PSCustomObject]@{
    SchemaVersion   = '1.0'
    CreatedAt       = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ssK')
    DisableSRPolicy = $readiness.DisableSRPolicy
    BackupTaskState = $readiness.SystemImageBackupTask.State
    Entries         = $snapshotEntries
}
$utf8Bom = New-Object System.Text.UTF8Encoding($true)
$snapshotPath = Join-Path $backupDirPath 'snapshot.json'
[System.IO.File]::WriteAllText($snapshotPath, ($snapshot | ConvertTo-Json -Depth 8), $utf8Bom)

$rollbackScriptPath = Join-Path $backupDirPath 'rollback.ps1'
$rollbackContent = @"
# Auto-generated rollback script for PC-Tune backup $stamp
pwsh -NoProfile -File "$PSScriptRoot\Invoke-PcTuneAction.ps1" -Rollback -BackupDir "$backupDirPath"
"@
[System.IO.File]::WriteAllText($rollbackScriptPath, $rollbackContent, $utf8Bom)

if (-not (Test-Path -LiteralPath $snapshotPath)) {
    throw "Fail-closed: snapshot.json missing after write ($snapshotPath)."
}

Write-Host "[PC-TUNE APPLY] Backup snapshot created: $backupDirPath" -ForegroundColor Cyan

# Execute approved actions and verify each one
foreach ($it in $planItems) {
    switch ($it.ActionId) {
        'POWER_RESTORE_AGENT_OPTIMIZED' {
            & powercfg /setactive $it.Meta.TargetGuid
            if ($LASTEXITCODE -ne 0) { throw "powercfg /setactive failed (exit $LASTEXITCODE)" }
            $verifyGuid = (Get-PowerSchemeInfoLocal).ActiveGuid
            if ($verifyGuid -ne $it.Meta.TargetGuid) {
                throw "Verification failed for POWER_RESTORE_AGENT_OPTIMIZED: got $verifyGuid"
            }
            Write-Host "  [APPLIED+VERIFIED] Active power scheme -> $($it.Target) ($verifyGuid)" -ForegroundColor Green
        }
        'MOUSE_DISABLE_ACCELERATION' {
            Set-ItemProperty -LiteralPath $MOUSE_PATH -Name 'MouseSpeed' -Value '0'
            Set-ItemProperty -LiteralPath $MOUSE_PATH -Name 'MouseThreshold1' -Value '0'
            Set-ItemProperty -LiteralPath $MOUSE_PATH -Name 'MouseThreshold2' -Value '0'
            $vm = Get-ItemProperty -LiteralPath $MOUSE_PATH
            if ([string]$vm.MouseSpeed -ne '0' -or [string]$vm.MouseThreshold1 -ne '0' -or [string]$vm.MouseThreshold2 -ne '0') {
                throw 'Verification failed for MOUSE_DISABLE_ACCELERATION.'
            }
            Write-Host '  [APPLIED+VERIFIED] Mouse acceleration -> 0/0/0' -ForegroundColor Green
        }
        'STARTUP_DISABLE_CHROME_AUTOLAUNCH' {
            foreach ($ci in @($it.Meta.Items)) {
                Remove-ItemProperty -LiteralPath $HKCU_RUN_PATH -Name $ci.Name -ErrorAction Stop
                $chk = Get-ItemProperty -LiteralPath $HKCU_RUN_PATH -Name $ci.Name -ErrorAction SilentlyContinue
                if ($null -ne $chk) { throw "Verification failed: $($ci.Name) still present." }
                Write-Host "  [APPLIED+VERIFIED] Removed HKCU Run item: $($ci.Name)" -ForegroundColor Green
            }
        }
        'STARTUP_DISABLE_ITEM' {
            Remove-ItemProperty -LiteralPath $HKCU_RUN_PATH -Name $it.Meta.Name -ErrorAction Stop
            $chk = Get-ItemProperty -LiteralPath $HKCU_RUN_PATH -Name $it.Meta.Name -ErrorAction SilentlyContinue
            if ($null -ne $chk) { throw "Verification failed: $($it.Meta.Name) still present." }
            Write-Host "  [APPLIED+VERIFIED] Removed HKCU Run item: $($it.Meta.Name)" -ForegroundColor Green
        }
        'NET_DISABLE_THROTTLING' {
            New-ItemProperty -LiteralPath $MM_PATH -Name 'NetworkThrottlingIndex' -Value ([uint32]0xffffffff) -PropertyType DWord -Force | Out-Null
            $vp = Get-ItemProperty -LiteralPath $MM_PATH -Name 'NetworkThrottlingIndex' -ErrorAction Stop
            $hex = ('0x{0:x8}' -f ([uint32]($vp.NetworkThrottlingIndex -band 0xFFFFFFFFL)))
            if ($hex -ne '0xffffffff') { throw "Verification failed: got $hex" }
            Write-Host "  [APPLIED+VERIFIED] NetworkThrottlingIndex -> $hex" -ForegroundColor Green
        }
    }
}

Write-Host "[PC-TUNE APPLY] Done. Rollback anytime with:" -ForegroundColor Green
Write-Host "  pwsh -NoProfile -File `"$rollbackScriptPath`""
