# PC 최적화 프롬프트 플레이북 (`pc-tune v2` · 주체 ≠ 표본)

> 원초 영감(표본): `@chat_9pt` 숏폼 카드뉴스의 3단계 구조(읽기 전용 진단 → 복원·개별 허락·보호 목록 → AI 실행).
> 핵심 원칙(**주체 ≠ 표본**): 노트북(`MSI GL75 9SDK`, Win11 LTSC, `Agent Optimized`, `ThrottleStop`)의 설정을 데스크톱(`ASRock Z170 Gaming K6`, Win10 Education, `고성능`, `Killer E2400`)이나 다른 Windows PC에 그대로 이식하지 말고, 반드시 **선언형 호스트 프로파일(`profiles/*.psd1`)** 로 분리해 진단·조치합니다.

---

## A. 저장소 통합 프롬프트 (권장 — Desktop / Notebook / 범용 공통)

```text
이 저장소의 tools/pc-tune/ (v2)를 사용해 현재 PC를 9영역 읽기 전용 진단하세요.
1) 실행 명령 (시스템 변경 0건, 호스트 프로파일 자동 감지 + 익명화):
   powershell -NoProfile -ExecutionPolicy Bypass -File tools/pc-tune/Invoke-PcDiagnostic.ps1 -Sanitize -OutputMarkdownPath <profile.ReportDir>/diagnostic_report_latest.md
   (pwsh가 설치돼 있으면 pwsh 사용 가능)
2) 결과 보고:
   - 활성 ProfileId·매칭 근거·P0/P1/P2/INFO/OK 요약 5줄 BLUF
   - 발견 사항 표(심각도, 도메인, ID, 근거, ActionId, 권고)
   - 특히 교차 BIOS 위험 파일(예: E17E5IMS.106 on ASRock Z170), wuauserv/WinDefend 비정상, TRIM 상태, 0 GB 드라이브 이상 여부를 최우선 경고
3) 변경 미리보기 (-DryRun 기본값, 적용 금지):
   powershell -NoProfile -ExecutionPolicy Bypass -File tools/pc-tune/Invoke-PcTuneAction.ps1 -DryRun -ActionIds <ID1,ID2>
4) 절대 금지 (불변 보호 목록 + 프로파일 추가 보호 목록):
   - WinDefend, Windows Update(wuauserv/UsoSvc), 드라이버, 개인 파일, 브라우저 쿠키/프로필, BIOS/UEFI 오버클럭/XMP/언더볼팅(ThrottleStop/XTU/Afterburner)
   - 사용자 명시 승인 없이 -Apply 실행 금지. 승인 시에만 스냅샷(.reg + snapshot.json + rollback.ps1) 생성 후 지정 ActionId만 적용하고 Read-back 검증 결과를 보고할 것.
```

---

## B. 범용 독립 프롬프트 (Korean · 타 Windows PC용)

```text
당신은 Windows 성능 진단 엔지니어입니다. 다른 PC의 전원 계획명/언더볼팅 도구/OS 정책을 가정하지 말고 현재 기기를 직접 실측하세요.
1단계 (읽기 전용 9영역 진단):
  - D1 하드웨어·보드·BIOS·OS·전원 정책·페이지파일/Commit Charge
  - D2 유선/Wi-Fi 자동 분기, NetworkThrottlingIndex(미설정도 제한=10으로 판정), Ping/DNS, NIC Nagle
  - D3 브라우저(Chrome/Edge 백그라운드 정책 포함)·AI/개발 런타임 메모리(쿠키/프로필 무접촉)
  - D4 마우스 가속(0/0/0 여부) 및 DPC/Interrupt 지연
  - D5 시작프로그램(HKCU/HKLM/StartupFolder) 및 비-Microsoft 예약 작업 재귀 조회
  - D6 디스크 여유공간, 0 GB 이상 드라이브, TRIM(DisableDeleteNotify=0이 활성), PhysicalDisk/SMART
  - D7 DisableSR, 복원 지점 개수, WinDefend/wuauserv 상태
  - D8 GPU 온도/VRAM/클럭(nvidia-smi 등), HAGS, BIOS 드리프트
  - D9 필요 시 DISM /CheckHealth · sfc /verifyonly(읽기 전용)
2단계 (안전 규칙):
  - Defender·Windows Update·드라이버·개인 파일·브라우저 쿠키·BIOS/OC 절대 무변경.
  - System32 도구는 %SystemRoot% 미확장 PATH 대비 전체 경로로 실행.
  - 복원 지점이 가능하면 생성 시도(DisableSR=1이거나 24h 제한 시 실패 사유 기록) + 모든 변경 전 .reg/JSON/rollback.ps1(PS5.1/7 호환) 저장.
3단계 (승인 기반 적용):
  - -DryRun으로 전/후 값을 먼저 보여주고 사용자가 승인한 항목만 1건씩 적용·검증·롤백 명령 제시.
```

---

## C. Portable Standalone Prompt (English)

```text
Act as a Windows performance diagnostics engineer. Treat this PC strictly on its own measured state—never assume another machine's power plan, undervolt tool, or OS policy.
Phase 1 (100% read-only audit, 9 domains):
  - D1 Hardware/BaseBoard/BIOS/OS, active power plan + CPU min/boost, pagefile & commit charge
  - D2 Ethernet/Wi-Fi auto-branch, NetworkThrottlingIndex (treat missing key as default=10 throttling), ping/DNS, NIC Nagle
  - D3 Browser (incl. BackgroundModeEnabled) & AI/dev runtime RAM (never touch cookies/profiles)
  - D4 Mouse acceleration (MouseSpeed/Threshold1/2) & DPC/Interrupt %
  - D5 Startup entries (HKCU/HKLM/StartupFolder) & recursive non-Microsoft Scheduled Tasks
  - D6 Drive capacity anomalies (0 GB), TRIM (DisableDeleteNotify=0 means enabled), PhysicalDisk/SMART
  - D7 DisableSR, Restore Points, WinDefend/wuauserv state (read-only)
  - D8 GPU telemetry (nvidia-smi), HAGS, BIOS drift
  - D9 Optional DISM /CheckHealth & sfc /verifyonly
Phase 2 (safety rules):
  - Never modify Defender, Windows Update, drivers, personal files, browser cookies, or BIOS/OC settings.
  - Resolve System32 executables explicitly (guard against unexpanded %SystemRoot% in PATH).
  - Always capture pre-change .reg + snapshot.json + PS5.1/7-compatible rollback.ps1; attempt Restore Point when allowed.
Phase 3 (approval-gated apply):
  - Show Dry-Run before/after table first; apply only explicitly approved ActionIds, verify read-back, and return the 1-line rollback command.
```
