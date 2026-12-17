# JKK ReaTools 변경 기록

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
