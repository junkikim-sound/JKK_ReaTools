# JKK ReaTools 변경 기록

## 2.0.30 - 2026-12-19
- **4단계 UX·버그 수정 및 배포 워크플로우 통합**:
  - **JKK ReaTools (`2.0.9`)**: 프로젝트 폴더 열기(`OpenProjectDirectory`)가 Windows에서 바탕화면을 열던 문제를 수정하고 영문 기본(English-First) 알림으로 통일했습니다.
  - **JKK Renamer (`2.0.3`)**: 중첩 폴더 선택 상태로 실행하거나 `Number (_nn)` 토글 시 미리보기에 계층 번호(`_01`, `_02`)가 즉시 반영되지 않던 문제와 아이템 모드 형제 서브폴더 카운터를 수정했습니다.
  - **JKK Folder Items (`2.0.3`)**: 모달 경고창을 제거하고 JKK로 생성하지 않은 폴더 트랙 위 아이템도 더블클릭 접기/펼치기 및 링크가 일관되게 동작하도록 개선했으며, Setup 창 UI 문구를 English-First로 정리했습니다.
  - **JKK Media Browser (`2.0.22`)**: 상단 모든 프로그레스 바(`Sorting...`, Rescan, 분석, 캐시, 경로 편집, 인덱스 리로드)에 1.5초 지연 표시 임계값을 적용하고 Rescan·사운드 캐릭터 분석 상호 배제 안내를 추가했습니다.
  - **CI/CD 워크플로우 통합**: `jkk-auto-version.yml`의 자동 버전업 단계를 `publish-dist.yml` 시작 부분으로 통합해 푸시 시 순서 충돌을 제거했습니다.
- **3단계 네이티브 확장(C++/Obj-C++) 및 채널 전환 완료**:
  - **JKK Capture (`1.0.15` / Lua `2.0.8`)**: 네이티브 신 엔진에 좌클릭 길게 누르기 미리듣기 바(`jkk_monitor.jsfx` 연동, 60/120fps)를 구현하고 유휴 프레임 지연 드로우·브러시/텍스트 캐싱을 적용했습니다.
  - **JKK Shared (`2.0.30`) / License Activate (`1.0.10`)**: `Main`/`Staging` 저장소 전환 시 12x 병렬 다운로드·네이티브 확장 덮어쓰기 및 창 크기 동적 맞춤을 적용했습니다.

## 2.0.24 - 2026-12-17
- **JKK Media Browser (`2.0.17`) · 랜덤 재생 셔플 백 개선**: `ui/panels/center/result_random.lua`를 복원 추출(`math.random`)에서 **Fisher-Yates 셔플 백** 방식으로 교체해 현재 검색 결과를 한 바퀴 다 돌기 전까지 중복 없이 재생되도록 수정했습니다. 바퀴 전환 시 직전 항목과 겹치면 임의 위치와 교환해 `index+1` 편향을 제거했으며, 최초 호출 시 `os.time()` + `time_precise()` 기반 명시적 난수 시딩을 적용했습니다.

## 2.0.23 · 2026-12-17
- **JKK Media Browser · Favorite Filter 새 탭 열기**: `favorites_store.lua`의 `M.activate`에서 필터/폴더 즐겨찾기를 선택할 때 `ui.search.tabs.add(state, model)`로 새 빈 탭을 먼저 열어 저장된 필터 블록을 불러오도록 수정했습니다(현재 탭의 잠긴 필터 블록 유지 및 충돌 방지).
- **JKK Profiler · @changelog 정리**: `JKK_License_Activate.lua`가 `JKK_CallbackMeter.lua` 로드 실패 시에도 `r.time_precise()` 기반 타이밍을 직접 `JKK_ProfilerRuntime`에 보고하도록 폴백을 보강했으며, 전체 패키지 헤더(`.lua`/`.ext`)의 누적 `@changelog`를 최신 `[EN]`/`[KR]` 1쌍만 남기도록 정리했습니다.
- **JKK Profiler (`2.0.4`)**:
  - 창 이동 시 외곽 윈도우 오른쪽에 스크롤바가 깜빡이던 문제를 수정했습니다(내부 테이블만 스크롤).
- **JKK Shared (`2.0.18`)**:
  - `JKK_License_Activate.lua` (`1.0.2`): 버튼 색상을 `highlight`에서 `confirm` 색상으로 변경했습니다.
  - `JKK_License.lua`: `JKK_License_Activate.lua` 경로의 `Modules/../`를 정규화해 액션 리스트 중복 등록을 방지했습니다.
  - `JKK_UpdateNotice.lua`: 버튼 영문 통일(`Update in ReaPack`, `Close`), 업데이트 버튼 툴팁 제거, 하단 여백 축소, 창 크기 변경 불가(`NoResize`)를 적용했습니다.
- **JKK Media Browser (`2.0.16`)**:
  - `Unreal Game Project` 폴더 트리에서 `Ctrl+Click`으로 같은 수준 폴더 전체 열기/닫기를 지원했습니다.
  - 검색 결과 기본 정렬을 맨 왼쪽 컬럼 대신 `File Name` 오름차순으로 고정했습니다.
  - `Send to REAPER` 시 생성되는 아이템/테이크 이름(`P_NAME`)이 파일명으로 들어가도록 수정했습니다.

