<div align="center">

<img src="docs/images/icon.webp" width="128" alt="">

# IHateFinder

**윈도우 탐색기가 손에 익은 사람을 위한 macOS 파일 관리자**

![macOS 14 이상](https://img.shields.io/badge/macOS-14%2B-5B4BC4?style=flat-square) ![Swift 6](https://img.shields.io/badge/Swift-6-5B4BC4?style=flat-square) ![AppKit](https://img.shields.io/badge/UI-AppKit-5B4BC4?style=flat-square) ![외부 의존성 없음](https://img.shields.io/badge/dependencies-0-5B4BC4?style=flat-square)

[English](README.md) | [사용 안내서](docs/guide.ko.md) | [내려받기](#내려받기)

</div>

<p>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/dual-dark.webp">
  <img src="docs/images/dual-light.webp" alt="두 폴더를 나란히 연 화면. 왼쪽은 여행 사진, 오른쪽은 보고서이고 아래에 복사와 이동 버튼이 있다">
</picture>
</p>

파일을 잘라서 다른 폴더에 붙여넣으면 옮겨집니다. 주소창에 경로를 치면 바로 그 폴더가 열립니다. Backspace를 누르면 아까 고른 파일이 선택된 채로 돌아옵니다.

맥으로 바꾼 뒤에도 이 습관이 그대로라면 IHateFinder가 맞을 겁니다. Swift와 AppKit으로 만든 맥 네이티브 앱입니다.

## 손에 익은 대로 누르세요

| 하고 싶은 일 | 누를 키 |
|---|---|
| 파일 옮기기 | **Command-X** 다음 **Command-V** |
| 선택한 항목 열기 | **Return** |
| 뒤로 가기 | **Backspace**(맥 키보드의 **Delete**) |
| 이름 바꾸기 | **F2** |
| 경로 입력하기 | **Command-L**, **Option-D**, **F4** |
| 새로 고치기 | **F5** |
| 양쪽 창에서 반대쪽으로 복사, 이동 | **F5**, **F6** |
| 파일 작업 되돌리기, 다시 실행하기 | **Command-Z**, **Command-Shift-Z** |

손이 아직 Control로 간다면 **Control-C, X, V, A, Z, Y, F, L, N, T, W**도 됩니다.

맥 키보드에서 F2, F5 같은 키는 **fn**과 함께 누릅니다. fn 없이 쓰려면 이름 바꾸기는 **Shift-Return**, 새로 고치기는 **Command-R**, 반대쪽으로 복사와 이동은 **Option-5**와 **Option-6**을 누르세요.

## 갈 곳을 직접 입력하세요

경로 옆의 빈 곳을 클릭하면 바로 칠 수 있습니다. 치는 동안 폴더 후보가 나옵니다. Tab으로 이름을 완성하고 Return으로 엽니다. 파일 경로를 붙여넣으면 그 파일을 골라 주고, `\\서버\공유`를 치면 서버에 연결합니다.

<p>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/path-dark.webp">
  <img src="docs/images/path-light.webp" alt="주소창에 경로를 입력하자 그 안의 폴더들이 후보로 나온 화면">
</picture>
</p>

## 어디에 뒀든 찾으세요

지금 폴더에서 거르고, 하위 폴더까지 찾고, Spotlight로 Mac 전체를 뒤집니다. Spotlight는 파일 내용도 찾고, 결과는 종류와 날짜로 좁힐 수 있습니다. 거르기와 하위 폴더 검색에서는 `*.pdf`처럼 별표를 써도 되고, 한글은 초성만 쳐도 됩니다.

<p>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/search-dark.webp">
  <img src="docs/images/search-light.webp" alt="Mac 전체에서 찾은 결과와 각 파일의 원래 위치가 나온 화면">
</picture>
</p>

## 사진은 사진으로 보세요

목록을 격자로 바꾸고 Control-휠로 그림 크기를 조절할 수 있습니다. 선택, 이름 바꾸기, 끌어다 놓기는 목록과 똑같이 됩니다. Space를 누르면 파일을 열지 않고 미리 볼 수 있습니다.

<p>
<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/grid-dark.webp">
  <img src="docs/images/grid-light.webp" alt="풍경 사진 폴더를 격자로 보는 화면">
</picture>
</p>

## 파일을 잃어버리기 어렵게 만들었습니다

- **파일 작업을 되돌립니다.** 이동, 복사, 이름 바꾸기, 새로 만들기, 압축, 휴지통으로 보내기를 최근 50개까지 되돌리고 다시 실행할 수 있습니다.
- **바꾸면 원래 있던 파일은 휴지통으로 갑니다.** 이름이 겹치면 두 파일을 비교해 보여주고 바꿀지, 건너뛸지, 둘 다 둘지 묻습니다. 폴더끼리는 합칠 수 있습니다.
- **취소한 복사는 뒷정리까지 합니다.** 원본 파일은 그대로 둡니다.
- **버린 파일은 원래 자리로 되돌립니다.** 휴지통에서 고른 항목을 버리기 전의 폴더에 돌려놓습니다.
- **영구 삭제는 휴지통 안에서만 합니다.** 지울 항목의 이름이나 개수를 보여주고 먼저 묻습니다.

탭, 다시 켜도 복원되는 창, 압축 풀기, 여러 파일 이름 한꺼번에 바꾸기, 디스크 꺼내기, 서버 연결, iCloud Drive, AirDrop도 됩니다. 자세한 내용은 [사용 안내서](docs/guide.ko.md)에 있습니다.

## 내려받기

**[최신 버전 내려받기](https://github.com/pgkim42/ihatefinder/releases/latest)** (macOS 14 이상, Apple silicon과 Intel 맥)

1. DMG를 열고 `IHateFinder.app`을 `Applications`로 끌어다 놓습니다.
2. 앱을 엽니다. Apple Developer ID 서명이 없어서 처음에는 macOS가 실행을 막습니다.
3. **시스템 설정 > 개인정보 보호 및 보안**을 열고 IHateFinder 옆의 **그래도 열기**를 선택한 뒤 확인합니다.

데스크탑이나 다운로드 같은 폴더를 처음 열 때 macOS가 접근 권한을 묻습니다. 휴지통과 iCloud Drive에는 [권한이 하나 더](docs/guide.ko.md#폴더-접근-허용하기) 필요할 수 있습니다.

### 갈아타기 전에

- 앱의 메뉴와 안내는 한국어로만 나옵니다.
- 열 보기가 없습니다.
- 휴지통이 없는 디스크의 파일은 이 앱에서 지울 수 없습니다. 지우려고 하면 이유를 알려주고, **Finder에서 폴더 열기**를 누르면 파일이 든 폴더를 Finder로 엽니다.
- 데스크탑과 열기, 저장 창은 계속 Finder와 macOS가 맡습니다. [‘Finder에서 보기’와 디스크 열기](docs/guide.ko.md#기본-파일-뷰어로-쓰기)는 IHateFinder로 바꿀 수 있지만, 다른 앱이 여는 폴더는 macOS 26.4부터 항상 Finder로 열립니다.

## 개발하기

macOS 14 이상과 Xcode가 필요합니다. `make run`이 앱을 빌드해서 엽니다. `make check`에는 SwiftLint도 필요합니다(`brew install swiftlint`).

```bash
git clone https://github.com/pgkim42/ihatefinder.git
cd ihatefinder
make run
```

| 명령 | 하는 일 |
|---|---|
| `make check` | 테스트와 엄격한 SwiftLint 검사를 실행합니다. 테스트는 실제 휴지통을 건드리지 않습니다. |
| `make hooks` | 이 저장소에서 푸시할 때마다 `make check`를 먼저 실행하게 합니다. |
| `make dmg` | Apple silicon과 Intel 맥에서 모두 도는 DMG를 만듭니다. |
| `make release VERSION=0.2.0` | 푸시한 `main`을 검사하고 빌드한 뒤 GitHub CLI(`gh`)로 태그와 DMG를 올립니다. |

파일 작업은 `Sources/IHateFinderCore`에, 화면은 `Sources/IHateFinder`에 있습니다. 앱이 지켜야 할 동작은 [동작 문서](docs/behavior.md)에, Swift와 AppKit을 고른 이유는 [결정 기록](docs/adr/0001-swift-appkit.md)에 적었습니다.
