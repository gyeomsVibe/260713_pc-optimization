# PC 진단 리포트 (pc-tune v2 · 9영역 읽기 전용)

- **시각**: `2026-12-29T23:08:19+09:00` · **모드**: `100% Read-Only (시스템 변경 0건)` · **익명화**: `True` · **소요**: `11.75s`
- **활성 프로파일**: `desktop-z170` (Desktop (ASRock Z170 Gaming K6 / i7-6700K / GTX 1070)) · 매칭: `AUTO_MATCH(score=65)`
- **요약**: `P0: 0 · P1: 2 · P2: 0 · INFO: 2 · OK: 6`

## 1. 주요 발견 사항

| 심각도 | 도메인 | ID | 항목 | 근거 | ActionId | 권고 |
|---|---|---|---|---|---|---|
| **OK** | D1 | `D1-PWR-OK` | 전원 정책 정상 | Active=고성능 (8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c), MinProcAC=100%, BoostAC=2 | `NONE` |  |
| **INFO** | D1 | `D1-PWR-3P` | 서드파티 전원 구성표 존재 (Driver Booster) | Name=Driver Booster Power Plan, Guid=e52fc7cf-45ab-4181-975d-2ee7e08fbfd5, Active=False | `NONE` | 미사용 시 수동 제거 여부 검토(자동 삭제 안 함) |
| **OK** | D2 | `D2-NET-OK` | 네트워크 지연/스로틀링 양호 | NTI=0xffffffff, SysResp=10, PingAvg=3.5ms, Jitter=1ms, Loss=0%, DNS=8.9ms | `NONE` |  |
| **OK** | D3 | `D3-MEM-OK` | 메모리 여유 양호 | RAM 6.04/31.94 GB (18.9%), Commit 13.3%, AI/Dev=1705.4MB, Browser=2202.3MB | `NONE` |  |
| **OK** | D4 | `D4-DPC-OK` | 입력·DPC 상태 양호 | DPC=%, Interrupt=%, MouseSpeed=0 (0/0) | `NONE` |  |
| **P1_HIGH** | D5 | `D5-STR-HKLM_Run-AhnLab Safe Transaction Application` | 금융 보안 상주 시작프로그램 (HKLM_Run) | AhnLab Safe Transaction Application | `NONE` | HKLM 항목은 관리자 수동 검토 필요(자동 조치 미지원) |
| **OK** | D6 | `D6-DISK-OK` | 물리 디스크 상태 정상 | 3개 디스크 모두 Healthy, TRIM=ENABLED | `NONE` |  |
| **INFO** | D7 | `D7-SR-EMPTY` | 생성된 시스템 복원 지점 없음 (0건) | DisableSR=NOT_SET, Admin=True — 변경 전 RESTORE_POINT_CREATE 및 스냅샷 권장 | `NONE` |  |
| **P1_HIGH** | D7 | `D7-WU-DISABLED` | Windows Update 서비스 비활성화됨 (보호 대상, 수동 검토) | wuauserv=Stopped/Disabled | `NONE` | 도구는 wuauserv를 절대 자동 변경하지 않음 — 의도된 설정인지 사람이 확인 |
| **OK** | D8 | `D8-GPU-OK` | GPU 텔레메트리 정상 | NVIDIA GeForce GTX 1070, 582.78, 49, 638 MiB, 8192 MiB, 39.02 W, 1632 MHz, 4006 MHz | `NONE` |  |

## 2. 도메인 요약

### D1 · 하드웨어 / 전원 / 페이지파일
- **보드 / BIOS**: `ASRock Z170 Gaming K6` · BIOS `P7.50` (`2018-10-18`)
- **OS**: `Microsoft Windows 10 Education` · `10.0.19045 (Build 19045)`
- **CPU**: `Intel(R) Core(TM) i7-6700K CPU @ 4.00GHz` (4C/8T, Load `6%`, `4008/4008 MHz`)
- **RAM / Commit**: `6.04 / 31.94 GB (18.9%)` · Commit `7.02 / 52.69 GB (13.3%)`
- **전원 계획**: `고성능` (`8c5e7fda-e8bf-4a96-9a85-a6e23a8c635c`) · 최소 CPU AC `100%` · Boost AC `2`
- **페이지파일**: 자동관리 `False` · 설정 `C:\pagefile.sys: 4096-8192 MB; D:\pagefile.sys: 16384-16384 MB` · 사용 `C:\pagefile.sys: 0/4864 MB (Peak 0 MB); D:\pagefile.sys: 0/16384 MB (Peak 0 MB)`