## 2.0.22 · 2026-12-17
- **전체 통합 및 전 패키지 버전 일괄 상향 (v1 ~ v13)**:
  - `JKK_MediaBrowser` (`2.0.15`), `JKK_Shared` (`2.0.17`), `JKK_License_Activate` (`1.0.1`), `JKK_Renderer` (`2.0.9`), `JKK_Search` (`2.0.11`), `JKK_ReaTools` (`2.0.6`)
  - `JKK_Capture` (`1.0.9`), `JKK_Visualizer` (`1.0.9`), `JKK_SQLite` (`2.0.6`), `JKK_FileDrag` (`2.0.3`)
  - ReaPack Browse packages 자동 Refresh 및 `JKK_License_Activate.lua` ImGui 컨텍스트 이중 검사·자동 복구 포함.

## 2.0.21 · 2026-12-17
- **JKK Shared (`2.0.16`)**:
  - `JKK_UpdateNotice.lua`의 `refresh_package_browser()`를 외부에 공개하고, `JKK_License_Activate.lua`(인증 완료·채널 전환·`ReaPack 열기`)에서도 `ReaPack → Browse packages`를 연 직후 자동으로 패키지 Refresh까지 실행하도록 개선했습니다.
  - `JKK_License_Activate.lua`에 `ImGui_ValidatePtr` + `ValidatePtr` 이중 검사와 컨텍스트 자동 복구(`ensure_ctx()`)를 추가해, `ReaPack_ProcessQueue` 도중 컨텍스트가 만료되어도 `JKK_ViewScale.lua:181: ImGui_PushStyleVar` 오류가 절대 발생하지 않도록 수정했습니다.

## 2.0.20 · 2026-12-17
- **전체 복구 및 버전 일괄 상향 (ReaPack 충돌 방지)**:
  - `JKK_MediaBrowser` (`2.0.14`), `JKK_Shared` (`2.0.15`), `JKK_Renderer` (`2.0.8`), `JKK_Search` (`2.0.10`), `JKK_ReaTools` (`2.0.5`) — v1~v12 전체 수정사항 통합 및 패치 버전 일괄 +1 상향.

## 2.0.19 · 2026-12-17
- **JKK Shared (`2.0.14`)**:
  - 테스터 라이선스 창에서 정식/테스트(Staging) 저장소를 전환할 때 `JKK_ViewScale.lua:181: ImGui_PushStyleVar: expected a valid ImGui_Context*` 오류가 발생하던 문제를 수정했습니다.
  - `ReaPack_ProcessQueue` / `ReaPack_BrowsePackages` 호출을 ImGui 프레임 바깥(`loop()` 시작부)으로 분리하고, `trigger_channel_switch`의 중복 `migrate_reapack` 호출을 제거했으며, `ImGui_ValidatePtr(ctx, 'ImGui_Context*')` 안전 가드를 추가했습니다.

## 2.0.18 · 2026-12-17
- **JKK Shared (`2.0.13`)**:
  - `JKK_License_Activate.lua`와 `JKK_UpdateNotice.lua`에서 구형 `/api/bundle` ZIP 직접 다운로드 절차를 제거했습니다.
  - 라이선스 인증 완료, 채널 전환, 업데이트 알림 클릭 시 모두 ReaPack 저장소 자동 등록·동기화 후 `ReaPack → Browse packages (JKK_ReaTools)`로 바로 연결되도록 완전히 일원화했습니다.

## 2.0.17 · 2026-12-17
- **JKK Media Browser (`2.0.13`)**:
  - **`@` 폴더 검색 강화** (`ui/panels/left/folder_search_aliases.lua`): 기존 단일 연속 문자열 매칭에서 다중 키워드 AND 검색(예: `@Boom Euro` → `Boom Library - Europian`), 상위/하위 경로 조합 검색(예: `@sfx hit` → `SFX/Combat/HIT`), 단어 경계·순서·현재 폴더명 우선 점수 정렬, 1글자 오타 보정(`@Boom European` ↔ `Europian`), 이니셜/축약 퍼지 검색까지 지원하도록 업그레이드했습니다.
  - `Database Source` 데이터베이스 선택 콤보박스(`##current_database_select`)에 `ScrollbarSize = 0`과 `ImGui_ComboFlags_HeightLargest`를 함께 적용해 세로 스크롤바를 완전히 제거했습니다.
  - `Settings > General`의 `Close browser after Send to REAPER` 바로 위에 **Destructive edit** (`파괴 편집`) 체크박스와 줄바꿈 정리된 영문/한국어 툴팁을 배치했습니다.
    - **꺼짐 (기본값, 비파괴 편집)**: `Pitch`, `Rate`, `Reverse`, 영역 선택, 리전 선택 드래그 시 `Send to REAPER`와 동일하게 REAPER Arrange에 직접 드래그해 앞뒤 원본 구간과 비파괴 속성을 그대로 유지합니다(REAPER Arrange 전용).
    - **켜짐 (파괴 편집)**: 선택 구간 및 `Pitch`/`Rate`/`Reverse`를 24-bit WAV로 렌더링해 Windows 네이티브 파일 드래그로 넘기므로 REAPER, 서드파티 플러그인, Windows 탐색기 어디든 드롭할 수 있습니다.

