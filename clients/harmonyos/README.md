# OneAgent HarmonyOS PC 原生客户端接缝 / Native Client Seam

本目录为 **HarmonyOS PC（Phase 3 · ArkTS / ArkUI）** 原生客户端的协议与架构接缝说明，当前不包含可编译的 DevEco 工程。实现该客户端时须遵循 `docs/designs/oneagent-architecture.md`（v3.1）与仓库全局红线：**纯原生 ArkTS / ArkUI、零 WebView、零本地 TCP 监听端口、零 Rust**，通过本地 UDS 直连 Go 核心 `oneagent daemon`（或经 SSH 隧道转发的同构 UDS）。

This directory documents the **HarmonyOS PC (Phase 3 · ArkTS / ArkUI)** native client seam. No buildable DevEco project is shipped yet. Any implementation must follow `docs/designs/oneagent-architecture.md` (v3.1) and the repository red lines: **pure-native ArkTS / ArkUI, zero WebView, zero local TCP listening ports, zero Rust**, connecting directly to the Go core `oneagent daemon` over local UDS (or a forwarded, identical UDS channel).

---

## 1. 架构与传输适配清单 / Architecture & Transport Checklist

| 项目 / Item | 要求 / Requirement | 验收 / Verification |
| :--- | :--- | :--- |
| 运行时 / Runtime | ArkTS + ArkUI 原生声明式 UI；禁止嵌入 WebView/ArkWeb 承载主界面；无 Rust 依赖 | 依赖与源码静态扫描；DevEco 构建产物 | 
| IPC 传输 / Transport | 本地 Unix Domain Socket；**禁止**本地 TCP 监听（无 `127.0.0.1` / `0.0.0.0` / `localhost` 端口） | 网络权限清单与运行时监听检查 |
| 守护进程 / Daemon | 复用 Go 核心 `CGO_ENABLED=0` 单二进制（`< 18 MB`）；HarmonyOS 侧仅作为客户端与进程拉起/SSH 转发薄壳 | Go 三端构建与体积门禁（`scripts/perf_gate.sh`） |
| 启动鉴权 / Auth | 读取 `<data_dir>/run/ipc_boot_token`（权限 `0600`）并发送首帧 `auth.hello` `{ "ipc_boot_token": "..." }`，确认 `result.authenticated == true` 后才进入正常 RPC | 错误 token 返回 `ERR_UNAUTHENTICATED`；日志无明文 token |
| 帧协议 / Framing | **4 字节大端无符号长度前缀** + UTF-8 JSON-RPC 2.0 载荷；空帧/零长度/超限帧拒绝；最大帧 **16 MiB**（`16 * 1024 * 1024`） | 分片/粘包读写测试、超限与截断错误测试 |
| JSON-RPC / Envelope | 请求 `{"jsonrpc":"2.0","id":N,"method":"...","params":...,"trace_id":"trc_..."}`；响应 `result` / `error {code,message,error_code}`；服务端事件推送 `method: "events.push"`（含 `thread_id`、`trace_id`、`ts_ms`、`seq`、`data`） | 与 Go `internal/transport` 联调回放测试 |
| 核心 RPC / Core RPCs | `daemon.status`、`workspace.*`、`thread.*`、`turn.start` / `turn.cancel`、`approval.list` / `approval.register` / `approval.resolve`（参数 `approval_id`、`allow`、`actor`、`reason`）、`events.subscribe`、`events.replay`、`git.diff`、`skill.status` / `skill.lock` / `skill.verify`、`setting.set` / `setting.get`、`daemon.shutdown`；共享升级模块 `update.status/check/download/cancel/install` 与 `update.state` 事件见 `docs/designs/update-module.md`（Phase 3 待接入 UI，`daemon.status.capabilities` 含 `"update"`） | 逐项契约测试；高风险审批必须二次确认；更新 UI 必须展示 `publisher_verified=false` 提示 |
| 主题与视觉 / Visual | 复用 `docs/designs/brand/kit/` 品牌资产与 `docs/designs/stitch/index.html` 视觉规范：Daylight Slate（浅色）与 Obsidian Navy（深色）；Mica 类材质按 HarmonyOS 系统能力适配 | 截图回归与对比度检查 |
| 本地化 / i18n | 所有新增可见文案同步提供 **zh-CN** 与 **en-US** 资源，禁止硬编码可见字符串 | 双语资源 key 对齐与缺失检查 |

### 1.1 帧读写实现要点 / Framing Implementation Notes

