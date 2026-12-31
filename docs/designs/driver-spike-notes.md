# OneAgent V1a — Tier-1 CLI 线协议前置 Spike 实测记录

* **Date:** 2026-12-31
* **Host:** macOS (Apple Silicon) · Workspace `/workspace/oneagent`
* **Scope:** V1a 编码前硬门禁（步骤 #0）— 实测验证 `kimi`、`claude`、`codex` 三个 Tier-1 驱动的本机路径探测、握手、会话 ID 生命周期、流式事件、权限拦截、MCP 注入与取消策略。

---

## 0. 实测结论总览与架构调整项

| 驱动 | 本机状态与版本 | 协议路径 | `supports_permission_interception` | `supports_mcp_injection` | 关键 Spike 发现与门禁结论 |
| :--- | :--- | :--- | :--- | :--- | :--- |
| **`kimi`** | 已安装 **2 个版本**：`~/.kimi-code/bin/kimi`（**v2.11.1**，原生二进制）与 `/opt/homebrew/bin/kimi`（v0.8.0，旧 npm 软链） | **原生 ACP v1 stdio**（`kimi acp`） | `true`（原生 ACP v1） | `true`（`session/new` `mcpServers` + HTTP/SSE） | **发现 PATH 遮蔽陷阱**：Homebrew 旧版 `0.8.0` 无 `acp` 子命令且排在默认 PATH 前面；`EnvResolver` 必须扫描全部候选路径并优先选择支持 `acp` 的 `v2.x+`（如 `~/.kimi-code/bin/kimi`）。**实测复现原型 `authMethods` 缺陷**：已登录状态下 `initialize` 仍返回非空 `authMethods`，忽略后 `session/new` 正常返回 `sessionId`。 |
| **`claude`** | 已安装：`~/.local/bin/claude`（**v2.1.358**） | **内部适配器** `oneagent internal adapter claude`（双向 `stream-json` + `--resume` 降级） | `true`（`--permission-prompts host` / `--permission-prompt-tool`） | `true`（`--strict-mcp-config --mcp-config`） | **发现用户 MCP 阻塞启动陷阱**：未传 `--strict-mcp-config` 时，用户全局 `~/.claude` 中 `needs-auth`/`pending` 的第三方 MCP Server 会导致非交互 `stream-json` 启动无限挂起；传入 `--strict-mcp-config` 后 `system/init` < 0.5s、首轮完整响应 8.9s。长驻多轮发送 `stream_event: ping` 心跳帧，需纳入活跃保活。 |
| **`codex`** | **本机未安装**（仅探测到 `/opt/homebrew/bin/codexbar`） | **内部适配器** `oneagent internal adapter codex`（`codex app-server` JSON-RPC） | 待实测锁定 | 待实测锁定 | 标记为 **`PENDING_LOCAL_INSTALL`**；V1a 先基于 `fake_acp_cli` 夹具与 `kimi`/`claude` 推进核心闭环，待本机安装 `@openai/codex` 后补采 `codex app-server` 抓包并解锁 `codex` 默认启用状态。 |

---

## 1. Kimi Code（`kimi`）实测抓包与契约锁定

### 1.1 二进制路径与版本遮蔽实测

本机 `which -a kimi` 返回两个二进制：
1. `/opt/homebrew/bin/kimi` → `../lib/node_modules/@moonshot-ai/kimi-code/dist/main.mjs`（**v0.8.0**，仅支持 `-p --output-format stream-json`，**无 `acp` 子命令**）
2. `~/.kimi-code/bin/kimi`（**v2.11.1**，190 MB 原生独立二进制，内置 `acp`、`fork`、`session`、`doctor`、`login` 子命令）

**对 `EnvResolver` / `doctor` 的硬约束**：
- 不能仅取 `exec.LookPath("kimi")` 的首个结果；必须遍历 `PATH` 全部命中项及已知厂商安装目录（`~/.kimi-code/bin/kimi`），按“是否支持 `acp` 子命令 + SemVer 最新”排序择优，并在 `doctor` UI 中明确提示被旧版 Homebrew 软链遮蔽的路径。

### 1.2 原生 ACP v1 stdio 实测报文（v2.11.1）

启动命令：`~/.kimi-code/bin/kimi acp`（`cwd = /tmp/oneagent-spike`，stdio 换行分隔 JSON-RPC 2.0）。

**请求 1：`initialize`**
```json
{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1,"clientCapabilities":{"fs":{"readTextFile":true,"writeTextFile":true},"terminal":true},"clientInfo":{"name":"oneagent-spike","version":"0.1.0"}}}
```