## 2.0.16 · 2026-12-17
- **JKK Media Browser (`2.0.11`)**:
  - `Pitch`, `Rate`, `Reverse`, 구간 선택, `Region` 및 미저장 프로젝트 언리얼 드래그 시 Windows 네이티브 파일 드래그가 실패하던 원인(`storage/paths.lua`의 `drag_exports`/`unreal_exports` 화이트리스트 누락, 내보내기 경로 폴백, 베이킹 전 `UpdateItemInProject` 호출)을 완전히 수정했습니다.
  - 검색 결과 우클릭(`Selected files` / `Displayed results`)에 선택한 파일의 메타데이터만 다시 읽는 `Rescan metadata`를 복구했습니다.
  - `Create Database` 팝업에서 `DB Name` 상단 여백과 `Create`/`Cancel` 하단 여백을 동일하게 맞추고, `DB Name` 라벨과 텍스트 입력창을 세로 중앙 정렬했습니다.
  - 고속 네이티브 스펙트로그램 도입에 따라 불필요해진 `.jkksp` 캐시 빌드 메뉴 및 체크박스를 Folder Directory·Edit & Rescan·Search Results 우클릭 전반에서 제거했습니다(`.reapeaks` 유지).
  - 우클릭 메뉴의 `Analyze missing and new` / `Analyze all` 라벨을 `Analyze sound character missing and new` / `Analyze sound character all`로 명확히 변경했습니다.
- **JKK Renderer (`2.0.7`)**:
  - 렌더 미리보기 파일 목록에서 파일명·샘플레이트·채널 열 사이에 가로 여백(`CellPadding`)을 추가해 긴 파일명에서도 가독성이 깨지지 않도록 개선했습니다.
- **JKK Shared (`2.0.12`) & Cloudflare Worker (`worker/worker.js`)**:
  - 개인 인증 키와 GitHub 원본 주소가 노출되지 않는 공용 정식 ReaPack 채널(`https://jkk-reatools-gate.junkikim-sound.workers.dev/index.xml`, 커스텀 도메인 자동 대응)을 추가하고 `JKK_License.lua`의 기본 저장소 주소를 전환했습니다.

## 2.0.15 · 2026-12-17
- **JKK Media Browser (`2.0.10`)**:
  - 재생 중 `Rate` 변경 시 SWS `D_POSITION`을 `source_pos / new_rate`로 즉시 재동기화해 재생바 위치와 실제 오디오 타이밍이 어긋나던 문제를 수정했습니다.
  - 언리얼 에셋의 REAPER 전송 및 드래그 복구: 미저장 REAPER 프로젝트에서도 안전 폴더로 내보내 삽입되도록 개선하고, 아직 미리듣지 않은 언리얼 항목을 드래그할 때도 자동 추출 후 전송되도록 수정했습니다.
  - Windows 네이티브 파일 드래그 통합: `Pitch`, `Rate`, `Reverse`, 구간 선택, `Region`, `Unreal` 에셋 드래그 시에도 자체 네모칸 대신 24-bit WAV로 즉시 베이킹해 윈도우 네이티브 파일 드래그(`JKK_StartFileDrag`)로 REAPER·플러그인·탐색기에 바로 넣을 수 있도록 업그레이드했습니다.
- **JKK ReaTools (`2.0.4`)**:
  - 런처 버튼 툴팁에서 `(running: click to close)` 문구를 제거해 스크립트 이름만 깔끔하게 표시합니다.
- **JKK Renderer (`2.0.6`)**:
  - FFmpeg 온라인 자동 설치 수정: PowerShell 호출에 `-ExecutionPolicy Bypass`를 추가하고, Windows PowerShell 5.1(`.NET Framework`)의 TLS 1.2/1.3 활성화·`User-Agent`·기본 프록시 자격증명·`github-releases.githubusercontent.com` 리다이렉트 허용을 적용해 일반 Windows PC에서도 온라인 설치가 정상 동작하도록 수정했습니다.
- **ReaPack 익스텐션 표시 이름 통일 (동기화 시 이전 이름 자동 대체)**:
  - `JKK Media Browser (File drag Engine for Windows)` (`2.0.2`)
  - `JKK Shared (Backend Engine)` (`2.0.5`)
  - `JKK Visualizer (Engine)` (`1.0.8`)
  - `JKK Capture (Engine)` (`1.0.8`)

## 2.0.14 · 2026-12-17
- **JKK Shared (`2.0.11`)**:
  - `JKK Settings`의 `Open JKK Startup` 버튼에 영어/한국어 안내 툴팁 추가 (REAPER 시작 시 업데이트 알림 창 자동 실행을 위한 SWS Global Startup Action 등록 안내).
  - `JKK License` 업데이트 일원화: `최신 업데이트` 원클릭 적용 시 업데이트 알림 캐시(`bundle_rev`)를 즉시 갱신해 열린 도구들의 빨간 점(Red dot)이 ReaPack `Browse packages` 없이 바로 사라지도록 개선하고, 시작 업데이트 알림 창도 라이선스 인증 상태에서는 `지금 업데이트` 단일 버튼으로 통합 (네이티브 `.ext` 업데이트 시에만 `ReaPack (.ext)` 보조 버튼 표시).
