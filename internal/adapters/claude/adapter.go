package claude

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"log/slog"
	"os"
	"os/exec"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"oneagent/internal/adapters/tailbuf"
	"oneagent/internal/diag"
	"oneagent/internal/drivererr"
	"oneagent/internal/orchestrator"
)

// Adapter bridges OneAgent's frozen ACP v1 stdio protocol to Claude Code's
// bidirectional stream-json CLI (--strict-mcp-config + --permission-prompts host).
type Adapter struct {
	ClaudePath string
	In         io.Reader
	Out        io.Writer

	outMu            sync.Mutex
	cwd              string
	driverSessionID  string
	pendingSessionID string

	procMu        sync.Mutex
	cmd           *exec.Cmd
	procStdin     io.WriteCloser
	turnCancel    context.CancelFunc
	turnCtx       context.Context
	turnCancelled *atomic.Bool

	permMu  sync.Mutex
	permSeq atomic.Uint64
	pending map[string]chan acpResponse

	stateMu         sync.Mutex
	model           string
	reasoningEffort string
	permissionMode  string
}

type acpResponse struct {
	Result json.RawMessage `json:"result"`
	Error  *struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
	} `json:"error"`
}

func (a *Adapter) ensurePending() {
	a.permMu.Lock()
	if a.pending == nil {
		a.pending = make(map[string]chan acpResponse)
	}
	a.permMu.Unlock()
}

