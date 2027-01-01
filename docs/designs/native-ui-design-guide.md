# OneAgent 跨平台原生 UI 设计对齐与视觉开发指南（v3.1）

本文档沉淀自 OneAgent macOS 15+ 纯原生工作台从初版骨架到对齐 [Stitch 双主题设计稿](./stitch/index.html) 与 [品牌视觉规范](./brand/brand-guidelines.md) 的完整精修实践。供后续 **新增页面 / 面板 / 弹窗** 以及 **Windows 11（WinUI 3 + ConPTY）**、**Linux（Qt 6 + QTermWidget）**、**HarmonyOS PC（ArkUI / ArkTS）** 开发直接复用，避免重蹈“功能通了但质感像拼接品”的常见误区。

---

## 一、初版原生 UI 常见“不协调感”根因复盘

在未做视觉精修前，原生工作台容易出现以下 7 类高频失调，开发任何新界面时应主动规避：

| 失调现象 | 根本原因 | 正确做法 |
| :--- | :--- | :--- |
| **顶部灰条割裂感** | 沿用系统默认 `.toolbar` / 标准标题栏，渲染出与主区冷调不匹配的中性灰条 | 隐藏系统标题栏底色，使用统一 `44pt` 全通栏自定义顶栏并与窗口背景同色温融合 |
| **顶部控件臃肿拥挤** | 把多段 `SegmentedPicker`（语言、主题）直接塞进顶栏 | 顶栏只放**品牌锚点 + 顶层导航 Tab + 紧凑图标/下拉菜单**；高频切换折叠为单图标 Menu |
| **跨栏色温打架** | Dark 模式侧边栏用系统默认中性深灰（`#1E1E22`），主区却用深靛蓝（`#0B1222`） | 侧边栏在原生半透材质之上叠加一层同色系低透明冷色调（`sidebarTint`），统一全窗色温 |
| **多栏横线错位** | 右侧检查器额外增加独立 Tab 行，把文件头顶下去 ~36pt，与中栏线程头断层 | 所有相邻栏目的二级标题栏强制锁定相同高度（**`40pt`**），使水平 Hairline 贯穿成一条直线 |
| **胶囊噪音（Badge Soup）** | 每张卡片堆叠 4 个带底色/描边的胶囊，工具步骤也套实心蓝底 | 去胶囊化：状态改用 **`6pt` 圆点 + 纯文本**，工具名改用等宽强调色文字 + 勾选图标 |
| **控件无主次与生硬蓝框** | `Approve` 和 `Deny` 长成一样的灰按钮；输入框触发 OS 默认粗蓝聚焦框 | 明确 Primary（品牌 Indigo 实心 + 快捷键提示）与 Secondary/Ghost 层级；禁掉系统蓝框，改用品牌 Indigo 描边 + 柔光晕 |
| **粗黑/粗白分割线与嵌套圆角错配** | 直接用默认系统 `Divider()`，外卡片 `10pt` 套内按钮 `6pt` 且间距不统一 | 全界面改用 `0.5pt–1pt` 半透明 Hairline；严格落实 **4pt/8pt 栅格** 与 **同心圆角（`12pt -> 8pt -> 6pt`）** |

---

## 二、四端统一 Design Tokens 规范

各平台实现应将以下 Token 直接映射为对应平台的样式资源（Swift `OneAgentColors` / WinUI 3 `ThemeDictionaries` / Qt QSS 变量 / ArkTS `ResourceColor`）：

### 1. 四层表面色阶（Surface Elevation Stack）

| 语义层级 | Token 名 | Light（Daylight Slate） | Dark（Obsidian Navy） | 使用场景 |
| :--- | :--- | :--- | :--- | :--- |
| **Layer 0** | `windowBg` | `#F8FAFC` | `#0B1222` | 窗口底层画布、对话流背景 |
| **Layer 1** | `sidebarTint` | `#F1F5F9` @ `72%` | `#0F172A` @ `82%` | 叠加在 OS 原生半透材质之上的冷调侧边栏层 |
| **Layer 1b** | `chromeBg` | `#F8FAFC` @ `94%` | `#0E1629` @ `95%` | 顶部通栏标题栏、各栏 `40pt` 子头部、终端头 |
| **Layer 2** | `cardBg` | `#FFFFFF` | `#131C31` | 选中线程卡、用户气泡、审批卡、悬浮 Composer、工具头 |
| **Layer 2b** | `wellBg` | `#F3F6FB` | `#070D1A` | 凹陷内容槽：代码块正文、命令预览槽、Diff 面板、终端画布 |
| **Layer 3** | `elevatedHoverBg` | `#EDF2F8` | `#1B2640` | 悬停态背景、次级按钮 Hover、轻底色容器 |
| **Selected** | `selectedBg` | `#FFFFFF` | `#17223B` | 侧边栏当前激活项底色 |

