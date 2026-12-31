import fs from 'node:fs';
import path from 'node:path';

const STITCH_DIR = path.dirname(new URL(import.meta.url).pathname);
const darkManifest = JSON.parse(fs.readFileSync(path.join(STITCH_DIR, 'manifest.json'), 'utf8'));
const lightManifest = JSON.parse(fs.readFileSync(path.join(STITCH_DIR, 'manifest-light.json'), 'utf8'));

const META = {
  '01-macos-workbench': {
    group: 'os',
    badge: 'V1a · macOS 15+ Native',
    label: 'macOS 原生工作台 (Swift / AppKit + WKWebView)',
    desc: 'Vibrancy 磨砂三灯标题栏 + 固定端口 127.0.0.1 本地桥接层 + 共享 WebView 多线程对话/Diff/终端/审批流工作台。',
  },
  '02-windows11-workbench': {
    group: 'os',
    badge: 'V1b · Windows 11 Native',
    label: 'Windows 11 原生工作台 (WinUI 3 + WebView2)',
    desc: 'Mica 云母背景 + Fluent 2 原生窗口控件 + WebView2 共享核心工作区，与 macOS 共用同一套 Web UI 契约。',
  },
  '03-linux-gtk4-workbench': {
    group: 'os',
    badge: 'V1b · Linux GNOME 47',
    label: 'Linux 原生工作台 (C11 / GTK4 + libadwaita)',
    desc: 'AdwHeaderBar 原生 GNOME 47 主题 + WebKitGTK 6.0 共享工作区，低内存零 Electron 开销。',
  },
  '04-quick-launcher-dnd': {
    group: 'interaction',
    badge: 'Interaction · Menu Bar & DnD',
    label: '系统托盘快捷唤起 + 审批收件箱 + 拖放附件流',
    desc: '薄壳 Option A 原生菜单栏弹窗（仅展示轻量状态与快捷触发），点击一键深链路由至主窗口 WebView 审批/会话。',
  },
  '05-settings-drivers-ssh-mcp': {
    group: 'interaction',
    badge: 'Interaction · Diagnostics & MCP',
    label: '设置中心：内置驱动自检 (Doctor) 与 SSH 远端 MCP 租约',
    desc: '统一管理 claude/codex/gemini 等内置适配器热插槽状态、SQLite+NDJSON 混合存储诊断及 SSH oneagent mcp-stdio 租约。',
  },
  '06-brand-logo-showcase': {
    group: 'brand',
    badge: 'Brand · Visual Identity Board',
    label: 'OneAgent 品牌识别与多端图标规范展板',
    desc: '呈现 Keystone Monogram OA 图标系统、16px 单色托盘适配、macOS/Windows/Linux 应用图标及昼夜配色排版规范。',
  },
};

const darkBySlug = Object.fromEntries((darkManifest.downloaded || []).map((d) => [d.slug, d]));
const lightBySlug = Object.fromEntries((lightManifest.downloaded || []).map((d) => [d.slug, d]));
const slugs = Object.keys(META);

const items = slugs.map((slug) => ({
  slug,
  ...META[slug],
  dark: darkBySlug[slug] || null,
  light: lightBySlug[slug] || null,
}));

