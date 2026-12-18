# JKK_ReaTools 개발·UI 통합 가이드

> 통합 기준일: 2026-12-17
>
> 기존 로컬 개발 문서 `JKK_Dev_QuickStart.md`, `JKK_Dev_Guide_UIDesign.md`와 신규 UX 정책 문서 `UI_UX_GUIDELINES.md`를 하나로 합친 마스터 가이드입니다. 로컬 전용 문서로 관리할 경우 `.gitignore`에 등록해 Git 커밋에서 제외하세요.

## 1. 개발 환경, 저장소 구조 및 배포

* **플랫폼 및 환경**: REAPER에서 실행되는 Lua ReaScript + 네이티브 C++ 확장(`JKK_SQLite`, `JKK_Capture`, `JKK_Visualizer`) 도구 모음이다. 공개 설치 요건은 `README.md`, 도구별 초기화와 기능 요건은 각 액션과 `JKK_Dependencies.lua`에서 확인한다. Windows 로컬 환경에는 REAPER 7.86과 ReaImGui 0.10.0.5 파일이 있으며, 실제 런타임 상태는 테스트할 REAPER 인스턴스에서 확인한다.

* **Git 루트 확인**: `git rev-parse --show-toplevel`로 확인한다(기준 Windows 체크아웃: `D:/04_Creating Kontakt Library/JKK_ReaTools`). 수정 전 `git status --short`로 기존 변경을 확인하고 관련 경로만 편집한다.

* **문법·도구 확인**: REAPER 내부에서 Lua `_VERSION`을 확인하고, 같은 계열의 Lua CLI 또는 REAPER `loadfile`로 문법 검사를 수행한다. 별도 CLI나 Python 설치를 가정하지 말고 `Get-Command`와 버전 명령으로 확인한다.

* **ReaPack 메타데이터**: 패키지 진입점의 `@version`, `@changelog`, `@provides`를 확인한다. 보조 파일은 `[nomain]`, 별도로 등록할 액션은 기존 `[main]` 패턴을 따른다. 공개 `@changelog`는 영어로 작성하고, 버전 증가는 요청받았을 때만 진행한다.

* **ReaPack 워크플로**: `.github/workflows/jkk reapack.yml`은 PR 및 비기본 브랜치에서 `reapack-index --check`를 실행하고, 기본 브랜치 게시 작업에서 `index.xml`을 생성한다.

* **작업 위생**: 임시 테스트 프로젝트와 미디어는 별도 폴더에 둔다. 실제 `user_data/`, 검색 캐시, REAPER 리소스, 열린 작업은 테스트 입력이나 정리 대상으로 삼지 않는다. 편집 파일은 **BOM 없는 UTF-8**을 사용하고 기존 줄바꿈을 유지한다.

### 1.1 통합 CI/CD 및 채널 전환 파이프라인 (2026-12-19 기준)
- **자동 버전업 + 배포 통합 (`publish-dist.yml`)**: `main`/`master`/`staging` 푸시 시 `auto_bump_versions.py`가 먼저 `@version` 충돌을 자동 상향·커밋(`[skip ci]`)한 뒤, 해당 커밋 SHA 기준으로 난독화 배포판·페이로드 번들·ReaPack `index.xml`을 생성합니다. (`jkk-auto-version.yml`은 수동 `workflow_dispatch` 전용)
- **네이티브 확장 빌드 (`build-extensions.yml`)**: `Extensions/` 소스 변경 시 Windows/macOS 바이너리를 빌드해 `feat/*` 및 `staging` 브랜치에 자동 커밋하고 `publish-dist.yml`을 이어서 트리거합니다.
- **채널 전환 (`JKK_License.lua` / `JKK_License_Activate.lua`)**: `Main` ↔ `Staging` 전환 시 대상 저장소의 최신 스크립트와 `UserPlugins` 네이티브 확장을 병렬 다운로드해 강제 덮어쓰기로 동기화합니다.

## 2. 도구별 시작점

