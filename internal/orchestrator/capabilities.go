package orchestrator

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strings"
	"time"

	"oneagent/internal/diag"
)

// Capability sources for slash commands.
const (
	SlashSourceCLIBuiltin     = "cli_builtin"
	SlashSourceACPAdvertised  = "acp_advertised"
	SlashSourceWorkspaceSkill = "workspace_skill"
	SlashSourceUserSkill      = "user_skill"
)

// DefaultCompactionThreshold is the context usage ratio that triggers automatic compaction.
const DefaultCompactionThreshold = 0.85

// ModelCapability describes one selectable model for a driver.
type ModelCapability struct {
	ID             string `json:"id"`
	Label          string `json:"label"`
	ContextWindow  int    `json:"context_window"`
	SupportsEffort bool   `json:"supports_effort"`
	DefaultEffort  string `json:"default_effort,omitempty"`
}

// PermissionModeCapability describes one selectable permission/approval mode.
type PermissionModeCapability struct {
	ID          string `json:"id"`
	Label       string `json:"label"`
	Description string `json:"description,omitempty"`
}

// SlashCommandCapability describes a slash command exposed by a driver or workspace skill.
type SlashCommandCapability struct {
	Name        string `json:"name"`
	Description string `json:"description"`
	ArgsHint    string `json:"args_hint,omitempty"`
	Source      string `json:"source"`
}

// DriverCapabilities is the single source of truth for UI composer controls and slash completion.
type DriverCapabilities struct {
	DriverID              string                     `json:"driver_id"`
	Label                 string                     `json:"label"`
	Available             bool                       `json:"available"`
	DefaultModel          string                     `json:"default_model,omitempty"`
	Models                []ModelCapability          `json:"models"`
	EffortLevels          []string                   `json:"effort_levels"`
	DefaultEffort         string                     `json:"default_effort,omitempty"`
	PermissionModes       []PermissionModeCapability `json:"permission_modes"`
	DefaultPermissionMode string                     `json:"default_permission_mode,omitempty"`
	SlashCommands         []SlashCommandCapability   `json:"slash_commands"`
	ContextWindow         int                        `json:"context_window"`
	CompactionThreshold   float64                    `json:"compaction_threshold"`
	SupportsNativeCompact bool                       `json:"supports_native_compact"`
}

type kimiProbeResult struct {
	Models        []ModelCapability
	EffortLevels  []string
	Modes         []PermissionModeCapability
	ModeConfigID  string
	SlashCommands []SlashCommandCapability
}

type kimiCapCacheEntry struct {
	result  kimiProbeResult
	expires time.Time
}

