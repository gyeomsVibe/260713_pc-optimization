#Requires -Version 5.1
<#
.SYNOPSIS
    100% Read-Only 7-Domain PC Diagnostic & Priority Report Engine.

.DESCRIPTION
    Collects measured system baselines across 7 domains without changing any
    Windows setting, registry value, service, startup entry, or user file:
      D1_HardwarePower
      D2_NetworkLatency
      D3_BrowserAndAiMemory
      D4_InputMouseStutter
      D5_StartupAndTasks
      D6_StorageAndCaches
      D7_SafetyReadiness

.EXAMPLE
    pwsh -NoProfile -File .\tools\pc-tune\Invoke-PcDiagnostic.ps1 -Sanitize -OutputMarkdownPath .\notebook\00_Project_Management\diagnostic_report_2026-12-29.md
#>
[CmdletBinding()]
param(
    [Parameter(Mandatory = $false)]
    [string]$OutputJsonPath = '',

    [Parameter(Mandatory = $false)]
    [string]$OutputMarkdownPath = '',

    [Parameter(Mandatory = $false)]
    [switch]$Sanitize,

    [Parameter(Mandatory = $false)]
    [int]$ProbeTimeoutSec = 8,

    [Parameter(Mandatory = $false)]
    [switch]$DeepScan,

    [Parameter(Mandatory = $false)]
    [switch]$Quiet
)

$ErrorActionPreference = 'Continue'
$stopwatch = [System.Diagnostics.Stopwatch]::StartNew()

$modulePath = Join-Path $PSScriptRoot 'PcTune.Common.psm1'
Import-Module -Name $modulePath -Force -ErrorAction Stop

$findings = New-Object System.Collections.Generic.List[object]

function Add-Finding {
    param(
        [string]$Id,
        [string]$Domain,
        [ValidateSet('P0_CRITICAL', 'P1_HIGH', 'P2_MEDIUM', 'INFO', 'OK')]
        [string]$Severity,
        [string]$Title,
        [string]$Evidence,
        [string]$RecommendedAction,
        [string]$ActionId = 'NONE',
        [string]$RollbackMethod = 'N/A',
        [bool]$RequiresAdmin = $false
    )
    $findings.Add([PSCustomObject]@{
            Id                = $Id
            Domain            = $Domain
            Severity          = $Severity
            Title             = $Title
            Evidence          = $Evidence
            RecommendedAction = $RecommendedAction
            ActionId          = $ActionId
            RollbackMethod    = $RollbackMethod
            RequiresAdmin     = $RequiresAdmin
        }) | Out-Null
}

function Get-PowerSchemeInfo {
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
    $listLines = & powercfg /list 2>$null
    foreach ($line in $listLines) {
        if ($line -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\s*\((.+?)\)(\s*\*)?') {
            $schemes += [PSCustomObject]@{
                Guid   = $Matches[1].ToLower()
                Name   = $Matches[2].Trim()
                Active = ($null -ne $Matches[3] -and $Matches[3].Contains('*'))
            }
        }
    }

    [PSCustomObject]@{
        ActiveGuid = $activeGuid
        ActiveName = $activeName
        Schemes    = $schemes
    }
}

function Maybe-Sanitize {
    param([string]$Text)
    if ($Sanitize) { return (Protect-SanitizedText -Text $Text) }
    return $Text
}

function Get-DirectorySizeQuick {
    param(
        [string]$Path,
        [int]$TimeoutSeconds = 2,
        [int]$MaxFiles = 5000,
        [switch]$Recursive
    )
    if (-not (Test-Path -LiteralPath $Path)) {
        return [PSCustomObject]@{ Path = $Path; Exists = $false; SizeMB = 0; FileCount = 0; Truncated = $false; Status = 'NOT_FOUND' }
    }
    $sum = [int64]0
    $cnt = 0
    $truncated = $false
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    try {
        $searchOpt = if ($Recursive) { [System.IO.SearchOption]::AllDirectories } else { [System.IO.SearchOption]::TopDirectoryOnly }
        if ($Recursive) {
            $enumOpts = New-Object System.IO.EnumerationOptions
            $enumOpts.RecurseSubdirectories = $true
            $enumOpts.IgnoreInaccessible = $true
            $enumOpts.AttributesToSkip = [System.IO.FileAttributes]::ReparsePoint
            $enumerable = [System.IO.DirectoryInfo]::new($Path).EnumerateFiles('*', $enumOpts)
        }
        else {
            $enumerable = [System.IO.DirectoryInfo]::new($Path).EnumerateFiles('*', $searchOpt)
        }
        foreach ($fi in $enumerable) {
            $sum += $fi.Length
            $cnt++
            if ($cnt -ge $MaxFiles -or $sw.Elapsed.TotalSeconds -ge $TimeoutSeconds) {
                $truncated = $true
                break
            }
        }
        $status = if ($Recursive) {
            if ($truncated) { 'ESTIMATED_TRUNCATED' } else { 'MEASURED' }
        }
        else {
            if ($truncated) { 'TOP_LEVEL_FAST_TRUNCATED' } else { 'TOP_LEVEL_FAST' }
        }
        return [PSCustomObject]@{
            Path      = $Path
            Exists    = $true
            SizeMB    = [math]::Round($sum / 1MB, 1)
            FileCount = $cnt
            Truncated = $truncated
            Status    = $status
        }
    }
    catch {
        return [PSCustomObject]@{
            Path      = $Path
            Exists    = $true
            SizeMB    = [math]::Round($sum / 1MB, 1)
            FileCount = $cnt
            Truncated = $true
            Status    = "PARTIAL: $($_.Exception.Message)"
        }
    }
    finally {
        $sw.Stop()
    }
}

if (-not $Quiet) {
    Write-Host '[PC-TUNE] Running read-only 7-domain diagnostic...' -ForegroundColor Cyan
}

# ── D1: Hardware & Power ─────────────────────────────────────────────
$cs = Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue
$os = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue
$cpu = Get-CimInstance Win32_Processor -ErrorAction SilentlyContinue | Select-Object -First 1
$gpus = @(Get-CimInstance Win32_VideoController -ErrorAction SilentlyContinue | ForEach-Object {
        [PSCustomObject]@{
            Name          = $_.Name
            DriverVersion = $_.DriverVersion
            Status        = $_.Status
        }
    })

$totalRamGB = if ($os) { [math]::Round($os.TotalVisibleMemorySize / 1MB, 2) } else { 0 }
$freeRamGB = if ($os) { [math]::Round($os.FreePhysicalMemory / 1MB, 2) } else { 0 }
$usedRamGB = [math]::Round($totalRamGB - $freeRamGB, 2)
$ramUsedPct = if ($totalRamGB -gt 0) { [math]::Round(($usedRamGB / $totalRamGB) * 100, 1) } else { 0 }

$pagefileSettings = @(Get-CimInstance Win32_PageFileSetting -ErrorAction SilentlyContinue | ForEach-Object {
        [PSCustomObject]@{
            Name        = $_.Name
            InitialMB   = $_.InitialSize
            MaximumMB   = $_.MaximumSize
        }
    })

$powerInfo = Get-PowerSchemeInfo
$agentOptScheme = $powerInfo.Schemes | Where-Object { $_.Name -ieq 'Agent Optimized' } | Select-Object -First 1
$throttleStopProc = Get-Process -Name 'ThrottleStop' -ErrorAction SilentlyContinue