- **JKK SQLite (`2.0.4`)**:
  - 언리얼 `.uasset` SoundWave 멀티스레드 C++ 스캐너(`JKK_Scan_Start` mode 6)와 JKK Search용 다중 루트 고속 확장자/번들 스캐너(`mode 7`) 추가.
  - C++ 메타데이터(`mode 2`) 및 오디오 워커 스레드 상한을 16개로, 오디오 배치 상한을 256 → 512로 확장.
- **JKK Media Browser (`2.0.9`)**:
  - 검색 결과 메타데이터 일괄 리스캔(*Rescan current results*)을 C++ 멀티스레드 배치 스캔(256개/배치, 미지원 포맷은 REAPER `PCM_Source`로 자동 폴백)으로 전환.
  - Sound Character 분석 배치를 384개(구버전 DLL에서는 256개로 자동 조정), 워커 수를 12개로 확장.
  - 언리얼 게임 프로젝트 카탈로그 스캔을 C++ 멀티스레드 Mode 6 스캐너(구버전 Lua 자동 폴백 포함)로 가속.
- **JKK Search (`2.0.9`)**:
  - 퀵 리스캔 및 인덱스 재구축 시 Windows 플러그인 폴더, FX Chain, Track Template 스캔을 C++ Mode 7 백그라운드 스캐너(구버전 Lua 자동 폴백 포함)로 가속.

## 2.0.13 · 2026-12-17
- **JKK Media Browser (`2.0.8`)**:
  - Folder Directory 행 간 1~2px 중첩 영역 제거 (빈틈 0px · 중첩 0px 반열린 구간 판정).
  - `Current Project`, `Unreal Game Project`, `Database Folder` 루트 아이콘과 텍스트 세로 중앙 정렬 통일.
  - 상단 툴바 `Same Folder` 버튼 및 우클릭 메뉴에서 언리얼 에셋 선택 시 미리듣기 캐시 폴더가 아닌 언리얼 폴더 계층으로 탐색 및 트리 자동 펼침.
  - `HISTORY`에서 언리얼 에셋이 `audio.wav` 대신 실제 언리얼 에셋 이름으로 기록되도록 수정하고, Current Project 항목은 `(Project)`, Unreal Game Project 항목은 `(Unreal)` 접두어 표시 및 클릭 이동 지원.
- **JKK Search (`2.0.8`)**:
  - 포커스 아웃 시 창 닫기 옵션 활성화 상태에서 Refresh 시 창이 닫히지 않도록 보호하고, 플러그인 재스캔 완료 후 JKK Search로 포커스 자동 복귀.
- **JKK Shared (`2.0.10`)**:
  - `JKK Startup`의 `Open on startup` 콤보박스 내 스크롤바 제거.

## 2.0.12 · 2026-12-17 (C++ 공통 헤더 리팩터링 및 네이티브 OS 폴더 열기)

ReaPack의 **Synchronize packages**에서 변경된 패키지(JKK Media Browser `2.0.7`, JKK Search `2.0.7`, JKK Renderer `2.0.5`, JKK SQLite `2.0.3`, JKK Capture Native Engine `1.0.7`, JKK Visualizer Native Engine `1.0.7`)를 업데이트한 뒤 REAPER를 다시 시작하세요.

- **공통 C++ 헤더 (`Extensions/common/`) · JKK Capture Native Engine (`1.0.7`) · JKK Visualizer Native Engine (`1.0.7`)**: Windows·macOS에 중복 구현되어 있던 멀티모니터 가시성 검사, 창 좌표 파싱·포맷, 언독 화면 이탈 복구 유틸리티를 `Extensions/common/` 공통 헤더로 통합해 유지보수 일관성을 높였습니다.
- **JKK Media Browser (`2.0.7`)**:
  - C++ 네이티브 `spec_id` 캐시·워커 경로에서 스펙트로그램이 표시되지 않던 버그를 수정했습니다.
  - Folder Directory 행 간 남아 있던 미세 클릭 불가 여백을 완전히 제거했습니다.
  - Unreal(및 Current Project) 검색 탭으로 전환할 때 기존 선택 항목이 자동 재생(Auto-Play)되지 않도록 수정했습니다.
- **JKK Search (`2.0.7`)**: `Refresh` 실행 시 `js_ReaScriptAPI`를 통해 REAPER FX Browser의 네이티브 F5(새 플러그인 스캔)를 직접 실행해, 새로 설치된 플러그인이 REAPER 재시작 없이 즉시 추가되도록 개선했습니다.
- **JKK SQLite (`2.0.3`) · JKK Renderer (`2.0.5`)**: 통합 네이티브 백엔드(`reaper_jkk_sqlite`)에 `JKK_OS_OpenFolder` API를 추가해, Windows에서는 COM(`IShellWindows` + `ShellExecuteW`)으로 이미 열린 탐색기 창을 즉시 포커스하거나 열고 macOS에서는 `posix_spawn`으로 Finder를 엽니다. `JKK Renderer`는 이를 최우선으로 호출하며, 구버전 확장 환경에서는 기존 PowerShell UTF-16LE Base64 폴백으로 안전하게 동작합니다.