// DefaultDriverCapabilities returns the curated capability baseline for a Tier-1 driver.
// Dynamic ACP data (Kimi configOptions / available_commands_update) and workspace skills are
// merged on top by SessionManager.DriverCapabilities.
func DefaultDriverCapabilities(driverID string) DriverCapabilities {
	commonEffort := []string{"low", "medium", "high", "max"}
	switch driverID {
	case "codex":
		return DriverCapabilities{
			DriverID:     "codex",
			Label:        "Codex",
			Available:    true,
			DefaultModel: "gpt-5.4-codex",
			Models: []ModelCapability{
				{ID: "gpt-5.4-codex", Label: "GPT-5.4 Codex", ContextWindow: 272000, SupportsEffort: true, DefaultEffort: "medium"},
				{ID: "gpt-5.4", Label: "GPT-5.4", ContextWindow: 272000, SupportsEffort: true, DefaultEffort: "medium"},
				{ID: "gpt-5.4-mini", Label: "GPT-5.4 Mini", ContextWindow: 272000, SupportsEffort: false},
			},
			EffortLevels:  commonEffort,
			DefaultEffort: "medium",
			PermissionModes: []PermissionModeCapability{
				{ID: "suggest", Label: "Suggest", Description: "Read-only suggestions; approve commands and edits"},
				{ID: "auto-edit", Label: "Auto Edit", Description: "Edit workspace files; approve shell commands"},
				{ID: "full-auto", Label: "Full Auto", Description: "Run commands and edits without approval"},
			},
			DefaultPermissionMode: "auto-edit",
			ContextWindow:         272000,
			CompactionThreshold:   DefaultCompactionThreshold,
			SupportsNativeCompact: false,
		}
	case "kimi":
		return DriverCapabilities{
			DriverID:     "kimi",
			Label:        "Kimi CLI",
			Available:    true,
			DefaultModel: "kimi-k2.5",
			Models: []ModelCapability{
				{ID: "kimi-k2.5", Label: "Kimi K2.5", ContextWindow: 256000},
				{ID: "kimi-k2-thinking", Label: "Kimi K2 Thinking", ContextWindow: 256000},
				{ID: "kimi-k2-turbo", Label: "Kimi K2 Turbo", ContextWindow: 256000},
			},
			EffortLevels:  []string{},
			DefaultEffort: "",
			PermissionModes: []PermissionModeCapability{
				{ID: "default", Label: "Default", Description: "Ask for approval when required by the agent"},
				{ID: "plan", Label: "Plan", Description: "Plan first; wait for approval before edits"},
				{ID: "yolo", Label: "YOLO", Description: "Auto-approve tool calls"},
			},
			DefaultPermissionMode: "default",
			ContextWindow:         256000,
			CompactionThreshold:   DefaultCompactionThreshold,
			SupportsNativeCompact: false,
		}
	default: // claude
		return DriverCapabilities{
			DriverID:     "claude",
			Label:        "Claude Code",
			Available:    true,
			DefaultModel: "claude-sonnet-5-6",
			Models: []ModelCapability{
				{ID: "claude-opus-5-6", Label: "Claude Opus 5.6", ContextWindow: 200000, SupportsEffort: true, DefaultEffort: "high"},
				{ID: "claude-sonnet-5-6", Label: "Claude Sonnet 5.6", ContextWindow: 200000, SupportsEffort: true, DefaultEffort: "medium"},
				{ID: "claude-haiku-5-5", Label: "Claude Haiku 5.5", ContextWindow: 200000, SupportsEffort: false},
				{ID: "claude-fable-5-2", Label: "Claude Fable 5.2", ContextWindow: 200000, SupportsEffort: true, DefaultEffort: "high"},
			},
			EffortLevels:  commonEffort,
			DefaultEffort: "medium",
			PermissionModes: []PermissionModeCapability{
				{ID: "default", Label: "Default", Description: "Prompt for permission before risky actions"},
				{ID: "plan", Label: "Plan", Description: "Read-only planning mode; no edits without approval"},
				{ID: "acceptEdits", Label: "Accept Edits", Description: "Automatically accept file edits"},
				{ID: "bypassPermissions", Label: "Bypass Permissions", Description: "Skip permission prompts (use with caution)"},
			},
			DefaultPermissionMode: "default",
			ContextWindow:         200000,
			CompactionThreshold:   DefaultCompactionThreshold,
			SupportsNativeCompact: true,
		}
	}
}

func builtinSlashCommands(driverID string) []SlashCommandCapability {
	base := []SlashCommandCapability{
		{Name: "/compact", Description: "Compact the conversation context", ArgsHint: "[focus_note]", Source: SlashSourceCLIBuiltin},
		{Name: "/model", Description: "Switch the active model", ArgsHint: "<model_id>", Source: SlashSourceCLIBuiltin},
		{Name: "/help", Description: "List available slash commands and skills", Source: SlashSourceCLIBuiltin},
	}
	switch driverID {
	case "codex":
		base = append(base,
			SlashCommandCapability{Name: "/approvals", Description: "Show or change the approval mode", ArgsHint: "<mode>", Source: SlashSourceCLIBuiltin},
			SlashCommandCapability{Name: "/review", Description: "Review the current workspace diff", ArgsHint: "[path]", Source: SlashSourceCLIBuiltin},
		)
	case "kimi":
		// Kimi advertises its slash commands dynamically over ACP available_commands_update.
	default:
		base = append(base,
			SlashCommandCapability{Name: "/clear", Description: "Start a fresh conversation segment", Source: SlashSourceCLIBuiltin},
			SlashCommandCapability{Name: "/permissions", Description: "Show or change the permission mode", ArgsHint: "<mode>", Source: SlashSourceCLIBuiltin},
			SlashCommandCapability{Name: "/review", Description: "Review the current workspace diff", ArgsHint: "[path]", Source: SlashSourceCLIBuiltin},
		)
	}
	return base
}