### D2 · 네트워크 / 지연
- **기본 유형**: `Ethernet` · **NTI**: `0xffffffff` · **SystemResponsiveness**: `10`
- **Ping(1.1.1.1)**: Avg `3.5 ms` · Jitter `1 ms` · Loss `0%` · DNS `8.9 ms`
- **NIC**: `Killer E2400 Gigabit Ethernet Controller` (1000 Mbps) · `TcpAckFrequency=1`, `TCPNoDelay=1`

### D3 · 브라우저 / AI 런타임 메모리 (상위 12)
- AI/개발 런타임 합계: `1705.4 MB` · 브라우저 합계: `2202.3 MB` · 백그라운드 정책: Chrome=`0`, Edge=`0`
- `chrome`: 20개 / `2202.3 MB`
- `Antigravity`: 11개 / `1528.9 MB`
- `svchost`: 64개 / `773.8 MB`
- `NVIDIA Overlay`: 5개 / `400.5 MB`
- `MsMpEng`: 1개 / `337.1 MB`
- `language_server`: 1개 / `296.5 MB`
- `SearchApp`: 1개 / `183 MB`
- `powershell`: 2개 / `176.5 MB`
- `nvcontainer`: 4개 / `171.3 MB`
- `explorer`: 1개 / `155.9 MB`
- `NVDisplay.Container`: 2개 / `106.1 MB`
- `StartMenuExperienceHost`: 1개 / `87 MB`

### D4 · 입력 / 마우스 / DPC
- `MouseSpeed=0` · `Threshold1=0` · `Threshold2=0` · DPC `%` · Interrupt `%`

### D5 · 시작프로그램 / 작업 스케줄러 (비-Microsoft 재귀 조회)
- 시작프로그램: `2`건 · 비-Microsoft 예약 작업: `18`건
- [`HKCU_Run`] `KakaoTalk` (분류: `STANDARD`, 보호: `False`)
- [`HKLM_Run`] `AhnLab Safe Transaction Application` (분류: `HIGH_OVERHEAD_BANKING`, 보호: `False`)

### D6 · 디스크 / TRIM / SMART / 교차 BIOS 안전
- **TRIM**: `ENABLED` · **PhysicalDisk 조회**: `OK` · **TEMP(최상위)**: `0 MB`
- `C:\` (Fixed): Ready=`True`, `160.12 / 256.06 GB` 여유 (`37.5%` 사용)
- `D:\` (Fixed): Ready=`True`, `258.59 / 465.75 GB` 여유 (`44.5%` 사용)
- `E:\` (Fixed): Ready=`True`, `1464.99 / 2794.5 GB` 여유 (`47.6%` 사용)
- Disk `2`: `ATA Crucial_CT275MX3` (SSD, `256.2 GB`, `Healthy`, Temp=`31C`, Wear=`0%`)
- Disk `1`: `ATA Crucial_CT500MX2` (SSD, `465.8 GB`, `Healthy`, Temp=`33C`, Wear=`0%`)
- Disk `0`: `ATA TOSHIBA DT01ACA3` (HDD, `2794.5 GB`, `Healthy`, Temp=`33C`, Wear=`0%`)

### D7 · 안전 / 복원 준비도
- **DisableSR**: `NOT_SET` · **복원 지점 상태**: `NONE_FOUND` (개수: `0`) · **Admin**: `True`
- **정책 안내**: Windows 10 desktop: System Restore point is attempted when DisableSR!=1 & Admin; per-action .reg/JSON/rollback.ps1 is always generated.
- 보호 서비스 `WinDefend`: Status=`Running`, StartType=`Automatic`
- 보호 서비스 `wuauserv`: Status=`Stopped`, StartType=`Disabled`
- 보호 서비스 `UsoSvc`: Status=`Running`, StartType=`Manual`

### D8 · GPU / 열 / HAGS / BIOS 드리프트
- **NVIDIA Telemetry**: `NVIDIA GeForce GTX 1070, 582.78, 49, 638 MiB, 8192 MiB, 39.02 W, 1632 MHz, 4006 MHz` · **HAGS(HwSchMode)**: `1` · **BIOS 드리프트**: `False` (기대: `P7.50`)

### D9 · OS 무결성
- **DISM CheckHealth**: `SKIPPED (use -DeepScan)` · **SFC VerifyOnly**: `SKIPPED (use -DeepScan)`