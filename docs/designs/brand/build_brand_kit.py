#!/usr/bin/env python3
"""Build the complete OneAgent Concept B (Keystone Monogram OA) production brand & icon kit."""

import math
import os
import shutil
import subprocess
from pathlib import Path
from PIL import Image, ImageDraw

ROOT = Path("/workspace/oneagent/docs/designs/brand")
KIT = ROOT / "kit"
SVG_DIR = KIT / "svg"
PNG_DIR = KIT / "png"
MAC_DIR = KIT / "macos"
WIN_DIR = KIT / "windows"
WEB_DIR = KIT / "web"

for d in (SVG_DIR, PNG_DIR, MAC_DIR, WIN_DIR, WEB_DIR):
    d.mkdir(parents=True, exist_ok=True)

# ---------------------------------------------------------------------------
# 1. Production SVGs (Optically refined Concept B: Keystone Monogram OA)
# ---------------------------------------------------------------------------

SVGS = {
    "oneagent-app-icon.svg": """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128" fill="none">
  <rect x="8" y="8" width="112" height="112" rx="28" fill="#0F172A"/>
  <rect x="8.75" y="8.75" width="110.5" height="110.5" rx="27.25" stroke="#FFFFFF" stroke-opacity="0.08" stroke-width="1.5"/>
  <circle cx="64" cy="64" r="38" stroke="#F8FAFC" stroke-width="10.5"/>
  <path d="M46.5 83.5L64 41L81.5 83.5" stroke="#6366F1" stroke-width="10" stroke-linecap="round" stroke-linejoin="round"/>
  <circle cx="64" cy="73.5" r="5.5" fill="#F8FAFC"/>
</svg>
""",
    "oneagent-mark-dark.svg": """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128" fill="none">
  <circle cx="64" cy="64" r="46" stroke="#F8FAFC" stroke-width="12"/>
  <path d="M43 87L64 36.5L85 87" stroke="#6366F1" stroke-width="11.5" stroke-linecap="round" stroke-linejoin="round"/>
  <circle cx="64" cy="75.5" r="6.5" fill="#F8FAFC"/>
</svg>
""",
    "oneagent-mark-light.svg": """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128" fill="none">
  <circle cx="64" cy="64" r="46" stroke="#0F172A" stroke-width="12"/>
  <path d="M43 87L64 36.5L85 87" stroke="#4F46E5" stroke-width="11.5" stroke-linecap="round" stroke-linejoin="round"/>
  <circle cx="64" cy="75.5" r="6.5" fill="#0F172A"/>
</svg>
""",
    "oneagent-mark-mono-black.svg": """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128" fill="none">
  <circle cx="64" cy="64" r="46" stroke="#000000" stroke-width="12"/>
  <path d="M43 87L64 36.5L85 87" stroke="#000000" stroke-width="11.5" stroke-linecap="round" stroke-linejoin="round"/>
  <circle cx="64" cy="75.5" r="6.5" fill="#000000"/>
</svg>
""",
    "oneagent-mark-mono-white.svg": """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128" fill="none">
  <circle cx="64" cy="64" r="46" stroke="#FFFFFF" stroke-width="12"/>
  <path d="M43 87L64 36.5L85 87" stroke="#FFFFFF" stroke-width="11.5" stroke-linecap="round" stroke-linejoin="round"/>
  <circle cx="64" cy="75.5" r="6.5" fill="#FFFFFF"/>
</svg>
""",
    "oneagent-tray-template.svg": """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 128 128" fill="none">
  <!-- Optical 16px-24px small-size cut: thicker strokes & clearer negative space -->
  <circle cx="64" cy="64" r="46" stroke="currentColor" stroke-width="14"/>
  <path d="M43.5 86L64 37.5L84.5 86" stroke="currentColor" stroke-width="13" stroke-linecap="round" stroke-linejoin="round"/>
  <circle cx="64" cy="76" r="7.5" fill="currentColor"/>
</svg>
""",
    "oneagent-lockup-dark.svg": """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 420 128" fill="none">
  <rect x="8" y="8" width="112" height="112" rx="28" fill="#0F172A"/>
  <rect x="8.75" y="8.75" width="110.5" height="110.5" rx="27.25" stroke="#FFFFFF" stroke-opacity="0.08" stroke-width="1.5"/>
  <circle cx="64" cy="64" r="38" stroke="#F8FAFC" stroke-width="10.5"/>
  <path d="M46.5 83.5L64 41L81.5 83.5" stroke="#6366F1" stroke-width="10" stroke-linecap="round" stroke-linejoin="round"/>
  <circle cx="64" cy="73.5" r="5.5" fill="#F8FAFC"/>
  <text x="148" y="79" fill="#F8FAFC" font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Display', 'Inter', 'Segoe UI', sans-serif" font-size="48" font-weight="680" letter-spacing="-1.2">OneAgent</text>
</svg>
""",
    "oneagent-lockup-light.svg": """<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 420 128" fill="none">
  <rect x="8" y="8" width="112" height="112" rx="28" fill="#0F172A"/>
  <circle cx="64" cy="64" r="38" stroke="#F8FAFC" stroke-width="10.5"/>
  <path d="M46.5 83.5L64 41L81.5 83.5" stroke="#6366F1" stroke-width="10" stroke-linecap="round" stroke-linejoin="round"/>
  <circle cx="64" cy="73.5" r="5.5" fill="#F8FAFC"/>
  <text x="148" y="79" fill="#0F172A" font-family="-apple-system, BlinkMacSystemFont, 'SF Pro Display', 'Inter', 'Segoe UI', sans-serif" font-size="48" font-weight="680" letter-spacing="-1.2">OneAgent</text>
</svg>
""",
}

