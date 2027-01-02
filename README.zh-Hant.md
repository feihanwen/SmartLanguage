<div align="center">

<img src="docs/images/hero-banner.jpg" alt="SmartLanguage" width="680" />

# SmartLanguage

**macOS 智慧輸入法自動切換工具**

依應用程式、網頁、文件內文自動切換輸入法，搭配動態瀏海提示。

純原生 Swift · **~10 MB 記憶體 · 0 閒置喚醒 · 0.1% CPU · 0% GPU** · 2.3 MB DMG · 100% 本機無遙測

[![macOS 14+](https://img.shields.io/badge/macOS-14.0%2B-000000?style=flat-square&logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Download DMG](https://img.shields.io/badge/Download-v1.3%20.dmg-148FF5?style=flat-square&logo=apple&logoColor=white)](https://github.com/feihanwen/SmartLanguage/releases/latest)
[![100% Local](https://img.shields.io/badge/Privacy-100%25%20Local-30D158?style=flat-square)](PRIVACY.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue?style=flat-square)](LICENSE)

[简体中文](README.md) · **繁體中文** · [English](README.en.md) · [日本語](README.ja.md) · [한국어](README.ko.md)

</div>

---

## 核心功能

### 1. 依應用程式 & 網頁自動切換
<p align="center"><img src="docs/images/feature-context-switching.jpg" alt="依應用程式與網頁切換" width="560" /></p>

- **應用程式規則**：為每個 App 設定「固定語言 / 記憶上次 / 忽略」；切回 App **首鍵打字即切換**，無需先點擊輸入框。
- **網頁規則**：支援**網域、萬用字元、前綴、包含、網域+路徑**精準匹配（如 `github.com → EN`、`docs.google.com/spreadsheets → EN`）。
- **8 大瀏覽器**：Safari、Chrome、Edge、Arc、Brave、Vivaldi、Chromium、Opera。未設定規則的網站也會依網域自動記憶。

### 2. 依文件內文智慧識別
<p align="center"><img src="docs/images/feature-document-detection.jpg" alt="依文件識別" width="560" /></p>

- 支援 **Word、PowerPoint、Google Docs / Slides / Sheets**，每份文件獨立記憶輸入法。
- 首次開啟自動識別內文主語言；**雙語混排文件**（未達閾值，預設 70%）保持目前輸入法不打擾。

### 3. 動態瀏海 HUD & 極簡指示
<p align="center"><img src="docs/images/feature-notch-hud.jpg" alt="動態瀏海 HUD" width="560" /></p>

- **瀏海切換動效**：全新 5 種風格（`對稱翼` / `靈動島` / `切換軌` / `光刃` / `玻璃島`），支援切換彈出/常駐、左/右/雙翼、多種光效與自訂語言配色。
- **快捷喚出**：預設 `⌃⌥L` 隨時檢視目前輸入法。
- **其他細節**：螢幕角落穿透懸浮徽章、隱藏系統游標氣泡、隱藏原生選單列圖示、CJK/第三方輸入法相容模式。

---

## 效能與工程特性

- **極致輕量**：v1.3 實測常駐實體記憶體 **`~10 MB`**（較前版降低 63%），**`0`** 閒置喚醒、**`0`** 常駐子行程，安裝包僅 **`2.3 MB` DMG**（`.app` **`3.3 MB`**）。
- **微秒級切換引擎**：核心熱路徑較舊版提速 **72×–863×**（規則解析 `0.65 µs`、URL 匹配 `0.85 µs`、單遍 UTF-8 文件語言分析 `12.2 µs` / ~1,500 字）；獨立執行緒運行 `CGEventTap`，按鍵回呼零 IPC。
- **Swift 6 並發安全與設定保護**：`0` 處 `nonisolated(unsafe)`，內建 106 項單元與屬性回歸測試（`./scripts/test.sh` · `./scripts/baseline.sh`）；遇到損毀的 JSON 設定時自動備份 `.bak` 避免靜默覆寫。

---

## 安裝

**方式一：一行指令安裝（推薦，零依賴、免右鍵攔截）**

```bash
curl -fsSL https://raw.githubusercontent.com/feihanwen/SmartLanguage/main/install.sh | bash
```

**方式二：Homebrew 安裝**

```bash
brew install --cask feihanwen/tap/smartlanguage
```

首次開啟若被系統攔截，執行 `xattr -cr /Applications/SmartLanguage.app`。升級 / 解除安裝：`brew upgrade --cask smartlanguage` · `brew uninstall --cask smartlanguage`

**方式三：手動下載**

1. 前往 [Releases](https://github.com/feihanwen/SmartLanguage/releases/latest) 下載 **`SmartLanguage_v1.3_arm64.dmg`**（macOS 14.0+，Apple Silicon）。
2. 開啟 `.dmg`，將 `SmartLanguage.app` 拖入「應用程式」。
3. 首次開啟若被攔截，**右鍵 `SmartLanguage.app` → 開啟**，或執行：
   ```bash
   xattr -cr /Applications/SmartLanguage.app
   ```

安裝後，在「系統設定 → 隱私權與安全性 → 輔助使用」中授予權限即可使用。

> **簽章與公證狀態**：目前預編譯安裝包為 **ad-hoc 簽章，尚未經過 Apple Notarization 公證**，首次開啟可能觸發 Gatekeeper 提示。也可從原始碼建置與測試：`./scripts/bundle.sh` · `./scripts/test.sh`（需 Swift 6 / Xcode 16+ 或 Command Line Tools）。

## 隱私與安全

100% 本機執行，無聯網、無遙測、不記錄按鍵內容。所有規則與記憶僅儲存在 `~/Library/Application Support/SmartLanguage/`。

- 完整隱私權政策：[PRIVACY.md](PRIVACY.md)（英文）
- 安全政策：[SECURITY.md](SECURITY.md)（英文）

## 授權條款

本專案採用 [MIT License](LICENSE) 授權。
