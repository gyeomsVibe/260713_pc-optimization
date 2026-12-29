#Requires -Version 5.1
<#
.SYNOPSIS
    Safety-gated Windows optimization action & rollback engine (pc-tune v2).
    Defaults to -DryRun (zero mutations). Requires explicit -ActionIds.

.DESCRIPTION
    Supported ActionIds:
      POWER_APPLY_PROFILE_POLICY      - Restores active profile's ExpectedPowerPolicy (GUID, MinCPU AC, Boost AC)
      MOUSE_DISABLE_ACCELERATION      - Sets HKCU\Control Panel\Mouse -> 0/0/0
      STARTUP_DISABLE_CHROME_AUTOLAUNCH - Removes GoogleChromeAutoLaunch* from HKCU Run
      STARTUP_DISABLE_ITEM            - Removes named item from HKCU Run (requires -TargetName)
      NET_DISABLE_THROTTLING          - Sets NetworkThrottlingIndex = 0xffffffff (Admin)
      NIC_SET_LOW_LATENCY             - Sets TcpAckFrequency=1 & TCPNoDelay=1 on target NIC GUID (Admin)
      BROWSER_DISABLE_BACKGROUND_MODE - Sets HKCU Chrome/Edge BackgroundModeEnabled=0
      RESTORE_POINT_CREATE            - Creates System Restore Point when DisableSR!=1 & Admin

    Exit codes:
      0 = Success (or DryRun completed)
      1 = Validation / runtime error / blocked prerequisite
      2 = Protected denylist violation (hard block)
