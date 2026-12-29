@{
  ProfileId = 'generic-win'
  DisplayName = 'Generic Windows 10/11 PC (Zero Device-Specific Assumptions)'
  Match = @{
    BoardContains = ''
    ModelContains = ''
    ManufacturerContains = ''
    OsMajor = 0
    FormFactor = 'Any'
  }
  ReportDir = 'reports'
  ExpectedPowerPolicy = @{
    SchemeGuid = ''
    SchemeName = ''
    MinProcessorStateAC = $null
    ProcessorBoostModeAC = $null
  }
  NetworkBaseline = @{
    PrimaryType = 'Auto'
    NicNamePattern = ''
    ExpectNetworkThrottlingIndex = '0xffffffff'
    ExpectSystemResponsiveness = $null
    ExpectTcpAckFrequency = $null
    ExpectTcpNoDelay = $null
  }
  BiosBaseline = @{
    ExpectedVersion = ''
    Notes = 'No hardware-specific BIOS baseline loaded.'
  }
  ProtectedDenylistExtra = @{
    Services = @()
    ProcessesAndDrivers = @()
    ScheduledTasks = @()
    Categories = @()
  }
  ForbiddenArtifacts = @()
  ExpectedHealthScripts = @()
  RestorePolicy = @{
    PreferRestorePoint = $true
    RequireSnapshotFallback = $true
    ExpectedBackupTask = ''
    OsPolicyNote = 'Generic Windows host: attempt System Restore point when DisableSR!=1 & Admin; always generate per-action .reg/JSON/rollback.ps1.'
  }
}
