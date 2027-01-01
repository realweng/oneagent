import fs from 'node:fs';
import path from 'node:path';
import os from 'node:os';
import { createRequire } from 'node:module';

const require = createRequire(import.meta.url);
const YAML = require(process.env.STITCH_YAML_MODULE || 'yaml');

const STITCH_DIR = path.dirname(new URL(import.meta.url).pathname);
const MANIFEST_PATH = path.join(STITCH_DIR, 'manifest.json');
const CONFIG_PATH = path.join(os.homedir(), '.config/gemini-use/config.yaml');

const cfg = YAML.parse(fs.readFileSync(CONFIG_PATH, 'utf8'));
const stitchCfg = cfg?.mcpServers?.stitch || {};
const authHeaders = stitchCfg.headers || {};

const manifest = JSON.parse(fs.readFileSync(MANIFEST_PATH, 'utf8'));

function findScreenObj(result) {
  const comps = result?.raw?.outputComponents || [];
  for (const c of comps) {
    if (c?.design?.screens?.length) {
      return c.design.screens[0];
    }
  }
  return null;
}

async function downloadFile(url, outPath) {
  let res = await fetch(url, { headers: authHeaders, redirect: 'follow' });
  if (!res.ok) {
    res = await fetch(url, { redirect: 'follow' });
  }
  if (!res.ok) {
    throw new Error(`HTTP ${res.status} for ${path.basename(outPath)}`);
  }
  let buf = Buffer.from(await res.arrayBuffer());
  // Stitch :download endpoints wrap PNG (base64) and HTML (string) inside JSON { dataString }
  if (buf.length > 0 && buf.toString('utf8', 0, 16).trimStart().startsWith('{')) {
    try {
      const obj = JSON.parse(buf.toString('utf8'));
      if (typeof obj?.dataString === 'string') {
        buf = outPath.endsWith('.png')
          ? Buffer.from(obj.dataString, 'base64')
          : Buffer.from(obj.dataString, 'utf8');
      }
    } catch {
      // keep raw buffer if not a JSON envelope
    }
  }
  fs.writeFileSync(outPath, buf);
  return buf.length;
}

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
    desc: 'AdwHeaderBar 原生 GNOME 47 深色主题 + WebKitGTK 6.0 共享工作区，低内存零 Electron 开销。',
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
    desc: '汇聚 Concept A（汇流单核）图标系统、16px 单色托盘适配、macOS/Windows/Linux 应用图标及深浅色排版规范。',
  },
};

const downloaded = await Promise.all((manifest.results || []).map(async (r, i) => {
  const screen = findScreenObj(r);
  if (!screen) {
    console.error(`Missing screen object for index ${i} (${r.id || r.slug || r.name})`);
    return null;
  }
  const slug = r.id || r.slug || r.name || `screen-${String(i + 1).padStart(2, '0')}`;
  const pngName = `${slug}.png`;
  const htmlName = `${slug}.html`;
  const pngPath = path.join(STITCH_DIR, pngName);
  const htmlPath = path.join(STITCH_DIR, htmlName);
  const pngUrl = screen?.screenshot?.downloadUrl;
  const htmlUrl = screen?.htmlCode?.downloadUrl;

  let pngBytes = fs.existsSync(pngPath) ? fs.statSync(pngPath).size : 0;
  let htmlBytes = fs.existsSync(htmlPath) ? fs.statSync(htmlPath).size : 0;
  await Promise.all([
    (!pngBytes && pngUrl) ? downloadFile(pngUrl, pngPath).then((n) => { pngBytes = n; }) : Promise.resolve(),
    (!htmlBytes && htmlUrl) ? downloadFile(htmlUrl, htmlPath).then((n) => { htmlBytes = n; }) : Promise.resolve(),
  ]);
  console.log(`Ready ${slug}: PNG=${pngBytes} bytes, HTML=${htmlBytes} bytes`);
  return {
    slug,
    screenId: screen.id,
    title: screen.title || r.title || slug,
    width: screen.width,
    height: screen.height,
    png: pngName,
    pngBytes,
    html: htmlName,
    htmlBytes,
  };
})).then((arr) => arr.filter(Boolean));

manifest.downloaded = downloaded;
fs.writeFileSync(MANIFEST_PATH, JSON.stringify(manifest, null, 2));

