<div align="center">

<img src="docs/images/hero-banner.jpg" alt="SmartLanguage" width="680" />

# SmartLanguage

**macOS 智能输入法自动切换工具**

按应用、按网页、按文档正文自动切换输入法，搭配灵动刘海提示。

纯原生 Swift · **~10 MB 内存 · 0 空闲唤醒 · 0.1% CPU · 0% GPU** · 2.3 MB DMG · 100% 本地无遥测

[![macOS 14+](https://img.shields.io/badge/macOS-14.0%2B-000000?style=flat-square&logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Download DMG](https://img.shields.io/badge/Download-v1.3%20.dmg-148FF5?style=flat-square&logo=apple&logoColor=white)](https://github.com/feihanwen/SmartLanguage/releases/latest)
[![100% Local](https://img.shields.io/badge/Privacy-100%25%20Local-30D158?style=flat-square)](PRIVACY.md)
[![License: MIT](https://img.shields.io/badge/License-MIT-blue?style=flat-square)](LICENSE)

**简体中文** · [繁體中文](README.zh-Hant.md) · [English](README.en.md) · [日本語](README.ja.md) · [한국어](README.ko.md)

</div>

---

## 核心功能

### 1. 按应用 & 按网页自动切换
<p align="center"><img src="docs/images/feature-context-switching.jpg" alt="按应用与网页切换" width="560" /></p>

- **应用规则**：为每个 App 设置「固定语言 / 记忆上次 / 忽略」；切回应用**首键打字即切换**，不用先点击输入框。
- **网页规则**：支持按**域名、通配符、前缀、包含、域名+路径**精确匹配（如 `github.com → EN`、`zhihu.com → 中`、`docs.google.com/spreadsheets → EN`）。
- **8 大浏览器**：Safari、Chrome、Edge、Arc、Brave、Vivaldi、Chromium、Opera。未配规则的网站也会按域名自动记忆。

### 2. 按文档正文智能识别
<p align="center"><img src="docs/images/feature-document-detection.jpg" alt="按文档识别" width="560" /></p>

- 支持 **Word、PowerPoint、Google Docs / Slides / Sheets**，每份文档独立记忆输入法。
- 首次打开自动识别正文主语言；**双语混排文档**（未达阈值，默认 70%）保持当前输入法不打扰。

### 3. 灵动刘海 HUD & 极简指示
<p align="center"><img src="docs/images/feature-notch-hud.jpg" alt="灵动刘海 HUD" width="560" /></p>

- **刘海切换动效**：全新 5 种风格（`对称翼` / `灵动岛` / `切换轨` / `光刃` / `玻璃岛`），支持切换弹出/常驻、左/右/双翼、多种光效与自定义语言配色。
- **快捷唤出**：默认 `⌃⌥L` 随时查看当前输入法。
- **其他细节**：屏幕角落穿透悬浮徽章、隐藏系统光标语言气泡、隐藏原生菜单栏图标、CJK/第三方输入法兼容模式（防止切入中文后仍输出英文）。

---

## 性能与工程特性

- **极致轻量**：v1.3 实测常驻物理内存 **`~10 MB`**（较上一版降低 63%），**`0`** 空闲唤醒、**`0`** 常驻子进程，安装包仅 **`2.3 MB` DMG**（`.app` **`3.3 MB`**）。
- **微秒级切换引擎**：核心热路径较旧版提速 **72×–863×**（规则解析 `0.65 µs`、URL 匹配 `0.85 µs`、单遍 UTF-8 文档语言分析 `12.2 µs` / ~1,500 字）；独立线程运行 `CGEventTap`，按键回调零 IPC。
- **Swift 6 并发安全与配置保护**：`0` 处 `nonisolated(unsafe)`，内置 106 项单元与属性回归测试（`./scripts/test.sh` · `./scripts/baseline.sh`）；遇到损坏的 JSON 配置时自动备份 `.bak` 避免静默覆盖。

---

## 安装

**方式一：一行命令安装（推荐，零依赖、免右键拦截）**

```bash
curl -fsSL https://raw.githubusercontent.com/feihanwen/SmartLanguage/main/install.sh | bash
```

**方式二：Homebrew 安装**

```bash
brew install --cask feihanwen/tap/smartlanguage
```

首次打开若被系统拦截，执行 `xattr -cr /Applications/SmartLanguage.app`。升级 / 卸载：`brew upgrade --cask smartlanguage` · `brew uninstall --cask smartlanguage`

**方式三：手动下载**

1. 前往 [Releases](https://github.com/feihanwen/SmartLanguage/releases/latest) 下载 **`SmartLanguage_v1.3_arm64.dmg`**（macOS 14.0+，Apple Silicon）。
2. 打开 `.dmg`，将 `SmartLanguage.app` 拖入「应用程序」。
3. 首次打开若被拦截，**右键 `SmartLanguage.app` → 打开**，或执行：
   ```bash
   xattr -cr /Applications/SmartLanguage.app
   ```

安装后，在「系统设置 → 隐私与安全性 → 辅助功能」中授予权限即可使用。

> **签名与公证状态**：当前预编译安装包为 **ad-hoc 本地签名，尚未经过 Apple Notarization 公证**（暂无付费 Apple Developer ID 证书），首次打开可能触发 Gatekeeper 提示。你也可以直接审计源码并本地构建测试：`./scripts/bundle.sh` · `./scripts/test.sh`（需 Swift 6 / Xcode 16+ 或 Command Line Tools）。

## 隐私与安全

100% 本地运行，无联网、无遥测、不记录按键内容。所有规则和记忆仅保存在 `~/Library/Application Support/SmartLanguage/`。

- 完整隐私政策：[PRIVACY.md](PRIVACY.md)（英文）
- 安全策略与漏洞反馈：[SECURITY.md](SECURITY.md)（英文）

## 开源协议

本项目基于 [MIT License](LICENSE) 开源。
