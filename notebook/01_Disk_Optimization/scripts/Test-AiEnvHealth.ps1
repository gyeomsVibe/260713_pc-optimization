<#
    AI 환경 건강검진 (읽기 전용)
    ------------------------------------------------------------------
    이 스크립트는 아무것도 변경하지 않는다. 판정과 보고만 한다.

    설계 근거 — 실제로 겪은 실패에서 역산한 검사 항목:
      1. 문서가 실제 상태와 어긋나 있었다        -> 정션 4중 조건 실측
      2. 파일수/바이트 비교가 거짓 PASS를 냈다   -> 열거오류 0건 강제 증명
      3. .npmrc 를 고쳐도 환경변수가 이겼다      -> 실효값 vs 기재값 대조
      4. 죽은 PATH가 진짜 문제를 가렸다          -> PATH 위생 검사
      5. 정션 대상이 또 정션이면 연쇄 붕괴한다   -> 중첩/순환 검사
      6. 고아 폴더가 조용히 쌓였다               -> 고아 탐지

    사용법:  pwsh -File D:\_migration_baseline\Test-AiEnvHealth.ps1
             pwsh -File ... -Quiet     (요약만)
#>
[CmdletBinding()]
param([switch]$Quiet)

$ErrorActionPreference = 'Continue'
$script:Fail = 0
$script:Warn = 0
$U = $env:USERPROFILE

function Section($t) { if (-not $Quiet) { Write-Host "`n=== $t ===" -ForegroundColor Cyan } }
function Ok   ($m) { if (-not $Quiet) { Write-Host "  [PASS] $m" -ForegroundColor Green } }
function Bad  ($m) { $script:Fail++; Write-Host "  [FAIL] $m" -ForegroundColor Red }
function Note ($m) { $script:Warn++; if (-not $Quiet) { Write-Host "  [WARN] $m" -ForegroundColor Yellow } }

<#
  정션 판정은 두 단계로 한다.

  왜 이렇게 하는가: .NET/PowerShell 의 LinkType·Target 속성은 해당 디렉터리를
  다른 프로세스가 열어두고 있으면 reparse point 조회에 실패해 조용히 빈 값을
  돌려준다. 실제로 Antigravity IDE 실행 중에 OpenAI / Antigravity IDE 두 정션이
  "Junction 아님" 으로 거짓 FAIL 을 냈다(fsutil 로는 정상 0xa0000003 확인됨).

  따라서 디렉터리 엔트리에서 바로 읽히는 ReparsePoint 속성을 1차 근거로 삼고,
  Target 확인은 LinkType/Target -> fsutil 순으로 폴백한다.
#>
function Get-JunctionInfo {
    param([Parameter(Mandatory)][string]$Path)

    $item = Get-Item -LiteralPath $Path -Force -ErrorAction SilentlyContinue
    if (-not $item) { return [PSCustomObject]@{ Exists = $false; IsJunction = $false; Target = $null; Source = 'none' } }

    # 1차: 디렉터리 엔트리 속성 — 핸들을 열지 않으므로 절대 실패하지 않는다
    $isJunction = [bool]($item.Attributes -band [IO.FileAttributes]::ReparsePoint)

    # 2차: 대상 경로 — 속성이 비면 fsutil 원시 조회로 폴백
    $target = $item.Target
    if ($target -is [array]) { $target = $target | Select-Object -First 1 }
    $source = 'property'
    if ([string]::IsNullOrWhiteSpace($target) -and $isJunction) {
        $raw = fsutil reparsepoint query "$Path" 2>$null
        $line = $raw | Where-Object { $_ -match 'Print\s*Name|Substitute\s*Name' } | Select-Object -First 1
        if ($line -match ':\s*(.+)$') { $target = $Matches[1].Trim() -replace '^\\\\\?\\', '' }
        $source = 'fsutil'
    }
    [PSCustomObject]@{ Exists = $true; IsJunction = $isJunction; Target = $target; Source = $source }
}