| 작업 | 먼저 볼 위치 | 
| ----- | ----- | 
| 공통 설정, 테마, 창 헤더, 의존성 | `JKK_Shared/Modules/`의 `JKK_Settings_Core.lua`, `JKK_Settings_UI.lua`, `JKK_Theme_Core.lua`, `JKK_WindowChrome.lua`, `JKK_Dependencies.lua` | 
| 런처 및 선택 변화 | `JKK_ReaTools/JKK_ReaTools.lua`, `JKK_Shared/Modules/JKK_SelectionManager.lua`의 `Update`; 패널은 `JKK_ReaTools/Modules/` | 
| Media Browser | `JKK_MediaBrowser/JKK_MediaBrowser.lua` (아래 3절 실행 흐름 참고) | 
| Search 갱신 및 캐시 | `JKK_Search/JKK_Search.lua` → `Modules/JKK_Search_UI.lua`의 `DoRefresh` → `Modules/JKK_Search_Index.lua` | 
| Renderer 및 출력 폴더 | `JKK_Renderer/JKK_Renderer.lua`의 `OpenFolder`, `ActivateOrOpenExplorer`; 보조 로직은 `JKK_Renderer/Modules/` | 
| 폴더 아이템 생성·진단 | `JKK_FolderItems/Actions/`, `JKK_FolderItems/Modules/JKK_FolderItems_Core.lua`의 `plan_create` | 
| Visualizer 표시·편집 | `JKK_Visualizer/JKK_Visualizer.lua`, `JKK_Visualizer/JKK_Visualizer Editor.lua`, `visualizer_window.lua`, `visualizer_canvas.lua` | 
| 기타 도구 및 개별 액션 | 각 `JKK_<도구>/`의 `@description`, `@provides`, `Actions/`부터 확인 | 

## 3. Media Browser 구조 및 상태·진단

사용자 액션 `JKK_MediaBrowser.lua`가 상주 코어를 시작하거나 기존 코어에 명령을 보낸다. `JKK_MediaBrowser_Core.lua`는 Shared 및 상주 인스턴스 상태를 확인한 뒤 `ui/app.lua`를 불러온다. 시작·토글 문제는 `ui/shell/resident_bridge.lua`를 함께 본다. REAPER 단축키에는 사용자 액션을 등록한다.

아래 경로는 `JKK_MediaBrowser/` 기준이다.

| 작업 | 먼저 볼 위치 | 
| ----- | ----- | 
| 결과 행 호버, 선택, 드래그 | `ui/panels/center.lua`의 `render_row`, `ui/panels/center/`의 보조 모듈 | 
| 전체 패널과 창 레이아웃 | `ui/panels/{topbar,left,center,right,bottom}.lua`, `ui/windows/settings*.lua`, `settings/layout_profiles.lua` | 
| 모델, 카탈로그, SQLite | `ui/model/{browser_model,sqlite_engine}.lua`, `database/{catalog,sqlite,metadata,integration}/` | 
| 검색과 동의어 | `database/search/{query_parser,search,thesaurus,thesaurus_presets}.lua`, `ui/search/`, `ui/windows/settings_thesaurus.lua` | 
| Send to REAPER 후 선택·스크롤 | `ui/actions/daw_transfer.lua`의 `insert_many`, `finish_selection`, `follow_inserted_items` | 
| 설정 초기화와 한글 설명 | `settings/reset.lua`, `ui/i18n_ko.lua` | 
| 파형 및 스펙트로그램 | `visualizer/core/`, `visualizer/spectrogram/`, `visualizer/cache/` | 

* 동의어 기본 그룹은 `thesaurus_presets.lua`에서 편집하며, 기존 사용자 설정과 병합할 때는 `thesaurus.lua`의 `merge_presets`와 프리셋 버전을 함께 확인한다.

* **상주 상태 및 진단 키**:

  * Media Browser 상주 모델은 코어의 Lua 메모리에 유지된다. `JKK_MediaBrowser_Resident_Core_v1`의 세션 ExtState에는 명령과 heartbeat가 저장된다(`SetExtState(..., false)`는 세션을 넘어 저장하지 않음).

  * 아이템 삽입 후 `JKK_SelectionManager_State/external_item_select` 시리얼로 선택 갱신을 알린다.

  * Folder Items 진단은 `JKK_FolderItems/last_diagnostic`과 로그를 확인한다.

  * Capture와 Visualizer의 모니터 샘플은 `JKK_Monitor_v1` 공유 메모리를 확인한다.

* **런타임 최적화 원칙**: ReaImGui 최적화는 상주 루프의 컨텍스트 수명과 `Begin`/`End` 짝을 보존하면서 진행한다. 테이블 셀 내부의 위치 변경은 `ui/windows/settings_table.lua`의 레이아웃 제약을 먼저 확인한다. 일반 진단은 로그나 상태 표시를 활용하고, 의존성 설치 안내나 사용자 결정이 필요한 경우에만 대화상자를 사용한다.