$d1 = [PSCustomObject]@{
    Manufacturer         = if ($cs) { $cs.Manufacturer } else { 'UNKNOWN' }
    Model                = if ($cs) { $cs.Model } else { 'UNKNOWN' }
    OsCaption            = if ($os) { $os.Caption } else { 'UNKNOWN' }
    OsBuild              = if ($os) { $os.BuildNumber } else { 'UNKNOWN' }
    CpuName              = if ($cpu) { $cpu.Name.Trim() } else { 'UNKNOWN' }
    CpuCores             = if ($cpu) { $cpu.NumberOfCores } else { 0 }
    CpuLogical           = if ($cpu) { $cpu.NumberOfLogicalProcessors } else { 0 }
    CpuLoadPct           = if ($cpu) { $cpu.LoadPercentage } else { $null }
    CpuCurrentMHz        = if ($cpu) { $cpu.CurrentClockSpeed } else { $null }
    CpuMaxMHz            = if ($cpu) { $cpu.MaxClockSpeed } else { $null }
    RamTotalGB           = $totalRamGB
    RamUsedGB            = $usedRamGB
    RamFreeGB            = $freeRamGB
    RamUsedPct           = $ramUsedPct
    PagefileAutoManaged  = if ($cs) { [bool]$cs.AutomaticManagedPagefile } else { $null }
    PagefileSettings     = $pagefileSettings
    ActivePowerScheme    = $powerInfo.ActiveName
    ActivePowerGuid      = $powerInfo.ActiveGuid
    AvailableSchemes     = $powerInfo.Schemes
    ThrottleStopRunning  = [bool]$throttleStopProc
    Gpus                 = $gpus
}

if ($null -ne $agentOptScheme -and -not $agentOptScheme.Active) {
    Add-Finding -Id 'D1-PWR-01' -Domain 'D1_HardwarePower' -Severity 'P1_HIGH' `
        -Title "활성 전원 스킴이 'Agent Optimized'에서 '$($powerInfo.ActiveName)'로 변경됨" `
        -Evidence "활성: $($powerInfo.ActiveName) ($($powerInfo.ActiveGuid)); 대기 중: Agent Optimized ($($agentOptScheme.Guid))" `
        -RecommendedAction "유휴 발열·팬 소음을 줄이려면 'Agent Optimized' 전원 스킴을 재활성화하세요 (ThrottleStop 비침범)." `
        -ActionId 'POWER_RESTORE_AGENT_OPTIMIZED' `
        -RollbackMethod "powercfg /setactive $($powerInfo.ActiveGuid)" `
        -RequiresAdmin $false
}
else {
    Add-Finding -Id 'D1-PWR-OK' -Domain 'D1_HardwarePower' -Severity 'OK' `
        -Title "전원 스킴 상태 정상 ($($powerInfo.ActiveName))" `
        -Evidence "활성 GUID: $($powerInfo.ActiveGuid)" `
        -RecommendedAction '추가 조치 없음'
}

if ($throttleStopProc) {
    Add-Finding -Id 'D1-TS-INFO' -Domain 'D1_HardwarePower' -Severity 'INFO' `
        -Title 'ThrottleStop 실행 중 (보호 대상 유지)' `
        -Evidence '언더볼팅/PROCHOT 설정 보존 원칙에 따라 일절 변경하지 않음' `
        -RecommendedAction '비침범 유지'
}

# ── D2: Network & Latency ────────────────────────────────────────────
$activeAdapters = @()
try {
    $activeAdapters = @(Get-CimInstance Win32_NetworkAdapter -Filter 'NetConnectionStatus=2' -ErrorAction SilentlyContinue | ForEach-Object {
            $spd = if ($_.Speed -and [double]$_.Speed -gt 0 -and [double]$_.Speed -lt 1e15) {
                "$([math]::Round([double]$_.Speed / 1e9, 2)) Gbps"
            }
            else {
                'UNKNOWN'
            }
            [PSCustomObject]@{
                Name        = if ($_.NetConnectionID) { $_.NetConnectionID } else { $_.Name }
                Description = $_.Name
                LinkSpeed   = $spd
            }
        })
}
catch {
    $activeAdapters = @()
}

$wifiInfo = [PSCustomObject]@{
    Present     = $false
    State       = 'NOT_FOUND'
    RadioStatus = 'UNKNOWN'
    Ssid        = $null
    SignalPct   = $null
    RadioType   = $null
    Channel     = $null
}
$wlanRaw = & netsh wlan show interfaces 2>$null
if ($wlanRaw -and ($wlanRaw -join "`n") -notmatch 'There is no wireless interface') {
    $wifiInfo.Present = $true
    foreach ($line in $wlanRaw) {
        if ($line -match '^\s*State\s*:\s*(.+)$') { $wifiInfo.State = $Matches[1].Trim() }
        elseif ($line -match '^\s*Radio status\s*:\s*(.+)$') { $wifiInfo.RadioStatus = $Matches[1].Trim() }
        elseif ($line -match '^\s*SSID\s*:\s*(.+)$') {
            $rawSsid = $Matches[1].Trim()
            $wifiInfo.Ssid = if ($Sanitize) { '<SSID>' } else { $rawSsid }
        }
        elseif ($line -match '^\s*Signal\s*:\s*(\d+)%') { $wifiInfo.SignalPct = [int]$Matches[1] }
        elseif ($line -match '^\s*Radio type\s*:\s*(.+)$') { $wifiInfo.RadioType = $Matches[1].Trim() }
        elseif ($line -match '^\s*Channel\s*:\s*(\d+)') { $wifiInfo.Channel = [int]$Matches[1] }
    }
}

# Ping 1.1.1.1 (3 probes, 1500ms timeout)
$pingSamples = @()
$pingLoss = 0
$pinger = $null
try {
    $pinger = New-Object System.Net.NetworkInformation.Ping
    for ($i = 0; $i -lt 3; $i++) {
        $reply = $pinger.Send('1.1.1.1', 1500)
        if ($reply.Status -eq 'Success') {
            $pingSamples += [double]$reply.RoundtripTime
        }
        else {
            $pingLoss++
        }
    }
}
catch {
    $pingLoss = 3
}
finally {
    if ($null -ne $pinger) { $pinger.Dispose() }
}

$avgRttMs = $null
$jitterMs = $null
if ($pingSamples.Count -gt 0) {
    $avgRttMs = [math]::Round(($pingSamples | Measure-Object -Average).Average, 1)
    if ($pingSamples.Count -gt 1) {
        $diffs = @()
        for ($i = 1; $i -lt $pingSamples.Count; $i++) {
            $diffs += [math]::Abs($pingSamples[$i] - $pingSamples[$i - 1])
        }
        $jitterMs = [math]::Round(($diffs | Measure-Object -Average).Average, 1)
    }
    else {
        $jitterMs = 0.0
    }
}
$lossPct = [math]::Round(($pingLoss / 3.0) * 100, 1)

$dnsMs = $null
try {
    $dnsSw = [System.Diagnostics.Stopwatch]::StartNew()
    $null = [System.Net.Dns]::GetHostAddresses('www.msftconnecttest.com')
    $dnsSw.Stop()
    $dnsMs = [math]::Round($dnsSw.Elapsed.TotalMilliseconds, 1)
}
catch {
    $dnsMs = $null
}

$netThrottleIdx = $null
try {
    $mmPath = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
    if (Test-Path -LiteralPath $mmPath) {
        $prop = Get-ItemProperty -LiteralPath $mmPath -Name 'NetworkThrottlingIndex' -ErrorAction SilentlyContinue
        if ($null -ne $prop) {
            $netThrottleIdx = ('0x{0:x8}' -f ([uint32]($prop.NetworkThrottlingIndex -band 0xFFFFFFFFL)))
        }
    }
}
catch {
    $netThrottleIdx = $null
}