for fname, content in SVGS.items():
    (SVG_DIR / fname).write_text(content, encoding="utf-8")

# Copy favicon.svg into web/
(WEB_DIR / "favicon.svg").write_text(SVGS["oneagent-app-icon.svg"], encoding="utf-8")

# ---------------------------------------------------------------------------
# 2. High-Precision 4x Supersampled Geometric Rasterizer (PIL)
# ---------------------------------------------------------------------------

def draw_thick_round_segment(draw: ImageDraw.ImageDraw, p0, p1, width: float, color):
    x0, y0 = p0
    x1, y1 = p1
    dx, dy = x1 - x0, y1 - y0
    length = math.hypot(dx, dy)
    if length == 0:
        return
    r = width / 2.0
    nx, ny = -dy / length * r, dx / length * r
    poly = [
        (x0 + nx, y0 + ny),
        (x1 + nx, y1 + ny),
        (x1 - nx, y1 - ny),
        (x0 - nx, y0 - ny),
    ]
    draw.polygon(poly, fill=color)
    draw.ellipse((x0 - r, y0 - r, x0 + r, y0 + r), fill=color)
    draw.ellipse((x1 - r, y1 - r, x1 + r, y1 + r), fill=color)


def draw_ring(img: Image.Image, cx: float, cy: float, r: float, stroke: float, color):
    """Draw a smooth anti-aliased ring by compositing outer circle minus inner circle."""
    mask = Image.new("L", img.size, 0)
    md = ImageDraw.Draw(mask)
    r_out = r + stroke / 2.0
    r_in = r - stroke / 2.0
    md.ellipse((cx - r_out, cy - r_out, cx + r_out, cy + r_out), fill=255)
    md.ellipse((cx - r_in, cy - r_in, cx + r_in, cy + r_in), fill=0)
    layer = Image.new("RGBA", img.size, color)
    img.paste(layer, (0, 0), mask)


def render_app_icon(size: int) -> Image.Image:
    ss = max(4, 1024 // max(size, 1)) if size < 256 else 4
    canvas_size = size * ss
    s = canvas_size / 128.0
    img = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))
    draw = ImageDraw.Draw(img)

    # Squircle/rounded-rect background tile
    draw.rounded_rectangle(
        (8 * s, 8 * s, 120 * s, 120 * s),
        radius=28 * s,
        fill=(15, 23, 42, 255),
    )
    # Subtle 1.5px inner rim (alpha-composited cleanly without punching alpha)
    rim_layer = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))
    rim_draw = ImageDraw.Draw(rim_layer)
    rim_draw.rounded_rectangle(
        (8.75 * s, 8.75 * s, 119.25 * s, 119.25 * s),
        radius=27.25 * s,
        outline=(255, 255, 255, 28),
        width=max(1, round(1.5 * s)),
    )
    img = Image.alpha_composite(img, rim_layer)

    # Optical stroke boost for tiny sizes (<= 32px)
    ring_w = 12.0 if size <= 32 else 10.5
    apex_w = 11.5 if size <= 32 else 10.0
    dot_r = 6.5 if size <= 32 else 5.5

    draw_ring(img, 64 * s, 64 * s, 38 * s, ring_w * s, (248, 250, 252, 255))
    draw = ImageDraw.Draw(img)
    p_left = (46.5 * s, 83.5 * s)
    p_top = (64.0 * s, 41.0 * s)
    p_right = (81.5 * s, 83.5 * s)
    indigo = (99, 102, 241, 255)
    draw_thick_round_segment(draw, p_left, p_top, apex_w * s, indigo)
    draw_thick_round_segment(draw, p_top, p_right, apex_w * s, indigo)

    # Center core dot
    dr = dot_r * s
    draw.ellipse((64 * s - dr, 73.5 * s - dr, 64 * s + dr, 73.5 * s + dr), fill=(248, 250, 252, 255))

    return img.resize((size, size), Image.Resampling.LANCZOS)


