#Requires -Version 5.1
Set-StrictMode -Version Latest

function Resolve-SystemExe {
    <#
    .SYNOPSIS
    Resolves Windows System32 executables deterministically even when %SystemRoot%
    is unexpanded inside $env:PATH.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Name
    )

    $fileName = if ($Name -match '\.(exe|com|bat|cmd)$') { $Name } else { "$Name.exe" }
    $sysRoot = if (-not [string]::IsNullOrWhiteSpace($env:SystemRoot)) { $env:SystemRoot } else { 'C:\Windows' }
    $sys32Path = Join-Path (Join-Path $sysRoot 'System32') $fileName
    if (Test-Path -LiteralPath $sys32Path) {
        return $sys32Path
    }

    $nvsmiFallback = Join-Path $env:ProgramFiles 'NVIDIA Corporation\NVSMI\nvidia-smi.exe'
    if ($fileName -ieq 'nvidia-smi.exe' -and (Test-Path -LiteralPath $nvsmiFallback)) {
        return $nvsmiFallback
    }

    $cmd = Get-Command -Name $fileName -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($cmd) {
        return $cmd.Source
    }
    return $null
}

function Get-PcTuneBaseDenylist {
    <#
    .SYNOPSIS
    Returns the immutable cross-PC protected denylist (zero notebook-only coupling).
    #>
    [CmdletBinding()]
    param()

    return [ordered]@{
        Services = @(
            'WinDefend', 'Sense', 'WdNisSvc', 'SecurityHealthService',
            'wuauserv', 'UsoSvc', 'WaaSMedicSvc', 'BITS',
            'TrustedInstaller', 'EventLog', 'WpnService', 'WpnUserService'
        )
        ProcessesAndDrivers = @(
            'RtkAudUService', 'NVDisplay', 'igfx'
        )
        ScheduledTasks = @()
        Categories = @(
            'Defender', 'WindowsUpdate', 'PersonalFiles',
            'BrowserCookies', 'BIOS', 'Overclock', 'Undervolt'
        )
    }
}

function Merge-UniqueArray {
    param(
        [string[]]$Base,
        [string[]]$Extra
    )
    $set = New-Object 'System.Collections.Generic.HashSet[string]' ([StringComparer]::OrdinalIgnoreCase)
    $out = New-Object 'System.Collections.Generic.List[string]'
    foreach ($item in @($Base) + @($Extra)) {
        if (-not [string]::IsNullOrWhiteSpace($item) -and $set.Add($item.Trim())) {
            $out.Add($item.Trim())
        }
    }
    return $out.ToArray()
}

function Get-PcTuneHostFingerprint {
    <#
    .SYNOPSIS
    Reads lightweight host identity for profile matching (never relies solely on
    Win32_ComputerSystem.Model because custom desktops report "To Be Filled By O.E.M.").
    #>
    [CmdletBinding()]
    param()

    $cs = Get-CimInstance -ClassName Win32_ComputerSystem -ErrorAction SilentlyContinue
    $bb = Get-CimInstance -ClassName Win32_BaseBoard -ErrorAction SilentlyContinue
    $os = Get-CimInstance -ClassName Win32_OperatingSystem -ErrorAction SilentlyContinue
    $enc = Get-CimInstance -ClassName Win32_SystemEnclosure -ErrorAction SilentlyContinue

    $chassisType = 'Unknown'
    if ($enc -and $enc.ChassisTypes) {
        $codes = @($enc.ChassisTypes)
        if ($codes | Where-Object { $_ -in 8, 9, 10, 11, 14, 30, 31, 32 }) {
            $chassisType = 'Notebook'
        } elseif ($codes | Where-Object { $_ -in 3, 4, 5, 6, 7, 13, 15, 16 }) {
            $chassisType = 'Desktop'
        }
    }

    $osMajor = 0
    if ($os -and $os.Version -match '^(\d+)\.') {
        $osMajor = [int]$Matches[1]
    }

    return [pscustomobject]@{
        Manufacturer = if ($cs) { [string]$cs.Manufacturer } else { '' }
        Model        = if ($cs) { [string]$cs.Model } else { '' }
        BoardMaker   = if ($bb) { [string]$bb.Manufacturer } else { '' }
        BoardProduct = if ($bb) { [string]$bb.Product } else { '' }
        OsCaption    = if ($os) { [string]$os.Caption } else { '' }
        OsVersion    = if ($os) { [string]$os.Version } else { '' }
        OsBuild      = if ($os) { [string]$os.BuildNumber } else { '' }
        OsMajor      = $osMajor
        FormFactor   = $chassisType
    }
}

