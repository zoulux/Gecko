# Gecko — Snipaste 1:1 交互对齐规范与 macOS 原生技术架构方案

> **项目定位**：macOS 原生轻量高性能截图与贴图工具（Swift 6.3 + AppKit + ScreenCaptureKit），交互逻辑、键鼠手感与核心视觉反馈严格与 **Snipaste** 保持一致。

---

## 一、核心交互对齐清单（Snipaste 1:1 规格）

### 1. 全局常驻与系统热键
| 场景 / 触发方式 | 行为规范（对齐 Snipaste） |
| :--- | :--- |
| **运行形态** | 菜单栏常驻应用（`LSUIElement`，不占用 Dock 栏与 `⌘Tab` 焦点），内存常驻极低 |
| **`F1`（全局截图）** | 瞬时冻结所有连接显示器当前画面，进入截图覆盖态（Snip Overlay） |
| **`F3`（截图态下按 F3）** | 将当前选区（连同已绘制的所有标注）**无缝转化为顶层悬浮贴图窗**，同时退出截图态 |
| **`F3`（非截图态下按 F3）** | 读取系统剪贴板并生成贴图窗：<br>1. **图像数据**：按 Retina 逻辑点尺寸原大贴出；<br>2. **颜色文本**（如 `#F58025` / `rgb(...)`）：生成带色值标签的色卡贴图；<br>3. **普通/富文本**：渲染为排版清晰的文本卡片贴图 |
| **`Shift + F3`（全局）** | 一键**隐藏 / 显示**当前所有悬浮贴图窗 |
| **菜单栏图标菜单** | `截图 (F1)`、`剪贴板贴图 (F3)`、`隐藏/显示所有贴图 (⇧F3)`、`恢复鼠标穿透贴图`、`销毁所有贴图`、`偏好设置...`、`退出 Gecko` |

---

### 2. `F1` 截图态：状态流转与选区操控

截图态分为三个平滑衔接的阶段：**自动窗口/元素探测 (`detecting`)** → **自由拖拽框选 (`selecting`)** → **选区就绪与标注 (`selected` / `annotating`)**。

#### 2.1 自动窗口与 UI 控件识别（`detecting` 阶段）
- **瞬时画面定格**：按下 `F1` 瞬间并发截取所有显示器的物理像素快照并铺满顶层无边框覆盖窗，视频、悬停菜单、动态光标下内容全部定格。
- **窗口与子元素智能吸附**：
  - 鼠标移动（未按下）时，优先通过 macOS Accessibility (`AXUIElement`) 探测光标下的 UI 控件（按钮、输入框、侧边栏、卡片），若未开启辅助功能权限则自动无缝回退至 `CGWindowListCopyWindowInfo` 按 Z 轴顺序命中顶层可见窗口。
  - **滚轮切换层级**：在自动识别态下滑动鼠标滚轮，可在「当前子控件 ↔ 父级容器 ↔ 所属整窗 ↔ 当前全屏」之间逐级收缩或扩展高亮选区。
- **锁定或自由框选**：
  - **左键单击**：直接锁定当前高亮的窗口/控件为选区，弹出标注工具栏；
  - **左键按住拖拽**：忽略自动识别框，以按下点为起点自由拉出矩形选区（按住 `Shift` 锁定 1:1 正方形）；
  - **方向键 `↑` `↓` `←` `→`**：将鼠标光标按 **1 物理像素**微移，便于像素级精确定位与取色；
  - **右键单击 / `Esc`**：直接退出截图。

#### 2.2 选区微调与分层退出（`selected` 阶段）
- **鼠标调整**：
  - 选区四边与四角提供 **8 个拖拽控制柄**（光标自动切换对应方向拉伸箭头）；
  - 在选区内部拖拽（未激活标注工具时）：整体平移选区；
  - 在选区外部空白处按下拖拽：重新拉出新选区。