## 2.0.11 · 2026-12-17 (네이티브 확장 Windows 빌드 수정)

ReaPack의 **Synchronize packages**에서 변경된 패키지(JKK Capture Native Engine `1.0.6`, JKK Visualizer Native Engine `1.0.6`)를 업데이트한 뒤 REAPER를 다시 시작하세요.

- **JKK Capture Native Engine (`1.0.6`) · JKK Visualizer Native Engine (`1.0.6`)**: Windows 언독 화면 이탈 복구 가드의 `IsRectVisibleOnScreen` 호출 인자 컴파일 오류를 수정했습니다.

## 2.0.10 · 2026-12-17 (Media Browser · Search · Renderer · 네이티브 확장 안정화)

ReaPack의 **Synchronize packages**에서 변경된 패키지(JKK Media Browser `2.0.6`, JKK Search `2.0.6`, JKK Renderer `2.0.4`, JKK Capture Native Engine `1.0.5`, JKK Visualizer Native Engine `1.0.5`)를 업데이트한 뒤 REAPER를 다시 시작하세요.

- **JKK Media Browser (`2.0.6`)**:
  - 스펙트로그램 확대 시 매번 다시 그리지 않고 전체 이미지를 UV 크롭으로 확대해 반응 속도를 개선했습니다.
  - Folder Directory 행 간 미세 공백(Unreal 루트 포함)을 제거하고, 우클릭 컨텍스트 메뉴 및 Sound Character 서브메뉴의 행 높이·스크롤바·ImGui 크기 제약 누수 문제를 정리했습니다.
  - Unreal Game Project 항목의 `Same Folder`, 하단 경로(Breadcrumb), `Show in Explorer / Open Containing Folder`가 캐시 경로 대신 실제 에셋 경로를 따르도록 수정했습니다.
  - `Send to REAPER` 좌측 콤보박스 스크롤바를 숨기고, Media Browser 탭으로 전환할 때 의도치 않은 자동 미리듣기가 실행되지 않도록 수정했습니다.
  - `Unreal Game Project`와 `Current Project`에서는 Sound Character 분석을 비활성화하되, `Current Project`의 `.reapeaks`/`.jkksp` 재구축 기능은 유지했습니다.
- **JKK Search (`2.0.6`)**: `Refresh` 버튼이 전체 인덱스 대상을 대상으로 완전한 퀵 리스캔을 수행하도록 개선했습니다.
- **JKK Renderer (`2.0.4`)**: 렌더링 완료 후 폴더 열기 시 PowerShell UTF-16LE Base64 인코딩 명령과 와일드카드(`$project` 등) 경로 안전 해석을 적용해, 한글 경로·한글 윈도우 계정·와일드카드 설정에서도 `문서(Documents)` 폴더로 잘못 열리지 않고 실제 렌더 폴더가 열리도록 수정했습니다.
- **JKK Capture Native Engine (`1.0.5`) · JKK Visualizer Native Engine (`1.0.5`)**: REAPER 액션 리스트에서 중복 노출되던 네이티브 토글 액션 2개를 숨기고, REAPER 도커에서 직접 언독할 때 창이 화면 밖으로 사라지면 현재 모니터 중앙으로 복구되도록 Windows·macOS 모두 보강했습니다.

## 2.0.9 · 2026-12-16 (JKK Capture · Visualizer 컨텍스트 메뉴 및 엔진 전환 통일)

ReaPack의 **Synchronize packages**에서 변경된 패키지(JKK Capture `2.0.7`, JKK Capture Native Engine `1.0.4`, JKK Visualizer `2.0.9`, JKK Visualizer Native Engine `1.0.4`)를 업데이트한 뒤 REAPER를 다시 시작하세요.

- **JKK Capture (`2.0.7`) · Native Engine (`1.0.4`)**: 컨텍스트 메뉴 순서를 정리하고 엔진 전환 항목을 `Change new engine`으로 통일했으며, ReaImGui 구 엔진에서도 미수신 선택 구간의 길이가 잘리지 않도록 맞췄습니다.
- **JKK Visualizer (`2.0.9`) · Native Engine (`1.0.4`)**: 네이티브 컨텍스트 메뉴에 `Change new engine` 전환 항목을 추가해 메뉴 순서를 정리하고, Visualizer Editor 내 중복되던 `New Engine` 체크박스를 제거했습니다.

## 2.0.8 · 2026-12-16 (JKK Capture 네이티브 엔진 · JKK Shared · JKK Visualizer 수정)

ReaPack의 **Synchronize packages**에서 변경된 패키지(JKK Capture Native Engine `1.0.3`, JKK Shared `2.0.9`, JKK Visualizer `2.0.8`)를 업데이트한 뒤 REAPER를 다시 시작하세요.

