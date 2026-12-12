# JKK ReaTools

[한국어](#한국어) · [English](#english)

## 한국어

JKK ReaTools는 **REAPER용 ReaScript 도구 모음**입니다. 프로젝트와 사운드 라이브러리를 탐색하고, 트랙·아이템을 편집하고, 효과음을 변형하거나 렌더링할 수 있습니다. 필요한 도구만 골라 설치할 수 있습니다.

### 설치

1. REAPER에서 **Extensions → ReaPack → Import repositories**를 열고, JKK 배포 저장소의 `index.xml` **Raw 주소**를 등록합니다.
2. ReaPack에서 **JKK Shared 2.0.0 이상**, **ReaImGui 0.10 이상**, 사용할 JKK 패키지를 설치합니다.
3. **Actions → Show action list**에서 `JKK`를 검색해 원하는 액션을 실행하거나 단축키를 지정합니다. 최초 실행 시 안내에 따라 라이선스 키를 입력하면 인증이 완료됩니다.

REAPER를 시작한 뒤 첫 JKK 액션이 업데이트를 확인합니다. 앱 제목에 빨간 점이 보이면 제목이나 점을 눌러 ReaPack을 엽니다. 새 버전이 목록에 없으면 **Display → Refresh repositories**를 누릅니다. 업데이트를 적용한 뒤 앱을 다시 실행합니다. SQLite나 FileDrag를 업데이트했다면 REAPER를 다시 시작합니다.

| 사용할 기능 | 추가 구성 |
| --- | --- |
| Media Browser 미리 듣기 및 확장 기능 | 시작 마법사의 안내에 따라 SWS와 js_ReaScriptAPI를 설치합니다. Windows x64에서는 JKK SQLite와 JKK FileDrag를 선택적으로 설치한 뒤 REAPER를 다시 시작합니다. |
| Capture · Visualizer | REAPER의 **Monitoring FX** 체인에 JKK Shared에 포함된 **JKK Monitor**를 추가합니다. 시각화 구성을 편집하려면 **JKK Visualizer Editor**도 설치합니다. |
| Loopmaker · Item Tool · Startup | 일부 렌더 기능과 REAPER 시작 시 자동 실행 연결에는 SWS가 필요합니다. |

### 도구 한눈에 보기

| 도구 | 주요 기능 |
| --- | --- |
| JKK Home | 최근 프로젝트, 프로젝트 템플릿, 등록 폴더와 프로젝트 메모를 탐색합니다. |
| JKK Search | REAPER의 FX, 액션, 템플릿, 트랙, 아이템, 마커·리전을 검색하고 결과에 맞는 동작을 실행합니다. |
| JKK Media Browser | 사운드 라이브러리를 검색하고, 미리 듣고, Arrange로 가져옵니다. |
| JKK ReaTools | 선택한 트랙·아이템의 속성, 테이크, 분할, 간격, 이름, 색을 한 패널에서 편집합니다. |
| JKK Track Manager | 트랙 표시를 TCP와 MCP에서 따로 관리하고 Solo, Mute, FX, 녹음 대기 상태를 제어합니다. |
| JKK Folder Items | 겹치는 자식 아이템의 시간 범위를 상위 폴더 아이템으로 만들고, 폴더를 접거나 펼치며 관련 아이템을 그룹으로 편집합니다. |
| JKK Renamer | 이름을 일괄 편집합니다. Advanced에서는 치환, 삽입, 대소문자, 번호 매기기 등을 순서대로 적용합니다. |
| JKK Loopmaker | 크로스페이드 루프를 만들거나 여러 소스를 시퀀스로 배열하고 Arrange에서 미리 듣습니다. |
| JKK Variator | 볼륨, 팬, 피치, 재생 속도가 다른 오디오 후보를 생성하고 비교·확정합니다. |
| JKK XY Pad | 여러 FX 파라미터를 X·Y축에 매핑해 한 번에 조절합니다. |
| JKK Capture | Monitoring FX를 거친 최근 스테레오 오디오에서 필요한 구간을 골라 Arrange에 삽입합니다. |
| JKK Visualizer | JKK Monitor 신호를 시각화합니다. Visualizer Editor에서 표시 요소와 레이아웃을 구성합니다. |
| JKK Renderer | 렌더 소스, 범위, 파일명, 레벨 처리, 메타데이터를 설정하고 즉시 렌더하거나 큐에 추가합니다. |
| JKK Theme | 공유 테마를 사용하는 JKK 창의 색상과 스타일을 편집하고 프리셋을 저장합니다. |
| JKK Shared | 공용 모듈, JKK Monitor, 시작 시 실행할 액션 목록을 관리하는 JKK Startup을 제공합니다. |
| JKK Profiler | REAPER의 CPU·메모리, 드롭아웃, 트랙 부하와 계측된 JKK 스크립트의 콜백을 확인합니다. |

### JKK Media Browser

- **라이브러리 관리** — 소스 폴더로 데이터베이스를 만들거나 REAPER Media Explorer 데이터베이스를 가져옵니다. SQLite 엔진에서는 Soundminer와 BaseHead 가져오기도 지원합니다. `Edit & Rescan`에서 신규·누락 파일을 확인하거나 원본 메타데이터를 다시 읽을 수 있습니다.
- **검색과 필터** — AND, OR, 제외, 구문 검색을 조합하고 폴더·메타데이터 조건을 필터 블록으로 추가합니다. 블록 잠금으로 새 검색에 유지할 조건을 고르고, 즐겨찾기와 컬렉션으로 조건과 파일을 다시 찾을 수 있습니다.
- **WAV 메타데이터** — 지원되는 태그를 편집하거나 CSV로 일괄 변경할 수 있습니다. CSV 가져오기는 미리 보기를 제공하며, `Apply to WAV`는 원본 WAV에 태그를 기록합니다.
- **Sound Character와 Galaxy View** — 분석한 사운드를 주파수 중심, 활성 RMS, 샘플 피크 등으로 비교합니다. Galaxy의 축은 점의 위치를 정하고, Sound Character 범위는 테이블과 Galaxy 양쪽의 결과를 좁힙니다.
- **미리 듣기와 전송** — 파형이나 스펙트로그램을 보며 후보를 비교하고, `Send to REAPER` 또는 드래그로 Arrange에 넘깁니다.

## English

JKK ReaTools is a collection of **ReaScripts for REAPER**. Browse projects and sound libraries, edit tracks and items, design sound variations, and render outputs. Install only the packages you need.

### Installation

1. In REAPER, open **Extensions → ReaPack → Import repositories** and add the **Raw URL** for `index.xml` from the JKK distribution repository.
2. In ReaPack, install **JKK Shared 2.0.0 or later**, **ReaImGui 0.10 or later**, and the JKK packages you want.
3. Open **Actions → Show action list**, search for `JKK`, and run the desired action or assign it a shortcut. On first run, enter your license key when prompted.

The first JKK action after REAPER starts checks for updates. A red dot next to the app title opens ReaPack when you click the title or dot. If the new version does not appear, choose **Display → Refresh repositories**. Apply the update and reopen the app. Restart REAPER after updating SQLite or FileDrag.

| Feature | Additional setup |
| --- | --- |
| Media Browser preview and extended features | Follow the setup wizard for SWS and js_ReaScriptAPI. On Windows x64, optionally install JKK SQLite and JKK FileDrag, then restart REAPER. |
| Capture and Visualizer | Add **JKK Monitor**, included in JKK Shared, to REAPER’s **Monitoring FX** chain. Install **JKK Visualizer Editor** to edit the display. |
| Loopmaker, Item Tool, and Startup | Some render operations and automatic launch integration require SWS. |

### Tools at a glance

| Tool | Main features |
| --- | --- |
| JKK Home | Browse recent projects, project templates, registered folders, and project memos. |
| JKK Search | Find REAPER FX, actions, templates, tracks, items, markers, and regions, then activate the result. |
| JKK Media Browser | Search sound libraries, audition sounds, and bring them into Arrange. |
| JKK ReaTools | Edit selected track and item properties, takes, splits, spacing, names, and colors from one panel. |
| JKK Track Manager | Manage TCP and MCP visibility independently and control solo, mute, FX, and record arm. |
| JKK Folder Items | Create parent items from overlapping child item spans, and edit related items as a group when working with collapsed folders. |
| JKK Renamer | Batch-rename project objects. Advanced mode chains operations such as replace, insert, case changes, and numbering. |
| JKK Loopmaker | Build crossfaded loops or arrange sources into sequences and preview them in Arrange. |
| JKK Variator | Generate, compare, and commit audio variations in volume, pan, pitch, and playback rate. |
| JKK XY Pad | Map multiple FX parameters to the X and Y axes and control them together. |
| JKK Capture | Select a passage of recent stereo audio from Monitoring FX and insert it into Arrange. |
| JKK Visualizer | Visualize the JKK Monitor signal. Configure display elements and layout in Visualizer Editor. |
| JKK Renderer | Set source, bounds, filenames, level processing, and metadata, then render immediately or queue the job. |
| JKK Theme | Edit colors and styles for windows that use the shared theme and save presets. |
| JKK Shared | Provides shared modules, JKK Monitor, and JKK Startup for managing a launch action list. |
| JKK Profiler | Inspect REAPER CPU, memory, dropouts, track load, and instrumented JKK script callbacks. |

### JKK Media Browser

- **Manage libraries** — Create databases from source folders or import REAPER Media Explorer databases. The SQLite engine also supports Soundminer and BaseHead imports. Use `Edit & Rescan` to find new or missing files or reread source metadata.
- **Search and filter** — Combine AND, OR, exclusions, and phrases. Add folder and metadata conditions as filter blocks, lock the ones you want to retain, and revisit searches or files through favorites and collections.
- **Edit WAV metadata** — Edit supported tags or apply changes in bulk via CSV. CSV import previews changes before `Apply to WAV` writes tags to the source WAV files.
- **Explore Sound Character and Galaxy View** — Compare analyzed sounds by spectral centroid, active RMS, and sample peak. Galaxy axes position points, while Sound Character ranges narrow results in both Galaxy and Table.
- **Audition and transfer** — Inspect waveforms or spectrograms, compare sounds, and send them to Arrange via `Send to REAPER` or drag and drop.