# 정션 계약: C 경로 -> D 실체. 여기가 유일한 진실의 원천이다.
$Contract = @(
    @{ c = "$U\.sonarlint";                                                     d = 'D:\AI-Models\.sonarlint' }
    @{ c = "$U\.cache";                                                         d = 'D:\AI-Models\home\.cache' }
    @{ c = "$U\.gradle";                                                        d = 'D:\AI-Models\home\.gradle' }
    @{ c = "$U\.vscode";                                                        d = 'D:\AI-Models\home\.vscode' }
    @{ c = "$U\codex-oversized-rollouts-20260726";                              d = 'D:\AI-Models\home\codex-oversized-rollouts-20260726' }
    @{ c = "$U\.antigravity-ide";                                               d = 'D:\AI-Models\home\.antigravity-ide' }
    @{ c = "$U\.antigravity_cockpit";                                           d = 'D:\AI-Models\home\.antigravity_cockpit' }
    @{ c = "$U\.gemini\antigravity-browser-profile\OptGuideOnDeviceModel";      d = 'D:\AI-Models\home\.gemini-OptGuideOnDeviceModel' }
    @{ c = "$U\AppData\Local\Android";                                          d = 'D:\AI-Models\LocalAppData\Android' }
    @{ c = "$U\AppData\Local\ms-playwright";                                    d = 'D:\AI-Models\LocalAppData\ms-playwright' }
    @{ c = "$U\AppData\Local\OpenAI";                                           d = 'D:\AI-Models\LocalAppData\OpenAI' }
    @{ c = "$U\AppData\Roaming\Antigravity IDE";                                d = 'D:\AI-Models\RoamingAppData\Antigravity IDE' }
    # .codex 자체는 rename 이 ACCESS_DENIED 로 막혀 정션을 못 건다(관리자 필요).
    # 대신 전체의 90%를 차지하는 sessions 하위만 정션으로 옮겼다 — 하위 조작은 허용되기 때문.
    @{ c = "$U\.codex\sessions";                                                d = 'D:\AI-Models\home\.codex\sessions' }
)

# 설정 계약: 실효값이 반드시 이 값이어야 한다 (환경변수가 .npmrc를 이기는 함정 대응)
$SettingContract = @(
    @{ name = 'npm cache'; actual = { (npm config get cache 2>$null) }; expect = 'D:\AI-Models\npm-cache' }
)

# 사용자 환경변수 계약: 대용량·증가형 AI 데이터의 영구 기본 위치.
# 실행 파일과 MSIX 앱까지 D로 옮긴다는 뜻은 아니다.
$EnvContract = [ordered]@{
    AI_HOME                 = 'D:\AI-Models'
    HF_HOME                 = 'D:\AI-Models\HuggingFace'
    HUGGINGFACE_HUB_CACHE   = 'D:\AI-Models\HuggingFace\hub'
    TRANSFORMERS_CACHE      = 'D:\AI-Models\HuggingFace\transformers'
    TORCH_HOME              = 'D:\AI-Models\PyTorch'
    PIP_CACHE_DIR           = 'D:\AI-Models\pip-cache'
    NPM_CONFIG_CACHE        = 'D:\AI-Models\npm-cache'
    OLLAMA_MODELS           = 'D:\AI-Models\Ollama'
    UV_CACHE_DIR            = 'D:\AI-Models\uv\cache'
    UV_PYTHON_INSTALL_DIR   = 'D:\AI-Models\uv\python'
    UV_TOOL_DIR             = 'D:\AI-Models\uv\tools'
    UV_INSTALL_DIR          = 'D:\AI-Models\bin'
}
$EnvForbidden = @('CODEX_HOME')

Write-Host "AI 환경 건강검진  $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')" -ForegroundColor White

