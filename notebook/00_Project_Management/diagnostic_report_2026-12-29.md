# PC Read-Only Diagnostic Report (2026-12-29T15:39:32+09:00)

> **Mode**: 100% Read-Only (시스템 변경 0건) · **Sanitized**: True · **Duration**: 68.71s

## BLUF 요약

| 항목 | 측정값 |
|---|---|
| 시스템 | Micro-Star International Co., Ltd. GL75 9SDK | Microsoft Windows 11 IoT Enterprise LTSC (Build 26100) |
| CPU / 부하 | Intel(R) Core(TM) i7-9750H CPU @ 2.60GHz (6C/12T) · Load 100% · 2592/2592 MHz |
| RAM 사용률 | 26.39 / 31.84 GB (82.9%) |
| 활성 전원 스킴 | Agent Optimized (`0482f20d-125e-4f77-82ac-8e4f1fa77b69`) |
| 진단 결과 집계 | P0: 0 · P1: 3 · P2: 1 · INFO: 2 · OK: 3 |

## 우선순위 발견 사항

| 등급 | ID | 영역 | 제목 | 근거 | ActionId | 관리자 |
|---|---|---|---|---|---|---|
| P1_HIGH | `D3-MEM-02` | D3_BrowserAndAiMemory | RAM 사용률 높음 (82.9%) | 사용: 26.39/31.84 GB / AI/개발 런타임: 20647.3MB, 브라우저: 2436.1MB / 상위: python(139개, 6841.5MB), claude(27개, 5200.1MB), chrome(22개, 2436.1MB), node(25개, 2084MB), ChatGPT(11개, 1795.6MB) | `NONE` | False |
| P1_HIGH | `D5-STR-HKLM-AhnLabSafeTransactionApplication` | D5_StartupAndTasks | 뱅킹/보안 상주 시작프로그램 감지: AhnLab Safe Transaction Application (HKLM) | 분류: HIGH_OVERHEAD_BANKING / 위치: HKLM | `NONE` | True |
| P1_HIGH | `D6-DRV-ANOM-F` | D6_StorageAndCaches | 드라이브 용량 비정상 (0 GB 보고): F: | 형식: NTFS, 총용량: 0GB (외장 HDD I/O 오류 또는 연결 불량 가능) | `NONE` | False |
| P2_MEDIUM | `D2-NET-02` | D2_NetworkLatency | NetworkThrottlingIndex 기본 제한 활성 (0x0000000a) | 현재값: 0x0000000a (비활성 권장값: 0xffffffff), 평균 RTT: 4.7 ms, DNS: 515.5 ms | `NET_DISABLE_THROTTLING` | True |
| INFO | `D1-TS-INFO` | D1_HardwarePower | ThrottleStop 실행 중 (보호 대상 유지) | 언더볼팅/PROCHOT 설정 보존 원칙에 따라 일절 변경하지 않음 | `NONE` | False |
| INFO | `D7-SR-INFO` | D7_SafetyReadiness | 시스템 복원 지점 그룹 정책으로 비활성화됨 (DisableSR=1) | LTSC 환경 정상 동작. 대체 보호: Windows-Daily-SystemImage-Backup (REQUIRES_ADMIN_TO_QUERY) + 액션별 .reg/JSON 스냅샷·rollback.ps1 | `NONE` | False |
| OK | `D1-PWR-OK` | D1_HardwarePower | 전원 스킴 상태 정상 (Agent Optimized) | 활성 GUID: 0482f20d-125e-4f77-82ac-8e4f1fa77b69 | `NONE` | False |
| OK | `D4-DPC-OK` | D4_InputMouseStutter | DPC/Interrupt 지연 정상 범위 | DPC=0%, Interrupt=0% | `NONE` | False |
| OK | `D7-SAFE-OK` | D7_SafetyReadiness | 보호 서비스(Defender·Windows Update) 무접촉 확인 | WinDefend=Running/Automatic, wuauserv=Stopped/Automatic, Admin=False | `NONE` | False |

## 안전 경계 및 보호 대상 확인

- **DisableSR 정책**: `1` (DISABLED_BY_POLICY) — LTSC 환경에서는 액션별 스냅샷(`.reg`/`snapshot.json`/`rollback.ps1`)과 시스템 이미지 백업을 기본 롤백 수단으로 사용합니다.
- **시스템 이미지 백업 작업**: `Windows-Daily-SystemImage-Backup` (상태: `REQUIRES_ADMIN_TO_QUERY`, 최근 실행: ``, 결과 코드: ``)
- **보호 서비스**: `WinDefend` = `Running` / `Automatic` (변경 금지)
- **보호 서비스**: `wuauserv` = `Stopped` / `Automatic` (변경 금지)
- **ThrottleStop**: 실행 중 = `True` (비침범 유지)

## 영역별 실측 상세

### D1. 하드웨어 & 전원
- GPU: NVIDIA GeForce GTX 1660 Ti (Driver 32.0.16.2147, OK); Intel(R) UHD Graphics 630 (Driver 31.0.101.2145, OK)
- 페이지파일 자동관리: `True`
- 등록 전원 스킴: Agent Optimized [ACTIVE], 균형 조정