**响应 1（实测原文截断）**：
```json
{
  "jsonrpc": "2.0",
  "id": 1,
  "result": {
    "protocolVersion": 1,
    "agentCapabilities": {
      "loadSession": true,
      "promptCapabilities": { "image": true, "audio": false, "embeddedContext": true },
      "sessionCapabilities": { "list": {}, "resume": {}, "close": {}, "delete": {}, "fork": {}, "additionalDirectories": {} },
      "mcpCapabilities": { "http": true, "sse": true },
      "auth": { "logout": {} }
    },
    "authMethods": [
      {
        "id": "login",
        "type": "terminal",
        "name": "Login with Kimi account",
        "description": "Open the device-code login flow in a terminal.",
        "args": ["--login"]
      }
    ]
  }
}
```
> **关键验证**：即使用户已完成 OAuth 登录，`initialize` 仍返回非空 `authMethods` 数组。这直接验证了旧版 `ACPConnection.swift` 见 `authMethods` 非空即报错断连的根因；v3.0 `AcpStdioClient` 必须忽略 `initialize.authMethods` 并继续执行 `session/new` / `session/load`。

**请求 2：`session/new`**
```json
{"jsonrpc":"2.0","id":2,"method":"session/new","params":{"cwd":"/tmp/oneagent-spike","mcpServers":[]}}
```

**响应 2（实测原文截断）**：
```json
{
  "jsonrpc": "2.0",
  "id": 2,
  "result": {
    "sessionId": "session_29339875-f685-4cb6-ad15-9ab0967b8c21",
    "configOptions": [
      {
        "type": "select",
        "id": "model",
        "name": "Model",
        "category": "model",
        "currentValue": "magpie/thu-dpsk/DeepSeek-V4.1-Flash-1214"
      }
    ]
  }
}
```
随后 `kimi acp` 立即推送 `session/update` 通知（`update.sessionUpdate == "available_commands_update"`，实测连续发送 3 次相同命令列表），`AcpStdioClient` 需将其按幂等状态覆盖处理。

### 1.3 `kimi` 驱动冻结契约

- **驱动模式**：原生 ACP v1 stdio，无需外部适配器。
- **启动参数**：`["acp"]`（支持 `session/new`、`session/load`、`session/prompt`、`session/cancel`、`session/request_permission`、`image` 附件内容块与 `mcpServers` 注入）。
- **外部 `driver_session_id` 格式**：`session_<uuid>`（持久化至 `threads.driver_session_id`，重连走 `session/load`）。
- **最低版本基线**：`>= 2.0.0`（低于 2.0.0 的 `0.8.x` 在 `doctor` 中标记为 `ready = 0` 并给出升级/路径切换提示）。

---

## 2. Claude Code（`claude`）实测抓包与契约锁定

### 2.1 CLI 版本与关键参数验证

实测路径 `~/.local/bin/claude`，版本 `2.1.358 (Claude Code)`。通过 `claude --help` 确认以下关键参数可用：
- `-p, --print` + `--verbose`
- `--input-format stream-json` + `--output-format stream-json` + `--include-partial-messages` + `--replay-user-messages`
- `--strict-mcp-config` + `--mcp-config <configs...>`
- `--permission-prompts host`（支持 SDK host 双向 `control_request`/`control_response` 或 `--permission-prompt-tool`）
- `-r, --resume <session_id>` / `--session-id <uuid>`

### 2.2 实测对比：不带 vs 携带 `--strict-mcp-config`

1. **未传 `--strict-mcp-config`（失败/挂起）**：
   - `system/init` 报出用户全局 MCP 状态：`[{"name":"composio","status":"needs-auth","source":"user"},{"name":"kimi-cu","status":"pending","source":"user"}]`，随后进程阻塞在外部 MCP 初始化，40 秒超时无任何回复帧。
2. **携带 `--strict-mcp-config`（成功）**：
   - 启动参数：
     ```text
     claude -p --verbose --strict-mcp-config \
       --input-format stream-json --output-format stream-json \
       --include-partial-messages --permission-prompts host --replay-user-messages
     ```
   - `system/init` 在 `< 0.5s` 内返回，`mcp_servers: []`；第 1 轮提示词 `Reply with exactly: CLAUDE_OK_1` 在 **8.9s** 内完成并返回 `result` 帧。

### 2.3 实测线协议报文序列（双向 `stream-json`）