- **JKK Capture Native Engine (`1.0.3`) — 선택 구간 무음 처리 및 커서 파티클 보간 개선**: 미수신(unscanned) 구간이 포함된 선택 영역도 드래그/내보내기 길이를 유지한 채 무음으로 내보내도록 수정하고, 60/120 FPS 환경에서 오디오 버퍼 도착 사이 프레임에도 커서 파티클이 자연스럽게 이어지도록 개선했습니다.
- **JKK Shared (`2.0.9`) — 테마 revision 즉시 반영**: 테마 설정 폴링 중 revision 변경이 감지되면 0.1초 대기 없이 즉시 재로드하도록 수정했습니다.
- **JKK Visualizer (`2.0.8`) — 컨텍스트 메뉴 정리**: 컨텍스트 메뉴에서 중복되던 `Open manual` 항목을 제거했습니다.

## 2.0.7 · 2026-12-16 (JKK Capture · Visualizer 네이티브 엔진 JKK Monitor 최우선 입력)

ReaPack의 **Synchronize packages**에서 변경된 패키지(JKK Capture `2.0.6`, JKK Capture Native Engine `1.0.2`, JKK Visualizer `2.0.7`, JKK Visualizer Native Engine `1.0.3`)를 업데이트한 뒤 REAPER를 다시 시작하세요.

- **JKK Capture (`2.0.6`) · Native Engine (`1.0.2`) — JKK Monitor 최우선 수신 및 대기 멈춤 해소**: 네이티브 C++ 엔진이 `JKK Monitor`(`JKK_Monitor_v1` gmem) 오디오를 `JKK_Capture_PushMonitorAudio`로 최우선 수신하도록 수정했습니다. Monitoring FX 체인에서 `JKK Monitor` 뒤에 걸린 룸 보정 EQ 등의 영향을 받지 않으며, `JKK Monitor`가 활성화된 상태에서 화면이 `Waiting for audio`에 머무르던 문제도 함께 해소됩니다. `JKK Monitor`가 없을 때만 REAPER 하드웨어 출력 훅(`Audio_RegHardwareHook`)으로 자동 폴백합니다.
- **JKK Visualizer (`2.0.7`) · Native Engine (`1.0.3`) — JKK Monitor 최우선 수신 + 60/120 FPS 보간 페이싱**: 네이티브 C++ 엔진이 `JKK Monitor` 오디오를 `JKK_Visualizer_PushMonitorAudio`로 최우선 수신해 룸 보정 EQ 등의 영향을 피하고, 30 Hz 단위로 전달되는 모니터 버스트를 내부 링 버퍼에서 프레임 간격(`dt`)에 맞춰 균일하게 분배(pacing)해 60/120 FPS의 부드러운 애니메이션을 그대로 유지합니다. `JKK Monitor`가 비활성일 때는 하드웨어 출력 훅으로 자동 폴백합니다.

## 2.0.6 · 2026-12-16 (JKK Visualizer 네이티브 엔진 UI·스펙트럼 수정)

ReaPack의 **Synchronize packages**에서 변경된 패키지(JKK Visualizer `2.0.6`, JKK Visualizer Native Engine `1.0.2`)를 업데이트한 뒤 REAPER를 다시 시작하세요.

- **JKK Visualizer (`2.0.6`) · Native Engine (`1.0.2`) — 스펙트럼 최하단 흰색 밑줄 제거**: 피크 홀드 곡선이 바닥(`floor_db`) 이하인 구간은 폴리라인에서 분리해 그리지 않도록 수정하여, 스펙트럼 맨 아래에 나타나던 흰색 밑줄을 제거했습니다.
- **소제목 폰트 크기·색상 동기화 일치**: Windows DirectWrite 폰트 크기를 ReaImGui(구 엔진) 라인 높이 기준에 맞게 보정(`0.85x`)하고, 엔진 전환 및 네이티브 창 오픈 직후 테마 색상·폰트 크기(`SyncVisualizer(true)`)를 강제 재동기화해 구/신 엔진 간 소제목 크기·색상 차이를 없앴습니다.
- **LUFS 좁은 너비 3단계 축약 지원**: 좁은 창 너비에서 LUFS 소제목이 `MOMENTARY`/`SHORT-TERM` → `MOM`/`SHORT` → `M`/`S` 3단계로 자연스럽게 축약되도록 신·구 엔진 모두에 반영했습니다.

## 2.0.5 · 2026-12-16 (UI · 네이티브 엔진 안정성 수정)

ReaPack의 **Synchronize packages**에서 변경된 패키지(JKK Shared `2.0.8`, JKK Media Browser `2.0.5`, JKK Capture Native Engine `1.0.1`, JKK Visualizer Native Engine `1.0.1`)를 업데이트한 뒤 REAPER를 다시 시작하세요.

- **JKK Shared (`2.0.8`) — 스테이징 채널 전환 및 라이선스 창 버튼 개선**: `staging` 권한이 있는 키로 인증 시 `JKK License` 창에 **정식 배포(main) ↔ 테스트(staging)** 원클릭 전환 UI(ReaPack 저장소 주소 자동 변경 + 해당 채널 번들 동기화)가 표시되며(일반 키에는 미노출), 인증 및 설치 완료 후 혼동을 주던 `인증하기` 버튼이 `완료` / `재인증 · 동기화`로 전환되도록 개선했습니다.
- **Media Browser (`2.0.5`) — Folder Directory 행 간 사각지대 완전 제거**: 폴더 트리 행 사이의 클릭 불가 미세 여백을 완전히 제거하여, 마우스 호버 영역과 클릭 가능 영역이 모든 행에 빈틈없이 1:1로 일치하도록 수정했습니다.
- **JKK Capture Native Engine (`1.0.1`) · JKK Visualizer Native Engine (`1.0.1`) — 언독 시 화면 이탈 수정**: 도커에 넣었던 네이티브 창을 언독하거나 재실행할 때 이전 좌표가 화면 밖이면 REAPER 메인 창이 있는 모니터 중앙(가시 영역)으로 자동 복원되도록 수정했습니다(Windows / macOS).

