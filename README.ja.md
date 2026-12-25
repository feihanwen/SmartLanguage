<div align="center">

<img src="docs/images/hero-banner.jpg" alt="SmartLanguage" width="680" />

# SmartLanguage

**macOS 向けスマート入力ソース自動切替ツール**

アプリ・Webサイト・書類の本文言語に応じて入力ソースを自動切替。ノッチ HUD 付き。

ネイティブ Swift · **メモリ約 23 MB · CPU 0.1% · GPU 0%** · 完全ローカル・テレメトリなし

[![macOS 14+](https://img.shields.io/badge/macOS-14.0%2B-000000?style=flat-square&logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Download DMG](https://img.shields.io/badge/Download-v1.2.1%20.dmg-148FF5?style=flat-square&logo=apple&logoColor=white)](https://github.com/feihanwen/SmartLanguage/releases/latest)
[![100% Local](https://img.shields.io/badge/Privacy-100%25%20Local-30D158?style=flat-square)](#プライバシー)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue?style=flat-square)](LICENSE)

[简体中文](README.md) · [繁體中文](README.zh-Hant.md) · [English](README.en.md) · **日本語** · [한국어](README.ko.md)

</div>

---

## 主な機能

### 1. アプリ & Webサイトごとの自動切り替え
<p align="center"><img src="docs/images/feature-context-switching.jpg" alt="アプリ・Webサイト切替" width="560" /></p>

- **アプリルール**：各アプリに「固定 / 記憶 / 無視」を設定。クリックせず**最初のキー入力で即切替**。
- **Webサイトルール**：**ドメイン・ワイルドカード・前方一致・部分一致・ドメイン+パス**で判定（例：`github.com → EN`、`docs.google.com/spreadsheets → EN`）。
- **8ブラウザ対応**：Safari・Chrome・Edge・Arc・Brave・Vivaldi・Chromium・Opera。未設定サイトもドメイン単位で記憶。

### 2. 書類の本文言語を自動検出
<p align="center"><img src="docs/images/feature-document-detection.jpg" alt="書類言語検出" width="560" /></p>

- **Word・PowerPoint・Google Docs / Slides / Sheets** を書類ごとに個別記憶。
- 初回オープン時に本文の主言語を自動検出。**多言語混在書類**（しきい値未満、既定 70%）は現状維持。

### 3. ダイナミックノッチ HUD & ミニマル表示
<p align="center"><img src="docs/images/feature-notch-hud.jpg" alt="ノッチ HUD" width="560" /></p>

- **ノッチアニメーション**：刷新された 5 つのスタイル（`ウイング` / `アイランド` / `モーフ` / `エッジ` / `グラス`）、切替時/常時表示、左/右/両側、エフェクト、言語別カスタムカラー。
- **クイック確認**：`⌃⌥L` でいつでも現在の入力ソースを表示。
- **その他**：画面隅の透過フローティングバッジ、システムカーソルバブル非表示、標準メニューバーアイコン非表示、CJK / サードパーティ IME 互換モード。

---

## インストール

**方法 1：ワンライナー（推奨・依存なし・Gatekeeper 回避）**

```bash
curl -fsSL https://raw.githubusercontent.com/feihanwen/SmartLanguage/main/install.sh | bash
```

**方法 2：Homebrew**

```bash
brew install --cask feihanwen/tap/smartlanguage
```

初回起動時にブロックされた場合は `xattr -cr /Applications/SmartLanguage.app` を実行してください。更新 / アンインストール：`brew upgrade --cask smartlanguage` · `brew uninstall --cask smartlanguage`

**方法 3：手動ダウンロード**

1. [Releases](https://github.com/feihanwen/SmartLanguage/releases/latest) から **`SmartLanguage_v1.2.1_arm64.dmg`** をダウンロード（macOS 14.0+、Apple Silicon）。
2. `.dmg` を開き、`SmartLanguage.app` を「アプリケーション」へドラッグ。
3. 初回起動時に警告が出る場合は、**右クリック → 開く**、または以下を実行：
   ```bash
   xattr -cr /Applications/SmartLanguage.app
   ```

インストール後、「システム設定 → プライバシーとセキュリティ → アクセシビリティ」を許可すれば利用開始できます。

> **ソースからビルド**：`./scripts/bundle.sh`（Xcode 16+ / Swift 6 が必要）

## プライバシー

100% ローカル動作。通信・テレメトリは一切ありません。設定は `~/Library/Application Support/SmartLanguage/` に保存されます。

## ライセンス

[MIT License](LICENSE) の下で公開されています。
