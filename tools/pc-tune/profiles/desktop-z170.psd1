@{
  ProfileId = 'desktop-z170'
  DisplayName = 'Desktop (ASRock Z170 Gaming K6 / i7-6700K / GTX 1070)'
  Match = @{
    BoardContains = 'Z170 Gaming K6'
    ModelContains = ''
    ManufacturerContains = ''
    OsMajor = 10
    FormFactor = 'Desktop'
  }
  ReportDir = 'desktop/00_Project_Management'
  ExpectedPowerPolicy = @{
    SchemeGuid = '8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c'
    SchemeName = 'High Performance'
    MinProcessorStateAC = 100
    ProcessorBoostModeAC = 2
  }
  NetworkBaseline = @{
    PrimaryType = 'Ethernet'
    NicNamePattern = 'Killer E2400'
    ExpectNetworkThrottlingIndex = '0xffffffff'
    ExpectSystemResponsiveness = 10
    ExpectTcpAckFrequency = 1
    ExpectTcpNoDelay = 1
  }
  BiosBaseline = @{
    ExpectedVersion = 'P7.50'
    Notes = 'ASRock Z170 Gaming K6 P7.50 (2018-10-18); CMOS CR2032 replaced; Stock/Non-OC unless changed in UEFI.'
  }
  ProtectedDenylistExtra = @{
    Services = @('Killer', 'Acronis', 'AcrSch2Svc')
    ProcessesAndDrivers = @('XTU', 'Afterburner', 'RivaTuner', 'RTSS', 'ASRock', 'ATuning')
    ScheduledTasks = @('CrimsonDesert-GPU-PowerCap85', 'CrimsonDesert-RSI-Watcher', 'CrimsonDesert-RSI-Periodic')
    Categories = @('BIOS', 'UEFI_OC', 'XMP', 'KillerNIC')
  }
  ForbiddenArtifacts = @(
    @{
      FileName = 'E17E5IMS.106'
      RelativePaths = @('BIOS\E17E5IMS.106')
      Reason = 'MSI GL75 9SDK (MS-17E5) notebook BIOS — flashing on ASRock Z170 Gaming K6 permanently bricks EEPROM!'
    }
  )
  ExpectedHealthScripts = @()
  RestorePolicy = @{
    PreferRestorePoint = $true
    RequireSnapshotFallback = $true
    ExpectedBackupTask = ''
    OsPolicyNote = 'Windows 10 desktop: System Restore point is attempted when DisableSR!=1 & Admin; per-action .reg/JSON/rollback.ps1 is always generated.'
  }
}