function renderCard(item) {
  const m = META[item.slug] || { badge: 'Screen', label: item.title, desc: '' };
  return `
    <article class="card">
      <div class="thumb-wrap" onclick="openLightbox('${item.png}', '${m.label.replace(/'/g, "\\'")}', '${item.html}')">
        <img src="${item.png}" alt="${m.label}" loading="lazy" />
        <span class="zoom-hint">点击放大预览</span>
      </div>
      <div class="card-body">
        <div class="badge">${m.badge}</div>
        <h3>${m.label}</h3>
        <p>${m.desc}</p>
        <div class="meta-row">
          <span>${item.width || 2560}×${item.height || 2048}</span>
          <span>ID: <code>${(item.screenId || '').slice(0, 10)}</code></span>
        </div>
        <div class="actions">
          <a class="btn primary" href="${item.html}" target="_blank" rel="noopener">打开可交互 HTML 原型</a>
          <a class="btn secondary" href="${item.png}" target="_blank" rel="noopener">查看原始高清 PNG</a>
        </div>
      </div>
    </article>`;
}

const osCards = downloaded.filter((d) => (META[d.slug]?.group || 'os') === 'os').map(renderCard).join('\n');
const interactionCards = downloaded.filter((d) => META[d.slug]?.group === 'interaction').map(renderCard).join('\n');
const brandCards = downloaded.filter((d) => META[d.slug]?.group === 'brand').map(renderCard).join('\n');