# ── 1. 정션 4중 조건 ────────────────────────────────────────────────
Section '1. 정션 계약 (ReparsePoint / Target정확 / 대상존재 / 통과열거)'
foreach ($e in $Contract) {
    $leaf = Split-Path $e.c -Leaf
    $j = Get-JunctionInfo -Path $e.c
    if (-not $j.Exists)     { Bad "$leaf : C 경로 없음"; continue }
    if (-not $j.IsJunction) { Bad "$leaf : Junction 아님 — 일반 폴더로 되돌아갔을 수 있음"; continue }

    if ([string]::IsNullOrWhiteSpace($j.Target)) {
        # 정션인 것은 확실하나 대상을 못 읽음(다른 프로세스가 점유). FAIL 이 아니라 WARN.
        Note "$leaf : 정션 확인됨(ReparsePoint)이나 Target 조회 실패 — 앱 실행 중일 수 있음"
    }
    elseif ($j.Target.TrimEnd('\') -ne $e.d.TrimEnd('\')) {
        Bad "$leaf : Target 불일치 (실제=$($j.Target) / 계약=$($e.d))"; continue
    }

    if (-not (Test-Path $e.d)) { Bad "$leaf : D 대상 없음 -> $($e.d)"; continue }

    # C 는 D 를 가리키는 정션이므로 두 경로는 같은 디렉터리다.
    # 따라서 "C 파일수 == D 파일수" 비교는 같은 폴더를 시점만 달리해 두 번 세는 것이라
    # 정보값이 없고, 앱이 쓰는 중이면 반드시 어긋나 거짓 FAIL 을 만든다.
    # (실측: Antigravity IDE 실행 중 C=2607 / D=2608)
    # 대신 "정션을 통과해 실제로 열거되는가"(통과 가능성)를 본다.
    $probeErr = @()
    $top = @(Get-ChildItem -LiteralPath $e.c -Force -ErrorAction SilentlyContinue -ErrorVariable +probeErr)
    if ($probeErr.Count -gt 0) { Bad "$leaf : 정션 통과 열거 실패 — $($probeErr[0].Exception.Message)"; continue }
    if ($top.Count -eq 0)      { Note "$leaf : 정션은 정상이나 내용이 비어 있음" }

    $cf = @(Get-ChildItem -LiteralPath $e.c -Recurse -Force -File -ErrorAction SilentlyContinue).Count
    Ok "$leaf  ($cf 파일$(if($j.Source -eq 'fsutil'){' · target=fsutil'}))"
}

# ── 2. 열거 오류 (거짓 PASS 방지의 핵심) ─────────────────────────────
Section '2. 열거 오류 (ACL 접근거부 = 검증 신뢰 불가)'
# 이 섹션의 판정은 이 섹션에서만 센다. 전역 Fail 에 묶으면 다른 섹션이 실패했을 때
# 결과가 통째로 출력되지 않아, 정작 열거 상태를 알 수 없게 된다.
$enumBad = 0
foreach ($e in $Contract) {
    $err = @()
    Get-ChildItem $e.d -Recurse -Force -Directory -ErrorAction SilentlyContinue -ErrorVariable +err | Out-Null
    if ($err.Count -gt 0) { $enumBad++; Bad "$(Split-Path $e.d -Leaf) : 열거 불가 $($err.Count)건 — 파일수 비교를 신뢰하지 마라" }
}
if ($enumBad -eq 0) { Ok '전 대상 열거 오류 0건' }

# ── 3. 중첩 / 순환 정션 ─────────────────────────────────────────────
Section '3. 중첩·순환 정션'
foreach ($r in 'D:\AI-Models', 'D:\AI-Models\home', 'D:\AI-Models\LocalAppData', 'D:\AI-Models\RoamingAppData') {
    $it = Get-Item $r -Force -ErrorAction SilentlyContinue
    if (-not $it)              { Bad "이관 루트 없음: $r" }
    elseif ($it.LinkType)      { Bad "이관 루트가 정션임 ($r) — 연쇄 붕괴 위험" }
}
$dead = @(Get-ChildItem 'D:\AI-Models' -Recurse -Force -Directory -ErrorAction SilentlyContinue |
          Where-Object { $_.Attributes -match 'ReparsePoint' -and -not (Test-Path $_.Target) })
if ($dead.Count) { $dead | ForEach-Object { Bad "끊어진 정션: $($_.FullName) -> $($_.Target)" } }
else             { Ok '이관 루트 정상 · 끊어진 정션 0건' }

# ── 4. 설정 실효값 vs 계약값 ────────────────────────────────────────
Section '4. 설정 실효값 (환경변수가 설정파일을 이기는 함정)'
foreach ($s in $SettingContract) {
    $a = (& $s.actual)
    if ($a -is [array]) { $a = $a -join '' }
    $a = "$a".Trim()
    if ($a -eq $s.expect) { Ok "$($s.name) = $a" }
    else                  { Bad "$($s.name) 불일치  실효='$a'  계약='$($s.expect)'" }
}

# ── 4-B. 영구 사용자 환경변수 계약 ─────────────────────────────────
Section '4-B. AI 기본경로 환경변수 (User 범위 / 대상존재 / 금지변수)'
$envBad = 0
foreach ($name in $EnvContract.Keys) {
    $expect = $EnvContract[$name]
    $actual = [Environment]::GetEnvironmentVariable($name, 'User')
    if ($actual -ne $expect) {
        $envBad++
        Bad "$name 불일치  실제='$actual'  계약='$expect'"
        continue
    }
    if (-not (Test-Path -LiteralPath $expect)) {
        $envBad++
        Bad "$name 대상 없음 -> $expect"
        continue
    }
    Ok "$name = $actual"
}
if ($envBad -eq 0) { Ok "사용자 환경변수 $($EnvContract.Count)개가 모두 D를 가리키며 대상이 존재함" }

$forbiddenBad = 0
foreach ($name in $EnvForbidden) {
    $actual = [Environment]::GetEnvironmentVariable($name, 'User')
    if (-not [string]::IsNullOrWhiteSpace($actual)) {
        $forbiddenBad++
        Bad "금지 변수 $name 이 사용자 환경에 남아 있음: '$actual'"
    }
}
if ($forbiddenBad -eq 0) { Ok "금지 변수 $($EnvForbidden -join ', ') 미설정 확인" }

# ── 5. PATH 위생 ────────────────────────────────────────────────────
Section '5. PATH 위생'
$pth  = ([Environment]::GetEnvironmentVariable('Path','User') -split ';') | Where-Object { $_ }
$gone = @($pth | Where-Object { -not (Test-Path $_) })
$dup  = @($pth | ForEach-Object { $_.TrimEnd('\').ToLower() } | Group-Object | Where-Object { $_.Count -gt 1 })
if ($gone.Count) { $gone | ForEach-Object { Note "죽은 경로: $_" } }
if ($dup.Count)  { $dup  | ForEach-Object { Note "중복 경로: $($_.Name) x$($_.Count)" } }
if (-not $gone.Count -and -not $dup.Count) { Ok "$($pth.Count)건 전부 유효 · 중복 없음" }

# ── 6. 고아 / 잔여물 ────────────────────────────────────────────────
Section '6. 고아 폴더 · .bak 잔여물'
$baks = @(Get-ChildItem $U, "$U\AppData\Local", "$U\AppData\Roaming" -Force -Directory -ErrorAction SilentlyContinue |
          Where-Object { $_.Name -like '*.bak' })
if ($baks.Count) { $baks | ForEach-Object { Note ".bak 잔존: $($_.FullName)" } } else { Ok '.bak 잔여물 0건' }

# 주의: 실제 고아(예: LocalAppData\npm-cache 잔여)를 여기에 추가해 경고를 숨기지 마라.
# 경고는 정리 대상이 남아 있다는 신호이고, 숨기면 영원히 방치된다.
$known = $Contract.d + @('D:\AI-Models\npm-cache','D:\AI-Models\Ollama','D:\AI-Models\home\.codex')
$orphan = @(Get-ChildItem 'D:\AI-Models\home','D:\AI-Models\LocalAppData','D:\AI-Models\RoamingAppData' -Force -Directory -ErrorAction SilentlyContinue |
            Where-Object { $known -notcontains $_.FullName })
if ($orphan.Count) { $orphan | ForEach-Object { Note "계약에 없는 D 폴더: $($_.FullName)" } } else { Ok '고아 폴더 0건' }

# ── 7. 용량 임계치 ──────────────────────────────────────────────────
Section '7. 용량 임계치 (C 경보선 35% / 목표 40%)'
foreach ($dl in 'C', 'D') {
    $v = Get-Volume -DriveLetter $dl
    $pct = [math]::Round($v.SizeRemaining / $v.Size * 100, 2)
    $gb  = [math]::Round($v.SizeRemaining / 1GB, 2)
    if     ($dl -eq 'C' -and $pct -lt 35) { Bad  "C: $pct% ($gb GB) — 경보선 미만" }
    elseif ($dl -eq 'C' -and $pct -lt 40) { Note "C: $pct% ($gb GB) — 목표 40% 미달" }
    else                                  { Ok   "${dl}: $pct% ($gb GB)" }
}

# ── 종합 ────────────────────────────────────────────────────────────
Write-Host ''
if ($script:Fail -gt 0) { Write-Host "종합: FAIL $script:Fail 건 / WARN $script:Warn 건" -ForegroundColor Red;    exit 1 }
elseif ($script:Warn -gt 0) { Write-Host "종합: 정상 (WARN $script:Warn 건 — 조치 권장)" -ForegroundColor Yellow; exit 0 }
else { Write-Host '종합: 전 항목 정상' -ForegroundColor Green; exit 0 }


