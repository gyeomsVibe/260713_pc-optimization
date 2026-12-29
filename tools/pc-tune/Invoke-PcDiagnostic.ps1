#Requires -Version 5.1
<#
.SYNOPSIS
    100% read-only 9-domain Windows PC diagnostic engine (pc-tune v2).
    Separates Core logic from Host Profiles (notebook / desktop / generic) so
    one PC's assumptions never leak into another.

.DESCRIPTION
    Domains:
      D1_HardwarePower       - CPU/RAM/Board/BIOS/OS, profile-driven power policy, Pagefile & Commit Charge
      D2_NetworkLatency      - Ethernet/Wi-Fi auto-branch, bilingual netsh, NetworkThrottlingIndex ($null-safe), Nagle, Ping/DNS
      D3_BrowserAndAiMemory  - Browser & AI/dev runtime RAM grouping (zero cookie/profile access)
      D4_InputMouseStutter   - DPC/Interrupt %, MouseSpeed/Threshold1/Threshold2
      D5_StartupAndTasks     - HKCU/HKLM/WOW64/StartupFolder + recursive Task Scheduler scan
      D6_StorageAndCaches    - DriveInfo (0 GB anomaly), TRIM (=0 enabled), PhysicalDisk/SMART, forbidden cross-BIOS artifacts
      D7_SafetyReadiness     - DisableSR, RestorePoints, WinDefend, wuauserv, profile backup task
      D8_GpuThermalOcSafety  - nvidia-smi telemetry (temp/VRAM/power/clocks), HAGS, BIOS drift (read-only)
      D9_OsIntegrityAndDrift - Optional -DeepScan DISM /CheckHealth & sfc /verifyonly + doc drift checks

.EXAMPLE
    powershell -NoProfile -ExecutionPolicy Bypass -File tools/pc-tune/Invoke-PcDiagnostic.ps1 -Sanitize
