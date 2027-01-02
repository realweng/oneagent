# OneAgent — 跨平台原生 Agent 编排与工作台架构设计（v3.2 · 纯原生架构）

*   **Author:** realweng
*   **Status:** Active (v3.2 — Core Experience & Stability Governance Revision)
*   **Date:** 2027-01-02

> **v3.2 架构修订说明（v3.1 → v3.2，核心体验与稳定性治理）**
>
> 1. **单实例锁与单实例激活**：守护进程通过 `internal/platform.AcquireInstanceLock` 对 `run/oneagentd.lock` 获取非阻塞排他锁（Unix `flock` / Windows `LockFileEx`，记录 PID），第二实例直接以明确错误退出且**绝不删除现有 `oneagentd.sock` 或覆写 `ipc_boot_token`**；macOS 客户端对 `run/oneagent-gui.lock` 加锁并通过 `NSRunningApplication` + `DistributedNotificationCenter` 激活既有实例；`--screenshot`/隔离 `--data-dir` 不触发 GUI 单实例拦截。默认单实例范围严格按 **OS 登录会话**（macOS audit session `asid-*`、Windows Terminal Services `win-*`、Linux `/proc/self/sessionid` 或 `XDG_SESSION_ID`）隔离：同会话最多一个 daemon + 一个 GUI，同用户其他登录会话拥有独立数据目录/锁/IPC/token；`ONEAGENT_DATA_DIR` 显式 override 仍为自包含 `<root>/run`。
> 2. **动态能力与配置热切换**：新增 `driver.capabilities` RPC 与 `thread.update_config` RPC，三端统一渲染模型 / 推理强度 / 权限模式下拉与 `/model`、`/compact` slash 补全；新增 `context.usage` 与 `context.compacted` 事件；上下文压缩支持原生 CLI `/compact` 与 Go 核心结构化摘要两种路径（`thread.compact`），摘要保存在 `threads.context_summary` 并在新会话段注入。
> 3. **逐轮 Token / TPS 指标**：SQLite schema v4 为 `turns` 增加 `input_tokens`、`output_tokens`、`cache_read_tokens`、`ttft_ms`、`gen_tps` 等字段；`context.usage` 与 Turn 完成事件透传指标，三端展示 `tok/s`、TTFT、输出 token、缓存命中率与端到端 TPS。
> 4. **跨 CLI 交接胶囊（Handoff Capsule）**：新增 `thread.handoff` RPC、`driver.handoff` 事件与 `thread_driver_segments` 表；胶囊以 **10 KiB 为硬上限**，包含原始目标、近期决策、工作区/分支/Git 状态与 diff stat、未解决评论及断点请求；切换驱动时清空 `driver_session_id` 并在下一轮自动注入胶囊渲染文本。适配器将配额/限流错误归一化为 `ERR_DRIVER_QUOTA_EXHAUSTED` / `ERR_DRIVER_RATE_LIMITED` 并附带 `suggested_handoff_drivers`，三端展示一键转交横幅。
> 5. **并行子代理树**：`threads` 增加 `parent_thread_id` / `role` / `isolation_mode`（`readonly` 共享工作区只读 或 `worktree` 独立 Git Worktree）；新增 `subagent.spawn`、`subagent.list`、`subagent.cancel`、`subagent.collect` RPC 与 `subagent.spawned` 事件；三端提供可折叠子代理树、并行进度卡片（取消 / 收集 / 打开）。
> 6. **轮次级 Git Checkpoint**：新增 `turn_checkpoints` 表与 `checkpoint.list`、`checkpoint.diff`、`checkpoint.restore` RPC；每轮开始前基于临时 Git index 创建快照提交并写入 `refs/oneagent/checkpoints/...`；恢复前要求无活跃 Turn（`ERR_TURN_RUNNING`），自动创建 `pre_restore_<ms>` 安全引用，再恢复工作树并发出 `checkpoint.updated`。三端支持逐轮“查看快照差异 / 恢复到此轮”及确认弹窗。
> 7. **MCP 工具面与跨层脱敏**：`mcp.call` 暴露 `tools/list`、`oneagent.subagent_spawn/list/collect/cancel`、`oneagent.handoff`、`oneagent.checkpoint_list/diff/restore`，写操作强制 scope 校验（`ERR_MCP_SCOPE_DENIED`）；所有新增 RPC、子进程调用与事件均接入 `internal/diag` span 并透传 `trace_id`、`dur_ms`、`err_code`，严禁记录 token / 密钥 / 敏感环境变量原值。
> 8. **数据库升级至 schema v5**：新增上述表/列与索引；`daemon.status.capabilities` 增列 `thread.handoff`、`subagent.*`、`checkpoint.*`、`driver.quota_errors` 等能力标识。三端（macOS SwiftUI+AppKit、Windows WinUI 3、Linux Qt 6）同步实现并保持 `zh-CN` / `en-US` 双语资源完整；详细契约见下文 §10。
>
> 下文 `v3.1` 修订说明与历史 WebView 章节保留作为演进记录，当前实现以 v3.2 纯原生架构为准。

