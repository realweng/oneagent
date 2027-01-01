import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const PROJECT_ID = '15858536276887798082';
const STITCH_DIR = path.dirname(new URL(import.meta.url).pathname);
const LIGHT_DIR = path.join(STITCH_DIR, 'light');
fs.mkdirSync(LIGHT_DIR, { recursive: true });

async function findStitchConfig() {
  const yamlModPath = process.env.STITCH_YAML_MODULE || 'yaml';
  const { parse: parseYaml } = await import(yamlModPath);
  const candidates = [
    path.join(os.homedir(), '.config', 'gemini-use', 'config.yaml'),
    path.join(os.homedir(), '.config', 'gemini-use', 'config.yml'),
    path.join(os.homedir(), '.gemini-use', 'config.yaml'),
    path.join(os.homedir(), '.gemini-use', 'config.yml'),
  ];
  for (const file of candidates) {
    if (!fs.existsSync(file)) continue;
    const raw = parseYaml(fs.readFileSync(file, 'utf8'));
    const stitch = raw?.mcpServers?.stitch;
    if (stitch && typeof stitch.url === 'string') {
      return stitch;
    }
  }
  throw new Error('Could not locate mcpServers.stitch in ~/.config/gemini-use/config.yaml');
}

class StitchMcpClient {
  constructor(cfg) {
    this.url = cfg.url;
    this.headers = { ...(cfg.headers || {}) };
    if (cfg.apiKey && !this.headers['X-Goog-Api-Key'] && !this.headers['Authorization']) {
      this.headers['X-Goog-Api-Key'] = cfg.apiKey;
    }
    this.sessionId = null;
    this.nextId = 1;
  }

  async rpc(method, params, timeoutMs = 240000) {
    const id = this.nextId++;
    const headers = {
      'Content-Type': 'application/json',
      'Accept': 'application/json, text/event-stream',
      ...this.headers,
    };
    if (this.sessionId) headers['mcp-session-id'] = this.sessionId;

    const controller = new AbortController();
    const timer = setTimeout(() => controller.abort(), timeoutMs);
    try {
      const res = await fetch(this.url, {
        method: 'POST',
        headers,
        body: JSON.stringify({ jsonrpc: '2.0', id, method, params }),
        signal: controller.signal,
      });
      const sid = res.headers.get('mcp-session-id');
      if (sid) this.sessionId = sid;
      if (!res.ok) {
        const text = await res.text();
        throw new Error(`HTTP ${res.status}: ${text.slice(0, 400)}`);
      }
      const ct = res.headers.get('content-type') || '';
      if (ct.includes('text/event-stream')) {
        const text = await res.text();
        let lastJson = null;
        for (const line of text.split('\n')) {
          if (line.startsWith('data:')) {
            const payload = line.slice(5).trim();
            if (!payload || payload === '[DONE]') continue;
            try {
              const parsed = JSON.parse(payload);
              if (parsed.id === id || parsed.result || parsed.error) lastJson = parsed;
            } catch {}
          }
        }
        if (!lastJson) throw new Error('Empty SSE stream from Stitch MCP');
        if (lastJson.error) throw new Error(JSON.stringify(lastJson.error));
        return lastJson.result;
      } else {
        const data = await res.json();
        if (data.error) throw new Error(JSON.stringify(data.error));
        return data.result;
      }
    } finally {
      clearTimeout(timer);
    }
  }

  async init() {
    await this.rpc('initialize', {
      protocolVersion: '2024-11-05',
      capabilities: {},
      clientInfo: { name: 'oneagent-stitch-light-runner', version: '1.0.0' },
    }, 30000);
  }

  async callTool(name, args, timeoutMs = 240000) {
    const result = await this.rpc('tools/call', { name, arguments: args }, timeoutMs);
    if (result?.isError) {
      throw new Error(JSON.stringify(result.content || result));
    }
    const textPart = result?.content?.find((c) => c.type === 'text')?.text;
    if (textPart) {
      try {
        return JSON.parse(textPart);
      } catch {
        return { text: textPart };
      }
    }
    return result;
  }
}