#>
[CmdletBinding()]
param(
    [string]$ProfileId = 'auto',
    [string]$OutputJsonPath = '',
    [string]$OutputMarkdownPath = '',
    [switch]$Sanitize,
    [int]$ProbeTimeoutSec = 8,
    [switch]$DeepScan,
    [switch]$Quiet
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

$modulePath = Join-Path $PSScriptRoot 'PcTune.Common.psm1'
Import-Module -Name $modulePath -Force

$swTotal = [System.Diagnostics.Stopwatch]::StartNew()
$nowIso = (Get-Date).ToString('yyyy-MM-ddTHH:mm:ssK')
$todayStamp = (Get-Date).ToString('yyyy-MM-dd')

$hostFp = Get-PcTuneHostFingerprint
$profileObj = Import-PcTuneProfile -ProfileId $ProfileId -HostFingerprint $hostFp
$denylist = Get-PcTuneProtectedDenylist -Profile $profileObj
$isAdmin = Test-IsAdmin

$powercfgExe = Resolve-SystemExe -Name 'powercfg.exe'
$netshExe    = Resolve-SystemExe -Name 'netsh.exe'
$fsutilExe   = Resolve-SystemExe -Name 'fsutil.exe'
$nvsmiExe    = Resolve-SystemExe -Name 'nvidia-smi.exe'
$dismExe     = Resolve-SystemExe -Name 'dism.exe'
$sfcExe      = Resolve-SystemExe -Name 'sfc.exe'

$findings = New-Object 'System.Collections.Generic.List[object]'
function Add-Finding {
    param(
        [Parameter(Mandatory)][string]$Domain,
        [Parameter(Mandatory)][string]$Id,
        [Parameter(Mandatory)][ValidateSet('P0_CRITICAL', 'P1_HIGH', 'P2_MEDIUM', 'INFO', 'OK')][string]$Severity,
        [Parameter(Mandatory)][string]$Title,
        [Parameter(Mandatory)][string]$Evidence,
        [string]$ActionId = 'NONE',
        [string]$Target = '',
        [string]$Recommendation = ''
    )
    $findings.Add([pscustomobject]@{
        Domain         = $Domain
        Id             = $Id
        Severity       = $Severity
        Title          = $Title
        Evidence       = $Evidence
        ActionId       = $ActionId
        Target         = $Target
        Recommendation = $Recommendation
    })
}

function Get-PowerSubSettingIndex {
    param([string]$SubGroup, [string]$SettingGuid)
    if (-not $powercfgExe) { return $null }
    $out = & $powercfgExe /q SCHEME_CURRENT $SubGroup $SettingGuid 2>$null
    if (-not $out) { return $null }
    $text = $out -join "`n"
    # Match AC index in both English and Korean Windows output
    $m = [regex]::Match($text, '(?:Current AC Power Setting Index|현재 AC 전원 설정 색인)\s*:\s*0x([0-9a-fA-F]+)', 'IgnoreCase')
    if ($m.Success) {
        return [Convert]::ToInt32($m.Groups[1].Value, 16)
    }
    return $null
}

# ==============================================================================
# D1: Hardware, Power Policy (profile-driven), Pagefile & Commit Charge
# ==============================================================================
$cs   = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction SilentlyContinue
$os   = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction SilentlyContinue
$bios = Get-CimInstance -ClassName Win32_BIOS -ErrorAction SilentlyContinue
$cpus = @(Get-CimInstance -ClassName Win32_Processor -ErrorAction SilentlyContinue)
$gpus = @(Get-CimInstance -ClassName Win32_VideoController -ErrorAction SilentlyContinue)
$pfs  = @(Get-CimInstance -ClassName Win32_PageFileSetting -ErrorAction SilentlyContinue)
$pfu  = @(Get-CimInstance -ClassName Win32_PageFileUsage -ErrorAction SilentlyContinue)

$totalRamGb = if ($cs) { [math]::Round($cs.TotalPhysicalMemory / 1GB, 2) } else { 0 }
$freeRamGb  = if ($os) { [math]::Round($os.FreePhysicalMemory / 1MB, 2) } else { 0 }
$usedRamGb  = [math]::Round($totalRamGb - $freeRamGb, 2)
$ramPct     = if ($totalRamGb -gt 0) { [math]::Round(($usedRamGb / $totalRamGb) * 100, 1) } else { 0 }

$commitLimitGb = 0
$commitUsedGb  = 0
$commitPct     = 0
if ($os) {
    $commitLimitGb = [math]::Round($os.TotalVirtualMemorySize / 1MB, 2)
    $commitUsedGb  = [math]::Round(($os.TotalVirtualMemorySize - $os.FreeVirtualMemory) / 1MB, 2)
    if ($commitLimitGb -gt 0) {
        $commitPct = [math]::Round(($commitUsedGb / $commitLimitGb) * 100, 1)
    }
}

$cpuName = ($cpus | ForEach-Object { $_.Name.Trim() }) -join ', '
$cpuCores = ($cpus | Measure-Object -Property NumberOfCores -Sum).Sum
$cpuThreads = ($cpus | Measure-Object -Property NumberOfLogicalProcessors -Sum).Sum
$cpuLoad = if ($cpus.Count -gt 0 -and $null -ne $cpus[0].LoadPercentage) { [int]$cpus[0].LoadPercentage } else { -1 }
$cpuCurMhz = if ($cpus.Count -gt 0) { [int]$cpus[0].CurrentClockSpeed } else { 0 }
$cpuMaxMhz = if ($cpus.Count -gt 0) { [int]$cpus[0].MaxClockSpeed } else { 0 }

$activeSchemeGuid = ''
$activeSchemeName = ''
$schemes = @()
if ($powercfgExe) {
    $actLine = (& $powercfgExe /getactivescheme 2>$null) -join ' '
    if ($actLine -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\s+\((.+?)\)') {
        $activeSchemeGuid = $Matches[1].ToLowerInvariant()
        $activeSchemeName = $Matches[2].Trim()
    }
    $listLines = & $powercfgExe /list 2>$null
    foreach ($line in @($listLines)) {
        if ($line -match '([0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12})\s+\((.+?)\)(\s*\*)?') {
            $schemes += [pscustomobject]@{
                Guid   = $Matches[1].ToLowerInvariant()
                Name   = $Matches[2].Trim()
                Active = (-not [string]::IsNullOrWhiteSpace($Matches[3]))
            }
        }
    }
}

$minProcAc = Get-PowerSubSettingIndex -SubGroup 'SUB_PROCESSOR' -SettingGuid 'PROCTHROTTLEMIN'
$boostModeAc = Get-PowerSubSettingIndex -SubGroup 'SUB_PROCESSOR' -SettingGuid 'be337238-0d82-4146-a960-4f3749d470c7'

$expPower = $profileObj.ExpectedPowerPolicy
$powerIssues = New-Object 'System.Collections.Generic.List[string]'
if ($expPower -and -not [string]::IsNullOrWhiteSpace($expPower.SchemeGuid)) {
    if ($activeSchemeGuid -ine $expPower.SchemeGuid) {
        $powerIssues.Add("activeScheme=$activeSchemeName($activeSchemeGuid) != expected=$($expPower.SchemeName)($($expPower.SchemeGuid))")
    }
}
if ($expPower -and $null -ne $expPower.MinProcessorStateAC -and $null -ne $minProcAc) {
    if ($minProcAc -ne [int]$expPower.MinProcessorStateAC) {
        $powerIssues.Add("MinProcessorStateAC=$minProcAc% != expected=$($expPower.MinProcessorStateAC)%")
    }
}
if ($expPower -and $null -ne $expPower.ProcessorBoostModeAC -and $null -ne $boostModeAc) {
    if ($boostModeAc -ne [int]$expPower.ProcessorBoostModeAC) {
        $powerIssues.Add("ProcessorBoostModeAC=$boostModeAc != expected=$($expPower.ProcessorBoostModeAC)")
    }
}

if (-not $powercfgExe) {
    Add-Finding -Domain 'D1' -Id 'D1-PWR-ERR' -Severity 'INFO' -Title 'powercfg.exe 미발견' -Evidence 'System32 powercfg.exe unavailable'
} elseif ($powerIssues.Count -gt 0) {
    Add-Finding -Domain 'D1' -Id 'D1-PWR-01' -Severity 'P1_HIGH' `
        -Title '전원 정책 기준선 이탈' `
        -Evidence ($powerIssues -join '; ') `
        -ActionId 'POWER_APPLY_PROFILE_POLICY' `
        -Target $expPower.SchemeGuid `
        -Recommendation "프로파일($($profileObj.ProfileId)) 전원 정책 복원(-DryRun 확인 후 적용)"
} elseif ($expPower -and [string]::IsNullOrWhiteSpace($expPower.SchemeGuid) -and $activeSchemeGuid -ieq 'a1841308-3541-4fab-bc81-f71556f20b4a') {
    Add-Finding -Domain 'D1' -Id 'D1-PWR-SAVER' -Severity 'P2_MEDIUM' `
        -Title '절전 전원 계획 활성화됨' `
        -Evidence "Active: $activeSchemeName ($activeSchemeGuid)" `
        -Recommendation '작업 환경에 맞게 균형 조정 또는 고성능 검토'
} else {
    Add-Finding -Domain 'D1' -Id 'D1-PWR-OK' -Severity 'OK' `
        -Title '전원 정책 정상' `
        -Evidence "Active=$activeSchemeName ($activeSchemeGuid), MinProcAC=$minProcAc%, BoostAC=$boostModeAc"
}

# Check for third-party Driver Booster power plan (INFO only — never auto-delete)
$dbPlan = $schemes | Where-Object { $_.Name -like '*Driver Booster*' } | Select-Object -First 1
if ($dbPlan) {
    Add-Finding -Domain 'D1' -Id 'D1-PWR-3P' -Severity 'INFO' `
        -Title '서드파티 전원 구성표 존재 (Driver Booster)' `
        -Evidence "Name=$($dbPlan.Name), Guid=$($dbPlan.Guid), Active=$($dbPlan.Active)" `
        -Recommendation '미사용 시 수동 제거 여부 검토(자동 삭제 안 함)'
}

# Protected undervolt tool notice ONLY when present in active profile or running
$tsProc = Get-Process -Name 'ThrottleStop' -ErrorAction SilentlyContinue | Select-Object -First 1
if ($tsProc) {
    Add-Finding -Domain 'D1' -Id 'D1-TS-INFO' -Severity 'INFO' `
        -Title 'ThrottleStop 실행 중 (보호 유지)' `
        -Evidence "PID=$($tsProc.Id) — 언더볼팅 설정 보호 대상"
}

$pfSettingsSummary = if ($pfs.Count -gt 0) {
    ($pfs | ForEach-Object { "$($_.Name): $($_.InitialSize)-$($_.MaximumSize) MB" }) -join '; '
} else {
    'System-Managed (no explicit Win32_PageFileSetting)'
}
$pfUsageSummary = if ($pfu.Count -gt 0) {
    ($pfu | ForEach-Object { "$($_.Name): $($_.CurrentUsage)/$($_.AllocatedBaseSize) MB (Peak $($_.PeakUsage) MB)" }) -join '; '
} else {
    'NONE'
}
$autoPf = if ($cs) { [bool]$cs.AutomaticManagedPagefile } else { $false }

$d1 = [ordered]@{
    ProfileId           = $profileObj.ProfileId
    ProfileMatch        = $profileObj.MatchReason
    Board               = "$($hostFp.BoardMaker) $($hostFp.BoardProduct)".Trim()
    SystemModel         = "$($hostFp.Manufacturer) $($hostFp.Model)".Trim()
    BiosVersion         = if ($bios) { [string]$bios.SMBIOSBIOSVersion } else { '' }
    BiosDate            = if ($bios -and $bios.ReleaseDate) { $bios.ReleaseDate.ToString('yyyy-MM-dd') } else { '' }
    OsCaption           = $hostFp.OsCaption
    OsVersion           = "$($hostFp.OsVersion) (Build $($hostFp.OsBuild))"
    CpuName             = $cpuName
    CpuCores            = $cpuCores
    CpuThreads          = $cpuThreads
    CpuLoadPct          = $cpuLoad
    CpuCurrentMhz       = $cpuCurMhz
    CpuMaxMhz           = $cpuMaxMhz
    TotalRamGb          = $totalRamGb
    UsedRamGb           = $usedRamGb
    FreeRamGb           = $freeRamGb
    RamUsedPct          = $ramPct
    CommitUsedGb        = $commitUsedGb
    CommitLimitGb       = $commitLimitGb
    CommitUsedPct       = $commitPct
    ActivePowerGuid     = $activeSchemeGuid
    ActivePowerName     = $activeSchemeName
    MinProcessorStateAC = $minProcAc
    ProcessorBoostAC    = $boostModeAc
    AvailableSchemes    = $schemes
    AutoPagefile        = $autoPf
    PagefileSettings    = $pfSettingsSummary
    PagefileUsage       = $pfUsageSummary
    ThrottleStopRunning = [bool]$tsProc
}

# ==============================================================================
# D2: Network & Latency (Ethernet/Wi-Fi auto, bilingual netsh, $null-safe NTI)
# ==============================================================================
$activeNics = @(Get-CimInstance -ClassName Win32_NetworkAdapter -ErrorAction SilentlyContinue |
    Where-Object { $_.NetEnabled -eq $true } |
    ForEach-Object {
        $guid = [string]$_.GUID
        $nagleAck = $null
        $nagleNoDelay = $null
        if ($guid) {
            $ifPath = "HKLM:\SYSTEM\CurrentControlSet\Services\Tcpip\Parameters\Interfaces\$guid"
            if (Test-Path -LiteralPath $ifPath) {
                $ifProp = Get-ItemProperty -LiteralPath $ifPath -Name 'TcpAckFrequency', 'TCPNoDelay' -ErrorAction SilentlyContinue
                if ($ifProp) {
                    if ($ifProp.PSObject.Properties['TcpAckFrequency']) { $nagleAck = [int]$ifProp.TcpAckFrequency }
                    if ($ifProp.PSObject.Properties['TCPNoDelay']) { $nagleNoDelay = [int]$ifProp.TCPNoDelay }
                }
            }
        }
        [pscustomobject]@{
            Name            = [string]$_.Name
            AdapterType     = [string]$_.AdapterType
            Guid            = $guid
            SpeedMbps       = if ($_.Speed -and $_.Speed -lt [double]::MaxValue) { [math]::Round($_.Speed / 1e6, 0) } else { 0 }
            TcpAckFrequency = $nagleAck
            TCPNoDelay      = $nagleNoDelay
        }
    })

$wifiInfo = [ordered]@{ Present = $false; State = 'N/A'; Radio = 'N/A'; Signal = 'N/A'; Channel = 'N/A' }
$primaryType = if ($profileObj.NetworkBaseline -and $profileObj.NetworkBaseline.PrimaryType) {
    [string]$profileObj.NetworkBaseline.PrimaryType
} else { 'Auto' }

if ($netshExe -and $primaryType -in 'Auto', 'WiFi') {
    $wlanRes = Invoke-WithTimeout -TimeoutSec $ProbeTimeoutSec -ScriptBlock {
        param($exe)
        & $exe wlan show interfaces 2>&1
    } -ArgumentList @($netshExe)
    if ($wlanRes.Status -eq 'OK' -and $wlanRes.Result) {
        $wt = ($wlanRes.Result | ForEach-Object { [string]$_ }) -join "`n"
        if ($wt -notmatch 'no wireless interface|무선 인터페이스가 없습니다') {
            $wifiInfo.Present = $true
            # Bilingual English + Korean labels
            if ($wt -match '(?m)^\s*(?:State|상태)\s*:\s*(.+)$') { $wifiInfo.State = $Matches[1].Trim() }
            if ($wt -match '(?m)^\s*(?:Radio type|라디오 유형)\s*:\s*(.+)$') { $wifiInfo.Radio = $Matches[1].Trim() }
            if ($wt -match '(?m)^\s*(?:Signal|신호)\s*:\s*(.+)$') { $wifiInfo.Signal = $Matches[1].Trim() }
            if ($wt -match '(?m)^\s*(?:Channel|채널)\s*:\s*(.+)$') { $wifiInfo.Channel = $Matches[1].Trim() }
        }
    }
}