// DriverCapabilities assembles live capabilities for driverID, including dynamic Kimi ACP
// configOptions/available_commands_update and workspace/user skill scanning.
func (m *SessionManager) DriverCapabilities(ctx context.Context, driverID, workspacePath string) DriverCapabilities {
	driverID = strings.ToLower(strings.TrimSpace(driverID))
	if driverID == "" {
		driverID = "claude"
	}
	caps := DefaultDriverCapabilities(driverID)
	available, spec := m.probeDriverAvailability(ctx, driverID, workspacePath)
	caps.Available = available
	if driverID == "kimi" && available && spec.Source == "native" && spec.Command != "" {
		if probed, ok := m.kimiCapabilities(ctx, spec.Command, workspacePath); ok {
			if len(probed.Models) > 0 {
				caps.Models = probed.Models
				caps.DefaultModel = probed.Models[0].ID
				caps.ContextWindow = probed.Models[0].ContextWindow
			}
			if len(probed.EffortLevels) > 0 {
				caps.EffortLevels = probed.EffortLevels
			}
			if len(probed.Modes) > 0 {
				caps.PermissionModes = mergePermissionModes(probed.Modes, DefaultDriverCapabilities("kimi").PermissionModes)
			}
			if probed.ModeConfigID != "" {
				m.capMu.Lock()
				if m.kimiModeConfigID == nil {
					m.kimiModeConfigID = make(map[string]string)
				}
				m.kimiModeConfigID[driverID] = probed.ModeConfigID
				m.capMu.Unlock()
			}
		}
	}

	commands := builtinSlashCommands(driverID)
	// Live ACP advertised commands captured from turns.
	m.capMu.Lock()
	liveACP := append([]SlashCommandCapability(nil), m.acpCommands[driverID]...)
	m.capMu.Unlock()
	if driverID == "kimi" && available && spec.Source == "native" && spec.Command != "" {
		if probed, ok := m.kimiCapabilities(ctx, spec.Command, workspacePath); ok {
			commands = append(commands, probed.SlashCommands...)
		}
	}
	commands = append(commands, liveACP...)
	commands = append(commands, scanSlashCommands(workspacePath, homeDirForCapabilities())...)
	if driverID == "claude" {
		// Also merge any ACP advertised commands recorded under kimi only when relevant; no-op otherwise.
	}
	caps.SlashCommands = dedupeSlashCommands(commands)
	if caps.ContextWindow <= 0 {
		caps.ContextWindow = 200000
	}
	for i := range caps.Models {
		if caps.Models[i].ContextWindow <= 0 {
			caps.Models[i].ContextWindow = caps.ContextWindow
		}
	}
	spanCtx := ctx
	diag.RecordEvent(spanCtx, "orchestrator", "driver.capabilities",
		slog.String("driver_id", driverID),
		slog.Bool("available", caps.Available),
		slog.Int("models", len(caps.Models)),
		slog.Int("permission_modes", len(caps.PermissionModes)),
		slog.Int("slash_commands", len(caps.SlashCommands)),
	)
	return caps
}

func (m *SessionManager) probeDriverAvailability(ctx context.Context, driverID, workspacePath string) (bool, DriverSpec) {
	spec, err := m.ResolveDriver(ctx, driverID, workspacePath)
	if err != nil {
		return false, DriverSpec{}
	}
	if driverID == "claude" || driverID == "codex" {
		if spec.Source == "builtin-adapter" {
			if _, lerr := m.envResolver.LookPath(driverID); lerr != nil {
				return false, spec
			}
		}
	}
	return true, spec
}