1. **启动与会话初始化帧**：
   - `{"type":"system","subtype":"hook_started","hook_name":"SessionStart:startup","session_id":"0efcd446-7e1e-42be-a841-99cc0bd8e81e",...}`
   - `{"type":"system","subtype":"hook_response","outcome":"success","exit_code":0,"session_id":"0efcd446-...",...}`
   - `{"type":"system","subtype":"init","cwd":"/private/tmp/oneagent-spike","session_id":"0efcd446-...","tools":["Task","Bash","Edit","Read","Write",...],"mcp_servers":[],"permissionMode":"default",...}`
2. **请求与增量流式帧**：
   - `{"type":"system","subtype":"status","status":"requesting",...}`
   - `{"type":"user","message":{"role":"user","content":"Reply with exactly: CLAUDE_OK_1"},"isReplay":true,...}`
   - `{"type":"stream_event","event":{...}}`（含 `ping` 心跳帧：`{"type":"stream_event","event":{"type":"ping"}}`，每 ~10 秒一次）
   - `{"type":"system","subtype":"thinking_tokens","estimated_tokens":21,...}`
   - `{"type":"assistant","message":{"content":[{"type":"thinking",...},{"type":"text","text":"CLAUDE_OK_1"}]}}`
   - `{"type":"result","subtype":"success","is_error":false,"stop_reason":"end_turn","session_id":"0efcd446-...","result":"CLAUDE_OK_1","duration_api_ms":8172,"total_cost_usd":0.0998,"usage":{...}}`
3. **同一长驻进程多轮续写实测**：
   - 在收到第 1 轮 `result` 帧后直接向 stdin 写入第 2 轮 `{"type":"user","message":{"role":"user","content":"..."}}`，`claude` 立即复用同一 `session_id` 重新发出 `system/init` → `system/status: requesting` → `stream_event: ping` 心跳帧。

### 2.4 `claude` 内部适配器冻结契约（`oneagent internal adapter claude`）

- **强制 `--strict-mcp-config`**：默认隔离用户全局可能卡死的第三方 MCP，仅通过 `--mcp-config <temp_json>` 显式注入 OneAgent 托管的出站 stdio MCP（及权限桥接）。
- **外部 `driver_session_id`**：从首条 `system/init` 的 `session_id`（UUID）提取并映射为 ACP `sessionId`；重连或恢复时通过 `--resume <driver_session_id>` 延续上下文。
- **活跃心跳处理**：适配器必须将 `stream_event.event.type == "ping"` 视为有效心跳并刷新活跃计时器，防止慢速上游网关触发误超时。
- **权限拦截与取消降级双轨**：
  - 优先采用双向 `stream-json` + `--permission-prompts host`（拦截 `control_request` 并翻译为上游 ACP v1 `session/request_permission`；单 Turn 取消优先发 `control_request{subtype:"interrupt"}`）；
  - 若 `interrupt` 在 3 秒宽限期内未收敛 `result` 帧，立即终止当前 `claude` 子进程并将下一轮自动无缝降级为 `--resume <driver_session_id>`，保证单 Turn 取消 100% 可靠且不丢失会话上下文。

---

## 3. Codex（`codex`）状态与待办

- **实测结果**：本机 `PATH` 及常见目录（`/opt/homebrew/bin`、`/usr/local/bin`、`~/.local/bin`、`~/.npm-global/bin`、`~/.bun/bin`、`~/.nvm`）均未安装 `@openai/codex` CLI（仅发现独立菜单栏用量工具 `/opt/homebrew/bin/codexbar`）。
- **门禁处置**：
  - 在 V1a 阶段，`oneagent internal adapter codex` 先按 `codex app-server` JSON-RPC 适配框架与确定性 Fake 夹具实现单测，并在 `doctor` 中对未安装机器如实返回 `ready = 0`（提示 `npm i -g @openai/codex`）；
  - 本机安装 `codex` 后执行以下补测命令并回填本文件第 3 节：
    ```bash
    codex --version && codex app-server --help
    ```

---

## 4. V1a 编码进入结论

- **步骤 #0 门禁状态**：**通过（Conditional Pass — `kimi` 与 `claude` 线协议已实测锁定，`codex` 标记 `PENDING_LOCAL_INSTALL` 不阻塞 V1a 核心闭环）**。
- **下一步（步骤 #1–#2）**：初始化 Go 1.24+ 模块（`go.mod`、`Makefile`、`.golangci.yml`）与 `protocol/proto/oneagent/v1/*.proto`（`buf.yaml`、`buf.gen.yaml`），并验证 `CGO_ENABLED=0` 跨平台骨架编译。