# Ping & DNS (bounded timeout)
$pingStats = [ordered]@{ Target = '1.1.1.1'; AvgMs = $null; JitterMs = $null; LossPct = 100; DnsMs = $null }
$netProbe = Invoke-WithTimeout -TimeoutSec $ProbeTimeoutSec -ScriptBlock {
    $rtts = New-Object 'System.Collections.Generic.List[double]'
    $sent = 4
    $p = New-Object System.Net.NetworkInformation.Ping
    for ($i = 0; $i -lt $sent; $i++) {
        try {
            $rep = $p.Send('1.1.1.1', 1200)
            if ($rep.Status -eq 'Success') { $rtts.Add([double]$rep.RoundtripTime) }
        } catch {}
    }
    $dnsSw = [System.Diagnostics.Stopwatch]::StartNew()
    try { [void][System.Net.Dns]::GetHostAddresses('www.microsoft.com') } catch {}
    $dnsSw.Stop()
    [pscustomobject]@{
        Sent  = $sent
        Rtts  = $rtts.ToArray()
        DnsMs = [math]::Round($dnsSw.Elapsed.TotalMilliseconds, 1)
    }
}
if ($netProbe.Status -eq 'OK' -and $netProbe.Result) {
    $nr = $netProbe.Result
    $rtts = @($nr.Rtts)
    $pingStats.DnsMs = $nr.DnsMs
    $pingStats.LossPct = [math]::Round((($nr.Sent - $rtts.Count) / $nr.Sent) * 100, 0)
    if ($rtts.Count -gt 0) {
        $avg = ($rtts | Measure-Object -Average).Average
        $min = ($rtts | Measure-Object -Minimum).Minimum
        $max = ($rtts | Measure-Object -Maximum).Maximum
        $pingStats.AvgMs = [math]::Round($avg, 1)
        $pingStats.JitterMs = [math]::Round($max - $min, 1)
    }
}

# NetworkThrottlingIndex ($null means Windows default = 10 = THROTTLING ACTIVE!)
$mmKey = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Multimedia\SystemProfile'
$ntiHex = $null
$sysResp = $null
if (Test-Path -LiteralPath $mmKey) {
    $mmProp = Get-ItemProperty -LiteralPath $mmKey -Name 'NetworkThrottlingIndex', 'SystemResponsiveness' -ErrorAction SilentlyContinue
    if ($mmProp) {
        if ($mmProp.PSObject.Properties['NetworkThrottlingIndex'] -and $null -ne $mmProp.NetworkThrottlingIndex) {
            $ntiHex = ('0x{0:x8}' -f ([uint32]$mmProp.NetworkThrottlingIndex))
        }
        if ($mmProp.PSObject.Properties['SystemResponsiveness'] -and $null -ne $mmProp.SystemResponsiveness) {
            $sysResp = [int]$mmProp.SystemResponsiveness
        }
    }
}

# Always evaluate NetworkThrottlingIndex independently of packet loss! (Fixes B2)
$ntiDisabled = ($null -ne $ntiHex -and $ntiHex -ieq '0xffffffff')
if (-not $ntiDisabled) {
    $ntiEv = if ($null -eq $ntiHex) { 'NetworkThrottlingIndex=NOT_SET (Windows default=10 packets/ms throttling)' } else { "NetworkThrottlingIndex=$ntiHex" }
    Add-Finding -Domain 'D2' -Id 'D2-NET-02' -Severity 'P2_MEDIUM' `
        -Title '네트워크 스로틀링 활성화됨' `
        -Evidence $ntiEv `
        -ActionId 'NET_DISABLE_THROTTLING' `
        -Recommendation '0xffffffff로 해제 검토(관리자 권한·사전 .reg 백업)'
}

if ($pingStats.LossPct -ge 50) {
    Add-Finding -Domain 'D2' -Id 'D2-NET-LOSS' -Severity 'P1_HIGH' `
        -Title '네트워크 패킷 손실 높음' `
        -Evidence "Target=1.1.1.1, Loss=$($pingStats.LossPct)%, DNS=$($pingStats.DnsMs) ms" `
        -Recommendation '랜선/공유기/방화벽/인터넷 연결 점검'
}

# Profile NIC Nagle check
$nb = $profileObj.NetworkBaseline
if ($nb -and -not [string]::IsNullOrWhiteSpace($nb.NicNamePattern)) {
    $matchedNic = $activeNics | Where-Object { $_.Name -like "*$($nb.NicNamePattern)*" } | Select-Object -First 1
    if ($matchedNic) {
        $nagleMiss = @()
        if ($null -ne $nb.ExpectTcpAckFrequency -and $matchedNic.TcpAckFrequency -ne [int]$nb.ExpectTcpAckFrequency) {
            $nagleMiss += "TcpAckFrequency=$($matchedNic.TcpAckFrequency) != $($nb.ExpectTcpAckFrequency)"
        }
        if ($null -ne $nb.ExpectTcpNoDelay -and $matchedNic.TCPNoDelay -ne [int]$nb.ExpectTcpNoDelay) {
            $nagleMiss += "TCPNoDelay=$($matchedNic.TCPNoDelay) != $($nb.ExpectTcpNoDelay)"
        }
        if ($nagleMiss.Count -gt 0) {
            Add-Finding -Domain 'D2' -Id 'D2-NIC-NAGLE' -Severity 'P2_MEDIUM' `
                -Title 'NIC 저지연(Nagle) 설정 이탈' `
                -Evidence "$($matchedNic.Name): $($nagleMiss -join '; ')" `
                -ActionId 'NIC_SET_LOW_LATENCY' `
                -Target $matchedNic.Guid `
                -Recommendation '프로파일 기준 저지연 값 복원 검토(관리자 필요)'
        }
    }
}

if ($ntiDisabled -and $pingStats.LossPct -lt 50) {
    Add-Finding -Domain 'D2' -Id 'D2-NET-OK' -Severity 'OK' `
        -Title '네트워크 지연/스로틀링 양호' `
        -Evidence "NTI=$ntiHex, SysResp=$sysResp, PingAvg=$($pingStats.AvgMs)ms, Jitter=$($pingStats.JitterMs)ms, Loss=$($pingStats.LossPct)%, DNS=$($pingStats.DnsMs)ms"
}