> **v3.1 架构修订说明（v3.0 → v3.1，覆盖下文历史 WebView 章节）**
>
> 1. **正式放弃 WebView 与本地 HTTP/WS 回环桥**：移除 `webview-ui/`、`LoopbackBridgeServer`、`ws.mint_session` 与 `ws_token` 方案；桌面端与守护进程之间不再暴露任何 `127.0.0.1` HTTP/WebSocket 端口。
> 2. **确立“Go 编排核 + 三端 OS 官方原生 UI”纯原生架构**：
>    - **共享核心**：Go 1.24+ 纯静态单二进制 `oneagent`（全平台 `CGO_ENABLED=0`，零 Rust / 零 C++），承接 ACP v1 编排、Git Worktree 隔离、Fail-Closed 审批、租约与混合存储（SQLite WAL `control.db` + 按 Thread NDJSON）。
>    - **macOS 15+（V1a）**：Swift 6 + SwiftUI / AppKit + **SwiftTerm**。
>    - **Windows 11（V1b）**：**WinUI 3** + **ConPTY**。
>    - **Linux（V1b）**：**Qt 6** + **QTermWidget**。
>    - **Phase 3 扩展**：**HarmonyOS PC（ArkTS / ArkUI）**。
> 3. **直连本地 OS IPC 通道**：各原生客户端直接通过本地 **UDS**（macOS / Linux，`0700` 目录 + `0600` Socket + `0600` `ipc_boot_token`）或 **Named Pipe**（Windows，当前用户 SID SDDL + `PIPE_REJECT_REMOTE_CLIENTS`）以 4 字节大端长度前缀 JSON-RPC 连接 `oneagent daemon`，彻底消除 CSWSH、Origin 校验与 WebView 内存/渲染桥接开销。
> 4. **结构化错误码与 `zh-CN` / `en-US` 双语规范**：
>    - `internal/transport/ipc_server.go` 的 `RPCErrorObj` 携带稳定、语言无关的 `error_code` 字段（`ERR_UNAUTHENTICATED`、`ERR_APPROVAL_EXPIRED`、`ERR_APPROVAL_NOT_FOUND`、`ERR_APPROVAL_FINALIZED`、`ERR_PATH_ESCAPE`、`ERR_SYMLINK_BLOCKED`、`ERR_NON_TTY_BLOCKED`、`ERR_LEASE_INVALID`、`ERR_LEASE_REVOKED`、`ERR_LEASE_EXPIRED` 等）；Go 内核保持语言无关，仅保留英文 `message` 供 CLI 与日志回退。
>    - 各原生客户端默认跟随系统语言（首期完整支持 `zh-CN` 与 `en-US`），通过 `settings.get` / `settings.set` 持久化语言偏好，并依据 `error_code` 映射本地化错误提示。
> 5. **全链路 Debug 性能追踪与跨平台日志规范**：新增独立章节 [全链路 Debug 性能追踪与跨平台日志规范（Observability & Tracing Contract）](#全链路-debug-性能追踪与跨平台日志规范observability--tracing-contract)，约定 `ONEAGENT_DEBUG=1` / `--debug` 零开销开关、四端统一 JSONL Schema、跨进程 `trace_id` 透传、脱敏红线与各 OS 原生 Profiler 探针映射。
> 6. **共享 Go 升级更新模块（GitHub Releases）**：三端客户端共用 `internal/update`（纯 Go 标准库），通过控制面 RPC `update.status`、`update.check`、`update.download`、`update.cancel`、`update.install` 与事件 `events.push`（`"update.state"`）交互，`daemon.status.capabilities` 增加 `"update"`。错误码包括 `ERR_UPDATE_CHECK_FAILED`、`ERR_UPDATE_NO_ASSET`、`ERR_UPDATE_NO_CHECKSUM`、`ERR_UPDATE_NOT_CHECKED`、`ERR_UPDATE_NOT_AVAILABLE`、`ERR_UPDATE_DOWNLOAD_FAILED`、`ERR_UPDATE_CHECKSUM_MISMATCH`、`ERR_UPDATE_BUSY`、`ERR_UPDATE_NOT_STAGED`、`ERR_UPDATE_UNSUPPORTED`、`ERR_UPDATE_INSTALL_FAILED`（用户取消复用 `ERR_CANCELLED`）。v1 仅做 HTTPS + `SHA256SUMS.txt` 校验并固定返回 `publisher_verified=false`；发布流程禁止 `--clobber`，已存在的 Release 一律 fail closed，要求发布新 tag。详见 [docs/designs/update-module.md](update-module.md)。

## Overview

OneAgent 是一个本地优先（Local-First）的跨平台桌面 Agent 编排工作台，交互模型结合多 Agent 编程工作台（参考 T3 Code）与轻量桌面客户端（参考 PopAgent），底层分层参考 Tailscale、Syncthing 与 Ghostty 的“共享单核心 + 各端薄原生外壳”模式。系统统一纳管本机已安装的第三方 Agent CLI——Tier-1 重点支持 **Claude Code（`claude`）**、**Codex（`codex`）** 与 **Kimi CLI（`kimi`）**，并将 `agy`、`pi`、`dsh` 作为可编辑的通用 **ACP v1（Agent Client Protocol v1，stdio 换行分隔 JSON-RPC 2.0）** 档案纳入管理——在同一工作区内支持多 Agent 并行派发、Git Worktree 隔离、代码 Diff 审阅、内嵌终端、出站 stdio MCP 与经 SSH 隧道的远程任务调度。

本设计从当前仓库已有的 macOS SwiftUI 单端原型（[OneAgentApp.swift](../../app/Sources/OneAgent/OneAgentApp.swift)）演进而来。结合前期工程设计评审（EGM）与多轮审查结论，系统采用 **Go 1.24+ 纯静态单二进制多子命令核心 `oneagent`**（全项目零 Rust、零 C++/vcpkg，V1 全平台发布构建统一 `CGO_ENABLED=0`）。桌面端采用“**双层公共核心（Go 逻辑核心 + 共享 `webview-ui` 富交互层）+ 各操作系统原生薄外壳**”架构：原生壳负责窗口、托盘/菜单栏、全局快捷键、系统通知、顶层文件拖放以及固定端口本地回环 HTTP+WS 透传桥；所有高频演进的业务视图（侧边栏、对话流、Diff/行内评论、审批收件箱、`xterm.js` 终端、设置与诊断）统一收敛在 `webview-ui` 单一状态源中。V1 按 **V1a（Go 核心 + `webview-ui` + macOS 15+ 闭环并冻结协议）→ V1b（独立平台选型门禁后接入 Windows/Linux 原生壳）** 分阶段交付。

## The Problem

开发者在日常使用多个 AI 编程与终端 Agent 时面临四类问题：

1. **客户端形态割裂与资源开销高**：多 Agent 工作台普遍基于 Electron 打包独立 Chromium，常驻内存偏高；而轻量原生客户端通常局限于单平台，缺乏多会话并发与 Git Worktree 隔离编排。
2. **第三方 CLI 协议碎片化与原型局限**：各 CLI 的启动参数、登录态、线协议与更新节奏各异。现有原型中 [Models.swift](../../app/Sources/OneAgent/Models.swift) 默认定义了 5 个内置 Agent（`claude`、`agy`、`codex`、`pi`、`dsh`，不含 `kimi`）并将 `arguments` 置为空 `[]`，由 [ACPConnection.swift](../../app/Sources/OneAgent/ACPConnection.swift) 直接按 ACP v1 stdio 启动（且存在 `authMethods` 非空即误断连的缺陷）；同时 `AppModel` 仅维护单连接与单全局工作区，切换会话即终止子进程。
3. **审批机制与并发/远程控制冲突**：现有原型使用阻塞主线程的 `NSAlert.runModal()` 处理权限请求，在多会话并发或 SSH 远程 MCP 任务派发场景下会导致界面阻塞或无人值守失控。
4. **多语言重型构建链与跨端 UI 状态脑裂**：若采用 C++20/Rust 构建核心并在多端原生壳中重复实现带状态的侧边栏、审批队列与平台专属 WebView 二进制桥接，不仅会显著拉长跨平台编译与维护成本，还会引发 Shell 与 WebView 之间的状态脑裂。

**解决思路**：
*   由 **Go 1.24+ 纯静态单二进制 `oneagent`**（`CGO_ENABLED=0`，多子命令：`daemon`、`mcp-stdio`、`approve`、`inspect`、`doctor`、`token`、`internal adapter <claude|codex>`、`internal watchdog`）统一承接核心编排、Worktree、进程监督、混合持久化、异步审批与出站 stdio MCP；
*   内核与适配器之间严格冻结为 **ACP v1 stdio 单协议**（含原生双向 `session/request_permission`），官方非 ACP 适配器默认编译为 `oneagent internal adapter <name>` 子进程，同时预留单文件 `sha256` 热补丁覆盖槽位以应对上游 CLI 协议漂移；
*   桌面端由原生外壳托管**固定端口本地回环 HTTP+WS 透传桥**（锁定单端口 `Origin` 与 `connect-src 'self'`，彻底拒绝 `Origin: null`），原生壳零 Protobuf 解码，守护进程零 TCP 监听，守护进程重启时 WebView 不重载页面；
*   将带状态的侧边栏、审批收件箱与对话流统一收敛到 `webview-ui`，原生壳严格保持为薄系统外框；
*   裁剪 V1 零消费者模块（密钥库 `SecretStore`、本地 Skill 源码钉扎、HTTP/OAuth MCP、`mcp-http` 私网代理、跨设备同步均移至 Phase 2），并把 V1b Windows/Linux 选型与实现置于 V1a 协议冻结后的独立门禁。

## Goals

*   **全平台 `CGO_ENABLED=0` 单二进制 Go 核心**：核心功能与首方适配器由单一 Go 静态二进制 `oneagent` 承载（`-trimpath -ldflags="-s -w"`，桌面端与无头 SSH 远端均仅需部署单个可执行文件），支持秒级增量单测、`-race` 竞态检测（开发/CI 环境使用本机 C 编译器）与原生单包 Fuzz 测试。
*   **Tier-1 实测验证的异构 CLI 纳管**：V1a 编码前对 `kimi`、`claude`、`codex` 执行前置线协议 Spike；自动探测本机路径与登录 Shell 环境、复用既有登录态、只读巡检连通性与版本、修复原型 `authMethods` 误断连缺陷；内核仅讲 ACP v1 stdio，首方适配器通过子进程隔离崩溃并支持单文件热补丁覆盖。
*   **可控的多 Agent 并发与诚实的同 UID 审批边界**：支持独立 Git Worktree 并行派发（按父仓库互斥锁防 `.git/index.lock` 竞争）、全局并发与递归深度租约、墙钟 TTL 与结构化写入路径策略；远程 MCP 派发默认拒绝不支持权限拦截的驱动（除非锁定只读沙箱）；异常重启后回收受监督进程树、收敛孤儿审批并保留脏 Worktree 供人工确认。
*   **真薄原生外壳 + 固定回环透传桥（V1a macOS 15+ 优先）**：原生外壳仅承载系统级能力（窗口、菜单栏/托盘、全局快捷键、系统通知、顶层文件拖放、本地 HTTP+WS 透传桥）；业务视图与状态统一在 `webview-ui` 内完成；Agent 生成的 HTML/图表预览运行在独立不透明 Origin 的沙箱预览视图中。
*   **零 HTTP 暴露面的 SSH 远程 MCP 控制平面**：通过 `ssh host oneagent mcp-stdio --token-env ONEAGENT_MCP_TOKEN` 经本地 IPC 连入单实例守护进程，结合作用域 `mcp_lease_token` 与 Fail-Closed 异步审批实现安全远程派发。
*   **可验证的存量迁移与跨端扩展接缝**：为现有 macOS 原型用户提供基于 `UserDefaults.standard`（`CFBundleIdentifier = ai.oneagent.client`）的 16 字段幂等迁移，保留向 V1b（Windows/Linux）及 Phase 3（HarmonyOS PC）平滑扩展的传输与桥接契约。

## Non-Goals

*   **V1 不引入 Rust 或 C++20 核心守护进程，不维护 vcpkg / Boost / OpenSSL 依赖链**。
*   **V1 不实现系统钥匙串 `SecretStore` 与本地 Skill 源码钉扎审阅（移至 Phase 2）**：V1 不含内置多模型 API Key、出站 HTTP/OAuth MCP 或跨设备同步等长期密钥消费者，亦无 Skill 执行消费者，裁剪后可彻底消除 macOS `CGO_ENABLED=1` 依赖与 Keychain ACL 弹窗。
*   **V1 不实现出站 HTTP/OAuth PKCE MCP Client、入站 `mcp-http` 私网代理、跨设备 TOML 同步、内置直连多模型引擎、PR/CI 追踪与 Cron 自动化**（移至 Phase 2）。
*   **V1a 不在协议冻结前锁死 Windows/Linux 具体 UI 框架或构建文件清单**（移至 V1a 验收后的 V1b 平台选型门禁）。
*   **V1 不交付 HarmonyOS PC / OpenHarmony 客户端**（保留传输与 `webview-ui` 桥接接缝，列入 Phase 3）。
*   **不引入 Electron / 打包 Chromium、不自建公网中继服务器、不静默升级全局 CLI、不在未经用户确认时覆盖或删除脏 Worktree**。

## Resolved Design Decisions

*   **核心运行时与构建模型**：选定 **Go 1.24+ 单二进制多子命令（`oneagent`）**，发布构建在 macOS / Windows / Linux 三端统一 **`CGO_ENABLED=0`**，SQLite 采用纯 Go `modernc.org/sqlite`；开发与 CI 阶段运行 `go test -race` 时使用宿主 C 编译器。
*   **通信与持久化分层**：原生外壳控制面（UDS / Named Pipe）采用 **4 字节大端长度前缀 JSON-RPC**；原生外壳托管**固定端口本地回环 HTTP+WS 透传桥**（`127.0.0.1:<shell_port>`），将 `/ws/rpc`（Protobuf v1 二进制帧）与 `/ws/pty/<pty_id>`（原始二进制 PTY 流）透传至守护进程 UDS/Pipe，原生壳零 Protobuf 解码，守护进程零 TCP 监听；持久化采用**轻量 SQLite WAL `control.db` + 按 Thread 隔离的只追加 NDJSON `turn_events`**。
*   **原生外壳边界（方案 A — 真薄壳）**：侧边栏、审批收件箱与实时流式会话视图统一归属 `webview-ui` 单一状态源；原生壳只负责窗口、菜单栏/托盘、全局快捷键、OS 系统通知、顶层文件拖放、轻量快捷输入唤起栏与本地 HTTP+WS 透传桥。
*   **非 ACP 异构 CLI 适配器形态**：守护进程↔适配器严格只走 **ACP v1 stdio**（无守护进程侧私有权限管道）；首方 `claude` / `codex` 适配器内嵌为 `oneagent internal adapter <claude|codex>` 子进程，同时提供 `~/.oneagent/adapters/<name>`（`adapter.toml` + 单文件 `sha256` 校验）热补丁覆盖槽位。
*   **macOS 最低系统版本**：定为 **macOS 15.0（Sequoia）及以上**，采用 Swift 6、`@Observable` 及现代 `WKWebView`/`NSStatusItem` 能力，对齐 PopAgent 维护基线并保留 `CFBundleIdentifier = ai.oneagent.client`（macOS 13/14 用户继续使用原 v0.1 原型，不破坏既有本地状态）。

## Critical User Journeys (CUJs)

### CUJ 1: 纳管异构第三方 CLI 并在独立 Worktree 中并行派发多任务

*   **Given**：用户已在本地安装并登录 Tier-1 CLI（Claude Code、Codex 或 Kimi CLI）；`oneagent daemon` 正在运行且目标 Git 仓库已加入项目列表。
*   **When**：用户在“CLI 驱动管理”执行只读巡检确认就绪后，在主会话中将“实现模块 A”与“独立评审模块 A”分别派发给两个不同 Agent，并启用独立 Worktree 隔离。
*   **Then**：
    1. `oneagent daemon` 通过按仓库互斥锁为两个子任务创建受租约追踪的 Git Worktree 与独立 OS 进程树，经 ACP v1 stdio（直连原生 CLI 或 `oneagent internal adapter` 子进程）归一化事件流并关联同一 `trace_id`。
    2. `webview-ui` 侧边栏展示子 Agent 进度、能力归属标记（`Enforced by OneAgent` vs `Delegated to CLI`）与活跃 Worktree 路径。
    3. 任一 Agent 请求越界工具操作时，`oneagent daemon` 挂起 ACP `session/request_permission` 调用并经原生壳发送非阻塞系统通知；用户在 `webview-ui` 审批收件箱或 CLI 批准后继续执行。
    4. 完成后，用户在 `webview-ui` 中审阅可视化 Diff、添加行内评论、在 `xterm.js` 终端验证，并调用 Worktree 合并或清理 RPC 完成收尾。

### CUJ 2: 通过菜单栏/托盘快捷入口拖入文件或截图即时提问

*   **Given**：OneAgent 客户端常驻于 macOS 菜单栏（V1b 含 Windows 托盘 / Linux StatusNotifierItem），主窗口关闭时不实例化主工作台 WebView。
*   **When**：用户通过全局快捷键或托盘唤起快捷输入栏，拖入报错截图或文件并提交提问。
*   **Then**：原生外壳顶层拦截拖拽（禁用 WebView 导航），经控制面 JSON-RPC 将提示词与附件路径提交给 `oneagent daemon`（或经 `attachDroppedFiles(paths)` 传入活跃 WebView），daemon 按驱动能力编码为 ACP v1 附件内容块（纯文本驱动自动降级为工作区相对路径引用）；提交后在轻量 WebView 浮层或展开至主工作台实时流式呈现，无缝衔接 Diff 与终端。

### CUJ 3: 通过 SSH 隧道 `oneagent mcp-stdio` 远程派发任务与 Fail-Closed 审批

*   **Given**：远端主机部署了单个 `oneagent` 二进制，`oneagent daemon` 常驻运行（持久化远端建议通过 `systemd --user` + `linger` 或 `launchd` 托管）；已签发绑定目标仓库路径、最大递归深度 `2`、允许 Worktree 内非敏感文件读写但 Shell/点文件需审批的 `mcp_lease_token`；调用方经 `ssh host oneagent mcp-stdio --token-env ONEAGENT_MCP_TOKEN` 连入；所选驱动满足 `supports_permission_interception == true`。
*   **When**：远端外部 Agent 调用 `oneagent.dispatch_task` 启动修改任务；期间子 Agent 尝试执行白名单外的 Shell 命令。
*   **Then**：
    1. `oneagent mcp-stdio` 经 `ipc_boot_token` 连入单实例守护进程并转发 `McpToolCall(mcp_lease_token)`；守护进程校验作用域与驱动可拦截能力后启动任务，并**立即返回异步作业句柄 `run_id`**（不可拦截驱动且未锁只读模式时直接拒绝）。
    2. 越界 Shell 命令经 ACP `session/request_permission` 进入 `control.db` 待审批队列，桌面端收到非抢焦点系统通知；远端经 `oneagent.get_task_status(run_id)` 或 MCP 进度通知获得 `state = approval_pending` 及 `approval_id`。
    3. 用户在桌面端批准，或在 SSH 交互式 TTY 中执行 `oneagent approve <approval_id>` 完成确认后任务继续；若超 `approval_ttl` 无人处理，执行 **Fail-Closed 自动拒绝**（`denied_timeout`）并将作业推进至 `approval_timed_out`。

### CUJ 4: 现有 macOS 原型用户的非破坏性数据迁移

*   **Given**：用户本机曾运行旧版 Swift 原型，在 `UserDefaults.standard`（`.app` 保留 `CFBundleIdentifier = ai.oneagent.client`）的 `oneagent.local-state.v1` 中存有历史会话、Agent 档案、MCP Server 配置与设置。
*   **When**：用户首次升级启动新版 OneAgent macOS 客户端。
*   **Then**：Swift 迁移器（支持依赖注入 `UserDefaults` 以便单测）一次性解码旧版 `LocalState`，按 `§9` 全量 16 字段映射表通过控制面 RPC 幂等写入 `oneagent` 存储（`control.db` + `events/<thread_id>.ndjson`），写入 `oneagent.migrated.v2` 标记并保留原 `UserDefaults.standard` 键供回滚。

### CUJ 5: 适配器崩溃隔离、守护进程异常恢复与沙箱 HTML 预览

*   **Given**：用户同时运行两个会话——会话 A（`oneagent internal adapter claude` 子进程）与会话 B（`kimi acp`），并在会话 B 中打开了 Agent 生成的 HTML 图表预览。
*   **When**：(a) 会话 A 的适配器子进程崩溃；(b) 预览页脚本尝试访问宿主桥接或本地回环桥；(c) `oneagent daemon` 遭遇 `SIGKILL` 后重新拉起。
*   **Then**：
    1. 会话 A 转为 `failed_adapter_crash` 并将其挂起审批转为 `cancelled_adapter_eof`，会话 B 与守护进程不受影响。
    2. 沙箱预览视图运行在独立不透明 Origin（`<iframe sandbox="allow-scripts" srcdoc=...>` + `connect-src 'none'`），零桥接注入且发出的 `Origin: null` 被主回环桥强制拒绝（HTTP `403`），脚本无法访问任何本地接口或文件。
    3. `oneagent daemon` 重启后，原生壳按指数退避重读轮换的 `ipc_boot_token` 重连 UDS/Pipe 并恢复透传；由于原生壳回环端口与 Web Origin 不变，特权 WebView 无需重载页面即可保留 `xterm.js` 与未保存 Diff 评论，仅重新建立 WS 通道并同步最新状态；守护进程回收残留进程树，将中断 Turn 标为 `interrupted_daemon_restart`、孤儿 `pending` 审批标为 `cancelled_daemon_restart`，并保留脏 Worktree 供用户确认。

## Technical Plan (Architecture)

### 1. 总体系统拓扑与信任边界

```text
   [远端 SSH MCP 调用方]
     ^  ssh host oneagent mcp-stdio --token-env ONEAGENT_MCP_TOKEN
     |
     v
+----------------------------------------+
| oneagent mcp-stdio (同单二进制子命令)   |
+-------------------+--------------------+
                    | Local IPC: 4B 大端长度前缀 JSON-RPC
                    | (UDS 0700+PEERCRED / Win SDDL Pipe + ipc_boot_token)
                    v
+======================================================================================+
|               oneagent daemon（Go 1.24+ 单二进制核心，CGO_ENABLED=0，零 TCP 监听）     |
|  +---------------------+  +----------------------+  +-----------------------------+  |
|  | Transport & MCP 层  |  | Orchestrator & State |  | Execution & Resource Guard  |  |
|  | · UDS/Pipe IPC 服务 |  | · Project/Thread/Turn|  | · 冻结 ACP v1 stdio 通道    |  |
|  | · 原始 WS 帧复用入口 |  | · Capability Lease   |  | · OS 进程树监督 + 优雅排空  |  |
|  | · McpDispatchHandler|  | · 异步审批队列       |  | · Git Worktree (按仓库互斥) |  |
|  | · 出站 stdio MCP    |  | · 路径与驱动准入策略 |  | · PTY 托管 + 256KiB 环形缓冲 |  |
|  +---------------------+  +----------------------+  +-----------------------------+  |
|  +-------------------------------------------+  +---------------------------------+  |
|  | Hybrid Persistence                        |  | Observability & Doctor          |  |
|  | · control.db (小体积 SQLite WAL, 单写者)   |  | · W3C trace_id / span_id        |  |
|  | · events/<thread_id>.ndjson (按会话追加)  |  | · CLI 驱动连通性/版本只读巡检    |  |
|  | · VACUUM INTO 在线热备 (2x 磁盘预检)       |  | · oneagent inspect --follow     |  |
|  +-------------------------------------------+  +---------------------------------+  |
+===^====================^====================^====================================^===+
    |                    |                    |                                    |
    | Local IPC (UDS/    | ACP v1 stdio       | ACP v1 stdio                       | stdio / git / PTY
    | Named Pipe)        | (含双向权限回调)    | (含双向权限回调)                    |
    v                    v                    v                                    v
+--------------------+  +------------------+ +----------------------------------+ +-------------------+
| 原生桌面薄外壳      |  | 原生 ACP CLI     | | 内部/热补丁适配器子进程          | | 出站 stdio MCP /  |
| (V1a: macOS Swift) |  | (kimi 等; macOS  | | oneagent internal adapter        | | 本地 Git Worktree |
| · 窗口/托盘/快捷键  |  |  配 watchdog)    | | <claude|codex> (或 sha256 覆盖)  | |                   |
| · 系统通知/顶层拖放 |  +------------------+ | [内部封装 claude MCP hook 管道]  | +-------------------+
| · 固定端口回环桥    |                       +----------------------------------+
|   127.0.0.1:<port> |
|   (托管 dist/ +    |
|    零解码 WS 透传)  |
+---+------------+---+
    |            |
    | HTTP/WS    | 独立不透明 Origin
    | (锁定单端口 | (sandbox="allow-scripts"
    |  Origin,   |  + connect-src 'none',
    |  拒 null)  |  零宿主桥接)
    v            v
+--------------------+  +--------------------+
| 特权 WebView 池     |  | 沙箱预览 WebView    |
| (webview-ui 单一源) |  | Agent HTML/图表预览 |
| 侧边栏/审批/对话/   |  +--------------------+
| Diff/xterm.js/设置 |
+--------------------+
```

### 2. 单二进制守护进程、通信契约与统一状态机

*   **Go 单二进制多子命令模型**：核心仅发布 1 个静态二进制 `oneagent`（`CGO_ENABLED=0`），包含子命令：`daemon`、`mcp-stdio`、`approve`、`inspect`、`doctor`、`token`、`internal adapter <claude|codex>`、`internal watchdog`。
*   **单实例按需守护与无头 SSH 生命周期**：
    *   使用文件锁保证每 **登录会话** 单实例（默认路径按 session scope 隔离；`ONEAGENT_DATA_DIR` 显式 override 自包含）；原生壳、`oneagent mcp-stdio` 或 `oneagent token` 探测不到本地 IPC 时自动拉起 `oneagent daemon`。
    *   **无头 SSH 生命周期**：在启用 `systemd-logind`（`KillUserProcesses=yes`）的 Linux 主机上，SSH 会话断开会终止随会话拉起的后台进程。自动拉起的无头守护进程在无活跃任务且无在线客户端 **10 分钟**后自动优雅退出；需要跨 SSH 断连持续运行异步 `run_id` 时，由 `systemd --user` + `loginctl enable-linger`（或 macOS `launchd`）托管 `oneagent daemon`。
    *   **单写者并发**：`oneagent token issue/revoke` 一律经守护进程 IPC 执行（若未运行则拉起），不直接写 `control.db`，避免触发 `SQLITE_BUSY`。
*   **控制面与数据面单点通信契约**：
    *   **Local IPC（控制面与透传后端）**：UDS（`0700` 目录 + `PEERCRED`）或 Windows Named Pipe（`PIPE_REJECT_REMOTE_CLIENTS` + 当前用户 SID SDDL + `GetNamedPipeClientProcessId`）。启动时守护进程生成 256-bit 随机 `ipc_boot_token`，以 `0600`（Windows 仅当前用户 SID ACL）写入 `run/ipc_boot_token`；所有 IPC 连接首帧必须校验 `ipc_boot_token`。控制面采用 **4-byte big-endian uint32 长度前缀 JSON-RPC**（上限 16 MiB），供原生外壳（Swift `Codable`）和 CLI 子命令使用，消除原生外壳侧 Protobuf 生成链。
    *   **原生外壳固定端口本地回环 HTTP+WS 透传桥（唯一 WS 入口）**：
        *   桌面应用启动时，原生外壳在 `127.0.0.1:0` 绑定一个随桌面应用生命周期固定的端口 `<shell_port>`，用于静态托管 `webview-ui/dist/` 并承接 `/ws/rpc` 与 `/ws/pty/<pty_id>` 升级请求。`oneagent daemon` 本身**不监听任何 TCP 端口**。
        *   HTTP 响应下发严格 CSP：`default-src 'self'; script-src 'self'; style-src 'self' 'unsafe-inline'; connect-src 'self'; frame-ancestors 'none'`（`connect-src 'self'` 严格限定同源同端口回环 HTTP 与 WebSocket）。
        *   WS 升级握手严格校验：`RemoteAddr` 为 loopback、`Origin` 必须精确匹配原生壳当前绑定的同源本地回环地址（scheme 为 `http`、host 为 `127.0.0.1`、port 为 `<shell_port>`；**强制拒绝 `Origin: null` 与任意其他 Origin，返回 `403`**）、未认证连接并发上限 **4** 且认证超时 **1 秒**；建连后首帧必须在 1 秒内发送由 `bridge.requestWsSession()` 获取的单次消费 `ws_token`（15 秒过期，绑定 `client_instance_id`）。
        *   校验通过后，原生外壳**不解析 Protobuf 载荷**，直接将原始二进制 WS 帧经已认证的 UDS/Pipe 通道透传至 `oneagent daemon`。
    *   **数据面与 PTY 背压**：
        *   `/ws/rpc` 承载 Go（`google.golang.org/protobuf`）↔ TypeScript（`protobuf-es`）二进制 Protobuf v1 `Envelope` 帧（流式事件、Diff、审批、会话与设置操作）。
        *   每个活跃 PTY 独占一条原始二进制 WS 连接 `/ws/pty/<pty_id>`，直接复用 OS TCP 接收窗口施加内核级背压（无手写 `FlowCredit` 状态机）；多窗口挂载同一 Thread 的 PTY 时，最后获得焦点的窗口持有 `PtyResize` 权；守护进程为每个活跃 PTY 维护 **256 KiB 有界环形缓冲**用于断线重连回放。
*   **统一状态机与转换表（全系统统一 `snake_case`）**：

| 实体 | 当前状态 | 触发事件 | 目标状态 | 关键副作用 |
| :--- | :--- | :--- | :--- | :--- |
| **Turn** | `running` | 收到 ACP `session/request_permission` | `approval_pending` | 写入 `approval_requests`，推送原生系统通知 |
| **Turn** | `approval_pending` | 审批 `approved` | `running` | 向 ACP 返回允许决策，继续执行 |
| **Turn** | `approval_pending` | 审批 `denied_by_user` | `running`（或由 Agent 终止为 `completed`/`failed`） | 向 ACP 返回拒绝决策，不强杀会话 |
| **Turn** | `approval_pending` | 审批超 `approval_ttl`（`denied_timeout`） | `approval_timed_out` | 返回拒绝并取消当前 Turn |
| **Turn** | `running` / `approval_pending` | 用户触发 `CancelTurn` | `cancelled_by_user` | 发送 ACP `session/cancel`，宽限期后终止子进程；取消挂起审批（`cancelled_by_user`） |
| **Turn** | `running` / `approval_pending` | 适配器子进程异常退出 | `failed_adapter_crash` | 挂起审批置 `cancelled_adapter_eof`；不影响其他 Thread |
| **Turn** | `running` / `approval_pending` | `oneagent daemon` 异常重启恢复 | `interrupted_daemon_restart` | 孤儿审批置 `cancelled_daemon_restart`；回收残留进程树并保留脏 Worktree |
| **Turn** | `running` | Agent 正常结束 | `completed` | 刷盘 NDJSON，按 `notify_on_turn_complete` 发通知 |
| **Shell→Daemon** | `connected` | Daemon IPC EOF / 重启 | `reconnecting` → `connected` | 指数退避重读 `ipc_boot_token` 重连；通知 `webview-ui` 重建 WS 而不重载页面 |
| **WebView WS** | `open` | 收到桥接 `daemon_reconnecting` 或 WS EOF | `reconnecting` → `open` | 保留 DOM、`xterm.js` 与 Diff 草稿，待桥接就绪后重新申请 `ws_token` 重连并按 `last_seq` 补拉增量 |

### 3. 冻结 ACP v1 内核、前置协议 Spike 与内部/热补丁适配器

*   **前置协议 Spike（V1a 编码硬门禁）**：在编写正式适配器前，对 Tier-1 三个驱动（`kimi`、`claude`、`codex`）完成本地实测 Spike，产出线协议抓包记录（验证握手、多轮上下文、单 Turn 取消、权限回调与 MCP 注入语义）并固化至 `docs/designs/driver-spike-notes.md`。`agy`、`pi`、`dsh` 在实测前归类为“通用可编辑 ACP 档案”，不预填未验证的默认参数。
*   **内核单协议（ACP v1 stdio）**：`oneagent daemon` 内部仅实现 `AcpStdioClient`（`initialize`、`session/new`、`session/load`、`session/prompt`、`session/cancel`、`session/update`、`session/request_permission`），分离 15 秒握手超时与活跃心跳超时。
    *   **修复原型 `authMethods` 缺陷**：`initialize` 返回非空 `authMethods` 时不再断连，仅在后续请求返回明确认证错误码时提示用户在终端完成登录。
    *   **防御性 `EnvResolver` 探测**：通过非交互登录 Shell `[$SHELL, "-l", "-c", "printf '__ONEAGENT_ENV_START__\\0'; env -0"]`（`stdin = /dev/null`、2 秒超时、按起始标记截取）解析本机 `PATH`，失败时回退至标准路径（`/opt/homebrew/bin`、`/usr/local/bin`、`~/.local/bin`、`~/.npm-global/bin`）与用户配置覆盖。
    *   **能力归属徽章判定**：`DriverCapabilities.supports_permission_interception == true && supports_mcp_injection == true` 显示 `Enforced by OneAgent`；任一为 `false` 时在对应能力项旁显示 `Delegated to CLI`。
*   **内部适配器子进程 + 单文件热补丁覆盖槽**：
    *   首方 `claude`、`codex` 适配器默认作为 `oneagent internal adapter <claude|codex>` 子进程运行，兼顾**独立 OS 进程崩溃隔离**与**单二进制部署（零额外运行时体积）**。
    *   若用户目录下存在 `~/.oneagent/adapters/<name>/adapter.toml` 及其指向的独立可执行文件，且单文件 `sha256` 校验通过、版本区间匹配，守护进程优先加载该热补丁覆盖槽，无需等待主二进制发版。`adapter.toml` 最小字段：`driver_id`、`adapter_version`、`cli_semver_range`（如 `>=1.0.0 <2.0.0`）、`binary_path`、`binary_sha256`、`supports_permission_interception`、`supports_mcp_injection`。
    *   **严守 ACP v1 边界（无守护进程侧私有权限管道）**：守护进程↔适配器之间**仅通过 ACP v1 stdio 通信**，权限请求统一走标准 `session/request_permission`。
    *   **Claude Code 适配器策略**：`oneagent internal adapter claude` 内部封装 `--permission-prompt-tool` 本地 MCP stdio 桥接并将其翻译为上游 ACP v1 `session/request_permission`；审批超时 `approval_ttl`（默认 45 秒）严格低于 Claude MCP 工具超时，桥接 EOF 时立即通知守护进程取消挂起审批；若前置 Spike 确认长驻 `stream-json` 缺乏稳定的单 Turn 中断帧，则自动降级为“按 Turn 触发 `--resume <session_id>`”模式以确保单 Turn 取消可靠。
    *   **Codex 适配器策略**：`oneagent internal adapter codex` 桥接 `codex app-server` 双向 JSON-RPC 并映射至 ACP v1 `session/request_permission`，具体线协议与版本区间由前置 Spike 锁定。

### 4. 会话编排、同 UID 边界、能力租约与异步审批

*   **领域并发模型**：`Project` → `Thread`（独立 `workspace_path`、可选 `worktree_path`、`driver_id`、`driver_session_id`、独立进程树）→ `Turn` → `EventItem`。
*   **ID 生成规范与双轨会话 ID 生命周期**：
    *   **内部实体 ID（服务端签发）**：所有核心实体主键统一由 `oneagent daemon` 生成**带类型前缀的 UUIDv7（RFC 9562）**，兼顾时间字典序、SQLite B-Tree 写入局部性、纯文件名安全性与日志排障辨识度：`prj_<uuidv7>`（Project）、`thr_<uuidv7>`（Thread，直接用于 `events/<thread_id>.ndjson` 与 Worktree 命名）、`trn_<uuidv7>`（Turn）、`apr_<uuidv7>`（Approval）、`lse_<uuidv7>`（RuntimeLease）、`mcp_<uuidv7>`（MCP Server）、`tok_<uuidv7>`（MCP Token）。
    *   **底层 CLI 会话 ID（`driver_session_id`，外部签发）**：不由 OneAgent 生成，而是在首次建立底层会话时由第三方 CLI 返回（原生 ACP v1 CLI 通过 `session/new` 返回 `sessionId`，后续重连走 `session/load`；非 ACP CLI 由 `oneagent internal adapter` 从首轮输出提取并映射为 ACP `sessionId`）并持久化至 `threads.driver_session_id`。当用户在同一 `Thread` 内切换驱动或适配器协议发生不兼容升级时，仅置空 `driver_session_id` 重新握手，本地 `threads.id`、历史 NDJSON 与 Worktree 保持不变。
*   **诚实的同 UID 信任边界**：本机 `oneagent`、外部 CLI 与适配器同属当前 OS 用户 UID。能力租约与异步审批在此模型下提供**防误操作与策略门禁护栏**，而非对抗恶意提权的强 OS 沙箱；高敏感场景可选 Linux Landlock / Windows AppContainer 包装（macOS 已弃用的 `sandbox-exec` 仅标注为尽力而为，不作为受支持安全边界）。
*   **环境变量擦除与递减租约顺序**：
    1. 拉起任何子 CLI/适配器前，强制擦除父环境中的 `ONEAGENT_MCP_TOKEN` 与 `ONEAGENT_IPC_TOKEN_PATH`。
    2. 仅当当前租约显式允许子派发且 `depth < max_depth` 时，再向子进程注入由守护进程服务端新签发的递减子 `mcp_lease_token`（绑定 `root_run_id`、`depth + 1`、`parent_lease_id`）；跨主机无共享密钥循环由 `run_ttl`、`max_turns` 与全局并发配额兜底。
    3. 远程 MCP 派发强制要求 `supports_permission_interception == true`（除非锁定只读沙箱模式）。
*   **路径规范化与审批护栏**：
    *   结构化文件写入回调检查采用**父目录规范化 + `O_NOFOLLOW`**（正确处理尚不存在的新建文件并消除符号链接 TOCTOU），默认对工作区外路径、全部点文件与隐藏配置（含 Git Worktree 内 `.git` 文件、`.claude`、`.mcp.json`、Shell rc）及所有 Shell 命令强制人工审批。
    *   `oneagent approve <id>` 执行 `isatty()` 校验防止脚本/管道误放行；无在线交互端且超 `approval_ttl` 时严格执行 Fail-Closed 自动拒绝（`denied_timeout`）。

### 5. OS 进程树监督与 Git Worktree 托管

*   **三端进程树绑定（均纯 Go `CGO_ENABLED=0` 实现）**：
    *   **macOS**：强制内部管道/套接字 `O_CLOEXEC`，子进程放入独立进程组（`setpgid`）并由 `oneagent internal watchdog` 监听继承匿名管道 EOF 后按 `-pgid` 清理进程树；
    *   **Windows**：经 `golang.org/x/sys/windows` 为每 Thread 绑定独立 Job Object（`JOB_OBJECT_LIMIT_KILL_ON_JOB_CLOSE`）；
    *   **Linux**：独立 `setsid`/PGID + `PR_SET_PDEATHSIG(SIGKILL)` + `PR_SET_CHILD_SUBREAPER`（支持用户 systemd scope 时优先独立 cgroup）。
    *   *边界说明*：macOS 或无 cgroup 环境中，若孙进程自行 `setsid()` 脱离进程组，则由启动恢复器按 `runtime_leases` 中的 PID 与进程启动时间对账尽力回收。
*   **Worktree 治理与并发锁**：
    *   同一父仓库的所有 `git worktree add/remove/merge` 操作串行经过按规范化仓库路径分片的内存互斥锁，防止 `.git/index.lock` 竞争。
    *   创建前校验目标卷剩余磁盘空间与数量上限并记录基线 `base_commit_sha` 至 `runtime_leases`；合并前检测基线 HEAD 漂移，冲突时返回结构化冲突文件列表交由用户在工作区处理；启动恢复器自动清理干净归档 Worktree，保留脏 Worktree 提示人工确认。

### 6. 混合持久化（小 SQLite `control.db` + 按 Thread 追加 NDJSON）

*   **冷热分离的持久化架构**：
    *   **`control.db`（`modernc.org/sqlite`，WAL 模式）**：仅存放控制面元数据与状态（基础 9 张表 + v4/v5 迁移列与表，`PRAGMA user_version = 5`；详见实施计划 DDL 与 §10），不包含流式增量事件体，从而保障控制面写入 P95 < 5 ms 且热备耗时毫秒级。
    *   连接与 PRAGMA 配置：写连接池 `SetMaxOpenConns(1)`（单写者串行协程，显式 `BEGIN IMMEDIATE`）、读连接池 `SetMaxOpenConns(2)`；统一设置 `PRAGMA journal_mode = WAL`、`PRAGMA synchronous = NORMAL`、`PRAGMA busy_timeout = 5000`、`PRAGMA cache_size = -1000`（每连接 1 MiB 页缓存上限，控制 RSS）、`PRAGMA wal_autocheckpoint = 1000`、`PRAGMA foreign_keys = ON`。
    *   Schema 升级（`PRAGMA user_version`）前先校验磁盘余量 ≥ `2 × db_size`，再执行 `VACUUM INTO 'control.db.bak.<ver>'` 在线热备。
    *   **`events/<thread_id>.ndjson`（按会话隔离的只追加日志）**：流式 `EventItem` 增量经内存合并后按 250 ms 或 Turn 结束边界顺序追加至对应 Thread 的 NDJSON 文件（行格式：`{"seq":1,"turn_id":"...","kind":"...","ts_ms":...,"payload":{...}}`），单条载荷上限 256 KiB；归档清理直接按文件删除，不触发 SQLite 膨胀。

### 7. 原生薄外壳、双层系统 WebView 与桥接契约

*   **真薄原生外壳职责边界**：原生外壳不维护会话树状态、不解码 Protobuf、不渲染业务列表或审批收件箱，仅实现：
    1. 窗口框架、菜单栏/托盘图标（关闭主窗口时销毁主工作台 WebView）、全局快捷键与轻量快捷输入栏；
    2. OS 原生系统通知（审批提醒、会话完成提醒，点击通知触发 `navigate(threadId)`）；
    3. 顶层文件/截图拖放拦截（禁用 WebView 导航，向 WebView 派发 `attachDroppedFiles(paths)`）；
    4. `§2` 定义的固定端口本地回环 HTTP+WS 透传桥。
*   **V1a · macOS 15+ 外壳**：Swift 6 + SwiftUI + AppKit（`NSStatusItem`、`WKWebView`、`Network.framework` 本地回环桥、`CFBundleIdentifier = ai.oneagent.client`、`LSMinimumSystemVersion = 15.0`；`--screenshot <path>` 用于自动化视觉回归，通过窗口合成 + `WKWebView.takeSnapshot` 替代不支持 WebView 的 SwiftUI `ImageRenderer`）。遵循 macOS Hardened Runtime 约束（无需禁用库校验，本地开发打包使用 Apple Silicon 必需的 ad-hoc `codesign`）。
*   **V1b · Windows / Linux 原生壳（V1a 后独立选型门禁）**：V1a 冻结控制面 JSON-RPC、回环透传桥与 JS↔Native 桥接契约后，进入 V1b 门禁评估 Windows（如轻量 Win32/WebView2 或非自包含 WinUI 3，避免 ~60–120 MB 自包含体积膨胀）与 Linux（GTK4/WebKitGTK 6 内存安全封装，Wayland Portal 降级与 `WEBKIT_DISABLE_DMABUF_RENDERER=1` 回退）的最终实现技术栈。
*   **特权 WebView（Trusted Pane，`webview-ui`）**：Vite 打包的 TS/HTML/CSS 静态资源，承载侧边栏、对话流、审批收件箱、Git Diff/行内评论（Web Worker 异步高亮）、**`xterm.js` 唯一终端模拟器**、设置表单与 Diagnostics DAG。每窗口上限 2 个特权实例，切换 Thread 仅切路由。
*   **沙箱预览 WebView（Untrusted Preview Pane）**：承载 Agent 生成的 HTML/图表预览。通过固定独立静态壳内嵌 `<iframe sandbox="allow-scripts" srcdoc=...>`（响应头附带 `Content-Security-Policy: sandbox allow-scripts; default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'; img-src data: blob:; connect-src 'none'`），零宿主桥接注入，且不透明 Origin 发出的 `Origin: null` 被主回环桥拒绝；每窗口上限 1 个实例，关闭即驱逐。
*   **JS↔Native 桥接契约（固定 JSON 消息签名）**：
    *   WebView → Shell（经 `window.webkit.messageHandlers.oneagent.postMessage` / 未来各端统一适配层 `bridge.ts`）：
        *   `requestWsSession({}) -> { rpc_ws_path: string, pty_ws_base_path: string, ws_token: string, expires_at_ms: number }`（前端基于当前 `window.location.host` 拼接同源 WS 地址）
        *   `openPath({ thread_id: string, path: string }) -> { ok: boolean, error?: string }`（路径归属与安全校验下沉至 `oneagent daemon` 执行，原生壳仅执行系统文件管理器“定位显示 Reveal”，如 macOS `NSWorkspace.activateFileViewerSelecting`，禁止直接启动 `.app`/`.command`/`.desktop`/`.lnk` 等可执行项）
        *   `clipboard({ op: "read" | "write", text?: string }) -> { ok: boolean, text?: string }`
        *   `showNotification({ title: string, body: string, thread_id: string, approval_id?: string }) -> { ok: boolean }`
    *   Shell → WebView（经 `window.__oneagentShellEvent(event)` 派发）：
        *   `{ type: "navigate", thread_id: string, view?: "chat" | "diff" | "approvals" | "terminal" }`
        *   `{ type: "attachDroppedFiles", paths: string[] }`
        *   `{ type: "daemonState", state: "reconnecting" | "connected" }`

### 8. 出站 stdio MCP 与入站 SSH 远程 MCP

*   **出站 stdio MCP（V1）**：由 `oneagent daemon` 纳入同级进程监督，按阈值执行指数退避有界重启（3 次 / 5 分钟）；当驱动 `DriverCapabilities.supports_mcp_injection == true` 时注入 ACP `session/new`（标注 `Enforced by OneAgent`），否则标注 `Delegated to CLI`。远端 HTTP/OAuth MCP 在 V1 均交由外部 CLI 原生处理。
*   **入站 SSH 远程 MCP（V1 零 HTTP 暴露面）**：通过 `ssh host oneagent mcp-stdio --token-env ONEAGENT_MCP_TOKEN` 接入单实例 `oneagent daemon` 的 `McpDispatchHandler`。`oneagent.dispatch_task` 校验作用域与驱动可拦截准入后立即返回异步 `run_id`，调用方通过 `oneagent.get_task_status(run_id)` 或 MCP 进度通知追踪 `running` / `approval_pending(approval_id)` / `approval_timed_out` / `completed` / `failed_adapter_crash` / `interrupted_daemon_restart`。

### 9. 跨平台扩展接缝与现有 macOS 原型存量迁移

*   **新兴 PC 操作系统接缝（HarmonyOS PC 等，Phase 3）**：
    1. **位置透明客户端传输**：未来沙箱桌面系统（ArkUI/ArkTS + ArkWeb）可直接经 SSH 隧道转发远端主机 `oneagent daemon` 的本地 IPC 通道，并在本地薄壳启动相同的固定回环桥，无需本地未签名子进程权限。
    2. **共享 `webview-ui` 与宿主桥接适配**：`protocol/proto/oneagent/v1/*.proto` 将生成 TypeScript（`protobuf-es`），`webview-ui` 直接复用标准 WebSocket，接入 ArkWeb 仅需适配 `§7` 定义的 4 个 WebView→Shell 方法与 3 个 Shell→WebView 事件。
*   **现有 macOS 原型迁移（对齐 [Models.swift](../../app/Sources/OneAgent/Models.swift) 与 [SettingsView.swift](../../app/Sources/OneAgent/SettingsView.swift) 全量 16 字段）**：
    *   `LegacyStateMigrator` 直接复刻 [Models.swift](../../app/Sources/OneAgent/Models.swift) 中现有的 5 个只读 `Codable` 结构体（`AgentProfile`、`MCPServer`、`ChatMessage`、`Conversation`、`LocalState`），避免手写重定义导致字段名或日期解码漂移，并支持注入 `UserDefaults` 实例用于单元测试。
    *   首次启动保留 `CFBundleIdentifier = ai.oneagent.client`，读取 `UserDefaults.standard` 的 `oneagent.local-state.v1`（保留原键，迁移成功后写入 `oneagent.migrated.v2`）：

| 旧版 `Models.swift` 字段 | 迁移处理规则 |
| :--- | :--- |
| `agents`（含 `id: UUID`、`command`、`arguments`、`enabled`、`isCustom`） | 建立 `UUID -> command -> driver_id` 映射表：`claude` → `claude`（内置适配器）、`codex` → `codex`（内置适配器）、`agy`/`pi`/`dsh` → 对应可编辑通用 ACP 档案（保留用户非空 `arguments`）；`isCustom == true` → 自定义 ACP 档案；保留 `enabled` 布尔值；原原型内置 5 个 Agent 不含 `kimi`，升级后额外预置 `kimi`（默认启用探测） |
| `servers: [MCPServer]` | 迁移至 `mcp_servers` 表（`transport = 'stdio'`，`enabled = 0` 待用户审阅确认） |
| `conversations` + `ChatMessage` | 原 `Conversation.id` 确定性映射为 `thr_<lowercase_legacy_uuid>` 以保证重复迁移幂等；Apple 2001 纪元时间戳 → Unix 毫秒；`agentID: UUID?` 经上述映射表解析为 `driver_id`（孤儿 UUID 回退至默认 `driver_id`）；保留 `isArchived`；置空 `claude`/`codex` 旧 `acpSessionID`；空 `workspacePath` 回退至全局 `workspacePath`（仍空则标 `<unassigned>`）；`ChatMessage` 过滤掉空文本 `.assistant`（`text == ""`）占位消息，`.system` 转为 `system_notice` 事件，按序写入 `turns` 与 `events/<thread_id>.ndjson` |
| `selectedAgentID`, `workspacePath` | 经 UUID 映射后写入 `settings` 表（`default_driver_id`、`last_workspace_path`） |
| `appearance` | `"自动"` → `system`，`"浅色"` → `light`，`"深色"` → `dark`（未知值回退 `system`） |
| `permissionMode` | `"询问"` → `ask`，`"始终拒绝"` → `deny_all`（未知值回退 `ask`） |
| `readingWidth` | `"标准"` → `standard`，`"宽屏"` → `wide`，`"全宽"` → `full`（未知值回退 `standard`） |
| `showContextNotice` | 按 [SettingsView.swift](../../app/Sources/OneAgent/SettingsView.swift) 实际绑定语义（“会话结束时通知”）迁移为 `settings.notify_on_turn_complete` |
| `showDetailedLogs`, `showHooks`, `menuBarEnabled`, `autoTitle` | 1:1 迁移至 `settings` 表并在 V1 生效（`autoTitle` 控制首条消息自动截取前 32 字作标题） |
| `keepAwake`, `recommendNextPrompt`, `searchEngine` | 存入 `settings.legacy_*` 保留键，V1 暂不激活，供 Phase 2 复用 |

### 10. v3.2 核心体验与稳定性契约（Cross-driver Handoff / Subagent / Checkpoint）

#### 10.1 单实例与运行目录安全契约

*   **严格 per-login-session 作用域**：默认路径派生一个经跨端一致字节级清洗的 `session_scope`（最多 64 字节，仅 `[A-Za-z0-9._-]`）：
    *   macOS：`getaudit_addr(&info, sizeof(info)).ai_asid` → `asid-<n>`（fallback `SECURITYSESSIONID` → `sec-*`）；纯 Go raw syscall `SYS_GETAUDIT_ADDR` 与 Swift `Darwin.getaudit_addr` 返回同一 audit session ID。
    *   Windows：`ProcessIdToSessionId(GetCurrentProcessId())` / C# `Process.GetCurrentProcess().SessionId` → `win-<n>`；Named Pipe 为 `\\.\pipe\oneagentd-<user_sid>-<scope>`。
    *   Linux：优先 `/proc/self/sessionid`（跳过未设置哨兵 `4294967295`）→ `audit-<n>`，fallback `XDG_SESSION_ID` → `xdg-*`。
    *   测试/自动化可用 `ONEAGENT_SESSION_ID` 显式注入 → `custom-<sanitized>`；若平台无可靠会话 ID，则回退 legacy 每用户路径。
*   **默认目录布局**：macOS `~/Library/Application Support/OneAgent/sessions/<scope>`；Windows `%LOCALAPPDATA%\OneAgent\sessions\<scope>`；Linux data `$XDG_DATA_HOME/oneagent/sessions/<scope>`（或 `~/.local/share/oneagent/sessions/<scope>`），run 为 `$XDG_RUNTIME_DIR/oneagent/sessions/<scope>`（若设置）否则 `<data_dir>/run`。每个 session 拥有独立 `control.db`、NDJSON、`run/oneagentd.sock`（或 Named Pipe）、`run/ipc_boot_token`、`run/oneagentd.lock`、`run/oneagent-gui.lock`，避免 SQLite 单写者与 `RecoverAfterRestart` 跨会话干扰。
*   **显式 override 不变**：`ONEAGENT_DATA_DIR`（含 macOS `--data-dir` 与 perf_gate 隔离目录）保持自包含 `<override>/run` 布局，不追加 `sessions/<scope>`；Windows test pipe 继续按 endpoint FNV-1a 哈希映射。
*   守护进程启动最早阶段调用 `platform.AcquireInstanceLock(paths.LockPath)`，锁文件为 `<run_dir>/oneagentd.lock`；获取失败时不触碰既有 `oneagentd.sock`、`ipc_boot_token` 或 `control.db`，向 stderr 输出结构化原因（含 `lock_path`、`session_scope`、健康状态与可选 `pid`）后退出；`daemon.status` 同样返回非敏感 `session_scope` 便于诊断。
*   三端 GUI 单实例与 daemon 同 scope：macOS 以 `DataDir/run/oneagent-gui.lock` 为权威锁（`NSRunningApplication` 仅用于激活，不跨会话阻断）；Linux `QLocalServer` 名为 `oneagent-linux-gui-<uid>-<scope>`；Windows `Local\...` Mutex/Event 与 `AppInstance` key 追加 scope 后缀。`--screenshot`/显式隔离 `--data-dir` 保持独立并行能力。
*   锁文件仅用于互斥判定，不承载 token/密钥；日志只记录 `lock_path`、`session_scope` 与 PID，不记录 token/密钥环境变量原值；legacy 每用户目录保持不破坏（不删除既有 socket/token），旧数据可经 `ONEAGENT_DATA_DIR` 显式访问。完整 EGM 设计与代码评审记录见 [session-scoped-instance-isolation.md](session-scoped-instance-isolation.md)。

#### 10.2 动态能力、模型 / 强度 / 权限模式与上下文压缩

*   `driver.capabilities`（请求 `{driver_id, workspace_path?}`）：返回 `driver_id`、`models[{id,label,context_window,supports_effort,default_effort}]`、`effort_levels[]`、`permission_modes[{id,label,description}]`、`slash_commands[{name,description,args_hint,source}]`、`context_window`、`compaction_threshold` 及驱动能力归属字段。
*   `thread.update_config`（请求 `{thread_id, model, reasoning_effort, permission_mode}`）：按驱动能力归一化并持久化至 `threads.model/effort/permission_mode`，下一轮 `turn.start` 自动携带当前配置；三端 `ComboBox`/下拉修改后即时生效。
*   `context.usage` 事件：`{thread_id, turn_id?, context_used_tokens, context_window, context_percent, compaction_threshold, approx, compacted?, needs_compaction?, input_tokens?, output_tokens?, cache_read_input_tokens?, cache_creation_input_tokens?, cache_hit_percent?, ttft_ms?, gen_tps?, e2e_tps?, total_duration_ms?}`；`approx=true` 为流式估算值，仅用于实时展示，不落最终指标。
*   `thread.compact`（请求 `{thread_id, focus_note?, automatic?}`）：优先调用驱动原生 `/compact`（`method="native"`），不可用时由 Go 核心生成结构化摘要（`method="core_summary"`）；返回 `{thread_id, method, summary, focus_note, previous_session_id, tokens_before, tokens_after, context_percent, compacted_at_ms}`，并将摘要持久化至 `threads.context_summary`。压缩后下一轮在新会话首条提示中注入 `[End of compacted summary]` 区块；事件 `context.compacted` 驱动三端渲染压缩分隔卡（含摘要展开/收起）。
*   **TPS 指标口径**：`gen_tps = output_tokens / 生成阶段耗时`，`e2e_tps = output_tokens / 端到端耗时`，`ttft_ms` 为首 token 延迟；`turns` 表记录 `input_tokens/output_tokens/cache_read_tokens/ttft_ms/gen_tps`，三端在助手消息底部显示 `tok/s · TTFT · output` 及悬停详情。

#### 10.3 跨驱动交接（`thread.handoff` 与 10 KiB 胶囊）

*   RPC `thread.handoff`（请求 `{thread_id, to_driver_id, breakpoint?}`）返回 `{thread_id, from_driver_id, to_driver_id, segment_id, capsule, capsule_json, capsule_bytes, prompt, created_at_ms}`。要求 thread 未归档、无活跃 Turn、目标驱动可用且与当前驱动不同。
*   **`HandoffCapsule`**（`version=1`）字段：`thread_id`、`from_driver_id`、`to_driver_id`、`original_goal`（首条用户消息截断）、`recent_decisions[]`（最近助手输出摘要）、`worktree{path, branch, base_commit, git_status[], git_diff_stat}`、`unresolved_comments[{file_path, line_number, author, body}]`（最多 20 条 open 评论）、`breakpoint_request`、`generated_at_ms`。序列化后严格裁剪至 **≤ 10 KiB（10240 字节）**；超限时按评论/决策/文本优先级截断并保留 breakpoint 与目标。
*   持久化与生效：写入 `thread_driver_segments` 并追加 `driver.handoff` NDJSON 事件；更新 `threads.driver_id = to_driver_id` 且清空 `driver_session_id`；下一轮 `turn.start` 检测到最新交接段后自动在新驱动提示词前置 `A cross-driver handoff capsule was prepared for you...` + 胶囊渲染文本；三端时间线插入可展开交接卡（展示字节数、目标、决策、工作树状态、diff stat、未解决评论、断点）。
*   **配额/限流归一化**：`internal/drivererr` 识别配额耗尽与速率限制文本；适配器以 ACP 错误 `data{error_code, suggested_handoff_drivers}` 返回，Turn 以 `state=failed_limit_exceeded` 结束且不产生通用错误横幅。三端显示琥珀色转交横幅，提供 `Relay to <driver>` 一键触发 `thread.handoff`（`breakpoint` 取最近一条用户提示），以及驱动切换二次确认弹窗。

#### 10.4 并行子代理（`subagent.*` 与线程树）

*   线程模型扩展：`threads.parent_thread_id`、`role`（`primary` | `subagent`）、`isolation_mode`（`readonly` | `worktree`）。
*   `subagent.spawn`（请求 `{parent_thread_id, prompt, driver_id?, isolation_mode?, title?}`）：创建子线程并立即启动首轮，返回 `{subagent, thread_id, turn_id, trace_id}`。`readonly` 模式在提示词前置只读约束；`worktree` 模式为子线程创建独立 Git Worktree（线程记录 `worktree_path/worktree_branch`），默认隔离模式为 `readonly`。
*   `subagent.list`（`{parent_thread_id}`）返回 `{parent_thread_id, subagents[{thread_id, parent_thread_id, title, driver_id, isolation_mode, status, last_turn_state, active_turn_id, worktree_path, worktree_branch, last_assistant_text, created_at_ms, updated_at_ms}]}`；`subagent.cancel` 取消活跃 Turn；`subagent.collect` 返回 `{subagent, thread_id, output, turn_id}`（最新助手输出）。
*   事件：父线程收到 `subagent.spawned`（payload `{parent_thread_id, subagent, thread_id, turn_id, trace_id, prompt}`）及持久化事件；父子 `thread.updated` 驱动线程列表刷新。三端侧边栏将子代理嵌套显示在父线程下（可折叠），主视图提供并行子代理卡片（状态点、驱动、隔离模式、取消/收集/打开）。

#### 10.5 轮次级 Git Checkpoint（`checkpoint.*`）

*   每轮 `StartTurn` 入口调用 `CreateTurnCheckpoint`：在 Git 工作区使用临时 `GIT_INDEX_FILE` 执行 `git add -A` + `git write-tree` + `git commit-tree` 生成快照提交，更新引用 `refs/oneagent/checkpoints/<thread_id>/<turn_id>`（并写入 `turn_checkpoints`：`id, thread_id, turn_id, ref, commit_sha, tree_sha, parent_sha, label, diff_stat, created_at_ms, restored_at_ms`）。非 Git 工作区不阻断 Turn，仅不创建快照（`checkpoint.list` 为空；restore 返回 `ERR_CHECKPOINT_UNAVAILABLE`）。
*   `checkpoint.list`（`{thread_id}`）→ `{thread_id, checkpoints[]}`；`checkpoint.diff`（`{thread_id, checkpoint_id?, turn_id?}`）→ `{thread_id, checkpoint_id, turn_id, diff}`（快照提交与当前工作树统一 diff）；`checkpoint.restore`（`{thread_id, checkpoint_id?, turn_id?}`）→ `{thread_id, checkpoint, restored: true}`。
*   恢复保护：存在活跃 Turn 时返回 `ERR_TURN_RUNNING`；恢复前为当前状态创建安全引用 `refs/oneagent/checkpoints/<thread_id>/pre_restore_<ms>`；恢复工作树与暂存区（clean 移除快照后新增文件），写回 `restored_at_ms` 并通过 `checkpoint.updated`（`action=restored, checkpoint, safety_ref`）通知三端；普通创建也发出 `checkpoint.updated`。
*   三端助手消息底部在存在对应 checkpoint 时显示“查看快照差异 / 恢复到此轮”，分别打开差异弹窗与带安全快照说明的确认弹窗；恢复后展示提示横幅并刷新 Diff。

#### 10.6 MCP 工具面与安全边界

*   `mcp.call` 在既有工具基础上支持 `tools/list`（返回 `orchestrator.MCPToolDefinitions()`）与：`oneagent.subagent_spawn`（write）、`oneagent.subagent_list`（read）、`oneagent.subagent_collect`（read）、`oneagent.subagent_cancel`（write）、`oneagent.handoff`（write）、`oneagent.checkpoint_list`（read）、`oneagent.checkpoint_diff`（read）、`oneagent.checkpoint_restore`（write）。
*   每次调用强制校验 lease 有效性与 scope：写工具要求租约具备写权限，否则返回 `ERR_MCP_SCOPE_DENIED`；响应保留基础 `{ok, thread_id, scope, method}` 字段以兼容既有调用方。所有路径归一化、租约与审计事件沿用既有 `internal/diag` / NDJSON 记录，且不输出 token 原值。
*   新增稳定错误码：`ERR_DRIVER_QUOTA_EXHAUSTED`、`ERR_DRIVER_RATE_LIMITED`、`ERR_CHECKPOINT_NOT_FOUND`、`ERR_CHECKPOINT_UNAVAILABLE`、`ERR_SUBAGENT_NOT_FOUND`、`ERR_SUBAGENT_NOT_ALLOWED`、`ERR_MCP_SCOPE_DENIED`；与 `ERR_TURN_RUNNING`、`ERR_THREAD_NOT_FOUND` 一并通过 RPC `error_code` 返回。
*   客户端实现一致性：macOS（SwiftUI+AppKit）、Windows（WinUI 3）与 Linux（Qt 6）均实现上述三组 UI 与双语文案；所有新增 Go 二进制继续使用 `CGO_ENABLED=0`、单文件 `< 18 MB`，客户端零 WebView、零本地 TCP 监听端口。

## 全链路 Debug 性能追踪与跨平台日志规范（Observability & Tracing Contract）

为保证 **Go 核心** 与 **macOS / Windows / Linux / HarmonyOS PC** 四端原生客户端在端到端延迟分析、慢调用定位与常驻内存（RSS）回归测试中具备完全一致的可观测性，全平台统一遵循以下契约：

### 1. 统一触发开关与零开销约定

*   **统一开关**：仅在环境变量 `ONEAGENT_DEBUG=1`（兼容 `true`/`yes`/`on`）或 CLI/App 启动参数 `--debug` 启用时，激活全链路 Span 计时与 JSONL 落盘。
*   **子进程自动透传**：各端原生客户端拉起内嵌 `oneagent daemon`，以及 `oneagent daemon` 拉起内置适配器（如 `oneagent internal adapter claude`）或辅助子进程时，若当前处于 Debug 模式，**必须**自动向子进程透传 `ONEAGENT_DEBUG=1`（及对应 `--debug` 标志），保证一次调试覆盖整条进程树。
*   **Release 零开销红线**：
    *   Release 默认日志级别为 `info`/`warn`（关闭 Debug 追踪）。
    *   关闭 Debug 时，所有 `StartSpan` / `beginSpan` / `RecordEvent` 热路径必须基于单次原子布尔读取立即短路返回静态 no-op 句柄，**禁止**产生字符串拼接、JSON 序列化、堆分配或 `<data_dir>/logs/` 目录与文件的创建/写入（Go 侧由 `testing.AllocsPerRun == 0` 门禁守护）。

### 2. 跨进程统一 JSONL 日志 Schema 与落盘路径

*   **落盘路径与轮转策略**：
    *   统一写入 `<data_dir>/logs/<component>-debug.jsonl`，目录权限 `0700`，文件权限 `0600`（Windows 侧使用当前用户 SID ACL）。
    *   标准 `<component>` 命名：`daemon`、`macos`、`windows`、`linux`、`harmonyos`。
    *   单文件体积达到 **10 MB** 自动轮转（`.1`、`.2`），磁盘上每个组件**最多保留 3 份**文件（当前活跃文件 + 最多 2 份历史归档），防止长期调试打满磁盘。
*   **强制公共字段（JSONL 单行结构）**：

| 字段 | 类型 | 必填 | 说明 |
| :--- | :--- | :--- | :--- |
| `ts_ms` | `int64` | 是 | Unix 毫秒时间戳（跨端统一排序主键） |
| `level` | `string` | 是（或默认 `debug`/`info`） | 日志级别（`debug` / `info` / `warn` / `error`） |
| `component` | `string` | 是 | 产出来源组件：`daemon` / `macos` / `windows` / `linux` / `harmonyos` |
| `layer` | `string` | 是 | 所属架构分层：`ui` / `ipc-client` / `ipc-server` / `storage` / `orchestrator` / `acp` / `adapter-*`（实现可细分子前缀如 `macos.ui`、`macos.uds`、`macos.mem`、`adapter.claude`） |
| `trace_id` | `string` | 跨层调用必填 | 端到端链路唯一标识（8–16 字节随机 hex 或 `trc_` 前缀 ID） |
| `op` | `string` | 是 | 具体操作名（如 `approval.resolve`、`sqlite.write_tx`、`session/prompt`、`app.first_frame`、`memory.sample`） |
| `dur_ms` | `float64` | Span 必填 | 耗时（毫秒，精确到 `0.01 ms`） |
| `bytes_in` | `int` | 建议 | 本次操作输入负载字节数 |
| `bytes_out` | `int` | 建议 | 本次操作输出负载字节数 |
| `rss_mb` | `float64` | 周期采样必填 | 进程物理常驻内存（MB，精确到 `0.01 MB`；Debug 模式下每 30 秒采样一次客户端及关联 daemon 的 `daemon_rss_mb`） |
| `err_code` | `string` | 失败必填 | 稳定、语言无关结构化错误码（如 `ERR_UNAUTHENTICATED`、`ERR_APPROVAL_EXPIRED`、`ERR_PATH_ESCAPE`） |
| `slow` | `bool` | 超阈值必填 | 超过慢调用阈值时标记为 `true`（如存储层 `> 20ms`，或全局慢调用分析阈值 `--slow-ms`） |

*   **分层附加细粒度字段（可选）**：
    *   `ipc-client`：`encode_ms`、`uds_rtt_ms` / `pipe_rtt_ms`、`decode_ms`。
    *   `ipc-server`：`read_ms`（仅计帧体读取，剔除长连接空闲等待）、`dispatch_ms`、`write_ms`。
    *   `storage`：`lock_wait_ms`、`commit_ms`。
    *   `orchestrator`：`lock_wait_ms`、`git_ms`、`wait_ms`（审批等待耗时）。
    *   `acp` / `adapter-*`：`ttfb_ms`（首包延迟）。

### 3. `trace_id` 透传契约与统一分析入口

*   **请求信封透传**：
    *   每次由原生客户端发起的本地 UDS / Named Pipe JSON-RPC 2.0 请求，在请求信封顶层携带 `"trace_id"` 字段（8–16 字节随机 hex 或 `trc_<16hex>`）。
    *   `oneagent daemon` 收到请求后提取 `trace_id`（若外部调用未携带且处于 Debug 模式则自动生成），注入 `context.Context`，并沿 **IPC 路由 → SQLite `WithWriteTx` / NDJSON `EventLogStore` → Git Worktree 锁与命令 → 审批状态机 → ACP / 内置适配器** 全链路透传；响应信封原样回显 `trace_id`。
*   **跨平台统一离线/实时分析入口**：
    *   `oneagent inspect --trace [--slow-ms N] [--once]` 统一读取并实时尾随 `<data_dir>/logs/*.jsonl`，将 Go `daemon` 与当前 OS 原生客户端日志按 `ts_ms` 合并排序，按 `trace_id` 还原端到端耗时瀑布，并高亮标注超过 `--slow-ms`（默认 `50 ms`）或带有 `slow=true` / `err_code` 的异常 Span。

### 4. 安全脱敏红线

*   **严禁记录明文凭据**：任何日志输出（含 `stderr`、JSONL 文件、OS 原生系统日志与 Profiler Signpost 附注）均**禁止**打印 `ipc_boot_token`、`mcp_lease_token`（含 `oal_*` 前缀）、第三方模型/云服务 API Key、Authorization/Cookie 凭据原文以及敏感环境变量原值（如 `ONEAGENT_SECRET_*`、`AWS_SECRET_ACCESS_KEY`、`GITHUB_TOKEN` 等）。
*   **最小披露原则**：鉴权、租约与环境变量相关日志仅允许记录校验结果（成功/失败）、结构化 `err_code` 与脱敏占位符或字节长度（如 `[REDACTED len=64]`、`token_bytes`）。
*   **自动拦截门禁**：Go（`internal/diag.RedactAttr`）与各端原生诊断模块必须在序列化前对敏感键名和敏感值模式执行统一兜底脱敏，并通过单元测试验证零明文泄露。

### 5. 各端原生性能探针映射（V1a / V1b / Phase 3 遵循）

| 平台 / 运行时 | 结构化日志与原生 Profiler 探针 | 进程物理内存（`rss_mb`）原生采样 API | 对应剖析工具 |
| :--- | :--- | :--- | :--- |
| **Go 核心（全平台 `CGO_ENABLED=0`）** | 标准库 `log/slog`（零第三方依赖）+ `daemon-debug.jsonl` | `runtime.MemStats` / 宿主机 OS 探针 | `oneagent inspect --trace` / `go tool pprof` |
| **macOS 15+（V1a · Swift 6）** | `os.Logger` + `OSSignposter`（`subsystem: "ai.oneagent.client"`）+ `macos-debug.jsonl` | `task_info(MACH_TASK_BASIC_INFO)`（自身）与 `proc_pidinfo(PROC_PIDTASKINFO)`（daemon） | Xcode Instruments (Points of Interest / Time Profiler) |
| **Windows 11（V1b · WinUI 3 / C#）** | `ETW` / `System.Diagnostics.Tracing.EventSource` + `windows-debug.jsonl` | `GetProcessMemoryInfo`（`PROCESS_MEMORY_COUNTERS_EX.WorkingSetSize` / `PrivateUsage`） | Windows Performance Analyzer (WPA) / Visual Studio Profiler |
| **Linux（V1b · Qt 6 / C++）** | `QLoggingCategory` + 可选 `systemd-journald` + `linux-debug.jsonl` | 读取 `/proc/self/statm` 与 `/proc/<daemon_pid>/statm`（RSS 页数 × `sysconf(_SC_PAGESIZE)`） | `journalctl` / `perf` / Hotspot |
| **HarmonyOS PC（Phase 3 · ArkTS）** | `HiLog` + `HiTraceMeter` + `harmonyos-debug.jsonl` | `hidebug.getPss()` / `hidebug.getNativeHeapSize()` | DevEco Studio Profiler |

## Alternatives Considered

### Alternative A: 使用 C++20（CMake + Ninja + vcpkg + Boost + Abseil）作为核心语言

*   **Pros**：无 GC 停顿、可直接链接系统 C/C++ 库、底层内存布局控制精细。
*   **Cons**：静态链入 Protobuf/Abseil、Boost 与 OpenSSL 后三端冷构建慢、双二进制未压缩体积达 20–35 MB，且需要额外配置 ASan/UBSan/TSan、libFuzzer 与符号隔离来补齐内存安全与跨编译器 ABI 风险。
*   **Reason for Rejection**：Go 1.24+ 单二进制在相近或更小的安装包体积下直接提供内存安全、秒级增量单测、原生竞态检测与 `CGO_ENABLED=0` 交叉编译。

### Alternative B: 使用 Rust 作为核心语言

*   **Pros**：无 GC 内存安全、Cargo 单工具链、生态中已有成熟的异步与跨平台绑定库。
*   **Cons**：全量与增量编译耗时高于 Go，复杂异步状态机与跨平台进程/PTY 生命周期的所有权建模成本较高，对本项目高频测试迭代（如每日多轮协议与编排回归）收益不及 Go。
*   **Reason for Rejection**：在本地编排守护进程场景下，Go 的开发与增量测试吞吐显著更优，且 GC 停顿在毫秒级 IPC 与 CLI 调度中不构成瓶颈。

### Alternative C: 原生外壳直连守护进程 TCP Loopback WS 或三端自建平台专属二进制桥

*   **Pros**：直连守护进程 WS 省去原生壳约 150 行本地透传代码；平台专属桥（`WKURLSchemeHandler` / `PostSharedBufferToScript` / `WebKitGTK Custom URI`）不绑定任何本地端口。
*   **Cons**：自定义 Scheme 触发 `Origin: null` 导致 CSWSH 与未认证连接耗尽风险，且守护进程重启换端口会迫使 WebView 重载丢失终端与 Diff 评论；三端平台专属桥则引入不对称推拉语义与二次编解码维护成本。
*   **Reason for Rejection**：由原生外壳托管固定端口本地回环 HTTP+WS 透传桥，彻底拒绝 `Origin: null`、消除守护进程 TCP 监听、保障守护进程重启时 WebView 零重载且原生壳零 Protobuf 解码。

### Alternative D: 将非 ACP 适配器拆为独立二进制 / Node.js 脚本 vs 内嵌子命令

*   **Pros**：独立 Go 二进制可独立发版；Node.js `.mjs` 脚本开发快捷。
*   **Cons**：独立编译 2 个 Go 适配器会重复打包 Go 运行时（增加约 10 MB 体积与多平台签名产物），并破坏 SSH 远端单二进制部署；Node.js 脚本引入隐性外部运行时依赖。
*   **Reason for Rejection**：首方适配器内嵌为 `oneagent internal adapter <name>` 子进程（同级崩溃隔离、增量体积 ~0 MB、保持真正单二进制），同时提供可选的单文件 `sha256` 热补丁覆盖槽以解耦上游协议紧急变更。

### Alternative E: 全量状态放入单 SQLite 库 vs 混合持久化（小 SQLite + NDJSON）

*   **Pros**：单 SQLite 库查询统一，无需管理额外事件日志文件。
*   **Cons**：当流式 `turn_events` 累积至数百 MB 至 2 GiB 时，与高频 `< 5 ms` 控制面写入争抢单写者锁，并显著拖慢启动前 `VACUUM INTO` 热备；拆成两个 SQLite 库则会翻倍 `modernc.org/sqlite` 页缓存内存。
*   **Reason for Rejection**：采用轻量 `control.db`（WAL + 1 MiB 页缓存上限）加按 Thread 隔离的只追加 NDJSON，兼顾事务一致性、低内存与快速备份/归档清理。

## Risks & Mitigations

### 量化扩展上限（Hard Scalability Ceilings）

| 资源维度 | V1 默认上限 | 超限行为 |
| :--- | :--- | :--- |
| 全局并发活跃 Agent 数 | 默认 `3`（可配置上限 `8`） | 拒绝新派发并返回 `RESOURCE_EXHAUSTED` |
| 单次远程任务 `max_turns` / `run_ttl` | `50` 轮 / `30` 分钟（租约可调低） | 优雅取消当前 Turn 并收敛为 `failed_limit_exceeded` |
| 远程派发递归深度 `max_depth` | 默认 `2`（上限 `4`） | 拒绝子派发并返回 `PERMISSION_DENIED` |
| 审批等待墙钟 `approval_ttl` | 默认 `45` 秒（严格低于 Claude MCP 超时） | Fail-Closed 自动拒绝（`denied_timeout`） |
| 本地回环桥未认证 WS 并发 / 超时 | `4` 条 / `1` 秒 | 直接关闭连接并返回 `429` / `4401` |
| 单项目活跃 Git Worktree 数 | 上限 `16` | 创建前提示先清理已归档 Worktree |
| 单条 `EventItem` 存储载荷 | 上限 `256 KiB` | 超限截断并提示查看原始文件/Diff |
| 单次可视化 Diff 渲染规模 | 上限 `2 MiB` / `50,000` 行 | 切换为按文件惰性分页拉取 |
| 每活跃 PTY 环形重放缓冲 | `256 KiB` | 覆盖最旧字节，防内存膨胀 |
| 历史事件总磁盘占用告警 | `2 GiB` 软告警 | 告警并引导归档清理旧会话 NDJSON |
| 单窗口 WebView 实例池 | 特权视图 `<= 2` + 沙箱预览 `<= 1` | 切 Thread 仅切路由；关闭预览立即驱逐 |
| 挂起待审批队列上限 | 全局 `64` 条 | 超限直接 Fail-Closed 拒绝 |
| stdio MCP Server 退避重启上限 | `3` 次 / `5` 分钟 | 超限暂停重启并在 UI 标记异常 |
| Worktree 创建前磁盘最低余量 | `2 GiB`（可配置） | 拒绝创建并返回磁盘不足提示 |

### 主要架构风险与缓解措施

1. **上游 CLI 协议漂移与取消语义不一致**：`claude` 与 `codex` 非公开稳定协议可能随上游更新变化。**缓解**：V1a 编码前必须完成 Tier-1 协议 Spike；`claude` 适配器预设 `--resume` 降级路径与 `approval_ttl < MCP 超时` 约束；保留 `~/.oneagent/adapters/<name>` 单文件热补丁覆盖槽。
2. **本地回环桥安全边界**：本机恶意网页若尝试连接 `127.0.0.1:<shell_port>` 可能构成 CSWSH。**缓解**：严格锁定单端口 `Origin`、彻底拒绝 `Origin: null`、未认证 WS 上限 4 条与 1 秒认证超时、单次消费 `ws_token`（15 秒过期）；沙箱预览使用不透明 Origin + `connect-src 'none'` 且零桥接注入。
3. **同 UID 信任边界与路径越界**：外部 CLI 与守护进程同 UID 运行。**缓解**：明确同 UID 为防误操作护栏；父目录规范化 + `O_NOFOLLOW` 防止符号链接 TOCTOU；`openPath` 由守护进程校验且仅执行文件管理器定位显示（Reveal）；`oneagent approve` 强制 `isatty()` 校验。
4. **无头 SSH 断连杀进程与多工具并发写锁**：Linux `KillUserProcesses=yes` 会在 SSH 断开时清理自动拉起的守护进程；CLI 与守护进程同时写 SQLite 会引发锁冲突。**缓解**：自动拉起无头实例支持 10 分钟空闲退出，持久化场景文档化 `systemd --user` + `linger`；`oneagent token` 一律走守护进程 IPC 单写者通道。

## Non-Functional Requirements

*   **Security & Privacy**：
    *   Local IPC 强制 OS 对端校验（`PEERCRED`/SDDL）+ 启动轮换 `ipc_boot_token`（`0600`）+ 16 MiB 单帧上限；
    *   桌面端回环桥按 `§2` 契约严格锁定单端口 `Origin`、拒绝 `Origin: null`、强制 1 秒首帧认证；`oneagent daemon` 零 TCP 监听；
    *   `openPath` 仅允许工作区白名单内的 Reveal 定位显示，禁止直接执行文件；父环境敏感令牌在启动子进程前强制擦除。
*   **Performance & Latency（目标值，需在骨架实测后校准为 CI 硬门禁）**：
    *   安装包体积目标：核心 Go 单二进制（`CGO_ENABLED=0 -trimpath -ldflags="-s -w"`，禁用 UPX）未压缩目标 < 18 MB、压缩后目标 < 8 MB（最小骨架落盘后按实测值设定 CI 阈值）；macOS 整包 `.dmg` 目标 < 25 MB；
    *   空闲常驻内存目标：`oneagent daemon` < 25 MB；macOS 原生薄外壳托盘常驻 < 50 MB；主窗口激活单特权 WebView 池 < 160 MB；
    *   延迟与测试效率目标：控制面/审批帧 P95 < 5 ms；PTY 端到端延迟 < 15 ms；修改单个 Go 核心包后 `go test -race ./...` 增量测试 < 3 秒。
*   **Observability & Rollback**：
    *   全链路 W3C `trace_id`/`span_id` 贯穿守护进程、内部适配器、子 Agent 派发与审批队列；提供 `oneagent inspect --follow` 与脱敏诊断包导出；
    *   SQLite 仅向前增量迁移并在升级前完成 2× 空间检查与 `VACUUM INTO` 热备；macOS 原型保留 `UserDefaults.standard` 原键供回滚。

## Future Improvements

*   **V1b 跨平台原生薄外壳门禁（Windows / Linux）**：在 V1a 冻结控制面 JSON-RPC、本地回环透传桥与 JS↔Native 桥接契约后，评估并实施 Windows 与 Linux 薄原生外壳（按轻量化体积目标选型，避免重型自包含 UI 运行时膨胀）。
*   **Phase 2 凭证库、本地 Skill 钉扎与内置模型/云端能力**：按实际消费需求引入三端 `SecretStore`、本地 Skill 确定性 `sha256` 源码审阅钉扎、出站 HTTP/OAuth PKCE MCP、私网 `mcp-http` 代理、跨设备声明式 TOML 同步、内置直连多模型适配器、PR/CI 追踪与 Cron 自动化。
*   **Phase 3 HarmonyOS PC 远端工作台与移动端伴侣**。

## Additional Resources

*   前期架构概念简报：[concepts_brief.md](../../concepts_brief.md)
*   v2.2 综合评审报告与 69 条追溯矩阵：[consolidated_review_report.md](../../consolidated_review_report.md)
*   现有 macOS 原型源码：[Models.swift](../../app/Sources/OneAgent/Models.swift)、[ACPConnection.swift](../../app/Sources/OneAgent/ACPConnection.swift)、[SettingsView.swift](../../app/Sources/OneAgent/SettingsView.swift)

## Detailed Implementation Plan

所有路径均相对于仓库根目录。V1a（步骤 #0–#13）交付前置协议 Spike、Go 单二进制核心、`webview-ui`、macOS 15+ 原生薄外壳、全套测试与旧原型清理；V1b（Windows/Linux）作为 V1a 验收冻结后的独立门禁单独排期。

### Core Schemas (`control.db` DDL & Protocol Contracts)

#### SQLite `control.db` DDL（`PRAGMA user_version = 1`）

```sql
CREATE TABLE projects (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    root_path TEXT NOT NULL UNIQUE,
    is_git_repo INTEGER NOT NULL DEFAULT 0,
    created_at_ms INTEGER NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

CREATE TABLE threads (
    id TEXT PRIMARY KEY,
    project_id TEXT REFERENCES projects(id) ON DELETE SET NULL,
    title TEXT NOT NULL,
    driver_id TEXT NOT NULL,
    driver_session_id TEXT,
    workspace_path TEXT NOT NULL,
    worktree_path TEXT,
    worktree_branch TEXT,
    base_commit_sha TEXT,
    is_archived INTEGER NOT NULL DEFAULT 0,
    last_event_seq INTEGER NOT NULL DEFAULT 0,
    created_at_ms INTEGER NOT NULL,
    updated_at_ms INTEGER NOT NULL
);
CREATE INDEX idx_threads_project_updated ON threads(project_id, is_archived, updated_at_ms DESC);

CREATE TABLE turns (
    id TEXT PRIMARY KEY,
    thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
    trace_id TEXT NOT NULL,
    root_run_id TEXT,
    parent_lease_id TEXT,
    depth INTEGER NOT NULL DEFAULT 0,
    state TEXT NOT NULL CHECK (state IN (
        'running','approval_pending','approval_timed_out',
        'completed','cancelled_by_user','failed_adapter_crash',
        'failed_limit_exceeded','interrupted_daemon_restart'
    )),
    started_at_ms INTEGER NOT NULL,
    ended_at_ms INTEGER
);
CREATE INDEX idx_turns_thread_state ON turns(thread_id, state);

CREATE TABLE approval_requests (
    id TEXT PRIMARY KEY,
    turn_id TEXT NOT NULL REFERENCES turns(id) ON DELETE CASCADE,
    thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
    driver_id TEXT NOT NULL,
    tool_name TEXT NOT NULL,
    action_summary TEXT NOT NULL,
    target_path TEXT,
    raw_payload_json TEXT NOT NULL,
    state TEXT NOT NULL CHECK (state IN (
        'pending','approved','denied_by_user','denied_timeout',
        'cancelled_by_user','cancelled_adapter_eof','cancelled_daemon_restart'
    )),
    expires_at_ms INTEGER NOT NULL,
    resolved_by TEXT,
    created_at_ms INTEGER NOT NULL,
    resolved_at_ms INTEGER
);
CREATE INDEX idx_approvals_state_expires ON approval_requests(state, expires_at_ms);

CREATE TABLE runtime_leases (
    id TEXT PRIMARY KEY,
    thread_id TEXT NOT NULL REFERENCES threads(id) ON DELETE CASCADE,
    kind TEXT NOT NULL CHECK (kind IN ('process_tree','worktree','mcp_server')),
    pid INTEGER,
    pgid INTEGER,
    process_start_ms INTEGER,
    resource_path TEXT,
    state TEXT NOT NULL CHECK (state IN ('active','released','dirty_retained')),
    created_at_ms INTEGER NOT NULL,
    updated_at_ms INTEGER NOT NULL
);
CREATE INDEX idx_leases_state_kind ON runtime_leases(state, kind);

CREATE TABLE mcp_servers (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL UNIQUE,
    transport TEXT NOT NULL CHECK (transport IN ('stdio')),
    command TEXT NOT NULL,
    args_json TEXT NOT NULL DEFAULT '[]',
    env_json TEXT NOT NULL DEFAULT '{}',
    enabled INTEGER NOT NULL DEFAULT 0,
    created_at_ms INTEGER NOT NULL,
    updated_at_ms INTEGER NOT NULL
);

CREATE TABLE mcp_tokens (
    id TEXT PRIMARY KEY,
    name TEXT NOT NULL,
    token_sha256 TEXT NOT NULL UNIQUE,
    allowed_repo_paths_json TEXT NOT NULL,
    max_depth INTEGER NOT NULL DEFAULT 2,
    max_turns INTEGER NOT NULL DEFAULT 50,
    run_ttl_sec INTEGER NOT NULL DEFAULT 1800,
    approval_ttl_sec INTEGER NOT NULL DEFAULT 45,
    read_only INTEGER NOT NULL DEFAULT 0,
    revoked_at_ms INTEGER,
    expires_at_ms INTEGER,
    created_at_ms INTEGER NOT NULL
);

CREATE TABLE doctor_snapshots (
    driver_id TEXT PRIMARY KEY,
    executable_path TEXT,
    cli_version TEXT,
    ready INTEGER NOT NULL DEFAULT 0,
    supports_permission_interception INTEGER NOT NULL DEFAULT 0,
    supports_mcp_injection INTEGER NOT NULL DEFAULT 0,
    diagnostic_message TEXT,
    checked_at_ms INTEGER NOT NULL
);

CREATE TABLE settings (
    key TEXT PRIMARY KEY,
    value_json TEXT NOT NULL,
    updated_at_ms INTEGER NOT NULL
);
```

#### 核心数据面 Protobuf 线帧与 RPC 契约（`oneagent.v1`）

*   **顶层 `Envelope`**：`uint64 request_id`、`string trace_id`、`oneof body`（包含 `WsAuthReq`、`WsAuthResp`、`RpcError`、`EventStreamDelta`、`ApprovalEvent`、`TurnStateEvent` 及 30 个强类型 RPC 请求/响应）。
*   **标准 `RpcError`**：`enum ErrorCode { UNSPECIFIED, UNAUTHENTICATED, PERMISSION_DENIED, NOT_FOUND, INVALID_ARGUMENT, RESOURCE_EXHAUSTED, CONFLICT, PRECONDITION_FAILED, INTERNAL }` + `string message` + `map<string, string> details`。
*   **30 个数据面 RPC**：
    *   项目与会话：`ListProjects`、`RegisterProject`、`ListThreads`、`CreateThread`、`ArchiveThread`、`RestoreThread`、`SendPrompt`、`CancelTurn`、`GetThreadEvents`
    *   Diff 与 Worktree：`GetThreadDiff`、`AddInlineComment`、`MergeWorktree`、`CleanupWorktree`
    *   审批与派发：`ListApprovals`、`ResolveApproval`、`DispatchTask`、`GetTaskStatus`
    *   驱动与 MCP：`ListDrivers`、`SaveCustomDriver`、`RunDriverDoctor`、`ListMcpServers`、`SaveMcpServer`、`DeleteMcpServer`
    *   Token、诊断与设置：`IssueMcpToken`、`RevokeMcpToken`、`GetSettings`、`UpdateSettings`、`GetDiagnostics`、`SubscribeInspect`、`ImportLegacyState`
*   **控制面 JSON-RPC（原生壳 / CLI ↔ `oneagent daemon`）**：`auth.hello(ipc_boot_token)`、`path.validate_open(thread_id, path)`、`quick.submit_prompt(prompt, attachment_paths, driver_id, workspace_path)`、`legacy.import_state(payload)`、`mcp.tool_call(mcp_lease_token, tool, args)`、`approval.resolve(approval_id, decision, resolved_by)`、`token.issue(...)`、`token.revoke(token_id)`、`inspect.subscribe(filter)`、`update.status` / `update.check` / `update.download` / `update.cancel` / `update.install`、`daemon.shutdown()`（v3.1 已移除 `ws.mint_session` 与本地回环桥）。

### Target Files to Create/Modify (V1a)

#### 0. 前置协议 Spike（编码前门禁）

0.  **`docs/designs/driver-spike-notes.md`** (`Create`)
    *   **Proposed Changes**：记录 `kimi`、`claude`、`codex` 三个 Tier-1 CLI 的实测线协议报文（握手、多轮上下文、单 Turn 取消、权限回调、MCP 注入与超时行为），锁定 `claude` 是否需要启用 `--resume` 降级路径及 `codex app-server` 兼容版本区间。

#### 1. Go 模块、协议契约与构建配置

1.  **`go.mod`、`go.sum`、`Makefile`、`.golangci.yml`** (`Create`)
    *   **Proposed Changes**：Go 1.24+ 模块声明，核心依赖仅 `google.golang.org/protobuf`、`github.com/google/uuid`（UUIDv7 生成）、`modernc.org/sqlite`、`github.com/coder/websocket`、`github.com/creack/pty`、`golang.org/x/sys`（全零 CGO 依赖）。`Makefile` 封装 `buf generate`、`webview-ui` 构建、`CGO_ENABLED=0` 跨平台 `oneagent` 构建（macOS/Windows/Linux）与测试目标。
2.  **`protocol/buf.yaml`、`protocol/buf.gen.yaml`、`protocol/proto/oneagent/v1/envelope.proto`、`protocol/proto/oneagent/v1/session.proto`、`protocol/proto/oneagent/v1/orchestration.proto`、`protocol/proto/oneagent/v1/registry.proto`** (`Create`)
    *   **Proposed Changes**：定义上述 `Envelope`、`RpcError`、流式事件帧与 30 个 RPC；V1a `buf.gen.yaml` 仅生成 Go（`internal/proto/v1/`）与 TypeScript（`webview-ui/src/gen/`，`protobuf-es`），不包含 V1b 代码生成插件。

#### 2. Go 单二进制核心 `oneagent`（`cmd/` & `internal/`）

3.  **`cmd/oneagent/main.go`、`internal/cli/daemon.go`、`internal/cli/mcp_stdio.go`、`internal/cli/approve.go`、`internal/cli/inspect.go`、`internal/cli/doctor.go`、`internal/cli/token.go`、`internal/cli/adapter.go`、`internal/cli/watchdog.go`** (`Create`)
    *   **Proposed Changes**：单二进制多子命令入口；实现单实例文件锁、优雅排空、无头 10 分钟空闲退出、`mcp-stdio --token-env`、`approve <id>`（`isatty()` 护栏）、`inspect --follow`、`doctor`、`token issue/revoke`（走守护进程 IPC）、`internal adapter <claude|codex>` 与 macOS `internal watchdog`。
4.  **`internal/platform/interfaces.go`、`internal/platform/paths.go`、`internal/platform/darwin/transport.go`、`internal/platform/darwin/supervisor.go`、`internal/platform/darwin/pty.go`、`internal/platform/darwin/env.go`、`internal/platform/darwin/fs.go`、`internal/platform/linux/transport.go`、`internal/platform/linux/supervisor.go`、`internal/platform/linux/pty.go`、`internal/platform/linux/env.go`、`internal/platform/linux/fs.go`、`internal/platform/windows/transport.go`、`internal/platform/windows/supervisor.go`、`internal/platform/windows/pty.go`、`internal/platform/windows/env.go`、`internal/platform/windows/fs.go`** (`Create`)
    *   **Proposed Changes**：按 Go build tags 隔离 5 个平台接口（`Transport`、`ProcessSupervisor`、`PtyBackend`、`EnvResolver`、`FileSystemOps`，V1 均 `CGO_ENABLED=0`）与 `RuntimePaths`（macOS `~/Library/Application Support/OneAgent/run/oneagentd.sock` + `run/ipc_boot_token`、Linux `$XDG_RUNTIME_DIR/oneagent/oneagentd.sock` + `ipc_boot_token`、Windows `\\.\pipe\oneagentd-<sid16>` + `%LOCALAPPDATA%\OneAgent\run\ipc_boot_token`）；实现防御性 `EnvResolver` 与父目录规范化 + `O_NOFOLLOW` 路径检查。
5.  **`internal/transport/framing.go`、`internal/transport/ipc_server.go`、`internal/transport/ws_mux.go`** (`Create`)
    *   **Proposed Changes**：实现 4B 大端长度前缀 JSON-RPC 服务端（对端凭证 + `ipc_boot_token` 校验 + 16 MiB 上限）；实现通过 UDS/Pipe 接收来自原生壳透传的 `/ws/rpc`（Protobuf `Envelope`）与 `/ws/pty/<pty_id>`（原始二进制帧）复用入口，零 TCP 监听。
6.  **`internal/storage/db.go`、`internal/storage/migrations.go`、`internal/storage/event_log.go`、`internal/storage/recovery.go`** (`Create`)
    *   **Proposed Changes**：基于 `modernc.org/sqlite` 实现上述 9 表 `control.db`（WAL、`cache_size = -1000`、`busy_timeout = 5000`、`BEGIN IMMEDIATE`、1 写者 + 2 读者池、2× 磁盘预检 `VACUUM INTO`）；`event_log.go` 实现按 Thread 隔离的 `events/<thread_id>.ndjson`（250 ms 批刷）；`recovery.go` 实现重启后 Turn 与孤儿审批状态收敛及脏 Worktree 保留。
7.  **`internal/acp/client.go`、`internal/acp/doctor.go`、`internal/acp/defaults.go`、`internal/acp/adapter_loader.go`** (`Create`)
    *   **Proposed Changes**：冻结 ACP v1 stdio 客户端（修复 `authMethods` 非空误断连、15 秒握手超时 + 活跃心跳超时、附件内容块编码与纯文本驱动降级）；`defaults.go` 管理 Tier-1 实测参数与通用可编辑 ACP 档案；`adapter_loader.go` 优先检查 `~/.oneagent/adapters/<name>/adapter.toml` 单文件 `sha256` 热补丁覆盖，否则拉起 `oneagent internal adapter <name>`。
8.  **`internal/adapters/claude/adapter.go`、`internal/adapters/claude/mcp_perm_bridge.go`、`internal/adapters/codex/adapter.go`** (`Create`)
    *   **Proposed Changes**：首方 `claude` 与 `codex` ACP 适配器实现（均通过 `oneagent internal adapter <name>` 以独立子进程运行，向上游严格只讲 ACP v1 stdio `session/request_permission`）；`claude` 内部封装 `--permission-prompt-tool` MCP 权限回调并在 EOF 时取消挂起审批。
9.  **`internal/orchestrator/worktree.go`、`internal/orchestrator/pty.go`、`internal/orchestrator/lease.go`、`internal/orchestrator/approval.go`、`internal/mcp/stdio_client.go`、`internal/mcp/dispatch_handler.go`** (`Create`)
    *   **Proposed Changes**：按父仓库互斥锁保护的 Worktree 创建/合并/清理与基线 HEAD 漂移检查；PTY 256 KiB 环形缓冲与多窗口最后聚焦 `PtyResize` 归属；父令牌擦除与递减子 `mcp_lease_token` 签发；点文件/Shell 拦截与 Fail-Closed 超时审批；出站 stdio MCP 监督与入站 `McpDispatchHandler`。

#### 3. 共享特权与沙箱 WebView 前端（`webview-ui/`）

10. **`webview-ui/package.json`、`webview-ui/package-lock.json`、`webview-ui/tsconfig.json`、`webview-ui/vite.config.ts`、`webview-ui/index.html`、`webview-ui/sandbox_preview.html`、`webview-ui/scripts/check-csp.mjs`、`webview-ui/src/bridge.ts`、`webview-ui/src/ws_client.ts`、`webview-ui/src/sidebar_view.ts`、`webview-ui/src/approval_inbox_view.ts`、`webview-ui/src/markdown_view.ts`、`webview-ui/src/diff_view.ts`、`webview-ui/src/highlight_worker.ts`、`webview-ui/src/comment_overlay.ts`、`webview-ui/src/terminal_view.ts`、`webview-ui/src/settings_diagnostics_view.ts`** (`Create`)
    *   **Proposed Changes**：单一状态源前端，承载侧边栏、审批收件箱、对话流、Diff/评论、`xterm.js` 终端、设置与诊断；`ws_client.ts` 经 `bridge.requestWsSession()` 连接 `/ws/rpc` 与 `/ws/pty/<pty_id>`，收到 `daemonState("reconnecting")` 时保留 DOM/终端状态并重连补拉增量；`scripts/check-csp.mjs` 校验 `dist/` 无 `eval`/内联脚本且 `sandbox_preview.html` 零桥接、无 WS 引用。

#### 4. V1a macOS 15+ 原生薄外壳（`clients/macos/`）

11. **`clients/macos/Package.swift`、`clients/macos/Resources/Info.plist`、`clients/macos/scripts/bundle_app.sh`、`clients/macos/Sources/OneAgentCore/ControlPlaneClient.swift`、`clients/macos/Sources/OneAgentCore/LoopbackBridgeServer.swift`、`clients/macos/Sources/OneAgentCore/LegacyStateModels.swift`、`clients/macos/Sources/OneAgentCore/LegacyStateMigrator.swift`、`clients/macos/Sources/OneAgent/OneAgentApp.swift`、`clients/macos/Sources/OneAgent/DualWebViewHost.swift`、`clients/macos/Sources/OneAgent/MenuBarLauncher.swift`、`clients/macos/Sources/OneAgent/MainWindowView.swift`、`clients/macos/Sources/OneAgent/ScreenshotRunner.swift`** (`Create`)
    *   **Proposed Changes**：
        *   `Package.swift`（`swift-tools-version: 6.0`，`.macOS(.v15)`）定义目标依赖图：库目标 `OneAgentCore` → 可执行目标 `OneAgent` 与测试目标 `OneAgentMigrationTests`（避免 `@main` `@testable import` 链接冲突）。
        *   `Info.plist` 保留 `CFBundleIdentifier = ai.oneagent.client` 并更新 `LSMinimumSystemVersion = 15.0`。
        *   `LoopbackBridgeServer.swift` 基于 `Network.framework` 实现 `§2` 固定端口本地回环 HTTP+WS 透传桥（严格单端口 `Origin`、拒绝 `Origin: null`、未认证上限 4 与 1 秒超时、零 Protobuf 解码透传至 UDS）。
        *   `LegacyStateModels.swift` 完整复刻原 `Models.swift` 的 5 个只读 `Codable` 结构体；`LegacyStateMigrator.swift` 支持注入 `UserDefaults` 并按 `§9` 映射全量 16 字段。
        *   `ScreenshotRunner.swift` 实现 `--screenshot <path>`（窗口合成 + `WKWebView.takeSnapshot`）。
        *   `bundle_app.sh` 组装 `OneAgent.app/Contents/{MacOS/OneAgent,Resources/bin/oneagent,Resources/webview-ui/dist/,Info.plist}` 并执行 Apple Silicon 必需的 ad-hoc `codesign --force --deep --sign -`。

#### 5. V1a 测试、Fake-CLI 夹具与 CI

12. **`internal/transport/framing_test.go`、`internal/transport/ipc_server_test.go`、`internal/acp/client_test.go`、`internal/storage/db_test.go`、`internal/storage/recovery_test.go`、`internal/orchestrator/lease_test.go`、`internal/orchestrator/worktree_test.go`、`internal/mcp/dispatch_handler_test.go`、`tests/e2e/fixtures/fake_acp_cli.go`、`tests/e2e/cuj1_worktree_test.go`、`tests/e2e/cuj2_attachments_test.go`、`tests/e2e/cuj3_ssh_mcp_test.go`、`tests/e2e/cuj5_recovery_test.go`、`clients/macos/Tests/OneAgentMigrationTests/Cuj4LegacyMigrationTests.swift`、`.github/workflows/ci.yml`** (`Create`)
    *   **Proposed Changes**：Go 单测与 `-race` 覆盖帧上限、IPC 认证、父令牌擦除、点文件/Shell 拦截、`O_NOFOLLOW`、`isatty()` 护栏、不可拦截驱动拒绝、`VACUUM INTO` 热备、按仓库 Worktree 互斥锁、重启收敛与 `authMethods` 兼容；单包 Fuzz 测试覆盖帧解析与 ACP NDJSON 解析；E2E 基于确定性 `fake_acp_cli.go` 夹具覆盖全部核心 CUJ（不依赖付费在线 CLI 登录态）；Swift 测试覆盖 `Cuj4LegacyMigrationTests`（16 字段、UUID 映射、空消息过滤与 `showContextNotice`）。

#### 6. 验收后旧原型清理（仅在步骤 #11–#12 与 `--screenshot` 回归全部通过后执行）

13. **删除旧 `app/` 原型与 Craft 包装器** (`Delete`，后置清理)
    *   说明：原 `app/` 中的 `Cargo.toml`/`build.rs`/`src/main.rs` 仅为早期 Craft 工程包装器（调用 SwiftPM 构建并启动 macOS 原型）。在新版 `clients/macos` 完成迁移测试与视觉回归后，清理以下精确路径：
    *   `app/Package.swift`、`app/Info.plist`、`app/BUILDING.md`、`app/mechanics.json`、`app/Cargo.toml`、`app/Cargo.lock`、`app/build.rs`、`app/src/main.rs`、`app/Sources/OneAgent/ACPConnection.swift`、`app/Sources/OneAgent/MainView.swift`、`app/Sources/OneAgent/Models.swift`、`app/Sources/OneAgent/OneAgentApp.swift`、`app/Sources/OneAgent/SettingsView.swift`、`app/capture/run.log`、`app/capture/oneagent-latest.png`，并移除构建缓存目录 `app/target/`、`app/.build/`、`app/.swiftpm/`。

### Verification Plan (V1a)

*   **Schema & WebView UI**：
    *   `buf lint protocol && buf generate protocol --template protocol/buf.gen.yaml`（仓库初始化 Git 并在 `main` 建立 `protocol/` 基线后，在 CI 启用 `buf breaking protocol --against '.git#branch=main,subdir=protocol'` 门禁）
    *   `npm --prefix webview-ui ci && npm --prefix webview-ui run typecheck && npm --prefix webview-ui run build && node webview-ui/scripts/check-csp.mjs`
*   **Go 核心单测、竞态、单包 Fuzz 与静态检查**：
    *   `go test -race -coverprofile=coverage.out ./internal/... ./cmd/...`（核心包行覆盖率 ≥ 85%，安全/审批/IPC 鉴权分支 100%）
    *   `go test -fuzz=^FuzzDecodeFrame$ -fuzztime=30s ./internal/transport`
    *   `go test -fuzz=^FuzzParseAcpLine$ -fuzztime=30s ./internal/acp`
    *   `golangci-lint run ./...`
*   **全平台 `CGO_ENABLED=0` 构建与交叉编译回归门禁**：
    *   macOS：`CGO_ENABLED=0 go build -trimpath -ldflags="-s -w" -o bin/darwin/oneagent ./cmd/oneagent`
    *   Windows 交叉编译校验：`CGO_ENABLED=0 GOOS=windows GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o bin/windows/oneagent.exe ./cmd/oneagent`
    *   Linux 交叉编译校验：`CGO_ENABLED=0 GOOS=linux GOARCH=amd64 go build -trimpath -ldflags="-s -w" -o bin/linux/oneagent ./cmd/oneagent`
*   **V1a macOS 集成、迁移单测、E2E 与视觉回归**：
    *   `swift build --package-path clients/macos && swift test --package-path clients/macos --filter Cuj4LegacyMigrationTests`
    *   `./clients/macos/scripts/bundle_app.sh`
    *   `./clients/macos/build/OneAgent.app/Contents/MacOS/OneAgent --screenshot /tmp/oneagent-v3-check.png`
    *   `go test -race -tags=e2e ./tests/e2e/...`