> **OS 原生材质映射**：
> - **macOS 15+**：`.ultraThinMaterial` + `sidebarTint` 叠层
> - **Windows 11**：`MicaBackdrop`（主窗） / `Acrylic`（侧边栏）+ `sidebarTint`
> - **Linux (Qt 6)**：纯色或 compositor 透明底 + `sidebarTint`（保证 X11/Wayland 一致性）
> - **HarmonyOS PC**：`backgroundBlurStyle(BlurStyle.Thin)` + `sidebarTint`

### 2. 描边、高光与阴影（Light vs Dark 差异化层级）

| Token 名 | Light | Dark | 说明 |
| :--- | :--- | :--- | :--- |
| `hairline` | `#0F172A` @ `8.5%` | `#FFFFFF` @ `8%` | 全界面 `0.5pt–1pt` 分割线与卡片常规描边（替代系统粗分割线） |
| `hairlineStrong` | `#0F172A` @ `14%` | `#FFFFFF` @ `14%` | 悬停态、Composer 未聚焦边框 |
| `darkTopHighlight` | 透明 | `#FFFFFF` @ `7%`（顶部渐变） | **Dark 专属**：浮起卡片顶部 `0.75pt` 微弱高光，避免深色下卡片沉入背景 |
| `cardShadow` | `#0F172A` @ `6%` (`y=2, r=8`) | `#000000` @ `28%` (`y=2, r=6`) | **Light 靠柔和投影浮起**，Dark 主要靠表面亮度阶梯 + 顶部高光 |

### 3. 品牌强调色与低饱和语义色

| 语义 | Token 名 | Light | Dark | 用途 |
| :--- | :--- | :--- | :--- | :--- |
| **主强调（Brand）** | `accent` / `accentHover` | `#4F46E5` / `#4338CA` | `#6366F1` / `#7578F5` | Primary CTA、激活 Tab 下划线、代码关键字、聚焦边框 |
| **主强调柔底/光晕** | `accentSoft` / `focusGlow` | `#4F46E5` @ `10%` / `14%` | `#6366F1` @ `16%` / `22%` | 选中徽章底色、输入框激活外光晕 |
| **成功 / 强管控** | `success` / `successSoft` | `#059669` / `11%` | `#34D399` / `14%` | Daemon 在线、工具成功、强管控标识 |
| **警告 / 待审批** | `warning` / `warningSoft` | `#B45309` / `12%` | `#FBBF24` / `16%` | 等待审批、TTL 倒计时、连接中 |
| **危险 / 拒绝** | `danger` / `dangerSoft` | `#DC2626` / `10%` | `#F87171` / `18%` | 错误横幅、Deny 悬停、审批过期、Diff 删除行 |
| **文字层级** | `textPrimary` / `Secondary` / `Muted` | `#0F172A` / `#334155` / `#5B6B82` | `#F8FAFC` / `#CBD5E1` / `#8A97B0` | 明确主/次/元信息三级对比度；Light `textMuted` 在侧栏底上保持 ≥ 4.5:1 |

---

## 三、4pt/8pt 间距栅格、基准尺寸与同心圆角

1. **统一间距阶梯**：仅使用 `4 / 8 / 12 / 16 / 20 pt`（禁止随意写 `7pt`、`11pt`、`13pt` 破坏节奏）。
2. **同心圆角公式（Concentric Radius）**：
   - 外层容器卡片（线程卡、消息卡、审批卡、悬浮 Composer、代码块）：**`12pt`**（continuous / squircle）
   - 内嵌控件与内容槽（主次按钮、命令预览槽、输入内框、头像块）：**`8pt`**
   - 紧凑标签与图标按钮（分支徽章、工具栏图标按钮、Segmented 内块）：**`6pt`**
   - 状态指示胶囊（Daemon 状态、TTL 倒计时、角标数字）：全圆角 **`Capsule`**