func mergePermissionModes(primary, fallback []PermissionModeCapability) []PermissionModeCapability {
	seen := map[string]bool{}
	out := make([]PermissionModeCapability, 0, len(primary)+len(fallback))
	for _, mode := range append(append([]PermissionModeCapability(nil), primary...), fallback...) {
		if mode.ID == "" || seen[mode.ID] {
			continue
		}
		seen[mode.ID] = true
		out = append(out, mode)
	}
	return out
}

func (m *SessionManager) kimiCapabilities(ctx context.Context, binPath, workspacePath string) (kimiProbeResult, bool) {
	key := binPath + "|" + workspacePath
	now := time.Now()
	m.capMu.Lock()
	if m.kimiCapCache == nil {
		m.kimiCapCache = make(map[string]kimiCapCacheEntry)
	}
	if entry, ok := m.kimiCapCache[key]; ok && now.Before(entry.expires) {
		m.capMu.Unlock()
		return entry.result, true
	}
	m.capMu.Unlock()

	probeCtx, cancel := context.WithTimeout(ctx, 1800*time.Millisecond)
	defer cancel()
	result, err := probeKimiACPCapabilities(probeCtx, binPath, workspacePath, m.buildDriverEnv(nil))
	if err != nil {
		diag.RecordEvent(ctx, "orchestrator", "driver.capabilities.probe",
			slog.String("driver_id", "kimi"), slog.String("err_code", "ERR_KIMI_PROBE"))
		return kimiProbeResult{}, false
	}
	m.capMu.Lock()
	m.kimiCapCache[key] = kimiCapCacheEntry{result: result, expires: now.Add(60 * time.Second)}
	m.capMu.Unlock()
	return result, true
}

// probeKimiACPCapabilities spawns a short-lived `kimi acp` session to read session/new
// configOptions and the ACP available_commands_update notification.
func probeKimiACPCapabilities(ctx context.Context, binPath, workspacePath string, env []string) (kimiProbeResult, error) {
	cmd := exec.Command(binPath, "acp")
	if workspacePath != "" {
		if fi, err := os.Stat(workspacePath); err == nil && fi.IsDir() {
			cmd.Dir = workspacePath
		}
	}
	cmd.Env = env
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return kimiProbeResult{}, err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return kimiProbeResult{}, err
	}
	if err := cmd.Start(); err != nil {
		return kimiProbeResult{}, err
	}
	defer func() {
		_ = stdin.Close()
		if cmd.Process != nil {
			_ = cmd.Process.Kill()
		}
		_ = cmd.Wait()
	}()

	lines := make(chan map[string]any, 32)
	go func() {
		sc := bufio.NewScanner(stdout)
		sc.Buffer(make([]byte, 64*1024), 4*1024*1024)
		for sc.Scan() {
			raw := sc.Bytes()
			if len(raw) == 0 {
				continue
			}
			var obj map[string]any
			if err := json.Unmarshal(raw, &obj); err != nil {
				continue
			}
			select {
			case lines <- obj:
			case <-ctx.Done():
				return
			}
		}
		close(lines)
	}()

	write := func(v any) error {
		b, err := json.Marshal(v)
		if err != nil {
			return err
		}
		_, err = stdin.Write(append(b, '\n'))
		return err
	}
	if err := write(map[string]any{
		"jsonrpc": "2.0", "id": 1, "method": "initialize",
		"params": map[string]any{
			"protocolVersion":    1,
			"clientCapabilities": map[string]any{"fs": map[string]bool{"readTextFile": true, "writeTextFile": true}, "terminal": true},
			"clientInfo":         map[string]string{"name": "oneagent", "version": "0.1.0"},
		},
	}); err != nil {
		return kimiProbeResult{}, err
	}

	var result kimiProbeResult
	gotInit := false
	gotSession := false
	gotCommands := false
	cwd := workspacePath
	if cwd == "" {
		cwd, _ = os.Getwd()
	}
	sessionDeadline := time.Time{}
	for {
		var timerC <-chan time.Time
		var timer *time.Timer
		if gotSession && !gotCommands {
			wait := 350 * time.Millisecond
			if !sessionDeadline.IsZero() {
				wait = time.Until(sessionDeadline)
				if wait < 0 {
					wait = 0
				}
			} else {
				sessionDeadline = time.Now().Add(350 * time.Millisecond)
			}
			timer = time.NewTimer(wait)
			timerC = timer.C
		}
		select {
		case <-ctx.Done():
			if timer != nil {
				timer.Stop()
			}
			if gotSession {
				return result, nil
			}
			return kimiProbeResult{}, ctx.Err()
		case <-timerC:
			return result, nil
		case msg, ok := <-lines:
			if timer != nil {
				timer.Stop()
			}
			if !ok {
				if gotSession {
					return result, nil
				}
				return kimiProbeResult{}, fmt.Errorf("kimi acp closed before session/new response")
			}
			method, _ := msg["method"].(string)
			if method == "session/update" {
				params, _ := msg["params"].(map[string]any)
				upd, _ := params["update"].(map[string]any)
				if upd != nil && upd["sessionUpdate"] == "available_commands_update" {
					for _, cmd := range parseAvailableCommands(upd) {
						result.SlashCommands = append(result.SlashCommands, cmd)
					}
					if len(result.SlashCommands) > 0 {
						gotCommands = true
					}
				}
				continue
			}
			if method != "" {
				continue
			}
			idNum := numericID(msg["id"])
			if idNum == 1 && !gotInit {
				gotInit = true
				if errObj, ok := msg["error"]; ok && errObj != nil {
					return kimiProbeResult{}, fmt.Errorf("kimi initialize error")
				}
				if err := write(map[string]any{
					"jsonrpc": "2.0", "id": 2, "method": "session/new",
					"params": map[string]any{"cwd": cwd, "mcpServers": []any{}},
				}); err != nil {
					return kimiProbeResult{}, err
				}
			} else if idNum == 2 && !gotSession {
				gotSession = true
				if errObj, ok := msg["error"]; ok && errObj != nil {
					return kimiProbeResult{}, fmt.Errorf("kimi session/new error")
				}
				res, _ := msg["result"].(map[string]any)
				if res != nil {
					parseKimiConfigOptions(res["configOptions"], &result)
				}
				if gotCommands {
					return result, nil
				}
				sessionDeadline = time.Now().Add(350 * time.Millisecond)
			}
		}
	}
}