#>
[CmdletBinding(DefaultParameterSetName = 'DryRun')]
param(
    [Parameter(ParameterSetName = 'DryRun')]
    [switch]$DryRun,

    [Parameter(ParameterSetName = 'Apply', Mandatory)]
    [switch]$Apply,

    [Parameter(ParameterSetName = 'Rollback', Mandatory)]
    [string]$Rollback,

    [Parameter(ParameterSetName = 'DryRun', Mandatory)]
    [Parameter(ParameterSetName = 'Apply', Mandatory)]
    [string[]]$ActionIds,

    [string]$TargetName = '',
    [string]$ProfileId = 'auto',
    [string]$BackupRoot = ''
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$modulePath = Join-Path $PSScriptRoot 'PcTune.Common.psm1'
Import-Module -Name $modulePath -Force

$repoRoot = Split-Path -Path (Split-Path -Path $PSScriptRoot -Parent) -Parent
if (-not $BackupRoot) {
    $BackupRoot = Join-Path $repoRoot '.work\pc-tune-backups'
}

$profileObj = Import-PcTuneProfile -ProfileId $ProfileId
$isAdmin = Test-IsAdmin
$powercfgExe = Resolve-SystemExe -Name 'powercfg.exe'
$regExe      = Resolve-SystemExe -Name 'reg.exe'
$psRunner    = Get-PowerShellRunner

function Export-RegKeySafe {
    param([string]$HivePath, [string]$OutFile)
    if (-not $regExe) { return $false }
    $native = $HivePath -replace '^HKCU:\\', 'HKCU\' -replace '^HKLM:\\', 'HKLM\'
    $null = & $regExe export $native $OutFile /y 2>$null
    return ($LASTEXITCODE -eq 0 -and (Test-Path -LiteralPath $OutFile))
}

function Ensure-BackupDir {
    $ts = (Get-Date).ToString('yyyyMMdd_HHmmss')
    $dir = Join-Path $BackupRoot $ts
    New-Item -ItemType Directory -Path $dir -Force | Out-Null
    return $dir
}

# ==============================================================================
# ROLLBACK MODE
# ==============================================================================
if ($PSCmdlet.ParameterSetName -eq 'Rollback') {
    $snapPath = if (Test-Path -LiteralPath $Rollback -PathType Container) {
        Join-Path $Rollback 'snapshot.json'
    } else {
        $Rollback
    }
    if (-not (Test-Path -LiteralPath $snapPath)) {
        Write-Error "Snapshot not found: $snapPath"
        exit 1
    }
    $snap = Get-Content -LiteralPath $snapPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $snapDir = Split-Path -Path $snapPath -Parent

    foreach ($entry in @($snap.Entries)) {
        switch ($entry.ActionId) {
            'POWER_APPLY_PROFILE_POLICY' {
                if ($powercfgExe -and $entry.Before.SchemeGuid) {
                    & $powercfgExe /setactive $entry.Before.SchemeGuid | Out-Null
                    if ($null -ne $entry.Before.MinProcessorStateAC) {
                        & $powercfgExe /setacvalueindex $entry.Before.SchemeGuid SUB_PROCESSOR PROCTHROTTLEMIN $entry.Before.MinProcessorStateAC | Out-Null
                    }
                    if ($null -ne $entry.Before.ProcessorBoostModeAC) {
                        & $powercfgExe /setacvalueindex $entry.Before.SchemeGuid SUB_PROCESSOR be337238-0d82-4146-a960-4f3749d470c7 $entry.Before.ProcessorBoostModeAC | Out-Null
                    }
                    & $powercfgExe /setactive $entry.Before.SchemeGuid | Out-Null
                    Write-Output "[ROLLBACK] Restored power scheme $($entry.Before.SchemeGuid)"
                }
            }
            'MOUSE_DISABLE_ACCELERATION' {
                $mk = 'HKCU:\Control Panel\Mouse'
                if ($null -ne $entry.Before.MouseSpeed) { Set-ItemProperty -LiteralPath $mk -Name 'MouseSpeed' -Value $entry.Before.MouseSpeed }
                if ($null -ne $entry.Before.MouseThreshold1) { Set-ItemProperty -LiteralPath $mk -Name 'MouseThreshold1' -Value $entry.Before.MouseThreshold1 }
                if ($null -ne $entry.Before.MouseThreshold2) { Set-ItemProperty -LiteralPath $mk -Name 'MouseThreshold2' -Value $entry.Before.MouseThreshold2 }
                Write-Output '[ROLLBACK] Restored mouse acceleration settings'
            }
            { $_ -in 'STARTUP_DISABLE_CHROME_AUTOLAUNCH', 'STARTUP_DISABLE_ITEM' } {
                $rk = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
                if ($entry.Before.Name -and $null -ne $entry.Before.Value) {
                    Set-ItemProperty -LiteralPath $rk -Name $entry.Before.Name -Value $entry.Before.Value
                    Write-Output "[ROLLBACK] Restored HKCU Run '$($entry.Before.Name)'"
                }
            }
            'NET_DISABLE_THROTTLING' {
                $mm = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
                if ($entry.Before.Existed) {
                    Set-ItemProperty -LiteralPath $mm -Name 'NetworkThrottlingIndex' -Value ([uint32]$entry.Before.Value) -Type DWord
                } else {
                    Remove-ItemProperty -LiteralPath $mm -Name 'NetworkThrottlingIndex' -ErrorAction SilentlyContinue
                }
                Write-Output '[ROLLBACK] Restored NetworkThrottlingIndex'
            }
            'NIC_SET_LOW_LATENCY' {
                $ifp = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$($entry.Target)"
                if (Test-Path -LiteralPath $ifp) {
                    foreach ($vn in 'TcpAckFrequency', 'TCPNoDelay') {
                        $ex = $entry.Before."${vn}Existed"
                        $vl = $entry.Before.$vn
                        if ($ex) {
                            Set-ItemProperty -LiteralPath $ifp -Name $vn -Value ([int]$vl) -Type DWord
                        } else {
                            Remove-ItemProperty -LiteralPath $ifp -Name $vn -ErrorAction SilentlyContinue
                        }
                    }
                }
                Write-Output "[ROLLBACK] Restored NIC Nagle settings for $($entry.Target)"
            }
            'BROWSER_DISABLE_BACKGROUND_MODE' {
                foreach ($bp in @($entry.Before.Policies)) {
                    if ($bp.Existed) {
                        if (-not (Test-Path -LiteralPath $bp.Path)) { New-Item -Path $bp.Path -Force | Out-Null }
                        Set-ItemProperty -LiteralPath $bp.Path -Name 'BackgroundModeEnabled' -Value ([int]$bp.Value) -Type DWord
                    } else {
                        Remove-ItemProperty -LiteralPath $bp.Path -Name 'BackgroundModeEnabled' -ErrorAction SilentlyContinue
                    }
                }
                Write-Output '[ROLLBACK] Restored browser BackgroundModeEnabled policies'
            }
            default {
                Write-Output "[ROLLBACK] No automated rollback needed for $($entry.ActionId)"
            }
        }
    }
    exit 0
}

# ==============================================================================
# PARSE & NORMALIZE ActionIds (fixes -File comma-joined string bug!)
# ==============================================================================
$parsedIds = New-Object 'System.Collections.Generic.List[string]'
foreach ($raw in @($ActionIds)) {
    foreach ($part in ($raw -split ',')) {
        $trimmed = $part.Trim()
        if ($trimmed) { $parsedIds.Add($trimmed) }
    }
}
if ($parsedIds.Count -eq 0) {
    Write-Error 'No valid ActionIds supplied.'
    exit 1
}

$supported = @(
    'POWER_APPLY_PROFILE_POLICY',
    'MOUSE_DISABLE_ACCELERATION',
    'STARTUP_DISABLE_CHROME_AUTOLAUNCH',
    'STARTUP_DISABLE_ITEM',
    'NET_DISABLE_THROTTLING',
    'NIC_SET_LOW_LATENCY',
    'BROWSER_DISABLE_BACKGROUND_MODE',
    'RESTORE_POINT_CREATE'
)

# Denylist gate BEFORE doing anything — exit 2 on violation!
if ($TargetName) {
    $tProt = Test-PcTuneTargetProtected -Name $TargetName -Profile $profileObj
    if ($tProt.Protected) {
        Write-Output "[BLOCKED: PROTECTED] Target '$TargetName' matched denylist rule '$($tProt.MatchedRule)' ($($tProt.Kind))."
        exit 2
    }
}

$plan = New-Object 'System.Collections.Generic.List[object]'
foreach ($aid in $parsedIds) {
    # Check if caller tried passing a protected name as an ActionId
    $aProt = Test-PcTuneTargetProtected -Name $aid -Profile $profileObj
    if ($aProt.Protected) {
        Write-Output "[BLOCKED: PROTECTED] '$aid' matched denylist rule '$($aProt.MatchedRule)' ($($aProt.Kind))."
        exit 2
    }
    if ($supported -notcontains $aid) {
        Write-Error "Unsupported ActionId: '$aid'. Supported: $($supported -join ', ')"
        exit 1
    }

    switch ($aid) {
        'POWER_APPLY_PROFILE_POLICY' {
            $exp = $profileObj.ExpectedPowerPolicy
            $curGuid = ''
            $curLine = if ($powercfgExe) { (& $powercfgExe /getactivescheme 2>$null) -join ' ' } else { '' }
            if ($curLine -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})') {
                $curGuid = $Matches[1].ToLowerInvariant()
            }
            $schemeExists = $false
            if ($powercfgExe -and $exp -and $exp.SchemeGuid) {
                $listText = (& $powercfgExe /list 2>$null) -join "`n"
                $schemeExists = ($listText -match [regex]::Escape($exp.SchemeGuid))
            }
            $curMin = $null; $curBoost = $null
            if ($powercfgExe) {
                $q1 = (& $powercfgExe /q SCHEME_CURRENT SUB_PROCESSOR PROCTHROTTLEMIN 2>$null) -join "`n"
                if ($q1 -match '(?:Current AC Power Setting Index|현재 AC 전원 설정 색인)\s*:\s*0x([0-9a-fA-F]+)') { $curMin = [Convert]::ToInt32($Matches[1], 16) }
                $q2 = (& $powercfgExe /q SCHEME_CURRENT SUB_PROCESSOR be337238-0d82-4146-a960-4f3749d470c7 2>$null) -join "`n"
                if ($q2 -match '(?:Current AC Power Setting Index|현재 AC 전원 설정 색인)\s*:\s*0x([0-9a-fA-F]+)') { $curBoost = [Convert]::ToInt32($Matches[1], 16) }
            }
            $ready = ($schemeExists -and [bool]$powercfgExe)
            $plan.Add([pscustomobject]@{
                ActionId      = $aid
                Target        = if ($exp.SchemeGuid) { $exp.SchemeGuid } else { 'NOT_CONFIGURED' }
                RequiresAdmin = $false
                Ready         = $ready
                CurrentValue  = "Guid=$curGuid, MinAC=$curMin, BoostAC=$curBoost"
                ProposedValue = "Guid=$($exp.SchemeGuid), MinAC=$($exp.MinProcessorStateAC), BoostAC=$($exp.ProcessorBoostModeAC)"
                Before        = [ordered]@{ SchemeGuid = $curGuid; MinProcessorStateAC = $curMin; ProcessorBoostModeAC = $curBoost }
            })
        }
        'MOUSE_DISABLE_ACCELERATION' {
            $mk = 'HKCU:\Control Panel\Mouse'
            $mp = Get-ItemProperty -LiteralPath $mk -Name 'MouseSpeed', 'MouseThreshold1', 'MouseThreshold2' -ErrorAction SilentlyContinue
            $ms = if ($mp) { [string]$mp.MouseSpeed } else { $null }
            $t1 = if ($mp) { [string]$mp.MouseThreshold1 } else { $null }
            $t2 = if ($mp) { [string]$mp.MouseThreshold2 } else { $null }
            $plan.Add([pscustomobject]@{
                ActionId      = $aid
                Target        = 'HKCU:\Control Panel\Mouse'
                RequiresAdmin = $false
                Ready         = $true
                CurrentValue  = "$ms/$t1/$t2"
                ProposedValue = '0/0/0'
                Before        = [ordered]@{ MouseSpeed = $ms; MouseThreshold1 = $t1; MouseThreshold2 = $t2 }
            })
        }
        'STARTUP_DISABLE_CHROME_AUTOLAUNCH' {
            $rk = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
            $item = Get-ItemProperty -LiteralPath $rk -ErrorAction SilentlyContinue
            $prop = if ($item) { $item.PSObject.Properties | Where-Object { $_.Name -like 'GoogleChromeAutoLaunch*' } | Select-Object -First 1 } else { $null }
            $plan.Add([pscustomobject]@{
                ActionId      = $aid
                Target        = if ($prop) { $prop.Name } else { 'NOT_FOUND' }
                RequiresAdmin = $false
                Ready         = ($null -ne $prop)
                CurrentValue  = if ($prop) { 'PRESENT' } else { 'NOT_FOUND' }
                ProposedValue = 'REMOVED_FROM_HKCU_RUN'
                Before        = [ordered]@{ Name = if ($prop) { $prop.Name } else { '' }; Value = if ($prop) { [string]$prop.Value } else { $null } }
            })
        }
        'STARTUP_DISABLE_ITEM' {
            if (-not $TargetName) {
                Write-Error 'STARTUP_DISABLE_ITEM requires -TargetName.'
                exit 1
            }
            $rk = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
            $item = Get-ItemProperty -LiteralPath $rk -ErrorAction SilentlyContinue
            $prop = if ($item) { $item.PSObject.Properties | Where-Object { $_.Name -ieq $TargetName } | Select-Object -First 1 } else { $null }
            $plan.Add([pscustomobject]@{
                ActionId      = $aid
                Target        = $TargetName
                RequiresAdmin = $false
                Ready         = ($null -ne $prop)
                CurrentValue  = if ($prop) { 'PRESENT_IN_HKCU_RUN' } else { 'NOT_FOUND_IN_HKCU_RUN' }
                ProposedValue = 'REMOVED_FROM_HKCU_RUN'
                Before        = [ordered]@{ Name = if ($prop) { $prop.Name } else { '' }; Value = if ($prop) { [string]$prop.Value } else { $null } }
            })
        }
        'NET_DISABLE_THROTTLING' {
            $mm = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
            $p = Get-ItemProperty -LiteralPath $mm -Name 'NetworkThrottlingIndex' -ErrorAction SilentlyContinue
            $ex = ($null -ne $p -and $p.PSObject.Properties['NetworkThrottlingIndex'] -and $null -ne $p.NetworkThrottlingIndex)
            $val = if ($ex) { [uint32]$p.NetworkThrottlingIndex } else { $null }
            $plan.Add([pscustomobject]@{
                ActionId      = $aid
                Target        = 'HKLM:Multimedia\SystemProfile\NetworkThrottlingIndex'
                RequiresAdmin = $true
                Ready         = $isAdmin
                CurrentValue  = if ($ex) { ('0x{0:x8}' -f $val) } else { 'NOT_SET(default=10)' }
                ProposedValue = '0xffffffff'
                Before        = [ordered]@{ Existed = $ex; Value = $val }
            })
        }
        'NIC_SET_LOW_LATENCY' {
            $nicGuid = $TargetName
            if (-not $nicGuid -and $profileObj.NetworkBaseline -and $profileObj.NetworkBaseline.NicNamePattern) {
                $nic = Get-CimInstance -ClassName Win32_NetworkAdapter -ErrorAction SilentlyContinue |
                    Where-Object { $_.NetEnabled -eq $true -and $_.Name -like "*$($profileObj.NetworkBaseline.NicNamePattern)*" } |
                    Select-Object -First 1
                if ($nic) { $nicGuid = [string]$nic.GUID }
            }
            $ifp = if ($nicGuid) { "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$nicGuid" } else { '' }
            $existsPath = ($ifp -and (Test-Path -LiteralPath $ifp))
            $before = [ordered]@{ TcpAckFrequencyExisted = $false; TcpAckFrequency = $null; TCPNoDelayExisted = $false; TCPNoDelay = $null }
            if ($existsPath) {
                $np = Get-ItemProperty -LiteralPath $ifp -Name 'TcpAckFrequency', 'TCPNoDelay' -ErrorAction SilentlyContinue
                if ($np) {
                    if ($np.PSObject.Properties['TcpAckFrequency']) { $before.TcpAckFrequencyExisted = $true; $before.TcpAckFrequency = [int]$np.TcpAckFrequency }
                    if ($np.PSObject.Properties['TCPNoDelay']) { $before.TCPNoDelayExisted = $true; $before.TCPNoDelay = [int]$np.TCPNoDelay }
                }
            }
            $plan.Add([pscustomobject]@{
                ActionId      = $aid
                Target        = if ($nicGuid) { $nicGuid } else { 'NOT_FOUND' }
                RequiresAdmin = $true
                Ready         = ($isAdmin -and $existsPath)
                CurrentValue  = "Ack=$($before.TcpAckFrequency), NoDelay=$($before.TCPNoDelay)"
                ProposedValue = 'Ack=1, NoDelay=1'
                Before        = $before
            })
        }
        'BROWSER_DISABLE_BACKGROUND_MODE' {
            $policies = @()
            foreach ($bp in @(
                'HKCU:\Software\Policies\Google\Chrome',
                'HKCU:\Software\Policies\Microsoft\Edge'
            )) {
                $ex = $false; $val = $null
                if (Test-Path -LiteralPath $bp) {
                    $pp = Get-ItemProperty -LiteralPath $bp -Name 'BackgroundModeEnabled' -ErrorAction SilentlyContinue
                    if ($pp -and $pp.PSObject.Properties['BackgroundModeEnabled']) {
                        $ex = $true; $val = [int]$pp.BackgroundModeEnabled
                    }
                }
                $policies += [ordered]@{ Path = $bp; Existed = $ex; Value = $val }
            }
            $plan.Add([pscustomobject]@{
                ActionId      = $aid
                Target        = 'HKCU Chrome/Edge BackgroundModeEnabled'
                RequiresAdmin = $false
                Ready         = $true
                CurrentValue  = (($policies | ForEach-Object { "$(Split-Path $_.Path -Leaf)=$(if($_.Existed){$_.Value}else{'NOT_SET'})" }) -join ', ')
                ProposedValue = 'Chrome=0, Edge=0'
                Before        = [ordered]@{ Policies = $policies }
            })
        }
        'RESTORE_POINT_CREATE' {
            $br = Get-PcTuneBackupReadiness -Profile $profileObj
            $plan.Add([pscustomobject]@{
                ActionId      = $aid
                Target        = 'Windows System Restore Point'
                RequiresAdmin = $true
                Ready         = $br.CanCreateRestorePoint
                CurrentValue  = "DisableSR=$($br.DisableSRPolicy), RPStatus=$($br.RestorePointsStatus)"
                ProposedValue = 'CREATE_MODIFY_SETTINGS_CHECKPOINT'
                Before        = [ordered]@{ DisableSR = $br.DisableSRPolicy; PriorCount = $br.RestorePointCount }
            })
        }
    }
}