1. 新建 UDS 连接后先完成 `auth.hello` 握手（5 秒超时）；握手成功前不得发送业务请求。
2. 写入：先写 4 字节大端长度，再完整写入载荷；处理短写与取消。
3. 读取：精确读取 4 字节长度，校验 `1 <= length <= 16 MiB`，再循环读取完整载荷；处理 EOF、超时与断线重连。
4. 并发：单连接全双工；维护自增请求 `id` 到 Promise 的映射；读循环独立处理响应与服务端 `events.push` 事件。
5. 断线：标记离线、拒绝所有待决 Promise、按退避策略重连并重新鉴权；重放事件使用 `after_seq` 去重。

---

## 2. 可观测性与调试契约 / Observability Contract (HiLog + HiTraceMeter)

仅在 `ONEAGENT_DEBUG=1`（兼容 `true`/`yes`/`on`）或 `--debug` 启动参数启用调试追踪；**关闭时所有热路径必须单次布尔判断立即返回 no-op，零字符串拼接、零 JSON 序列化、零文件创建**。

| 项目 / Item | HarmonyOS 适配要求 / Requirement |
| :--- | :--- |
| 原生探针 / Native probes | `HiLog` 输出结构化日志；`HiTraceMeter` 包裹跨层 Span（对应 Go `trace_id`）；同步落盘 `harmonyos-debug.jsonl` |
| 落盘路径 / Log path | `<data_dir>/logs/harmonyos-debug.jsonl`，目录 `0700`、文件 `0600`；单文件 10 MB 轮转，最多保留 3 份（活跃 + `.1` + `.2`） |
| 必填字段 / Required fields | `ts_ms`、`level`、`component: "harmonyos"`、`layer`（如 `harmonyos.uds`、`harmonyos.ui`、`harmonyos.mem`）、`trace_id`、`op`、`dur_ms`、`bytes_in`、`bytes_out`、`err_code`（失败必填）、`slow`（超阈值） |
| trace_id 透传 / Propagation | 每个请求顶层携带 `trace_id`；响应回显；沿 IPC → 审批 → 适配器链路贯通；`oneagent inspect --trace` 可合并分析 |
| 内存采样 / RSS | 周期性调用 `@ohos.hidebug` 的 `hidebug.getPss()` / `hidebug.getNativeHeapSize()` 记录 `rss_mb`，Debug 下每 30 秒采样客户端与关联 daemon |
| 剖析工具 / Profiler | DevEco Studio Profiler（配合 `HiTraceMeter` 泳道） |
| 安全脱敏 / Redaction | **严禁**记录 `ipc_boot_token`、`oal_*` 租约 token、API Key、Authorization/Cookie 或 `ONEAGENT_SECRET_*` 等敏感 env 原值；仅记录成功/失败、`err_code`、长度占位符（如 `[REDACTED len=64]`） |

---

## 3. 安全与交互红线 / Security & Interaction Rules

- **审批门槛**：高风险工具调用必须展示命令/目标路径/风险等级；确认前不得自动放行；超时或拒绝保持 fail-closed。`approval.resolve` 仅使用 `allow: true/false` 与 `actor`、`reason`。
- **凭据存储**：后续接入 HarmonyOS 安全存储能力时必须走系统密钥库，禁止明文落盘；日志与错误信息统一脱敏。
- **本地边界**：仅允许连接当前用户可访问的本地 UDS（或用户显式配置的 SSH 隧道）；不得开放本地 TCP 监听端口，不得使用 WebView 承载工作台界面。
- **共享核心**：复用 Go `oneagent daemon` 的 SQLite WAL、NDJSON 事件日志、worktree 与技能 SHA-256 锁定逻辑；客户端不得绕过 daemon 直接修改状态。

---

## 4. Phase 3 待实现清单 / Pending Phase 3 Work

- [ ] 创建 DevEco Studio 工程与 ArkTS/ArkUI 三栏工作台（工作区/线程、对话与时间线、Diff/Skills/Diagnostics 检查器、终端抽屉）。
- [ ] 实现 4B 大端长度前缀 UDS IPC 客户端与 `auth.hello` 握手、重连、事件订阅/回放。
- [ ] 接入 `HiLog` + `HiTraceMeter` 诊断模块与 `harmonyos-debug.jsonl` 轮转、敏感字段脱敏单元测试。
- [ ] 补齐 `zh-CN` / `en-US` 双语资源 key 对齐检查。
- [ ] 接入审批风险分级与系统生物识别/确认能力（若设备支持）。
- [ ] 完成与 Go 核心的联调测试、性能门禁（冷启动、RTT P99、RSS、< 18 MB 二进制）与打包签名流程。
- [ ] 在目标 HarmonyOS PC SDK / DevEco 环境完成真机或模拟器验证（当前仓库仅交付接缝文档，未在本地 macOS 主机编译验证）。
