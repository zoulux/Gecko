<div align="center">
  <img src="Resources/icon.svg" width="92" height="92" alt="Gecko Logo" />
  <h1>Gecko</h1>
  <p><strong>macOS 原生轻量截图、悬浮贴图、滚动长截图、实时录屏与双引擎 OCR / 翻译工具</strong></p>
  <p>
    交互体验与托盘菜单 1:1 对齐 <strong>Snipaste</strong>，融合 <strong>PixPin</strong> 滚动长截图与不跳页边录边画录屏能力<br/>
    纯原生 <code>Swift + AppKit + ScreenCaptureKit + Vision + Translation + AVFoundation</code> 构建（安装包仅 ~1.8 MB）
  </p>
  <p>
    <a href="README.md">English</a> · <strong>简体中文</strong>
  </p>
  <p>
    <a href="https://github.com/zoulux/Gecko/releases"><img src="https://img.shields.io/github/v/release/zoulux/Gecko?color=0A84FF&label=Release" alt="Latest Release" /></a>
    <a href="https://github.com/zoulux/Gecko/releases"><img src="https://img.shields.io/github/downloads/zoulux/Gecko/total?color=30D158&label=Downloads" alt="Total Downloads" /></a>
    <img src="https://img.shields.io/badge/Platform-macOS%2015%2B%20(Apple%20Silicon)-blue" alt="Platform" />
    <img src="https://img.shields.io/badge/Language-Swift%206-orange" alt="Swift" />
    <img src="https://img.shields.io/badge/Homebrew-Cask-FBB040" alt="Homebrew" />
    <img src="https://img.shields.io/badge/License-MITNC--1.0-green" alt="License" />
  </p>
</div>

---

## 安装方式

### 1. 使用 Homebrew 一键安装（推荐）

```bash
brew install --cask zoulux/gecko/gecko
```

安装完成后直接从「启动台」或 `/Applications/Gecko.app` 打开即可（Cask 已自动清理 macOS 隔离属性，无需手动放行）。

```bash
# 升级到最新版本
brew upgrade --cask gecko

# 卸载（加 --zap 可一并清理 ~/.gecko 配置目录）
brew uninstall --cask gecko
```

### 2. 下载预编译安装包

