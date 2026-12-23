<div align="center">

<img src="docs/images/hero-banner.jpg" alt="LangFlow Hero Banner" width="100%" />

# LangFlow

**Smart, Context-Aware Input Method Switcher for macOS**

Automatically switch your keyboard input source by **App**, **Browser Domain / URL Path**, and **Document Content Language** — paired with a native **Dynamic Notch HUD** and crisp minimal indicators.

[![macOS](https://img.shields.io/badge/macOS-14.0%2B-000000?style=flat-square&logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org/)
[![Version](https://img.shields.io/badge/Version-1.0.0-148FF5?style=flat-square)](#installation--build)
[![Local & Private](https://img.shields.io/badge/Privacy-100%25%20Local-30D158?style=flat-square)](#privacy--local-storage)
[![Download DMG](https://img.shields.io/badge/Download-v1.0.0%20.dmg-24B8B8?style=flat-square&logo=apple&logoColor=white)](https://github.com/feihanwen/LangFlow/releases/latest)

[简体中文](README.md) · **English** · [🎬 20s Promo Video](docs/video/LangFlow_promo_20s.mp4) · [⬇️ Download DMG](https://github.com/feihanwen/LangFlow/releases/latest)

</div>

---

## ✨ Why LangFlow?

If you type in English, Chinese, Japanese, Korean, or multiple keyboard layouts on macOS, you've probably felt this friction every single day:

- Switching back to Terminal or Xcode and accidentally typing Chinese pinyin instead of commands;
- Returning to chat apps or local forums only to realize you're still in English mode;
- Working on an English Word paper and a Chinese PowerPoint deck side by side, hitting `Caps Lock` / `⌃Space` over and over;
- Switching into a third-party CJK input method (Sogou, Rime/Squirrel, WeType, etc.) and having macOS still output Latin characters;
- Wanting a cleaner visual cue than the intrusive macOS cursor popover or generic menu bar icon.

**LangFlow** eliminates all of it with a lightweight, native, 100% local Swift engine: **no shortcuts to memorize — your input language simply flows with your context.**

---

## 🚀 Key Features

### 1. Multi-Layer Context-Aware Switching Rules

<img src="docs/images/feature-context-switching.jpg" alt="Context-Aware Switching by App and Website" width="100%" />

LangFlow gives you three crisp, predictable strategies across both **native macOS apps** and **browser tabs**:

| Strategy | Behavior | Ideal For |
| :--- | :--- | :--- |
| **Fixed** | Always switches to your chosen input source on entry | Terminal / Xcode / GitHub → `ABC`; Chat / Chinese forums → `Pinyin` |
| **Remember** | Automatically remembers the last input source you manually used in that context | Browsers, Notes, Notion, mixed-language apps |
| **Ignore** | Leaves the current input source completely untouched | Games, full-screen video, transient utilities |

- **Per-App Rules**: Add any `.app` from disk or pick directly from currently running apps. You can also bind a rule for the active foreground app in one click from the menu bar.
- **Browser URL & Domain Rules**:
  - Three match modes:
    - **Domain**: Matches domains, subdomains, wildcards (e.g. `github.com`, `*.github.com`), and **domain + path** combinations (e.g. `docs.google.com/spreadsheets`) with higher specificity.
    - **Prefix**: Matches URL prefixes regardless of scheme (`http://` / `https://`).
    - **Contains**: Matches any substring anywhere in the URL.
  - **Specificity-Based Priority Scoring**: When multiple rules match, LangFlow always picks the most specific one (`domain + path` > `exact domain` > `parent domain` > `prefix` > `contains`).
  - **Ephemeral Per-Domain Memory**: Even without an explicit URL rule, when a browser uses the *Remember* strategy, LangFlow independently remembers your last input source per domain (`domain:<browser>:<host>`).
- **8 Built-in Supported Browsers**:
  - Safari
  - Google Chrome
  - Microsoft Edge
  - Arc
  - Brave
  - Vivaldi
  - Chromium
  - Opera
  - Includes a **one-click connectivity test** in Settings showing live permission status (`OK` / `Auth`).
- **Configurable Global Fallback**: For unconfigured apps, choose **Keep Current**, **Fixed Language**, or **Remember per App** (records the leaving language only after typing or a manual switch, preventing accidental memory).

---

### 2. Per-Document Language Memory & Smart Auto-Detection

<img src="docs/images/feature-document-detection.jpg" alt="Per-Document Language Memory and Smart Auto-Detection" width="100%" />

App-level rules aren't enough when you keep multiple documents open at once — **you can easily edit an English paper and a Chinese report in Word or Google Docs at the exact same time.**

LangFlow supports document-level intelligence for:

- **Microsoft Word** (per-document memory + content auto-detection)
- **Microsoft PowerPoint** (per-presentation memory + content auto-detection)
- **Google Docs & Google Slides** (per-document ID memory + content/title auto-detection)
- **Google Sheets** (per-spreadsheet ID memory)

#### How Smart Detection Works:
- **Multi-Script Analysis + Apple `NaturalLanguage`**: Combines precise Unicode script classification with `NLLanguageRecognizer` to accurately detect Chinese (Simplified/Traditional), Japanese (smartly distinguishing Kana/Kanji ratios from Chinese), Korean, Latin languages (English, French, Spanish, German, etc. analyzed per paragraph), Cyrillic, Arabic, Greek, Devanagari, Thai, and Hebrew.
- **Noise Filtering**: Automatically strips URLs and email addresses so embedded English links never skew a Chinese or multilingual document.
- **Bilingual Protection**: Configure your **Dominance Threshold** (55%–90%, default **70%**). When a single language dominates, LangFlow switches automatically; for **bilingual/mixed documents** or very short drafts, it keeps your current input method undisturbed.
- **Preferred Input Source Overrides**: Map any detected language code to your favorite input source (e.g., always prefer *Squirrel/Rime* or *Sogou* for `zh`).
- **Graceful Browser Fallback**: If a browser blocks Apple Events JavaScript, LangFlow automatically falls back to document title detection and shows a clear status tip.
- **One-Click Re-Detection**: Trigger **Re-detect Document Language** anytime right from the menu bar.

---

### 3. Dynamic Notch HUD & Flexible Visual Indicators

<img src="docs/images/feature-notch-hud.jpg" alt="Dynamic Notch HUD Animations" width="100%" />

#### Dynamic Notch HUD
Designed to feel native to the MacBook Pro notch — and smartly adaptive on external displays or non-notch Macs:

- **Display Modes**:
  - **On Switch**: Smoothly glides out beside the notch on each change, then fades away.
  - **Always (Persistent)**: Stays quietly visible for at-a-glance language awareness.
- **Positions**: `Left` / `Right` / `Both` wings.
- **Sizes**: `Compact` / `Standard`.
- **Glow Effects**: `Sweep` (bottom sweep glow) / `Border` (border flash) / `Both` / `None` (ultra-minimal).
- **Custom Language Colors**: Curated high-contrast defaults with full Hex customization per input source:
  - Chinese: `#FF9F0A` (Amber)
  - English: `#5AC8FA` (Sky Cyan)
  - Japanese: `#FF6B8A` (Coral Pink)
  - Korean: `#30D158` (Emerald Green)
  - Other layouts: `#BF5AF2` (Violet)
- **Live Preview**: Click options or colors in Settings to preview the exact animation on your notch instantly.

#### Peek Notch Shortcut
- Default shortcut **`⌃⌥L`** (fully customizable via key recorder) reveals your current input source beside the notch anytime you want to check without breaking focus.

#### Corner Floating Badge
- Pin a subtle badge to any corner: **Top-Right**, **Top-Left**, **Bottom-Right**, or **Bottom-Left**;
- Adjustable opacity (**40%–100%**);
- **Fully click-through** so it never intercepts mouse events.

#### Dual Menu Bar Styles & Quick Controls
- **Language Badge**: Concise 1–2 character badge auto-generated for any macOS input source (`EN` / `中` / `繁` / `あ` / `ア` / `Aあ` / `한` / `鼠`).
- **Minimal Icon**: Clean monochrome globe icon.
- **Quick Menu Bar Panel**: See the active app, site, or document status at a glance; set rules, re-detect document language, pause/resume auto-switching, or toggle Launch at Login.

---

### 4. Native Polish & Power-User Enhancements

- **Switch on First Keystroke**: Lightweight keystroke trigger switches your input source on the **very first key you press** after returning to an app — no mouse click required.
- **Enhanced CJK / Third-Party IME Mode**: Works around the notorious macOS quirk where programmatically switching to a Chinese/CJK IME still outputs Latin letters, using an ASCII flush & retry verification flow.
- **Hide System Cursor Bubble**: One-click toggle for macOS's native cursor language popover (`TSMLanguageIndicatorEnabled`). Includes an optional **Force Disable** (`redesigned_text_cursor` feature flag) and **Restore** button if macOS still renders a residual bubble.
- **Hide Native Menu Bar Indicator**: Suppresses macOS's built-in `TextInputMenu` icon and seamlessly switches to LangFlow's dynamic language badge.
- **Wake-from-Sleep Recovery**: Automatically re-registers distributed notifications and refreshes cached `TISInputSource` handles after waking your Mac.
- **Launch at Login**: Native `ServiceManagement` integration.
- **Bilingual UI**: Full native localization in **English** (`en`) and **Simplified Chinese** (`zh-Hans`).

---

## 🧠 Rule Resolution Priority

Whenever you focus an input field, switch windows, or type your first key, LangFlow evaluates rules in this strict order:

```mermaid
flowchart TD
    A["Trigger: Input Focus / First Keystroke / Window Switch"] --> B{"Paused?"}
    B -- "Yes" --> P["Keep Current (Paused)"]
    B -- "No" --> C{"Enabled Browser URL Rule Matches?"}
    C -- "Yes (Fixed / Ignore)" --> U1["Apply Most Specific URL Rule"]
    C -- "No / Remember" --> D{"Enabled App Rule Matches?"}
    D -- "Yes (Fixed / Ignore)" --> A1["Apply App Rule"]
    D -- "No / Remember" --> E{"Supported Document?<br/>(Word / PPT / Google Docs/Slides/Sheets)"}
    E -- "Yes" --> F{"Per-Doc Memory Enabled & Recorded?"}
    F -- "Yes" --> D1["Restore Document's Remembered Source"]
    F -- "No" --> G{"Auto-Detect Enabled & Dominant Lang ≥ Threshold?"}
    G -- "Yes" --> D2["Switch to Mapped Input Source"]
    G -- "No (Bilingual / Short Text)" --> D3["Keep Current (Undisturbed)"]
    E -- "No" --> H{"Browser + Remember Mode?"}
    H -- "Yes" --> M1["Restore Ephemeral Domain Memory"]
    H -- "No" --> FB["Apply Global Fallback (Keep / Fixed / Remember)"]
```

---

## 🖥️ Requirements & Permissions

### Requirements
- **OS**: macOS 14.0 (Sonoma) or later
- **Build**: Native Swift 6 (Apple Silicon arm64 & Intel compatible)

### Permissions (Strictly Local)

| Permission | Purpose | Required? |
| :--- | :--- | :--- |
| **Accessibility** | Detects text input focus, enables first-keystroke switching, and reads document window context | **Required** |
| **Automation** | Reads active browser tab URLs and Word / PowerPoint document text for auto-detection | Optional (when using URL/document features) |
| **Allow JavaScript from Apple Events** | Reads full text in Google Docs / Slides for higher-accuracy language detection | Optional (falls back to title detection) |

> 💡 **Tip**: Use the built-in connectivity test buttons in **Settings → Websites** and **Settings → General → Document Language** to verify permissions or jump straight to System Settings.

---

## 📦 Installation & Build

### Option 1: Download the DMG (Recommended)
1. Download `LangFlow_v1.0.0_arm64.dmg` from [GitHub Releases](https://github.com/feihanwen/LangFlow/releases/latest).
2. Open the `.dmg` and drag `LangFlow.app` into `/Applications`.
3. **First launch tip**: Since this build is locally ad-hoc signed (not yet Apple notarized), if Gatekeeper blocks the first launch, **right-click `LangFlow.app` → Open**, or run:
   ```bash
   xattr -cr /Applications/LangFlow.app
   ```
4. Launch LangFlow and grant **Accessibility** permission when prompted.
5. Access everything from the menu bar icon. For **Launch at Login**, make sure LangFlow runs from `/Applications`.

### Option 2: Build from Source

Requires **Xcode 16+** or **Command Line Tools** with Swift 6.0:

```bash
# Clone the repository
git clone https://github.com/feihanwen/LangFlow.git
cd LangFlow

# Run unit tests (LangFlowCoreTests)
swift test

# Build release binary and package dist/LangFlow.app (generates AppIcon.icns & ad-hoc signature)
chmod +x scripts/bundle.sh
./scripts/bundle.sh

# Launch the app
open dist/LangFlow.app
```

---

## ⚙️ Architecture

```text
LangFlow/
├── Package.swift                      # Swift 6.0 package manifest (macOS 14+)
├── scripts/
│   └── bundle.sh                      # Release build, icon generation & codesign script
├── Sources/
│   ├── LangFlowCore/                  # Pure core library (UI-free, unit-tested)
│   │   ├── Models.swift               # Config models, strategies, notch palette, shortcut formatter
│   │   ├── RuleResolver.swift         # Strict priority decision engine
│   │   ├── URLRuleMatcher.swift       # URL parsing, wildcard domains & specificity scoring
│   │   ├── DocumentContext.swift      # Word / PPT / Google Docs identity parsing
│   │   ├── DocumentLanguageAnalyzer.swift # Multi-script & NLLanguageRecognizer detection
│   │   ├── BadgeFormatter.swift       # Universal 1–2 char menu bar / HUD badge generator
│   │   ├── InputFocusCore.swift       # Focus tracking state machine
│   │   ├── RuleStore.swift            # Atomic JSON persistence (config.json / memory.json)
│   │   └── Resources/                 # en.lproj & zh-Hans.lproj localizations
│   └── LangFlow/                      # Native macOS app layer (AppKit + SwiftUI)
│       ├── SwitchCoordinator.swift    # Central switching orchestrator
│       ├── InputFocusMonitor.swift    # AX focus observer & first-keystroke coordination
│       ├── KeyboardTriggerTap.swift   # Lightweight keystroke & peek-shortcut tap
│       ├── InputSourceManager.swift   # Carbon TIS wrapper & CJK compatibility engine
│       ├── BrowserMonitor.swift       # Active tab URL reader for 8 browsers
│       ├── DocumentWindowMonitor.swift & DocumentContentExtractor.swift
│       ├── NotchHUDController.swift   # Notch geometry solver & glow animation HUD
│       ├── FloatingIndicatorController.swift # Click-through corner floating badge
│       ├── SystemCursorIndicatorManager.swift # System cursor bubble & menu bar icon toggles
│       ├── MenuBarController.swift    # Dual-style menu bar icon & quick context menu
│       └── SettingsView.swift         # SwiftUI Settings UI (Apps / Websites / Appearance / General)
└── Tests/
    └── LangFlowCoreTests/             # Core unit tests (rules, URL matcher, doc detection, etc.)
```

---

## 🔒 Privacy & Local Storage

LangFlow is **100% local-first** with **zero telemetry, zero cloud sync, and zero network requests**:

- Rules and preferences are stored locally at:
  `~/Library/Application Support/LangFlow/config.json`
- App, domain, and document memory entries are stored locally at:
  `~/Library/Application Support/LangFlow/memory.json`
- All document language detection runs strictly on-device via Unicode analysis and Apple's `NaturalLanguage` framework. **No document text or browsing history ever leaves your Mac.**
- Click **Settings → General → Config File** to reveal your configuration in Finder anytime.

---

## ❓ FAQ

**Q: Does LangFlow work on non-notch Macs or external monitors?**
Yes! LangFlow detects whether the active screen has a hardware notch and adapts its anchor geometry automatically. You can also enable the **Corner Floating Badge** or the **Language Badge** menu bar style.

**Q: Why is Google Docs only detecting by title instead of full text?**
Browsers disable Apple Events JavaScript execution by default. Enable *"Allow JavaScript from Apple Events"* in your browser's developer menu (e.g., Chrome: *View → Developer → Allow JavaScript from Apple Events*; Safari: *Settings → Developer → Allow JavaScript from Apple Events*) for full-text detection.

**Q: Why didn't "Deep Disable Cursor Bubble" take effect immediately?**
The standard *Hide System Cursor Bubble* toggle restarts `CursorUIViewService` and takes effect right away. *Force Disable* modifies the system UIKit feature flag (`redesigned_text_cursor`), which requires a Mac reboot to apply. You can click *Restore* anytime to revert it.

**Q: Why does "Launch at Login" fail?**
macOS `ServiceManagement` requires the app to be launched from `/Applications` (or explicitly approved under *System Settings → General → Login Items*).

---

<div align="center">

**LangFlow — Make every input method switch effortless.**

If LangFlow saves you time, consider giving it a ⭐ or sharing it with fellow macOS users!

</div>