// Run serves ACP v1 stdio until EOF or context cancellation.
func (a *Adapter) Run(ctx context.Context) error {
	a.ensurePending()
	sc := bufio.NewScanner(a.In)
	sc.Buffer(make([]byte, 64*1024), 4*1024*1024)
	for sc.Scan() {
		line := sc.Bytes()
		if len(line) == 0 {
			continue
		}
		var req struct {
			JSONRPC string          `json:"jsonrpc"`
			ID      json.RawMessage `json:"id,omitempty"`
			Method  string          `json:"method"`
			Params  json.RawMessage `json:"params,omitempty"`
			Result  json.RawMessage `json:"result,omitempty"`
			Error   json.RawMessage `json:"error,omitempty"`
		}
		if err := json.Unmarshal(line, &req); err != nil {
			continue
		}
		// Response to an outbound permission request (from daemon).
		if req.Method == "" && len(req.ID) > 0 && (len(req.Result) > 0 || len(req.Error) > 0) {
			key := normalizeID(req.ID)
			a.permMu.Lock()
			ch, ok := a.pending[key]
			if ok {
				delete(a.pending, key)
			}
			a.permMu.Unlock()
			if ok {
				var resp acpResponse
				_ = json.Unmarshal(line, &resp)
				select {
				case ch <- resp:
				default:
				}
			}
			continue
		}
		switch req.Method {
		case "initialize":
			end := diag.StartSpan(ctx, "adapter.claude", "initialize")
			n, _ := a.writeACPBytes(map[string]any{
				"jsonrpc": "2.0",
				"id":      req.ID,
				"result": map[string]any{
					"protocolVersion": 1,
					"agentCapabilities": map[string]any{
						"loadSession":        true,
						"promptCapabilities": map[string]any{"image": true, "embeddedContext": true},
					},
				},
			})
			end(slog.Int("bytes_in", len(line)), slog.Int("bytes_out", n))
		case "session/new":
			end := diag.StartSpan(ctx, "adapter.claude", "session/new")
			var p struct {
				Cwd string `json:"cwd"`
			}
			_ = json.Unmarshal(req.Params, &p)
			a.stateMu.Lock()
			if p.Cwd != "" {
				a.cwd = p.Cwd
			}
			sid := a.driverSessionID
			if sid == "" {
				// Mint a non-resumable placeholder so ACP v1 updates/cancel always carry a sessionId.
				sid = fmt.Sprintf("claude-pending-%d", time.Now().UnixNano())
				a.pendingSessionID = sid
			}
			a.stateMu.Unlock()
			// Defer actual claude process spawn until first prompt.
			n, _ := a.writeACPBytes(map[string]any{
				"jsonrpc": "2.0",
				"id":      req.ID,
				"result": map[string]any{
					"sessionId": sid,
				},
			})
			end(slog.Int("bytes_in", len(line)), slog.Int("bytes_out", n))
		case "session/load":
			end := diag.StartSpan(ctx, "adapter.claude", "session/load")
			var p struct {
				SessionID string `json:"sessionId"`
				Cwd       string `json:"cwd"`
			}
			_ = json.Unmarshal(req.Params, &p)
			if !isRealClaudeSessionID(p.SessionID) {
				n, _ := a.writeACPBytes(map[string]any{
					"jsonrpc": "2.0",
					"id":      req.ID,
					"error":   map[string]any{"code": -32000, "message": "placeholder session is not resumable"},
				})
				end(slog.String("err_code", "ERR_SESSION_LOAD"), slog.Int("bytes_in", len(line)), slog.Int("bytes_out", n))
				continue
			}
			a.stateMu.Lock()
			a.driverSessionID = p.SessionID
			if p.Cwd != "" {
				a.cwd = p.Cwd
			}
			a.stateMu.Unlock()
			n, _ := a.writeACPBytes(map[string]any{
				"jsonrpc": "2.0",
				"id":      req.ID,
				"result":  map[string]any{"loaded": true},
			})
			end(slog.Int("bytes_in", len(line)), slog.Int("bytes_out", n))
		case "session/prompt":
			var p struct {
				SessionID string `json:"sessionId"`
				Prompt    []struct {
					Type string `json:"type"`
					Text string `json:"text"`
				} `json:"prompt"`
			}
			_ = json.Unmarshal(req.Params, &p)
			var text string
			for _, blk := range p.Prompt {
				if blk.Type == "text" {
					text += blk.Text
				}
			}
			reqID := req.ID
			// Establish per-turn cancel state synchronously before the goroutine starts so a
			// session/cancel racing with goroutine startup is never lost or reset.
			a.procMu.Lock()
			if a.turnCancel != nil {
				a.turnCancel()
			}
			turnCtx, cancel := context.WithCancel(ctx)
			cancelled := &atomic.Bool{}
			a.turnCtx = turnCtx
			a.turnCancel = cancel
			a.turnCancelled = cancelled
			a.procMu.Unlock()
			promptSessionID := p.SessionID
			go func() {
				defer func() {
					cancel()
					a.procMu.Lock()
					if a.turnCtx == turnCtx {
						a.turnCtx = nil
						a.turnCancel = nil
						a.turnCancelled = nil
						a.cmd = nil
						a.procStdin = nil
					}
					a.procMu.Unlock()
				}()
				if err := a.runTurn(turnCtx, reqID, text, promptSessionID, cancelled); err != nil {
					a.writeACPError(reqID, "claude", err.Error())
				}
			}()
		case "session/set_config_option":
			end := diag.StartSpan(ctx, "adapter.claude", "session/set_config_option")
			var p struct {
				ConfigID string `json:"configId"`
				Value    string `json:"value"`
			}
			_ = json.Unmarshal(req.Params, &p)
			applied := true
			a.stateMu.Lock()
			switch strings.ToLower(strings.TrimSpace(p.ConfigID)) {
			case "model", "model_id":
				a.model = strings.TrimSpace(p.Value)
			case "reasoning_effort", "effort":
				a.reasoningEffort = strings.TrimSpace(p.Value)
			case "permission_mode", "mode", "approval_policy":
				a.permissionMode = strings.TrimSpace(p.Value)
			default:
				applied = false
			}
			a.stateMu.Unlock()
			n, _ := a.writeACPBytes(map[string]any{
				"jsonrpc": "2.0",
				"id":      req.ID,
				"result":  map[string]any{"ok": applied},
			})
			end(slog.Int("bytes_in", len(line)), slog.Int("bytes_out", n))
		case "session/cancel":
			a.cancelActiveTurn()
		}
	}
	return sc.Err()
}

// BuildArgs constructs the spike-verified Claude Code CLI arguments.
// Always includes --strict-mcp-config to prevent hanging third-party user MCP servers.
func BuildArgs(resumeSessionID string) []string {
	return BuildArgsWithConfig(resumeSessionID, "", "", "")
}