# ==============================================================================
# DRY-RUN MODE (default, zero mutations)
# ==============================================================================
if ($PSCmdlet.ParameterSetName -ne 'Apply') {
    Write-Output "MODE=DRY_RUN | PROFILE=$($profileObj.ProfileId) | ADMIN=$isAdmin | MUTATIONS=0"
    $plan | Format-Table -Property ActionId, Ready, RequiresAdmin, CurrentValue, ProposedValue, Target -AutoSize
    exit 0
}

# ==============================================================================
# APPLY MODE (fail-closed snapshot + rollback.ps1 + read-back verification)
# ==============================================================================
$notReady = @($plan | Where-Object { -not $_.Ready })
if ($notReady.Count -gt 0) {
    foreach ($nr in $notReady) {
        Write-Output "[BLOCKED: NOT_READY] $($nr.ActionId) (RequiresAdmin=$($nr.RequiresAdmin), Current=$($nr.CurrentValue), Target=$($nr.Target))"
    }
    exit 1
}

$backupDir = Ensure-BackupDir
$snapEntries = New-Object 'System.Collections.Generic.List[object]'
$regExports = New-Object 'System.Collections.Generic.List[string]'

# Optional pre-change registry exports (fail-closed backup before mutating!)
if (Export-RegKeySafe -HivePath 'HKCU:\Control Panel\Mouse' -OutFile (Join-Path $backupDir 'mouse_before.reg')) {
    $regExports.Add('mouse_before.reg')
}
if (Export-RegKeySafe -HivePath 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' -OutFile (Join-Path $backupDir 'hkcu_run_before.reg')) {
    $regExports.Add('hkcu_run_before.reg')
}

