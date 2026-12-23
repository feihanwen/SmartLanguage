<div align="center">

<img src="docs/images/hero-banner.jpg" alt="LangFlow Hero Banner" width="100%" />

# LangFlow

**为 macOS 打造的智能输入法自动切换工具**

按应用 · 按网页域名/路径 · 按文档正文语言自动切换输入法，搭配灵动刘海 HUD 与极简指示徽章，让每一次切换都无感而精准。

[![macOS](https://img.shields.io/badge/macOS-14.0%2B-000000?style=flat-square&logo=apple&logoColor=white)](https://www.apple.com/macos/)
[![Swift](https://img.shields.io/badge/Swift-6.0-F05138?style=flat-square&logo=swift&logoColor=white)](https://swift.org/)
[![Version](https://img.shields.io/badge/Version-1.0.0-148FF5?style=flat-square)](#安装与构建)
[![Local & Private](https://img.shields.io/badge/Privacy-100%25%20Local-30D158?style=flat-square)](#隐私与本地存储)
[![Download DMG](https://img.shields.io/badge/Download-v1.0.0%20.dmg-24B8B8?style=flat-square&logo=apple&logoColor=white)](https://github.com/feihanwen/LangFlow/releases/latest)

**简体中文** · [English](README.en.md) · [🎬 20秒宣传短视频](docs/video/LangFlow_promo_20s.mp4) · [⬇️ 下载最新 DMG](https://github.com/feihanwen/LangFlow/releases/latest)

</div>

---

## ✨ 为什么选择 LangFlow？

在 macOS 上同时使用中文、英文、日文、韩文或多种输入法时，你是否经常遇到这些痛点？

- 切回终端或 VS Code 敲命令，结果打出一串中文拼音；
- 切回微信、飞书或知乎准备回消息，发现还在英文键盘；
- 打开一份英文 Word 论文和一份中文汇报 PPT，每次来回切换都要手动按 `Caps Lock` / `⌃Space`；
- 切到第三方中文输入法（如搜狗、鼠须管、微信输入法）时，偶尔“看似切成功、实则仍输出英文”；
- macOS 原生光标气泡碍眼，而系统菜单栏语言图标又不够直观。

**LangFlow** 用一套轻量、原生、100% 本地的 Swift 引擎彻底解决这些问题：**无需记忆任何快捷键，切到哪里，语言就自然流向哪里。**

---

## 🚀 核心功能一览

### 1. 多层级智能切换规则

<img src="docs/images/feature-context-switching.jpg" alt="按应用与网页智能切换输入法" width="100%" />

LangFlow 提供清晰、可预测的**三级规则策略**，同时覆盖**原生应用**与**浏览器标签页**：

| 策略类型 | 行为说明 | 典型场景 |
| :--- | :--- | :--- |
| **指定语言 (`Fixed`)** | 每次切入时自动切换到指定输入法 | 终端 / Xcode / GitHub 固定 `ABC`；微信 / 知乎固定 `简体拼音` |
| **记忆上次 (`Remember`)** | 自动记录你上次在该场景手动使用的输入法，下次返回无缝恢复 | 通用浏览器、备忘录、Notion |
| **忽略 (`Ignore`)** | 完全不干预，保持当前输入法不变 | 游戏、全屏视频、临时工具 |

- **应用级规则（App Rules）**：支持通过文件选择器添加任意 `.app`，或从当前「运行中」应用一键添加；也可在菜单栏直接为当前前台应用快速绑定规则。
- **网页域名与路径规则（URL Rules）**：
  - 支持三种匹配模式：
    - **域名（Domain）**：支持子域名与通配符（如 `github.com`、`*.github.com`），并支持 **域名 + 路径** 精细匹配（如 `docs.google.com/spreadsheets`），匹配权重高于普通域名。
    - **前缀（Prefix）**：按 URL 前缀匹配，自动忽略协议头差异。
    - **包含（Contains）**：灵活匹配 URL 中的任意关键字。
  - **自动按具体程度打分**：同时命中多条规则时，自动选择最具体的一条（`域名 + 路径` > `精确域名` > `父域名` > `前缀` > `包含`）。
  - **临时域名记忆**：即使未给某个网站创建显式规则，只要浏览器处于「记忆上次」策略，LangFlow 也会自动按域名（`domain:<browser>:<host>`）独立记忆你上次使用的输入法。
- **内置 8 大主流浏览器支持**：
  - Safari
  - Google Chrome
  - Microsoft Edge
  - Arc
  - Brave
  - Vivaldi
  - Chromium
  - Opera
  - 设置页提供**一键浏览器连通性测试**，实时显示授权状态（已连通 / 需授权）。
- **未配置应用的全局默认策略（Fallback Strategy）**：可自由选择「保持当前」、「固定语言」或「按应用记忆」（仅在打字或手动切换后记录离开语言，避免误记忆）。

---

### 2. 文档级独立记忆与正文语言智能识别

<img src="docs/images/feature-document-detection.jpg" alt="按文档独立记忆与正文语言智能识别" width="100%" />

打开多份文档同时办公时，只按“应用”切换远远不够——**同一款 Word / Google Docs 里，你完全可能同时编辑中文方案和英文论文**。

LangFlow 深度支持：

- **Microsoft Word**（独立文档记忆 + 正文自动识别）
- **Microsoft PowerPoint**（独立演示文稿记忆 + 正文自动识别）
- **Google Docs / Google Slides**（基于文档 ID 跨标签页记忆 + 正文/标题自动识别）
- **Google Sheets**（基于表格 ID 独立记忆）

#### 智能识别核心亮点：
- **多语言与多书写系统分析**：结合 Unicode 书写系统精确分类与 Apple 原生 `NaturalLanguage`（`NLLanguageRecognizer`），支持中文（简/繁）、日语（平/片假名与汉字比例智能区分）、韩语、拉丁语系（英文、法文、西班牙文、德文等按段落识别）、西里尔语、阿拉伯语、希腊语、天城文、泰语、希伯来语。
- **噪声自动过滤**：自动剔除 URL 链接和邮箱地址，避免英文链接拉偏中文文档的检测结果。
- **双语文档智能保护**：可自定义**主语言判定阈值**（55%–90%，默认 **70%**）。当文档主语言占比达到阈值时自动切换；若判定为**双语混排文档**或文本过少，则自动保持当前输入法不打扰你。
- **分语言首选输入法覆盖**：例如检测到中文时，可自定义优先切换为「搜狗拼音」或「鼠须管」而非系统默认拼音。
- **浏览器无感降级**：在 Chrome/Arc/Safari 等浏览器中，若未开启「允许来自 Apple 事件的 JavaScript」，会自动平滑降级为文档标题识别，并给出清晰提示。
- **随时重新检测**：可在菜单栏一键点击「重新检测此文档语言」。

---

### 3. 灵动刘海 HUD 与多形态状态指示

<img src="docs/images/feature-notch-hud.jpg" alt="灵动刘海 HUD 切换动效展示" width="100%" />

#### 灵动刘海 HUD（Notch HUD）
充分利用 MacBook Pro 顶部的刘海区域，提供如原生系统般克制而精致的视觉反馈（同时智能适配外接显示器与无刘海机型）：

- **两种显示模式**：
  - **切换弹出**：仅在输入法切换时优雅滑出并在片刻后收回。
  - **常驻**：始终在刘海两侧安静提示当前语言状态。
- **三种显示位置**：`左翼` / `右翼` / `双翼` 自由选择。
- **两种尺寸规格**：`紧凑` / `标准`。
- **四种光效风格**：`流光（Bottom Sweep）` / `描边（Border Flash）` / `组合（Both）` / `极简（None）`。
- **自定义语言配色**：内置高辨识度默认主题色，并支持为**每个输入源**自定义任意 Hex 颜色：
  - 中文：`#FF9F0A`（暖琥珀）
  - 英文：`#5AC8FA`（天空青）
  - 日文：`#FF6B8A`（珊瑚粉）
  - 韩文：`#30D158`（翠绿）
  - 其他键盘：`#BF5AF2`（极光紫）
- **实时预览**：设置面板内点击配色或选项即可在刘海处实时预览实机效果。

#### 快捷键唤出刘海（Peek Shortcut）
- 默认快捷键 **`⌃⌥L`**（可自由录制任意组合键），在任意时刻按下即可在刘海位置即时唤出当前输入法状态，盲打更安心。

#### 屏幕角落悬浮徽章（Floating Indicator）
- 可固定在屏幕 **右上 / 左上 / 右下 / 左下** 任意一角；
- 支持 **40%–100% 透明度调节**；
- **鼠标完全穿透**，不遮挡点击与滚动操作。

#### 菜单栏双样式 & 快捷控制
- **语言简写徽章**：自动识别全球各类输入法并生成 1–2 位超精简角标（如 `EN` / `中` / `繁` / `あ` / `ア` / `Aあ` / `한` / `鼠`）。
- **极简图标**：单色地球图标，融入极简菜单栏。
- **高效菜单栏操作**：一眼查看当前应用/网页/文档的识别与记忆状态，一键设置规则、重新检测文档语言、暂停/恢复自动切换、开关开机自启。

---

### 4. 系统体验优化与底层黑科技

- **首键打字自动切换（Switch on First Keystroke）**：通过轻量级键盘事件检测，切回应用后**无需先用鼠标点击输入框**，直接敲下第一个按键即可触发智能切换。
- **CJK / 第三方输入法兼容模式**：针对 macOS 经典的「程序切换中文输入法后仍输出英文字符」问题，内置中间态刷新（ASCII flush）与重试验证机制，确保切入中文/日文/韩文或第三方输入法时真正立即可打字。
- **隐藏系统光标气泡**：一键关闭 macOS 原生光标旁的语言指示气泡（`TSMLanguageIndicatorEnabled`）；针对新版 macOS 残留气泡，还提供可选的**深度禁用（`redesigned_text_cursor`）**与**一键恢复默认**。
- **隐藏系统菜单栏语言图标**：一键隐藏 macOS 原生 `TextInputMenu` 图标，自动无缝切换为 LangFlow 动态语言徽章，菜单栏更清爽。
- **系统休眠唤醒自恢复**：监听系统唤醒事件，自动重建分布式通知并刷新 `TISInputSource` 句柄与监测状态。
- **开机自启**：原生集成 `ServiceManagement` 框架，轻点即可随系统启动。
- **中英双语界面**：内置完整简体中文（`zh-Hans`）与英文（`en`）本地化资源。

---

## 🧠 规则决策优先级

当你在某个窗口聚焦输入框或按下第一个按键时，LangFlow 严格按照以下优先级完成毫秒级决策：

```mermaid
flowchart TD
    A["触发：聚焦输入框 / 首键打字 / 切换窗口"] --> B{"是否已暂停？"}
    B -- "是" --> P["保持当前（Paused）"]
    B -- "否" --> C{"命中启用的浏览器 URL 规则？"}
    C -- "是（Fixed / Ignore）" --> U1["执行 URL 规则（按具体度最高者）"]
    C -- "否 / Remember" --> D{"命中启用的应用规则？"}
    D -- "是（Fixed / Ignore）" --> A1["执行应用规则"]
    D -- "否 / Remember" --> E{"是受支持的文档？<br/>(Word / PPT / Google Docs/Slides/Sheets)"}
    E -- "是" --> F{"开启按文档记忆且有记录？"}
    F -- "是" --> D1["恢复该文档记忆的输入法"]
    F -- "否" --> G{"开启正文自动识别且主语言 ≥ 阈值？"}
    G -- "是" --> D2["切换至识别语言对应的输入法"]
    G -- "否（双语 / 文本过少）" --> D3["保持当前不打扰"]
    E -- "否" --> H{"浏览器 + 记忆上次？"}
    H -- "是" --> M1["恢复该域名的临时记忆输入法"]
    H -- "否" --> FB["执行全局默认策略（保持 / 固定 / 按应用记忆）"]
```

---

## 🖥️ 系统要求与权限说明

### 系统要求
- **操作系统**：macOS 14.0（Sonoma）及更高版本
- **架构**：原生 Swift 6 编译（支持 Apple Silicon arm64 与 Intel）

### 权限说明（均仅用于本地功能）

| 权限 | 用途 | 是否必需 |
| :--- | :--- | :--- |
| **辅助功能（Accessibility）** | 检测输入框焦点、实现首键打字自动切换、读取文档窗口上下文 | **必需** |
| **自动化（Automation）** | 读取受支持浏览器当前标签页 URL，以及 Word / PowerPoint 文档正文语言 | 按需（使用网页/文档功能时） |
| **允许来自 Apple 事件的 JavaScript** | 在浏览器中读取 Google Docs / Slides 正文全文以提升语言识别准确率 | 可选（不开启时自动降级为标题识别） |

> 💡 **提示**：在「设置 → 网页」和「设置 → 通用 → 文档语言」中，均可一键测试浏览器连通性并快速跳转到对应系统设置页面。

---

## 📦 安装与构建

### 方式一：直接下载 DMG 安装（推荐）
1. 前往 [GitHub Releases](https://github.com/feihanwen/LangFlow/releases/latest) 下载 `LangFlow_v1.0.0_arm64.dmg`。
2. 打开 `.dmg`，将 `LangFlow.app` 拖入「应用程序（Applications）」目录。
3. **首次打开提示**：由于目前为本地 ad-hoc 签名（暂未经过 Apple 公证），首次启动时如遇安全提示，可**右键 `LangFlow.app` → 点击「打开」**，或在终端执行：
   ```bash
   xattr -cr /Applications/LangFlow.app
   ```
4. 启动后根据引导在「系统设置 → 隐私与安全性 → 辅助功能」中授予权限。
5. 菜单栏出现 LangFlow 图标后即可开始使用；若需开机自启，请确保从「应用程序」目录启动。

### 方式二：从源码编译打包

确保已安装 **Xcode 16+** 或包含 Swift 6.0 的 **Command Line Tools**：

```bash
# 克隆仓库
git clone https://github.com/feihanwen/LangFlow.git
cd LangFlow

# 运行单元测试（LangFlowCoreTests）
swift test

# Release 编译并打包为 dist/LangFlow.app（自动生成 AppIcon.icns 与 ad-hoc 签名）
chmod +x scripts/bundle.sh
./scripts/bundle.sh

# 启动应用
open dist/LangFlow.app
```

---

## ⚙️ 项目架构

```text
LangFlow/
├── Package.swift                      # Swift 6.0 Package 配置（macOS 14+）
├── scripts/
│   └── bundle.sh                      # 自动化 Release 打包、图标生成与签名脚本
├── Sources/
│   ├── LangFlowCore/                  # 纯核心逻辑库（零 UI 依赖，完整单元测试覆盖）
│   │   ├── Models.swift               # 配置模型、策略枚举、配色表、快捷键格式化
│   │   ├── RuleResolver.swift         # 严格优先级决策引擎
│   │   ├── URLRuleMatcher.swift       # URL 解析、通配符域名与具体度打分引擎
│   │   ├── DocumentContext.swift      # Word / PPT / Google 文档身份解析
│   │   ├── DocumentLanguageAnalyzer.swift # 多语言正文检测与双语阈值判定
│   │   ├── BadgeFormatter.swift       # 全球输入法 1–2 字精简角标生成器
│   │   ├── InputFocusCore.swift       # 输入焦点状态机
│   │   ├── RuleStore.swift            # config.json / memory.json 原子持久化
│   │   └── Resources/                 # en.lproj & zh-Hans.lproj 本地化文案
│   └── LangFlow/                      # macOS 原生应用层（AppKit + SwiftUI）
│       ├── SwitchCoordinator.swift    # 切换调度中枢
│       ├── InputFocusMonitor.swift    # AX 焦点监听与首键触发协调
│       ├── KeyboardTriggerTap.swift   # 轻量级键盘事件触发与快捷键监听
│       ├── InputSourceManager.swift   # Carbon TIS 封装与 CJK 兼容切换引擎
│       ├── BrowserMonitor.swift       # 8 大浏览器标签页 URL 获取与连通测试
│       ├── DocumentWindowMonitor.swift & DocumentContentExtractor.swift
│       ├── NotchHUDController.swift   # 灵动刘海 HUD 几何计算与流光动画渲染
│       ├── FloatingIndicatorController.swift # 屏幕角落鼠标穿透悬浮徽章
│       ├── SystemCursorIndicatorManager.swift # 系统光标气泡与原生菜单栏图标管理
│       ├── MenuBarController.swift    # 菜单栏双样式与上下文快捷菜单
│       └── SettingsView.swift         # SwiftUI 设置界面（应用 / 网页 / 外观 / 通用）
└── Tests/
    └── LangFlowCoreTests/             # 核心规则、URL 匹配、文档语言识别等单元测试
```

---

## 🔒 隐私与本地存储

LangFlow 坚持 **100% 本地优先、零云端上传、零遥测追踪**：

- 所有规则与偏好设置均保存在：
  `~/Library/Application Support/LangFlow/config.json`
- 应用、域名与文档的记忆映射均保存在：
  `~/Library/Application Support/LangFlow/memory.json`
- 文档语言识别全部基于本地 Unicode 分析与系统内置 `NaturalLanguage` 框架完成，**绝不会将任何文档内容或浏览历史发送到网络**。
- 可在「设置 → 通用 → 配置文件」中一键在 Finder 中定位并备份。

---

## ❓ 常见问题（FAQ）

**Q：没有刘海的 Mac 或外接显示器能用吗？**
可以！LangFlow 会自动检测当前活动窗口所在屏幕是否具备硬件刘海，并提供自适应锚点显示；你也可以同时开启「屏幕角落悬浮徽章」或菜单栏「语言简写徽章」。

**Q：为什么 Google Docs 无法按正文全文识别，只按标题识别？**
这通常是因为浏览器默认禁用了 Apple 事件执行 JavaScript。你可以在浏览器菜单中开启「允许来自 Apple 事件的 JavaScript」以获得全文级高精度识别（例如 Chrome：`显示 → 开发者 → 允许来自 Apple 事件的 JavaScript`；Safari：`设置 → 开发者 → 允许来自 Apple 事件的 JavaScript`）。

**Q：修改了「深度禁用光标气泡」后没有立刻生效？**
普通「隐藏系统光标气泡」会重启 `CursorUIViewService` 并立即生效；而「深度禁用光标气泡」修改了系统级 UIKit Feature Flag（`redesigned_text_cursor`），需要重启一次 Mac 后完全应用。你随时可以点击「恢复默认」还原。

**Q：为什么「开机自启」开关提示失败？**
macOS 的 `ServiceManagement` 要求应用位于「应用程序（`/Applications`）」目录下运行，或在「系统设置 → 通用 → 登录项」中手动允许。

---

<div align="center">

**LangFlow — 让每一次输入法切换，都自然如呼吸。**

如果这个项目对你有帮助，欢迎点亮一个 Star ⭐ 或分享给身边使用 macOS 的朋友！

</div>