3. **跨栏对齐尺寸基准**：
   - 顶部通栏标题栏：**`44pt`**（macOS 左侧预留 `78pt` 给红黄绿交通灯；Windows 与 Linux 均扩展/无边框标题栏，在顶栏最右侧自绘 3 个 **`44×44px`** 全高窗口按钮——最小化 / 最大化（还原）/ 关闭，图标在 `43px` 内容区垂直居中并与顶栏快捷图标同轴，按钮 `CornerRadius=0` 贴右边缘；悬停底色用 `elevatedHoverBg`，按下用 `captionButtonPressed`，关闭悬停 `#C42B1C` + 白色图标、按下 `#A32216`。Windows 最小窗口宽度 `960px`，长 workspace 路径用省略号截断；Linux 顶栏空白处支持拖拽移动（`startSystemMove`）、双击切换最大化、四边/四角 4–10px 拖拽缩放（`startSystemResize`））
   - 跨栏二级头（中栏线程头、右栏 Diff/Runtime 头、侧边栏底部栏）：严格统一 **`40pt`**
   - 左侧边栏宽度：**`256pt`**（保证分支名 `wt/auth-refactor` + 策略标签单行不折行）
   - 右侧 Inspector + Terminal 面板：**`392pt`**（终端抽屉默认高度 `216pt`，终端头 `34pt`）
4. **对话流两列对齐栅格**：
   - 左侧固定 **`28pt`** 头像列（`YO` / `OA` / 系统图标）+ **`12pt`** 列间距 + 右侧内容主列。
   - 用户气泡、工具执行时间线、Assistant 正文与代码块全部共享同一左边缘基准线，视觉扫视路径笔直不跳动。
5. **单一品牌锚点（Single Brand Anchor）**：
   - 品牌图标 + `OneAgent` 字标全窗只出现 **一次**，固定在 `44pt` 顶栏左上角（macOS 在交通灯右侧，Windows 在标题栏左侧，Linux 在顶栏左侧）。
   - 三端顶栏品牌图标统一使用品牌套件 `docs/designs/brand/kit/png/app-icon-128.png`（或对应矢量 mark）；禁止用 `OA` 文本方块或通用 Material 图标占位。
   - 侧边栏（Workbench 主壳）**不再重复** logo / `OneAgent` / `Local Workbench` 副标题块，直接从主导航（Projects / Threads / Approval Inbox）开始；设置页左栏仅保留页面标题 `Settings & Diagnostics` 与版本文本，不重复品牌标记。macOS / Windows / Linux / HarmonyOS 四端统一遵守。
   - 空态插画 / 对话头像复用产品图标或 `OA` 字母组合属于功能性头像，不视为第二处品牌锚点。
   - 窗口标题统一模板：`OneAgent — Workbench`（`zh-CN`：`OneAgent — 工作台`）。
   - Windows 当前客户端为 MVP 骨架（Workspace/Thread 会话流 + Inspector + 终端抽屉）；完整 02/05 的 diff 审阅主区、侧栏导航与整页设置列为 P1 后续里程碑，验收时不得表述为已完全对齐 02/05。

---

## 四、排版、信息降噪与双语（`zh-CN` / `en-US`）规范

1. **字号与行距阶梯**：
   - 标题 / 线程名：`13.5pt` Semibold（`tracking: -0.2`）
   - 正文：`13.5pt` Regular，**额外行距 `4.5pt`**，并自动对路径/错误码/符号（如 `internal/...`、`ERR_*`、`os.Lstat`）施加等宽 Indigo 轻高亮
   - 卡片标题 / 按钮：`12–13pt` Medium / Semibold
   - 次要元信息 / 分组头：`10.5–11.5pt`（大写分组头配 `tracking: 0.5`）
   - 代码 / Diff / 终端：`11–12pt` 系统等宽字体（SF Mono / Cascadia Mono / JetBrains Mono）
2. **动态数字强制等宽（Tabular Figures）**：
   - 审批 TTL 倒计时、工具耗时（`14ms`）、Diff 行号、统计数量、时间戳、内存 RSS 全部启用 `.monospacedDigit()`（WinUI `Typography.NumeralAlignment="Tabular"` / CSS `font-variant-numeric: tabular-nums`），彻底杜绝每秒刷新导致的文字左右抖动。