const LIGHT_SCREENS = [
  {
    slug: '01-macos-workbench',
    label: 'macOS 15+ 原生工作台 — 白天模式 (Swift / AppKit + WKWebView)',
    prompt:
      'LIGHT MODE / DAYLIGHT THEME macOS 15 Sequoia native desktop application UI for OneAgent, a local-first multi-agent coding workbench. Bright, crisp daylight palette: translucent light vibrancy sidebar (#F1F5F9), pure white main canvas (#FFFFFF), ultra-clean 1px borders (#E2E8F0), deep obsidian text (#0F172A), secondary slate text (#475569), and OneAgent Indigo accent (#4F46E5). Authentic macOS window frame with traffic light buttons (red/yellow/green) on top-left and minimalist Keystone Monogram OA icon (dark O ring with indigo A apex), SF Pro and SF Mono typography. Three-pane developer workbench layout: Left sidebar (250px) showing Projects ("oneagent", "demo-app") and parallel Threads with agent badges (Claude Code, Codex, Kimi CLI), Git worktree branch pills ("wt/auth-refactor", "wt/review-module-a"), capability badges ("Enforced by OneAgent" vs "Delegated to CLI"), and Approval Inbox tab with badge (2). Center main pane showing a streaming multi-agent coding conversation with light-theme syntax-highlighted Go code blocks on #F8FAFC surface, collapsible tool-call timeline, and an inline non-blocking Permission Approval Card ("Allow shell command: go test -race ./internal/..." with 45s TTL countdown, indigo "Approve" button and clean outline "Deny" button). Right collapsible split pane showing a clean light-theme side-by-side Git Diff (soft green #DCFCE7 additions, soft red #FEE2E2 deletions) with an inline review comment and a compact bottom light-mode xterm.js terminal running oneagent daemon logs. Airy, ultra-sharp daylight developer craft inspired by Linear Light and native macOS apps.',
  },
  {
    slug: '02-windows11-workbench',
    label: 'Windows 11 原生工作台 — 白天模式 (WinUI 3 + WebView2 / Mica Light)',
    prompt:
      'LIGHT MODE / DAYLIGHT THEME Windows 11 native desktop application UI for OneAgent, a local-first multi-agent coding workbench. Authentic Windows 11 Mica Light chrome (#F3F4F6) with top-right minimize, maximize, and close buttons, subtle Fluent Design 2 rounded cards on pure white (#FFFFFF) with crisp 1px borders (#E5E7EB), deep slate text (#0F172A), and OneAgent Indigo accent (#4F46E5), Segoe UI Variable and Cascadia Code typography. Uses the exact same shared webview-ui interior as macOS to demonstrate cross-platform consistency: Left sidebar with Projects, parallel Agent Threads (Claude Code, Codex, Kimi CLI), and Git worktree pills. Main workspace focused on Code Diff Review & Terminal Verification: Top diff header showing branch "wt/worktree-mutex" with "+142 -28" stats, indigo "Merge Worktree" and neutral "Cleanup" action buttons; crisp daylight syntax-highlighted split Git Diff with soft green/red line highlights and an anchored inline review comment thread; bottom resizable light-theme xterm.js integrated terminal running "go test -race ./internal/orchestrator/..." with emerald PASS output and active PTY indicator. Precision daylight Windows 11 native developer workbench.',
  },
  {
    slug: '03-linux-gtk4-workbench',
    label: 'Linux GNOME 47 原生工作台 — 白天模式 (C11 / GTK4 + libadwaita)',
    prompt:
      'LIGHT MODE / DAYLIGHT THEME Linux GNOME 47 GTK4 libadwaita native desktop application UI for OneAgent, a local-first multi-agent coding workbench. Authentic libadwaita light headerbar (#FAFAFA) with flat pill controls and a single circular close button on top-right, crisp pure white workspace (#FFFFFF), light gray sidebar (#F4F4F5), 1px borders (#E4E4E7), Inter and JetBrains Mono typography, OneAgent Indigo (#4F46E5) and Emerald (#059669) accents. Uses the same shared webview-ui interior: Left sidebar with Projects, parallel Threads, and "Approvals (3)" selected. Main workspace showing the Asynchronous Approval Inbox & Diagnostics DAG: Top section displays pending Fail-Closed permission requests from local worktrees and an SSH remote MCP dispatch ("ssh host oneagent mcp-stdio", trace_id, depth 1/2, 38s TTL countdown bar, target path check, Approve / Deny buttons) on crisp white elevated cards. Bottom section displays a clean daylight W3C trace orchestration DAG visualizing Root Prompt -> parallel Claude Code & Codex sub-agent runs -> isolated Sandboxed HTML Preview badge. Clean native Linux GNOME daylight workstation aesthetic.',
  },
  {
    slug: '04-quick-launcher-dnd',
    label: '菜单栏快捷唤起与拖放附件流 — 白天模式 (CUJ 2)',
    prompt:
      'LIGHT MODE / DAYLIGHT THEME macOS 15 menu bar floating quick-input popover panel for OneAgent (Spotlight / PopAgent style), floating below a bright macOS daylight top menu bar showing the minimalist black monochrome OneAgent Keystone OA tray icon against a soft sunlit desktop wallpaper blur. Crisp frosted white vibrancy card (520px wide, rounded-2xl, subtle shadow, 1px #E2E8F0 border) with: Header showing OneAgent Keystone OA logo mark, active agent selector pill ("Claude Code · Enforced"), workspace selector ("~/workspace/toy/oneagent"), and "Expand to Workbench" button. Drag-and-drop attachment bar showing two attached chips on #F8FAFC surface: "stacktrace-error.png" (thumbnail preview) and "ipc_server.go" (code chip) with a subtle indigo dashed drop-zone highlight. Prompt input box ("Analyze this race condition and propose a fix in a new worktree"). Bottom live streaming answer preview with light-theme syntax-highlighted Go snippet and status footer ("127.0.0.1 loopback bridge · connected"). Ultra-clean, lightweight daylight native utility feel.',
  },
  {
    slug: '05-settings-drivers-ssh-mcp',
    label: '设置中心：驱动自检与 SSH MCP 租约 — 白天模式 (CUJ 3)',
    prompt:
      'LIGHT MODE / DAYLIGHT THEME desktop Settings & Diagnostics screen inside OneAgent (macOS 15 bright daylight palette: #F8FAFC canvas, pure white #FFFFFF cards with 1px #E2E8F0 borders, deep slate text #0F172A, OneAgent Indigo #4F46E5 and Emerald #059669 accents). Left settings navigation: General, Appearance (Light Mode active), CLI Drivers, Outbound MCP, SSH Remote Leases, Diagnostics. Main panel split into two crisp white cards: (1) "Tier-1 CLI Drivers & Doctor" table listing Claude Code (internal adapter, Ready, v1.0.x, "Enforced by OneAgent"), Codex (internal adapter, Ready, "Enforced by OneAgent"), Kimi CLI (native ACP v1, Ready, "Enforced by OneAgent"), and editable custom ACP profiles (agy, pi, dsh) with an indigo "Run Doctor" button; (2) "SSH Remote MCP Leases (oneagent mcp-stdio)" section showing issued mcp_lease_token entries with repo path scope, max_depth=2, max_turns=50, approval_ttl=45s, read_only toggle, and "Issue Token" / "Revoke" buttons. Zero clutter, Apple-grade daylight clarity.',
  },
  {
    slug: '06-brand-logo-showcase',
    label: '品牌识别与多端图标规范展板 — 白天模式 (Keystone Monogram OA)',
    prompt:
      'LIGHT MODE / DAYLIGHT EDITORIAL brand identity presentation board for OneAgent (local-first cross-platform multi-agent desktop workbench) on a crisp gallery-white canvas (#F8FAFC) with pure white Swiss grid cards (#FFFFFF, 1px #E2E8F0 borders). Showcases the finalized minimalist geometric app icon "Keystone Monogram OA": a bold circular O ring enclosing a sharp geometric A apex with a clean central dot, rendered in Obsidian (#0F172A), OneAgent Indigo (#4F46E5 / #6366F1), and Slate White (#F8FAFC) — zero AI sparkles or robot cliches. Layout includes: Top hero horizontal lockup ("OneAgent" in geometric sans-serif alongside the Keystone OA icon on light and dark comparison tiles); Middle row showing clearspace geometry grid, color palette swatches (#0F172A, #4F46E5, #6366F1, #F8FAFC), and 16px/24px/32px monochrome black tray icon legibility strip; Bottom row showing daylight 3-OS integration mockups: macOS light Dock + black menu bar template icon, Windows 11 light taskbar + tray icon, and Linux GNOME light dash + top bar symbolic indicator. Editorial Swiss design studio quality.',
  },
];