$d2 = [PSCustomObject]@{
    ActiveAdapters         = $activeAdapters
    Wifi                   = $wifiInfo
    PingTarget             = '1.1.1.1'
    PingAvgMs              = $avgRttMs
    PingJitterMs           = $jitterMs
    PingPacketLossPct      = $lossPct
    DnsLookupMs            = $dnsMs
    NetworkThrottlingIndex = $netThrottleIdx
}

if ($lossPct -ge 50) {
    Add-Finding -Id 'D2-NET-01' -Domain 'D2_NetworkLatency' -Severity 'P1_HIGH' `
        -Title '네트워크 패킷 손실 높음' `
        -Evidence "1.1.1.1 3회 프로브 손실률 ${lossPct}%, 평균 RTT: $avgRttMs ms" `
        -RecommendedAction '케이블/공유기/VPN 상태를 확인하세요.'
}
elseif ($null -ne $netThrottleIdx -and $netThrottleIdx -ne '0xffffffff') {
    Add-Finding -Id 'D2-NET-02' -Domain 'D2_NetworkLatency' -Severity 'P2_MEDIUM' `
        -Title "NetworkThrottlingIndex 기본 제한 활성 ($netThrottleIdx)" `
        -Evidence "현재값: $netThrottleIdx (비활성 권장값: 0xffffffff), 평균 RTT: $avgRttMs ms, DNS: $dnsMs ms" `
        -RecommendedAction '네트워크 멀티미디어 대역폭 제한 해제를 검토하세요 (관리자 권한 필요).' `
        -ActionId 'NET_DISABLE_THROTTLING' `
        -RollbackMethod "NetworkThrottlingIndex를 이전 값($netThrottleIdx)으로 복원" `
        -RequiresAdmin $true
}
else {
    Add-Finding -Id 'D2-NET-OK' -Domain 'D2_NetworkLatency' -Severity 'OK' `
        -Title '네트워크 지연/스로틀링 상태 양호' `
        -Evidence "활성 어댑터 $($activeAdapters.Count)개, Ping ${avgRttMs}ms (손실 ${lossPct}%), DNS ${dnsMs}ms, NetworkThrottlingIndex=$netThrottleIdx" `
        -RecommendedAction '추가 조치 없음'
}

if ($wifiInfo.Present -and $wifiInfo.State -eq 'disconnected') {
    Add-Finding -Id 'D2-WIFI-INFO' -Domain 'D2_NetworkLatency' -Severity 'INFO' `
        -Title 'Wi-Fi 어댑터 미연결 (유선/터널 사용 중)' `
        -Evidence "Wi-Fi 상태: $($wifiInfo.State), 라디오: $($wifiInfo.RadioStatus)" `
        -RecommendedAction '유선 사용 시 정상입니다. 필요 없으면 라디오를 끌 수 있습니다.'
}

# ── D3: Browser & AI Runtime Memory (Zero Cookie/Profile Touch) ─────
$procs = @(Get-Process -ErrorAction SilentlyContinue)
$groupedProcs = @($procs | Group-Object ProcessName | ForEach-Object {
        $memSum = ($_.Group | Measure-Object WorkingSet64 -Sum).Sum
        [PSCustomObject]@{
            Name  = $_.Name
            Count = $_.Count
            MemMB = [math]::Round($memSum / 1MB, 1)
        }
    } | Sort-Object MemMB -Descending)

$top12 = @($groupedProcs | Select-Object -First 12)

$browserNames = @('chrome', 'msedge', 'firefox', 'brave')
$browserBreakdown = @($groupedProcs | Where-Object { $browserNames -contains $_.Name.ToLower() })
$browserTotalMB = [math]::Round((($browserBreakdown | Measure-Object MemMB -Sum).Sum), 1)

$chromeBgPolicy = 'NOT_SET'
try {
    $cp = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Policies\Google\Chrome' -Name 'BackgroundModeEnabled' -ErrorAction SilentlyContinue
    if ($null -ne $cp) { $chromeBgPolicy = [string]$cp.BackgroundModeEnabled }
}
catch {}

$edgeBgPolicy = 'NOT_SET'
try {
    $ep = Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Policies\Microsoft\Edge' -Name 'BackgroundModeEnabled' -ErrorAction SilentlyContinue
    if ($null -ne $ep) { $edgeBgPolicy = [string]$ep.BackgroundModeEnabled }
}
catch {}

$aiNames = @('python', 'pythonw', 'claude', 'node', 'llama-server', 'ollama', 'antigravity', 'chatgpt', 'conhost', 'code')
$aiBreakdown = @($groupedProcs | Where-Object { $aiNames -contains $_.Name.ToLower() })
$aiTotalMB = [math]::Round((($aiBreakdown | Measure-Object MemMB -Sum).Sum), 1)

$d3 = [PSCustomObject]@{
    Top12Processes          = $top12
    BrowserBreakdown        = $browserBreakdown
    BrowserTotalMB          = $browserTotalMB
    ChromeBgModePolicy      = $chromeBgPolicy
    EdgeBgModePolicy        = $edgeBgPolicy
    AiDevRuntimeBreakdown   = $aiBreakdown
    AiDevRuntimeTotalMB     = $aiTotalMB
    TotalProcesses          = $procs.Count
}

if ($ramUsedPct -ge 90) {
    $topStr = (($top12 | Select-Object -First 5 | ForEach-Object { "$($_.Name)($($_.Count)개, $($_.MemMB)MB)" }) -join ', ')
    Add-Finding -Id 'D3-MEM-01' -Domain 'D3_BrowserAndAiMemory' -Severity 'P0_CRITICAL' `
        -Title "RAM 사용률 위험 (${ramUsedPct}%)" `
        -Evidence "사용: ${usedRamGB}/${totalRamGB} GB | 상위: $topStr" `
        -RecommendedAction '유휴 python/claude/node/chrome 프로세스 및 미사용 브라우저 탭을 정리하세요 (브라우저 쿠키·프로필 무접촉).'
}
elseif ($ramUsedPct -ge 75) {
    $topStr = (($top12 | Select-Object -First 5 | ForEach-Object { "$($_.Name)($($_.Count)개, $($_.MemMB)MB)" }) -join ', ')
    Add-Finding -Id 'D3-MEM-02' -Domain 'D3_BrowserAndAiMemory' -Severity 'P1_HIGH' `
        -Title "RAM 사용률 높음 (${ramUsedPct}%)" `
        -Evidence "사용: ${usedRamGB}/${totalRamGB} GB | AI/개발 런타임: ${aiTotalMB}MB, 브라우저: ${browserTotalMB}MB | 상위: $topStr" `
        -RecommendedAction '장시간 실행 중인 에이전트/python/conhost 프로세스 수와 브라우저 탭을 점검하세요 (자동 종료 없음).'
}
else {
    Add-Finding -Id 'D3-MEM-OK' -Domain 'D3_BrowserAndAiMemory' -Severity 'OK' `
        -Title "RAM 여유 양호 (${ramUsedPct}%)" `
        -Evidence "사용: ${usedRamGB}/${totalRamGB} GB | AI/개발: ${aiTotalMB}MB, 브라우저: ${browserTotalMB}MB" `
        -RecommendedAction '추가 조치 없음'
}

# ── D4: Input / Mouse / Stutter / DPC ────────────────────────────────
$mouseProps = Get-ItemProperty -LiteralPath 'HKCU:\Control Panel\Mouse' -ErrorAction SilentlyContinue
$mouseSpeed = if ($mouseProps) { [string]$mouseProps.MouseSpeed } else { 'UNKNOWN' }
$mouseTh1 = if ($mouseProps) { [string]$mouseProps.MouseThreshold1 } else { 'UNKNOWN' }
$mouseTh2 = if ($mouseProps) { [string]$mouseProps.MouseThreshold2 } else { 'UNKNOWN' }
$mouseSens = if ($mouseProps) { [string]$mouseProps.MouseSensitivity } else { 'UNKNOWN' }

