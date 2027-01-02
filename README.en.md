<div align="center">

<img src="docs/images/hero-banner.jpg" alt="SmartLanguage" width="680" />

# SmartLanguage

**Smart Input Method Switcher for macOS**

Auto-switch keyboard input source by app, website, and document language — with a Dynamic Notch HUD.

Native Swift · **~10 MB RAM · 0 Idle Wakeups · 0.1% CPU · 0% GPU** · 2.3 MB DMG · 100% local, zero telemetry

[![macOS 14+](https://img.shields.io/badge/macOS-14.0%2B-000000?style=flat-square&logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Download DMG](https://img.shields.io/badge/Download-v1.3%20.dmg-148FF5?style=flat-square&logo=apple&logoColor=white)](https://github.com/feihanwen/SmartLanguage/releases/latest)
[![100% Local](https://img.shields.io/badge/Privacy-100%25%20Local-30D158?style=flat-square)](PRIVACY.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue?style=flat-square)](LICENSE)

[简体中文](README.md) · [繁體中文](README.zh-Hant.md) · **English** · [日本語](README.ja.md) · [한국어](README.ko.md)

</div>

---

## Core Features

### 1. App & Website Auto-Switching
<p align="center"><img src="docs/images/feature-context-switching.jpg" alt="App & Website Switching" width="560" /></p>

- **App Rules**: Set *Fixed / Remember / Ignore* per app. Switches on the **first keystroke** — no click needed.
- **Website Rules**: Match by **domain, wildcard, prefix, contains, or domain + path** (e.g. `github.com → EN`, `docs.google.com/spreadsheets → EN`).
- **8 Browsers**: Safari, Chrome, Edge, Arc, Brave, Vivaldi, Chromium, Opera. Unconfigured sites still remember your last language per domain.

### 2. Per-Document Language Detection
<p align="center"><img src="docs/images/feature-document-detection.jpg" alt="Document Language Detection" width="560" /></p>

- Tracks **Word, PowerPoint, Google Docs / Slides / Sheets** independently per document.
- Detects primary language on first open; skips **bilingual documents** below the threshold (default 70%).

### 3. Dynamic Notch HUD & Indicators
<p align="center"><img src="docs/images/feature-notch-hud.jpg" alt="Dynamic Notch HUD" width="560" /></p>

- **Notch HUD**: 5 redesigned styles (*Wings / Island / Morph / Edge / Glass*), Switch / Persistent modes, Left / Right / Both wings, glow effects, and custom per-language colors.
- **Peek Shortcut**: Press `⌃⌥L` anytime to reveal the current input source.
- **Extras**: Click-through corner floating badge, hide macOS cursor bubble, hide native menu bar icon, and enhanced CJK / third-party IME compatibility.

---

## Performance & Reliability

- **Extremely lightweight**: v1.3 uses **`~10 MB`** resident physical memory (down 63%), **`0`** idle wakeups, and **`0`** persistent helper subprocesses — shipped in a **`2.3 MB` DMG** (**`3.3 MB`** `.app`).
- **Microsecond switching engine**: **72×–863×** faster core hot paths (`0.65 µs` rule resolution, `0.85 µs` URL matching, `12.2 µs` single-pass UTF-8 document language analysis per ~1,500 chars), plus a dedicated-thread `CGEventTap` with zero IPC in the keystroke callback.
- **Swift 6 concurrency safety & config protection**: zero `nonisolated(unsafe)`, 106 unit & property-based tests (`./scripts/test.sh` · `./scripts/baseline.sh`), and automatic `.bak` backup on malformed JSON configs.

---

## Install

**Option 1: One-line command (Recommended — zero dependencies, skips Gatekeeper)**

```bash
curl -fsSL https://raw.githubusercontent.com/feihanwen/SmartLanguage/main/install.sh | bash
```

**Option 2: Homebrew**

```bash
brew install --cask feihanwen/tap/smartlanguage
```

If macOS blocks first launch, run `xattr -cr /Applications/SmartLanguage.app`. Upgrade / Uninstall: `brew upgrade --cask smartlanguage` · `brew uninstall --cask smartlanguage`

**Option 3: Manual DMG**

1. Download **`SmartLanguage_v1.3_arm64.dmg`** from [Releases](https://github.com/feihanwen/SmartLanguage/releases/latest) (macOS 14.0+, Apple Silicon).
2. Drag `SmartLanguage.app` into `/Applications`.
3. If macOS blocks the first launch, **right-click `SmartLanguage.app` → Open**, or run:
   ```bash
   xattr -cr /Applications/SmartLanguage.app
   ```

After installing, grant **Accessibility** permission in *System Settings → Privacy & Security*.

> **Signing & Notarization**: Prebuilt releases are **ad-hoc signed and not notarized by Apple** (no paid Developer ID certificate yet), so macOS Gatekeeper may show a warning unless you use `install.sh` or `xattr -cr`. You can also audit and build from source: `./scripts/bundle.sh` · `./scripts/test.sh` (requires Swift 6 / Xcode 16+ or Command Line Tools).

## Privacy & Security

100% local. Zero telemetry, zero network requests, no keylogging. Config lives in `~/Library/Application Support/SmartLanguage/`.

- Full privacy policy: [PRIVACY.md](PRIVACY.md)
- Security policy & notarization details: [SECURITY.md](SECURITY.md)

## License

Licensed under the [MIT License](LICENSE).