- **键盘像素级微调（完全对齐 Snipaste）**：
  - `↑` `↓` `←` `→`：选区整体向对应方向平移 **1px**；
  - `Shift + 方向键`：选区对应边缘向内**收缩 1px**；
  - `⌘ / Ctrl + 方向键`：选区对应边缘向外**扩展 1px**；
  - `⌘A` / `Ctrl+A`：选区扩展至当前显示器全屏。
- **右键分层回退（防误触丢图设计）**：
  1. 若正在输入文字：点击外部或按 `Esc` 结束文字编辑；
  2. 若当前选中了某个标注工具：按**右键**仅取消当前标注工具，退回纯选区调整态；
  3. 若处于纯选区调整态：按**右键**清除当前选区，退回 `detecting` 重新探测/框选态；
  4. 在 `detecting` 态再次按**右键**，或在任意时刻按 **`Esc`**：退出本次截图。
- **快捷导出动作**：
  - **双击选区内部** / **`Enter`** / **`⌘C`** / **`Ctrl+C`**：合成高清图像复制到剪贴板并退出截图；
  - **`⌘S`** / **`Ctrl+S`**：弹出保存面板（支持一键快速保存到指定目录，自动按 `Gecko_YYYY-MM-DD_HH-mm-ss.png` 命名）；
  - **`⌘O`** / **`Ctrl+O`** / 工具栏 **`文 (OCR)`**：对当前选区执行文字识别（OCR），弹出识别结果面板并支持自动复制；
  - **`F3`**：直接钉在屏幕原位置成为悬浮贴图窗！

---

### 3. 像素放大镜与取色器（Magnifier & Color Picker）
- **触发时机**：在 `detecting`、`selecting` 以及拖动选区边缘控制柄时实时跟随光标斜下方（靠近屏幕四边时自动智能翻转象限，绝不超出屏幕或遮挡准星）。
- **展示规格**：
  - **15×15 奇数物理像素网格**（直接采样原始 `CGImage` 物理像素，关闭插值模糊，像素边界清晰锐利），中心像素绘制高对比十字准星；
  - 底部信息面板显示：当前坐标 `(X, Y)` / 选区尺寸 `W × H`、实时颜色预览色块、色值字符串及快捷键提示。
- **取色快捷键**：
  - **`Shift`**：在 **`HEX` (`#F58025`)** 与 **`RGB` (`245, 128, 37`)** 色值格式间循环切换；
  - **`C`**：**一键复制当前中心像素色值到剪贴板**，轻提示反馈并自动退出截图。

---

### 4. 标注编辑工具栏与二级样式栏（Annotation System）

悬浮于选区右下角外侧（空间不足时自动翻转至选区上方或内侧底部）。

#### 4.1 九大核心标注工具
1. **矩形 (`Rectangle`)**：支持空心线框 / 实心填充切换；按住 `Shift` 锁定正方形。
2. **椭圆 (`Ellipse`)**：支持空心线框 / 实心填充切换；按住 `Shift` 锁定正圆。
3. **折线 / 直线 (`Line`)**：按住 `Shift` 自动吸附 0° / 45° / 90° 角度。
4. **箭头 (`Arrow`)**：Snipaste 经典流线型锥形箭头（箭杆由细渐宽衔接箭翼）。
5. **画笔 (`Pencil`)**：自由手绘路径，内置 Catmull-Rom / 二次贝塞尔曲线平滑，消除锯齿抖动。
6. **记号笔 / 荧光笔 (`Marker`)**：半透明高亮笔触（混合模式保留底层文字清晰度），按住 `Shift` 锁定水平/垂直直线涂抹。
7. **马赛克 / 高斯模糊 (`Mosaic / Blur`)**：二级栏可切换「像素方格马赛克 (`CIPixellate`)」与「平滑高斯模糊 (`CIGaussianBlur`)」，支持矩形框选打码与画笔涂抹打码两种子模式，仅作用于底层截图。
8. **文字 (`Text`)**：点击选区原地生成无边框自适应输入框，支持多行输入、字号调节、颜色切换、可选半透明底衬/描边增强可读性，完成后仍可点击二次编辑与拖拽移动。
9. **序号标号 (`Counter`)**：每次点击自动生成递增数字圆标 `1`、`2`、`3`...（支持拖拽拉出指向尖角）。