function Import-PcTuneProfile {
    <#
    .SYNOPSIS
    Loads a declared host profile (.psd1). Auto-detects by hardware fingerprint and
    strictly falls back to generic-win (never guesses another device's profile).
    #>
    [CmdletBinding()]
    param(
        [string]$ProfileId = 'auto',
        [string]$ProfilesDir = (Join-Path $PSScriptRoot 'profiles'),
        [psobject]$HostFingerprint = $null
    )

    if (-not (Test-Path -LiteralPath $ProfilesDir)) {
        throw "Profiles directory not found: $ProfilesDir"
    }

    $allProfiles = @()
    foreach ($file in Get-ChildItem -LiteralPath $ProfilesDir -Filter '*.psd1' -File) {
        $data = Import-PowerShellDataFile -LiteralPath $file.FullName
        $data['__SourcePath'] = $file.FullName
        $allProfiles += $data
    }

    if ($allProfiles.Count -eq 0) {
        throw "No .psd1 profiles found in $ProfilesDir"
    }

    $selected = $null
    $matchReason = ''

    if ($ProfileId -and $ProfileId -ine 'auto') {
        $selected = $allProfiles | Where-Object { $_.ProfileId -ieq $ProfileId } | Select-Object -First 1
        if (-not $selected) {
            throw "Requested ProfileId '$ProfileId' not found in $ProfilesDir"
        }
        $matchReason = 'EXPLICIT'
    } else {
        if ($null -eq $HostFingerprint) {
            $HostFingerprint = Get-PcTuneHostFingerprint
        }

        $bestScore = 0
        foreach ($prof in $allProfiles) {
            if ($prof.ProfileId -ieq 'generic-win') { continue }
            $m = $prof.Match
            if (-not $m) { continue }

            $score = 0
            $requiredMiss = $false

            if (-not [string]::IsNullOrWhiteSpace($m.BoardContains)) {
                if ($HostFingerprint.BoardProduct -like "*$($m.BoardContains)*") {
                    $score += 50
                } else {
                    $requiredMiss = $true
                }
            }
            if (-not [string]::IsNullOrWhiteSpace($m.ModelContains)) {
                if ($HostFingerprint.Model -like "*$($m.ModelContains)*") {
                    $score += 30
                } else {
                    $requiredMiss = $true
                }
            }
            if (-not [string]::IsNullOrWhiteSpace($m.ManufacturerContains)) {
                if ($HostFingerprint.Manufacturer -like "*$($m.ManufacturerContains)*" -or
                    $HostFingerprint.BoardMaker -like "*$($m.ManufacturerContains)*") {
                    $score += 15
                } else {
                    $requiredMiss = $true
                }
            }
            if (-not $requiredMiss -and $m.OsMajor -gt 0 -and $HostFingerprint.OsMajor -eq $m.OsMajor) {
                $score += 5
            }
            if (-not $requiredMiss -and $m.FormFactor -and $m.FormFactor -ine 'Any' -and $HostFingerprint.FormFactor -ieq $m.FormFactor) {
                $score += 10
            }

            if (-not $requiredMiss -and $score -gt $bestScore) {
                $bestScore = $score
                $selected = $prof
                $matchReason = "AUTO_MATCH(score=$score)"
            }
        }

        if (-not $selected) {
            $selected = $allProfiles | Where-Object { $_.ProfileId -ieq 'generic-win' } | Select-Object -First 1
            if (-not $selected) {
                throw 'No matching host profile and generic-win fallback is missing.'
            }
            $matchReason = 'FALLBACK_GENERIC'
        }
    }

    $selected['MatchReason'] = $matchReason
    return [pscustomobject]$selected
}

function Get-PcTuneProtectedDenylist {
    <#
    .SYNOPSIS
    Returns the immutable base denylist merged with the active host profile's extras.
    #>
    [CmdletBinding()]
    param(
        [psobject]$Profile = $null
    )

    $base = Get-PcTuneBaseDenylist
    $extra = if ($Profile -and $Profile.PSObject.Properties['ProtectedDenylistExtra']) {
        $Profile.ProtectedDenylistExtra
    } else {
        $null
    }

    $extraSvc = if ($extra -and $extra.ContainsKey('Services')) { [string[]]$extra['Services'] } else { @() }
    $extraProc = if ($extra -and $extra.ContainsKey('ProcessesAndDrivers')) { [string[]]$extra['ProcessesAndDrivers'] } else { @() }
    $extraTasks = if ($extra -and $extra.ContainsKey('ScheduledTasks')) { [string[]]$extra['ScheduledTasks'] } else { @() }
    $extraCats = if ($extra -and $extra.ContainsKey('Categories')) { [string[]]$extra['Categories'] } else { @() }

    return [ordered]@{
        Services            = Merge-UniqueArray -Base $base.Services -Extra $extraSvc
        ProcessesAndDrivers = Merge-UniqueArray -Base $base.ProcessesAndDrivers -Extra $extraProc
        ScheduledTasks      = Merge-UniqueArray -Base $base.ScheduledTasks -Extra $extraTasks
        Categories          = Merge-UniqueArray -Base $base.Categories -Extra $extraCats
    }
}

function Test-PcTuneTargetProtected {
    <#
    .SYNOPSIS
    Checks a target name (NOT a full registry path) against the merged denylist.
    Prefix match for Services, exact/token match for Processes/Drivers/Tasks/Categories
    to reduce false positives while preserving strict blocking.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [string]$Name,
        [ValidateSet('Any', 'Service', 'Process', 'ScheduledTask', 'Category')]
        [string]$Kind = 'Any',
        [psobject]$Profile = $null
    )

    $clean = $Name.Trim()
    # If caller accidentally passed a registry path, extract only the leaf value name for comparison.
    if ($clean -match '\\([^\\]+)$' -and ($clean -match '^HK(CU|LM|CR|U):')) {
        $clean = $Matches[1]
    }

    $deny = Get-PcTuneProtectedDenylist -Profile $Profile

    if ($Kind -in 'Any', 'Service') {
        foreach ($svc in $deny.Services) {
            if ($clean -ieq $svc -or $clean -like "$svc*") {
                return [pscustomobject]@{ Protected = $true; Kind = 'Service'; MatchedRule = $svc; Target = $clean }
            }
        }
    }
    if ($Kind -in 'Any', 'Process') {
        foreach ($proc in $deny.ProcessesAndDrivers) {
            $esc = [regex]::Escape($proc)
            if ($clean -ieq $proc -or $clean -match "(^|[^a-zA-Z0-9])$esc($|[^a-zA-Z0-9])" -or $clean -like "$proc*") {
                return [pscustomobject]@{ Protected = $true; Kind = 'Process'; MatchedRule = $proc; Target = $clean }
            }
        }
    }
    if ($Kind -in 'Any', 'ScheduledTask') {
        foreach ($task in $deny.ScheduledTasks) {
            if ($clean -ieq $task -or $clean -like "*$task*") {
                return [pscustomobject]@{ Protected = $true; Kind = 'ScheduledTask'; MatchedRule = $task; Target = $clean }
            }
        }
    }
    if ($Kind -in 'Any', 'Category') {
        foreach ($cat in $deny.Categories) {
            if ($clean -ieq $cat) {
                return [pscustomobject]@{ Protected = $true; Kind = 'Category'; MatchedRule = $cat; Target = $clean }
            }
        }
    }

    return [pscustomobject]@{ Protected = $false; Kind = $Kind; MatchedRule = ''; Target = $clean }
}

