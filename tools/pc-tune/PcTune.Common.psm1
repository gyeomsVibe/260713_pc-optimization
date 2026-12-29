#Requires -Version 5.1
<#
.SYNOPSIS
    Shared safety denylist, timeout wrapper, sanitizer, and backup readiness
    helpers for the 260713_pc-optimization PC Tune Suite.

.DESCRIPTION
    Pure read-only helper module. Never modifies OS settings, registry keys,
    services, scheduled tasks, or user files.
#>

Set-StrictMode -Version Latest

function Get-PcTuneProtectedDenylist {
    [CmdletBinding()]
    param()

    [PSCustomObject]@{
        Services = @(
            'WinDefend',
            'Sense',
            'WdNisSvc',
            'SecurityHealthService',
            'wuauserv',
            'UsoSvc',
            'WaaSMedicSvc',
            'BITS',
            'TrustedInstaller',
            'EventLog',
            'WpnService',
            'WpnUserService'
        )
        ProcessesAndDrivers = @(
            'ThrottleStop',
            'RtkAudUService',
            'NVDisplay',
            'igfx',
            'SynTPEnh'
        )
        ScheduledTasks = @(
            'Windows-Daily-SystemImage-Backup',
            'Fix-WindowsNotifications'
        )
        Categories = @(
            'Defender',
            'WindowsUpdate',
            'PersonalFiles',
            'BrowserCookies',
            'BIOS',
            'Overclock',
            'Undervolt'
        )
    }
}

function Test-PcTuneTargetProtected {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [AllowEmptyString()]
        [string]$Name = '',

        [Parameter(Mandatory = $false)]
        [AllowEmptyString()]
        [string]$Category = ''
    )

    $list = Get-PcTuneProtectedDenylist

    if (-not [string]::IsNullOrWhiteSpace($Category)) {
        foreach ($cat in $list.Categories) {
            if ($Category -ieq $cat -or $Category -like "*$cat*") {
                return [PSCustomObject]@{
                    Protected = $true
                    Reason    = "Protected category '$cat' matched '$Category'"
                }
            }
        }
    }

    if (-not [string]::IsNullOrWhiteSpace($Name)) {
        foreach ($svc in $list.Services) {
            if ($Name -ieq $svc -or $Name -like "$svc*") {
                return [PSCustomObject]@{
                    Protected = $true
                    Reason    = "Protected Windows service '$svc' matched '$Name'"
                }
            }
        }
        foreach ($proc in $list.ProcessesAndDrivers) {
            if ($Name -ieq $proc -or $Name -like "*$proc*") {
                return [PSCustomObject]@{
                    Protected = $true
                    Reason    = "Protected process/driver '$proc' matched '$Name'"
                }
            }
        }
        foreach ($task in $list.ScheduledTasks) {
            if ($Name -ieq $task -or $Name -like "*$task*") {
                return [PSCustomObject]@{
                    Protected = $true
                    Reason    = "Protected scheduled task '$task' matched '$Name'"
                }
            }
        }
    }

    return [PSCustomObject]@{
        Protected = $false
        Reason    = 'Not in immutable protected denylist'
    }
}

function Test-IsAdmin {
    [CmdletBinding()]
    param()
    try {
        $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
        $principal = New-Object Security.Principal.WindowsPrincipal($identity)
        return $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    }
    catch {
        return $false
    }
}