$d2 = [ordered]@{
    PrimaryType            = $primaryType
    ActiveAdapters         = $activeNics
    Wifi                   = $wifiInfo
    Ping                   = $pingStats
    NetworkThrottlingIndex = if ($null -eq $ntiHex) { 'NOT_SET(default=10)' } else { $ntiHex }
    SystemResponsiveness   = $sysResp
}

# ==============================================================================
# D3: Browser & AI/Dev Runtime Memory (zero cookie/profile access)
# ==============================================================================
$browserNames = @('chrome', 'msedge', 'firefox', 'brave', 'whale')
$aiDevNames   = @('python', 'python3', 'node', 'claude', 'codex', 'Antigravity', 'ChatGPT', 'ollama', 'pwsh', 'powershell', 'Code')

$procs = @(Get-Process -ErrorAction SilentlyContinue)
$grouped = $procs | Group-Object -Property ProcessName | ForEach-Object {
    $sumMb = [math]::Round((($_.Group | Measure-Object -Property WorkingSet64 -Sum).Sum) / 1MB, 1)
    [pscustomobject]@{
        Name  = $_.Name
        Count = $_.Count
        RamMb = $sumMb
    }
} | Sort-Object -Property RamMb -Descending

$browserRamMb = [math]::Round((($grouped | Where-Object { $browserNames -contains $_.Name.ToLowerInvariant() } | Measure-Object -Property RamMb -Sum).Sum), 1)
$aiDevRamMb   = [math]::Round((($grouped | Where-Object { $aiDevNames -contains $_.Name } | Measure-Object -Property RamMb -Sum).Sum), 1)
$top12        = @($grouped | Select-Object -First 12)

# Check Chrome/Edge BackgroundModeEnabled policies (read-only)
$bgPolicies = [ordered]@{}
foreach ($pair in @(
    @{ Name = 'Chrome'; Path = 'HKCU:\Software\Policies\Google\Chrome' },
    @{ Name = 'Edge';   Path = 'HKCU:\Software\Policies\Microsoft\Edge' }
)) {
    $val = 'NOT_SET'
    if (Test-Path -LiteralPath $pair.Path) {
        $prop = Get-ItemProperty -LiteralPath $pair.Path -Name 'BackgroundModeEnabled' -ErrorAction SilentlyContinue
        if ($prop -and $prop.PSObject.Properties['BackgroundModeEnabled']) {
            $val = [string]$prop.BackgroundModeEnabled
        }
    }
    $bgPolicies[$pair.Name] = $val
}

if ($ramPct -ge 90) {
    Add-Finding -Domain 'D3' -Id 'D3-MEM-01' -Severity 'P0_CRITICAL' `
        -Title '물리 메모리 임계 포화' `
        -Evidence "RAM $usedRamGb/$totalRamGb GB ($ramPct%), Commit $commitPct%, AI/Dev=${aiDevRamMb}MB, Browser=${browserRamMb}MB" `
        -Recommendation '미사용 AI/개발 프로세스·브라우저 탭 정리 필요'
} elseif ($ramPct -ge 75) {
    Add-Finding -Domain 'D3' -Id 'D3-MEM-02' -Severity 'P1_HIGH' `
        -Title '물리 메모리 사용률 높음' `
        -Evidence "RAM $usedRamGb/$totalRamGb GB ($ramPct%), Commit $commitPct%, AI/Dev=${aiDevRamMb}MB, Browser=${browserRamMb}MB" `
        -Recommendation '장기 실행 런타임(python/node/claude/브라우저) 정리 검토'
} else {
    Add-Finding -Domain 'D3' -Id 'D3-MEM-OK' -Severity 'OK' `
        -Title '메모리 여유 양호' `
        -Evidence "RAM $usedRamGb/$totalRamGb GB ($ramPct%), Commit $commitPct%, AI/Dev=${aiDevRamMb}MB, Browser=${browserRamMb}MB"
}

$d3 = [ordered]@{
    BrowserRamMb           = $browserRamMb
    AiDevRamMb             = $aiDevRamMb
    BackgroundModePolicies = $bgPolicies
    TopProcesses           = $top12
}

# ==============================================================================
# D4: Input, Mouse Acceleration & DPC/Interrupt
# ==============================================================================
$mouseKey = 'HKCU:\Control Panel\Mouse'
$mSpeed = $null; $mT1 = $null; $mT2 = $null
if (Test-Path -LiteralPath $mouseKey) {
    $mp = Get-ItemProperty -LiteralPath $mouseKey -Name 'MouseSpeed', 'MouseThreshold1', 'MouseThreshold2' -ErrorAction SilentlyContinue
    if ($mp) {
        if ($mp.PSObject.Properties['MouseSpeed']) { $mSpeed = [string]$mp.MouseSpeed }
        if ($mp.PSObject.Properties['MouseThreshold1']) { $mT1 = [string]$mp.MouseThreshold1 }
        if ($mp.PSObject.Properties['MouseThreshold2']) { $mT2 = [string]$mp.MouseThreshold2 }
    }
}

$dpcPct = $null; $intPct = $null
$dpcProbe = Invoke-WithTimeout -TimeoutSec $ProbeTimeoutSec -ScriptBlock {
    $p = Get-CimInstance -ClassName Win32_PerfFormattedData_PerfOS_Processor -Filter "Name='_Total'" -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($p) {
        [pscustomobject]@{ Dpc = [int]$p.PercentDPCTime; Int = [int]$p.PercentInterruptTime }
    }
}
if ($dpcProbe.Status -eq 'OK' -and $dpcProbe.Result) {
    $dpcItem = @($dpcProbe.Result) | Select-Object -First 1
    if ($dpcItem -and $null -ne $dpcItem.PSObject.Properties['Dpc']) {
        $dpcPct = [int]$dpcItem.Dpc
        $intPct = [int]$dpcItem.Int
    }
}
# Do NOT call Win32_PerfFormattedData_PerfOS_Processor outside Invoke-WithTimeout (can stall indefinitely).