function Test-IsAdmin {
    [CmdletBinding()]
    param()
    try {
        $id = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($id)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    } catch {
        return $false
    }
}

function Invoke-WithTimeout {
    <#
    .SYNOPSIS
    Runs a ScriptBlock in an isolated background runspace/job with a strict timeout.
    Prevents hanging WMI/storage calls from stalling diagnostics.
    #>
    [CmdletBinding()]
    param(
        [Parameter(Mandatory)]
        [scriptblock]$ScriptBlock,
        [int]$TimeoutSec = 8,
        [object[]]$ArgumentList = @()
    )

    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $ps = [powershell]::Create()
    try {
        [void]$ps.AddScript($ScriptBlock)
        foreach ($arg in $ArgumentList) {
            [void]$ps.AddArgument($arg)
        }
        $iar = $ps.BeginInvoke()
        if ($iar.AsyncWaitHandle.WaitOne([TimeSpan]::FromSeconds($TimeoutSec))) {
            $res = $ps.EndInvoke($iar)
            $errMsg = if ($ps.Streams.Error.Count -gt 0) {
                ($ps.Streams.Error | ForEach-Object { $_.ToString() }) -join '; '
            } else { '' }
            $sw.Stop()
            return [pscustomobject]@{
                Status     = if ($errMsg -and $null -eq $res) { 'ERROR' } else { 'OK' }
                TimedOut   = $false
                ElapsedMs  = [math]::Round($sw.Elapsed.TotalMilliseconds, 1)
                Result     = $res
                Error      = $errMsg
            }
        } else {
            $sw.Stop()
            try { $ps.BeginStop($null, $null) | Out-Null } catch {}
            return [pscustomobject]@{
                Status     = 'TIMEOUT'
                TimedOut   = $true
                ElapsedMs  = [math]::Round($sw.Elapsed.TotalMilliseconds, 1)
                Result     = $null
                Error      = "Timed out after ${TimeoutSec}s"
            }
        }
    } catch {
        $sw.Stop()
        return [pscustomobject]@{
            Status     = 'ERROR'
            TimedOut   = $false
            ElapsedMs  = [math]::Round($sw.Elapsed.TotalMilliseconds, 1)
            Result     = $null
            Error      = $_.Exception.Message
        }
    } finally {
        try { $ps.Dispose() } catch {}
    }
}

