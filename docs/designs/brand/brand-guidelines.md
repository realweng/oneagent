# OneAgent 品牌与图标使用规范（Keystone Monogram OA）

## 核心识别概念

**Keystone Monogram（架构单字 OA）** 以闭合几何 `O` 环象征统一工作台边界，内部嵌入锐利 `A` 拱顶与单点核心，传达“多 CLI Agent 归一编排”的架构定位。

## 品牌色板

| 用途 | 色值（HEX） | RGB | 使用场景 |
|---|---|---|---|
| Obsidian Base | `#0F172A` | `15, 23, 42` | 应用图标底板、深色界面主底色 |
| OneAgent Indigo | `#6366F1` | `99, 102, 241` | 深色背景下的 `A` 拱顶主强调色 |
| Indigo Light-BG | `#4F46E5` | `79, 70, 229` | 浅色背景下的高对比度强调色 |
| Slate White | `#F8FAFC` | `248, 250, 252` | 深色背景下的 `O` 环、核心点与标题文字 |

## 安全留白与最小尺寸

- **安全留白（Clearspace）**：标志四周至少保留 `0.25x`（图标宽度的 1/4）空白区域，不与其他元素或窗口边缘贴合。
- **最小尺寸**：应用彩色图标不小于 `24px`；系统托盘/菜单栏单色图标支持至 `16px`（必须使用专用的 `oneagent-tray-template.svg` / `tray-template-16.png` 小字号光学加粗版）。

## 三端打包映射

- **macOS 15+（V1a）**：主应用图标使用 `kit/macos/OneAgent.icns`；菜单栏状态图标使用 `kit/png/tray-template-16.png`（`@1x`）与 `tray-template-32.png`（`@2x`），在 AppKit 中设置 `isTemplate = true` 以自动适配深浅色菜单栏。
- **Windows 11（V1b）**：可执行文件与任务栏图标使用 `kit/windows/OneAgent.ico`；深色任务栏托盘使用 `tray-white-16.png` / `24.png` / `32.png`，浅色任务栏使用 `tray-template-*.png`。
- **Linux GNOME 47（V1b）**：桌面启动器使用 `kit/svg/oneagent-app-icon.svg` 或 `kit/png/app-icon-256.png`；系统托盘符号图标使用 `kit/svg/oneagent-tray-template.svg`（支持 GTK `currentColor` 主题着色）。
- **共享 WebView UI**：使用 `kit/web/favicon.svg` 与 `kit/web/favicon.ico`。

## 禁止事项

- 禁止对图标施加额外投影、外发光、渐变替换或拉伸变形。
- 禁止在 `16px` 菜单栏/托盘中直接使用带深色底板的全彩应用图标，必须使用单色透明托盘版。