// BuildArgsWithConfig appends per-turn model, reasoning effort, and permission mode flags.
func BuildArgsWithConfig(resumeSessionID, model, reasoningEffort, permissionMode string) []string {
	args := []string{
		"-p",
		"--verbose",
		"--strict-mcp-config",
		"--input-format", "stream-json",
		"--output-format", "stream-json",
		"--include-partial-messages",
		"--permission-prompts", "host",
		"--replay-user-messages",
	}
	if resumeSessionID != "" {
		args = append(args, "--resume", resumeSessionID)
	}
	if model = strings.TrimSpace(model); model != "" {
		args = append(args, "--model", model)
	}
	if reasoningEffort = strings.TrimSpace(reasoningEffort); reasoningEffort != "" {
		args = append(args, "--effort", reasoningEffort)
	}
	if permissionMode = strings.TrimSpace(permissionMode); permissionMode != "" {
		args = append(args, "--permission-mode", permissionMode)
	}
	return args
}

func (a *Adapter) runTurn(turnCtx context.Context, acpReqID json.RawMessage, promptText string, promptSessionID string, cancelled *atomic.Bool) error {
	debugOn := diag.Enabled()
	end := diag.StartSpan(turnCtx, "adapter.claude", "session/prompt")
	var turnStart time.Time
	var ttfb time.Duration
	hasTTFB := false
	bytesOutTotal := 0
	if debugOn {
		turnStart = time.Now()
	}

	a.stateMu.Lock()
	resumeSID := a.driverSessionID
	pendingSID := a.pendingSessionID
	cwd := a.cwd
	cfgModel := a.model
	cfgEffort := a.reasoningEffort
	cfgMode := a.permissionMode
	a.stateMu.Unlock()
	if resumeSID == "" && isRealClaudeSessionID(promptSessionID) {
		resumeSID = promptSessionID
	}
	activeSID := resumeSID
	if activeSID == "" {
		if pendingSID == "" {
			pendingSID = fmt.Sprintf("claude-pending-%d", time.Now().UnixNano())
			a.stateMu.Lock()
			if a.pendingSessionID == "" {
				a.pendingSessionID = pendingSID
			}
			a.stateMu.Unlock()
		}
		activeSID = pendingSID
	}

	if turnCtx.Err() != nil {
		// Cancelled before spawning Claude: converge immediately with an ACP cancelled result.
		n, _ := a.writeACPBytes(map[string]any{
			"jsonrpc": "2.0",
			"id":      acpReqID,
			"result": map[string]any{
				"sessionId":  activeSID,
				"stopReason": "cancelled",
			},
		})
		bytesOutTotal += n
		if debugOn {
			end(slog.Int("bytes_out", bytesOutTotal), slog.String("err_code", "ERR_CANCELLED"))
		}
		return nil
	}

	args := BuildArgsWithConfig(resumeSID, cfgModel, cfgEffort, cfgMode)
	// Not using CommandContext: a session/cancel must first try the graceful interrupt control
	// request and only fall back to Kill after 3s, while turnCtx cancellation unblocks pending
	// permission waits.
	resolver := orchestrator.DefaultEnvResolver()
	claudePath := a.ClaudePath
	if claudePath == "" {
		if p, lerr := resolver.LookPath("claude"); lerr == nil {
			claudePath = p
		} else {
			claudePath = "claude"
		}
	}
	stderrBuf := tailbuf.New(8 * 1024)
	cmd := exec.Command(claudePath, args...)
	if cwd != "" {
		cmd.Dir = cwd
	}
	cmd.Env = resolver.EnvWithPATH(os.Environ(), nil)
	cmd.Stderr = stderrBuf
	stdin, err := cmd.StdinPipe()
	if err != nil {
		end(slog.Int("bytes_in", len(promptText)), slog.String("err_code", "ERR_CLAUDE_PIPE"))
		return err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		end(slog.Int("bytes_in", len(promptText)), slog.String("err_code", "ERR_CLAUDE_PIPE"))
		return err
	}
	if err := cmd.Start(); err != nil {
		end(slog.Int("bytes_in", len(promptText)), slog.String("err_code", "ERR_CLAUDE_START"))
		return fmt.Errorf("start claude: %w", err)
	}
	a.procMu.Lock()
	a.cmd = cmd
	a.procStdin = stdin
	a.procMu.Unlock()
	waited := false
	waitCmd := func(timeout time.Duration) error {
		if waited {
			return nil
		}
		done := make(chan error, 1)
		go func() { done <- cmd.Wait() }()
		select {
		case werr := <-done:
			waited = true
			return werr
		case <-time.After(timeout):
			if cmd.Process != nil {
				_ = cmd.Process.Kill()
			}
			werr := <-done
			waited = true
			return werr
		}
	}
	defer func() {
		a.procMu.Lock()
		if a.turnCtx == turnCtx {
			a.cmd = nil
			a.procStdin = nil
			a.turnCancel = nil
			a.turnCtx = nil
		}
		a.procMu.Unlock()
		_ = stdin.Close()
		if !waited {
			_ = waitCmd(2 * time.Second)
		}
	}()

	userMsg := map[string]any{
		"type": "user",
		"message": map[string]any{
			"role":    "user",
			"content": promptText,
		},
	}
	b, _ := json.Marshal(userMsg)
	if _, err := stdin.Write(append(b, '\n')); err != nil {
		end(slog.Int("bytes_in", len(b)), slog.String("err_code", "ERR_CLAUDE_WRITE"))
		return err
	}

	emitUpdate := func(update map[string]any) int {
		n, _ := a.writeACPBytes(map[string]any{
			"jsonrpc": "2.0",
			"method":  "session/update",
			"params": map[string]any{
				"sessionId": activeSID,
				"update":    update,
			},
		})
		bytesOutTotal += n
		return n
	}

	seenTools := map[string]bool{}
	sawTextDelta := false
	var lastUsage any
	// emitTextChunk splits text into ACP agent_message_chunk updates.
	emitTextChunk := func(text string) {
		if text == "" {
			return
		}
		emitUpdate(map[string]any{
			"sessionUpdate": "agent_message_chunk",
			"content":       map[string]any{"type": "text", "text": text},
		})
	}

	sc := bufio.NewScanner(stdout)
	sc.Buffer(make([]byte, 64*1024), 4*1024*1024)
	for sc.Scan() {
		rawLine := sc.Bytes()
		var frame map[string]any
		if err := json.Unmarshal(rawLine, &frame); err != nil {
			continue
		}
		if sid, ok := frame["session_id"].(string); ok && sid != "" {
			a.stateMu.Lock()
			if isRealClaudeSessionID(sid) {
				a.driverSessionID = sid
				if a.pendingSessionID == activeSID {
					a.pendingSessionID = ""
				}
				activeSID = sid
			}
			a.stateMu.Unlock()
		}
		typ, _ := frame["type"].(string)
		switch typ {
		case "system":
			// init/status/thinking_tokens: forward as heartbeat only.
			if debugOn && !hasTTFB {
				ttfb = time.Since(turnStart)
				hasTTFB = true
			}
		case "stream_event":
			if debugOn && !hasTTFB {
				ttfb = time.Since(turnStart)
				hasTTFB = true
			}
			event, _ := frame["event"].(map[string]any)
			if event == nil {
				continue
			}
			evType, _ := event["type"].(string)
			switch evType {
			case "content_block_delta":
				if delta, ok := event["delta"].(map[string]any); ok {
					if delta["type"] == "text_delta" {
						if txt, ok := delta["text"].(string); ok && txt != "" {
							sawTextDelta = true
							emitTextChunk(txt)
						}
					} else if delta["type"] == "input_json_delta" {
						// Partial tool input JSON; final tool_call arrives in assistant frame.
					}
				}
			case "content_block_start":
				if cb, ok := event["content_block"].(map[string]any); ok {
					if cb["type"] == "tool_use" {
						id, _ := cb["id"].(string)
						name, _ := cb["name"].(string)
						if id != "" && !seenTools[id] {
							seenTools[id] = true
							emitUpdate(map[string]any{
								"sessionUpdate": "tool_call",
								"toolCallId":    id,
								"title":         name,
								"kind":          toolKindFromName(name),
								"status":        "in_progress",
							})
						}
					}
				}
			}
		case "assistant":
			if debugOn && !hasTTFB {
				ttfb = time.Since(turnStart)
				hasTTFB = true
			}
			msg, _ := frame["message"].(map[string]any)
			if msg != nil && msg["usage"] != nil {
				lastUsage = msg["usage"]
			}
			blocks, _ := msg["content"].([]any)
			var textBuf strings.Builder
			for _, blk := range blocks {
				bm, ok := blk.(map[string]any)
				if !ok {
					continue
				}
				switch bm["type"] {
				case "text":
					if txt, ok := bm["text"].(string); ok {
						textBuf.WriteString(txt)
					}
				case "tool_use":
					id, _ := bm["id"].(string)
					name, _ := bm["name"].(string)
					if id != "" && !seenTools[id] {
						seenTools[id] = true
						emitUpdate(map[string]any{
							"sessionUpdate": "tool_call",
							"toolCallId":    id,
							"title":         name,
							"kind":          toolKindFromName(name),
							"status":        "in_progress",
						})
					}
				}
			}
			if !sawTextDelta && textBuf.Len() > 0 {
				emitTextChunk(textBuf.String())
			}
		case "control_request":
			// Permission prompt from Claude Code host protocol -> ACP session/request_permission.
			reqID, _ := frame["request_id"].(string)
			reqObj, _ := frame["request"].(map[string]any)
			allow, denyMsg := a.handleClaudePermission(turnCtx, reqObj, stdin, activeSID)
			var respPayload map[string]any
			if allow {
				respPayload = map[string]any{
					"behavior":     "allow",
					"updatedInput": map[string]any{},
				}
				if reqObj != nil {
					if input, ok := reqObj["input"].(map[string]any); ok {
						respPayload["updatedInput"] = input
					}
				}
			} else {
				respPayload = map[string]any{"behavior": "deny", "message": denyMsg}
			}
			ctrlResp, _ := json.Marshal(map[string]any{
				"type": "control_response",
				"response": map[string]any{
					"subtype":    "success",
					"request_id": reqID,
					"response":   respPayload,
				},
			})
			_, _ = stdin.Write(append(ctrlResp, '\n'))
		case "result":
			if debugOn && !hasTTFB {
				ttfb = time.Since(turnStart)
				hasTTFB = true
			}
			isError, _ := frame["is_error"].(bool)
			stopReasonStr, _ := frame["stop_reason"].(string)
			resultText, _ := frame["result"].(string)
			classifyText := strings.TrimSpace(resultText + " " + stderrBuf.Summary(2048))
			if isError || strings.EqualFold(stopReasonStr, "error") || strings.HasPrefix(strings.ToLower(strings.TrimSpace(resultText)), "api error") {
				if code, ok := drivererr.Classify(classifyText); ok {
					msg := strings.TrimSpace(resultText)
					if msg == "" {
						msg = "upstream driver limit reached"
					}
					a.writeACPErrorData(acpReqID, "claude", msg, code)
					if debugOn {
						end(slog.String("err_code", code))
					}
					return nil
				}
				if isError {
					msg := strings.TrimSpace(resultText)
					if msg == "" {
						msg = "claude returned an error result"
					}
					return fmt.Errorf("%s", msg)
				}
			}
			resultPayload := map[string]any{
				"sessionId":  activeSID,
				"stopReason": frame["stop_reason"],
				"result":     frame["result"],
			}
			if u, ok := frame["usage"]; ok && u != nil {
				resultPayload["usage"] = u
			} else if lastUsage != nil {
				resultPayload["usage"] = lastUsage
			}
			n, _ := a.writeACPBytes(map[string]any{
				"jsonrpc": "2.0",
				"id":      acpReqID,
				"result":  resultPayload,
			})
			bytesOutTotal += n
			if debugOn {
				end(
					slog.Int("bytes_in", len(b)),
					slog.Int("bytes_out", bytesOutTotal),
					slog.Float64("ttfb_ms", diag.RoundMS(ttfb)),
				)
			}
			return nil
		}
	}
	err = sc.Err()
	if cancelled.Load() {
		// Turn was cancelled by session/cancel; converge with a clean ACP cancelled result.
		_ = stdin.Close()
		_ = waitCmd(2 * time.Second)
		n, _ := a.writeACPBytes(map[string]any{
			"jsonrpc": "2.0",
			"id":      acpReqID,
			"result": map[string]any{
				"sessionId":  activeSID,
				"stopReason": "cancelled",
			},
		})
		bytesOutTotal += n
		if debugOn {
			end(slog.Int("bytes_out", bytesOutTotal), slog.Float64("ttfb_ms", diag.RoundMS(ttfb)))
		}
		return nil
	}
	// No result frame arrived before stdout closed. Close stdin, reap the child to
	// obtain its exit status, and surface a readable ACP error instead of returning
	// nil (which previously left the daemon/UI hanging forever with no response).
	_ = stdin.Close()
	waitErr := waitCmd(2 * time.Second)
	exitCode := -1
	if cmd.ProcessState != nil {
		exitCode = cmd.ProcessState.ExitCode()
	}
	stderrSummary := stderrBuf.Summary(2048)
	stderrBytes := stderrBuf.Len()
	var msg string
	if err != nil {
		msg = fmt.Sprintf("claude stream failed (exit code %d): %v", exitCode, err)
	} else {
		msg = fmt.Sprintf("claude exited without a result frame (exit code %d)", exitCode)
	}
	if waitErr != nil && exitCode < 0 {
		msg += fmt.Sprintf(" [%v]", waitErr)
	}
	if stderrSummary != "" {
		msg += ": " + stderrSummary
	}
	errCode := "ERR_CLAUDE_EOF"
	if err != nil {
		errCode = "ERR_CLAUDE_STREAM"
	}
	if debugOn {
		attrs := []slog.Attr{
			slog.Int("bytes_in", len(b)),
			slog.Int("bytes_out", bytesOutTotal),
			slog.String("err_code", errCode),
			slog.Int("exit_code", exitCode),
			slog.Int("stderr_bytes", stderrBytes),
		}
		if hasTTFB {
			attrs = append(attrs, slog.Float64("ttfb_ms", diag.RoundMS(ttfb)))
		}
		end(attrs...)
	}
	return fmt.Errorf("%s", msg)
}