## 4. UX·언어·명명 상위 정책

### 4.1 언어 정책 (English-First UI)

JKK ReaTools의 기본 UI 언어는 **영어(English)** 다. 음악·사운드 디자인 작업자는 영문 플러그인 UI에 익숙하므로, 짧고 직관적인 UI 요소를 한국어로 번역하면 오히려 이질감과 불쾌감을 유발한다.

* **모든 기본 UI 컨트롤은 영어로 유지한다.**

  * 버튼, 탭, 메뉴 항목, 체크박스, 컬럼 헤더, 단축키 테이블 헤더 등 짧고 보편적인 단어는 한국어 모드에서도 **절대 한국어로 번역하지 않는다.**

  * 금지 예시 (반드시 영문 유지): `Close` (닫기 X), `Apply` (적용/적용하기 X), `Cancel` (취소 X), `Done` (완료 X), `Edit` (편집 X), `Copy` (복사 X), `Paste` (붙여넣기 X), `Save` (저장 X), `Delete` (삭제 X), `Refresh` (새로고침 X), `Language` (언어 X), `Action` (동작 X), `Shortcut` (단축키 X), `Browse…` (찾아보기… X).

* **한국어 번역(`i18n_ko`)은 이해를 돕는 설명에만 사용한다.**

  * 허용 범위: 긴 안내 문구, 최초 설정/라이선스 온보딩 가이드, 오류/경고 메시지, 툴팁(Tooltip) 상세 설명, 생소하거나 전문적인 개념(예: UCS, 캐시 쿼터, 파괴적 파일 병합 등)의 부연 설명.

* **검수 기준**: 단순 조작 라벨이 한국어로 출력된다면 기능 개선 대상이 아니라 **의도에 반하는 버그**로 간주하고 즉시 영문으로 복원한다.

* **매뉴얼 아이콘**: 창 제목과 섹션명은 짧은 영어를 기본으로 하고, `?` 매뉴얼 아이콘 버튼에는 불필요한 호버 툴팁을 띄우지 않는다(호버 하이라이트와 클릭 열기만 유지).

### 4.2 엔진 명명 정책

* 네이티브 고주사율(Direct2D / CVDisplayLink) 렌더링 엔진의 공식 명칭은 **`New Engine`** 으로 통일한다.

* 적용 대상: `JKK_Capture`, `JKK_Visualizer` 우클릭 메뉴(`Change new engine`) 및 관련 설정·문서.

### 4.3 의도된 예외 (Intentional Exceptions)

아래 동작은 각 도구의 작업 흐름에 맞춰 의도적으로 설계된 예외이며, 공통 창/포커스 규칙으로 강제 통일하지 않는다.

| 도구 | 예외 항목 | 설계 의도 | 
| ----- | ----- | ----- | 
| **JKK_Search** | 포커스 이탈 시 자동 닫힘(`close_on_unfocus`) 및 접힌 상태 미니 결과 팝업 | 스포트라이트/런처형 즉시 검색 도구이므로 검색·삽입 직후 작업 흐름을 끊지 않고 즉시 사라져야 함. | 
| **JKK_MediaBrowser** | 상주(Resident) 숨김 모드 + 커스텀 타이틀바(`NoTitleBar`) + 자체 최대화 애니메이션 | 대용량 SQLite/인덱스 메모리를 유지한 채 즉시 열고 닫기 위해 프로세스를 종료하지 않고 UI 컨텍스트만 숨김/복원함. | 

## 5. 창, 모달, 도킹 및 언독 복구

ReaImGui 창, 모달, 팝업, 설정 패널 및 네이티브 C++ 창(Windows Direct2D / macOS CoreGraphics)을 만들거나 수정할 때 적용하는 공통 기준이다.

* **커스텀 헤더**: 독립 창은 `NoTitleBar | NoCollapse`로 열고 `JKK_Shared/Modules/JKK_WindowChrome.lua`의 `flags()`와 `header(ctx, title, id, subtitle, update_options)`를 재사용한다. `header`의 닫기 반환값을 종료 분기에 연결한다. 도킹 중에는 헤더를 그리지 않으며, 헤더 빈 영역 드래그 이동을 방해하는 전체 입력 위젯을 피한다.

