# 🖥️ 데스크톱 PC 환경 최적화 (Desktop PC Optimization)

이 디렉터리는 데스크톱 PC 환경에서 AI 연산, 로컬 에이전트 실행 및 대용량 컴파일 등 개발 생산성 극대화를 목표로 최적화(Optimization)를 진행하고 환경을 격리 관리하는 공간입니다.

모든 최적화 절차는 `안정성 검증 → 전력/지연 조율 → 적용 결과 수치화 → 복구 방안 확보` 원칙을 철저히 준수합니다.

---

## 📋 대상 시스템 사양 (System Specs)

| 분류 | 세부 항목 | 사양 |
|---|---|---|
| **기본 사양** | 메인보드 / BIOS | ASRock Z170 Gaming K6 (`BIOS P7.50`, 2018-10-18) *(구 문서 `H170` 오기 정정)* |
| | CPU | Intel(R) Core(TM) i7-6700K CPU @ 4.00GHz (4C / 8T) |
| | RAM | DDR4 32GB (31.94GB) |
| | GPU | NVIDIA GeForce GTX 1070 8GB (Driver `582.78`) |
| | OS | Microsoft Windows 10 Education 64-bit (10.0.19045) *(구 문서 `Win10 Pro` 오기 정정)* |
| **저장 장치** | SSD/HDD | Crucial CT275MX3 (`C:`), Crucial CT500MX2 (`D:`), TOSHIBA DT01ACA3 (`E:`), `TRIM=ENABLED` |
| **네트워크** | NIC | Killer E2400 Gigabit Ethernet (`TcpAckFrequency=1`, `TCPNoDelay=1`) |

---

## 🛠️ 최적화 추진 계획 및 상태

### 1. 전력 및 발열 튜닝 (Power & Thermal)
- [x] 윈도우 고성능 프로필 세부 튜닝: 최소 프로세서 상태 `10%`로 완화 (Idle 시 발열/소음 획기적 개선, 로드 시 즉시 100% 가속)

### 2. 메모리 및 지연 시간 최적화 (Memory & Latency)
- [x] 백그라운드 네트워크 대역 제한 해제 (`NetworkThrottlingIndex` = `0xffffffff` 적용)
- [x] 어댑터(Killer E2400) 레이턴시 단축 레지스트리 (`TcpAckFrequency`=1, `TCPNoDelay`=1) 주입 완료

### 3. AI 및 개발 환경 최적화 (AI & Dev Stack)
- [x] 디스크 I/O 최적화를 위한 SSD TRIM 강제 구동 (`defrag.exe /C /O` 완료)
- [x] Antigravity IDE 경량화 (불필요한 타 언어 LSP 및 중복 포맷터 등 22개 확장 프로그램 삭제 완료)
- [x] Claude Code CLI 스킬 최적화 (불필요한 3개 플러그인 삭제 완료)