## 2.0.4 · 2026-12-15 (UX · 프로파일러 · 안정성 개선)

ReaPack의 **Synchronize packages**에서 변경된 패키지(JKK Shared `2.0.7`, JKK Visualizer `2.0.5`, JKK Capture `2.0.5`, JKK Media Browser `2.0.4`, JKK Profiler `2.0.3`, JKK Home `2.0.3`, JKK ReaTools `2.0.3`, JKK Loopmaker `2.0.3`, JKK Renderer `2.0.3`, JKK Actions `2.0.3`, JKK Search `2.0.5`)를 함께 업데이트한 뒤 REAPER를 다시 시작하세요.

### 공통 · UI · 액션 정리
- **? 매뉴얼 버튼 툴팁 제거**: 모든 창의 `?` 매뉴얼 아이콘에서 호버 시 뜨는 툴팁을 제거했습니다(호버 하이라이트 및 클릭 시 매뉴얼 열기 유지).
- **구형 JSFX 완전 정리**: 불필요해진 `JKK_Visualizer.jsfx`와 `JKK_Capture.jsfx`를 저장소에서 제거하고, 사용자 PC의 기존 Effects/Scripts 경로에서도 자동 삭제되도록 정리했습니다(`jkk_monitor.jsfx`만 유지).
- **JKK Search (`2.0.5`) · JKK Home (`2.0.3`) 정리**: `JKK Search` UI의 불필요한 버전 표시 문구를 제거하고, `JKK Home`에서 추가 패키지 업데이트 알림을 표시하지 않도록 정리했습니다.
- **액션 리스트 정리**: `JKK_Actions.lua`(`@metapackage`), `JKK_FFmpeg_Setup.lua`(`JKK Renderer` 내 `[nomain]`), `JKK_Cache_Manager.lua`(`JKK Media Browser` 내 `[nomain]`)가 액션 리스트에 불필요하게 노출되지 않도록 변경하고, 기존 사용자 액션 리스트에서도 자동 제거합니다.

### JKK Profiler · 엔진 전환 감지
- **Visualizer · Capture 엔진 전환 감지**: `JKK_Visualizer`와 `JKK_Capture`의 네이티브 C++ 컴패니언 루프(`native_companion`)에도 `JKK_CallbackMeter`를 적용해 Lua ↔ 네이티브 엔진 전환 시에도 `JKK_Profiler`가 끊김 없이 감지합니다.
- **JKK Home 및 전체 스크립트 분석 보강**: `JKK_Settings`, `JKK_License_Activate`, `JKK_Actions · MIDI CC Lane`, `JKK_FFmpeg_Setup`, `JKK_Profiler` 자체를 측정 대상에 추가하고, 초기 샘플 보고 지연(0.25초) 및 틱 간 타임스탬프 허용 오차(`+0.5초`)와 `JKK_Home` 종료 정리를 개선했습니다.

### JKK ReaTools · JKK Loopmaker · JKK Media Browser
- **Project Memo 자동 줄바꿈**: `JKK_ReaTools` Project Memo에서 텍스트 입력창 너비에 맞춰 자동으로 줄바꿈되도록 개선했습니다(저장되는 프로젝트 메모 원본은 줄바꿈으로 오염되지 않음).
- **Loopmaker 뮤트 버그 수정**: 루프/시퀀스 생성 시 복제된 아이템 청크에서 원본 `GUID`/`IGUID`를 제거하고 생성 트랙을 제외하여, 새로 만든 루프 아이템 대신 원본 대상 아이템만 정확히 뮤트/삭제하도록 수정했습니다.
- **Media Browser `!` / `@` 팝업 개선**: 방향키로 계속 위아래 이동할 때 선택 항목이 항상 보이는 영역 내에 유지되도록 같은 프레임 스크롤(`ImGui_SetNextWindowScroll`)을 적용하고, 팝업 높이를 13행 기준으로 늘렸습니다.
- **Media Browser Folder Directory 여백 제거**: 행 간 빈 여백(`CellPadding.y`, `ItemSpacing.y`, 축소된 Selectable 높이)을 제거해 호버 영역과 클릭 가능 영역이 행 전체에 1:1로 일치하도록 맞췄습니다.

## 2.0.3 · 2026-12-15

ReaPack의 **Synchronize packages**에서 변경된 패키지(JKK Shared `2.0.6`, JKK Capture `2.0.4`, JKK Visualizer `2.0.4`, JKK Media Browser `2.0.3`, JKK SQLite `2.0.2`, JKK Visualizer Native Engine `1.0.0`)를 함께 업데이트한 뒤 REAPER를 다시 시작하세요.