3. **双语紧凑槽位防溢出原则**：
   - 同一槽位在中英文下字符宽度差异可达 2 倍（如 `由 OneAgent 强管控` vs `Enforced by OneAgent`）。
   - **规则**：宽容器（线程头、审批卡）用完整文案（`badge.enforced`）；窄容器（`256pt` 侧边栏卡片底行）必须定义独立短文案 key（`badge.enforced_short`: `Enforced` / `强管控`，`badge.delegated_short`: `CLI` / `托管`），且分支名赋予更高布局优先级（`layoutPriority(1)`），确保双语下均零省略号裁切。
4. **关键组件结构约束**：
   - **审批卡片**：头部固定为 `[盾牌图标 + 清晰主标题 + 单一策略胶囊] ... [6pt 圆点 + 等宽 TTL 胶囊]`；中间为 `8pt` 凹陷命令槽；底部左侧放安全开关（Touch ID / 确认选项），右侧严格按 `[次要描边 Deny] [主色实心 Approve ⌘↵]` 排列。
   - **悬浮 Composer**：做成独立 `12pt` 浮起卡片悬于底栏，上方为无系统蓝框的输入区，下方为严格基线对齐的工具栏（左侧驱动切换胶囊 + Worktree 分支胶囊 + 新建/附件图标，右侧内嵌 `8pt` 品牌色 `Send ↑` 按钮）。
   - **Diff 检查器**：代码行禁止自动折行（改用水平滚动），行号槽固定宽度 `28–32pt` 右对齐 + `+/-` 符号列 `10pt`，彻底防止长代码折行冲乱行号列。

---

## 五、克制微交互、弹簧动效与性能红线

1. **三套标准动效参数**：
   - **Hover 态**：`120–150ms easeOut`（背景淡入 + 描边微亮）
   - **按压反馈**：`110ms easeOut` 配合 `scale(0.98)`（按钮）或 `scale(0.985)`（整行卡片）
   - **面板显隐 / 折叠展开 / 审批条进出**：原生弹簧 `.spring(response: 0.28, dampingFraction: 0.88)` + `.opacity` + 轻微位移（`move(edge:)`）
2. **无障碍降级（Reduce Motion）**：
   - 必须监听系统减弱动效设置（macOS `accessibilityReduceMotion` / Windows `UISettings.AnimationsEnabled` / Linux `gtk-enable-animations`），开启时关闭位移、缩放和脉冲动画，退化为 `≤120ms` 轻淡入淡出或立即切换。
3. **低 CPU 与低内存性能红线**：
   - **克制状态脉冲**：仅 `running` 或 `connecting` 的 `6pt` 状态圆点允许缓慢呼吸透明度（`0.38 ↔ 1.0`, `1.35s`）；`idle` / `connected` 静态状态零动画、零定时器空转。
   - **禁止重度叠层模糊**：仅侧边栏使用单层 OS 原生材质，禁止在滚动列表内对每个卡片叠加实时模糊滤镜。
   - **释放主窗策略**：关闭主窗口时释放 UI 视图树与终端渲染器，仅保留轻量菜单栏托盘与 ~10 MB RSS 的 Go `oneagent daemon`。

---

## 六、跨平台技术避坑清单（实测踩坑记录）

开发新页面或移植到 Windows / Linux / HarmonyOS 时，以下实测经验可直接省去数小时排障：

1. **窗口外观（Appearance）必须先于根视图挂载设置**：
   - *坑*：若先将根视图挂进 `NSWindow` 再设 `win.appearance = .darkAqua`，子控件（尤其是 AppKit/终端桥接控件）在初始化阶段会按宿主系统默认浅色解析 `NSColor.textBackgroundColor`，导致深色模式下出现白底。
   - *解*：在 `contentViewController = hosting` 之前就设置 `win.appearance` 与 `win.backgroundColor`；WinUI 3 同理应在加载内容前设置 `FrameworkElement.RequestedTheme`。