#### 4.2 样式交互与历史编辑
- **二级样式栏 (`Style Sub-bar`)**：激活任意标注工具后紧贴工具栏展开，包含**线宽/笔刷尺寸/粒度档位**、**工具专属模式开关**（空心/实心、马赛克/模糊）以及**高频预设调色板 + 系统取色器**。
- **滚轮动态调粗细**：激活画笔/几何图形/文字/马赛克时，**滑动鼠标滚轮直接实时增减笔触粗细或文字字号**，光标同步预览笔刷直径圆环。
- **矢量标注二次编辑**：已绘制的矩形、椭圆、直线、箭头、文字、序号均支持鼠标悬停命中选中，拖拽平移或拖动控制点调整形状，按 `Delete` / `Backspace` 删除。
- **完整撤销/重做栈**：`⌘Z` (`Ctrl+Z`) 撤销、`⇧⌘Z` (`Ctrl+Y`) 重做，覆盖新增、移动、变形、改色与删除全操作。

---

### 5. `F3` 悬浮贴图窗（Floating Pin Window）

每张贴图均为独立的 `.nonActivatingPanel` 无边框顶层悬浮面板（支持跨所有桌面 Spaces 及全屏应用上方置顶展示，配有细腻阴影与激活态微光描边）。

| 贴图操作 | 触发方式 | 行为说明 |
| :--- | :--- | :--- |
| **移动位置** | 左键拖拽 / 方向键 `↑↓←→` | 自由跨屏拖拽；激活态方向键按 `1px` 微移（`Shift + 方向键` 按 `10px` 移动） |
| **无级缩放** | 鼠标滚轮 / 触控板捏合 / `+` `-` | **以当前鼠标光标所在点为锚点**平滑缩放（`10% ~ 1000%`），左上角浮现缩放比例 HUD（如 `150%`） |
| **透明度调节** | `⌘ + 滚轮` 或 `Ctrl + 滚轮` | 步进调节贴图不透明度（`10% ~ 100%`），浮现透明度 HUD，便于半透明叠图做 UI 像素走查 |
| **旋转与翻转** | 数字键 `1` / `2` / `3` / `4` | `1` 逆时针旋转 90°、`2` 顺时针旋转 90°、`3` 水平镜像翻转、`4` 垂直镜像翻转 |
| **缩略图折叠** | 双击贴图左键（可在设置改为关闭） | 在「正常尺寸」与「`50×50` 紧凑缩略方块」间一键折叠/展开 |
| **贴图上二次标注** | 激活贴图后按 `Space`（空格） | 在贴图窗下方直接展开标注工具栏，支持在贴图上继续圈画、撤销重做 |
| **鼠标穿透** | 右键菜单 → `鼠标穿透` | 开启后贴图忽略一切鼠键点击（可半透明盖在编辑器/浏览器上直接穿透操作底层应用），通过菜单栏一键恢复 |
| **复制 / 另存** | `⌘C` (`Ctrl+C`) / `⌘S` (`Ctrl+S`) | 复制当前贴图（含标注）到剪贴板，或另存为 PNG 文件 |
| **贴图文字识别 (OCR)** | `⌘O` (`Ctrl+O`) / 右键菜单 → `文字识别 (OCR)` | 直接对当前悬浮贴图执行 OCR 提取文字 |
| **关闭 / 销毁** | `Esc` / `⌘W` / 右键菜单关闭 | 关闭并释放当前贴图窗 |

---

### 6. 双引擎文字识别（OCR：Apple Vision + OpenAI 兼容大模型）