前往 [GitHub Releases](https://github.com/zoulux/Gecko/releases) 下载最新的 `Gecko-v*-macos-arm64.zip`，解压后双击运行 `Gecko.app`（从「下载」等目录首次启动时会自动移入 `/Applications/Gecko.app`）。

### 3. 从源码构建

环境要求：**macOS 15.0 (Sequoia)** 及以上（Apple Silicon `arm64`）、Xcode Command Line Tools（Swift 6+）。

```bash
git clone https://github.com/zoulux/Gecko.git
cd Gecko

# 运行全部 10 组自动化与暴力压力测试套件 (295 项断言)
make test

# 编译 Release 版并自动安装至 /Applications/Gecko.app
make app

# 编译并立即启动
make run
```

---

## 核心特性

### 1. 1:1 Snipaste 级瞬时截屏与像素取色
- **多屏瞬时定格 (`F1` / 可自定义如 `⌃⌘A`)**：并发截取多显示器 Retina 物理像素画面；鼠标悬停自动识别窗口与内部按钮等 UI 子控件（滚轮自由切换父子控件层级）。
- **`15×15` 物理像素放大镜**：按 `Shift` 实时切换 `RGB` / `HEX` 色值格式（支持大小写与隐藏 `#`），按 `C` 一键复制光标像素色值并退出，探测态支持方向键 `1px` 像素级微移指针。
- **历史回溯与快捷截屏**：截屏态按 `,` / `.` 循环回溯历史截屏选区与矢量标注；支持 `⌘F1` 截屏并自动复制、`⇧F1` 自定义上次选区截屏，以及选区 `1px` 方向键平移与 `⇧`/`⌘` + 方向键微调扩缩边线。

### 2. 矢量标注工具栏与路径级局部橡皮擦
- **全套标注图元**：矩形/椭圆（空心与实心）、折线/流线箭头、平滑画笔、半透明荧光记号笔、`CoreImage` 像素马赛克与高斯模糊（支持画笔涂抹与矩形框选）、原地文本输入、自增序号圆章。
- **Snipaste 同款路径级局部橡皮擦与独立工具笔触**：每个工具（矩形、椭圆、箭头、直线、画笔、记号笔、马赛克、橡皮擦等）**独立记忆各自的 `2px / 4px / 8px` 笔触宽度与样式配置**，互不干扰；橡皮擦基于独立透明图层（`CGContext.beginTransparencyLayer` + `.clear` 混合模式）实现，**仅精准擦除划过路径上的笔迹**；全程支持 `Tab` 切换配对子形状、滚轮或 `1/2` / `[/]` 调粗细、图元二次拖拽及 `⌘Z` / `⇧⌘Z` 撤销重做。

### 3. `F3` 顶层悬浮贴图
- **万物皆可贴**：截屏选区按 `F3` 原地无闪烁化为顶层贴图；复制图片、纯文本或颜色代码后按 `F3` 直接渲染为悬浮贴图卡片。
- **完整贴图手势与菜单**：指针中心滚轮无级缩放、`⌘ + 滚轮` 调透明度、`1 / 2` 顺逆时针旋转 90°、`3 / 4` 水平垂直翻转、灰度图/反色滤镜、双击关闭、`⇧ + 双击` 快速缩略图、**右键拖拽局部裁切缩略图**、`Space` 展开贴图二次标注栏、`⌥ + 左键拖拽` 直接拖出 PNG 文件至任意应用、5 个贴图分组切换 (`⌘F3`)、鼠标穿透以及退出自动备份恢复。

### 4. 不跳页内嵌滚动长截图 (`L`)
- 在截屏选区工具栏点击长截图图标或按 `L`，**主工具栏保持原地不动**，在下方直接展开长截图控制条并于选区右侧实时展示拼接预览。
- 支持 **纵向 (`↕`) 与横向 (`↔`)** 滚动拼接、按 `A` 键自动匀速代滚页面、自动识别并剔除固定顶底导航栏与右侧滚动条防重影、轻微回滚保护，以及 `J` / `K`（或预览滑块）首尾无损裁剪。

### 5. 不跳页内嵌视频与 GIF 录制 (`G`) —— 支持边录边画
- 点击工具栏录屏图标或按 `G`，在主工具栏正下方原地展开录屏控制栏（支持 `5 ~ 60 FPS`、开录倒计时、光标显示、鼠标点击波纹高亮、系统内部声音及麦克风录音）。
- **边录边批注**：录制进行中无需跳页，随时点击上方工具栏的矩形、箭头、画笔、记号笔、文字或橡皮擦即可在录制画面上实时画图讲解并同步编码进视频；再次取消工具即恢复穿透操作底层窗口。
- **回放裁剪与双格式导出**：录制结束自动打开预览窗，支持时间轴首尾裁剪，一键导出硬件编码 **MP4 (H.264)** 或高画质 **GIF 动图**（支持 `10/15/24 FPS` 抽帧、`100%/75%/50%` 缩放及底部播放进度条叠加）。

### 6. 双引擎 OCR 文字与二维码识别 (`⌘O`) 及双引擎自动翻译
- **右侧停靠暗色浮窗（识文 + 扫码合一）**：点击 `OCR`（或贴图按 `⌘O`）时截图选框不消失，识别浮窗自动停靠在选区右侧；**自动优先检测选区内的一个或多个二维码 / 条形码**（兼容无白边紧裁与暗色反色二维码）并在顶部卡片展示，支持一键**复制内容**、网址一键**打开链接**、Wi-Fi 码一键**复制密码**，下方同时保留完整文本编辑、合并软换行与一键转贴图。
- **双引擎 OCR**：
  - **系统原生 Vision（默认）**：内置预编译 [vision_ocr.swift](scripts/vision_ocr.swift) 助手，100% 离线毫秒级识别中英混排排版，亦支持挂载自定义 `.swift` 脚本。
  - **OpenAI 兼容多模态大模型**：支持任意 `/v1/chat/completions` 视觉模型接口（OpenAI、千帆、DeepSeek/Qwen-VL、本地 Ollama / LM Studio 等）；内置 **SSE 实时流式输出**、思维链冗余推理自动抑制及本地地址免代理/免 API Key 直连。
- **双引擎自动语言翻译**：
  - 默认 **「自动检测」** 原文语种并翻译为当前应用显示语言（中 ⇄ 英自动互补）。
  - 优先调用 macOS 15+ 原生 **`TranslationSession`** 本地离线神经网络翻译（若本地未安装对应离线语言包会直接提示并支持一键唤起系统下载安装），也可随时切换为 OpenAI 兼容大模型流式翻译。

### 7. 按需权限设计与模块化定制
- **零权限可用基础截图**：未开启系统「录屏」权限时，普通选区截图、矢量标注、悬浮贴图与 OCR 仍可无缝使用；仅在需要全屏瞬时定格放大镜、滚动长截图或视频录制时才按需请求权限。「首选项 → 关于」面板实时轮询展示全部 4 项权限（录屏、辅助功能、麦克风、系统通知）状态并支持一键跳转开启。
- **功能模块可自由开关**：长截图、视频录制、OCR 均可在「首选项」中独立开启或关闭，关闭后对应按钮与快捷键自动隐藏，回归极简纯净截图体验。
- **带完整中文注释的 YAML 配置 + 双语界面**：全部 124 项设置持久化在 `~/.gecko/config.yaml`，每个字段与枚举可选值均附带详细 `#` 注释；应用界面支持 **简体中文 / English** 实时切换。

---

## 快捷键速查表

### 全局快捷键（均可在「首选项 → 控制」自定义）

| 默认快捷键 | 功能说明 |
| :--- | :--- |
| `F1`（可改为 `⌃⌘A` 等） | 启动截屏 |
| `⌘F1` | 截屏并自动复制到剪贴板 |
| `⇧F1` | 使用上一次选区快速截屏 |
| `F3` | 将剪贴板图像/文本/色值贴到屏幕；截屏态下直接将当前选区转为贴图 |
| `⇧F3` | 隐藏 / 显示所有屏幕贴图 |
| `⌘F3` | 切换到下一贴图分组（共 5 组） |

### 截屏态与贴图态常用操作

| 快捷键 / 手势 | 作用范围 | 功能说明 |
| :--- | :--- | :--- |
| `Tab` | 标注态 / 探测态 | 标注态快速切换 `矩形 ⇄ 椭圆`、`箭头 ⇄ 直线`、`马赛克 ⇄ 模糊`；探测态切换 `窗口检测 ⇄ 子元素检测` |
| `滚轮` 或 `1 / 2` 或 `[ / ]` | 标注编辑态 | 减小 / 增大当前工具的独立笔触粗细或字号（各标注工具笔触宽度独立记忆） |
| `Space`（空格） | 截屏态 / 贴图态 | 显示 / 隐藏标注工具栏 |
| `Shift` / `C` | 截屏态 | 切换放大镜 `RGB` / `HEX` 格式 / 复制光标处像素色值并退出 |
| `R` / `,` / `.` | 截屏态 | `R` 恢复上一次截屏选区；`,` / `.` 向前 / 向后回溯历史截屏与标注记录 |
| `WASD` / `↑ ↓ ← →` | 截屏态 | 探测态 `1px` 微移光标；选区态方向键 `1px` 平移选区（配 `⇧` 收缩 / `⌘` 扩展边缘） |
| `⌘T` / `F3` | 截屏态 | 将当前截屏选区及标注原地贴到屏幕上成为贴图 |
| `L` | 截屏态 | 展开 / 收起滚动长截图栏（长截图态下 `A` 自动滚屏，`J` / `K` 首尾裁剪） |
| `G` | 截屏态 | 展开 / 收起实时视频与 GIF 录制栏（录制中仍可选画笔工具实时标注） |
| `⌘O` | 截屏态 / 贴图态 | 对当前截屏选区或当前贴图执行 OCR 文字识别（结果窗内可一键翻译） |
| `⌘S` / `⇧⌘S` | 截屏态 / 贴图态 | 手动另存为图片 / 免弹窗直接快捷保存 |
| `滚轮` / `⌘ + 滚轮` | 贴图态 | 以鼠标指针为中心无级缩放贴图 / 调节贴图不透明度 |
| `1` / `2` / `3` / `4` / `5` / `6` | 贴图态 | `1` 顺时针 90° / `2` 逆时针 90° / `3` 水平翻转 / `4` 垂直翻转 / `5` 灰度图 / `6` 反色 |
| `⇧ + 左键双击` / `右键拖拽` | 贴图态 | 切换快速缩略图 / 框选局部区域进入裁切缩略图 |
| `⌥ + 左键拖拽` | 贴图态 | 将贴图作为 PNG 文件直接拖拽到 Finder、微信、浏览器等任意应用 |
| `Esc` / `⇧Esc` | 贴图态 | 关闭贴图（可在托盘恢复）/ 永久销毁贴图 |

> 各标注工具（矩形、椭圆、折线、箭头、画笔、记号笔、马赛克、文本、序号、橡皮擦）默认对齐原版 Snipaste 不抢占单键，也可在「首选项 → 控制 → 应用内快捷键」中按需自定义专属切换键。

---

## 配置文件与本地大模型示例

Gecko 默认将配置保存在 `~/.gecko/config.yaml`（运行日志位于 `~/.gecko/gecko.log`）。除了在「首选项 (`⌘,`)」图形界面修改外，也可以直接编辑 YAML 文件，例如接入本地 **Ollama** 多模态模型进行离线大模型 OCR 与翻译：

```yaml
# 默认 OCR 引擎: "vision" (系统原生极速离线) 或 "llm" (OpenAI 兼容多模态大模型)
ocrPrimaryEngine: "llm"
ocrLLMBaseURL: "http://localhost:11434/v1"
ocrLLMAPIKey: ""           # localhost / 局域网地址可留空，自动免代理直连
ocrLLMModel: "gemma4:12b"  # 或 qwen2.5vl / minicpm-v / gpt-4o-mini 等

# 默认翻译引擎: "apple" (系统离线 TranslationSession) 或 "llm"
translationPrimaryEngine: "apple"
translationDefaultDirection: "auto" # 自动检测原文语种并译为当前界面语言
```

---

## 目录结构

```text
Gecko/
├── Casks/gecko.rb             # Homebrew Cask 安装配方
├── Package.swift              # Swift Package Manager 清单 (macOS 15+)
├── Makefile                   # 一键测试 (make test)、打包安装 (make app) 与运行 (make run)
├── Resources/                 # 应用图标 (icon.svg / AppIcon.icns) 与 Info.plist
├── scripts/
│   ├── vision_ocr.swift       # 可独立运行的 macOS Vision OCR 脚本引擎
│   ├── bundle-app.sh          # Release 编译、打包与 ad-hoc 签名脚本
│   └── run-tests.sh           # 自动化测试构建与执行脚本
├── Sources/
│   ├── GeckoApp/              # 应用入口 (main.swift)
│   └── GeckoCore/             # 核心模块 (App / Capture / Snip / Annotation / Pin / LongShot / Recording / OCR / Preferences)
└── Tests/
    └── StandaloneTestMain.swift # 覆盖 10 大模块的 295 项自动化与压力测试断言
```

## 许可协议

本项目采用 [MITNC-1.0 (MIT + NO CLAUDE License 1.0)](LICENSE) 协议发布。

**发布社区** · [LINUX DO](https://linux.do/)