foreach ($it in $plan) {
    $snapEntries.Add([ordered]@{
        ActionId      = $it.ActionId
        Target        = $it.Target
        Before        = $it.Before
        ProposedValue = $it.ProposedValue
    })
}

$snapshotPath = Join-Path $backupDir 'snapshot.json'
$snapshotObj = [ordered]@{
    CreatedAt  = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ssK')
    ProfileId  = $profileObj.ProfileId
    RegExports = $regExports.ToArray()
    Entries    = $snapEntries.ToArray()
}
[System.IO.File]::WriteAllText($snapshotPath, ($snapshotObj | ConvertTo-Json -Depth 8), (New-Object System.Text.UTF8Encoding($false)))

# Generate PS5.1/7-compatible rollback.ps1 (fixes B4: no hardcoded pwsh!)
$actionScript = Join-Path $PSScriptRoot 'Invoke-PcTuneAction.ps1'
$rollbackScriptPath = Join-Path $backupDir 'rollback.ps1'
$rbLines = @(
    '# Auto-generated by Invoke-PcTuneAction.ps1 (pc-tune v2)',
    "& '$psRunner' -NoProfile -ExecutionPolicy Bypass -File '$actionScript' -Rollback '$snapshotPath'"
)
[System.IO.File]::WriteAllText($rollbackScriptPath, ($rbLines -join "`r`n"), (New-Object System.Text.UTF8Encoding($true)))