- **触发入口**：
  1. `F1` 截图工具栏点击 **`文 (OCR)`** 按钮或按 **`⌘O` / `Ctrl+O`**；
  2. `F3` 悬浮贴图窗上按 **`⌘O` / `Ctrl+O`** 或右键菜单点击 **`文字识别 (OCR)`**；
  3. 全局快捷键 / 菜单栏 **`截图并 OCR`**（框选松手后直接触发识别）。
- **双引擎路由架构（偏好设置 → OCR 可配）**：
  1. **系统 Vision 引擎（默认优先）**：
     - 提供独立可执行的 Swift 脚本 `scripts/vision_ocr.swift`（调用 macOS 原生 `Vision` 框架 `VNRecognizeTextRequest`，`.accurate` 精度，默认支持 `zh-Hans` / `zh-Hant` / `en-US` 多语种混排与语言纠错，按视觉行坐标智能聚类还原段落换行），同时内置原生高速直调与自定义 Swift 脚本路径挂接能力。
  2. **OpenAI 兼容大模型接口（Vision LLM）**：
     - 标准 OpenAI `/v1/chat/completions` 多模态协议（`image_url` Base64 PNG + 自定义 Prompt）；
     - 偏好设置开放完整配置口子：**`Base URL`**（兼容 OpenAI / 千帆 / Qwen-VL / DeepSeek / Ollama / vLLM 等任意端点）、**`API Key`**、**`Model`** 模型名称、**`自定义提示词 (Prompt)`** 及连通性测试；
     - 支持在偏好设置切换默认主引擎（`优先系统 Vision` 或 `使用 OpenAI 兼容大模型`），且在 OCR 结果面板中支持一键点击 **「✨ 用 LLM 大模型重新识别」** 对比或提取复杂表格/公式。
- **OCR 结果悬浮面板 (`OCRResultWindow`)**：
  - 展示可编辑、可自由选词复制的识别文本，支持一键「合并多余换行」、「复制全文」、「将文字转为 F3 贴图」以及引擎切换重识；支持配置「识别完成后自动写入系统剪贴板」。

---

## 二、macOS 原生技术架构方案

### 1. 技术选型与环境适配
- **语言与构建**：Swift 6.3 + Swift Package Manager (`Package.swift`) + 自动化 `.app` Bundle 组装与本地重签名脚本 (`Makefile` / `scripts/bundle-app.sh`)，直接适配当前机器 CommandLineTools 环境，无需依赖庞大第三方库。
- **核心系统框架**：
  - **`ScreenCaptureKit`** (`SCShareableContent` + `SCScreenshotManager.captureImage`)：macOS 15+ 现代原生截屏管线（替代已在 macOS 15 SDK 中废弃移除的 `CGDisplayCreateImage`），支持多显示器独立 `backingScaleFactor` 物理像素高帧精度采集。
  - **`AppKit` (`NSWindow` / `NSPanel` / `NSView` / `CoreGraphics`)**：毫秒级全屏遮罩渲染、多屏坐标映射、非抢焦点顶层贴图面板 (`NSPanel` + `.canJoinAllSpaces` + `.fullScreenAuxiliary`)。
  - **`CoreImage` (`CIPixellate` / `CIGaussianBlur`)**：GPU 加速的实时局部马赛克与高斯模糊渲染。
  - **`ApplicationServices` (`AXUIElement`) + `CoreGraphics` (`CGWindowListCopyWindowInfo`)**：双层智能窗口与 UI 控件树几何检测。
  - **`Carbon.HIToolbox` (`RegisterEventHotKey`)**：系统级全局热键（无需输入监控权限即可稳定响应 `F1` / `F3` / `⇧F3`）。
  - **`SwiftUI`**：仅用于构建现代简洁的「偏好设置」与「权限引导」窗口。

### 2. 核心数据流与多屏 Retina 坐标体系