if ($mSpeed -and $mSpeed -ne '0') {
    Add-Finding -Domain 'D4' -Id 'D4-MOUSE-01' -Severity 'P2_MEDIUM' `
        -Title '마우스 가속(포인터 정확도 향상) 켜짐' `
        -Evidence "MouseSpeed=$mSpeed, Threshold1=$mT1, Threshold2=$mT2" `
        -ActionId 'MOUSE_DISABLE_ACCELERATION' `
        -Recommendation '정밀 포인터 제어 시 0/0/0으로 해제 검토'
}
if ($null -ne $dpcPct -and ($dpcPct -ge 5 -or $intPct -ge 5)) {
    Add-Finding -Domain 'D4' -Id 'D4-DPC-01' -Severity 'P1_HIGH' `
        -Title 'DPC/Interrupt 지연 높음' `
        -Evidence "DPC=$dpcPct%, Interrupt=$intPct%" `
        -Recommendation '네트워크/오디오/GPU 드라이버 지연 원인 점검(드라이버 삭제 금지)'
} elseif (-not ($mSpeed -and $mSpeed -ne '0')) {
    Add-Finding -Domain 'D4' -Id 'D4-DPC-OK' -Severity 'OK' `
        -Title '입력·DPC 상태 양호' `
        -Evidence "DPC=$dpcPct%, Interrupt=$intPct%, MouseSpeed=$mSpeed ($mT1/$mT2)"
}

$d4 = [ordered]@{
    MouseSpeed      = $mSpeed
    MouseThreshold1 = $mT1
    MouseThreshold2 = $mT2
    DpcTimePct      = $dpcPct
    InterruptPct    = $intPct
}

# ==============================================================================
# D5: Startup Programs & Recursive Scheduled Tasks
# ==============================================================================
$startupEntries = New-Object 'System.Collections.Generic.List[object]'
$bankingPattern = 'AhnLab|CrossEX|INISAFE|TouchEn|Veraport|KeySharp|nProtect|Wizvera|ASTx|MagicLine|delfino|IPinside'

foreach ($regSrc in @(
    @{ Scope = 'HKCU_Run';  Path = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Run' },
    @{ Scope = 'HKLM_Run';  Path = 'HKLM:\Software\Microsoft\Windows\CurrentVersion\Run' },
    @{ Scope = 'HKLM_WOW64'; Path = 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Run' }
)) {
    if (Test-Path -LiteralPath $regSrc.Path) {
        $item = Get-ItemProperty -LiteralPath $regSrc.Path -ErrorAction SilentlyContinue
        if ($item) {
            foreach ($prop in $item.PSObject.Properties) {
                if ($prop.Name -in 'PSPath', 'PSParentPath', 'PSChildName', 'PSDrive', 'PSProvider') { continue }
                $val = [string]$prop.Value
                $isBanking = ($prop.Name -match $bankingPattern -or $val -match $bankingPattern)
                $isChromeAuto = ($prop.Name -match 'GoogleChromeAutoLaunch')
                $prot = Test-PcTuneTargetProtected -Name $prop.Name -Profile $profileObj
                $startupEntries.Add([pscustomobject]@{
                    Scope     = $regSrc.Scope
                    Name      = $prop.Name
                    Command   = $val
                    Protected = $prot.Protected
                    Category  = if ($isBanking) { 'HIGH_OVERHEAD_BANKING' } elseif ($isChromeAuto) { 'CHROME_AUTOLAUNCH' } else { 'STANDARD' }
                })

                if ($prot.Protected) { continue }
                if ($isBanking) {
                    $act = if ($regSrc.Scope -eq 'HKCU_Run') { 'STARTUP_DISABLE_ITEM' } else { 'NONE' }
                    $rec = if ($regSrc.Scope -eq 'HKCU_Run') {
                        "비활성화 검토(-ActionIds STARTUP_DISABLE_ITEM -TargetName $($prop.Name))"
                    } else {
                        "HKLM 항목은 관리자 수동 검토 필요(자동 조치 미지원)"
                    }
                    Add-Finding -Domain 'D5' -Id "D5-STR-$($regSrc.Scope)-$($prop.Name)" -Severity 'P1_HIGH' `
                        -Title "금융 보안 상주 시작프로그램 ($($regSrc.Scope))" `
                        -Evidence "$($prop.Name)" `
                        -ActionId $act -Target $prop.Name -Recommendation $rec
                } elseif ($isChromeAuto -and $regSrc.Scope -eq 'HKCU_Run') {
                    Add-Finding -Domain 'D5' -Id 'D5-STR-CHROME' -Severity 'P2_MEDIUM' `
                        -Title 'Chrome 자동 시작 등록됨' `
                        -Evidence "$($prop.Name)" `
                        -ActionId 'STARTUP_DISABLE_CHROME_AUTOLAUNCH' -Target $prop.Name `
                        -Recommendation '부팅 직후 메모리 절약을 위해 해제 검토'
                }
            }
        }
    }
}

foreach ($dirSrc in @(
    @{ Scope = 'StartupUser';   Path = [Environment]::GetFolderPath('Startup') },
    @{ Scope = 'StartupCommon'; Path = [Environment]::GetFolderPath('CommonStartup') }
)) {
    if ($dirSrc.Path -and (Test-Path -LiteralPath $dirSrc.Path)) {
        foreach ($f in Get-ChildItem -LiteralPath $dirSrc.Path -File -ErrorAction SilentlyContinue) {
            if ($f.Name -ieq 'desktop.ini') { continue }
            $prot = Test-PcTuneTargetProtected -Name $f.BaseName -Profile $profileObj
            $startupEntries.Add([pscustomobject]@{
                Scope     = $dirSrc.Scope
                Name      = $f.Name
                Command   = $f.FullName
                Protected = $prot.Protected
                Category  = 'STARTUP_FOLDER'
            })
        }
    }
}

# Recursive Schedule.Service enumeration (fixes B7-2: root-only blind spot)
$nonMsTaskCount = 0
$taskList = New-Object 'System.Collections.Generic.List[object]'
try {
    $sched = New-Object -ComObject 'Schedule.Service'
    $sched.Connect()
    $stack = New-Object 'System.Collections.Generic.Stack[object]'
    $stack.Push($sched.GetFolder('\'))
    while ($stack.Count -gt 0 -and $taskList.Count -lt 200) {
        $folder = $stack.Pop()
        $folderPath = [string]$folder.Path
        if ($folderPath -notlike '\Microsoft*') {
            foreach ($t in @($folder.GetTasks(0))) {
                $nonMsTaskCount++
                $taskList.Add([pscustomobject]@{
                    Path    = ("$folderPath\$($t.Name)" -replace '\\\\', '\')
                    Enabled = [bool]$t.Enabled
                    State   = [int]$t.State
                })
            }
        }
        foreach ($sub in @($folder.GetFolders(0))) {
            if ($sub.Path -notlike '\Microsoft*') {
                $stack.Push($sub)
            }
        }
    }
} catch {}

$d5 = [ordered]@{
    StartupEntries  = $startupEntries.ToArray()
    NonMsTaskCount  = $nonMsTaskCount
    NonMsTasks      = @($taskList | Select-Object -First 30)
}

# ==============================================================================
# D6: Storage, TRIM, PhysicalDisk/SMART & Forbidden Cross-BIOS Artifacts
# ==============================================================================
$drives = @()
foreach ($di in [System.IO.DriveInfo]::GetDrives()) {
    $ready = $false
    $totalGb = 0; $freeGb = 0; $usedPct = 0
    try {
        $ready = $di.IsReady
        if ($ready) {
            $totalGb = [math]::Round($di.TotalSize / 1GB, 2)
            $freeGb  = [math]::Round($di.AvailableFreeSpace / 1GB, 2)
            if ($totalGb -gt 0) { $usedPct = [math]::Round((($totalGb - $freeGb) / $totalGb) * 100, 1) }
        }
    } catch {}
    $drives += [pscustomobject]@{
        Name    = $di.Name
        Type    = [string]$di.DriveType
        Ready   = $ready
        TotalGB = $totalGb
        FreeGB  = $freeGb
        UsedPct = $usedPct
    }
    if ($di.DriveType -in 'Fixed', 'Removable' -and $ready -and $totalGb -le 0) {
        Add-Finding -Domain 'D6' -Id "D6-DRV-ANOM-$($di.Name.TrimEnd(':\'))" -Severity 'P1_HIGH' `
            -Title "드라이브 용량 이상 보고 ($($di.Name))" `
            -Evidence "Ready=$ready, TotalGB=$totalGb" `
            -Recommendation '케이블/포트 연결 상태 및 디스크 오류 점검'
    } elseif ($di.DriveType -eq 'Fixed' -and $ready -and $totalGb -gt 0 -and $freeGb -lt 15) {
        Add-Finding -Domain 'D6' -Id "D6-DRV-LOW-$($di.Name.TrimEnd(':\'))" -Severity 'P1_HIGH' `
            -Title "디스크 여유 공간 부족 ($($di.Name))" `
            -Evidence "Free=$freeGb GB / Total=$totalGb GB ($usedPct% used)" `
            -Recommendation '임시 파일/캐시 정리 검토(개인 파일 무접촉)'
    }
}

# TRIM check: DisableDeleteNotify = 0 means TRIM is ENABLED!
$trimStatus = 'UNKNOWN'
if ($fsutilExe) {
    $trimRes = Invoke-WithTimeout -TimeoutSec $ProbeTimeoutSec -ScriptBlock {
        param($exe)
        & $exe behavior query DisableDeleteNotify 2>&1
    } -ArgumentList @($fsutilExe)
    if ($trimRes.Status -eq 'OK' -and $trimRes.Result) {
        $trimText = ($trimRes.Result | ForEach-Object { [string]$_ }) -join ' | '
        if ($trimText -match 'NTFS\s+DisableDeleteNotify\s*=\s*0') {
            $trimStatus = 'ENABLED'
        } elseif ($trimText -match 'NTFS\s+DisableDeleteNotify\s*=\s*1') {
            $trimStatus = 'DISABLED'
            Add-Finding -Domain 'D6' -Id 'D6-TRIM-OFF' -Severity 'P1_HIGH' `
                -Title 'SSD TRIM 비활성화됨' `
                -Evidence $trimText `
                -Recommendation 'fsutil behavior set DisableDeleteNotify NTFS 0 검토(관리자 수동)'
        } else {
            $trimStatus = $trimText
        }
    }
}

# PhysicalDisk & reliability counters (timeout-guarded)
$physDisks = @()
$pdProbe = Invoke-WithTimeout -TimeoutSec $ProbeTimeoutSec -ScriptBlock {
    $disks = @(Get-PhysicalDisk -ErrorAction SilentlyContinue)
    foreach ($d in $disks) {
        $temp = $null; $wear = $null; $rdErr = $null; $wrErr = $null
        try {
            $rel = $d | Get-StorageReliabilityCounter -ErrorAction SilentlyContinue
            if ($rel) {
                $temp  = $rel.Temperature
                $wear  = $rel.Wear
                $rdErr = $rel.ReadErrorsTotal
                $wrErr = $rel.WriteErrorsTotal
            }
        } catch {}
        [pscustomobject]@{
            DeviceId     = [string]$d.DeviceId
            FriendlyName = [string]$d.FriendlyName
            MediaType    = [string]$d.MediaType
            HealthStatus = [string]$d.HealthStatus
            SizeGB       = [math]::Round($d.Size / 1GB, 1)
            TempC        = $temp
            WearPct      = $wear
            ReadErrors   = $rdErr
            WriteErrors  = $wrErr
        }
    }
}
$pdQueryStatus = $pdProbe.Status
if ($pdProbe.Status -eq 'OK' -and $pdProbe.Result) {
    $physDisks = @($pdProbe.Result)
    $badDisks = @($physDisks | Where-Object { $_.HealthStatus -ne 'Healthy' })
    if ($badDisks.Count -gt 0) {
        Add-Finding -Domain 'D6' -Id 'D6-DISK-BAD' -Severity 'P0_CRITICAL' `
            -Title '물리 디스크 건강 이상' `
            -Evidence (($badDisks | ForEach-Object { "$($_.FriendlyName)=$($_.HealthStatus)" }) -join '; ') `
            -Recommendation '즉시 데이터 백업 후 SMART 정밀 진단'
    } else {
        Add-Finding -Domain 'D6' -Id 'D6-DISK-OK' -Severity 'OK' `
            -Title '물리 디스크 상태 정상' `
            -Evidence "$($physDisks.Count)개 디스크 모두 Healthy, TRIM=$trimStatus"
    }
} elseif ($pdProbe.TimedOut) {
    Add-Finding -Domain 'D6' -Id 'D6-DISK-TO' -Severity 'P2_MEDIUM' `
        -Title '물리 디스크 조회 타임아웃' `
        -Evidence "Get-PhysicalDisk timed out after ${ProbeTimeoutSec}s" `
        -Recommendation '응답 지연 외장/SATA 드라이브 점검'
}

# Cross-hardware forbidden artifact scan (e.g., MSI notebook BIOS on ASRock desktop!)
$forbiddenHits = New-Object 'System.Collections.Generic.List[object]'
if ($profileObj.ForbiddenArtifacts) {
    foreach ($fa in @($profileObj.ForbiddenArtifacts)) {
        foreach ($drv in $drives) {
            if (-not $drv.Ready) { continue }
            foreach ($relPath in @($fa.RelativePaths)) {
                $full = Join-Path $drv.Name $relPath
                if (Test-Path -LiteralPath $full -ErrorAction SilentlyContinue) {
                    $forbiddenHits.Add([pscustomobject]@{ Path = $full; FileName = $fa.FileName; Reason = $fa.Reason })
                    Add-Finding -Domain 'D6' -Id "D6-FORBID-$($fa.FileName)" -Severity 'P0_CRITICAL' `
                        -Title "교차 하드웨어 위험 파일 감지: $($fa.FileName)" `
                        -Evidence "$full — $($fa.Reason)" `
                        -Recommendation '절대 이 기기에서 실행/플래싱 금지'
                }
            }
        }
    }
}