* **창 크기 제약**: 크기 조절이 가능한 일반 창은 `Begin` 직전에 `SetNextWindowSizeConstraints`로 최소 크기를 지정한다. 고정 창은 `min == max` 또는 `SetNextWindowSize` + `NoResize`를 함께 쓴다.

* **메인 창 스크롤 원칙**: 메인 창은 `NoScrollbar | NoScrollWithMouse`를 사용하고, 최소 크기에서 버튼 줄과 입력 필드 폭을 조절하거나 재배치한다. 결과 목록처럼 내용이 길어질 수 있는 영역만 스크롤 가능한 `BeginChild`에 둔다.

* **자동 줄바꿈(Word Wrap)**: 안내 문구, 상태 메시지, 빈 목록(Empty State) 문구는 도킹 또는 좁은 창에서도 잘리지 않도록 반드시 `avail_w` 기준 줄바꿈(`PushTextWrapPos` 또는 어절 단위 래핑)을 적용한다.

* **모달**: 모달도 커스텀 헤더를 사용한다. 짧은 내용은 고정 크기, 가변 높이는 `AlwaysAutoResize` + 무스크롤 플래그를 조합한다. 확인/실행(Primary) 버튼은 왼쪽(`Enter`), 취소/닫기(Secondary) 버튼은 오른쪽(`Esc`)에 배치한다. 창 없는 도구의 단순 Yes/No 확인은 `ShowMessageBox(msg, title, 4)`(반환값 `6` = Yes)를 사용할 수 있다.

* **스택 대칭성 엄수**: `Begin`/`End`, `BeginChild`/`EndChild`, `PushStyleVar`/`PopStyleVar`, `PushStyleColor`/`PopStyleColor`, `PushFont`/`PopFont`, `PushID`/`PopID` 사이에서 조기 `return`하지 않는다.

* **Esc 동작**: 메인 창에 포커스가 있는 비도킹 상태에서만, 텍스트 입력이나 팝업이 활성화되지 않았을 때 Esc가 닫기 버튼과 동일하게 동작한다. 도킹 중에는 창을 닫지 않으며, 콤보·모달·텍스트 입력이 열려 있을 때는 해당 컨트롤이 Esc를 먼저 처리한다.

* **도킹 네비게이터(오버레이) 차단**: 일반 드래그 시 ReaImGui 내부의 파란색 5방향 도킹 네비게이터/분할 오버레이가 절대 뜨지 않도록 `JKK_ViewScale.lua`의 `CreateContext`에서 `ConfigVar_DockingNoSplit = 1`, `ConfigVar_DockingWithShift = 1`을 적용하고, 도킹 불필요 창은 `ImGui_WindowFlags_NoDocking`을 유지한다(REAPER 도커 도킹은 우클릭 메뉴의 `SetNextWindowDockID`로만 제어).

* **네이티브 C++ 창 도킹·언독 복구 (Windows / macOS 공통)**:

  * 도커에 있던 창이 REAPER 도커 UI를 통해 직접 언독될 때 이전 좌표가 화면 밖이면 즉시 현재 모니터(REAPER 메인 창 기준) 중앙의 가시 영역으로 복원한다.

  * `Open()`에서 `was_docked_ = IsDocked();`로 초기화하고 `Close()`에서 `was_docked_ = false;`로 리셋한다.

  * 렌더/틱 루프(`RenderNow` / `OnDisplayLinkTick`)에서 `was_docked_ && !cur_docked` 감지는 반드시 **`!IsWindowVisible` / `IsIconic` 조기 리턴보다 앞**에 배치해, 창이 정상 표시 중일 때 언독 가드가 누락되지 않게 한다.

  * `IsRectVisibleOnScreen` 호출 시 Windows는 `int x, int y, int w, int h` 4인자, macOS는 `double x, double y, double w, double h` 4인자로 정확히 전달한다.

## 6. 콤보, 팝업, 컨텍스트 메뉴 및 행 히트박스

