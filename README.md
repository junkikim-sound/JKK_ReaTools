# <img src="https://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/JKK_Shared/Modules/Icons/JKK_LOGO.png" alt="" width="36" /> JKK ReaTools

REAPER에서 **사운드를 탐색하고, 편집하고, 렌더링하는** 사운드 디자인 툴 모음입니다.

[📦 설치하기](#-설치-및-시작하기) · [사용 매뉴얼](https://junkikim-sound.github.io/JKK_ReaTools/manual/) · [핵심 기능](#-핵심-기능) · [전체 도구](#-전체-도구-구성) · [지원 환경](#-지원-환경)

![JKK ReaTools 전체 작업 환경](https://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/docs/media/01_hero_workspace.png)

`v2.0.2` · REAPER 7.0+ · Windows / macOS · 한국어 / English

---

## [2.0.2 업데이트](CHANGELOG.md)

- **기존 사용자**는 ReaPack에서 **Synchronize packages**로 JKK Shared와 사용 중인 도구를 함께 업데이트하고 REAPER를 다시 시작하세요. 인증 창에서 파일 설치를 요청하면 완료 후 도구를 다시 여세요.
- 설치 중 파일 복사에 실패하면 이전 파일로 복구를 시도합니다. 복구 실패 메시지가 나오면 표시된 백업 경로를 보관하고 쓰기 권한을 확인한 후 다시 설치하세요.
- Media Browser는 미사용 파일 정리 전에 열린 프로젝트의 테이크를 확인하고 휴지통으로만 이동합니다. 닫혀 있는 프로젝트에서 사용하는 파일은 직접 확인하세요. 파일명 검색 인덱스를 처음 만들 때 DB 열기가 평소보다 오래 걸릴 수 있습니다.
- 빠른 이름 변경의 시작 번호, 프로젝트별 트랙 선택 동기화, Visualizer의 LUFS 자동 리셋 성능과 도킹 상태의 매뉴얼 접근성을 개선했습니다.

## 📦 설치 및 시작하기

### 1. ReaPack 설치와 저장소 등록

**Extensions** 메뉴에 **ReaPack**이 없으면 [ReaPack 설치 안내](https://reapack.com/user-guide)를 따라 설치하고 REAPER를 다시 시작하세요. REAPER 7.86 이전 버전에서는 플랫폼별 파일로 설치합니다.

REAPER에서 **Extensions → ReaPack → Import repositories...** 를 열고 아래 주소를 붙여넣은 뒤 **OK**를 누릅니다.

```text
https://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/index.xml
```

### 2. 패키지 설치

**Extensions → ReaPack → Browse packages...** 에서 `JKK`를 검색합니다. **JKK Shared**와 사용할 도구를 각각 **Install**로 지정한 뒤 **Apply**를 누릅니다. ReaImGui도 설치하고 처음 실행하기 전에 REAPER를 다시 시작합니다.

- **필수** `ReaImGui` (v0.10+, 기본 *ReaTeam Extensions* 저장소), `JKK Shared` (v2.0.1 이상, 최신 버전 권장)
- **권장 (확장 기능):** `SWS/S&M Extension`, `js_ReaScriptAPI`
- **Media Browser 고속화 · 외부 드래그용 (선택):** `JKK SQLite`, `JKK FileDrag` *(설치 후 REAPER 재시작)*

### 3. 실행 및 라이선스 인증

**Actions → Show action list**에서 `JKK`를 검색해 실행하거나 단축키를 지정하세요.

> [!IMPORTANT]
> 최초 실행 시 인터넷에 연결하고 발급받은 **라이선스 키**를 입력하세요. **정식 파일 설치 완료**를 확인한 뒤 도구를 열 수 있습니다. 마지막 온라인 인증 확인 후 최대 **14일** 동안 오프라인에서 사용할 수 있습니다.
>
> 인증 후 다운로드나 설치에서 멈추면 연결과 REAPER 리소스 폴더의 쓰기 권한을 확인한 뒤 Action List에서 **JKK_License_Activate**를 다시 실행하세요. 키 발급은 [제작자에게 문의](mailto:junkikim.sound@gmail.com)하세요.

<details>
<summary><b>특정 기능 사용 시 필요한 추가 설정</b></summary>
<br />

| 기능 | 추가 설정 |
| :--- | :--- |
| **Media Browser 전체 기능** | 처음 실행 시 뜨는 안내 마법사에 따라 `SWS`, `js_ReaScriptAPI`, `JKK SQLite`, `JKK FileDrag`를 설치하고 REAPER를 재시작합니다. |
| **Capture · Visualizer** | REAPER의 **Monitoring FX** 체인에 **`JKK Monitor`**를 추가합니다. |
| **Renderer 고화질 비디오 (MP4 · MOV)** | Windows(REAPER 7.80+)에서 Renderer 내 **FFmpeg Setup / Check** 버튼으로 간편하게 설치할 수 있습니다. |
| **REAPER 시작 시 자동 실행 (`JKK Startup`)** | SWS Extension이 설치되어 있으면 원클릭으로 시작 시 자동 실행을 연결할 수 있습니다. |

</details>

> [!TIP]
> **간편한 업데이트:** 새 버전이 나오면 앱 제목 옆에 **빨간 점**이 표시됩니다. 제목이나 점을 클릭해 ReaPack을 열고 바로 업데이트하세요. 목록에 새 버전이 보이지 않으면 **Display → Refresh repositories**를 누르면 됩니다.

---

## ✨ 핵심 기능

### 🗂️ JKK Media Browser — 사운드 탐색의 모든 것을 REAPER 안에서

> *외부 라이브러리 앱을 오가며 창을 전환할 필요가 없습니다. 검색, 청음, 구간 편집, 메타데이터 정리, DAW 전송까지 REAPER 안에서 끝납니다.*

![JKK Media Browser 메인 화면](https://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/docs/media/02_mediabrowser_main.png)

- **대형 라이브러리 검색과 빠른 재오픈** — JKK SQLite를 설치하면 대형 라이브러리의 검색을 가속할 수 있습니다. 첫 실행과 라이브러리 등록에는 인덱싱 시간이 필요합니다. 초기화가 끝난 뒤 창을 숨겼다가 다시 열면 기존 검색 상태를 이어서 사용합니다. **Soundminer · BaseHead · REAPER Media Explorer** 라이브러리를 가져올 수 있습니다.
- **원하는 소리만 정확히 걸러내는 실전 검색** — `AND / OR / NOT / "구문"` 조합, 새 검색에도 유지되는 **필터 블록 잠금**, `!` **UCS v8.2 카테고리 자동완성**, `@` **폴더 파인더**, **119종 사운드 디자인 동의어 사전**, 멀티 탭과 Finder 스타일 **Miller Columns** 탐색을 지원합니다.
- **파형 · 스펙트로그램 & 자동 베리에이션 감지** — 파형·스펙트로그램·하이브리드 뷰와 리스트 내 미니 파형을 제공합니다. 한 파일에 담긴 여러 베리에이션을 자동으로 감지해 키보드로 넘겨 들으며 필요한 구간만 잘라 보낼 수 있습니다.
- **원하는 곳 어디로든 바로 전송** — 선택한 구간에 피치·속도·리버스·게인을 적용한 상태 그대로 REAPER에 6가지 방식으로 삽입하거나, Kontakt · Phase Plant 같은 외부 샘플러와 탐색기로 바로 드래그해 넣을 수 있습니다 *(외부 앱 드래그는 Windows 지원)*.

#### 🌌 Galaxy View — 키워드가 안 떠오를 땐, 소리의 '질감'으로 찾기

![Galaxy View 호버 청음과 Sound Character 필터링](https://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/docs/media/03_mediabrowser_galaxy.png)

소리의 밝기(주파수 중심), 크기(활성 RMS), 피크, 원샷/루프 성격을 분석해 2D 은하수 맵으로 펼쳐 놓습니다. 마우스를 점 위에 올리기만 해도 앞 무음을 건너뛰고 즉시 재생되어, 비슷한 질감의 소리를 직관적으로 찾아낼 수 있습니다.

<details>
<summary><b>Media Browser의 실무 특화 기능 더 보기 (언리얼 에셋 · 소시지 파일 병합 · WAV 메타데이터 · MIDI 프리뷰)</b></summary>
<br />

- **Unreal Engine 사운드 에셋 바로 듣기 *(Windows)*** — 언리얼 에디터를 켜지 않고도 게임 프로젝트의 `Content` 폴더 속 SoundWave 에셋을 안전하게 탐색·청음하고, REAPER 프로젝트로 바로 복사해 쓸 수 있습니다.
- **Sausage Merge (원샷 파일 일괄 병합)** — 흩어진 원샷 변형 파일(`Impact_01`..`08`)을 음질 손실 없이 한 파일(소시지 파일)로 합치고, 구간 마커와 UCS 파일명(`x8`)까지 자동으로 정리합니다. 원본 유지 또는 휴지통 이동 교체 중 선택할 수 있습니다.
- **무손실 WAV 메타데이터 & CSV 일괄 편집** — 오디오 음질을 건드리지 않고 UCS/iXML · ASWG · BWF · INFO · ID3(앨범 아트 포함) · XMP 태그를 편집합니다. Excel 호환 CSV로 대량 수정하고, 변경 내용을 미리 확인한 뒤 원본에 반영할 수 있습니다.
- **프로젝트 템포에 맞춘 MIDI 미리 듣기** — 5종 내장 악기(Piano, Sine Key, Pluck 01/02, Koto) 또는 원하는 WAV 샘플로 `.mid` 파일을 현재 프로젝트 BPM에 맞춰 피아노 롤과 함께 바로 들어볼 수 있습니다.
- **원본 소스 추적(`Reveal Source`) & 누락 파일 찾기** — 타임라인에서 선택한 아이템의 원본 파일과 사용 중인 구간을 브라우저에서 한 번에 열어 확인하고, 누락된 프로젝트 오디오를 라이브러리에서 찾아 손쉽게 재연결합니다.

</details>

---

### 🎛️ JKK ReaTools — 선택하는 순간 바뀌는 올인원 컨트롤 바

> *트랙을 누르면 트랙 도구로, 아이템을 누르면 아이템 도구로. 작업 중 가장 자주 쓰는 기능만 눈앞에 모았습니다.*

![JKK ReaTools 메인 컨트롤 바](https://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/docs/media/04_reatools_hub.png)

- **5개 모듈 패널 & 통합 런처** — **프로젝트 메모 · 컨트롤러 · 빠른 이름 변경 · 아이템 유틸리티(또는 Track Manager) · 컬러 팔레트**를 원하는 조합으로 켜고 끌 수 있습니다. 패널을 모두 접으면 깔끔한 미니 런처 바로 바뀝니다.
- **밸런스를 지키는 상대 조절(`Abs / Rel`)** — 여러 아이템이나 트랙을 선택한 상태에서, 각각의 밸런스를 유지한 채 볼륨·팬·피치·재생속도를 한꺼번에 밀고 당길 수 있습니다.
- **피크 기준 간격 정렬 & 스마트 분할** — 오디오 피크를 자동 감지해 마커를 찍고, 피크 위치 기준으로 여러 아이템 간격(Grid · 초 · RPM)을 딱 맞춥니다. **Dynamic Split**, **Split & Takes**, 실시간 미리 보기 **Grid Split**을 바로 실행합니다.
- **10종 큐레이션 컬러 팔레트** — HSV 컬러 휠과 엄선된 24색 팔레트 10종, 랜덤 배색, 폴더 하위 트랙·아이템 일괄 적용을 지원합니다.

---

### 🔍 JKK Search — 플러그인부터 액션, 프로젝트 요소까지 1초 만에

![JKK Search 통합 검색](https://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/docs/media/05_search.png)

- **REAPER의 모든 것을 한 검색창에서** — FX(VST/VST3/CLAP/JS/LV2), FX 체인, 트랙 템플릿, 액션, 현재 프로젝트의 트랙·아이템·마커·리전, 최근 프로젝트까지 한 번에 찾아 바로 실행합니다.
- **타이핑을 줄여주는 영리한 검색** — `rba`만 쳐도 `RBass`가 뜨는 **초성/유사 검색**, VST3가 있으면 **중복 VST2 자동 숨김**, 새로 설치된 플러그인(`New`) 자동 표시, 드래그 앤 드롭 삽입 및 커스텀 태그 분류를 지원합니다.
- **빈 FX 슬롯 대체 & 브라우저 연동** — 트랙의 빈 FX 슬롯을 클릭하면 바로 `JKK Search`가 열리도록 설정할 수 있고, 검색창에서 `Shift+Enter`를 누르면 `Media Browser`에서 즉시 사운드를 검색합니다.

> **함께 쓰면 좋은 `JKK Home`:** 최근 프로젝트, 프로젝트 템플릿, 작업 폴더를 한 화면에 모아 관리합니다. 프로젝트를 열기 전에 **BPM · 샘플레이트 · 트랙/아이템 수 · 프로젝트 메모**를 미리 확인하고, 새 탭·FX 오프라인·읽기 전용으로 바로 열 수 있습니다.

---

### 🎧 사운드 디자인 — 캡처 · 변형 · 루프 · 매크로

> *사운드 디자이너가 매일 반복하는 "지나간 소리 낚아채기 → 변형 뽑기 → 루프 다듬기 → 움직임 만들기"를 실시간 미리 보기로 압축했습니다.*

#### 🎙️ JKK Capture — 방금 지나간 우연한 소리, 놓치지 마세요

![JKK Capture 60초 회고 오디오 캡처](https://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/docs/media/09_capture.png)

녹음 버튼을 누르지 않았어도 괜찮습니다. 최근 **60초의 스테레오 오디오**를 항상 대기 상태로 담아두다가, 마음에 드는 순간이 지나가면 파형에서 드래그해 길게 눌러 들어보고 그대로 타임라인이나 외부 샘플러로 끌어다 놓으세요. 창 비율에 따라 가로/세로가 자동으로 전환됩니다.

#### 🎲 JKK Variator — 한 번에 뽑는 자연스러운 변형

![JKK Variator 오디오 변형 생성기](https://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/docs/media/07_variator.png)

선택한 오디오로 최대 12개의 베리에이션을 실시간 생성해 바로 들어봅니다. 볼륨·팬·피치·재생속도를 단순 고정값이 아니라 **시간에 따라 움직이는 커브(Envelope & Stretch Marker)**로도 자동 생성할 수 있습니다. 마음에 드는 후보만 개별 **Lock**하고 나머지만 다시 굴린 뒤, 깔끔하게 한 번에 확정하세요.

#### 🔁 JKK Loopmaker — 이음매 없는 루프 & 시퀀서

![JKK Loopmaker 루프 생성기 & 시퀀서](https://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/docs/media/08_loopmaker.png)

**Loopmaker**에서 7종 크로스페이드 커브와 부드러운 Source Start 스크러빙으로 이음매가 티 나지 않는 자연스러운 루프를 만듭니다. **Sequencer** 탭에서는 여러 사운드 소스를 초·그리드·RPM 간격, 최대 8보이스 겹침(Polyphony), 연속 반복 금지 옵션으로 손쉽게 배열할 수 있습니다.

#### 🕹️ JKK XY Pad — 살아 움직이는 다중 FX 매크로

![JKK XY Pad 매크로 및 궤도 LFO](https://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/docs/media/10_xypad.png)

여러 트랙과 마스터의 FX 파라미터를 원클릭 **Learn**으로 X·Y축에 묶어 한 손으로 동시에 조종합니다.

- **부드러운 관성(Glide)** — 마우스를 빠르게 움직여도 매끄럽게 따라오며 자연스러운 질감 변화를 만듭니다.
- **자동 회전 궤도 LFO(Orbit)** — 커서 주변을 타원 궤도로 스스로 회전해 정적인 사운드에 생동감을 더합니다.
- **4가지 반응 커브** — Normal, Center Peak, Radial Peak/Valley로 축별 움직임을 자유롭게 설계할 수 있습니다.
- 트랙 내 FX 순서를 바꿔도 매핑이 깨지지 않고 프로젝트에 그대로 저장됩니다.

---

### 📁 세션 정리 & 출력 — 트랙 관리 · 이름 변경 · 멀티 탭 렌더링

#### 🎚️ JKK Track Manager

![JKK Track Manager 트랙 비활성화 및 관리](https://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/docs/media/12_trackmanager.png)

TCP와 MCP 표시를 따로 관리하고 Solo · Mute · FX · Arm을 한 번에 제어합니다. **트랙 비활성화(Active)**를 끄면 기존 FX 상태와 설정을 기억해 둔 채 트랙을 완전히 꺼 CPU를 아끼고, 필요할 때 원래 상태 그대로 복원합니다. 폴더 구조를 유지한 자연스러운 A–Z 정렬도 지원합니다.

#### 🏷️ JKK Renamer

![JKK Renamer 일괄 이름 변경](https://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/docs/media/13_renamer.png)

아이템·트랙·리전·마커의 이름을 Before → After로 보며 일괄 변경합니다. `!` **UCS v8.2(753종)**, `$` **와일드카드(24종)**, 부모-자식 **계층형 자동 넘버링(`01_01`)**을 지원하며, Advanced 탭에서는 치환·삽입·제거·대소문자 변환 등 **9종 작업을 프리셋 파이프라인**으로 묶어 반복 적용할 수 있습니다.

#### 🎬 JKK Renderer — 자주 쓰는 렌더 세팅을 탭 하나로

![JKK Renderer 멀티 탭 렌더링 및 렌더 큐](https://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/docs/media/14_renderer.png)

- **용도별 멀티 탭 프리셋** — 게임 효과음, 스템, 영상 납품 등 자주 쓰는 렌더 구성을 탭으로 저장해 두고 클릭 한 번으로 전환합니다.
- **키보드만으로 설정 전환(`#` 명령어)** — 파일명 입력창에서 `!` UCS, `$` 와일드카드뿐 아니라 `#rate96000`, `#chmono`, `#fmp4` 같은 단축 명령으로 옵션을 즉시 바꿀 수 있습니다.
- **깔끔한 자체 렌더 큐 & 고화질 비디오 출력** — 임시 프로젝트 복사본을 남기지 않는 자체 렌더 큐와 완료 검증을 제공하며, Windows에서는 **FFmpeg 9.1(고화질 H.264 MP4 · MJPEG/24-bit PCM MOV) 원클릭 설치 마법사**를 내장했습니다.

> **함께 쓰면 좋은 `JKK Folder Items`:** 겹치는 하위 아이템 구간을 상위 폴더 트랙의 **폴더 클립**으로 자동 생성합니다. 폴더를 더블클릭해 접으면 하위 아이템이 한 덩어리처럼 함께 이동·편집되고, 펼치면 기존 그룹이 그대로 복원됩니다.

---

### 🖥️ 실시간 모니터링 & 22종 테마

#### 📊 JKK Visualizer — 한눈에 들어오는 사운드의 모든 표정

![JKK Visualizer 실시간 오디오 분석과 Living Fluid](https://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/docs/media/15_visualizer_fluid.png)

**LUFS**(4종 자동 리셋), **Goniometer**(호버 3배 잔상), **Scope**, **Spectrum**(호버 시 Hz·음정 표시 및 홀드 프리즈), **Spectrogram**(호버 4배 슬로우), 그리고 사운드에 살아 움직이듯 반응하는 **`Living Fluid`**까지 6개 모듈을 원하는 순서와 비율로 배치합니다. 휠로 각 모듈 감도를 바로 조절할 수 있고, 전용 에디터와 저부하 모드도 지원합니다.

#### 🎨 JKK Theme — 22가지 프리셋으로 완성하는 나만의 작업 공간

![JKK Theme 22종 Dark Light Vivid 프리셋](https://raw.githubusercontent.com/junkikim-sound/JKK_ReaTools/master/docs/media/16_themes.png)

**Dark 8종 · Light 7종 · Vivid 7종** 총 22개의 완성된 프리셋이 준비되어 있습니다. 테마나 폰트, 포인트 색상을 바꾸면 열려 있는 모든 JKK 창에 실시간으로 반영됩니다.

---

## 🧰 전체 도구 구성

ReaPack에서 필요한 도구만 골라 설치할 수 있습니다.

| 분류 | 도구 | 한 줄 소개 |
| :--- | :--- | :--- |
| **탐색 · 검색** | **JKK Media Browser** | 초고속 사운드 라이브러리, Galaxy View, 언리얼 에셋, 소시지 병합, WAV/CSV 메타데이터, MIDI 프리뷰 |
| | **JKK Search** | FX · 액션 · 템플릿 · 프로젝트 요소 통합 검색, 초성 검색, 빈 FX 슬롯 대체, Media Browser 연동 |
| | **JKK Home** | 최근 프로젝트 · 템플릿 · 작업 폴더 허브, 열기 전 BPM·트랙 수·프로젝트 메모 미리 보기 |
| **편집 · 정리** | **JKK ReaTools** | 선택에 맞춰 바뀌는 5패널 컨트롤 바(메모 · `Abs/Rel` 조절 · 이름 변경 · 피크 정렬/분할 · 컬러 팔레트) & 런처 |
| | **JKK Track Manager** | TCP/MCP 분리 표시, CPU를 아끼는 비파괴 트랙 비활성화, 폴더 안전 A–Z 정렬 |
| | **JKK Folder Items** | 폴더 클립 자동 생성 및 더블클릭 접기/펼치기 그룹 편집 |
| | **JKK Renamer** | UCS v8.2 · 와일드카드 · 계층형 넘버링 & 9단계 고급 파이프라인 일괄 이름 변경 |
| **사운드 디자인** | **JKK Capture** | 최근 60초 스테레오 오디오 상시 회고 캡처, 원형 파형 청음 & 드래그 삽입 |
| | **JKK Variator** | 볼륨 · 팬 · 피치 · 재생속도 정적/동적 베리에이션 실시간 생성 & 개별 Lock |
| | **JKK Loopmaker** | 7종 커브 크로스페이드 루프 생성기 & 멀티소스 Polyphony 시퀀서 |
| | **JKK XY Pad** | 다중 트랙/FX 매크로 패드, 관성 Glide, 4종 반응 커브 & 자동 회전 궤도 LFO |
| **모니터링 · 출력** | **JKK Visualizer** | LUFS · Gonio · Scope · Spectrum · Spectrogram · `Living Fluid` & 전용 스타일 에디터 |
| | **JKK Renderer** | 멀티 탭 렌더 프리셋, `#` 키보드 명령어, 자체 렌더 큐, 고화질 MP4/MOV 출력 |
| | **JKK Theme** | 22종 내장 프리셋(Dark · Light · Vivid) 및 폰트·색상 실시간 테마 편집기 |
| **유틸리티** | **JKK Actions** | 스냅 통합 등 매일 체감되는 실용 액션 5종 |
| | **JKK Profiler** | REAPER와 실행 중인 JKK 도구의 리소스 사용량 실시간 확인 |
| | **JKK Startup · Settings** | REAPER 시작 시 자동 실행 조합 관리, 전역 화면 배율(50–180%) 및 한/영 언어 설정 |

<details>
<summary><b>JKK Actions에 포함된 5가지 실용 액션 보기</b></summary>
<br />

1. **Toggle Unified Snap** — Arrange와 MIDI Editor의 스냅을 단축키 하나로 동시에 토글합니다.
2. **Sync Snap** — 어느 쪽 스냅을 바꿔도 반대편과 툴바 버튼 상태를 자동으로 동기화합니다.
3. **Insert Retroactive MIDI Tail** — 회고 녹음된 MIDI 중 최근 N초만 깔끔하게 배치하고, 앞선 연주는 왼쪽 끝을 늘려 언제든 꺼낼 수 있게 유지합니다.
4. **Wheel Vertical Zoom** — TCP와 Arrange 어디서나 `Alt+Wheel`로 파형 높이를 부드럽게 확대·축소합니다.
5. **MIDI CC Lane Selection** — MIDI Editor CC 레인에서 드래그할 때 다른 레인이나 노트 선택이 섞이지 않도록 깔끔히 정리합니다.

</details>

---

## 💡 JKK ReaTools를 만든 이유

여러 제작자의 스크립트를 따로 모아 쓰다 보면 창마다 디자인도, 단축키도, 작업 흐름도 제각각입니다.
**JKK ReaTools**는 사운드 탐색부터 편집, 변형, 캡처, 모니터링, 렌더링까지 — 사운드 디자이너의 작업 전체를 **하나의 감각과 하나의 흐름**으로 묶어주는 통합 스위트입니다.

- **공유 테마와 화면 배율** — 22종 테마와 화면 배율을 함께 사용합니다. 언어 설정은 도구별로 적용되는 설명과 툴팁을 바꿉니다. 짧은 조작 이름은 영어로 표시되는 경우가 있습니다.
- **도구끼리 자연스럽게 이어지는 동선** — 검색창에서 사운드 브라우저로 바로 넘어가고, 빈 FX 슬롯을 눌러 플러그인을 불러오며, 타임라인 아이템의 원본 구간을 한 번에 찾아갑니다.
- **미리 듣고 확정하는 비파괴 워크플로** — 변형과 루프는 프로젝트에 반영하기 전에 들어볼 수 있습니다. Media Browser에서 WAV 메타데이터를 편집하거나 미사용 파일을 휴지통으로 보내면 디스크의 파일에 직접 적용됩니다. 실행 전 확인 창에서 대상과 복구 방법을 확인하세요.
- **필요한 도구만 골라 쓰는 모듈식 구성** — 전체 스위트를 한 번에 쓰거나, 당장 필요한 도구만 선택해 가볍게 시작할 수 있습니다.

---

## 💻 지원 환경

| 기능 | Windows (64-bit) | macOS (Intel / Apple Silicon) |
| :--- | :---: | :---: |
| **전체 JKK 도구 & 고속 사운드 DB** | ✅ 지원 | ✅ 지원 |
| **외부 앱(Kontakt · 탐색기 등)으로 바로 파일 드래그** | ✅ 지원 | ➖ *(REAPER 내부 드래그 지원)* |
| **Unreal Engine 사운드 에셋 추출** | ✅ 지원 | ➖ |
| **Renderer 고화질 비디오 원클릭 설치 마법사** | ✅ 지원 | ➖ *(수동 설치 시 사용 가능)* |
| **Profiler의 REAPER 프로세스 CPU · RAM 측정** | ✅ 지원 *(js_ReaScriptAPI 필요)* | ➖ *(도구별 콜백 시간은 표시)* |

---

## 🤝 Credits & Contact

- **Author:** Junki Kim ([junkikim.sound@gmail.com](mailto:junkikim.sound@gmail.com))
- **Thanks to** cfillion, Julian Sader, Reapertips (`JKK Home` inspiration), Tobokegao (`JKK Visualizer` performance updates). [ReaImGui](https://github.com/cfillion/reaimgui) · [ReaPack](https://reapack.com/) · [SWS Extension](https://www.sws-extension.org/) · [js_ReaScriptAPI](https://github.com/ReaTeam/Extensions/blob/master/API/js_ReaScriptAPI.ext) · [Reapertips ReaScripts](https://github.com/Reapertips/ReaScripts)
