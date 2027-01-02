import AppKit
import Foundation
import Observation
import OneAgentCore

extension WorkbenchStore {
    func loadDeterministicDemoData() {
        self.projects = [
            WorkspaceProject(
                id: "prj_oneagent",
                name: "oneagent",
                rootPath: FileManager.default.currentDirectoryPath,
                isGitRepo: true
            ),
            WorkspaceProject(
                id: "prj_demo_app",
                name: "demo-app",
                rootPath: FileManager.default.temporaryDirectory.appendingPathComponent("demo-app").path,
                isGitRepo: true
            ),
        ]
        self.activeProjectID = "prj_oneagent"

        self.threads = [
            AgentThread(
                id: "thr_01_auth",
                projectID: "prj_oneagent",
                title: "Refactor JWT token rotation",
                driver: .claude,
                status: .approvalPending,
                worktreeEnabled: true,
                worktreeBranch: "wt/auth-refactor",
                enforcedByOneAgent: true,
                model: "claude-opus-5-6",
                reasoningEffort: "high",
                permissionMode: "plan"
            ),
            AgentThread(
                id: "thr_02_worktree",
                projectID: "prj_oneagent",
                title: "Audit orchestrator worktree locks",
                driver: .codex,
                status: .running,
                worktreeEnabled: true,
                worktreeBranch: "wt/worktree-audit",
                enforcedByOneAgent: true,
                model: "gpt-5.4-codex",
                reasoningEffort: "high",
                permissionMode: "full-auto"
            ),
            AgentThread(
                id: "thr_03_kimi",
                projectID: "prj_oneagent",
                title: "Verify Kimi ACP v1 stream framing",
                driver: .kimi,
                status: .idle,
                worktreeEnabled: false,
                worktreeBranch: nil,
                enforcedByOneAgent: false,
                model: "kimi-k2.5",
                reasoningEffort: "",
                permissionMode: "default"
            ),
        ]
        self.threads.append(
            AgentThread(
                id: "thr_sub_01",
                projectID: "prj_oneagent",
                title: "Audit approval path symlink guard",
                driver: .codex,
                status: .running,
                worktreeEnabled: false,
                worktreeBranch: nil,
                enforcedByOneAgent: true,
                model: "gpt-5.4-codex",
                reasoningEffort: "high",
                permissionMode: "full-auto",
                parentThreadID: "thr_01_auth",
                role: "subagent",
                isolationMode: "readonly"
            )
        )
        self.subagentsByParent["thr_01_auth"] = [
            SubagentInfo(
                threadID: "thr_sub_01",
                parentThreadID: "thr_01_auth",
                title: "Audit approval path symlink guard",
                driverID: "codex",
                isolationMode: "readonly",
                status: "running",
                lastTurnState: "running",
                activeTurnID: "trn_sub_demo",
                worktreePath: nil,
                worktreeBranch: nil,
                lastAssistantText: nil,
                createdAtMs: 1_769_000_100_000,
                updatedAtMs: 1_769_000_200_000
            )
        ]
        self.checkpointsByThread["thr_01_auth"] = [
            TurnCheckpointInfo(
                id: "chk_demo_01",
                threadID: "thr_01_auth",
                turnID: "trn_demo_01",
                ref: "refs/oneagent/checkpoints/thr_01_auth/trn_demo_01",
                commitSHA: "6a7d0d3",
                treeSHA: "demo-tree",
                parentSHA: "5a6c9c2",
                label: "Before turn",
                diffStat: "internal/orchestrator/approval.go | 8 +++++---",
                createdAtMs: 1_769_000_000_000,
                restoredAtMs: nil
            ),
        ]
        self.activeThreadID = "thr_01_auth"
        installDemoCapabilities()
        self.contextByThread = [
            "thr_01_auth": ContextUsageState(
                usedTokens: 174000,
                window: 200000,
                percent: 87.0,
                threshold: 0.85,
                compacted: false,
                needsCompaction: true
            ),
            "thr_02_worktree": ContextUsageState(
                usedTokens: 8400,
                window: 272000,
                percent: 3.1,
                threshold: 0.85,
                compacted: true,
                needsCompaction: false
            ),
            "thr_03_kimi": ContextUsageState(
                usedTokens: 81920,
                window: 256000,
                percent: 32.0,
                threshold: 0.85,
                compacted: false,
                needsCompaction: false
            ),
        ]

        self.messagesByThread = [
            "thr_01_auth": [
                ConversationMessage(
                    id: "msg_1",
                    role: .user,
                    text: "Update internal/orchestrator/approval.go to enforce O_NOFOLLOW symlink checks and run go test -race ./internal/...",
                    toolSteps: [],
                    codeFilename: nil,
                    codeLanguage: nil,
                    codeBody: nil,
                    timestamp: "22:18"
                ),
                ConversationMessage(
                    id: "stream_trn_demo_01",
                    role: .assistant,
                    text: "Validated canonical workspace boundaries and added component-wise os.Lstat symlink guards returning structured ERR_PATH_ESCAPE and ERR_SYMLINK_BLOCKED error codes.",
                    toolSteps: [
                        ToolStepItem(name: "fs.read", detail: "internal/orchestrator/approval.go", durationMs: 14),
                        ToolStepItem(name: "git.worktree", detail: "Mounted wt/auth-refactor (per-repo mutex)", durationMs: 39),
                        ToolStepItem(name: "fs.write", detail: "internal/orchestrator/approval.go (+28/-4)", durationMs: 18),
                    ],
                    codeFilename: "internal/orchestrator/approval.go",
                    codeLanguage: "Go",
                    codeBody: """
                    if fi.Mode()&os.ModeSymlink != 0 {
                        return "", fmt.Errorf("%w: %q", ErrSymlinkBlocked, cur)
                    }
                    """,
                    timestamp: "22:19"
                ),
            ],
            "thr_02_worktree": [
                ConversationMessage(
                    id: "msg_3",
                    role: .user,
                    text: "Verify concurrent CreateWorktree and RemoveWorktree against the same canonical repo root under -race.",
                    toolSteps: [],
                    codeFilename: nil,
                    codeLanguage: nil,
                    codeBody: nil,
                    timestamp: "22:15"
                ),
                ConversationMessage(
                    id: "msg_4",
                    role: .assistant,
                    text: "All 4 parallel goroutines passed under go test -race with per-repo sync.Mutex serialization.",
                    toolSteps: [
                        ToolStepItem(name: "git.worktree", detail: "CreateWorktree x4 + RemoveWorktree x4", durationMs: 280),
                    ],
                    codeFilename: nil,
                    codeLanguage: nil,
                    codeBody: nil,
                    timestamp: "22:16"
                ),
            ],
            "thr_03_kimi": [
                ConversationMessage(
                    id: "msg_5",
                    role: .assistant,
                    text: "Live kimi 2.11.1 acp handshake verified with protocolVersion=1 and non-empty authMethods compatibility.",
                    toolSteps: [],
                    codeFilename: nil,
                    codeLanguage: nil,
                    codeBody: nil,
                    timestamp: "22:12"
                ),
            ],
        ]

        if var list = self.messagesByThread["thr_01_auth"], let idx = list.firstIndex(where: { $0.id == "stream_trn_demo_01" }) {
            list[idx].metrics = MessageMetrics(
                inputTokens: 18240,
                outputTokens: 812,
                cacheReadTokens: 12000,
                cacheCreationTokens: 640,
                contextUsedTokens: 32310,
                contextWindow: 200000,
                contextPercent: 16.2,
                cacheHitPercent: 65.8,
                ttftMs: 640,
                genTPS: 42.3,
                e2eTPS: 12.6,
                totalDurationMs: 8420,
                approx: false
            )
            self.messagesByThread["thr_01_auth"] = list
        }
        if var list = self.messagesByThread["thr_02_worktree"] {
            if let idx = list.firstIndex(where: { $0.id == "msg_4" }) {
                list[idx].metrics = MessageMetrics(
                    inputTokens: 9210,
                    outputTokens: 438,
                    cacheReadTokens: 5120,
                    cacheCreationTokens: 0,
                    contextUsedTokens: 14580,
                    contextWindow: 272000,
                    contextPercent: 5.4,
                    cacheHitPercent: 55.6,
                    ttftMs: 410,
                    genTPS: 38.9,
                    e2eTPS: 15.2,
                    totalDurationMs: 4320,
                    approx: false
                )
            }
            if !list.contains(where: { $0.id == "compact_demo_01" }) {
                list.append(
                    ConversationMessage(
                        id: "compact_demo_01",
                        role: .compaction,
                        text: "",
                        toolSteps: [],
                        codeFilename: nil,
                        codeLanguage: nil,
                        codeBody: nil,
                        timestamp: "22:16",
                        compaction: CompactionCardInfo(
                            method: "core_summary",
                            focusNote: "Keep worktree lock concurrency evidence",
                            previousSession: "session_demo_prev",
                            tokensBefore: 214000,
                            tokensAfter: 8400,
                            contextPercent: 3.1,
                            automatic: true,
                            compactedAtMs: 1_769_000_000_000,
                            summary: "# Compacted Conversation Summary\n\n## Original Goal\nVerify concurrent CreateWorktree and RemoveWorktree under -race.\n\n## Recent Assistant Outcomes\n- All 4 parallel goroutines passed under go test -race.\n\n## Focus for Continuation\nKeep worktree lock concurrency evidence"
                        )
                    )
                )
            }
            self.messagesByThread["thr_02_worktree"] = list
        }

        self.diffsByThread = [
            "thr_01_auth": ThreadDiffSnapshot(
                filePath: "internal/orchestrator/approval.go",
                added: 6,
                removed: 2,
                lines: [
                    DiffLineItem(lineNumber: 194, kind: .context, content: "cleanTarget := filepath.Clean(candidate)"),
                    DiffLineItem(lineNumber: 195, kind: .deletion, content: "if !strings.HasPrefix(cleanTarget, canonRoot) {"),
                    DiffLineItem(lineNumber: 196, kind: .deletion, content: "    return \"\", ErrOutsideRoot"),
                    DiffLineItem(lineNumber: 195, kind: .addition, content: "rel, err := filepath.Rel(canonRoot, cleanTarget)"),
                    DiffLineItem(lineNumber: 196, kind: .addition, content: "if err != nil || rel == \"..\" || strings.HasPrefix(rel, \"..\"+sep) {"),
                    DiffLineItem(lineNumber: 197, kind: .addition, content: "    return \"\", fmt.Errorf(\"%w: %q\", ErrPathEscape, targetPath)"),
                    DiffLineItem(lineNumber: 198, kind: .addition, content: "}"),
                    DiffLineItem(lineNumber: 199, kind: .addition, content: "// Walk every existing component with os.Lstat (O_NOFOLLOW)"),
                ],
                comments: [
                    InlineReviewComment(
                        id: "cmt_1",
                        author: "Codex · Review",
                        lineNumber: 199,
                        body: "Component-wise Lstat eliminates symlink TOCTOU even when creating a new file."
                    ),
                ],
                hunkHeader: "@@ -194,6 +194,10 @@"
            ),
        ]

        let iso = ISO8601DateFormatter()
        self.worktreesRepoPath = FileManager.default.currentDirectoryPath
        self.worktreesCurrentBranch = "main"
        self.worktrees = [
            WorktreeInfo(
                path: FileManager.default.currentDirectoryPath,
                head: "6a7d0d3",
                branch: "main",
                isMain: true,
                dirty: false,
                threadID: nil,
                threadTitle: nil,
                threadStatus: nil
            ),
            WorktreeInfo(
                path: "\(FileManager.default.currentDirectoryPath)/../oneagent-wt-auth-refactor",
                head: "c41e9b2",
                branch: "wt/auth-refactor",
                isMain: false,
                dirty: true,
                threadID: "thr_01_auth",
                threadTitle: "Refactor JWT token rotation",
                threadStatus: "running"
            ),
            WorktreeInfo(
                path: "\(FileManager.default.currentDirectoryPath)/../oneagent-wt-worktree-audit",
                head: "9f02ad8",
                branch: "wt/worktree-audit",
                isMain: false,
                dirty: false,
                threadID: "thr_02_worktree",
                threadTitle: "Audit orchestrator worktree locks",
                threadStatus: "idle"
            ),
        ]
        let demoExp = iso.string(from: Date().addingTimeInterval(45))
        self.approvals = [
            ApprovalRecord(
                id: "apr_demo_01",
                threadID: "thr_01_auth",
                turnID: "trn_01",
                toolName: "shell_exec",
                targetPath: "internal/orchestrator/approval.go",
                command: "go test -race -count=1 ./internal/...",
                riskLevel: "high",
                decision: "pending",
                actor: nil,
                reason: nil,
                createdAt: iso.string(from: Date()),
                expiresAt: demoExp
            ),
        ]

        self.sshRemoteHost = "devbox.oneagent.local"
        self.sshRemotePort = "22"
        self.sshRemoteIdentityFile = "~/.ssh/id_ed25519"
        self.sshRemoteBinary = "oneagent"
        self.sshRemoteTokenEnv = "ONEAGENT_MCP_TOKEN"
        self.sshLeaseTokenStored = true
        self.driverSecretEnvNames = ["ANTHROPIC_API_KEY", "GITHUB_TOKEN"]
        self.skillLockState = SkillLockStateResponse(
            workspacePath: FileManager.default.currentDirectoryPath,
            locked: true,
            lockPath: "skills.lock.json",
            root: ".oneagent/skills",
            fileCount: 4,
            valid: true,
            driftFiles: [],
            message: nil
        )
    }

