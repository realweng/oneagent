import fs from 'node:fs';
import os from 'node:os';
import path from 'node:path';

const PROJECT_ID = '15858536276887798082';
const OUT_DIR = path.dirname(new URL(import.meta.url).pathname);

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
      clientInfo: { name: 'oneagent-stitch-runner', version: '1.0.0' },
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

const SCREENS = [
  {
    slug: '01-macos-workbench',
    label: 'macOS 15+ Sequoia Native Workbench (Main Chat + Parallel Worktrees + Approval)',
    prompt:
      'macOS 15 Sequoia native desktop application UI for OneAgent, a local-first multi-agent coding workbench. Authentic macOS window frame with traffic light buttons (red/yellow/green) on the top-left, subtle dark slate vibrancy (#0F172A / #111827) with crisp 1px borders (#1E293B) and sky-blue accent (#38BDF8), SF Pro and SF Mono typography. Three-pane developer workbench layout: Left sidebar (250px) showing Projects ("oneagent", "demo-app") and parallel Threads with agent badges (Claude Code, Codex, Kimi CLI), Git worktree branch pills ("wt/auth-refactor", "wt/review-module-a"), capability badges ("Enforced by OneAgent" vs "Delegated to CLI"), and an Approval Inbox tab with badge (2). Center main pane showing a streaming multi-agent coding conversation with clean Markdown code blocks, collapsible tool-call timeline, and an inline non-blocking Permission Approval Card ("Allow shell command: go test -race ./internal/..." with 45s TTL countdown, primary "Approve" button and secondary "Deny" button). Right collapsible split pane showing a clean side-by-side Git Diff with an inline review comment and a compact bottom xterm.js terminal running oneagent daemon logs. Calm, ultra-sharp native developer craft inspired by Linear, Ghostty, and T3 Code.',
  },
  {
    slug: '02-windows11-workbench',
    label: 'Windows 11 Native Workbench (Mica Chrome + Diff Review + xterm.js Terminal)',
    prompt:
      'Windows 11 native desktop application UI for OneAgent, a local-first multi-agent coding workbench. Authentic Windows 11 Mica dark window chrome with top-right minimize, maximize, and close buttons, subtle Fluent Design rounded corners, Segoe UI Variable and Cascadia Code typography, dark graphite surface (#111827) with crisp 1px borders and sky-blue accent (#38BDF8). Uses the exact same shared webview-ui interior as macOS to demonstrate cross-platform consistency: Left sidebar with Projects, parallel Agent Threads (Claude Code, Codex, Kimi CLI), and Git worktree pills. Main workspace focused on Code Diff Review & Terminal Verification: Top diff header showing branch "wt/worktree-mutex" with "+142 -28" stats, "Merge Worktree" and "Cleanup" action buttons; clean syntax-highlighted split Git Diff with an anchored inline review comment thread; bottom resizable xterm.js integrated terminal running "go test -race ./internal/orchestrator/..." with green PASS output and active PTY indicator. Precision Windows 11 native developer workbench aesthetic.',
  },
  {
    slug: '03-linux-gtk4-workbench',
    label: 'Linux GNOME 47 GTK4 libadwaita Workbench (Approval Inbox + Trace DAG)',
    prompt:
      'Linux GNOME 47 GTK4 libadwaita native desktop application UI for OneAgent, a local-first multi-agent coding workbench. Authentic libadwaita dark headerbar (#1E1E24) with flat pill controls and a single circular close button on the top-right, Inter and JetBrains Mono typography, dark charcoal workspace (#111318) with sky-blue (#38BDF8) and emerald (#10B981) accents. Uses the same shared webview-ui interior: Left sidebar with Projects, parallel Threads, and "Approvals (3)" selected. Main workspace showing the Asynchronous Approval Inbox & Diagnostics DAG: Top section displays pending Fail-Closed permission requests from local worktrees and an SSH remote MCP dispatch ("ssh host oneagent mcp-stdio", trace_id, depth 1/2, 38s TTL countdown bar, target path check, Approve / Deny buttons). Bottom section displays a clean W3C trace orchestration DAG visualizing Root Prompt -> parallel Claude Code & Codex sub-agent runs -> isolated Sandboxed HTML Preview badge. Clean, native Linux GNOME workstation aesthetic.',
  },
  {
    slug: '04-quick-launcher-dnd',
    label: 'Menu Bar / System Tray Quick Launcher & File Drag-Drop (CUJ 2)',
    prompt:
      'macOS 15 menu bar floating quick-input popover panel for OneAgent (Spotlight / PopAgent style), floating below a sleek macOS top menu bar showing the minimalist OneAgent monochrome tray icon. Dark translucent vibrancy card (520px wide, rounded-2xl, crisp 1px border) with: Header showing OneAgent logo mark, active agent selector pill ("Claude Code · Enforced"), workspace selector ("~/workspace/toy/oneagent"), and "Expand to Workbench" button. Drag-and-drop attachment bar showing two attached chips: "stacktrace-error.png" (thumbnail preview) and "ipc_server.go" (code chip) with a subtle dashed drop-zone highlight. Prompt input box ("Analyze this race condition and propose a fix in a new worktree"). Bottom live streaming answer preview with syntax-highlighted Go snippet and status footer ("127.0.0.1 loopback bridge · connected"). Ultra-clean, lightweight native utility feel.',
  },
  {
    slug: '05-settings-drivers-ssh-mcp',
    label: 'Settings, Tier-1 CLI Driver Doctor & SSH Remote MCP Leases (CUJ 3)',
    prompt:
      'Clean desktop Settings & Diagnostics screen inside OneAgent (macOS 15 dark slate theme, #0F172A, sky-blue #38BDF8 and emerald #10B981 accents). Left settings navigation: General, Appearance, CLI Drivers, Outbound MCP, SSH Remote Leases, Diagnostics. Main panel split into two clean cards: (1) "Tier-1 CLI Drivers & Doctor" table listing Claude Code (internal adapter, Ready, v1.0.x, "Enforced by OneAgent"), Codex (internal adapter, Ready, "Enforced by OneAgent"), Kimi CLI (native ACP v1, Ready, "Enforced by OneAgent"), and editable custom ACP profiles (agy, pi, dsh) with a "Run Doctor" button; (2) "SSH Remote MCP Leases (oneagent mcp-stdio)" section showing issued mcp_lease_token entries with repo path scope, max_depth=2, max_turns=50, approval_ttl=45s, read_only toggle, and "Issue Token" / "Revoke" buttons. Zero clutter, developer-grade clarity.',
  },
  {
    slug: '06-brand-logo-showcase',
    label: 'OneAgent Brand Identity & 3-OS Icon System Showcase',
    prompt:
      'Clean brand identity presentation board for OneAgent (local-first cross-platform multi-agent desktop workbench) on a deep obsidian canvas (#090D16). Showcases a minimalist geometric app icon: three clean parallel worktree lines converging into one bold precision ring in crisp white and sky-blue (#38BDF8) on dark slate (#0F172A) — zero AI sparkles or robot cliches. Layout includes: Top hero lockup ("OneAgent" in geometric sans-serif alongside the app icon on dark and light cards); Middle row comparing 3 geometric icon variations (A: Convergent Node, B: Keystone OA Monogram, C: Terminal Prism); Bottom row showing real-world 3-OS integration mockups: macOS Dock icon + 16px monochrome menu bar template icon, Windows 11 taskbar icon + tray icon, and Linux GNOME dash icon + top bar monochrome indicator. Editorial Swiss design grid.',
  },
];