def render_tray_icon(size: int, color_rgba) -> Image.Image:
    ss = 8 if size <= 48 else 4
    canvas_size = size * ss
    s = canvas_size / 128.0
    img = Image.new("RGBA", (canvas_size, canvas_size), (0, 0, 0, 0))

    # Small-size optical cut: bolder ring & A-frame, crisp dot
    draw_ring(img, 64 * s, 64 * s, 46 * s, 14.0 * s, color_rgba)
    draw = ImageDraw.Draw(img)
    p_left = (43.5 * s, 86.0 * s)
    p_top = (64.0 * s, 37.5 * s)
    p_right = (84.5 * s, 86.0 * s)
    draw_thick_round_segment(draw, p_left, p_top, 13.0 * s, color_rgba)
    draw_thick_round_segment(draw, p_top, p_right, 13.0 * s, color_rgba)

    dr = 7.5 * s
    draw.ellipse((64 * s - dr, 76.0 * s - dr, 64 * s + dr, 76.0 * s + dr), fill=color_rgba)

    return img.resize((size, size), Image.Resampling.LANCZOS)


# Render app icon PNGs
app_sizes = [16, 24, 32, 48, 64, 128, 256, 512, 1024]
rendered_app = {}
for sz in app_sizes:
    im = render_app_icon(sz)
    rendered_app[sz] = im
    im.save(PNG_DIR / f"app-icon-{sz}.png", "PNG")

# Apple touch icon (180x180)
render_app_icon(180).save(WEB_DIR / "apple-touch-icon.png", "PNG")

# Tray icons (black template for macOS/light panels, white for dark Windows/Linux panels)
for sz in (16, 24, 32, 48):
    render_tray_icon(sz, (0, 0, 0, 255)).save(PNG_DIR / f"tray-template-{sz}.png", "PNG")
    render_tray_icon(sz, (255, 255, 255, 255)).save(PNG_DIR / f"tray-white-{sz}.png", "PNG")

# ---------------------------------------------------------------------------
# 3. Windows .ico & Web favicon.ico
# ---------------------------------------------------------------------------

rendered_app[256].save(
    WIN_DIR / "OneAgent.ico",
    format="ICO",
    sizes=[(16, 16), (24, 24), (32, 32), (48, 48), (64, 64), (128, 128), (256, 256)],
)
rendered_app[48].save(
    WEB_DIR / "favicon.ico",
    format="ICO",
    sizes=[(16, 16), (32, 32), (48, 48)],
)

# ---------------------------------------------------------------------------
# 4. macOS .icns via Pillow native multi-resolution ICNS writer
# ---------------------------------------------------------------------------

iconset = MAC_DIR / "OneAgent.iconset"
if iconset.exists():
    shutil.rmtree(iconset)

rendered_app[1024].save(
    MAC_DIR / "OneAgent.icns",
    format="ICNS",
    append_images=[
        rendered_app[512],
        rendered_app[256],
        rendered_app[128],
        rendered_app[64],
        rendered_app[32],
        rendered_app[16],
    ],
)

# ---------------------------------------------------------------------------
# 5. Brand Guidelines Markdown & Interactive Kit Preview HTML
# ---------------------------------------------------------------------------

guidelines_md = """# OneAgent 品牌与图标使用规范（Keystone Monogram OA）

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
"""
(ROOT / "brand-guidelines.md").write_text(guidelines_md, encoding="utf-8")

