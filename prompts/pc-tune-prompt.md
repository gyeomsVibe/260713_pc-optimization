# PC Tune AI 프롬프트 플레이북 (Antigravity · Claude Code · Codex)

> **영감 출처 (표본)**: `@chat_9pt` 숏폼(`PC튜닝.jpg` / `PC튜닝.mp4`)의 3단계 구조
> (`① 읽기 전용 진단 → ② 복원 지점·개별 허락·디펜더/업데이트 보호 → ③ AI 실행`)
>
> **이 저장소의 고도화 방향 (주체≠표본)**:
> 단순 프롬프트 복붙 대신, 실제 Windows/LTSC 환경에서 겪은 함정
> (`DisableSR=1` 복원 지점 정책 비활성, 느린/오류 외장 HDD `F:`의 WMI 멈춤,
> `Agent Optimized → 고성능` 전원 스킴 회귀, AI/개발 런타임과 브라우저 동시 메모리 압박,
> 국내 금융 보안 상주 프로그램, `ThrottleStop` 비침범)을 반영한 **실행형 7영역 진단·안전 튜닝 스위트**
> ([`tools/pc-tune/`](../tools/pc-tune/))로 구조화했습니다.

---

## A. 저장소 통합 프롬프트 (권장 — Notebook / Desktop 공통)

Antigravity, Claude Code, Codex 중 어느 도구에서든 그대로 붙여 넣습니다.

```text
이 저장소(260713_pc-optimization)의 tools/pc-tune/ 스위트를 사용해 내 PC를 안전하게 점검해 줘.

1. 먼저 읽기 전용 진단만 실행해(시스템 변경 금지):
   pwsh -NoProfile -File tools/pc-tune/Invoke-PcDiagnostic.ps1 -Sanitize -OutputMarkdownPath notebook/00_Project_Management/diagnostic_report_latest.md
2. P0/P1/P2/INFO/OK 우선순위 표로 핵심 병목과 근거(측정값)를 5줄 BLUF로 보고해.
3. 변경 가능한 ActionId가 있다면 먼저 -DryRun으로 현재값·제안값·롤백 방법만 보여 줘:
   pwsh -NoProfile -File tools/pc-tune/Invoke-PcTuneAction.ps1 -DryRun -ActionIds <ID1,ID2>
4. 내 명시적 허락 전에는 -Apply를 절대 실행하지 마.
5. 아래 불변 보호 목록은 어떤 경우에도 건드리지 마:
   - Windows Defender(WinDefend, Sense, WdNisSvc), Windows Update(wuauserv, UsoSvc, BITS)
   - ThrottleStop, 오디오/GPU 드라이버, 개인 파일, 브라우저 쿠키/프로필, BIOS/오버클럭
   - 기존 검증 예약 작업(Windows-Daily-SystemImage-Backup, Fix-WindowsNotifications)
```

---

## B. 범용 독립 프롬프트 (다른 Windows PC용 · Korean)

```text
내 Windows PC를 안전하게 진단·최적화하고 싶어. 아래 3단계를 반드시 지켜 줘.

[1단계: 읽기 전용 7영역 진단 — 아무것도 바꾸지 말 것]
1. 부품/전원 상태: CPU·RAM·GPU·페이지파일·활성 전원 스킴(기존 커스텀 스킴 회귀 여부)
2. 네트워크 지연: 활성 어댑터·Wi-Fi 신호/채널·Ping RTT/지터/손실·DNS 응답·NetworkThrottlingIndex
3. 브라우저 & AI/개발 메모리: 상위 12개 프로세스 그룹, 브라우저 백그라운드 정책, python/node/IDE 합계 (쿠키·프로필 절대 접근 금지)
4. 마우스/입력 끊김: 마우스 가속(MouseSpeed), DPC/Interrupt 지연, dwm/explorer 핸들, USB 선택적 절전
5. 시작 프로그램 & 비-MS 예약 작업: 뱅킹 보안 상주, 브라우저 자동 실행, 제조사 유틸리티 분류
6. 저장소 & 임시 캐시: 드라이브 여유/이상(0GB 보고 등), 물리 디스크 건강(타임아웃 보호), SSD TRIM, TEMP 용량 추정(삭제 금지)
7. 안전 준비 상태: 시스템 복원 지점 정책(DisableSR), 이미지 백업 작업, Defender/Update 상태

→ 측정 결과를 P0/P1/P2/INFO/OK 우선순위 리포트로 먼저 보고해.

[2단계: 안전 규칙 (절대 위반 금지)]
1. 바꾸기 전에 복원 지점 생성(정책상 DisableSR=1이면 레지스트리 .reg + JSON 스냅샷 + rollback.ps1 자동 생성)
2. 모든 변경은 DryRun(현재값/제안값/롤백 명령) 출력 후, 내가 승인한 항목만 하나씩 적용
3. Windows Defender·Windows Update·보안/오디오 드라이버·ThrottleStop은 절대 건드리지 않음
4. 개인 파일·브라우저 쿠키/북마크/프로필·로그인 세션 무접촉
5. BIOS·오버클럭·전압 변경 금지

[3단계: 적용 및 검증]
승인된 항목만 적용하고, 적용 직후 값을 다시 읽어 검증한 결과와 원복(Rollback) 명령 1줄을 남겨 줘.
```

---

## C. Portable Standalone Prompt (English)

```text
Safely diagnose and optimize my Windows PC following these 3 strict phases.

[Phase 1: Read-Only 7-Domain Audit — ZERO changes]
1. Hardware & Power: CPU, RAM, GPU, pagefile, active power plan (detect custom plan drift)
2. Network & Latency: Active adapters, Wi-Fi state/signal/channel, ping RTT/jitter/loss, DNS timing, NetworkThrottlingIndex
3. Browser & AI/Dev Memory: Top 12 process groups, Chrome/Edge background mode policy, python/node/IDE totals (do NOT touch cookies or profiles)
4. Mouse / Input Stutter: MouseSpeed/thresholds, DPC & Interrupt %, dwm/explorer handles, USB selective suspend
5. Startup & Scheduled Tasks: Classify banking security agents, browser auto-launch, vendor utilities, non-Microsoft enabled tasks
6. Storage & Caches: Drive free space / 0GB anomalies, timeout-guarded physical disk health, SSD TRIM, read-only TEMP size estimate (do NOT delete)
7. Safety Readiness: System Restore policy (DisableSR), system image backup tasks, Defender/Update status

-> Return a prioritized report (P0/P1/P2/INFO/OK) with measured evidence first.

[Phase 2: Immutable Safety Rules]
1. Create a System Restore Point before changes (if DisableSR=1 disables it, fail-closed with .reg + JSON snapshot + rollback.ps1 instead)
2. Show DryRun diffs (current vs proposed + exact rollback) and wait for explicit per-item approval before applying
3. Never touch Windows Defender, Windows Update, ThrottleStop, or core audio/GPU drivers
4. Never touch personal files, browser cookies, profiles, or login sessions
5. Never touch BIOS, overclocking, or voltage settings

[Phase 3: Apply & Verify]
Apply only explicitly approved reversible actions, read back to verify each change, and provide the exact 1-line rollback command.
```