function Invoke-WithTimeout {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $true)]
        [scriptblock]$ScriptBlock,

        [Parameter(Mandatory = $false)]
        [int]$TimeoutSeconds = 8,

        [Parameter(Mandatory = $false)]
        [object]$FallbackValue = $null,

        [Parameter(Mandatory = $false)]
        [object[]]$ArgumentList = @()
    )

    $proc = $null
    $tmpBase = Join-Path ([System.IO.Path]::GetTempPath()) ('pctune-to-' + [guid]::NewGuid().ToString('N').Substring(0, 10))
    $outFile = "$tmpBase.out"
    $errFile = "$tmpBase.err"
    try {
        $exe = if (Get-Command pwsh -ErrorAction SilentlyContinue) { 'pwsh' } else { 'powershell' }
        $argJson = ConvertTo-Json -InputObject @($ArgumentList) -Depth 6 -Compress
        $argJsonB64 = [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes($argJson))
        $inner = @"
`$ErrorActionPreference = 'Stop'
`$__args = ConvertFrom-Json ([System.Text.Encoding]::UTF8.GetString([Convert]::FromBase64String('$argJsonB64')))
`$__res = & { $($ScriptBlock.ToString()) } @__args
if (`$null -ne `$__res) { ConvertTo-Json -InputObject @(`$__res) -Depth 6 -Compress }
"@
        $encoded = [Convert]::ToBase64String([System.Text.Encoding]::Unicode.GetBytes($inner))

        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $exe
        $psi.Arguments = "-NoProfile -NonInteractive -EncodedCommand $encoded"
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true

        $proc = New-Object System.Diagnostics.Process
        $proc.StartInfo = $psi

        $stdoutBuilder = New-Object System.Text.StringBuilder
        $stderrBuilder = New-Object System.Text.StringBuilder
        $outTask = $null
        $errTask = $null

        [void]$proc.Start()
        $outTask = $proc.StandardOutput.ReadToEndAsync()
        $errTask = $proc.StandardError.ReadToEndAsync()

        $finished = $proc.WaitForExit($TimeoutSeconds * 1000)
        if (-not $finished) {
            try { $proc.Kill() } catch {}
            return [PSCustomObject]@{
                TimedOut = $true
                Error    = "Probe exceeded timeout (${TimeoutSeconds}s)"
                Value    = $FallbackValue
            }
        }

        [void]$proc.WaitForExit()
        $stdout = if ($outTask.Wait(1000)) { $outTask.Result } else { '' }
        $stderr = if ($errTask.Wait(1000)) { $errTask.Result } else { '' }

        if ($proc.ExitCode -ne 0) {
            $errMsg = if (-not [string]::IsNullOrWhiteSpace($stderr)) { $stderr.Trim() } else { "Child process exited with code $($proc.ExitCode)" }
            return [PSCustomObject]@{
                TimedOut = $false
                Error    = $errMsg
                Value    = $FallbackValue
            }
        }

        if ([string]::IsNullOrWhiteSpace($stdout)) {
            return [PSCustomObject]@{
                TimedOut = $false
                Error    = $null
                Value    = $FallbackValue
            }
        }

        $parsed = $stdout.Trim() | ConvertFrom-Json
        return [PSCustomObject]@{
            TimedOut = $false
            Error    = $null
            Value    = $parsed
        }
    }
    catch {
        return [PSCustomObject]@{
            TimedOut = $false
            Error    = $_.Exception.Message
            Value    = $FallbackValue
        }
    }
    finally {
        if ($null -ne $proc) {
            try { $proc.Dispose() } catch {}
        }
        Remove-Item -LiteralPath $outFile, $errFile -Force -ErrorAction SilentlyContinue
    }
}

