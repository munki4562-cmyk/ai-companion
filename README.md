# AI 컴패니언

ChatGPT, Claude, Gemini를 단축키 하나로 띄우고 숨기는 가벼운 창 도구. Windows(`ai_companion.py`)와 macOS(`mac/`)를 지원한다.

![작업 중에 Option+Space로 띄워서 묻고 다시 숨기는 모습](docs/demo.gif)

맥에서 표를 보다가 `Option+Space`로 띄워 물어보고 다시 숨기는 모습 ([mp4](docs/demo.mp4)). 표는 예시용 가짜 데이터다.

## 동작 방식
- 전용 프로필(`%LOCALAPPDATA%\AICompanion\profile`)로 Chrome `--app` 창을 띄운다.
- `Ctrl+Space`: 창 띄우기/숨기기 (전역 단축키)
- 창이 앞에 있을 때만: `Alt+1` ChatGPT, `Alt+2` Claude, `Alt+3` Gemini, `Esc` 숨기기
- 창은 마우스가 있는 모니터 오른쪽 아래에 460x760으로 뜨고 맨 위에 고정된다.
- 디스크 캐시 100MB 제한, 회색 테마 적용.
- 트레이 아이콘 메뉴에서 서비스 열기, 종료.

## 필요한 것
- Windows, Python 3, Chrome
- `pip install psutil pystray pillow pywinauto` (pywinauto는 계정 추가·전환 창의 주소를 읽는 데 씀)

## 실행
- `AI컴패니언 실행.bat` 더블클릭, 또는 `pythonw ai_companion.py`
- 시작프로그램: `shell:startup` 폴더에 `pythonw.exe "경로\ai_companion.py"` 바로가기를 넣는다.

## 입력칸 자동 포커스 확장 (`focus-extension/`)
창을 다시 띄우면 입력칸에 커서를 놓는 Chrome 확장.
1. 컴패니언 창에서 `chrome://extensions` 열기 (새 탭으로 열림)
2. 개발자 모드 켜기 → "압축해제된 확장 프로그램 로드" → `focus-extension` 폴더 선택
3. 열려 있던 서비스 페이지 새로고침

## macOS 버전 (`mac/`)
Swift 메뉴바 앱. Xcode 명령줄 도구만 있으면 된다. 브라우저를 띄우지 않고 앱이 직접 WebView(WKWebView) 창을 띄운다.

| Windows | macOS |
|---|---|
| `Ctrl+Space` 보이기/숨기기 | `Option+Space` (Cmd/Ctrl+Space는 Spotlight·입력 소스와 겹침) |
| `Alt+1/2/3` 서비스 전환 | `Option+1/2/3` 또는 제목줄의 GPT/Claude/Gemini 단추 (컴패니언 창이 앞에 있을 때만) |
| `Esc` 숨기기 | `Esc`, `Cmd+W`, 빨간 닫기 단추 (한글 조합 중인 Esc는 입력기에 넘김) |
| 트레이 아이콘 | 메뉴바 ✨ 아이콘 |
| `%LOCALAPPDATA%\AICompanion` | `~/Library/Application Support/AICompanion` (상태·로그), 로그인 정보는 앱 전용 WebKit 저장소 |
| 시작프로그램 바로가기 | 메뉴의 "로그인 시 자동 실행" (LaunchAgent) |

빌드·설치
```
cd mac
./build.sh            # mac/build/AI 컴패니언.app 생성
./build.sh --install  # ~/Applications 에 복사하고 실행
```
처음 한 번 각 서비스에 로그인한다. 손쉬운 사용 권한은 필요 없다.

창 안에서 쓰는 것
- `Cmd+R` 새로고침, `Cmd+[` / `Cmd+]` 뒤로·앞으로, `Cmd+F` 찾기, 복사·붙여넣기 등 일반 편집 단축키
- 로그인 팝업(Google·Apple 등)은 작은 창으로 뜨고, 서비스 주소로 가는 새 창(Gemini 계정 전환 등)은 본창에서 열린다. 그 밖의 새 창 링크와 `Cmd+클릭`은 기본 브라우저로 열린다
- 파일 첨부, 다운로드(다운로드 폴더), 마이크(처음에 권한을 물음)
- 메뉴바 메뉴의 "현재 페이지를 기본 브라우저로 열기"

왜 Chrome 창을 쓰지 않나 (2026-12-13 변경)
- 맥은 앱을 번들 ID로 구분한다. 전용 프로필로 띄운 Chrome도 `com.google.Chrome`이라, 일반 Chrome이 꺼져 있으면 Dock 클릭이나 링크 열기가 컴패니언 Chrome으로 들어갔다.
- 맥은 창 하나만 숨길 수 없어 숨기기가 앱 전체를 가렸고, 섞여 들어온 일반 창까지 같이 숨겨졌다.
- 앱이 직접 창을 띄우면서 일반 Chrome과 완전히 분리되고, 윈도우판처럼 맨 위 고정과 창 하나만 숨기기가 된다.
- `focus-extension`은 맥에서 쓰지 않는다(같은 동작을 앱에 넣었다).
