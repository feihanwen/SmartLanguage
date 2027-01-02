<div align="center">

<img src="docs/images/hero-banner.jpg" alt="SmartLanguage" width="680" />

# SmartLanguage

**macOS 스마트 입력 소스 자동 전환 도구**

앱·웹사이트·문서 본문 언어에 맞춰 입력 소스를 자동 전환하며 노치 HUD를 제공합니다.

네이티브 Swift · **메모리 ~10 MB · 유휴 깨움 0 · CPU 0.1% · GPU 0%** · 2.3 MB DMG · 100% 로컬, 텔레메트리 없음

[![macOS 14+](https://img.shields.io/badge/macOS-14.0%2B-000000?style=flat-square&logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Download DMG](https://img.shields.io/badge/Download-v1.3%20.dmg-148FF5?style=flat-square&logo=apple&logoColor=white)](https://github.com/feihanwen/SmartLanguage/releases/latest)
[![100% Local](https://img.shields.io/badge/Privacy-100%25%20Local-30D158?style=flat-square)](PRIVACY.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue?style=flat-square)](LICENSE)

[简体中文](README.md) · [繁體中文](README.zh-Hant.md) · [English](README.en.md) · [日本語](README.ja.md) · **한국어**

</div>

---

## 핵심 기능

### 1. 앱 & 웹사이트별 자동 전환
<p align="center"><img src="docs/images/feature-context-switching.jpg" alt="앱 및 웹사이트 전환" width="560" /></p>

- **앱 규칙**: 앱마다 *고정 / 기억 / 무시* 설정 가능. 클릭 없이 **첫 키 입력 시 바로 전환**.
- **웹사이트 규칙**: **도메인, 와일드카드, 접두사, 포함, 도메인+경로** 지원 (예: `github.com → EN`, `docs.google.com/spreadsheets → EN`).
- **8개 브라우저**: Safari, Chrome, Edge, Arc, Brave, Vivaldi, Chromium, Opera. 미설정 사이트도 도메인별로 자동 기억.

### 2. 문서 본문 언어 자동 감지
<p align="center"><img src="docs/images/feature-document-detection.jpg" alt="문서 언어 감지" width="560" /></p>

- **Word, PowerPoint, Google Docs / Slides / Sheets**를 문서별로 개별 기억.
- 처음 열 때 본문 주 언어를 자동 감지하며 **이중 언어 문서**(임계값 미만, 기본 70%)는 현재 상태를 유지합니다.

### 3. 다이내믹 노치 HUD & 미니멀 표시기
<p align="center"><img src="docs/images/feature-notch-hud.jpg" alt="노치 HUD" width="560" /></p>

- **노치 애니메이션**: 새롭게 다듬어진 5가지 스타일(`윙` / `아일랜드` / `모프` / `엣지` / `글래스`), 전환 시/항상 표시, 좌/우/양쪽, 효과 및 언어별 색상 커스터마이징.
- **빠른 확인**: `⌃⌥L` 단축키로 언제든 현재 입력 소스 확인.
- **추가 기능**: 클릭 통과 모서리 플로팅 배지, 시스템 커서 말풍선 숨기기, 기본 메뉴 막대 아이콘 숨기기, CJK / 서드파티 IME 호환 모드.

---

## 성능 및 안정성

- **극한의 경량화**: v1.3 기준 상주 메모리 **`~10 MB`**(이전 대비 63% 절감), 유휴 깨움 **`0`**, 상주 보조 프로세스 **`0`**, **`2.3 MB` DMG**(`.app` **`3.3 MB`**).
- **마이크로초급 전환 엔진**: 핵심 핫패스 **72×–863×** 가속(규칙 해석 `0.65 µs`, URL 매칭 `0.85 µs`, 단일 패스 UTF-8 문서 언어 분석 `12.2 µs` / 약 1,500자). 전용 스레드 `CGEventTap`으로 키 입력 콜백 내 IPC 제로.
- **Swift 6 동시성 안전성 및 설정 보호**: `nonisolated(unsafe)` `0`건, 106개의 단위·속성 기반 테스트(`./scripts/test.sh` · `./scripts/baseline.sh`) 포함, 손상된 JSON 설정은 자동 `.bak` 백업으로 덮어쓰기 방지.

---

## 설치

**방법 1: 한 줄 명령어 (권장 — 의존성 없음, Gatekeeper 생략)**

```bash
curl -fsSL https://raw.githubusercontent.com/feihanwen/SmartLanguage/main/install.sh | bash
```

**방법 2: Homebrew**

```bash
brew install --cask feihanwen/tap/smartlanguage
```

첫 실행 시 차단되면 `xattr -cr /Applications/SmartLanguage.app`을 실행하세요. 업데이트 / 제거: `brew upgrade --cask smartlanguage` · `brew uninstall --cask smartlanguage`

**방법 3: 수동 다운로드**

1. [Releases](https://github.com/feihanwen/SmartLanguage/releases/latest)에서 **`SmartLanguage_v1.3_arm64.dmg`** 다운로드 (macOS 14.0+, Apple Silicon).
2. `.dmg`를 열고 `SmartLanguage.app`을 응용 프로그램 폴더로 드래그.
3. 첫 실행 시 차단되면 **우클릭 → 열기**, 또는 터미널에서 실행:
   ```bash
   xattr -cr /Applications/SmartLanguage.app
   ```

설치 후 *시스템 설정 → 개인정보 보호 및 보안 → 손쉬운 사용* 권한을 허용하면 바로 사용할 수 있습니다.

> **서명 및 공증 상태**: 현재 배포 바이너리는 **ad-hoc 서명이며 Apple 공증(Notarization)을 받지 않았습니다**. 첫 실행 시 Gatekeeper 경고가 표시될 수 있습니다. 소스에서 직접 빌드 및 테스트할 수 있습니다: `./scripts/bundle.sh` · `./scripts/test.sh` (Swift 6 / Xcode 16+ 또는 Command Line Tools 필요).

## 개인정보 보호 및 보안

100% 로컬에서 동작하며 네트워크 요청, 텔레메트리, 키로깅이 없습니다. 설정은 `~/Library/Application Support/SmartLanguage/`에 저장됩니다.

- 개인정보 처리방침: [PRIVACY.md](PRIVACY.md) (영어)
- 보안 정책: [SECURITY.md](SECURITY.md) (영어)

## 라이선스

[MIT License](LICENSE)로 배포됩니다.