function Protect-SanitizedText {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory = $false)]
        [AllowNull()]
        [AllowEmptyString()]
        [string]$Text
    )

    if ([string]::IsNullOrEmpty($Text)) { return $Text }

    $out = $Text

    # Mask user profile path before raw username to avoid partial replacements
    if (-not [string]::IsNullOrWhiteSpace($env:USERPROFILE)) {
        $escProfile = [regex]::Escape($env:USERPROFILE)
        $out = [regex]::Replace($out, $escProfile, 'C:\Users\<USER>', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
        $fwdProfile = [regex]::Escape($env:USERPROFILE.Replace('\', '/'))
        $out = [regex]::Replace($out, $fwdProfile, 'C:/Users/<USER>', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    }

    # Mask any non-system C:\Users\<name> segment including Windows 8.3 short names (e.g. SHORTN~1)
    $out = [regex]::Replace(
        $out,
        '(?i)([A-Z]:\\Users\\)(?!Public\\|Default\\|All Users\\|<USER>\\)[^\\/:*?"<>|\r\n]+',
        '${1}<USER>'
    )
    $out = [regex]::Replace(
        $out,
        '(?i)([A-Z]:/Users/)(?!Public/|Default/|All Users/|<USER>/)[^\\/:*?"<>|\r\n]+',
        '${1}<USER>'
    )

    if (-not [string]::IsNullOrWhiteSpace($env:USERNAME) -and $env:USERNAME.Length -ge 2) {
        $escUser = [regex]::Escape($env:USERNAME)
        $out = [regex]::Replace($out, "\b$escUser\b", '<USER>', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    }

    if (-not [string]::IsNullOrWhiteSpace($env:COMPUTERNAME) -and $env:COMPUTERNAME.Length -ge 2) {
        $escHost = [regex]::Escape($env:COMPUTERNAME)
        $out = [regex]::Replace($out, "\b$escHost\b", '<HOST>', [System.Text.RegularExpressions.RegexOptions]::IgnoreCase)
    }

    # Mask MAC addresses (colon or hyphen separated)
    $out = [regex]::Replace($out, '\b([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b', '<MAC>')

    # Mask private RFC1918 and Tailscale CGNAT IPv4 addresses (keep 1.1.1.1 / 8.8.8.8 probe targets intact)
    $out = [regex]::Replace($out, '\b10\.\d{1,3}\.\d{1,3}\.\d{1,3}\b', '<LAN_IP>')
    $out = [regex]::Replace($out, '\b192\.168\.\d{1,3}\.\d{1,3}\b', '<LAN_IP>')
    $out = [regex]::Replace($out, '\b172\.(1[6-9]|2\d|3[0-1])\.\d{1,3}\.\d{1,3}\b', '<LAN_IP>')
    $out = [regex]::Replace($out, '\b100\.(6[4-9]|[7-9]\d|1[01]\d|12[0-7])\.\d{1,3}\.\d{1,3}\b', '<TS_IP>')

    return $out
}

function Get-PcTuneBackupReadiness {
    [CmdletBinding()]
    param(
        [int]$ProbeTimeoutSec = 6
    )

    # 1. System Restore Policy (DisableSR)
    $disableSR = $null
    try {
        $srKey = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows NT\SystemRestore'
        if (Test-Path -LiteralPath $srKey) {
            $srProp = Get-ItemProperty -LiteralPath $srKey -Name 'DisableSR' -ErrorAction SilentlyContinue
            if ($null -ne $srProp) { $disableSR = [int]$srProp.DisableSR }
        }
    }
    catch {
        $disableSR = $null
    }

    # 2. System Restore Points (only when policy allows and elevated)
    $isAdmin = Test-IsAdmin
    $restorePointsStatus = 'SKIPPED'
    $restorePointCount = 0
    if ($disableSR -eq 1) {
        $restorePointsStatus = 'DISABLED_BY_POLICY'
    }
    elseif (-not $isAdmin) {
        $restorePointsStatus = 'REQUIRES_ADMIN_TO_QUERY'
    }
    else {
        $rpRes = Invoke-WithTimeout -TimeoutSeconds $ProbeTimeoutSec -FallbackValue @() -ScriptBlock {
            @(Get-ComputerRestorePoint -ErrorAction Stop | Select-Object SequenceNumber, Description, CreationTime)
        }
        if ($rpRes.TimedOut) {
            $restorePointsStatus = 'TIMEOUT'
        }
        elseif ($rpRes.Error) {
            $restorePointsStatus = "ERROR: $($rpRes.Error)"
        }
        else {
            $pts = @($rpRes.Value)
            $restorePointCount = $pts.Count
            $restorePointsStatus = 'AVAILABLE'
        }
    }

    # 3. Scheduled System Image Backup task (fast Schedule.Service COM)
    $backupTask = [PSCustomObject]@{
        TaskName       = 'Windows-Daily-SystemImage-Backup'
        Found          = $false
        State          = 'NOT_FOUND'
        LastRunTime    = $null
        LastTaskResult = $null
    }
    try {
        $stateMap = @{ 0 = 'Unknown'; 1 = 'Disabled'; 2 = 'Queued'; 3 = 'Ready'; 4 = 'Running' }
        $svc = New-Object -ComObject 'Schedule.Service'
        $svc.Connect()
        $t = $svc.GetFolder('\').GetTask('Windows-Daily-SystemImage-Backup')
        if ($null -ne $t) {
            $rawState = [int]$t.State
            $stateText = if ($stateMap.ContainsKey($rawState)) { $stateMap[$rawState] } else { [string]$rawState }
            $lastRun = $null
            try {
                if ($t.LastRunTime -and $t.LastRunTime.Year -gt 1999) {
                    $lastRun = $t.LastRunTime.ToString('yyyy-MM-dd HH:mm:ss')
                }
            }
            catch {}
            $backupTask = [PSCustomObject]@{
                TaskName       = $t.Name
                Found          = $true
                State          = $stateText
                LastRunTime    = $lastRun
                LastTaskResult = $t.LastTaskResult
            }
        }
    }
    catch {
        $msg = [string]$_.Exception.Message
        $hr = $_.Exception.HResult
        if ($hr -eq -2147024891 -or $msg -match '0x80070005|Access is denied|액세스가 거부') {
            $backupTask.Found = $null
            $backupTask.State = 'REQUIRES_ADMIN_TO_QUERY'
        }
        elseif ($hr -eq -2147024894 -or $msg -match '0x80070002|cannot find|찾을 수 없') {
            $backupTask.Found = $false
            $backupTask.State = 'NOT_FOUND'
        }
        else {
            $backupTask.Found = $null
            $backupTask.State = "QUERY_ERROR: $msg"
        }
    }

    # 4. Protected core services (Defender & Windows Update)
    $protectedServices = @()
    foreach ($svcName in @('WinDefend', 'wuauserv')) {
        $svc = Get-Service -Name $svcName -ErrorAction SilentlyContinue
        if ($null -ne $svc) {
            $protectedServices += [PSCustomObject]@{
                Name      = $svc.Name
                Status    = [string]$svc.Status
                StartType = [string]$svc.StartType
                Protected = $true
            }
        }
        else {
            $protectedServices += [PSCustomObject]@{
                Name      = $svcName
                Status    = 'NOT_FOUND'
                StartType = 'UNKNOWN'
                Protected = $true
            }
        }
    }

    return [PSCustomObject]@{
        IsAdmin                = $isAdmin
        DisableSRPolicy        = $disableSR
        RestorePointsStatus    = $restorePointsStatus
        RestorePointCount      = $restorePointCount
        SystemImageBackupTask  = $backupTask
        ProtectedServices      = $protectedServices
        SnapshotFallbackActive = $true
    }
}

Export-ModuleMember -Function @(
    'Get-PcTuneProtectedDenylist',
    'Test-PcTuneTargetProtected',
    'Test-IsAdmin',
    'Invoke-WithTimeout',
    'Protect-SanitizedText',
    'Get-PcTuneBackupReadiness'
)
