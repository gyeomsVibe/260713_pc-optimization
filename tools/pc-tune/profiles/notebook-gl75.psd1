@{
  ProfileId = 'notebook-gl75'
  DisplayName = 'Notebook (MSI GL75 9SDK / i7-9750H / Win11 LTSC)'
  Match = @{
    BoardContains = 'MS-17E5'
    ModelContains = 'GL75'
    ManufacturerContains = 'Micro-Star'
    OsMajor = 10
    FormFactor = 'Notebook'
  }
  ReportDir = 'notebook/00_Project_Management'
  ExpectedPowerPolicy = @{
    SchemeGuid = '0482f20d-125e-4f77-82ac-8e4f1fa77b69'
    SchemeName = 'Agent Optimized'
    MinProcessorStateAC = $null
    ProcessorBoostModeAC = $null
  }
  NetworkBaseline = @{
    PrimaryType = 'WiFi'
    NicNamePattern = ''
    ExpectNetworkThrottlingIndex = '0xffffffff'
    ExpectSystemResponsiveness = $null
    ExpectTcpAckFrequency = $null
    ExpectTcpNoDelay = $null
  }
  BiosBaseline = @{
    ExpectedVersion = ''
    Notes = 'MSI GL75 9SDK undervolt managed via ThrottleStop (never reset or kill).'
  }
  ProtectedDenylistExtra = @{
    Services = @()
    ProcessesAndDrivers = @('ThrottleStop', 'SynTPEnh')
    ScheduledTasks = @('Windows-Daily-SystemImage-Backup', 'Fix-WindowsNotifications')
    Categories = @('Undervolt')
  }
  ForbiddenArtifacts = @()
  ExpectedHealthScripts = @('notebook\01_Disk_Optimization\scripts\Test-AiEnvHealth.ps1')
  RestorePolicy = @{
    PreferRestorePoint = $true
    RequireSnapshotFallback = $true
    ExpectedBackupTask = 'Windows-Daily-SystemImage-Backup'
    OsPolicyNote = 'If DisableSR=1 (LTSC policy), rely on Windows-Daily-SystemImage-Backup + per-action .reg/JSON/rollback.ps1.'
  }
}