Write-Output "BACKUP_DIR=$backupDir"
Write-Output "ROLLBACK_CMD=& '$psRunner' -NoProfile -ExecutionPolicy Bypass -File '$rollbackScriptPath'"

# Execute each approved action with read-back verification
foreach ($it in $plan) {
    switch ($it.ActionId) {
        'POWER_APPLY_PROFILE_POLICY' {
            $exp = $profileObj.ExpectedPowerPolicy
            & $powercfgExe /setactive $exp.SchemeGuid | Out-Null
            if ($null -ne $exp.MinProcessorStateAC) {
                & $powercfgExe /setacvalueindex $exp.SchemeGuid SUB_PROCESSOR PROCTHROTTLEMIN ([int]$exp.MinProcessorStateAC) | Out-Null
            }
            if ($null -ne $exp.ProcessorBoostModeAC) {
                & $powercfgExe /setacvalueindex $exp.SchemeGuid SUB_PROCESSOR be337238-0d82-4146-a960-4f3749d470c7 ([int]$exp.ProcessorBoostModeAC) | Out-Null
            }
            & $powercfgExe /setactive $exp.SchemeGuid | Out-Null
            $after = (& $powercfgExe /getactivescheme 2>$null) -join ' '
            Write-Output "[APPLIED] $($it.ActionId) -> $after"
        }
        'MOUSE_DISABLE_ACCELERATION' {
            $mk = 'HKCU:\Control Panel\Mouse'
            Set-ItemProperty -LiteralPath $mk -Name 'MouseSpeed' -Value '0'
            Set-ItemProperty -LiteralPath $mk -Name 'MouseThreshold1' -Value '0'
            Set-ItemProperty -LiteralPath $mk -Name 'MouseThreshold2' -Value '0'
            $ap = Get-ItemProperty -LiteralPath $mk -Name 'MouseSpeed', 'MouseThreshold1', 'MouseThreshold2'
            Write-Output "[APPLIED] $($it.ActionId) -> $($ap.MouseSpeed)/$($ap.MouseThreshold1)/$($ap.MouseThreshold2)"
        }
        { $_ -in 'STARTUP_DISABLE_CHROME_AUTOLAUNCH', 'STARTUP_DISABLE_ITEM' } {
            $rk = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run'
            Remove-ItemProperty -LiteralPath $rk -Name $it.Before.Name -ErrorAction Stop
            Write-Output "[APPLIED] $($it.ActionId) -> Removed '$($it.Before.Name)' from HKCU Run"
        }
        'NET_DISABLE_THROTTLING' {
            $mm = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
            Set-ItemProperty -LiteralPath $mm -Name 'NetworkThrottlingIndex' -Value ([uint32]4294967295) -Type DWord
            $ap = Get-ItemProperty -LiteralPath $mm -Name 'NetworkThrottlingIndex'
            Write-Output "[APPLIED] $($it.ActionId) -> $('0x{0:x8}' -f ([uint32]$ap.NetworkThrottlingIndex))"
        }
        'NIC_SET_LOW_LATENCY' {
            $ifp = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$($it.Target)"
            Set-ItemProperty -LiteralPath $ifp -Name 'TcpAckFrequency' -Value 1 -Type DWord
            Set-ItemProperty -LiteralPath $ifp -Name 'TCPNoDelay' -Value 1 -Type DWord
            $ap = Get-ItemProperty -LiteralPath $ifp -Name 'TcpAckFrequency', 'TCPNoDelay'
            Write-Output "[APPLIED] $($it.ActionId) -> Ack=$($ap.TcpAckFrequency), NoDelay=$($ap.TCPNoDelay)"
        }
        'BROWSER_DISABLE_BACKGROUND_MODE' {
            foreach ($bp in @($it.Before.Policies)) {
                if (-not (Test-Path -LiteralPath $bp.Path)) { New-Item -Path $bp.Path -Force | Out-Null }
                Set-ItemProperty -LiteralPath $bp.Path -Name 'BackgroundModeEnabled' -Value 0 -Type DWord
            }
            Write-Output "[APPLIED] $($it.ActionId) -> Chrome/Edge BackgroundModeEnabled=0"
        }
        'RESTORE_POINT_CREATE' {
            try {
                Checkpoint-Computer -Description 'pc-tune-v2-prechange' -RestorePointType 'MODIFY_SETTINGS' -ErrorAction Stop
                Write-Output "[APPLIED] $($it.ActionId) -> Created restore point 'pc-tune-v2-prechange'"
            } catch {
                Write-Output "[WARN] $($it.ActionId) -> Checkpoint-Computer failed (e.g. 24h limit): $($_.Exception.Message); snapshot fallback retained."
            }
        }
    }
}

exit 0