2. **macOS SwiftTerm 终端背景与离屏截图坑（Critical）**：
   - *坑 1（Dark 模式变白块）*：SwiftTerm `AppleTerminalView.drawTerminalContents` 默认 `context.clear(dirtyRect)` 依赖 `CALayer.backgroundColor` 透出，只有在 `translucentCellBackgrounds == true` 且背景 `alpha < 1.0` 时才会在 CoreGraphics 上下文中主动填充默认背景色；因此在 `cacheDisplay` 等 CoreGraphics 捕获路径下深色终端会直接变白。
   - *解 1*：在 [TerminalDrawerView.swift](../../clients/macos/Sources/OneAgentApp/TerminalDrawerView.swift) 中设置 `termView.translucentCellBackgrounds = true` 并使用 `alpha: 0.999` 的目标主题背景色（`#070D1A` / `#F8FAFC`）。
   - *坑 2（祖先视图 `cacheDisplay` 导致文本偏右 ~120pt 或深色无字）*：SwiftTerm 的 `pixelAlignedGlyphOrigin` 依赖局部 `CGContext` CTM，经由窗口根视图 `rootView.cacheDisplay` 间接捕获偏移子视图时会扭曲字形原点。
   - *解 2*：自动化截图逻辑（[OneAgentAppMain.swift](../../clients/macos/Sources/OneAgentApp/OneAgentAppMain.swift)）先捕获根视图，再对可见的 `LocalProcessTerminalView` 按其自身 `(0, 0)` 局部 `bounds` 单独 `cacheDisplay` 并合成回对应坐标区域。
   - *坑 3（禁止修改 SwiftTerm 内部 subviews 背景色）*：不要遍历 `terminalView.subviews` 覆盖 `layer.backgroundColor`，否则会遮挡其内部滚动条与光标视图。
3. **跨平台打包资源查找安全回退**：
   - SwiftPM 的 `Bundle.module` 在 `.app/Contents/MacOS/` 独立打包后路径不同，资源查找应优先查 `Bundle.main`（`Contents/Resources/`），再安全探测 `.bundle` 目录，切忌直接硬调崩溃。

---

## 七、新页面与跨端交付的标准视觉验收流程

每次新增页面、大改交互或落地新 OS 客户端（Windows / Linux / HarmonyOS），强制执行以下 5 步闭环：

1. **基准对照**：先阅读 `docs/designs/stitch/` 对应平台与页面的 Light/Dark HTML 与 PNG（如 `02-windows11-workbench.png`、`03-linux-gtk4-workbench.png`、`05-settings-drivers-ssh-mcp.png`），对齐信息架构与色板 Token。
2. **留底对比**：改动前先用 `--screenshot --theme light/dark` 截取 Before 图，列出具体偏差清单。
3. **7 项视觉 Checklist 复核**（推荐使用独立审查子代理做客观像素级核查）：
   - [ ] 标题栏/窗口按钮融合无灰条断层，品牌锚点与红黄绿灯/窗口按钮零碰撞；全窗仅顶栏一处品牌锚点，侧边栏无重复 logo/字标块
   - [ ] Light/Dark 4 层表面色温一致，无生硬黑/白分割线
   - [ ] 相邻分栏二级头部（`40pt`）水平绝对齐平
   - [ ] `zh-CN` 与 `en-US` 双语下均无意外换行或省略号截断
   - [ ] 对话流两列对齐、按钮主次分明、聚焦态为品牌 Indigo 而非系统默认蓝框
   - [ ] 内嵌终端（SwiftTerm / ConPTY / QTermWidget）在 Light/Dark 下背景与文字均清晰左对齐、零裁切
   - [ ] Diff / 代码块等宽对齐，动态数字启用等宽数字防抖
4. **性能与内存门禁**：
   - 开启 `--debug` 跑一次完整启动与双主题截图，执行 `oneagent inspect --trace --slow-ms 50 --once` 检查首帧耗时、UDS/Named Pipe 往返延迟，并核对客户端 + `oneagent daemon` 合计 RSS 无明显回归。
5. **参考实现**：macOS 标杆实现位于 [ThemeTokens.swift](../../clients/macos/Sources/OneAgentApp/ThemeTokens.swift)、[WorkbenchView.swift](../../clients/macos/Sources/OneAgentApp/WorkbenchView.swift)、[NativeTextView.swift](../../clients/macos/Sources/OneAgentApp/NativeTextView.swift)、[TerminalDrawerView.swift](../../clients/macos/Sources/OneAgentApp/TerminalDrawerView.swift) 与 [OneAgentAppMain.swift](../../clients/macos/Sources/OneAgentApp/OneAgentAppMain.swift)。