```mermaid
flowchart LR
    HK["全局热键 F1\n(Carbon HotKey)"] --> SNAP["多屏并发采样\n(ScreenCaptureKit)"]
    HK --> WDET["窗口与控件快照\n(CGWindowList + AX)"]
    SNAP --> SESSION["SnipSessionController\n(跨屏统一状态机)"]
    WDET --> SESSION
    SESSION --> OVERLAY["每屏独立 SnipOverlayWindow\n(冻结底图 + 遮罩 + 15x15放大镜)"]
    OVERLAY --> ANNO["AnnotationEngine\n(9大工具 + CoreImage滤镜 + Undo栈)"]
    ANNO -->|"双击 / ⌘C"| CLIP["NSPasteboard\n高清图像写入"]
    ANNO -->|"⌘S"| FILE["PNG 文件导出"]
    ANNO -->|"F3"| PIN["PinManager & PinPanel\n(顶层跨Space悬浮贴图)"]
    HKF3["全局热键 F3"] -->|"读取剪贴板\n(图像/文本/色值)"| PIN
```

**多屏与 Retina 精度保障策略**：
1. **逻辑坐标与物理像素分离**：AppKit 交互事件与窗口布局统一采用 macOS 全局屏幕逻辑点坐标 (`NSPoint` / `NSRect`)；但在像素放大镜取色、马赛克滤镜及最终图像裁剪合成时，严格按对应显示器的 `backingScaleFactor`（如 `2.0x`）映射到底层 `CGImage` 物理像素，确保导出的截图与 `F3` 贴图在 Retina 屏幕上 **100% 点对点锐利无模糊**。
2. **O(1) 像素取色缓存**：每次 `F1` 截取 `CGImage` 后，预先映射只读像素字节视图 (`CFData`)，鼠标移动时放大镜直接按坐标索引读取 `15×15` 邻域 RGB 值，零重复截图开销、零卡顿。
3. **贴图原地无缝衔接**：截图态下按 `F3` 时，`PinPanel` 直接以当前选区在全局屏幕上的精确 `NSRect` 原地创建并显示，同时销毁截图遮罩——视觉上选区直接“浮起来”变成贴图，毫无闪烁跳动。

### 3. 代码目录结构规划

```text
Gecko/
├── Package.swift                      # Swift 6.3 工程配置
├── Makefile                           # 一键编译、打包 Gecko.app、签名与运行
├── Resources/
│   └── Info.plist                     # LSUIElement、屏幕录制与辅助功能权限描述、HiDPI 配置
├── scripts/
│   ├── bundle-app.sh                  # 构建标准 macOS .app 包并执行 ad-hoc 固定标识签名
│   └── vision_ocr.swift               # 独立可执行 Swift 系统 Vision OCR 脚本
├── Sources/
│   ├── GeckoApp/
│   │   └── main.swift                 # 可执行程序入口
│   └── GeckoCore/
│       ├── App/
│       │   ├── AppDelegate.swift      # 菜单栏常驻控制、生命周期协调
│       │   ├── HotkeyManager.swift    # Carbon 全局快捷键注册与分发
│       │   ├── PermissionsManager.swift # 屏幕录制 / 辅助功能权限检测与引导
│       │   └── AppPreferences.swift   # 用户偏好与 OCR/LLM 配置持久化
│       ├── Capture/
│       │   ├── ScreenSnapshotService.swift # ScreenCaptureKit 多屏高清快照与像素读取器
│       │   └── WindowDetector.swift   # CGWindowList + AXUIElement 窗口与子控件层级探测
│       ├── OCR/
│       │   ├── OCRService.swift       # 双引擎 OCR 调度器（Swift Vision 脚本/原生 + OpenAI 兼容 LLM）
│       │   └── OCRResultWindow.swift  # OCR 结果悬浮面板（编辑、复制、转贴图、一键切 LLM 重识）
│       ├── Snip/
│   │   ├── SnipSessionController.swift# 多屏截图会话生命周期与状态机
│   │   ├── SnipOverlayWindow.swift    # .screenSaver 级全屏无边框覆盖窗
│   │   ├── SnipCanvasView.swift       # 冻结画面、镂空遮罩、8控制柄选区、键鼠交互核心视图
│   │   └── MagnifierView.swift        # 15x15 物理像素网格放大镜与 RGB/HEX 取色面板
│   ├── Annotation/
│   │   ├── AnnotationItem.swift       # 9 类标注图元模型、绘制、命中测试与控制点编辑
│   │   ├── AnnotationHistory.swift    # Undo / Redo 命令栈
│   │   ├── SnipToolbarWindow.swift    # 悬浮主工具栏 + 二级线宽/调色板面板（自动边缘翻转）
│   │   └── ImageCompositor.swift      # 原图裁剪 + CoreImage 马赛克/模糊 + 矢量标注高清合成
│   ├── Pin/
│   │   ├── PinManager.swift           # 贴图窗生命周期管理、剪贴板(图/文/色)解析转贴图、批量显隐
│   │   ├── PinPanel.swift             # .nonActivatingPanel 跨 Space 顶层悬浮贴图窗
│   │   └── PinContentView.swift       # 光标锚点缩放、透明度、旋转翻转、缩略图、穿透与贴图内标注
│   └── Preferences/
│       └── PreferencesView.swift      # SwiftUI 偏好设置面板（通用 / 截图 / 贴图 / 快捷键 / 权限）
└── Tests/GeckoTests/
    ├── CoordinateMappingTests.swift   # 多屏与 Retina 逻辑/物理坐标转换测试
    ├── AnnotationHistoryTests.swift   # 标注增删改撤销重做栈测试
    └── ImageCompositorTests.swift     # 裁剪与标注合成像素尺寸精度测试
```