### D2. 네트워크 & 지연
- 활성 어댑터: Wi-Fi (0.87 Gbps), 이더넷 (1 Gbps), Tailscale (100 Gbps)
- Wi-Fi: 상태=`connected`, 라디오=`UNKNOWN`, 신호=`99%`, 채널=`149`
- Ping (`1.1.1.1`): 평균 `4.7ms`, 지터 `2ms`, 손실 `0%` · DNS: `515.5ms`
- `NetworkThrottlingIndex`: `0x0000000a`

### D3. 브라우저 & AI/개발 런타임 메모리 (쿠키·프로필 무접촉)
- 총 프로세스: `725`개 · AI/개발 런타임 합계: `20647.3 MB` · 브라우저 합계: `2436.1 MB`
- Chrome 백그라운드 정책: `NOT_SET` · Edge 백그라운드 정책: `NOT_SET`

| 프로세스 | 개수 | WorkingSet (MB) |
|---|---:|---:|
| `python` | 139 | 6841.5 |
| `claude` | 27 | 5200.1 |
| `chrome` | 22 | 2436.1 |
| `node` | 25 | 2084 |
| `ChatGPT` | 11 | 1795.6 |
| `Antigravity` | 11 | 1715.7 |
| `svchost` | 90 | 1587.9 |
| `MsMpEng` | 1 | 1482.4 |
| `conhost` | 177 | 1315 |
| `llama-server` | 1 | 1295 |
| `codex` | 2 | 1232 |
| `pwsh` | 14 | 1192.1 |

### D4. 입력 · 마우스 · DPC/Interrupt
- 마우스 설정: Speed=`0`, Threshold1=`0`, Threshold2=`0`, Sensitivity=`20`
- DPC 시간: `0%` · Interrupt 시간: `0%`
- `dwm`: 562.7 MB (1519 handles) · `explorer`: 233.6 MB (3576 handles)
- USB 선택적 절전: AC=`UNKNOWN`, DC=`UNKNOWN`

### D5. 시작 프로그램 & 비-Microsoft 예약 작업
- 비-Microsoft 활성 예약 작업 수: `19`

| 범위 | 이름 | 분류 |
|---|---|---|
| HKCU | `Toolkit` | `VENDOR_UTILITY` |
| HKCU | `KakaoTalk` | `USER_APP` |
| HKLM | `RtkAudUService` | `PROTECTED` |
| HKLM | `AhnLab Safe Transaction Application` | `HIGH_OVERHEAD_BANKING` |
| StartupFolder | `UAOS-Mobile-HUD.vbs` | `OTHER` |

### D6. 저장소 & 임시 캐시 (삭제 없음, 용량 측정만)
- TRIM 상태: `ENABLED (0)` · PhysicalDisk 조회: `OK_CIM_FAST`

| 드라이브 | 유형 | 형식 | 여유 (GB) | 전체 (GB) | 여유 (%) |
|---|---|---|---:|---:|---:|
| `C:` | Fixed | NTFS | 81.3 | 317.1 | 25.6% |
| `D:` | Fixed | NTFS | 472 | 635.9 | 74.2% |
| `E:` | Fixed | NTFS | 263.2 | 931.4 | 28.3% |
| `F:` | Fixed | NTFS | 0 | 0 | 0% |

임시 캐시 측정(읽기 전용):
- `C:\Users\<USER>\AppData\Local\Temp`: **6.2 MB** (163 files, `TOP_LEVEL_FAST`)
- `C:\Windows\Temp`: **0 MB** (0 files, `PARTIAL: Exception calling "EnumerateFiles" with "2" argument(s): "Access to the path 'C:\Windows\Temp' is denied."`)
- `C:\Windows\SoftwareDistribution\Download`: **13.2 MB** (5 files, `TOP_LEVEL_FAST`)
- AI 정션/환경 건강검진(선택): `pwsh -File notebook/01_Disk_Optimization/scripts/Test-AiEnvHealth.ps1`

## 승인 후 실행 가능한 `-DryRun` / `-Apply` / `-Rollback` 명령

> **안전 원칙**: 아래 명령은 자동 실행되지 않습니다. 먼저 `-DryRun`으로 변경 전후 값과 롤백 경로를 확인한 뒤 명시적으로 승인한 항목만 `-Apply`하세요.

```powershell
# 1) DryRun (변경 없음 — 현재값 vs 제안값 확인)
pwsh -NoProfile -File tools/pc-tune/Invoke-PcTuneAction.ps1 -DryRun -ActionIds POWER_RESTORE_AGENT_OPTIMIZED,MOUSE_DISABLE_ACCELERATION,STARTUP_DISABLE_CHROME_AUTOLAUNCH

# 2) 승인된 항목만 Apply (자동 스냅샷 + rollback.ps1 생성)
# pwsh -NoProfile -File tools/pc-tune/Invoke-PcTuneAction.ps1 -Apply -ActionIds POWER_RESTORE_AGENT_OPTIMIZED
# pwsh -NoProfile -File tools/pc-tune/Invoke-PcTuneAction.ps1 -Apply -ActionIds STARTUP_DISABLE_ITEM -TargetName CrossEXService

# 3) 롤백 (생성된 백업 폴더 지정)
# pwsh -NoProfile -File tools/pc-tune/Invoke-PcTuneAction.ps1 -Rollback -BackupDir .work/pc-tune-backups/<timestamp>
```