kit_html = """<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>OneAgent — Concept B Keystone Monogram 生产资产总览</title>
  <link rel="icon" type="image/svg+xml" href="web/favicon.svg" />
  <style>
    :root { --bg:#0b0d12; --card:#131722; --card2:#1a2030; --bd:rgba(255,255,255,.09); --tx:#f8fafc; --mu:#94a3b8; --ac:#6366f1; }
    * { box-sizing:border-box; }
    body { margin:0; font-family:-apple-system,BlinkMacSystemFont,"SF Pro Text","Inter",sans-serif; background:var(--bg); color:var(--tx); line-height:1.55; }
    .wrap { max-width:1240px; margin:0 auto; padding:36px 24px 72px; }
    header { display:flex; flex-wrap:wrap; justify-content:space-between; align-items:center; gap:16px; border-bottom:1px solid var(--bd); padding-bottom:22px; margin-bottom:28px; }
    .brand { display:flex; align-items:center; gap:14px; }
    h1 { margin:0; font-size:22px; }
    p.sub { margin:4px 0 0; color:var(--mu); font-size:13.5px; }
    h2 { font-size:16px; margin:32px 0 14px; }
    .grid { display:grid; grid-template-columns:repeat(auto-fill,minmax(260px,1fr)); gap:16px; }
    .box { background:var(--card); border:1px solid var(--bd); border-radius:14px; padding:18px; }
    .stage { height:148px; border-radius:10px; display:flex; align-items:center; justify-content:center; margin-bottom:12px; border:1px solid var(--bd); }
    .stage.dark { background:#0b0d12; }
    .stage.light { background:#f8fafc; color:#0f172a; }
    .stage.gridbg { background:repeating-conic-gradient(#1e2433 0% 25%, #141925 0% 50%) 50% / 16px 16px; }
    .label { font-size:13.5px; font-weight:600; margin-bottom:4px; }
    .meta { font-size:12px; color:var(--mu); }
    .row { display:flex; align-items:center; gap:16px; flex-wrap:wrap; }
    .swatch { display:flex; align-items:center; gap:12px; background:var(--card); border:1px solid var(--bd); border-radius:12px; padding:12px 14px; }
    .dot { width:34px; height:34px; border-radius:9px; border:1px solid rgba(255,255,255,.15); }
    .btn { display:inline-block; padding:7px 12px; border-radius:8px; font-size:12.5px; text-decoration:none; color:#fff; background:var(--ac); }
    .btn.sec { background:var(--card2); border:1px solid var(--bd); color:var(--tx); }
  </style>
</head>
<body>
  <div class="wrap">
    <header>
      <div class="brand">
        <img src="svg/oneagent-app-icon.svg" width="46" height="46" alt="OneAgent" />
        <div>
          <h1>OneAgent — Keystone Monogram (OA) 生产图标与品牌套件</h1>
          <p class="sub">包含 8 套生产矢量 SVG · 9 档高清 PNG · 16–48px 单色托盘光学加粗版 · macOS .icns · Windows .ico · Web Favicon</p>
        </div>
      </div>
      <div class="row">
        <a class="btn" href="../../stitch/index.html">返回 Stitch 全端原型总览</a>
        <a class="btn sec" href="../brand-guidelines.md">品牌规范 (Markdown)</a>
      </div>
    </header>

    <h2>一、核心矢量母版（SVG）</h2>
    <div class="grid">
      <div class="box">
        <div class="stage dark"><img src="svg/oneagent-app-icon.svg" width="96" height="96" alt="App Icon"/></div>
        <div class="label">桌面应用图标母版</div>
        <div class="meta">svg/oneagent-app-icon.svg</div>
      </div>
      <div class="box">
        <div class="stage dark"><img src="svg/oneagent-mark-dark.svg" width="88" height="88" alt="Dark Mark"/></div>
        <div class="label">透明彩标（深色背景）</div>
        <div class="meta">svg/oneagent-mark-dark.svg</div>
      </div>
      <div class="box">
        <div class="stage light"><img src="svg/oneagent-mark-light.svg" width="88" height="88" alt="Light Mark"/></div>
        <div class="label">透明彩标（浅色背景）</div>
        <div class="meta">svg/oneagent-mark-light.svg</div>
      </div>
      <div class="box">
        <div class="stage light"><img src="svg/oneagent-mark-mono-black.svg" width="88" height="88" alt="Mono Black"/></div>
        <div class="label">纯黑单色母版</div>
        <div class="meta">svg/oneagent-mark-mono-black.svg</div>
      </div>
      <div class="box">
        <div class="stage dark"><img src="svg/oneagent-mark-mono-white.svg" width="88" height="88" alt="Mono White"/></div>
        <div class="label">纯白反白母版</div>
        <div class="meta">svg/oneagent-mark-mono-white.svg</div>
      </div>
      <div class="box">
        <div class="stage gridbg"><img src="png/app-icon-256.png" width="96" height="96" alt="256px PNG"/></div>
        <div class="label">多分辨率位图 / OS 打包</div>
        <div class="meta">macos/OneAgent.icns · windows/OneAgent.ico</div>
      </div>
    </div>

    <h2>二、横向品牌组合（Horizontal Lockup）</h2>
    <div class="grid" style="grid-template-columns:repeat(auto-fit,minmax(360px,1fr));">
      <div class="box">
        <div class="stage dark"><img src="svg/oneagent-lockup-dark.svg" height="68" alt="Lockup Dark"/></div>
        <div class="label">深色横向组合</div>
        <div class="meta">svg/oneagent-lockup-dark.svg</div>
      </div>
      <div class="box">
        <div class="stage light"><img src="svg/oneagent-lockup-light.svg" height="68" alt="Lockup Light"/></div>
        <div class="label">浅色横向组合</div>
        <div class="meta">svg/oneagent-lockup-light.svg</div>
      </div>
    </div>

    <h2>三、16px / 24px / 32px 系统托盘与菜单栏光学加粗测试</h2>
    <div class="grid" style="grid-template-columns:repeat(auto-fit,minmax(340px,1fr));">
      <div class="box">
        <div class="stage light" style="height:92px;gap:24px;">
          <div style="text-align:center"><img src="png/tray-template-16.png" width="16" height="16"/><div class="meta">16px</div></div>
          <div style="text-align:center"><img src="png/tray-template-24.png" width="24" height="24"/><div class="meta">24px</div></div>
          <div style="text-align:center"><img src="png/tray-template-32.png" width="32" height="32"/><div class="meta">32px</div></div>
          <div style="text-align:center"><img src="png/tray-template-48.png" width="48" height="48"/><div class="meta">48px</div></div>
        </div>
        <div class="label">macOS 菜单栏 Template / 浅色任务栏（纯黑）</div>
        <div class="meta">png/tray-template-{16,24,32,48}.png</div>
      </div>
      <div class="box">
        <div class="stage dark" style="height:92px;gap:24px;">
          <div style="text-align:center"><img src="png/tray-white-16.png" width="16" height="16"/><div class="meta">16px</div></div>
          <div style="text-align:center"><img src="png/tray-white-24.png" width="24" height="24"/><div class="meta">24px</div></div>
          <div style="text-align:center"><img src="png/tray-white-32.png" width="32" height="32"/><div class="meta">32px</div></div>
          <div style="text-align:center"><img src="png/tray-white-48.png" width="48" height="48"/><div class="meta">48px</div></div>
        </div>
        <div class="label">深色菜单栏 / Windows & Linux 托盘（纯白）</div>
        <div class="meta">png/tray-white-{16,24,32,48}.png</div>
      </div>
    </div>

    <h2>四、品牌色板</h2>
    <div class="row">
      <div class="swatch"><div class="dot" style="background:#0F172A"></div><div><div class="label">Obsidian Base</div><div class="meta">#0F172A · RGB(15, 23, 42)</div></div></div>
      <div class="swatch"><div class="dot" style="background:#6366F1"></div><div><div class="label">OneAgent Indigo</div><div class="meta">#6366F1 · RGB(99, 102, 241)</div></div></div>
      <div class="swatch"><div class="dot" style="background:#4F46E5"></div><div><div class="label">Indigo Light-BG</div><div class="meta">#4F46E5 · RGB(79, 70, 229)</div></div></div>
      <div class="swatch"><div class="dot" style="background:#F8FAFC"></div><div><div class="label">Slate White</div><div class="meta">#F8FAFC · RGB(248, 250, 252)</div></div></div>
    </div>
  </div>
</body>
</html>
"""
(KIT / "index.html").write_text(kit_html, encoding="utf-8")

print("Brand kit generated successfully.")