# Top-level TEMP size check (fast, non-recursive to avoid stalls)
$tempMb = 0
if ($env:TEMP -and (Test-Path -LiteralPath $env:TEMP)) {
    try {
        $bytes = (Get-ChildItem -LiteralPath $env:TEMP -File -ErrorAction SilentlyContinue | Measure-Object -Property Length -Sum).Sum
        if ($bytes) { $tempMb = [math]::Round($bytes / 1MB, 1) }
    } catch {}
}

$d6 = [ordered]@{
    Drives            = $drives
    TrimStatus        = $trimStatus
    PhysicalDiskQuery = $pdQueryStatus
    PhysicalDisks     = $physDisks
    ForbiddenHits     = $forbiddenHits.ToArray()
    TempTopLevelMb    = $tempMb
}

# ==============================================================================
# D7: Safety, Restore Policy & Protected Services
# ==============================================================================
$backup = Get-PcTuneBackupReadiness -Profile $profileObj
$defenderSvc = $backup.ProtectedServices | Where-Object { $_.Name -ieq 'WinDefend' } | Select-Object -First 1
$wuSvc       = $backup.ProtectedServices | Where-Object { $_.Name -ieq 'wuauserv' } | Select-Object -First 1

if ($backup.DisableSRPolicy -eq '1') {
    Add-Finding -Domain 'D7' -Id 'D7-SR-INFO' -Severity 'INFO' `
        -Title '시스템 복원 정책으로 비활성화(DisableSR=1)' `
        -Evidence "DisableSR=1, BackupTask=$($backup.BackupTaskStatus) — 액션별 .reg/JSON/rollback.ps1 폴백 적용"
} elseif ($backup.RestorePointsStatus -eq 'NONE_FOUND') {
    Add-Finding -Domain 'D7' -Id 'D7-SR-EMPTY' -Severity 'INFO' `
        -Title '생성된 시스템 복원 지점 없음 (0건)' `
        -Evidence "DisableSR=$($backup.DisableSRPolicy), Admin=$isAdmin — 변경 전 RESTORE_POINT_CREATE 및 스냅샷 권장"
}

if ($defenderSvc -and $defenderSvc.Status -ne 'Running') {
    Add-Finding -Domain 'D7' -Id 'D7-DEF-WARN' -Severity 'P1_HIGH' `
        -Title 'Windows Defender 미실행 상태 감지' `
        -Evidence "WinDefend=$($defenderSvc.Status)/$($defenderSvc.StartType)" `
        -Recommendation '보안 상태 수동 점검(도구가 자동 변경하지 않음)'
}
if ($wuSvc -and $wuSvc.StartType -eq 'Disabled') {
    Add-Finding -Domain 'D7' -Id 'D7-WU-DISABLED' -Severity 'P1_HIGH' `
        -Title 'Windows Update 서비스 비활성화됨 (보호 대상, 수동 검토)' `
        -Evidence "wuauserv=$($wuSvc.Status)/$($wuSvc.StartType)" `
        -Recommendation '도구는 wuauserv를 절대 자동 변경하지 않음 — 의도된 설정인지 사람이 확인'
}
if ($defenderSvc -and $defenderSvc.Status -eq 'Running' -and (-not $wuSvc -or $wuSvc.StartType -ne 'Disabled')) {
    Add-Finding -Domain 'D7' -Id 'D7-SAFE-OK' -Severity 'OK' `
        -Title '핵심 보호 서비스 정상' `
        -Evidence "WinDefend=$($defenderSvc.Status)/$($defenderSvc.StartType), wuauserv=$($wuSvc.Status)/$($wuSvc.StartType), Admin=$isAdmin"
}

$d7 = [ordered]@{
    IsAdmin                = $backup.IsAdmin
    DisableSRPolicy        = $backup.DisableSRPolicy
    RestorePointCount      = $backup.RestorePointCount
    RestorePointsStatus    = $backup.RestorePointsStatus
    CanCreateRestorePoint  = $backup.CanCreateRestorePoint
    BackupTaskStatus       = $backup.BackupTaskStatus
    OsPolicyNote           = [string]$profileObj.RestorePolicy.OsPolicyNote
    SnapshotFallbackActive = $backup.SnapshotFallbackActive
    ProtectedServices      = $backup.ProtectedServices
}