---

## 三、分阶段研发实施计划

1. **阶段 1：工程底座、菜单栏常驻与多屏快照管线**
   - 搭建 `Package.swift` 与 `Gecko.app` 自动打包签名流程；
   - 实现菜单栏图标菜单、Carbon 全局热键（`F1` / `F3` / `⇧F3`）、权限状态检查与 `ScreenCaptureKit` 多屏物理像素并发采集。
2. **阶段 2：`F1` 截图核心交互、智能窗口探测与像素放大镜**
   - 实现多屏冻结覆盖窗、窗口与 UI 控件自动高亮（含滚轮切换父子层级）；
   - 实现自由框选、8 控制柄调整、方向键 `1px` 平移/伸缩微调、右键分层回退；
   - 实现 15×15 物理像素放大镜（`Shift` 切换 RGB/HEX、`C` 一键复制色值）以及双击/`⌘C` 复制、`⌘S` 保存。
3. **阶段 3：标注编辑工具栏与高清合成引擎**
   - 实现选区自适应悬浮工具栏 + 二级样式面板 + 滚轮调粗细；
   - 完成矩形、椭圆、直线、锥形箭头、平滑画笔、荧光笔、`CoreImage` 马赛克/高斯模糊、原地文字输入、自增序号标号，以及对象二次选中移动/删除和 `Undo/Redo`；
   - 实现 Retina 原始物理分辨率图像合成器。
4. **阶段 4：`F3` 悬浮贴图系统与偏好设置**
   - 实现截图态按 `F3` 原地浮起转贴图 + 非截图态按 `F3` 剪贴板（图片/文字/色值）转贴图；
   - 实现贴图光标锚点滚轮缩放、`⌘/Ctrl+滚轮` 透明度、`1/2/3/4` 旋转翻转、双击缩略图折叠、鼠标穿透、`Space` 贴图二次标注与完整右键菜单；
   - 完成偏好设置面板（快捷键自定义、主题色、双击贴图行为切换、快速保存目录等）。
5. **阶段 5：自动化测试、构建验证与双屏实机打磨**
   - 跑通单元测试与 `Gecko.app` 打包启动验证，校验双屏跨屏框选、边缘翻转与内存释放闭环。