function findScreenObj(raw) {
  const comps = raw?.outputComponents || [];
  for (const c of comps) {
    if (c?.design?.screens?.length) return c.design.screens[0];
  }
  return null;
}

async function downloadAndUnwrap(url, authHeaders, outPath) {
  let res = await fetch(url, { headers: authHeaders, redirect: 'follow' });
  if (!res.ok) res = await fetch(url, { redirect: 'follow' });
  if (!res.ok) throw new Error(`HTTP ${res.status} for ${path.basename(outPath)}`);
  let buf = Buffer.from(await res.arrayBuffer());
  if (buf.length > 0 && buf.toString('utf8', 0, 16).trimStart().startsWith('{')) {
    try {
      const obj = JSON.parse(buf.toString('utf8'));
      if (typeof obj?.dataString === 'string') {
        buf = outPath.endsWith('.png')
          ? Buffer.from(obj.dataString, 'base64')
          : Buffer.from(obj.dataString, 'utf8');
      }
    } catch {}
  }
  fs.writeFileSync(outPath, buf);
  return buf.length;
}

async function main() {
  const cfg = await findStitchConfig();
  const client = new StitchMcpClient(cfg);
  await client.init();
  console.log('[stitch-light] initialized MCP session');

  const results = [];
  const downloaded = [];

  // Run in 2 batches of 3 for speed
  for (let i = 0; i < LIGHT_SCREENS.length; i += 3) {
    const batch = LIGHT_SCREENS.slice(i, i + 3);
    const batchResults = await Promise.all(
      batch.map(async (s) => {
        console.log(`[stitch-light] generating ${s.slug}...`);
        const t0 = Date.now();
        try {
          const res = await client.callTool(
            'generate_screen_from_text',
            {
              projectId: PROJECT_ID,
              prompt: s.prompt,
              deviceType: 'DESKTOP',
            },
            240000
          );
          const sec = ((Date.now() - t0) / 1000).toFixed(1);
          console.log(`[stitch-light] generated ${s.slug} in ${sec}s`);
          const screen = findScreenObj(res);
          let pngBytes = 0;
          let htmlBytes = 0;
          if (screen?.screenshot?.downloadUrl) {
            pngBytes = await downloadAndUnwrap(
              screen.screenshot.downloadUrl,
              client.headers,
              path.join(LIGHT_DIR, `${s.slug}.png`)
            );
          }
          if (screen?.htmlCode?.downloadUrl) {
            htmlBytes = await downloadAndUnwrap(
              screen.htmlCode.downloadUrl,
              client.headers,
              path.join(LIGHT_DIR, `${s.slug}.html`)
            );
          }
          console.log(`[stitch-light] saved ${s.slug}: PNG=${pngBytes}B, HTML=${htmlBytes}B`);
          downloaded.push({
            slug: s.slug,
            screenId: screen?.id || '',
            title: screen?.title || s.label,
            width: screen?.width || 2560,
            height: screen?.height || 2048,
            png: `light/${s.slug}.png`,
            pngBytes,
            html: `light/${s.slug}.html`,
            htmlBytes,
          });
          return { slug: s.slug, label: s.label, ok: true, sec, raw: res };
        } catch (err) {
          console.error(`[stitch-light] FAILED ${s.slug}: ${err.message}`);
          return { slug: s.slug, label: s.label, ok: false, error: err.message };
        }
      })
    );
    results.push(...batchResults);
  }

  // Sort downloaded in original slug order
  downloaded.sort((a, b) => a.slug.localeCompare(b.slug));
  fs.writeFileSync(
    path.join(STITCH_DIR, 'manifest-light.json'),
    JSON.stringify({ projectId: PROJECT_ID, theme: 'light', results, downloaded }, null, 2)
  );
  console.log(`[stitch-light] ALL DONE! (${downloaded.length}/6 screens ready)`);
}

main().catch((err) => {
  console.error('[stitch-light] FATAL:', err.message);
  process.exit(1);
});