func toolKindFromName(name string) string {
	switch strings.ToLower(name) {
	case "bash", "shell", "execute":
		return "execute"
	case "read", "glob", "grep":
		return "read"
	case "write", "edit", "multiedit", "notebookedit":
		return "edit"
	default:
		return "tool"
	}
}

// handleClaudePermission translates a Claude `control_request` (can_use_tool) into an upstream
// ACP `session/request_permission` request and waits for the daemon's decision (fail-closed).
func (a *Adapter) handleClaudePermission(ctx context.Context, reqObj map[string]any, _ io.Writer, sessionID string) (allow bool, denyMsg string) {
	toolName := "tool"
	var input map[string]any
	if reqObj != nil {
		if tn, ok := reqObj["tool_name"].(string); ok && tn != "" {
			toolName = tn
		} else if tn, ok := reqObj["toolName"].(string); ok && tn != "" {
			toolName = tn
		}
		if in, ok := reqObj["input"].(map[string]any); ok {
			input = in
		}
	}
	rawInput, _ := json.Marshal(input)
	if len(rawInput) == 0 || string(rawInput) == "null" {
		rawInput = []byte(`{}`)
	}
	permID := fmt.Sprintf("perm_%d", a.permSeq.Add(1))
	key := normalizeID([]byte(`"` + permID + `"`))
	ch := make(chan acpResponse, 1)
	a.permMu.Lock()
	if a.pending == nil {
		a.pending = make(map[string]chan acpResponse)
	}
	a.pending[key] = ch
	a.permMu.Unlock()
	defer func() {
		a.permMu.Lock()
		delete(a.pending, key)
		a.permMu.Unlock()
	}()

	a.stateMu.Lock()
	sid := sessionID
	if sid == "" {
		sid = a.driverSessionID
	}
	a.stateMu.Unlock()

	_ = a.writeACP(map[string]any{
		"jsonrpc": "2.0",
		"id":      permID,
		"method":  "session/request_permission",
		"params": map[string]any{
			"sessionId": sid,
			"toolCall": map[string]any{
				"toolCallId": fmt.Sprintf("claude_%d", a.permSeq.Load()),
				"title":      toolName,
				"kind":       toolKindFromName(toolName),
				"rawInput":   json.RawMessage(rawInput),
			},
			"options": []map[string]any{
				{"optionId": "allow_once", "name": "Allow once", "kind": "allow_once"},
				{"optionId": "reject_once", "name": "Reject", "kind": "reject_once"},
			},
		},
	})

	timer := time.NewTimer(60 * time.Second)
	defer timer.Stop()
	select {
	case resp := <-ch:
		if resp.Error != nil {
			return false, "Approval RPC failed (fail-closed): " + resp.Error.Message
		}
		var out struct {
			Outcome struct {
				Outcome  string `json:"outcome"`
				OptionID string `json:"optionId"`
			} `json:"outcome"`
		}
		if err := json.Unmarshal(resp.Result, &out); err != nil {
			return false, "Invalid approval response (fail-closed)"
		}
		if out.Outcome.Outcome == "selected" && strings.HasPrefix(out.Outcome.OptionID, "allow") {
			return true, ""
		}
		return false, "Denied by OneAgent approval policy"
	case <-ctx.Done():
		return false, "Turn cancelled; permission denied (fail-closed)"
	case <-timer.C:
		return false, "Approval timed out (fail-closed)"
	}
}