async function downloadUrl(url, destPath) {
  const res = await fetch(url);
  if (!res.ok) throw new Error(`Download failed ${res.status} for ${destPath}`);
  const buf = Buffer.from(await res.arrayBuffer());
  fs.writeFileSync(destPath, buf);
  return buf.length;
}

async function main() {
  const cfg = await findStitchConfig();
  const client = new StitchMcpClient(cfg);
  await client.init();
  console.log('[stitch] initialized MCP session');

  const results = [];
  for (let i = 0; i < SCREENS.length; i += 2) {
    const batch = SCREENS.slice(i, i + 2);
    const batchResults = await Promise.all(
      batch.map(async (s) => {
        console.log(`[stitch] generating ${s.slug}...`);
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
          console.log(`[stitch] generated ${s.slug} in ${sec}s`);
          return { slug: s.slug, label: s.label, ok: true, sec, raw: res };
        } catch (err) {
          console.error(`[stitch] FAILED ${s.slug}: ${err.message}`);
          return { slug: s.slug, label: s.label, ok: false, error: err.message };
        }
      })
    );
    results.push(...batchResults);
  }

  console.log('[stitch] listing screens in project...');
  const listed = await client.callTool('list_screens', { projectId: PROJECT_ID }, 60000);
  const screensList = listed.screens || [];
  console.log(`[stitch] total screens in project: ${screensList.length}`);

  const downloaded = [];
  for (let idx = 0; idx < screensList.length; idx++) {
    const sc = screensList[idx];
    const screenName = sc.name || '';
    const screenId = screenName.split('/').pop() || `screen_${idx + 1}`;
    const title = sc.title || `Screen ${idx + 1}`;
    const safeName = `${String(idx + 1).padStart(2, '0')}-${screenId}`;
    const item = { screenId, title, screenName };

    const imgUrl = sc.screenshot?.downloadUrl;
    if (imgUrl) {
      const pngPath = path.join(OUT_DIR, `${safeName}.png`);
      const bytes = await downloadUrl(imgUrl, pngPath);
      item.screenshotPath = pngPath;
      item.screenshotBytes = bytes;
      console.log(`[stitch] saved ${path.basename(pngPath)} (${bytes} bytes)`);
    }
    const htmlUrl = sc.htmlCode?.downloadUrl;
    if (htmlUrl) {
      const htmlPath = path.join(OUT_DIR, `${safeName}.html`);
      const bytes = await downloadUrl(htmlUrl, htmlPath);
      item.htmlPath = htmlPath;
      item.htmlBytes = bytes;
      console.log(`[stitch] saved ${path.basename(htmlPath)} (${bytes} bytes)`);
    }
    downloaded.push(item);
  }

  fs.writeFileSync(
    path.join(OUT_DIR, 'manifest.json'),
    JSON.stringify({ projectId: PROJECT_ID, results, downloaded }, null, 2)
  );
  console.log('[stitch] ALL DONE!');
}

main().catch((err) => {
  console.error('[stitch] FATAL:', err.message);
  process.exit(1);
});