func numericID(v any) int {
	switch n := v.(type) {
	case float64:
		return int(n)
	case int:
		return n
	case json.Number:
		i, _ := n.Int64()
		return int(i)
	}
	return 0
}

func parseKimiConfigOptions(raw any, out *kimiProbeResult) {
	arr, ok := raw.([]any)
	if !ok {
		return
	}
	for _, item := range arr {
		opt, ok := item.(map[string]any)
		if !ok {
			continue
		}
		id := strings.ToLower(firstNonEmpty(strField(opt, "id"), strField(opt, "category")))
		category := strings.ToLower(strField(opt, "category"))
		isModel := id == "model" || category == "model" || strings.Contains(id, "model")
		isMode := id == "mode" || id == "permission_mode" || id == "approval_policy" || category == "mode" || strings.Contains(id, "permission") || strings.Contains(id, "approval")
		isEffort := id == "effort" || id == "reasoning_effort" || category == "effort" || category == "reasoning" || strings.Contains(id, "thinking")
		if isModel {
			models := modelsFromConfigOption(opt)
			if len(models) > 0 {
				out.Models = models
			}
		}
		if isMode {
			modes := modesFromConfigOption(opt)
			if len(modes) > 0 {
				out.Modes = modes
				out.ModeConfigID = strField(opt, "id")
			}
		}
		if isEffort {
			levels := optionValues(opt)
			if len(levels) > 0 {
				out.EffortLevels = levels
			}
		}
	}
}

func optionValues(opt map[string]any) []string {
	var vals []string
	if rawOpts, ok := opt["options"].([]any); ok {
		for _, el := range rawOpts {
			m, ok := el.(map[string]any)
			if !ok {
				continue
			}
			v := firstNonEmpty(strField(m, "value"), strField(m, "id"))
			if v != "" {
				vals = append(vals, v)
			}
		}
	}
	return vals
}