$dpcAvg = $null
$intAvg = $null
if ($DeepScan) {
    try {
        $samples = (Get-Counter '\Processor(_Total)\% DPC Time', '\Processor(_Total)\% Interrupt Time' -SampleInterval 1 -MaxSamples 2 -ErrorAction Stop).CounterSamples
        $dpcGroup = $samples | Where-Object { $_.Path -like '*dpc*' }
        $intGroup = $samples | Where-Object { $_.Path -like '*interrupt*' }
        if ($dpcGroup) { $dpcAvg = [math]::Round(($dpcGroup | Measure-Object CookedValue -Average).Average, 2) }
        if ($intGroup) { $intAvg = [math]::Round(($intGroup | Measure-Object CookedValue -Average).Average, 2) }
    }
    catch {
        $dpcAvg = $null
        $intAvg = $null
    }
}
else {
    try {
        $perf = Get-CimInstance Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -ErrorAction Stop
        if ($null -ne $perf) {
            $dpcAvg = [math]::Round([double]$perf.PercentDPCTime, 2)
            $intAvg = [math]::Round([double]$perf.PercentInterruptTime, 2)
        }
    }
    catch {
        $dpcAvg = $null
        $intAvg = $null
    }
}

$dwm = Get-Process -Name 'dwm' -ErrorAction SilentlyContinue | Select-Object -First 1
$exp = Get-Process -Name 'explorer' -ErrorAction SilentlyContinue | Select-Object -First 1

$usbSuspendAC = 'UNKNOWN'
$usbSuspendDC = 'UNKNOWN'
try {
    if ($powerInfo.ActiveGuid) {
        $usbOut = (& powercfg /query $powerInfo.ActiveGuid 2a737441-1930-4402-8d77-b2bebba308a3 48e6b7a6-50f5-4782-a5d4-53bb8f07e226 2>$null) -join "`n"
        if ($usbOut -match 'AC Power Setting Index:\s*(0x[0-9a-fA-F]+)') { $usbSuspendAC = $Matches[1] }
        elseif ($usbOut -match 'AC 전원 설정 인덱스:\s*(0x[0-9a-fA-F]+)') { $usbSuspendAC = $Matches[1] }
        if ($usbOut -match 'DC Power Setting Index:\s*(0x[0-9a-fA-F]+)') { $usbSuspendDC = $Matches[1] }
        elseif ($usbOut -match 'DC 전원 설정 인덱스:\s*(0x[0-9a-fA-F]+)') { $usbSuspendDC = $Matches[1] }
    }
}
catch {}

$d4 = [PSCustomObject]@{
    MouseSpeed         = $mouseSpeed
    MouseThreshold1    = $mouseTh1
    MouseThreshold2    = $mouseTh2
    MouseSensitivity   = $mouseSens
    DpcTimePct         = $dpcAvg
    InterruptTimePct   = $intAvg
    DwmMemMB           = if ($dwm) { [math]::Round($dwm.WorkingSet64 / 1MB, 1) } else { $null }
    DwmHandles         = if ($dwm) { $dwm.HandleCount } else { $null }
    ExplorerMemMB      = if ($exp) { [math]::Round($exp.WorkingSet64 / 1MB, 1) } else { $null }
    ExplorerHandles    = if ($exp) { $exp.HandleCount } else { $null }
    UsbSelectiveSuspAC = $usbSuspendAC
    UsbSelectiveSuspDC = $usbSuspendDC
}

if ($mouseSpeed -ne '0' -and $mouseSpeed -ne 'UNKNOWN') {
    Add-Finding -Id 'D4-MOUSE-01' -Domain 'D4_InputMouseStutter' -Severity 'P2_MEDIUM' `
        -Title '마우스 포인터 정확도 향상(가속) 켜짐' `
        -Evidence "MouseSpeed=$mouseSpeed, Threshold1=$mouseTh1, Threshold2=$mouseTh2, Sensitivity=$mouseSens" `
        -RecommendedAction '일관된 포인터 응답성을 원하면 마우스 가속을 끄세요 (100% 가역).' `
        -ActionId 'MOUSE_DISABLE_ACCELERATION' `
        -RollbackMethod "HKCU:\Control Panel\Mouse 값을 ${mouseSpeed}/${mouseTh1}/${mouseTh2}로 복원" `
        -RequiresAdmin $false
}