func (a *Adapter) cancelActiveTurn() {
	a.procMu.Lock()
	stdin := a.procStdin
	cmd := a.cmd
	cancel := a.turnCancel
	cancelled := a.turnCancelled
	a.procMu.Unlock()
	if cancelled != nil {
		cancelled.Store(true)
	}
	if cancel != nil {
		cancel()
	}
	if stdin != nil {
		interrupt := `{"type":"control_request","request_id":"req_cancel","request":{"subtype":"interrupt"}}` + "\n"
		_, _ = io.WriteString(stdin, interrupt)
	}
	// Spike-verified fallback: if interrupt does not converge within 3s, terminate cleanly;
	// next turn automatically resumes via --resume <driverSessionID>.
	if cmd != nil && cmd.Process != nil {
		go func(p *exec.Cmd) {
			time.Sleep(3 * time.Second)
			_ = p.Process.Kill()
		}(cmd)
	}
}

// isRealClaudeSessionID reports whether id is a resumable Claude session id rather than
// the placeholder minted by session/new before Claude's system frame arrives.
func isRealClaudeSessionID(id string) bool {
	return id != "" && !strings.HasPrefix(id, "claude-pending-")
}

func normalizeID(raw json.RawMessage) string {
	s := strings.TrimSpace(string(raw))
	s = strings.Trim(s, `"`)
	return s
}

func (a *Adapter) writeACPError(reqID json.RawMessage, driverID, message string) {
	code := ""
	if classified, ok := drivererr.Classify(message); ok {
		code = classified
	}
	a.writeACPErrorData(reqID, driverID, message, code)
}

func (a *Adapter) writeACPErrorData(reqID json.RawMessage, driverID, message, code string) {
	errObj := map[string]any{"code": -32000, "message": message}
	if code != "" {
		errObj["data"] = map[string]any{
			"error_code":                code,
			"suggested_handoff_drivers": drivererr.SuggestedHandoffDrivers(driverID),
		}
	}
	_ = a.writeACP(map[string]any{
		"jsonrpc": "2.0",
		"id":      reqID,
		"error":   errObj,
	})
}

func (a *Adapter) writeACP(v any) error {
	_, err := a.writeACPBytes(v)
	return err
}

func (a *Adapter) writeACPBytes(v any) (int, error) {
	b, err := json.Marshal(v)
	if err != nil {
		return 0, err
	}
	b = append(b, '\n')
	a.outMu.Lock()
	defer a.outMu.Unlock()
	_, err = a.Out.Write(b)
	return len(b), err
}