func modelsFromConfigOption(opt map[string]any) []ModelCapability {
	var models []ModelCapability
	seen := map[string]bool{}
	if rawOpts, ok := opt["options"].([]any); ok {
		for _, el := range rawOpts {
			m, ok := el.(map[string]any)
			if !ok {
				continue
			}
			id := firstNonEmpty(strField(m, "value"), strField(m, "id"))
			if id == "" || seen[id] {
				continue
			}
			seen[id] = true
			label := firstNonEmpty(strField(m, "name"), strField(m, "label"), id)
			models = append(models, ModelCapability{ID: id, Label: label, ContextWindow: 256000})
		}
	}
	if len(models) == 0 {
		cur := firstNonEmpty(strField(opt, "currentValue"), strField(opt, "current_value"))
		if cur != "" {
			models = append(models, ModelCapability{ID: cur, Label: cur, ContextWindow: 256000})
		}
	}
	return models
}

func modesFromConfigOption(opt map[string]any) []PermissionModeCapability {
	var modes []PermissionModeCapability
	seen := map[string]bool{}
	if rawOpts, ok := opt["options"].([]any); ok {
		for _, el := range rawOpts {
			m, ok := el.(map[string]any)
			if !ok {
				continue
			}
			id := firstNonEmpty(strField(m, "value"), strField(m, "id"))
			if id == "" || seen[id] {
				continue
			}
			seen[id] = true
			label := firstNonEmpty(strField(m, "name"), strField(m, "label"), id)
			modes = append(modes, PermissionModeCapability{ID: id, Label: label, Description: strField(m, "description")})
		}
	}
	return modes
}

func parseAvailableCommands(upd map[string]any) []SlashCommandCapability {
	raw, ok := upd["availableCommands"].([]any)
	if !ok {
		raw, ok = upd["available_commands"].([]any)
	}
	if !ok {
		raw, ok = upd["commands"].([]any)
	}
	var out []SlashCommandCapability
	for _, el := range raw {
		m, ok := el.(map[string]any)
		if !ok {
			continue
		}
		name := normalizeSlashName(firstNonEmpty(strField(m, "name"), strField(m, "command")))
		if name == "" {
			continue
		}
		argsHint := firstNonEmpty(strField(m, "input"), strField(m, "inputHint"), strField(m, "args_hint"), strField(m, "argsHint"))
		if argsHint != "" && !strings.HasPrefix(argsHint, "[") && !strings.HasPrefix(argsHint, "<") {
			argsHint = "<" + argsHint + ">"
		}
		out = append(out, SlashCommandCapability{
			Name:        name,
			Description: firstNonEmpty(strField(m, "description"), strField(m, "title")),
			ArgsHint:    argsHint,
			Source:      SlashSourceACPAdvertised,
		})
	}
	return out
}

func normalizeSlashName(name string) string {
	name = strings.TrimSpace(name)
	if name == "" {
		return ""
	}
	if !strings.HasPrefix(name, "/") {
		name = "/" + name
	}
	return name
}

func homeDirForCapabilities() string {
	home, err := os.UserHomeDir()
	if err != nil {
		return ""
	}
	return home
}

func scanSlashCommands(workspacePath, homeDir string) []SlashCommandCapability {
	var out []SlashCommandCapability
	seen := map[string]bool{}
	add := func(c SlashCommandCapability) {
		key := strings.ToLower(c.Name)
		if key == "" || seen[key] {
			return
		}
		seen[key] = true
		out = append(out, c)
	}
	if workspacePath != "" {
		for _, c := range scanCommandDir(filepath.Join(workspacePath, ".claude", "commands"), SlashSourceWorkspaceSkill) {
			add(c)
		}
		for _, c := range scanSkillsDir(filepath.Join(workspacePath, ".oneagent", "skills"), SlashSourceWorkspaceSkill) {
			add(c)
		}
	}
	if homeDir != "" {
		for _, c := range scanCommandDir(filepath.Join(homeDir, ".claude", "commands"), SlashSourceUserSkill) {
			add(c)
		}
		for _, c := range scanSkillsDir(filepath.Join(homeDir, ".claude", "skills"), SlashSourceUserSkill) {
			add(c)
		}
	}
	sort.SliceStable(out, func(i, j int) bool { return out[i].Name < out[j].Name })
	return out
}