if ($null -ne $dpcAvg -and $null -ne $intAvg) {
    if ($dpcAvg -gt 5 -or $intAvg -gt 5) {
        Add-Finding -Id 'D4-DPC-01' -Domain 'D4_InputMouseStutter' -Severity 'P1_HIGH' `
            -Title '높은 DPC/Interrupt 지연 감지' `
            -Evidence "DPC=${dpcAvg}%, Interrupt=${intAvg}%" `
            -RecommendedAction '네트워크/오디오/GPU 드라이버 지연 원인을 점검하세요.'
    }
    elseif ($intAvg -gt 2) {
        Add-Finding -Id 'D4-DPC-02' -Domain 'D4_InputMouseStutter' -Severity 'P2_MEDIUM' `
            -Title 'Interrupt 시간 약간 높음 (모니터링 권장)' `
            -Evidence "DPC=${dpcAvg}%, Interrupt=${intAvg}% (부하 높을 때 상승 가능)" `
            -RecommendedAction '유휴 상태에서 재측정해 드라이버 문제인지 확인하세요.'
    }
    else {
        Add-Finding -Id 'D4-DPC-OK' -Domain 'D4_InputMouseStutter' -Severity 'OK' `
            -Title 'DPC/Interrupt 지연 정상 범위' `
            -Evidence "DPC=${dpcAvg}%, Interrupt=${intAvg}%" `
            -RecommendedAction '추가 조치 없음'
    }
}
else {
    Add-Finding -Id 'D4-DPC-INFO' -Domain 'D4_InputMouseStutter' -Severity 'INFO' `
        -Title 'DPC/Interrupt 카운터 조회 불가 (UNKNOWN)' `
        -Evidence '성능 카운터 접근 제한 또는 일시 오류' `
        -RecommendedAction '필요 시 관리자 터미널에서 재측정하세요.'
}

# ── D5: Startup & Scheduled Tasks ────────────────────────────────────
$bankingPatterns = @('CrossEXService', 'AhnLab Safe Transaction', 'TouchEn', 'nProtect', 'INISAFE', 'VeraPort', 'VestCert')
$vendorPatterns = @('Toolkit', 'Logi', 'Razer', 'Dragon', 'SteelSeries')
$userAppPatterns = @('KakaoTalk', 'Discord', 'Slack', 'Telegram', 'Notion', 'Spotify')

function Classify-StartupItem {
    param([string]$Name)
    $prot = Test-PcTuneTargetProtected -Name $Name -Category ''
    if ($prot.Protected) { return 'PROTECTED' }
    foreach ($p in $bankingPatterns) {
        if ($Name -like "*$p*") { return 'HIGH_OVERHEAD_BANKING' }
    }
    if ($Name -like 'GoogleChromeAutoLaunch*' -or $Name -like 'MicrosoftEdgeAutoLaunch*') {
        return 'BROWSER_AUTOLAUNCH'
    }
    foreach ($p in $vendorPatterns) {
        if ($Name -like "*$p*") { return 'VENDOR_UTILITY' }
    }
    foreach ($p in $userAppPatterns) {
        if ($Name -like "*$p*") { return 'USER_APP' }
    }
    return 'OTHER'
}

$startupEntries = @()
$runHives = @(
    @{ Scope = 'HKCU'; Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' },
    @{ Scope = 'HKLM'; Path = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run' },
    @{ Scope = 'HKLM_WOW64'; Path = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run' }
)
foreach ($hive in $runHives) {
    if (Test-Path -LiteralPath $hive.Path) {
        $item = Get-ItemProperty -LiteralPath $hive.Path -ErrorAction SilentlyContinue
        if ($null -ne $item) {
            foreach ($prop in $item.PSObject.Properties) {
                if ($prop.Name -like 'PS*') { continue }
                $cls = Classify-StartupItem -Name $prop.Name
                $startupEntries += [PSCustomObject]@{
                    Scope          = $hive.Scope
                    Name           = $prop.Name
                    Classification = $cls
                    Command        = Maybe-Sanitize ([string]$prop.Value)
                }
            }
        }
    }
}

$startupFolder = [Environment]::GetFolderPath('Startup')
if ($startupFolder -and (Test-Path -LiteralPath $startupFolder)) {
    Get-ChildItem -LiteralPath $startupFolder -File -ErrorAction SilentlyContinue | ForEach-Object {
        $cls = Classify-StartupItem -Name $_.BaseName
        $startupEntries += [PSCustomObject]@{
            Scope          = 'StartupFolder'
            Name           = $_.Name
            Classification = $cls
            Command        = Maybe-Sanitize $_.FullName
        }
    }
}

$nonMsTasks = @()
try {
    $stateMap = @{ 0 = 'Unknown'; 1 = 'Disabled'; 2 = 'Queued'; 3 = 'Ready'; 4 = 'Running' }
    $schedSvc = New-Object -ComObject 'Schedule.Service'
    $schedSvc.Connect()
    $rootTasks = $schedSvc.GetFolder('\').GetTasks(0)
    foreach ($rt in $rootTasks) {
        if ($rt.Enabled) {
            $stCode = [int]$rt.State
            $stText = if ($stateMap.ContainsKey($stCode)) { $stateMap[$stCode] } else { [string]$stCode }
            $nonMsTasks += [PSCustomObject]@{
                TaskName = $rt.Name
                TaskPath = '\'
                State    = $stText
            }
        }
    }
}
catch {
    $nonMsTasks = @()
}

$d5 = [PSCustomObject]@{
    StartupEntries              = $startupEntries
    NonMicrosoftEnabledTaskCnt  = $nonMsTasks.Count
    NonMicrosoftTaskSample      = @($nonMsTasks | Select-Object -First 15 | ForEach-Object {
            [PSCustomObject]@{
                TaskName = $_.TaskName
                TaskPath = $_.TaskPath
                State    = [string]$_.State
            }
        })
}

foreach ($entry in $startupEntries) {
    if ($entry.Classification -eq 'HIGH_OVERHEAD_BANKING') {
        $canAutoDisable = ($entry.Scope -eq 'HKCU')
        Add-Finding -Id "D5-STR-$($entry.Scope)-$($entry.Name -replace '[^a-zA-Z0-9]', '')" `
            -Domain 'D5_StartupAndTasks' -Severity 'P1_HIGH' `
            -Title "뱅킹/보안 상주 시작프로그램 감지: $($entry.Name) ($($entry.Scope))" `
            -Evidence "분류: HIGH_OVERHEAD_BANKING | 위치: $($entry.Scope)" `
            -RecommendedAction $(if ($canAutoDisable) { "금융 업무 외 상시 실행이 불필요하면 비활성화를 검토하세요 (HKCU, 100% 가역)." } else { "HKLM 항목이므로 관리자 권한 수동 검토가 필요합니다." }) `
            -ActionId $(if ($canAutoDisable) { 'STARTUP_DISABLE_ITEM' } else { 'NONE' }) `
            -RollbackMethod $(if ($canAutoDisable) { "백업된 .reg / snapshot.json으로 HKCU Run '$($entry.Name)' 복원" } else { 'N/A' }) `
            -RequiresAdmin (-not $canAutoDisable)
    }
    elseif ($entry.Classification -eq 'BROWSER_AUTOLAUNCH' -and $entry.Scope -eq 'HKCU' -and $entry.Name -like 'GoogleChromeAutoLaunch*') {
        Add-Finding -Id 'D5-STR-CHROME' -Domain 'D5_StartupAndTasks' -Severity 'P2_MEDIUM' `
            -Title "Chrome 자동 시작 등록됨 ($($entry.Name))" `
            -Evidence '부팅 시 Chrome 백그라운드 기동으로 초기 RAM/CPU 사용 증가' `
            -RecommendedAction '자동 실행이 불필요하면 HKCU Run 항목만 제거하세요 (쿠키·북마크·프로필 무접촉).' `
            -ActionId 'STARTUP_DISABLE_CHROME_AUTOLAUNCH' `
            -RollbackMethod "백업된 .reg / snapshot.json으로 '$($entry.Name)' 복원" `
            -RequiresAdmin $false
    }
}

# ── D6: Storage & Caches (Fast DriveInfo + Timeout-Guarded PhysicalDisk) ─
$drives = @()
foreach ($d in [System.IO.DriveInfo]::GetDrives()) {
    try {
        if ($d.IsReady) {
            $totGB = [math]::Round($d.TotalSize / 1GB, 1)
            $freeGB = [math]::Round($d.TotalFreeSpace / 1GB, 1)
            $freePct = if ($totGB -gt 0) { [math]::Round(($freeGB / $totGB) * 100, 1) } else { 0.0 }
            $drives += [PSCustomObject]@{
                Name      = $d.Name.TrimEnd('\')
                DriveType = [string]$d.DriveType
                Format    = $d.DriveFormat
                TotalGB   = $totGB
                FreeGB    = $freeGB
                FreePct   = $freePct
                IsReady   = $true
            }
        }
        else {
            $drives += [PSCustomObject]@{
                Name      = $d.Name.TrimEnd('\')
                DriveType = [string]$d.DriveType
                Format    = 'NOT_READY'
                TotalGB   = 0.0
                FreeGB    = 0.0
                FreePct   = 0.0
                IsReady   = $false
            }
        }
    }
    catch {
        $drives += [PSCustomObject]@{
            Name      = $d.Name.TrimEnd('\')
            DriveType = 'UNKNOWN'
            Format    = "ERROR: $($_.Exception.Message)"
            TotalGB   = 0.0
            FreeGB    = 0.0
            FreePct   = 0.0
            IsReady   = $false
        }
    }
}

$physicalDisks = @()
$physDiskStatus = 'UNKNOWN'
if ($DeepScan) {
    $physDiskRes = Invoke-WithTimeout -TimeoutSeconds $ProbeTimeoutSec -FallbackValue @() -ScriptBlock {
        @(Get-PhysicalDisk -ErrorAction Stop | Select-Object FriendlyName, MediaType, HealthStatus, OperationalStatus)
    }
    if ($physDiskRes.TimedOut) {
        $physDiskStatus = 'TIMEOUT'
    }
    elseif ($physDiskRes.Error) {
        $physDiskStatus = "ERROR: $($physDiskRes.Error)"
    }
    else {
        $physDiskStatus = 'OK_DEEP'
        $physicalDisks = @($physDiskRes.Value | ForEach-Object {
                [PSCustomObject]@{
                    FriendlyName      = $_.FriendlyName
                    MediaType         = [string]$_.MediaType
                    HealthStatus      = [string]$_.HealthStatus
                    OperationalStatus = [string]$_.OperationalStatus
                }
            })
    }
}
else {
    try {
        $cimDisks = @(Get-CimInstance Win32_DiskDrive -ErrorAction Stop | Select-Object Model, MediaType, InterfaceType, Status)
        $physDiskStatus = 'OK_CIM_FAST'
        $physicalDisks = @($cimDisks | ForEach-Object {
                [PSCustomObject]@{
                    FriendlyName      = $_.Model
                    MediaType         = if ($_.MediaType) { [string]$_.MediaType } else { [string]$_.InterfaceType }
                    HealthStatus      = if ($_.Status -eq 'OK') { 'Healthy' } else { [string]$_.Status }
                    OperationalStatus = [string]$_.Status
                }
            })
    }
    catch {
        $physDiskStatus = "ERROR: $($_.Exception.Message)"
    }
}

$trimStatus = 'UNKNOWN'
try {
    $trimOut = (& fsutil behavior query DisableDeleteNotify 2>$null) -join ' '
    if ($trimOut -match '=\s*(\d)') {
        $trimStatus = if ($Matches[1] -eq '0') { 'ENABLED (0)' } else { "DISABLED ($($Matches[1]))" }
    }
    elseif ($trimOut) {
        $trimStatus = $trimOut.Trim()
    }
}
catch {}

$cacheTimeout = if ($DeepScan) { 4 } else { 2 }
$cacheCandidates = @(
    (Get-DirectorySizeQuick -Path $env:TEMP -TimeoutSeconds $cacheTimeout -Recursive:$DeepScan),
    (Get-DirectorySizeQuick -Path 'C:\Windows\Temp' -TimeoutSeconds $cacheTimeout -Recursive:$DeepScan),
    (Get-DirectorySizeQuick -Path 'C:\Windows\SoftwareDistribution\Download' -TimeoutSeconds $cacheTimeout -Recursive:$DeepScan)
)
if ($Sanitize) {
    foreach ($cc in $cacheCandidates) {
        $cc.Path = Protect-SanitizedText -Text $cc.Path
    }
}

$aiHealthScriptPath = Join-Path (Split-Path (Split-Path $PSScriptRoot -Parent) -Parent) 'notebook\01_Disk_Optimization\scripts\Test-AiEnvHealth.ps1'
$aiHealthExists = Test-Path -LiteralPath $aiHealthScriptPath

$d6 = [PSCustomObject]@{
    Drives              = $drives
    PhysicalDiskStatus  = $physDiskStatus
    PhysicalDisks       = $physicalDisks
    TrimStatus          = $trimStatus
    CacheEstimates      = $cacheCandidates
    AiEnvHealthScript   = if ($aiHealthExists) { 'notebook/01_Disk_Optimization/scripts/Test-AiEnvHealth.ps1' } else { $null }
}

foreach ($drv in $drives) {
    if ($drv.DriveType -eq 'Fixed' -and $drv.IsReady -and $drv.TotalGB -le 0) {
        Add-Finding -Id "D6-DRV-ANOM-$($drv.Name -replace ':', '')" -Domain 'D6_StorageAndCaches' -Severity 'P1_HIGH' `
            -Title "드라이브 용량 비정상 (0 GB 보고): $($drv.Name)" `
            -Evidence "형식: $($drv.Format), 총용량: $($drv.TotalGB)GB (외장 HDD I/O 오류 또는 연결 불량 가능)" `
            -RecommendedAction '중요 데이터 백업 대상으로 사용하지 말고 연결/SMART 상태를 점검하세요.'
    }
    elseif ($drv.DriveType -eq 'Fixed' -and $drv.IsReady -and $drv.FreePct -lt 15) {
        Add-Finding -Id "D6-DRV-LOW-$($drv.Name -replace ':', '')" -Domain 'D6_StorageAndCaches' -Severity 'P1_HIGH' `
            -Title "드라이브 여유 공간 부족: $($drv.Name) ($($drv.FreePct)%)" `
            -Evidence "여유: $($drv.FreeGB) GB / 전체: $($drv.TotalGB) GB" `
            -RecommendedAction '대용량 캐시 및 임시 파일 정리 후보를 확인하세요 (개인 파일 무접촉).'
    }
}

if ($physDiskStatus -eq 'TIMEOUT') {
    Add-Finding -Id 'D6-DISK-TO' -Domain 'D6_StorageAndCaches' -Severity 'INFO' `
        -Title "Get-PhysicalDisk 조회 시간 초과 (${ProbeTimeoutSec}s)" `
        -Evidence '응답이 느린 외장 HDD가 있을 수 있으나 타임아웃 가드로 진단 지연을 방지함' `
        -RecommendedAction '느린 외장 디스크 분리 또는 별도 SMART 점검 권장'
}
elseif ($physDisks.Count -gt 0) {
    $unhealthy = @($physDisks | Where-Object { $_.HealthStatus -ne 'Healthy' })
    if ($unhealthy.Count -gt 0) {
        Add-Finding -Id 'D6-DISK-BAD' -Domain 'D6_StorageAndCaches' -Severity 'P0_CRITICAL' `
            -Title '물리 디스크 건강 이상 감지' `
            -Evidence (($unhealthy | ForEach-Object { "$($_.FriendlyName): $($_.HealthStatus)" }) -join ', ') `
            -RecommendedAction '즉시 데이터 백업 후 디스크 교체를 검토하세요.'
    }
    else {
        Add-Finding -Id 'D6-DISK-OK' -Domain 'D6_StorageAndCaches' -Severity 'OK' `
            -Title "물리 디스크 상태 Healthy ($($physDisks.Count)개), TRIM $trimStatus" `
            -Evidence (($drives | ForEach-Object { "$($_.Name) $($_.FreeGB)/$($_.TotalGB)GB ($($_.FreePct)%)" }) -join ' | ') `
            -RecommendedAction '추가 조치 없음'
    }
}

# ── D7: Safety Readiness ─────────────────────────────────────────────
$d7 = Get-PcTuneBackupReadiness -ProbeTimeoutSec $ProbeTimeoutSec

if ($d7.DisableSRPolicy -eq 1) {
    Add-Finding -Id 'D7-SR-INFO' -Domain 'D7_SafetyReadiness' -Severity 'INFO' `
        -Title '시스템 복원 지점 그룹 정책으로 비활성화됨 (DisableSR=1)' `
        -Evidence "LTSC 환경 정상 동작. 대체 보호: Windows-Daily-SystemImage-Backup ($($d7.SystemImageBackupTask.State)) + 액션별 .reg/JSON 스냅샷·rollback.ps1" `
        -RecommendedAction '복원 지점 대신 Invoke-PcTuneAction의 자동 백업 스냅샷을 사용합니다.'
}

$defSvc = $d7.ProtectedServices | Where-Object { $_.Name -eq 'WinDefend' } | Select-Object -First 1
$wuSvc = $d7.ProtectedServices | Where-Object { $_.Name -eq 'wuauserv' } | Select-Object -First 1
Add-Finding -Id 'D7-SAFE-OK' -Domain 'D7_SafetyReadiness' -Severity 'OK' `
    -Title '보호 서비스(Defender·Windows Update) 무접촉 확인' `
    -Evidence "WinDefend=$($defSvc.Status)/$($defSvc.StartType), wuauserv=$($wuSvc.Status)/$($wuSvc.StartType), Admin=$($d7.IsAdmin)" `
    -RecommendedAction '변경 금지 목록 영구 유지'

# ── Sort findings & summarize ────────────────────────────────────────
$sevOrder = @{
    'P0_CRITICAL' = 0
    'P1_HIGH'     = 1
    'P2_MEDIUM'   = 2
    'INFO'        = 3
    'OK'          = 4
}
$sortedFindings = @($findings | Sort-Object @{ Expression = { $sevOrder[$_.Severity] } }, Id)

$summaryCounts = [PSCustomObject]@{
    P0_CRITICAL = @($sortedFindings | Where-Object { $_.Severity -eq 'P0_CRITICAL' }).Count
    P1_HIGH     = @($sortedFindings | Where-Object { $_.Severity -eq 'P1_HIGH' }).Count
    P2_MEDIUM   = @($sortedFindings | Where-Object { $_.Severity -eq 'P2_MEDIUM' }).Count
    INFO        = @($sortedFindings | Where-Object { $_.Severity -eq 'INFO' }).Count
    OK          = @($sortedFindings | Where-Object { $_.Severity -eq 'OK' }).Count
}

$stopwatch.Stop()

$report = [PSCustomObject]@{
    SchemaVersion = '1.0'
    Timestamp     = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ssK')
    DurationSec   = [math]::Round($stopwatch.Elapsed.TotalSeconds, 2)
    Sanitized     = [bool]$Sanitize
    SystemSummary = [PSCustomObject]@{
        Model       = "$($d1.Manufacturer) $($d1.Model)"
        Os          = "$($d1.OsCaption) (Build $($d1.OsBuild))"
        Cpu         = $d1.CpuName
        RamUsedGB   = $d1.RamUsedGB
        RamTotalGB  = $d1.RamTotalGB
        RamUsedPct  = $d1.RamUsedPct
        ActivePlan  = $d1.ActivePowerScheme
        IsAdmin     = $d7.IsAdmin
    }
    SummaryCounts = $summaryCounts
    Findings      = $sortedFindings
    Domains       = [PSCustomObject]@{
        D1_HardwarePower      = $d1
        D2_NetworkLatency     = $d2
        D3_BrowserAndAiMemory = $d3
        D4_InputMouseStutter  = $d4
        D5_StartupAndTasks    = $d5
        D6_StorageAndCaches   = $d6
        D7_SafetyReadiness    = $d7
    }
}

$jsonText = $report | ConvertTo-Json -Depth 8
if ($Sanitize) {
    $jsonText = Protect-SanitizedText -Text $jsonText
}

if (-not [string]::IsNullOrWhiteSpace($OutputJsonPath)) {
    $jsonDir = Split-Path -Path $OutputJsonPath -Parent
    if ($jsonDir -and -not (Test-Path -LiteralPath $jsonDir)) {
        New-Item -ItemType Directory -Path $jsonDir -Force | Out-Null
    }
    $utf8Bom = New-Object System.Text.UTF8Encoding($true)
    [System.IO.File]::WriteAllText($OutputJsonPath, $jsonText, $utf8Bom)
}

# Build Markdown report
$md = New-Object System.Text.StringBuilder
[void]$md.AppendLine("# PC Read-Only Diagnostic Report ($($report.Timestamp))")
[void]$md.AppendLine('')
[void]$md.AppendLine('> **Mode**: 100% Read-Only (시스템 변경 0건) · **Sanitized**: ' + [string]$report.Sanitized + ' · **Duration**: ' + $report.DurationSec + 's')
[void]$md.AppendLine('')
[void]$md.AppendLine('## BLUF 요약')
[void]$md.AppendLine('')
[void]$md.AppendLine('| 항목 | 측정값 |')
[void]$md.AppendLine('|---|---|')
[void]$md.AppendLine("| 시스템 | $($report.SystemSummary.Model) | $($report.SystemSummary.Os) |")
[void]$md.AppendLine("| CPU / 부하 | $($d1.CpuName) ($($d1.CpuCores)C/$($d1.CpuLogical)T) · Load $($d1.CpuLoadPct)% · $($d1.CpuCurrentMHz)/$($d1.CpuMaxMHz) MHz |")
[void]$md.AppendLine("| RAM 사용률 | $($d1.RamUsedGB) / $($d1.RamTotalGB) GB ($($d1.RamUsedPct)%) |")
[void]$md.AppendLine("| 활성 전원 스킴 | $($d1.ActivePowerScheme) (``$($d1.ActivePowerGuid)``) |")
[void]$md.AppendLine("| 진단 결과 집계 | P0: $($summaryCounts.P0_CRITICAL) · P1: $($summaryCounts.P1_HIGH) · P2: $($summaryCounts.P2_MEDIUM) · INFO: $($summaryCounts.INFO) · OK: $($summaryCounts.OK) |")
[void]$md.AppendLine('')
[void]$md.AppendLine('## 우선순위 발견 사항')
[void]$md.AppendLine('')
[void]$md.AppendLine('| 등급 | ID | 영역 | 제목 | 근거 | ActionId | 관리자 |')
[void]$md.AppendLine('|---|---|---|---|---|---|---|')
foreach ($f in $sortedFindings) {
    $evSafe = ($f.Evidence -replace '\|', '/')
    $tiSafe = ($f.Title -replace '\|', '/')
    [void]$md.AppendLine("| $($f.Severity) | ``$($f.Id)`` | $($f.Domain) | $tiSafe | $evSafe | ``$($f.ActionId)`` | $($f.RequiresAdmin) |")
}
[void]$md.AppendLine('')
[void]$md.AppendLine('## 안전 경계 및 보호 대상 확인')
[void]$md.AppendLine('')
[void]$md.AppendLine("- **DisableSR 정책**: ``$($d7.DisableSRPolicy)`` ($($d7.RestorePointsStatus)) — LTSC 환경에서는 액션별 스냅샷(``.reg``/``snapshot.json``/``rollback.ps1``)과 시스템 이미지 백업을 기본 롤백 수단으로 사용합니다.")
[void]$md.AppendLine("- **시스템 이미지 백업 작업**: ``$($d7.SystemImageBackupTask.TaskName)`` (상태: ``$($d7.SystemImageBackupTask.State)``, 최근 실행: ``$($d7.SystemImageBackupTask.LastRunTime)``, 결과 코드: ``$($d7.SystemImageBackupTask.LastTaskResult)``)")
foreach ($ps in $d7.ProtectedServices) {
    [void]$md.AppendLine("- **보호 서비스**: ``$($ps.Name)`` = ``$($ps.Status)`` / ``$($ps.StartType)`` (변경 금지)")
}
[void]$md.AppendLine("- **ThrottleStop**: 실행 중 = ``$($d1.ThrottleStopRunning)`` (비침범 유지)")
[void]$md.AppendLine('')
[void]$md.AppendLine('## 영역별 실측 상세')
[void]$md.AppendLine('')
[void]$md.AppendLine('### D1. 하드웨어 & 전원')
[void]$md.AppendLine("- GPU: " + (($d1.Gpus | ForEach-Object { "$($_.Name) (Driver $($_.DriverVersion), $($_.Status))" }) -join '; '))
[void]$md.AppendLine("- 페이지파일 자동관리: ``$($d1.PagefileAutoManaged)``")
[void]$md.AppendLine("- 등록 전원 스킴: " + (($d1.AvailableSchemes | ForEach-Object { "$($_.Name)$(if ($_.Active) {' [ACTIVE]'})" }) -join ', '))
[void]$md.AppendLine('')
[void]$md.AppendLine('### D2. 네트워크 & 지연')
[void]$md.AppendLine("- 활성 어댑터: " + (($d2.ActiveAdapters | ForEach-Object { "$($_.Name) ($($_.LinkSpeed))" }) -join ', '))
[void]$md.AppendLine("- Wi-Fi: 상태=``$($d2.Wifi.State)``, 라디오=``$($d2.Wifi.RadioStatus)``, 신호=``$($d2.Wifi.SignalPct)%``, 채널=``$($d2.Wifi.Channel)``")
[void]$md.AppendLine("- Ping (``$($d2.PingTarget)``): 평균 ``$($d2.PingAvgMs)ms``, 지터 ``$($d2.PingJitterMs)ms``, 손실 ``$($d2.PingPacketLossPct)%`` · DNS: ``$($d2.DnsLookupMs)ms``")
[void]$md.AppendLine("- ``NetworkThrottlingIndex``: ``$($d2.NetworkThrottlingIndex)``")
[void]$md.AppendLine('')
[void]$md.AppendLine('### D3. 브라우저 & AI/개발 런타임 메모리 (쿠키·프로필 무접촉)')
[void]$md.AppendLine("- 총 프로세스: ``$($d3.TotalProcesses)``개 · AI/개발 런타임 합계: ``$($d3.AiDevRuntimeTotalMB) MB`` · 브라우저 합계: ``$($d3.BrowserTotalMB) MB``")
[void]$md.AppendLine("- Chrome 백그라운드 정책: ``$($d3.ChromeBgModePolicy)`` · Edge 백그라운드 정책: ``$($d3.EdgeBgModePolicy)``")
[void]$md.AppendLine('')
[void]$md.AppendLine('| 프로세스 | 개수 | WorkingSet (MB) |')
[void]$md.AppendLine('|---|---:|---:|')
foreach ($p in $d3.Top12Processes) {
    [void]$md.AppendLine("| ``$($p.Name)`` | $($p.Count) | $($p.MemMB) |")
}
[void]$md.AppendLine('')
[void]$md.AppendLine('### D4. 입력 · 마우스 · DPC/Interrupt')
[void]$md.AppendLine("- 마우스 설정: Speed=``$($d4.MouseSpeed)``, Threshold1=``$($d4.MouseThreshold1)``, Threshold2=``$($d4.MouseThreshold2)``, Sensitivity=``$($d4.MouseSensitivity)``")
[void]$md.AppendLine("- DPC 시간: ``$($d4.DpcTimePct)%`` · Interrupt 시간: ``$($d4.InterruptTimePct)%``")
[void]$md.AppendLine("- ``dwm``: $($d4.DwmMemMB) MB ($($d4.DwmHandles) handles) · ``explorer``: $($d4.ExplorerMemMB) MB ($($d4.ExplorerHandles) handles)")
[void]$md.AppendLine("- USB 선택적 절전: AC=``$($d4.UsbSelectiveSuspAC)``, DC=``$($d4.UsbSelectiveSuspDC)``")
[void]$md.AppendLine('')
[void]$md.AppendLine('### D5. 시작 프로그램 & 비-Microsoft 예약 작업')
[void]$md.AppendLine("- 비-Microsoft 활성 예약 작업 수: ``$($d5.NonMicrosoftEnabledTaskCnt)``")
[void]$md.AppendLine('')
[void]$md.AppendLine('| 범위 | 이름 | 분류 |')
[void]$md.AppendLine('|---|---|---|')
foreach ($se in $d5.StartupEntries) {
    [void]$md.AppendLine("| $($se.Scope) | ``$($se.Name)`` | ``$($se.Classification)`` |")
}
[void]$md.AppendLine('')
[void]$md.AppendLine('### D6. 저장소 & 임시 캐시 (삭제 없음, 용량 측정만)')
[void]$md.AppendLine("- TRIM 상태: ``$($d6.TrimStatus)`` · PhysicalDisk 조회: ``$($d6.PhysicalDiskStatus)``")
[void]$md.AppendLine('')
[void]$md.AppendLine('| 드라이브 | 유형 | 형식 | 여유 (GB) | 전체 (GB) | 여유 (%) |')
[void]$md.AppendLine('|---|---|---|---:|---:|---:|')
foreach ($dr in $d6.Drives) {
    [void]$md.AppendLine("| ``$($dr.Name)`` | $($dr.DriveType) | $($dr.Format) | $($dr.FreeGB) | $($dr.TotalGB) | $($dr.FreePct)% |")
}
[void]$md.AppendLine('')
[void]$md.AppendLine('임시 캐시 측정(읽기 전용):')
foreach ($cc in $d6.CacheEstimates) {
    [void]$md.AppendLine("- ``$($cc.Path)``: **$($cc.SizeMB) MB** ($($cc.FileCount) files, ``$($cc.Status)``)")
}
if ($d6.AiEnvHealthScript) {
    [void]$md.AppendLine("- AI 정션/환경 건강검진(선택): ``pwsh -File $($d6.AiEnvHealthScript)``")
}
[void]$md.AppendLine('')
[void]$md.AppendLine('## 승인 후 실행 가능한 `-DryRun` / `-Apply` / `-Rollback` 명령')
[void]$md.AppendLine('')
[void]$md.AppendLine('> **안전 원칙**: 아래 명령은 자동 실행되지 않습니다. 먼저 `-DryRun`으로 변경 전후 값과 롤백 경로를 확인한 뒤 명시적으로 승인한 항목만 `-Apply`하세요.')
[void]$md.AppendLine('')
[void]$md.AppendLine('```powershell')
[void]$md.AppendLine('# 1) DryRun (변경 없음 — 현재값 vs 제안값 확인)')
[void]$md.AppendLine('pwsh -NoProfile -File tools/pc-tune/Invoke-PcTuneAction.ps1 -DryRun -ActionIds POWER_RESTORE_AGENT_OPTIMIZED,MOUSE_DISABLE_ACCELERATION,STARTUP_DISABLE_CHROME_AUTOLAUNCH')
[void]$md.AppendLine('')
[void]$md.AppendLine('# 2) 승인된 항목만 Apply (자동 스냅샷 + rollback.ps1 생성)')
[void]$md.AppendLine('# pwsh -NoProfile -File tools/pc-tune/Invoke-PcTuneAction.ps1 -Apply -ActionIds POWER_RESTORE_AGENT_OPTIMIZED')
[void]$md.AppendLine('# pwsh -NoProfile -File tools/pc-tune/Invoke-PcTuneAction.ps1 -Apply -ActionIds STARTUP_DISABLE_ITEM -TargetName CrossEXService')
[void]$md.AppendLine('')
[void]$md.AppendLine('# 3) 롤백 (생성된 백업 폴더 지정)')
[void]$md.AppendLine('# pwsh -NoProfile -File tools/pc-tune/Invoke-PcTuneAction.ps1 -Rollback -BackupDir .work/pc-tune-backups/<timestamp>')
[void]$md.AppendLine('```')

$mdText = $md.ToString()
if ($Sanitize) {
    $mdText = Protect-SanitizedText -Text $mdText
}

if (-not [string]::IsNullOrWhiteSpace($OutputMarkdownPath)) {
    $mdDir = Split-Path -Path $OutputMarkdownPath -Parent
    if ($mdDir -and -not (Test-Path -LiteralPath $mdDir)) {
        New-Item -ItemType Directory -Path $mdDir -Force | Out-Null
    }
    $utf8Bom = New-Object System.Text.UTF8Encoding($true)
    [System.IO.File]::WriteAllText($OutputMarkdownPath, $mdText, $utf8Bom)
}

if (-not $Quiet) {
    Write-Host ("[PC-TUNE] Done in {0}s | P0={1} P1={2} P2={3} INFO={4} OK={5}" -f `
            $report.DurationSec, $summaryCounts.P0_CRITICAL, $summaryCounts.P1_HIGH, `
            $summaryCounts.P2_MEDIUM, $summaryCounts.INFO, $summaryCounts.OK) -ForegroundColor Green
    if ($OutputMarkdownPath) { Write-Host "  Markdown: $OutputMarkdownPath" }
    if ($OutputJsonPath) { Write-Host "  JSON    : $OutputJsonPath" }
}

return $report