    func installDemoCapabilities() {
        let claude = DriverCapabilities(
            driverID: "claude",
            label: L("driver.claude"),
            available: true,
            defaultModel: "claude-sonnet-5-6",
            models: [
                DriverModelCapability(id: "claude-opus-5-6", label: "Opus 5.6", contextWindow: 200000, supportsEffort: true, defaultEffort: "high"),
                DriverModelCapability(id: "claude-sonnet-5-6", label: "Sonnet 5.6", contextWindow: 200000, supportsEffort: true, defaultEffort: "medium"),
                DriverModelCapability(id: "claude-haiku-5-5", label: "Haiku 5.5", contextWindow: 200000, supportsEffort: false, defaultEffort: ""),
                DriverModelCapability(id: "claude-fable-5-2", label: "Fable 5.2", contextWindow: 200000, supportsEffort: true, defaultEffort: "high"),
            ],
            effortLevels: ["low", "medium", "high", "max"],
            defaultEffort: "medium",
            permissionModes: [
                PermissionModeCapability(id: "default", label: "Default"),
                PermissionModeCapability(id: "plan", label: "Plan"),
                PermissionModeCapability(id: "acceptEdits", label: "Accept Edits"),
                PermissionModeCapability(id: "bypassPermissions", label: "Bypass Permissions"),
            ],
            defaultPermissionMode: "default",
            slashCommands: [
                SlashCommandCapability(name: "/compact", description: "Compact conversation context", argsHint: "[focus_note]", source: "cli_builtin"),
                SlashCommandCapability(name: "/model", description: "Switch active model", argsHint: "<model_id>", source: "cli_builtin"),
                SlashCommandCapability(name: "/review", description: "Review current diff", argsHint: "", source: "workspace_skill"),
                SlashCommandCapability(name: "/deploy", description: "Deploy the app", argsHint: "[env]", source: "workspace_skill"),
                SlashCommandCapability(name: "/fmt", description: "Format code", argsHint: "", source: "user_skill"),
            ],
            contextWindow: 200000,
            compactionThreshold: 0.85,
            supportsNativeCompact: true
        )
        let codex = DriverCapabilities(
            driverID: "codex",
            label: L("driver.codex"),
            available: true,
            defaultModel: "gpt-5.4-codex",
            models: [
                DriverModelCapability(id: "gpt-5.4-codex", label: "GPT-5.4 Codex", contextWindow: 272000, supportsEffort: true, defaultEffort: "medium"),
                DriverModelCapability(id: "gpt-5.4", label: "GPT-5.4", contextWindow: 272000, supportsEffort: true, defaultEffort: "medium"),
                DriverModelCapability(id: "gpt-5.4-mini", label: "GPT-5.4 Mini", contextWindow: 272000, supportsEffort: false, defaultEffort: ""),
            ],
            effortLevels: ["low", "medium", "high"],
            defaultEffort: "medium",
            permissionModes: [
                PermissionModeCapability(id: "suggest", label: "Suggest"),
                PermissionModeCapability(id: "auto-edit", label: "Auto Edit"),
                PermissionModeCapability(id: "full-auto", label: "Full Auto"),
            ],
            defaultPermissionMode: "auto-edit",
            slashCommands: [
                SlashCommandCapability(name: "/compact", description: "Compact conversation context", argsHint: "[focus_note]", source: "cli_builtin"),
                SlashCommandCapability(name: "/approvals", description: "Inspect approval policy", argsHint: "", source: "cli_builtin"),
                SlashCommandCapability(name: "/review", description: "Review current diff", argsHint: "", source: "cli_builtin"),
            ],
            contextWindow: 272000,
            compactionThreshold: 0.85,
            supportsNativeCompact: false
        )
        let kimi = DriverCapabilities(
            driverID: "kimi",
            label: L("driver.kimi"),
            available: true,
            defaultModel: "kimi-k2.5",
            models: [
                DriverModelCapability(id: "kimi-k2.5", label: "Kimi K2.5", contextWindow: 256000, supportsEffort: false, defaultEffort: ""),
                DriverModelCapability(id: "kimi-k2-thinking", label: "Kimi K2 Thinking", contextWindow: 256000, supportsEffort: false, defaultEffort: ""),
                DriverModelCapability(id: "kimi-k2-turbo", label: "Kimi K2 Turbo", contextWindow: 256000, supportsEffort: false, defaultEffort: ""),
            ],
            effortLevels: [],
            defaultEffort: "",
            permissionModes: [
                PermissionModeCapability(id: "default", label: "Default"),
                PermissionModeCapability(id: "plan", label: "Plan"),
                PermissionModeCapability(id: "yolo", label: "YOLO"),
            ],
            defaultPermissionMode: "default",
            slashCommands: [
                SlashCommandCapability(name: "/compact", description: "Compact conversation context", argsHint: "[focus_note]", source: "cli_builtin"),
                SlashCommandCapability(name: "/help", description: "Show Kimi ACP help", argsHint: "", source: "acp_advertised"),
            ],
            contextWindow: 256000,
            compactionThreshold: 0.85,
            supportsNativeCompact: false
        )
        self.capabilitiesByDriver = ["claude": claude, "codex": codex, "kimi": kimi]
    }
}