* **콤보박스**:

  * 콤보 직전에 `SetNextItemWidth`를 호출하고 내부 라벨은 고유 `##id`를 사용한다.

  * 툴바·프리셋처럼 눈에 띄는 콤보의 닫힌 값은 화살표 영역을 뺀 폭에서 가운데 정렬한다(`settings_table.lua`의 `centered_combo` 참고). 열린 목록 항목은 좌측 정렬한다.

  * 항목 수가 작고 고정된 콤보(예: Media Browser `Send to REAPER` 좌측 콤보)는 목록 창에 불필요한 스크롤바가 생기지 않도록 스크롤을 숨기거나 항목 수만큼 높이를 확보한다. 항목이 많거나 동적인 DB 목록만 스크롤을 허용한다.

  * 작은 버튼과 아이콘 크기는 `GetFrameHeight()` 기준으로 잡는다.

* **컨텍스트 메뉴 및 서브메뉴 (무스크롤·행 높이·누수 금지)**:

  * **절대 원칙**: 우클릭 컨텍스트 메뉴(Folder Directory, Search Results)와 서브메뉴(`Sound Character` 등)에는 원치 않는 세로 스크롤바가 생기지 않아야 한다. `ImGui_StyleVar_ScrollbarSize(0)`을 푸시하고 팝업/메뉴 종료 후 반드시 `PopStyleVar`로 복원한다.

  * **행 높이 통일**: Folder Directory 테이블처럼 `ItemSpacing.y = 0`이 푸시된 컨텍스트 안에서 우클릭 팝업을 열 때는 팝업 직전에 정상 `ItemSpacing(8, 5)`을 복원해 Search Results 우클릭 메뉴와 동일한 행 높이를 유지한다.

  * **`SetNextWindowSizeConstraints` 누수 금지**: `BeginPopupContextItem`이나 `BeginMenu` 앞에서 조건 없이 `ImGui_SetNextWindowSizeConstraints`를 호출하지 않는다. 팝업이 닫힌 일반 프레임에도 제약이 누적되어 직후 그려지는 다른 창·툴팁의 크기가 오염된다.

  * 필요 시 `ImGui_IsPopupOpen(ctx, popup_id) or (ImGui_IsItemHovered(ctx) and ImGui_IsMouseReleased(ctx, 1))`로 가드하거나, 열린 팝업/메뉴 내부에서 `ImGui_Dummy(ctx, min_w, 0)`으로 최소 너비를 확보한다.

* **폴더 트리 행 간 사각지대(Dead Gap) 0px 원칙**:

  * Folder Directory 테이블(Current Project, Database, Unreal Game Project 루트 및 하위 행 전체)은 `CellPadding.y = 0`, `ItemSpacing.y = 0`을 적용하고, 행 전체 `Selectable`(높이 `row_h`, `SpanAllColumns`)을 `CurrLineTextBaseOffset == 0` 상태에서 최우선으로 그려 행 사이 클릭 불가 여백을 0px로 유지한다.

  * Unreal 루트 등 개별 행에 `row_h - 6` 같은 임의 축소를 넣지 않는다.

  * 호버/클릭 보정 영역에 `sel_y2 + 2`처럼 다음 행의 상단 픽셀을 침범하는 오버랩을 넣지 않는다(이중 호버 및 오클릭 방지).

* **정렬**: 설정 행 수평 간격은 `SameLine(ctx, 0, gap)`을 기본으로 하고, 컨트롤과 같은 줄의 텍스트 앞에는 `AlignTextToFramePadding`을 호출한다. 테이블 셀 텍스트도 세로 중앙 정렬한다.

## 7. 테마, 글꼴, 스케일

* **색상 역할**: 일반 도구는 `rawget(_G, 'JKK_Theme')`의 `GetColor(role)`을, Media Browser는 `ui/theme/media_theme.lua`의 역할 API를 사용한다. 라이트/다크 모드 대비를 깨는 하드코딩 색상(`0xXXXXXXXX`) 추가를 지양한다. 섹션 제목은 `accent`·`text_accent`, 본문은 `text_main`, 배경과 컨트롤은 `base_bg`, `control_bg`, `accent_main`, `status`, `slider`, `btn_primary`, `btn_confirm`, `btn_highlight` 등을 사용한다.

* **글꼴**: 테마의 `PushFont(ctx, scale, role)`과 `PopFont(ctx)`를 반드시 짝으로 사용한다(`base`, `heading`, `topbar`, `input`). Windows DirectWrite 네이티브 모듈 소제목 폰트 크기는 ReaImGui 구 엔진 라인 높이 기준(`0.85x` 보정)과 동기화한다.