func scanCommandDir(dir, source string) []SlashCommandCapability {
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil
	}
	var out []SlashCommandCapability
	for _, ent := range entries {
		name := ent.Name()
		full := filepath.Join(dir, name)
		if ent.IsDir() {
			for _, sub := range scanCommandDirDepth(full, name, source, 2) {
				out = append(out, sub)
			}
			continue
		}
		if !strings.HasSuffix(strings.ToLower(name), ".md") {
			continue
		}
		stem := strings.TrimSuffix(name, filepath.Ext(name))
		meta := readSlashFileMeta(full)
		cmdName := "/" + stem
		desc := meta.description
		if desc == "" {
			desc = "Workspace command"
		}
		argsHint := ""
		if meta.hasArgs {
			argsHint = "[args]"
		}
		out = append(out, SlashCommandCapability{Name: normalizeSlashName(firstNonEmpty(meta.name, cmdName)), Description: desc, ArgsHint: argsHint, Source: source})
	}
	return out
}

func scanCommandDirDepth(dir, prefix, source string, depth int) []SlashCommandCapability {
	if depth <= 0 {
		return nil
	}
	entries, err := os.ReadDir(dir)
	if err != nil {
		return nil
	}
	var out []SlashCommandCapability
	for _, ent := range entries {
		full := filepath.Join(dir, ent.Name())
		if ent.IsDir() {
			out = append(out, scanCommandDirDepth(full, prefix+":"+ent.Name(), source, depth-1)...)
			continue
		}
		if !strings.HasSuffix(strings.ToLower(ent.Name()), ".md") {
			continue
		}
		stem := strings.TrimSuffix(ent.Name(), filepath.Ext(ent.Name()))
		meta := readSlashFileMeta(full)
		desc := meta.description
		if desc == "" {
			desc = "Workspace command"
		}
		argsHint := ""
		if meta.hasArgs {
			argsHint = "[args]"
		}
		out = append(out, SlashCommandCapability{Name: normalizeSlashName(prefix + ":" + stem), Description: desc, ArgsHint: argsHint, Source: source})
	}
	return out
}

func scanSkillsDir(dir, source string) []SlashCommandCapability {
	var out []SlashCommandCapability
	_ = filepath.WalkDir(dir, func(path string, d os.DirEntry, err error) error {
		if err != nil {
			return nil
		}
		if d.IsDir() {
			rel, rerr := filepath.Rel(dir, path)
			if rerr == nil && strings.Count(rel, string(os.PathSeparator)) > 2 {
				return filepath.SkipDir
			}
			return nil
		}
		if !strings.EqualFold(d.Name(), "SKILL.md") {
			return nil
		}
		meta := readSlashFileMeta(path)
		skillName := meta.name
		if skillName == "" {
			skillName = filepath.Base(filepath.Dir(path))
		}
		desc := meta.description
		if desc == "" {
			desc = "Skill"
		}
		out = append(out, SlashCommandCapability{
			Name:        normalizeSlashName(skillName),
			Description: desc,
			ArgsHint:    "[args]",
			Source:      source,
		})
		return nil
	})
	sort.SliceStable(out, func(i, j int) bool { return out[i].Name < out[j].Name })
	return out
}

type slashFileMeta struct {
	name        string
	description string
	hasArgs     bool
}