### 네이티브 엔진 (Visualizer · Capture · JKK Monitor)

- **JKK Visualizer (`2.0.4`)**: 네이티브 C++ 60/120 FPS 엔진(`JKK Visualizer Native Engine 1.0.0`) 연동을 추가했습니다. 에디터의 **New Engine** 체크박스로 즉시 전환할 수 있으며, 60/120 Target FPS 옵션, 테마·글꼴 동기화, ReaImGui 자동 폴백 및 중첩 컨텍스트 서브메뉴를 지원합니다.
- **JKK Shared (`2.0.6`)**: `jkk_monitor.jsfx`에서 60/120 FPS 네이티브 Visualizer가 요청하는 동적 FFT 갱신 주기(`gmem[390004]`)를 지원합니다.
- **JKK Capture (`2.0.4`)**: 네이티브 Capture 엔진으로 즉시 전환하는 **New Engine** 메뉴와 ReaImGui 자동 폴백을 추가했습니다. 아직 녹음되지 않았거나 덮어쓰인 선택 구간을 내보낼 때 무음으로 패딩해 화면상 길이를 정확히 유지합니다.

### Media Browser & JKK SQLite

- **JKK Media Browser (`2.0.3`)**: `native/native_ops.lua`를 추가해 백그라운드 폴더·메타데이터·감사 스캔, 캐시 점검, 원자적 WAV/소시지 파일 쓰기를 네이티브 C++로 가속합니다(Lua 폴백 지원).
- 스펙트로그램 직접 RGBA 렌더링, 백그라운드 베리에이션 피크 스캔, 다중 오디오 포맷(AIFF, FLAC, MP3, M4A, AAC, WMA, ALAC, CAF) 디코딩을 지원하고 텍스처·스펙트럼 캐시를 32슬롯으로 확장했습니다.
- RF64/BW64 WAVE 메타데이터 쓰기와 끝부분 NUL 패딩 청크 처리를 지원합니다.
- SQLite 검색 조인, 범위 선택, 다중 편집 표시 캐시, 라이트 테마 폴더 가독성 및 클릭 시 파형 즉시 로딩을 개선했습니다.
- **JKK SQLite (`2.0.2`)**: 내부 네이티브 엔진을 `v2.0.0`으로 업그레이드하고 DB 잠금/사용 중 상태에서 백업 스텝 안정성을 개선했습니다.

## 2.0.2 · 2026-12-13

ReaPack의 **Synchronize packages**에서 JKK Shared와 설치한 도구를 함께 업데이트한 뒤 REAPER를 다시 시작하세요. Lua 패키지 17개가 2.0.2로 바뀝니다. JKK SQLite와 JKK FileDrag 패키지는 2.0.1을 유지합니다.

### 설치와 복구

- 중첩된 ReaPack 설치 폴더에서도 첫 실행 시 JKK Shared를 찾습니다.
- ReaImGui가 없거나 0.10 미만이면 기본 창에서 인증할 수 있습니다. 도구 실행에는 ReaImGui 0.10 이상이 필요합니다.
- 다운로드가 끊기거나 압축 해제와 파일 복사에 실패하면 오류를 표시합니다. 복사 중 오류가 발생하면 기존 파일 복원과 신규 파일 제거를 시도합니다. 복원 실패 시 표시되는 백업 경로를 보관하세요. 강제 종료나 전원 차단 후 자동 복구는 지원하지 않습니다.

### Media Browser

- 원본 교체를 시작한 프로젝트에서만 작업을 계속합니다. 누락 파일의 이름 일치 후보가 200개를 넘으면 페이지를 이동해 확인할 수 있습니다.
- 파일명 일치 검색에 SQLite 인덱스를 사용합니다. 기존 DB는 처음 쓰기 가능한 상태로 열 때 인덱스를 한 번 생성합니다.
- 미사용 파일 정리 시 열린 프로젝트의 활성·비활성 테이크에서 같은 경로를 사용하면 작업을 중단합니다. 휴지통 이동이 확인된 항목만 Project Bay에서 제거 요청합니다. 휴지통 명령을 사용할 수 없는 경우 파일을 그대로 둡니다. 닫힌 프로젝트가 참조하는 파일은 직접 확인하세요.
- JKK Shared와 js_ReaScriptAPI 설치 링크, 설정 창의 매뉴얼 연결을 수정했습니다.

### 편집과 화면

- **ReaTools와 Renamer**에서 `$filenumber[007]`은 007부터 시작합니다. 기존 계층 번호가 있으면 해당 번호를 우선합니다.
- **Track Manager**는 탭을 바꾸면 선택 상태를 다시 읽고 선택된 트랙만 조회합니다.
- **Visualizer**는 LUFS 자동 리셋 시 캐시된 아이템 구간을 이진 탐색합니다. 다섯 모듈의 이름 대비를 높였습니다.
- **ReaTools와 Visualizer**는 도킹 상태에서도 옵션 메뉴에서 매뉴얼을 열 수 있습니다. 설정과 보조 창의 도움말은 해당 설명으로 연결됩니다.

[설치 및 시작하기](README.md) · [한국어 매뉴얼](https://junkikim-sound.github.io/JKK_ReaTools/manual/)