const galleryHtml = `<!doctype html>
<html lang="zh-CN">
<head>
  <meta charset="utf-8" />
  <meta name="viewport" content="width=device-width, initial-scale=1" />
  <title>OneAgent v3.0 — Stitch 全端原型与品牌视觉总览</title>
  <style>
    :root {
      --bg: #0b0d12;
      --surface: #131722;
      --surface-2: #1a2030;
      --border: rgba(255, 255, 255, 0.09);
      --text: #eef2ff;
      --muted: #98a2b8;
      --accent: #6366f1;
      --accent-2: #22d3ee;
    }
    * { box-sizing: border-box; }
    body {
      margin: 0;
      font-family: -apple-system, BlinkMacSystemFont, "SF Pro Text", "Segoe UI", "Inter", sans-serif;
      background: radial-gradient(1200px 600px at 15% -10%, rgba(99,102,241,0.16), transparent 60%),
                  radial-gradient(900px 500px at 85% 0%, rgba(34,211,238,0.10), transparent 55%),
                  var(--bg);
      color: var(--text);
      line-height: 1.55;
    }
    .wrap { max-width: 1380px; margin: 0 auto; padding: 36px 28px 72px; }
    header {
      display: flex; flex-wrap: wrap; gap: 20px; align-items: center; justify-content: space-between;
      padding-bottom: 24px; border-bottom: 1px solid var(--border); margin-bottom: 32px;
    }
    .brand { display: flex; align-items: center; gap: 14px; }
    .brand img { width: 44px; height: 44px; border-radius: 10px; }
    h1 { margin: 0; font-size: 24px; font-weight: 650; letter-spacing: -0.02em; }
    .subtitle { margin: 4px 0 0; color: var(--muted); font-size: 13.5px; }
    .top-links { display: flex; gap: 10px; flex-wrap: wrap; }
    .section-title {
      font-size: 17px; font-weight: 600; margin: 36px 0 16px; display: flex; align-items: center; gap: 10px;
    }
    .section-title span {
      font-size: 12px; color: var(--muted); font-weight: 400;
      padding: 2px 8px; border-radius: 999px; background: var(--surface-2); border: 1px solid var(--border);
    }
    .grid {
      display: grid; grid-template-columns: repeat(auto-fill, minmax(390px, 1fr)); gap: 20px;
    }
    .card {
      background: var(--surface); border: 1px solid var(--border); border-radius: 14px;
      overflow: hidden; display: flex; flex-direction: column;
      transition: transform .18s ease, border-color .18s ease;
    }
    .card:hover { transform: translateY(-2px); border-color: rgba(99,102,241,0.45); }
    .thumb-wrap {
      position: relative; aspect-ratio: 5 / 4; background: #090b10; overflow: hidden; cursor: zoom-in;
      border-bottom: 1px solid var(--border);
    }
    .thumb-wrap img { width: 100%; height: 100%; object-fit: cover; display: block; }
    .zoom-hint {
      position: absolute; right: 10px; bottom: 10px; font-size: 11px;
      background: rgba(11,13,18,0.78); color: #e2e8f0; padding: 4px 9px; border-radius: 999px;
      border: 1px solid rgba(255,255,255,0.14); backdrop-filter: blur(6px);
    }
    .card-body { padding: 18px 18px 20px; display: flex; flex-direction: column; flex: 1; }
    .badge {
      display: inline-block; align-self: flex-start; font-size: 11px; font-weight: 550;
      color: var(--accent-2); background: rgba(34,211,238,0.10); border: 1px solid rgba(34,211,238,0.25);
      padding: 2px 9px; border-radius: 999px; margin-bottom: 10px;
    }
    .card h3 { margin: 0 0 8px; font-size: 16px; font-weight: 600; }
    .card p { margin: 0 0 14px; color: var(--muted); font-size: 13px; flex: 1; }
    .meta-row {
      display: flex; justify-content: space-between; font-size: 11.5px; color: #7c879e;
      margin-bottom: 14px;
    }
    .actions { display: flex; gap: 10px; flex-wrap: wrap; }
    .btn {
      display: inline-flex; align-items: center; justify-content: center;
      padding: 8px 13px; border-radius: 9px; font-size: 12.5px; font-weight: 550;
      text-decoration: none; transition: opacity .15s ease, background .15s ease;
    }
    .btn.primary { background: var(--accent); color: #fff; }
    .btn.primary:hover { opacity: 0.9; }
    .btn.secondary { background: var(--surface-2); color: var(--text); border: 1px solid var(--border); }
    .btn.secondary:hover { background: #222a3e; }
    #lightbox {
      position: fixed; inset: 0; background: rgba(5,7,11,0.90); backdrop-filter: blur(8px);
      display: none; align-items: center; justify-content: center; flex-direction: column;
      padding: 24px; z-index: 999;
    }
    #lightbox.open { display: flex; }
    #lightbox img { max-width: 94vw; max-height: 82vh; border-radius: 10px; border: 1px solid var(--border); }
    .lb-bar {
      width: min(1200px, 94vw); display: flex; justify-content: space-between; align-items: center;
      margin-bottom: 12px; gap: 12px;
    }
    .lb-title { font-size: 14px; font-weight: 600; }
    .lb-close {
      background: var(--surface-2); color: var(--text); border: 1px solid var(--border);
      padding: 6px 12px; border-radius: 8px; cursor: pointer; font-size: 12.5px;
    }
  </style>
</head>
<body>
  <div class="wrap">
    <header>
      <div class="brand">
        <img src="../brand/logo-concept-a-convergent.svg" alt="OneAgent Logo" />
        <div>
          <h1>OneAgent v3.0 — 全端原生原型与品牌视觉总览</h1>
          <p class="subtitle">Google Stitch Project ID: <code>15858536276887798082</code> · 6 套 2560×2048 高清效果图 + 可交互 HTML 原型 + 3 套几何矢量 Logo 提案</p>
        </div>
      </div>
      <div class="top-links">
        <a class="btn primary" href="../brand/logo-concepts-preview.html" target="_blank" rel="noopener">查看 3 套 Logo 矢量对比与 16px 托盘测试</a>
        <a class="btn secondary" href="../oneagent-architecture.md" target="_blank" rel="noopener">架构设计 v3.0</a>
      </div>
    </header>

    <h2 class="section-title">一、三端操作系统原生外壳效果图 <span>macOS 15+ · Windows 11 · Linux GNOME 47</span></h2>
    <div class="grid">${osCards}</div>

    <h2 class="section-title">二、核心交互流原型 <span>系统托盘快捷唤起 / 拖放附件 / 驱动自检与 SSH MCP 租约</span></h2>
    <div class="grid">${interactionCards}</div>

    <h2 class="section-title">三、品牌识别与 Logo 规范展板 <span>Stitch Brand Board</span></h2>
    <div class="grid">${brandCards}</div>
  </div>

  <div id="lightbox" onclick="if(event.target===this) closeLightbox()">
    <div class="lb-bar">
      <div class="lb-title" id="lbTitle"></div>
      <div style="display:flex;gap:8px;">
        <a class="btn primary" id="lbHtml" href="#" target="_blank" rel="noopener">打开可交互 HTML</a>
        <button class="lb-close" onclick="closeLightbox()">关闭 (Esc)</button>
      </div>
    </div>
    <img id="lbImg" src="" alt="" />
  </div>

  <script>
    function openLightbox(src, title, htmlHref) {
      document.getElementById('lbImg').src = src;
      document.getElementById('lbTitle').textContent = title;
      document.getElementById('lbHtml').href = htmlHref;
      document.getElementById('lightbox').classList.add('open');
    }
    function closeLightbox() {
      document.getElementById('lightbox').classList.remove('open');
    }
    document.addEventListener('keydown', (e) => { if (e.key === 'Escape') closeLightbox(); });
  </script>
</body>
</html>`;

fs.writeFileSync(path.join(STITCH_DIR, 'index.html'), galleryHtml);
console.log(`Done. Generated index.html with ${downloaded.length} screens.`);