const html = `<!doctype html>
<html lang="zh-CN" data-theme="light">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>OneAgent v3.0 — 全端原生原型（白天 / 夜间双主题总览）</title>
  <link rel="icon" type="image/svg+xml" href="../brand/kit/web/favicon.svg" />
  <style>
    :root {
      --bg: #f8fafc;
      --bg-glow-1: rgba(79,70,229,0.08);
      --bg-glow-2: rgba(14,165,233,0.07);
      --surface: #ffffff;
      --surface-2: #f1f5f9;
      --border: #e2e8f0;
      --text: #0f172a;
      --muted: #475569;
      --accent: #4f46e5;
      --badge-bg: rgba(79,70,229,0.09);
      --badge-tx: #4338ca;
      --badge-bd: rgba(79,70,229,0.22);
      --shadow: 0 4px 18px rgba(15,23,42,0.05);
    }
    html[data-theme="dark"] {
      --bg: #0b0d12;
      --bg-glow-1: rgba(99,102,241,0.16);
      --bg-glow-2: rgba(34,211,238,0.10);
      --surface: #131722;
      --surface-2: #1a2030;
      --border: rgba(255,255,255,0.09);
      --text: #eef2ff;
      --muted: #98a2b8;
      --accent: #6366f1;
      --badge-bg: rgba(34,211,238,0.10);
      --badge-tx: #22d3ee;
      --badge-bd: rgba(34,211,238,0.25);
      --shadow: 0 6px 24px rgba(0,0,0,0.35);
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", "Inter", sans-serif;
      background: radial-gradient(1200px 600px at 15% -10%, var(--bg-glow-1), transparent 60%),
                  radial-gradient(900px 500px at 85% 0%, var(--bg-glow-2), transparent 55%),
                  var(--bg);
      color: var(--text);
      line-height: 1.55;
      transition: background .2s ease, color .2s ease;
    }
    .wrap { max-width: 1420px; margin: 0 auto; padding: 32px 28px 72px; }
    header {
      display: flex; flex-wrap: wrap; gap: 18px; align-items: center; justify-content: space-between;
      padding-bottom: 22px; border-bottom: 1px solid var(--border); margin-bottom: 24px;
    }
    .brand { display: flex; align-items: center; gap: 14px; }
    .brand img { width: 46px; height: 46px; border-radius: 11px; }
    h1 { margin: 0; font-size: 22px; font-weight: 650; letter-spacing: -0.02em; }
    .subtitle { margin: 4px 0 0; color: var(--muted); font-size: 13px; }
    .controls { display: flex; gap: 10px; flex-wrap: wrap; align-items: center; }
    .segmented {
      display: inline-flex; background: var(--surface-2); border: 1px solid var(--border);
      border-radius: 10px; padding: 3px; gap: 3px;
    }
    .segmented button {
      border: 0; background: transparent; color: var(--muted); padding: 7px 14px;
      border-radius: 7px; font-size: 13px; font-weight: 560; cursor: pointer;
      transition: all .15s ease;
    }
    .segmented button.active {
      background: var(--surface); color: var(--text); box-shadow: 0 1px 4px rgba(0,0,0,0.12);
    }
    .section-title {
      font-size: 17px; font-weight: 620; margin: 34px 0 16px; display: flex; align-items: center; gap: 10px;
    }
    .section-title span {
      font-size: 12px; color: var(--muted); font-weight: 450;
      padding: 2px 9px; border-radius: 999px; background: var(--surface-2); border: 1px solid var(--border);
    }
    .grid { display: grid; grid-template-columns: repeat(auto-fill, minmax(410px, 1fr)); gap: 20px; }
    .grid.compare-mode { grid-template-columns: 1fr; }
    .card {
      background: var(--surface); border: 1px solid var(--border); border-radius: 14px;
      overflow: hidden; display: flex; flex-direction: column; box-shadow: var(--shadow);
      transition: transform .18s ease, border-color .18s ease;
    }
    .card:hover { transform: translateY(-2px); border-color: var(--accent); }
    .thumb-wrap {
      position: relative; aspect-ratio: 5 / 4; background: var(--surface-2); overflow: hidden; cursor: zoom-in;
      border-bottom: 1px solid var(--border);
    }
    .thumb-wrap img { width: 100%; height: 100%; object-fit: cover; display: block; }
    .compare-thumbs {
      display: grid; grid-template-columns: 1fr 1fr; gap: 1px; background: var(--border);
      border-bottom: 1px solid var(--border);
    }
    .compare-pane { position: relative; aspect-ratio: 5 / 4; overflow: hidden; cursor: zoom-in; background: var(--surface-2); }
    .compare-pane img { width: 100%; height: 100%; object-fit: cover; display: block; }
    .pane-tag {
      position: absolute; left: 10px; top: 10px; font-size: 11px; font-weight: 600;
      padding: 3px 9px; border-radius: 999px; background: rgba(15,23,42,0.78); color: #fff;
      backdrop-filter: blur(6px);
    }
    .zoom-hint {
      position: absolute; right: 10px; bottom: 10px; font-size: 11px;
      background: rgba(15,23,42,0.76); color: #f8fafc; padding: 4px 9px; border-radius: 999px;
      backdrop-filter: blur(6px);
    }
    .card-body { padding: 18px 18px 20px; display: flex; flex-direction: column; flex: 1; }
    .badge {
      display: inline-block; align-self: flex-start; font-size: 11px; font-weight: 560;
      color: var(--badge-tx); background: var(--badge-bg); border: 1px solid var(--badge-bd);
      padding: 2px 9px; border-radius: 999px; margin-bottom: 10px;
    }
    .card h3 { margin: 0 0 8px; font-size: 16px; font-weight: 620; }
    .card p { margin: 0 0 14px; color: var(--muted); font-size: 13px; flex: 1; }
    .actions { display: flex; gap: 8px; flex-wrap: wrap; }
    .btn {
      display: inline-flex; align-items: center; justify-content: center;
      padding: 7px 12px; border-radius: 8px; font-size: 12.5px; font-weight: 560;
      text-decoration: none; transition: opacity .15s ease, background .15s ease;
    }
    .btn.primary { background: var(--accent); color: #fff; }
    .btn.primary:hover { opacity: 0.9; }
    .btn.secondary { background: var(--surface-2); color: var(--text); border: 1px solid var(--border); }
    #lightbox {
      position: fixed; inset: 0; background: rgba(5,7,11,0.92); backdrop-filter: blur(8px);
      display: none; align-items: center; justify-content: center; flex-direction: column;
      padding: 24px; z-index: 999; color: #f8fafc;
    }
    #lightbox.open { display: flex; }
    #lightbox img { max-width: 94vw; max-height: 82vh; border-radius: 10px; border: 1px solid rgba(255,255,255,0.14); }
    .lb-bar {
      width: min(1240px, 94vw); display: flex; justify-content: space-between; align-items: center;
      margin-bottom: 12px; gap: 12px;
    }
    .lb-close {
      background: #1e293b; color: #f8fafc; border: 1px solid rgba(255,255,255,0.15);
      padding: 6px 12px; border-radius: 8px; cursor: pointer; font-size: 12.5px;
    }
  </style>
</head>
<body>
  <div class="wrap">
    <header>
      <div class="brand">
        <img src="../brand/kit/svg/oneagent-app-icon.svg" alt="OneAgent Logo" />
        <div>
          <h1>OneAgent v3.0 — 全端原生原型（白天 / 夜间双主题总览）</h1>
          <p class="subtitle">Google Stitch Project ID: <code>15858536276887798082</code> · 12 套 2560×2048 高清效果图（6 白天 + 6 夜间）与可交互 HTML 原型</p>
        </div>
      </div>
      <div class="controls">
        <div class="segmented" role="tablist">
          <button id="btnLight" class="active" onclick="setMode('light')">☀️ 白天模式 (6)</button>
          <button id="btnDark" onclick="setMode('dark')">🌙 夜间模式 (6)</button>
          <button id="btnCompare" onclick="setMode('compare')">🌓 昼夜并排对比</button>
        </div>
        <a class="btn primary" href="../brand/kit/index.html" target="_blank" rel="noopener">Keystone Monogram 图标套件</a>
        <a class="btn secondary" href="../oneagent-architecture.md" target="_blank" rel="noopener">架构 v3.0</a>
      </div>
    </header>

    <h2 class="section-title">一、三端操作系统原生外壳效果图 <span>macOS 15+ · Windows 11 · Linux GNOME 47</span></h2>
    <div class="grid" id="grid-os"></div>

    <h2 class="section-title">二、核心交互流原型 <span>系统托盘快捷唤起 / 拖放附件 / 驱动自检与 SSH MCP 租约</span></h2>
    <div class="grid" id="grid-interaction"></div>

    <h2 class="section-title">三、品牌识别与 Logo 规范展板 <span>Keystone Monogram OA</span></h2>
    <div class="grid" id="grid-brand"></div>
  </div>

  <div id="lightbox" onclick="if(event.target===this) closeLightbox()">
    <div class="lb-bar">
      <div id="lbTitle" style="font-size:14px;font-weight:600;"></div>
      <div style="display:flex;gap:8px;">
        <a class="btn primary" id="lbHtml" href="#" target="_blank" rel="noopener">打开可交互 HTML</a>
        <button class="lb-close" onclick="closeLightbox()">关闭 (Esc)</button>
      </div>
    </div>
    <img id="lbImg" src="" alt="" />
  </div>

  <script>
    const ITEMS = ${JSON.stringify(items)};
    let currentMode = 'light';

    function esc(s) { return String(s).replace(/'/g, "\\\\'"); }

    function cardHtml(item, mode) {
      if (mode === 'compare') {
        const l = item.light;
        const d = item.dark;
        return \`
          <article class="card">
            <div class="compare-thumbs">
              <div class="compare-pane" onclick="openLightbox('\${l.png}', '\${esc(item.label)} · 白天模式', '\${l.html}')">
                <span class="pane-tag">☀️ 白天模式</span>
                <img src="\${l.png}" alt="\${item.label} 白天模式" loading="lazy" />
              </div>
              <div class="compare-pane" onclick="openLightbox('\${d.png}', '\${esc(item.label)} · 夜间模式', '\${d.html}')">
                <span class="pane-tag">🌙 夜间模式</span>
                <img src="\${d.png}" alt="\${item.label} 夜间模式" loading="lazy" />
              </div>
            </div>
            <div class="card-body">
              <div class="badge">\${item.badge}</div>
              <h3>\${item.label}</h3>
              <p>\${item.desc}</p>
              <div class="actions">
                <a class="btn primary" href="\${l.html}" target="_blank" rel="noopener">☀️ 白天可交互 HTML</a>
                <a class="btn secondary" href="\${l.png}" target="_blank" rel="noopener">☀️ 白天 PNG</a>
                <a class="btn primary" href="\${d.html}" target="_blank" rel="noopener">🌙 夜间可交互 HTML</a>
                <a class="btn secondary" href="\${d.png}" target="_blank" rel="noopener">🌙 夜间 PNG</a>
              </div>
            </div>
          </article>\`;
      }
      const v = mode === 'light' ? item.light : item.dark;
      const tag = mode === 'light' ? '白天模式' : '夜间模式';
      return \`
        <article class="card">
          <div class="thumb-wrap" onclick="openLightbox('\${v.png}', '\${esc(item.label)} · \${tag}', '\${v.html}')">
            <img src="\${v.png}" alt="\${item.label}" loading="lazy" />
            <span class="zoom-hint">点击放大预览</span>
          </div>
          <div class="card-body">
            <div class="badge">\${item.badge} · \${tag}</div>
            <h3>\${item.label}</h3>
            <p>\${item.desc}</p>
            <div class="actions">
              <a class="btn primary" href="\${v.html}" target="_blank" rel="noopener">打开可交互 HTML 原型</a>
              <a class="btn secondary" href="\${v.png}" target="_blank" rel="noopener">查看原始高清 PNG</a>
            </div>
          </div>
        </article>\`;
    }

    function render() {
      const isCompare = currentMode === 'compare';
      for (const grp of ['os', 'interaction', 'brand']) {
        const el = document.getElementById('grid-' + grp);
        el.className = isCompare ? 'grid compare-mode' : 'grid';
        el.innerHTML = ITEMS.filter((x) => x.group === grp).map((x) => cardHtml(x, currentMode)).join('');
      }
    }

    function setMode(mode) {
      currentMode = mode;
      document.documentElement.setAttribute('data-theme', mode === 'dark' ? 'dark' : 'light');
      document.getElementById('btnLight').classList.toggle('active', mode === 'light');
      document.getElementById('btnDark').classList.toggle('active', mode === 'dark');
      document.getElementById('btnCompare').classList.toggle('active', mode === 'compare');
      render();
    }

    function openLightbox(src, title, htmlHref) {
      document.getElementById('lbImg').src = src;
      document.getElementById('lbTitle').textContent = title;
      document.getElementById('lbHtml').href = htmlHref;
      document.getElementById('lightbox').classList.add('open');
    }
    function closeLightbox() { document.getElementById('lightbox').classList.remove('open'); }
    document.addEventListener('keydown', (e) => { if (e.key === 'Escape') closeLightbox(); });

    render();
  </script>
</body>
</html>`;

fs.writeFileSync(path.join(STITCH_DIR, 'index.html'), html, 'utf8');
console.log('Generated dual-theme gallery index.html successfully.');