func readSlashFileMeta(path string) slashFileMeta {
	f, err := os.Open(path)
	if err != nil {
		return slashFileMeta{}
	}
	defer f.Close()
	data, _ := io.ReadAll(io.LimitReader(f, 16*1024))
	text := string(data)
	meta := slashFileMeta{}
	if strings.Contains(text, "$ARGUMENTS") || strings.Contains(text, "{{args}}") || strings.Contains(text, "{{ arguments }}") {
		meta.hasArgs = true
	}
	lines := strings.Split(text, "\n")
	inFront := false
	frontDone := false
	for i, raw := range lines {
		line := strings.TrimSpace(raw)
		if i == 0 && line == "---" {
			inFront = true
			continue
		}
		if inFront {
			if line == "---" {
				inFront = false
				frontDone = true
				continue
			}
			if strings.HasPrefix(strings.ToLower(line), "name:") {
				meta.name = strings.Trim(strings.TrimSpace(line[len("name:"):]), `"'`)
			} else if strings.HasPrefix(strings.ToLower(line), "description:") {
				meta.description = strings.Trim(strings.TrimSpace(line[len("description:"):]), `"'`)
			}
			continue
		}
		if frontDone && i > 0 {
			// continue scanning body for args marker already done
		}
		if meta.description == "" && line != "" && !strings.HasPrefix(line, "#") && !strings.HasPrefix(line, "---") {
			meta.description = line
		}
		if !strings.HasPrefix(line, "#") && line != "" && line != "---" && i > 2 && meta.description == "" {
			meta.description = line
		}
		if meta.description != "" && meta.name != "" {
			break
		}
	}
	if meta.description == "" {
		for _, raw := range lines {
			line := strings.TrimSpace(raw)
			if strings.HasPrefix(line, "#") {
				meta.description = strings.TrimSpace(strings.TrimLeft(line, "#"))
				break
			}
		}
	}
	if len([]rune(meta.description)) > 160 {
		meta.description = string([]rune(meta.description)[:160]) + "…"
	}
	return meta
}

func dedupeSlashCommands(list []SlashCommandCapability) []SlashCommandCapability {
	seen := map[string]bool{}
	out := make([]SlashCommandCapability, 0, len(list))
	for _, c := range list {
		if c.Name == "" {
			continue
		}
		c.Name = normalizeSlashName(c.Name)
		key := strings.ToLower(c.Name)
		if seen[key] {
			continue
		}
		seen[key] = true
		if c.Description == "" {
			c.Description = c.Name
		}
		out = append(out, c)
	}
	return out
}

// normalizeDriverConfig validates optional model/effort/permission selections against capabilities.
// Empty values mean "keep driver default" and are returned unchanged.
func normalizeDriverConfig(caps DriverCapabilities, driverID, model, effort, permissionMode string) (string, string, string, error) {
	model = strings.TrimSpace(model)
	effort = strings.TrimSpace(effort)
	permissionMode = strings.TrimSpace(permissionMode)
	var selectedModel *ModelCapability
	if model != "" {
		for i := range caps.Models {
			if caps.Models[i].ID == model {
				selectedModel = &caps.Models[i]
				break
			}
		}
		if selectedModel == nil {
			return "", "", "", fmt.Errorf("%w: unknown model %q for driver %q", ErrInvalidParams, model, driverID)
		}
	}
	if effort != "" {
		if len(caps.EffortLevels) == 0 || !containsString(caps.EffortLevels, effort) {
			return "", "", "", fmt.Errorf("%w: unsupported reasoning_effort %q for driver %q", ErrInvalidParams, effort, driverID)
		}
		if selectedModel != nil && !selectedModel.SupportsEffort {
			return "", "", "", fmt.Errorf("%w: model %q does not support reasoning_effort", ErrInvalidParams, model)
		}
	}
	if permissionMode != "" {
		found := false
		for _, m := range caps.PermissionModes {
			if m.ID == permissionMode {
				found = true
				break
			}
		}
		if !found {
			return "", "", "", fmt.Errorf("%w: unsupported permission_mode %q for driver %q", ErrInvalidParams, permissionMode, driverID)
		}
	}
	return model, effort, permissionMode, nil
}

func containsString(list []string, want string) bool {
	for _, v := range list {
		if v == want {
			return true
		}
	}
	return false
}

// modelContextWindow returns the context window for modelID (or the driver default window).
func modelContextWindow(caps DriverCapabilities, modelID string) int {
	for _, m := range caps.Models {
		if m.ID == modelID && m.ContextWindow > 0 {
			return m.ContextWindow
		}
	}
	if caps.ContextWindow > 0 {
		return caps.ContextWindow
	}
	return 200000
}