# ==============================================================================
# D8: GPU Telemetry, HAGS & BIOS Drift (read-only)
# ==============================================================================
$gpuList = @($gpus | ForEach-Object {
    [pscustomobject]@{
        Name          = [string]$_.Name
        DriverVersion = [string]$_.DriverVersion
        Status        = [string]$_.Status
    }
})
$nvidiaTel = $null
if ($nvsmiExe) {
    $nvRes = Invoke-WithTimeout -TimeoutSec $ProbeTimeoutSec -ScriptBlock {
        param($exe)
        & $exe --query-gpu=name,driver_version,temperature.gpu,memory.used,memory.total,power.draw,clocks.gr,clocks.mem --format=csv,noheader 2>$null
    } -ArgumentList @($nvsmiExe)
    if ($nvRes.Status -eq 'OK' -and $nvRes.Result) {
        $nvidiaTel = ($nvRes.Result | Select-Object -First 1).ToString().Trim()
        $parts = $nvidiaTel -split ',\s*'
        if ($parts.Count -ge 3) {
            $gpuTemp = 0
            if ([int]::TryParse($parts[2], [ref]$gpuTemp)) {
                if ($gpuTemp -ge 85) {
                    Add-Finding -Domain 'D8' -Id 'D8-GPU-HOT' -Severity 'P1_HIGH' `
                        -Title 'GPU 온도 높음' `
                        -Evidence "$nvidiaTel" `
                        -Recommendation '케이스 통풍/팬 커브/쿨러 점검'
                } else {
                    Add-Finding -Domain 'D8' -Id 'D8-GPU-OK' -Severity 'OK' `
                        -Title 'GPU 텔레메트리 정상' `
                        -Evidence "$nvidiaTel"
                }
            }
        }
    }
}

$hagsVal = 'NOT_SET'
$gdPath = 'HKLM:\SYSTEM\CurrentControlSet\Control\GraphicsDrivers'
if (Test-Path -LiteralPath $gdPath) {
    $gdProp = Get-ItemProperty -LiteralPath $gdPath -Name 'HwSchMode' -ErrorAction SilentlyContinue
    if ($gdProp -and $gdProp.PSObject.Properties['HwSchMode']) {
        $hagsVal = [string]$gdProp.HwSchMode
    }
}

$expBios = if ($profileObj.BiosBaseline) { [string]$profileObj.BiosBaseline.ExpectedVersion } else { '' }
$biosDrift = $false
if ($expBios -and $d1.BiosVersion -and $d1.BiosVersion -ine $expBios) {
    $biosDrift = $true
    Add-Finding -Domain 'D8' -Id 'D8-BIOS-DRIFT' -Severity 'INFO' `
        -Title 'BIOS 버전 기준선 변경 감지' `
        -Evidence "Current=$($d1.BiosVersion) != Expected=$expBios" `
        -Recommendation 'BIOS 업데이트 후 저장된 UEFI 프로필(.bin)은 호환 불가 — 수동 확인'
}

$d8 = [ordered]@{
    VideoControllers = $gpuList
    NvidiaTelemetry  = $nvidiaTel
    HagsHwSchMode    = $hagsVal
    ExpectedBios     = $expBios
    BiosVersionDrift = $biosDrift
}

# ==============================================================================
# D9: OS Integrity (-DeepScan optional) & Profile Health Scripts
# ==============================================================================
$dismHealth = 'SKIPPED (use -DeepScan)'
$sfcVerify  = 'SKIPPED (use -DeepScan)'
if ($DeepScan) {
    if ($dismExe -and $isAdmin) {
        $dr = Invoke-WithTimeout -TimeoutSec 25 -ScriptBlock {
            param($exe)
            & $exe /Online /Cleanup-Image /CheckHealth 2>&1
        } -ArgumentList @($dismExe)
        $dismHealth = if ($dr.Status -eq 'OK') {
            (($dr.Result | ForEach-Object { [string]$_ }) -join ' ') -replace '\s+', ' '
        } else { $dr.Status }
    } elseif (-not $isAdmin) {
        $dismHealth = 'REQUIRES_ADMIN'
    }
    if ($sfcExe -and $isAdmin) {
        $sfcVerify = 'AVAILABLE_MANUAL (run sfc /verifyonly if needed)'
    } else {
        $sfcVerify = 'REQUIRES_ADMIN'
    }
}

$d9 = [ordered]@{
    DismCheckHealth = $dismHealth
    SfcVerifyOnly   = $sfcVerify
    ExpectedScripts = @($profileObj.ExpectedHealthScripts)
}

$swTotal.Stop()
$durationSec = [math]::Round($swTotal.Elapsed.TotalSeconds, 2)

# Summary counts
$p0Count   = @($findings | Where-Object { $_.Severity -eq 'P0_CRITICAL' }).Count
$p1Count   = @($findings | Where-Object { $_.Severity -eq 'P1_HIGH' }).Count
$p2Count   = @($findings | Where-Object { $_.Severity -eq 'P2_MEDIUM' }).Count
$infoCount = @($findings | Where-Object { $_.Severity -eq 'INFO' }).Count
$okCount   = @($findings | Where-Object { $_.Severity -eq 'OK' }).Count

$reportObj = [ordered]@{
    Meta = [ordered]@{
        SchemaVersion = '2.0'
        GeneratedAt   = $nowIso
        Mode          = 'READ_ONLY'
        Sanitized     = [bool]$Sanitize
        DurationSec   = $durationSec
        ProfileId     = $profileObj.ProfileId
        ProfileName   = $profileObj.DisplayName
        MatchReason   = $profileObj.MatchReason
        Summary       = [ordered]@{
            P0   = $p0Count
            P1   = $p1Count
            P2   = $p2Count
            INFO = $infoCount
            OK   = $okCount
        }
    }
    Domains = [ordered]@{
        D1_HardwarePower       = $d1
        D2_NetworkLatency      = $d2
        D3_BrowserAndAiMemory  = $d3
        D4_InputMouseStutter   = $d4
        D5_StartupAndTasks     = $d5
        D6_StorageAndCaches    = $d6
        D7_SafetyReadiness     = $d7
        D8_GpuThermalOcSafety  = $d8
        D9_OsIntegrityAndDrift = $d9
    }
    Findings = $findings.ToArray()
    Denylist = $denylist
}

# Sanitize the in-memory object BEFORE serialization AND before returning! (Fixes B6)
if ($Sanitize) {
    $reportObj = Protect-SanitizedObject -InputObject $reportObj
}

$jsonText = $reportObj | ConvertTo-Json -Depth 8
if ($OutputJsonPath) {
    $jsonDir = Split-Path -Path $OutputJsonPath -Parent
    if ($jsonDir -and -not (Test-Path -LiteralPath $jsonDir)) {
        New-Item -ItemType Directory -Path $jsonDir -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($OutputJsonPath, $jsonText, (New-Object System.Text.UTF8Encoding($false)))
}

# Build Markdown report
$md = New-Object 'System.Collections.Generic.List[string]'
$md.Add("# PC 진단 리포트 (pc-tune v2 · 9영역 읽기 전용)")
$md.Add("")
$md.Add("- **시각**: ``$($reportObj.Meta.GeneratedAt)`` · **모드**: ``100% Read-Only (시스템 변경 0건)`` · **익명화**: ``$($reportObj.Meta.Sanitized)`` · **소요**: ``${durationSec}s``")
$md.Add("- **활성 프로파일**: ``$($reportObj.Meta.ProfileId)`` ($($reportObj.Meta.ProfileName)) · 매칭: ``$($reportObj.Meta.MatchReason)``")
$md.Add("- **요약**: ``P0: $p0Count · P1: $p1Count · P2: $p2Count · INFO: $infoCount · OK: $okCount``")
$md.Add("")
$md.Add("## 1. 주요 발견 사항")
$md.Add("")
$md.Add("| 심각도 | 도메인 | ID | 항목 | 근거 | ActionId | 권고 |")
$md.Add("|---|---|---|---|---|---|---|")
foreach ($f in @($reportObj.Findings)) {
    $evSafe = ($f.Evidence -replace '\|', '/')
    $recSafe = ($f.Recommendation -replace '\|', '/')
    $md.Add("| **$($f.Severity)** | $($f.Domain) | ``$($f.Id)`` | $($f.Title) | $evSafe | ``$($f.ActionId)`` | $recSafe |")
}
$md.Add("")
$md.Add("## 2. 도메인 요약")
$md.Add("")
$rD1 = $reportObj.Domains.D1_HardwarePower
$rD2 = $reportObj.Domains.D2_NetworkLatency
$rD3 = $reportObj.Domains.D3_BrowserAndAiMemory
$rD4 = $reportObj.Domains.D4_InputMouseStutter
$rD5 = $reportObj.Domains.D5_StartupAndTasks
$rD6 = $reportObj.Domains.D6_StorageAndCaches
$rD7 = $reportObj.Domains.D7_SafetyReadiness
$rD8 = $reportObj.Domains.D8_GpuThermalOcSafety
$rD9 = $reportObj.Domains.D9_OsIntegrityAndDrift

$md.Add("### D1 · 하드웨어 / 전원 / 페이지파일")
$md.Add("- **보드 / BIOS**: ``$($rD1.Board)`` · BIOS ``$($rD1.BiosVersion)`` (``$($rD1.BiosDate)``)")
$md.Add("- **OS**: ``$($rD1.OsCaption)`` · ``$($rD1.OsVersion)``")
$md.Add("- **CPU**: ``$($rD1.CpuName)`` ($($rD1.CpuCores)C/$($rD1.CpuThreads)T, Load ``$($rD1.CpuLoadPct)%``, ``$($rD1.CpuCurrentMhz)/$($rD1.CpuMaxMhz) MHz``)")
$md.Add("- **RAM / Commit**: ``$($rD1.UsedRamGb) / $($rD1.TotalRamGb) GB ($($rD1.RamUsedPct)%)`` · Commit ``$($rD1.CommitUsedGb) / $($rD1.CommitLimitGb) GB ($($rD1.CommitUsedPct)%)``")
$md.Add("- **전원 계획**: ``$($rD1.ActivePowerName)`` (``$($rD1.ActivePowerGuid)``) · 최소 CPU AC ``$($rD1.MinProcessorStateAC)%`` · Boost AC ``$($rD1.ProcessorBoostAC)``")
$md.Add("- **페이지파일**: 자동관리 ``$($rD1.AutoPagefile)`` · 설정 ``$($rD1.PagefileSettings)`` · 사용 ``$($rD1.PagefileUsage)``")
$md.Add("")
$md.Add("### D2 · 네트워크 / 지연")
$md.Add("- **기본 유형**: ``$($rD2.PrimaryType)`` · **NTI**: ``$($rD2.NetworkThrottlingIndex)`` · **SystemResponsiveness**: ``$($rD2.SystemResponsiveness)``")
$md.Add("- **Ping(1.1.1.1)**: Avg ``$($rD2.Ping.AvgMs) ms`` · Jitter ``$($rD2.Ping.JitterMs) ms`` · Loss ``$($rD2.Ping.LossPct)%`` · DNS ``$($rD2.Ping.DnsMs) ms``")
foreach ($nic in @($rD2.ActiveAdapters)) {
    $md.Add("- **NIC**: ``$($nic.Name)`` ($($nic.SpeedMbps) Mbps) · ``TcpAckFrequency=$($nic.TcpAckFrequency)``, ``TCPNoDelay=$($nic.TCPNoDelay)``")
}
$md.Add("")
$md.Add("### D3 · 브라우저 / AI 런타임 메모리 (상위 12)")
$md.Add("- AI/개발 런타임 합계: ``$($rD3.AiDevRamMb) MB`` · 브라우저 합계: ``$($rD3.BrowserRamMb) MB`` · 백그라운드 정책: Chrome=``$($rD3.BackgroundModePolicies.Chrome)``, Edge=``$($rD3.BackgroundModePolicies.Edge)``")
foreach ($tp in @($rD3.TopProcesses)) {
    $md.Add("- ``$($tp.Name)``: $($tp.Count)개 / ``$($tp.RamMb) MB``")
}
$md.Add("")
$md.Add("### D4 · 입력 / 마우스 / DPC")
$md.Add("- ``MouseSpeed=$($rD4.MouseSpeed)`` · ``Threshold1=$($rD4.MouseThreshold1)`` · ``Threshold2=$($rD4.MouseThreshold2)`` · DPC ``$($rD4.DpcTimePct)%`` · Interrupt ``$($rD4.InterruptPct)%``")
$md.Add("")
$md.Add("### D5 · 시작프로그램 / 작업 스케줄러 (비-Microsoft 재귀 조회)")
$md.Add("- 시작프로그램: ``$(@($rD5.StartupEntries).Count)``건 · 비-Microsoft 예약 작업: ``$($rD5.NonMsTaskCount)``건")
foreach ($se in @($rD5.StartupEntries)) {
    $md.Add("- [``$($se.Scope)``] ``$($se.Name)`` (분류: ``$($se.Category)``, 보호: ``$($se.Protected)``)")
}
$md.Add("")
$md.Add("### D6 · 디스크 / TRIM / SMART / 교차 BIOS 안전")
$md.Add("- **TRIM**: ``$($rD6.TrimStatus)`` · **PhysicalDisk 조회**: ``$($rD6.PhysicalDiskQuery)`` · **TEMP(최상위)**: ``$($rD6.TempTopLevelMb) MB``")
foreach ($drv in @($rD6.Drives)) {
    $md.Add("- ``$($drv.Name)`` ($($drv.Type)): Ready=``$($drv.Ready)``, ``$($drv.FreeGB) / $($drv.TotalGB) GB`` 여유 (``$($drv.UsedPct)%`` 사용)")
}
foreach ($pd in @($rD6.PhysicalDisks)) {
    $md.Add("- Disk ``$($pd.DeviceId)``: ``$($pd.FriendlyName)`` ($($pd.MediaType), ``$($pd.SizeGB) GB``, ``$($pd.HealthStatus)``, Temp=``$($pd.TempC)C``, Wear=``$($pd.WearPct)%``)")
}
$md.Add("")
$md.Add("### D7 · 안전 / 복원 준비도")
$md.Add("- **DisableSR**: ``$($rD7.DisableSRPolicy)`` · **복원 지점 상태**: ``$($rD7.RestorePointsStatus)`` (개수: ``$($rD7.RestorePointCount)``) · **Admin**: ``$($rD7.IsAdmin)``")
$md.Add("- **정책 안내**: $($rD7.OsPolicyNote)")
foreach ($svc in @($rD7.ProtectedServices)) {
    $md.Add("- 보호 서비스 ``$($svc.Name)``: Status=``$($svc.Status)``, StartType=``$($svc.StartType)``")
}
$md.Add("")
$md.Add("### D8 · GPU / 열 / HAGS / BIOS 드리프트")
$md.Add("- **NVIDIA Telemetry**: ``$($rD8.NvidiaTelemetry)`` · **HAGS(HwSchMode)**: ``$($rD8.HagsHwSchMode)`` · **BIOS 드리프트**: ``$($rD8.BiosVersionDrift)`` (기대: ``$($rD8.ExpectedBios)``)")
$md.Add("")
$md.Add("### D9 · OS 무결성")
$md.Add("- **DISM CheckHealth**: ``$($rD9.DismCheckHealth)`` · **SFC VerifyOnly**: ``$($rD9.SfcVerifyOnly)``")

$mdText = $md -join "`n"
if ($Sanitize) {
    $mdText = Protect-SanitizedText -Text $mdText
}
if ($OutputMarkdownPath) {
    $mdDir = Split-Path -Path $OutputMarkdownPath -Parent
    if ($mdDir -and -not (Test-Path -LiteralPath $mdDir)) {
        New-Item -ItemType Directory -Path $mdDir -Force | Out-Null
    }
    [System.IO.File]::WriteAllText($OutputMarkdownPath, $mdText, (New-Object System.Text.UTF8Encoding($true)))
}

if (-not $Quiet) {
    Write-Output "PROFILE=$($reportObj.Meta.ProfileId) ($($reportObj.Meta.MatchReason)) | DURATION=${durationSec}s | P0=$p0Count P1=$p1Count P2=$p2Count INFO=$infoCount OK=$okCount"
    if ($OutputMarkdownPath) { Write-Output "MD=$OutputMarkdownPath" }
    if ($OutputJsonPath) { Write-Output "JSON=$OutputJsonPath" }
}

return [pscustomobject]$reportObj