* **스케일**: `JKK_Dependencies.init_shared(id, owner_path)`가 설치하는 `JKK_ViewScale.lua`를 존중하며, 래핑된 ImGui 치수 인자에 배율을 중복 곱하지 않는다.

* **색 혼합**: `JKK_ColorBlend.lua`의 `BlendRGBA(a, b, t, alpha_override_255)`를 재사용한다(기준값: 비활성 텍스트 `BlendRGBA(text_main, base_bg, 0.42)`, 호버 배경 `BlendRGBA(base_bg, control_bg, 0.55)`).

## 8. 설정, Undo, 진입점 및 액션 정리

* **설정**: 공유 환경설정은 `JKK_Shared/Modules/JKK_Settings_Core.lua`를 사용하고, 도구 전용 ExtState 섹션은 `JKK_<ToolName>` 규칙을 따른다.

* **Undo**: REAPER 프로젝트 편집 Undo 라벨은 `JKK_UndoLabels.lua`에 집중 관리한다. 단발 편집은 Undo 블록을 쌍으로 닫고, 드래그 등 다중 프레임 편집은 `JKK_GestureUndo.lua` 패턴을 따른다.

* **진입점 및 액션 리스트 정리**: 새 GUI 진입점은 `JKK_Dependencies.lua`의 `init_shared`·`require_reaimgui`를 재사용한다. 내부 도우미 스크립트(`JKK_FFmpeg_Setup.lua`, `JKK_Cache_Manager.lua` 등)와 네이티브 C++ 토글 액션은 REAPER 액션 리스트에 중복 노출되지 않도록 숨김 정책을 유지한다.

## 9. 검증 절차 및 변경 체크리스트

### 코드·테스트 검증

1. 변경한 Lua 파일을 `lua -e "assert(loadfile('경로'))"`로 문법 검사한다. REAPER와 다른 Lua 버전에서 실패하면 오류를 기록하고 REAPER 런타임에서 다시 확인한다.

2. 순수 로직은 기존 테스트를 재사용한다. Renderer에는 `JKK_Renderer/Tests/test_video.lua`와 Lua DLL 경로를 받는 `run_lua_tests.ps1`이 있고, Media Browser에는 `JKK_MediaBrowser/sausage/tests/*_spec.lua`가 있다. 새 스텁이 필요하면 호출할 `reaper` API와 반환값을 명시한다.

3. 실동작은 별도 테스트 프로젝트에서 Actions 진입점으로 실행한다. UI나 REAPER API를 실제로 확인한 범위와 코드·문법만 확인한 범위를 결과에 구분해 적는다.

4. 커밋 후보는 `git diff --cached --name-only`로 확인한다. 로컬 전용 문서는 `git check-ignore -v -- <문서명>`에서 무시 규칙이 표시되고 `git ls-files -- <문서명>`에 출력이 없어야 한다.

### UI 변경 체크리스트

* $$
  
  $$

   단순 버튼·탭·헤더·메뉴 라벨에 한국어가 섞이지 않고 영문으로 유지되는지 확인(긴 설명·온보딩·오류 안내만 `i18n_ko` 허용)

* $$
  
  $$

   네이티브 엔진 명칭이 `New Engine`으로 표기되는지 확인

* $$
  
  $$

   최소 크기·기본 크기·View Size 변경 시 텍스트 잘림(Word Wrap 적용 여부), 버튼 겹침, 배율 중복 적용이 없는지 확인

* $$
  
  $$

   모든 `Begin`/`End`, `Push*`/`Pop*` 호출이 조기 `return` 없이 1:1로 닫히는지 확인

* $$
  
  $$

   Folder Directory 행 사이를 천천히 훑고 클릭할 때 사각지대나 이중 호버가 없는지 확인

* $$
  
  $$

   모든 우클릭 팝업·서브메뉴·고정 콤보에 세로 스크롤바가 없고, 팝업을 닫은 뒤 다른 창/툴팁 크기가 오염되지 않는지 확인

* $$
  
  $$

   도킹·비도킹에서 창 닫기, Esc, 헤더 드래그 이동, 도커에서 직접 언독 시 화면 이탈 복구가 정상 동작하는지 확인(`JKK_Search`·`JKK_MediaBrowser`는 4.3 예외 기준 유지)

* $$
  
  $$

   실제 REAPER에서 확인한 항목과 코드만 검토한 항목을 작업 결과에 구분해 기록