### 4. `pc-tune v2` 진단 및 게임 수행도 기준 최적화 (2026-12-29)
- [x] `tools/pc-tune/` 9영역 기준선 실측 완료 (`P0=0 · P1=2 · P2=2 · INFO=2 · OK=5`, [diagnostic_report_2026-12-29.md](00_Project_Management/diagnostic_report_2026-12-29.md))
- [x] 안전 항목 적용: `MOUSE_DISABLE_ACCELERATION`(`1/6/10` → `0/0/0`), `STARTUP_DISABLE_CHROME_AUTOLAUNCH`, `BROWSER_DISABLE_BACKGROUND_MODE`(Chrome/Edge `0`) ([diagnostic_report_2026-12-29_after.md](00_Project_Management/diagnostic_report_2026-12-29_after.md))
- [x] Chrome 자동 실행 재발 영구 차단: 엔터프라이즈 정책 `LaunchOnStartupEnabled=0`·`BackgroundModeEnabled=0`(HKCU/HKLM), Edge `StartupBoostEnabled=0`, `GoogleUserPEH` 작업 비활성화
- [x] **`Crimson Desert` 게임 수행도 기준 OS 튜닝 적용** ([diagnostic_report_2026-12-29_gaming.md](00_Project_Management/diagnostic_report_2026-12-29_gaming.md)):
  - Defender 제외 4건(`Crimson Desert`, `Pearl Abyss`, `NVIDIA\DXCache`, `D3DSCache`)
  - 페이지파일 고정(`C:\ 4096–8192 MB`, `D:\ 16384 MB`, Commit Limit `36.69 → 52.69 GB`) · `MemoryCompression=True`
  - 전원(`고성능`): `PROCTHROTTLEMIN AC=100%`, `DISKIDLE AC=0`
  - MMCSS `Tasks\Games`: `Priority=6`, `Scheduling Category=High`, `SFIO Priority=High`, `SystemResponsiveness=10`, `NetworkThrottlingIndex=0xffffffff`
  - 그래픽/캡처: `GameDVR_Enabled=0`, `AppCaptureEnabled=0`, `AutoGameModeEnabled=1`, `HwSchMode=1`(Pascal GTX 1070 HAGS Off)
  - 보존된 안정화 항목: `CrimsonDesert-GPU-PowerCap85`(`85W/166.1W`), `TdrDelay=15`, `CrimsonDesert-RSI-*` 태스크 (프로파일 `desktop-z170.psd1` 보호목록 반영)
  - `Driver Booster Scheduler` 비활성화
- [ ] 재부팅 및 수동 확인: `HwSchMode=1`·`C:\` 페이지파일 상한 완전 반영을 위해 재부팅 1회 필요. `AhnLab Safe Transaction Service`(`SafeTransactionSVC`)는 커널 자가보호로 `HKLM\Run` 및 `StartupApproved\Run`을 `2`(활성)로 자동 복구함이 실측 확인됨(뱅킹용 유지 또는 프로그램 자체 제거만 가능). `wuauserv=Stopped/Disabled`는 의도적 WSUS 더미 차단 정책으로 유지.

---

## 📂 파일 구성
- [00_Project_Management/diagnostic_report_2026-12-29.md](00_Project_Management/diagnostic_report_2026-12-29.md): `pc-tune v2` 기준선 리포트 (익명화)
- [00_Project_Management/diagnostic_report_2026-12-29_after.md](00_Project_Management/diagnostic_report_2026-12-29_after.md): 안전 항목 적용 후 검증 리포트 (익명화)
- [00_Project_Management/diagnostic_report_2026-12-29_final.md](00_Project_Management/diagnostic_report_2026-12-29_final.md): 수동 검토 정리 리포트 (익명화)
- [00_Project_Management/diagnostic_report_2026-12-29_gaming.md](00_Project_Management/diagnostic_report_2026-12-29_gaming.md): `Crimson Desert` 게이밍 OS 튜닝 후 검증 리포트 (익명화)
- [implementation_plan.md](implementation_plan.md): 최적화 설계 및 추진 계획서
- [optimization_result.md](optimization_result.md): 전원, 네트워크 튜닝 검증 수치 및 벤치마크 결과 리포트
- [Antigravity 데스크톱 환경 기록](https://github.com/gyeomsVibe/260718_agentic-ai-platform-optimization/blob/main/antigravity/environment-desktop.md): Antigravity IDE 슬리밍 내역 및 최적의 확장 프로그램 상태 기록
- [Claude Code 데스크톱 환경 기록](https://github.com/gyeomsVibe/260718_agentic-ai-platform-optimization/blob/main/claude/environment-desktop.md): Claude Code의 로컬 스킬 및 권한 설정 상세 가이드
- `scratch/`: 최적화 관련 로컬 실행 스크립트 및 복구(Rollback) 스크립트 저장소 (아래 복구 경로 참조)

---

## ↩️ 롤백 (Rollback) 및 복구 경로

시스템 설정 튜닝(전원, 네트워크)을 최적화 적용 전 순정 상태로 안전하게 복구하고 싶으신 경우, 아래 경로에 있는 배치 스크립트를 관리자 권한으로 실행하시기 바랍니다.

- **복구 스크립트**: [desktop/scratch/rollback_optimization.bat](scratch/rollback_optimization.bat)