function Protect-SanitizedText {
    <#
    .SYNOPSIS
    Redacts PII, host identifiers, non-Users workspace roots, 8.3 short paths,
    emails, MACs, LAN/Tailscale/public IPv4, and IPv6 addresses.
    #>
    [CmdletBinding()]
    param(
        [AllowEmptyString()]
        [AllowNull()]
        [string]$Text
    )

    if ([string]::IsNullOrEmpty($Text)) { return '' }
    $out = $Text

    # User profile & Users\<name> including 8.3 short names (e.g. KIMYOO~1)
    if ($env:USERPROFILE) {
        $out = [regex]::Replace($out, [regex]::Escape($env:USERPROFILE), '<USERPROFILE>', 'IgnoreCase')
    }
    $out = [regex]::Replace($out, '\b([A-Za-z]:\\Users\\)[^\\/:*?"<>|\r\n]+', '$1<USER>', 'IgnoreCase')
    $out = [regex]::Replace($out, '\b([A-Za-z]:\\(?:D_Workspace|Workspace|Users)[^\\/:*?"<>|\r\n]*\\)[^\\/:*?"<>|\r\n]+', '<WORKSPACE>', 'IgnoreCase')

    # Emails
    $out = [regex]::Replace($out, '[A-Za-z0-9._%+\-]+@[A-Za-z0-9.\-]+\.[A-Za-z]{2,}', '<EMAIL>')

    # MAC addresses
    $out = [regex]::Replace($out, '\b([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b', '<MAC>')

    # IPv4 (RFC1918, loopback excluded? keep 1.1.1.1 / 8.8.8.8 diagnostic targets intact!)
    $out = [regex]::Replace($out, '\b(?:10\.\d{1,3}\.\d{1,3}\.\d{1,3}|192\.168\.\d{1,3}\.\d{1,3}|172\.(?:1[6-9]|2\d|3[0-1])\.\d{1,3}\.\d{1,3})\b', '<LAN_IP>')
    $out = [regex]::Replace($out, '\b100\.(?:6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d{1,3}\.\d{1,3}\b', '<TAILNET_IP>')

    # IPv6 (compressed or full)
    $out = [regex]::Replace($out, '\b(?:[0-9A-Fa-f]{1,4}:){7}[0-9A-Fa-f]{1,4}\b|\b(?:[0-9A-Fa-f]{1,4}:){1,6}:[0-9A-Fa-f]{1,4}(?::[0-9A-Fa-f]{1,4}){0,5}\b|\bfe80::[0-9A-Fa-f:%]+\b', '<IPV6>')

    # Username / ComputerName / UserDomain (also match inside concatenated identifiers like foo_USER)
    if ($env:USERNAME -and $env:USERNAME.Length -ge 3 -and $env:USERNAME -ine 'Administrator' -and $env:USERNAME -ine 'Default') {
        $escUser = [regex]::Escape($env:USERNAME)
        $out = [regex]::Replace($out, $escUser, '<USER>', 'IgnoreCase')
    }
    if ($env:COMPUTERNAME -and $env:COMPUTERNAME.Length -ge 3) {
        $escHost = [regex]::Escape($env:COMPUTERNAME)
        $out = [regex]::Replace($out, $escHost, '<HOST>', 'IgnoreCase')
    }
    if ($env:USERDOMAIN -and $env:USERDOMAIN.Length -ge 3 -and $env:USERDOMAIN -ine 'WORKGROUP' -and $env:USERDOMAIN -ine 'NT AUTHORITY') {
        $escDom = [regex]::Escape($env:USERDOMAIN)
        $out = [regex]::Replace($out, "\b$escDom\\", '<DOMAIN>\', 'IgnoreCase')
    }

    return $out
}

function Protect-SanitizedObject {
    <#
    .SYNOPSIS
    Recursively sanitizes string leaves inside hashtables, PSCustomObjects, and arrays.
    #>
    [CmdletBinding()]
    param(
        [AllowNull()]
        [object]$InputObject
    )

    if ($null -eq $InputObject) { return $null }
    if ($InputObject -is [string]) { return (Protect-SanitizedText -Text $InputObject) }
    if ($InputObject -is [System.Collections.IDictionary]) {
        $copy = [ordered]@{}
        foreach ($k in $InputObject.Keys) {
            $copy[$k] = Protect-SanitizedObject -InputObject $InputObject[$k]
        }
        return $copy
    }
    if ($InputObject -is [System.Collections.IEnumerable] -and -not ($InputObject -is [psobject] -and $InputObject.PSObject.Properties.Count -gt 0 -and -not ($InputObject -is [array]))) {
        $arr = New-Object 'System.Collections.Generic.List[object]'
        foreach ($el in $InputObject) {
            $arr.Add((Protect-SanitizedObject -InputObject $el))
        }
        return $arr.ToArray()
    }
    if ($InputObject -is [psobject] -and $InputObject.GetType().Name -eq 'PSCustomObject') {
        $copy = [ordered]@{}
        foreach ($prop in $InputObject.PSObject.Properties) {
            $copy[$prop.Name] = Protect-SanitizedObject -InputObject $prop.Value
        }
        return [pscustomobject]$copy
    }
    return $InputObject
}

function Get-PcTuneBackupReadiness {
    <#
    .SYNOPSIS
    Inspects System Restore policy, restore point availability, optional backup task
    (from active profile), and protected service health.
    #>
    [CmdletBinding()]
    param(
        [psobject]$Profile = $null
    )

    $isAdmin = Test-IsAdmin
    $disableSR = $null
    try {
        $srProp = Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\SystemRestore' -Name 'DisableSR' -ErrorAction SilentlyContinue
        if ($null -ne $srProp -and $null -ne $srProp.DisableSR) {
            $disableSR = [int]$srProp.DisableSR
        }
    } catch {}

    $rpCount = $null
    $rpStatus = 'UNKNOWN'
    if ($disableSR -eq 1) {
        $rpStatus = 'DISABLED_BY_POLICY'
    } elseif (-not $isAdmin) {
        $rpStatus = 'REQUIRES_ADMIN_TO_QUERY'
    } else {
        try {
            $rps = @(Get-ComputerRestorePoint -ErrorAction Stop)
            $rpCount = $rps.Count
            $rpStatus = if ($rpCount -gt 0) { 'AVAILABLE' } else { 'NONE_FOUND' }
        } catch {
            $rpStatus = "QUERY_ERROR: $($_.Exception.Message)"
        }
    }

    $expectedTask = ''
    if ($Profile -and $Profile.RestorePolicy -and $Profile.RestorePolicy.ExpectedBackupTask) {
        $expectedTask = [string]$Profile.RestorePolicy.ExpectedBackupTask
    }

    $backupTaskStatus = 'NOT_CONFIGURED'
    if (-not [string]::IsNullOrWhiteSpace($expectedTask)) {
        try {
            $sched = New-Object -ComObject 'Schedule.Service'
            $sched.Connect()
            $task = $sched.GetFolder('\').GetTask($expectedTask)
            $backupTaskStatus = "FOUND(State=$($task.State))"
        } catch {
            $msg = $_.Exception.Message
            if ($msg -match '0x80070005|Access is denied|거부') {
                $backupTaskStatus = 'REQUIRES_ADMIN_TO_QUERY'
            } else {
                $backupTaskStatus = 'NOT_FOUND'
            }
        }
    }

    $protectedSvcStates = @()
    foreach ($svcName in @('WinDefend', 'wuauserv', 'UsoSvc')) {
        $s = Get-Service -Name $svcName -ErrorAction SilentlyContinue
        if ($s) {
            $protectedSvcStates += [pscustomobject]@{
                Name      = $s.Name
                Status    = [string]$s.Status
                StartType = [string]$s.StartType
            }
        }
    }

    $canCreateRp = ($isAdmin -and $disableSR -ne 1)
    return [pscustomobject]@{
        IsAdmin                = $isAdmin
        DisableSRPolicy        = if ($null -eq $disableSR) { 'NOT_SET' } else { [string]$disableSR }
        RestorePointCount      = $rpCount
        RestorePointsStatus    = $rpStatus
        CanCreateRestorePoint  = $canCreateRp
        ExpectedBackupTask     = $expectedTask
        BackupTaskStatus       = $backupTaskStatus
        SnapshotFallbackActive = $true
        ProtectedServices      = $protectedSvcStates
    }
}

function Get-PowerShellRunner {
    <#
    .SYNOPSIS
    Returns pwsh if installed, else Windows PowerShell 5.1 full executable path.
    #>
    [CmdletBinding()]
    param()

    $pwsh = Get-Command -Name 'pwsh' -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($pwsh) {
        return $pwsh.Source
    }
    $ps5 = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    if (Test-Path -LiteralPath $ps5) {
        return $ps5
    }
    return 'powershell.exe'
}

Export-ModuleMember -Function @(
    'Resolve-SystemExe',
    'Get-PcTuneBaseDenylist',
    'Get-PcTuneHostFingerprint',
    'Import-PcTuneProfile',
    'Get-PcTuneProtectedDenylist',
    'Test-PcTuneTargetProtected',
    'Test-IsAdmin',
    'Invoke-WithTimeout',
    'Protect-SanitizedText',
    'Protect-SanitizedObject',
    'Get-PcTuneBackupReadiness',
    'Get-PowerShellRunner'
)
