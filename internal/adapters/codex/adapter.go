package codex

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"os"
	"os/exec"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"oneagent/internal/adapters/tailbuf"
	"oneagent/internal/diag"
	"oneagent/internal/drivererr"
	"oneagent/internal/orchestrator"
)

// Adapter bridges OneAgent's frozen ACP v1 stdio protocol to Codex CLI's
// `codex app-server` JSON-RPC 2.0 JSONL protocol. The local spike did not find
// `codex` installed, so the protocol mapping is covered by deterministic fake
// fixtures and handles both the legacy `codex/event` notifications and the
// newer `item/*` / `turn/*` notification shapes plus approval server requests.
type Adapter struct {
	CodexPath string
	In        io.Reader
	Out       io.Writer

	outMu           sync.Mutex
	stateMu         sync.Mutex
	cwd             string
	session         string
	model           string
	reasoningEffort string
	permissionMode  string

	procMu     sync.Mutex
	active     *codexSession
	turnCancel context.CancelFunc

	permMu  sync.Mutex
	permSeq atomic.Uint64
	pending map[string]chan acpResponse

	turns sync.WaitGroup
}

type acpResponse struct {
	Result json.RawMessage `json:"result"`
	Error  *struct {
		Code    int    `json:"code"`
		Message string `json:"message"`
	} `json:"error"`
}

type codexRPCError struct {
	Code    int    `json:"code"`
	Message string `json:"message"`
}

type codexResp struct {
	Result json.RawMessage
	Error  *codexRPCError
}

type turnOutcome struct {
	stopReason string
	result     any
	errMsg     string
}

// BuildArgs returns the arguments used to spawn the Codex app-server.
func BuildArgs() []string {
	return []string{"app-server"}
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
	runCtx, cancelRun := context.WithCancel(ctx)
	defer func() {
		cancelRun()
		a.turns.Wait()
	}()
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
		// Response from daemon to an outbound ACP permission request.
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
			end := diag.StartSpan(ctx, "adapter.codex", "initialize")
			n, _ := a.writeACPBytes(map[string]any{
				"jsonrpc": "2.0",
				"id":      req.ID,
				"result": map[string]any{
					"protocolVersion": 1,
					"agentCapabilities": map[string]any{
						"loadSession":        true,
						"promptCapabilities": map[string]any{"image": false, "embeddedContext": false},
					},
				},
			})
			end(slog.Int("bytes_in", len(line)), slog.Int("bytes_out", n))
		case "session/new":
			end := diag.StartSpan(ctx, "adapter.codex", "session/new")
			var p struct {
				Cwd string `json:"cwd"`
			}
			_ = json.Unmarshal(req.Params, &p)
			a.stateMu.Lock()
			if p.Cwd != "" {
				a.cwd = p.Cwd
			}
			sid := a.session
			if sid == "" {
				// Mint a non-resumable placeholder so ACP updates/cancel always carry a sessionId.
				sid = fmt.Sprintf("codex-pending-%d", time.Now().UnixNano())
				a.session = sid
			}
			a.stateMu.Unlock()
			n, _ := a.writeACPBytes(map[string]any{
				"jsonrpc": "2.0",
				"id":      req.ID,
				"result":  map[string]any{"sessionId": sid},
			})
			end(slog.Int("bytes_in", len(line)), slog.Int("bytes_out", n))
		case "session/load":
			end := diag.StartSpan(ctx, "adapter.codex", "session/load")
			var p struct {
				SessionID string `json:"sessionId"`
				Cwd       string `json:"cwd"`
			}
			_ = json.Unmarshal(req.Params, &p)
			if p.SessionID != "" && isPendingCodexSessionID(p.SessionID) {
				n, _ := a.writeACPBytes(map[string]any{
					"jsonrpc": "2.0",
					"id":      req.ID,
					"error":   map[string]any{"code": -32000, "message": "placeholder session is not resumable"},
				})
				end(slog.Int("bytes_out", n), slog.String("err_code", "ERR_CODEX_SESSION"))
				continue
			}
			a.stateMu.Lock()
			if p.SessionID != "" {
				a.session = p.SessionID
			}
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
				Prompt []struct {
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
			a.turns.Add(1)
			go func() {
				defer a.turns.Done()
				if err := a.runTurn(runCtx, reqID, text); err != nil {
					a.writeACPError(reqID, "codex", err.Error())
				}
			}()
		case "session/set_config_option":
			end := diag.StartSpan(ctx, "adapter.codex", "session/set_config_option")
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
			a.cancelActive()
		}
	}
	return sc.Err()
}

func (a *Adapter) resolveCodexPath() string {
	if a.CodexPath != "" {
		return a.CodexPath
	}
	if p, err := orchestrator.DefaultEnvResolver().LookPath("codex"); err == nil {
		return p
	}
	return "codex"
}

func (a *Adapter) runTurn(parentCtx context.Context, acpReqID json.RawMessage, promptText string) error {
	debugOn := diag.Enabled()
	end := diag.StartSpan(parentCtx, "adapter.codex", "session/prompt")
	var start time.Time
	if debugOn {
		start = time.Now()
	}

	turnCtx, cancel := context.WithCancel(parentCtx)
	defer cancel()

	a.stateMu.Lock()
	sessionID := a.session
	cwd := a.cwd
	cfgModel := a.model
	cfgEffort := a.reasoningEffort
	cfgMode := a.permissionMode
	a.stateMu.Unlock()
	approvalPolicy, sandboxMode := codexPolicyForMode(cfgMode)

	stderrBuf := tailbuf.New(8 * 1024)
	cmd := exec.Command(a.resolveCodexPath(), BuildArgs()...)
	configureProcessGroup(cmd)
	if cwd != "" {
		cmd.Dir = cwd
	}
	resolver := orchestrator.DefaultEnvResolver()
	cmd.Env = resolver.EnvWithPATH(os.Environ(), nil)
	cmd.Stderr = stderrBuf
	stdin, err := cmd.StdinPipe()
	if err != nil {
		end(slog.String("err_code", "ERR_CODEX_PIPE"))
		return err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		end(slog.String("err_code", "ERR_CODEX_PIPE"))
		return err
	}
	if err := cmd.Start(); err != nil {
		end(slog.String("err_code", "ERR_CODEX_START"))
		return fmt.Errorf("start codex app-server: %w", err)
	}
	waitDone := make(chan struct{})
	go func() {
		defer close(waitDone)
		_ = cmd.Wait()
	}()
	stopWatch := make(chan struct{})
	go func() {
		select {
		case <-turnCtx.Done():
			_ = stdin.Close()
			killProcessTree(cmd)
		case <-stopWatch:
		}
	}()

	sess := &codexSession{
		a:              a,
		stdin:          stdin,
		pending:        make(map[string]chan codexResp),
		done:           make(chan struct{}),
		turnCtx:        turnCtx,
		conversationID: sessionID,
		stderr:         stderrBuf,
		cmd:            cmd,
		waitDone:       waitDone,
	}
	a.procMu.Lock()
	a.active = sess
	a.turnCancel = cancel
	a.procMu.Unlock()
	defer func() {
		close(stopWatch)
		a.procMu.Lock()
		if a.active == sess {
			a.active = nil
		}
		a.turnCancel = nil
		a.procMu.Unlock()
		_ = stdin.Close()
		killProcessTree(cmd)
		<-waitDone
	}()

	go sess.readLoop(stdout)

	// 1. initialize app-server
	initCtx, initCancel := context.WithTimeout(turnCtx, 15*time.Second)
	_, err = sess.call(initCtx, "initialize", map[string]any{
		"clientInfo": map[string]any{
			"name":    "oneagent",
			"title":   "OneAgent",
			"version": "0.1.0",
		},
	})
	initCancel()
	if err != nil {
		end(slog.String("err_code", "ERR_CODEX_INIT"))
		return fmt.Errorf("codex initialize: %w", err)
	}

	// 2. newConversation or resumeConversation
	convID := sessionID
	resumed := false
	if sessionID != "" && !isPendingCodexSessionID(sessionID) {
		resumeCtx, resumeCancel := context.WithTimeout(turnCtx, 15*time.Second)
		res, rerr := sess.call(resumeCtx, "resumeConversation", map[string]any{
			"conversationId": sessionID,
			"cwd":            cwd,
			"approvalPolicy": approvalPolicy,
			"sandbox":        sandboxMode,
			"model":          cfgModel,
			"effort":         cfgEffort,
		})
		resumeCancel()
		if rerr == nil {
			resumed = true
			if id := extractConversationID(res); id != "" {
				convID = id
			}
		}
	}
	if !resumed {
		newCtx, newCancel := context.WithTimeout(turnCtx, 15*time.Second)
		res, nerr := sess.call(newCtx, "newConversation", map[string]any{
			"cwd":            cwd,
			"approvalPolicy": approvalPolicy,
			"sandbox":        sandboxMode,
			"model":          cfgModel,
			"effort":         cfgEffort,
		})
		newCancel()
		if nerr != nil {
			end(slog.String("err_code", "ERR_CODEX_SESSION"))
			return fmt.Errorf("codex newConversation: %w", nerr)
		}
		convID = extractConversationID(res)
	}
	sess.setConversationID(convID)
	if convID != "" {
		a.stateMu.Lock()
		a.session = convID
		a.stateMu.Unlock()
	}

	// 3. send user turn
	sendErr := make(chan error, 1)
	go func() {
		sendCtx, sendCancel := context.WithCancel(turnCtx)
		defer sendCancel()
		// If the turn finishes/cancels, unblock a long-polling sendUserTurn.
		go func() {
			select {
			case <-sess.done:
				sendCancel()
			case <-sendCtx.Done():
			}
		}()
		_, serr := sess.call(sendCtx, "sendUserTurn", map[string]any{
			"conversationId": convID,
			"items":          []map[string]any{{"type": "text", "text": promptText}},
			"cwd":            cwd,
			"approvalPolicy": approvalPolicy,
			"sandbox":        sandboxMode,
			"model":          cfgModel,
			"effort":         cfgEffort,
			"summary":        "auto",
		})
		if serr != nil && turnCtx.Err() == nil && !sess.isDone() {
			sendErr <- serr
		}
	}()

	var outcome turnOutcome
	select {
	case <-sess.done:
		outcome = sess.waitOutcome()
	case serr := <-sendErr:
		end(slog.String("err_code", "ERR_CODEX_PROMPT"))
		return fmt.Errorf("codex sendUserTurn: %w", serr)
	case <-turnCtx.Done():
		outcome = turnOutcome{stopReason: "cancelled"}
	}

	bytesOut := 0
	if outcome.errMsg != "" {
		errObj := map[string]any{"code": -32000, "message": outcome.errMsg}
		if code, ok := drivererr.Classify(outcome.errMsg); ok {
			errObj["data"] = map[string]any{
				"error_code":                code,
				"suggested_handoff_drivers": drivererr.SuggestedHandoffDrivers("codex"),
			}
		}
		n, _ := a.writeACPBytes(map[string]any{
			"jsonrpc": "2.0",
			"id":      acpReqID,
			"error":   errObj,
		})
		bytesOut = n
		if debugOn {
			end(slog.Int("bytes_in", len(promptText)), slog.Int("bytes_out", bytesOut), slog.String("err_code", "ERR_CODEX_TURN"))
		}
		return nil
	}
	result := map[string]any{
		"sessionId":  convID,
		"stopReason": outcome.stopReason,
	}
	if outcome.result != nil {
		result["result"] = outcome.result
	}
	if usage := sess.getUsage(); usage != nil {
		result["usage"] = usage
	}
	n, _ := a.writeACPBytes(map[string]any{
		"jsonrpc": "2.0",
		"id":      acpReqID,
		"result":  result,
	})
	bytesOut = n
	if debugOn {
		end(
			slog.Int("bytes_in", len(promptText)),
			slog.Int("bytes_out", bytesOut),
			slog.Float64("dur_ms", diag.RoundMS(time.Since(start))),
		)
	}
	return nil
}

func extractConversationID(res map[string]any) string {
	if res == nil {
		return ""
	}
	for _, k := range []string{"conversationId", "conversation_id", "threadId", "thread_id", "id"} {
		if v, ok := res[k].(string); ok && v != "" {
			return v
		}
	}
	if conv, ok := res["conversation"].(map[string]any); ok {
		if v, ok := conv["id"].(string); ok && v != "" {
			return v
		}
	}
	if thread, ok := res["thread"].(map[string]any); ok {
		if v, ok := thread["id"].(string); ok && v != "" {
			return v
		}
	}
	return ""
}

// ---- Per-turn codex app-server session ----

type codexSession struct {
	a       *Adapter
	stdin   io.WriteCloser
	writeMu sync.Mutex
	mu      sync.Mutex
	nextID  uint64
	pending map[string]chan codexResp
	turnCtx context.Context

	stderr   *tailbuf.Buffer
	cmd      *exec.Cmd
	waitDone chan struct{}

	convMu          sync.Mutex
	conversationID  string
	usageMu         sync.Mutex
	usage           map[string]any
	sawTextDelta    atomic.Bool
	sawThoughtDelta atomic.Bool
	cancelled       atomic.Bool
	doneOnce        sync.Once
	done            chan struct{}
	outcomeMu       sync.Mutex
	outcome         turnOutcome
}

func (s *codexSession) setConversationID(id string) {
	s.convMu.Lock()
	s.conversationID = id
	s.convMu.Unlock()
}

func (s *codexSession) conversation() string {
	s.convMu.Lock()
	defer s.convMu.Unlock()
	return s.conversationID
}

func (s *codexSession) isDone() bool {
	select {
	case <-s.done:
		return true
	default:
		return false
	}
}

func (s *codexSession) waitOutcome() turnOutcome {
	<-s.done
	s.outcomeMu.Lock()
	defer s.outcomeMu.Unlock()
	return s.outcome
}

func (s *codexSession) finish(o turnOutcome) {
	s.doneOnce.Do(func() {
		s.outcomeMu.Lock()
		s.outcome = o
		s.outcomeMu.Unlock()
		close(s.done)
	})
}

func (s *codexSession) setUsage(u map[string]any) {
	if len(u) == 0 {
		return
	}
	s.usageMu.Lock()
	s.usage = u
	s.usageMu.Unlock()
}

func (s *codexSession) getUsage() map[string]any {
	s.usageMu.Lock()
	defer s.usageMu.Unlock()
	return s.usage
}

// codexPolicyForMode maps OneAgent permission modes to Codex approval/sandbox params.
func codexPolicyForMode(mode string) (approvalPolicy, sandboxMode string) {
	switch strings.TrimSpace(mode) {
	case "suggest":
		return "untrusted", "read-only"
	case "full-auto":
		return "never", "danger-full-access"
	case "auto-edit":
		return "on-request", "workspace-write"
	default:
		return "on-request", "workspace-write"
	}
}

func isPendingCodexSessionID(id string) bool {
	return strings.HasPrefix(id, "codex-pending-")
}

func (s *codexSession) write(v any) error {
	b, err := json.Marshal(v)
	if err != nil {
		return err
	}
	b = append(b, '\n')
	s.writeMu.Lock()
	defer s.writeMu.Unlock()
	_, err = s.stdin.Write(b)
	return err
}

func (s *codexSession) writeResult(id json.RawMessage, result any, rpcErr *codexRPCError) {
	msg := map[string]any{"jsonrpc": "2.0", "id": id}
	if rpcErr != nil {
		msg["error"] = map[string]any{"code": rpcErr.Code, "message": rpcErr.Message}
	} else {
		msg["result"] = result
	}
	_ = s.write(msg)
}

func (s *codexSession) call(ctx context.Context, method string, params any) (map[string]any, error) {
	s.mu.Lock()
	s.nextID++
	id := s.nextID
	key := strconv.FormatUint(id, 10)
	ch := make(chan codexResp, 1)
	s.pending[key] = ch
	s.mu.Unlock()

	cleanup := func() {
		s.mu.Lock()
		delete(s.pending, key)
		s.mu.Unlock()
	}
	if err := s.write(map[string]any{
		"jsonrpc": "2.0",
		"id":      id,
		"method":  method,
		"params":  params,
	}); err != nil {
		cleanup()
		return nil, err
	}
	select {
	case resp := <-ch:
		if resp.Error != nil {
			return nil, fmt.Errorf("%s (%d)", resp.Error.Message, resp.Error.Code)
		}
		var out map[string]any
		if len(resp.Result) > 0 {
			_ = json.Unmarshal(resp.Result, &out)
		}
		return out, nil
	case <-s.done:
		cleanup()
		s.outcomeMu.Lock()
		out := s.outcome
		s.outcomeMu.Unlock()
		if out.errMsg != "" {
			return nil, errors.New(out.errMsg)
		}
		return nil, errors.New("codex app-server closed before response")
	case <-ctx.Done():
		cleanup()
		return nil, ctx.Err()
	}
}

func (s *codexSession) readLoop(stdout io.Reader) {
	sc := bufio.NewScanner(stdout)
	sc.Buffer(make([]byte, 64*1024), 4*1024*1024)
	for sc.Scan() {
		line := sc.Bytes()
		if len(line) == 0 {
			continue
		}
		var frame map[string]any
		if err := json.Unmarshal(line, &frame); err != nil {
			continue
		}
		method, _ := frame["method"].(string)
		rawID, hasID := frame["id"]
		if method == "" && hasID {
			key := idKey(rawID)
			s.mu.Lock()
			ch, ok := s.pending[key]
			if ok {
				delete(s.pending, key)
			}
			s.mu.Unlock()
			if ok {
				var resp codexResp
				if r, ok := frame["result"]; ok {
					rb, _ := json.Marshal(r)
					resp.Result = rb
				}
				if e, ok := frame["error"].(map[string]any); ok {
					errObj := &codexRPCError{}
					if c, ok := e["code"].(float64); ok {
						errObj.Code = int(c)
					}
					if m, ok := e["message"].(string); ok {
						errObj.Message = m
					}
					resp.Error = errObj
				}
				select {
				case ch <- resp:
				default:
				}
			}
			continue
		}
		if method == "" {
			continue
		}
		params, _ := frame["params"].(map[string]any)
		if params == nil {
			params = map[string]any{}
		}
		if hasID && rawID != nil {
			idBytes, _ := json.Marshal(rawID)
			go s.handleServerRequest(idBytes, method, params)
			continue
		}
		s.handleNotification(method, params)
	}
	// Process ended. If it was a deliberate cancel, converge cleanly.
	if s.cancelled.Load() {
		s.finish(turnOutcome{stopReason: "cancelled"})
		return
	}
	if !s.isDone() {
		s.finish(turnOutcome{errMsg: s.unexpectedExitMessage(sc.Err())})
	}
}

// unexpectedExitMessage builds a readable error containing the child exit code and
// stderr tail summary whenever codex app-server closes before a turn result.
func (s *codexSession) unexpectedExitMessage(scanErr error) string {
	if s.waitDone != nil {
		select {
		case <-s.waitDone:
		case <-time.After(300 * time.Millisecond):
		}
	}
	exitCode := -1
	if s.cmd != nil && s.cmd.ProcessState != nil {
		exitCode = s.cmd.ProcessState.ExitCode()
	}
	msg := fmt.Sprintf("codex app-server closed unexpectedly (exit code %d)", exitCode)
	if scanErr != nil {
		msg += ": " + scanErr.Error()
	}
	if s.stderr != nil {
		if summary := s.stderr.Summary(2048); summary != "" {
			msg += ": " + summary
		}
	}
	return msg
}

func (s *codexSession) handleNotification(method string, params map[string]any) {
	switch method {
	case "codex/event":
		msg, _ := params["msg"].(map[string]any)
		if msg == nil {
			return
		}
		typ, _ := msg["type"].(string)
		switch typ {
		case "agent_message_delta":
			if d, ok := msg["delta"].(string); ok && d != "" {
				s.sawTextDelta.Store(true)
				s.a.emitTextChunk(s.conversation(), d)
			}
		case "agent_message":
			if !s.sawTextDelta.Load() {
				if m, ok := msg["message"].(string); ok && m != "" {
					s.a.emitTextChunk(s.conversation(), m)
				}
			}
		case "agent_reasoning_delta", "agent_reasoning":
			text := firstNonEmptyString(strField(msg, "delta"), strField(msg, "text"))
			if text != "" {
				s.a.emitThoughtChunk(s.conversation(), text)
			}
		case "exec_command_begin":
			callID := firstNonEmptyString(strField(msg, "call_id"), strField(msg, "callId"), strField(msg, "id"), "exec_call")
			cmdStr := commandString(msg["command"])
			rawInput := map[string]any{}
			if cmdStr != "" {
				rawInput["command"] = cmdStr
			}
			s.a.emitUpdate(s.conversation(), map[string]any{
				"sessionUpdate": "tool_call",
				"toolCallId":    callID,
				"title":         "exec_command",
				"kind":          "execute",
				"status":        "in_progress",
				"rawInput":      rawInput,
			})
		case "exec_command_end":
			callID := firstNonEmptyString(strField(msg, "call_id"), strField(msg, "callId"), strField(msg, "id"), "exec_call")
			status := "completed"
			if code, ok := msg["exit_code"].(float64); ok && code != 0 {
				status = "failed"
			}
			s.a.emitUpdate(s.conversation(), map[string]any{
				"sessionUpdate": "tool_call_update",
				"toolCallId":    callID,
				"status":        status,
			})
		case "apply_patch_begin":
			callID := firstNonEmptyString(strField(msg, "call_id"), strField(msg, "callId"), strField(msg, "id"), "patch_call")
			s.a.emitUpdate(s.conversation(), map[string]any{
				"sessionUpdate": "tool_call",
				"toolCallId":    callID,
				"title":         "apply_patch",
				"kind":          "edit",
				"status":        "in_progress",
			})
		case "apply_patch_end":
			callID := firstNonEmptyString(strField(msg, "call_id"), strField(msg, "callId"), strField(msg, "id"), "patch_call")
			s.a.emitUpdate(s.conversation(), map[string]any{
				"sessionUpdate": "tool_call_update",
				"toolCallId":    callID,
				"status":        "completed",
			})
		case "token_count":
			if u := extractCodexUsage(firstNonNil(msg["info"], msg["usage"], params["usage"])); len(u) > 0 {
				s.setUsage(u)
			}
		case "task_complete":
			if u := extractCodexUsage(firstNonNil(msg["usage"], params["usage"])); len(u) > 0 {
				s.setUsage(u)
			}
			s.finish(turnOutcome{
				stopReason: "end_turn",
				result:     msg["last_agent_message"],
			})
		case "turn_aborted":
			s.finish(turnOutcome{stopReason: "cancelled"})
		case "error":
			text := firstNonEmptyString(strField(msg, "message"), strField(params, "message"), "codex app-server error")
			s.finish(turnOutcome{errMsg: text})
		}
	case "item/agentMessage/delta":
		if d, ok := params["delta"].(string); ok && d != "" {
			s.sawTextDelta.Store(true)
			s.a.emitTextChunk(s.conversation(), d)
		}
	case "item/reasoning/delta", "item/reasoning/textDelta":
		if d, ok := params["delta"].(string); ok && d != "" {
			s.sawThoughtDelta.Store(true)
			s.a.emitThoughtChunk(s.conversation(), d)
		}
	case "item/started":
		item, _ := params["item"].(map[string]any)
		if item == nil {
			return
		}
		itemType, _ := item["type"].(string)
		callID := firstNonEmptyString(strField(item, "id"), strField(params, "itemId"), "item_call")
		switch itemType {
		case "commandExecution":
			rawInput := map[string]any{}
			if cmdStr := commandString(item["command"]); cmdStr != "" {
				rawInput["command"] = cmdStr
			}
			s.a.emitUpdate(s.conversation(), map[string]any{
				"sessionUpdate": "tool_call",
				"toolCallId":    callID,
				"title":         "exec_command",
				"kind":          "execute",
				"status":        "in_progress",
				"rawInput":      rawInput,
			})
		case "fileChange", "patch":
			s.a.emitUpdate(s.conversation(), map[string]any{
				"sessionUpdate": "tool_call",
				"toolCallId":    callID,
				"title":         "apply_patch",
				"kind":          "edit",
				"status":        "in_progress",
			})
		}
	case "item/completed":
		item, _ := params["item"].(map[string]any)
		if item == nil {
			return
		}
		itemType, _ := item["type"].(string)
		if itemType == "" {
			return
		}
		if itemType == "agentMessage" {
			if !s.sawTextDelta.Load() {
				if text := extractItemText(item); text != "" {
					s.sawTextDelta.Store(true)
					s.a.emitTextChunk(s.conversation(), text)
				}
			}
			return
		}
		if itemType == "reasoning" {
			if !s.sawThoughtDelta.Load() {
				if text := extractItemText(item); text != "" {
					s.sawThoughtDelta.Store(true)
					s.a.emitThoughtChunk(s.conversation(), text)
				}
			}
			return
		}
		callID := firstNonEmptyString(strField(item, "id"), strField(params, "itemId"), "item_call")
		status := strField(item, "status")
		if status == "" || status == "completed" {
			status = "completed"
		} else if status != "in_progress" {
			status = "failed"
		}
		s.a.emitUpdate(s.conversation(), map[string]any{
			"sessionUpdate": "tool_call_update",
			"toolCallId":    callID,
			"status":        status,
		})
	case "turn/completed":
		turn, _ := params["turn"].(map[string]any)
		if u := extractCodexUsage(firstNonNil(params["usage"], turn["usage"], turn["tokenUsage"], params["tokenUsage"])); len(u) > 0 {
			s.setUsage(u)
		}
		status := "completed"
		if turn != nil {
			if st := strField(turn, "status"); st != "" {
				status = st
			}
		}
		switch status {
		case "completed":
			s.finish(turnOutcome{stopReason: "end_turn"})
		case "interrupted", "cancelled":
			s.finish(turnOutcome{stopReason: "cancelled"})
		case "failed":
			errMsg := "codex turn failed"
			if turn != nil {
				errMsg = firstNonEmptyString(errorMessage(turn["error"]), errorMessage(params["error"]), errMsg)
			}
			s.finish(turnOutcome{errMsg: errMsg})
		default:
			s.finish(turnOutcome{stopReason: "end_turn"})
		}
	case "turn/failed":
		errMsg := firstNonEmptyString(errorMessage(params["error"]), errorMessage(params["turn"]), "codex turn failed")
		s.finish(turnOutcome{errMsg: errMsg})
	}
}

func firstNonNil(vals ...any) any {
	for _, v := range vals {
		if v != nil {
			return v
		}
	}
	return nil
}

// extractCodexUsage normalizes Codex token usage shapes into the Claude-style usage keys.
func extractCodexUsage(v any) map[string]any {
	m, ok := v.(map[string]any)
	if !ok {
		return nil
	}
	// Unwrap nested usage containers such as info.total_token_usage or last_token_usage.
	for _, k := range []string{"usage", "total_token_usage", "last_token_usage", "totalTokenUsage", "lastTokenUsage"} {
		if inner, ok := m[k].(map[string]any); ok {
			if u := extractCodexUsage(inner); len(u) > 0 {
				return u
			}
		}
	}
	num := func(keys ...string) int {
		for _, k := range keys {
			switch n := m[k].(type) {
			case float64:
				if n > 0 {
					return int(n)
				}
			case int:
				if n > 0 {
					return n
				}
			}
		}
		return 0
	}
	input := num("input_tokens", "inputTokens", "prompt_tokens", "promptTokens")
	output := num("output_tokens", "outputTokens", "completion_tokens", "completionTokens")
	cacheRead := num("cache_read_input_tokens", "cacheReadInputTokens", "cached_input_tokens", "cachedInputTokens", "cache_read_tokens")
	cacheCreate := num("cache_creation_input_tokens", "cacheCreationInputTokens")
	if input == 0 && output == 0 && cacheRead == 0 && cacheCreate == 0 {
		return nil
	}
	return map[string]any{
		"input_tokens":                input,
		"output_tokens":               output,
		"cache_read_input_tokens":     cacheRead,
		"cache_creation_input_tokens": cacheCreate,
	}
}

func extractItemText(item map[string]any) string {
	if t := strField(item, "text"); t != "" {
		return t
	}
	switch c := item["content"].(type) {
	case string:
		return c
	case []any:
		var b strings.Builder
		for _, el := range c {
			m, ok := el.(map[string]any)
			if !ok {
				continue
			}
			if t := strField(m, "text"); t != "" {
				b.WriteString(t)
			}
		}
		return b.String()
	}
	return ""
}

func errorMessage(v any) string {
	switch e := v.(type) {
	case nil:
		return ""
	case string:
		return strings.TrimSpace(e)
	case map[string]any:
		if m := strField(e, "message"); m != "" {
			return m
		}
		if inner := e["error"]; inner != nil {
			return errorMessage(inner)
		}
	}
	return ""
}

func (s *codexSession) handleServerRequest(id json.RawMessage, method string, params map[string]any) {
	lower := strings.ToLower(method)
	if !strings.Contains(lower, "approval") {
		s.writeResult(id, nil, &codexRPCError{Code: -32601, Message: "unsupported codex server request: " + method})
		return
	}
	toolName := "exec_command"
	kind := "execute"
	rawInput := map[string]any{}
	isPatch := strings.Contains(lower, "patch") || strings.Contains(lower, "filechange")
	if isPatch {
		toolName = "apply_patch"
		kind = "edit"
		if p := params["path"]; p != nil {
			rawInput["path"] = p
		}
		if fc := params["fileChanges"]; fc != nil {
			rawInput["fileChanges"] = fc
		}
	} else {
		cmdStr := commandString(params["command"])
		if cmdStr == "" {
			cmdStr = commandString(params["cmd"])
		}
		rawInput["command"] = cmdStr
		if cwd := strField(params, "cwd"); cwd != "" {
			rawInput["cwd"] = cwd
		}
	}
	if reason := strField(params, "reason"); reason != "" {
		rawInput["reason"] = reason
	}
	callID := firstNonEmptyString(strField(params, "callId"), strField(params, "itemId"), strField(params, "call_id"), "codex_call")
	allow, _ := s.a.requestPermission(s.turnCtx, toolName, kind, callID, rawInput)

	// Newer protocol variant: item/commandExecution/requestApproval -> accept/decline.
	if strings.HasSuffix(method, "/requestApproval") {
		decision := "decline"
		if allow {
			decision = "accept"
		}
		s.writeResult(id, map[string]any{"decision": decision}, nil)
		return
	}
	decision := "denied"
	if allow {
		decision = "approved"
	}
	s.writeResult(id, map[string]any{"decision": decision}, nil)
}

// requestPermission translates a Codex approval server request into an upstream
// ACP `session/request_permission` request and waits for the daemon decision (fail-closed).
func (a *Adapter) requestPermission(ctx context.Context, toolName, kind, callID string, rawInput map[string]any) (bool, string) {
	if rawInput == nil {
		rawInput = map[string]any{}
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
	sid := a.session
	a.stateMu.Unlock()

	if werr := a.writeACP(map[string]any{
		"jsonrpc": "2.0",
		"id":      permID,
		"method":  "session/request_permission",
		"params": map[string]any{
			"sessionId": sid,
			"toolCall": map[string]any{
				"toolCallId": callID,
				"title":      toolName,
				"kind":       kind,
				"rawInput":   rawInput,
			},
			"options": []map[string]any{
				{"optionId": "allow_once", "name": "Allow once", "kind": "allow_once"},
				{"optionId": "reject_once", "name": "Reject", "kind": "reject_once"},
			},
		},
	}); werr != nil {
		return false, "Failed to request approval (fail-closed)"
	}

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

func (a *Adapter) cancelActive() {
	a.procMu.Lock()
	sess := a.active
	cancel := a.turnCancel
	a.procMu.Unlock()
	if sess != nil {
		sess.cancelled.Store(true)
		convID := sess.conversation()
		go func() {
			ictx, icancel := context.WithTimeout(context.Background(), 1500*time.Millisecond)
			defer icancel()
			if convID != "" {
				_, _ = sess.call(ictx, "interruptConversation", map[string]any{"conversationId": convID})
			}
		}()
	}
	if cancel != nil {
		go func(c context.CancelFunc) {
			time.Sleep(3 * time.Second)
			c()
		}(cancel)
	}
}

func (a *Adapter) emitTextChunk(sessionID, text string) {
	if text == "" {
		return
	}
	a.emitUpdate(sessionID, map[string]any{
		"sessionUpdate": "agent_message_chunk",
		"content":       map[string]any{"type": "text", "text": text},
	})
}

func (a *Adapter) emitThoughtChunk(sessionID, text string) {
	if text == "" {
		return
	}
	a.emitUpdate(sessionID, map[string]any{
		"sessionUpdate": "agent_thought_chunk",
		"content":       map[string]any{"type": "text", "text": text},
	})
}

func (a *Adapter) emitUpdate(sessionID string, update map[string]any) {
	_, _ = a.writeACPBytes(map[string]any{
		"jsonrpc": "2.0",
		"method":  "session/update",
		"params": map[string]any{
			"sessionId": sessionID,
			"update":    update,
		},
	})
}

func (a *Adapter) writeACPError(reqID json.RawMessage, driverID, message string) {
	errObj := map[string]any{"code": -32000, "message": message}
	if code, ok := drivererr.Classify(message); ok {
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
	n, err := a.Out.Write(b)
	return n, err
}

func idKey(v any) string {
	switch t := v.(type) {
	case float64:
		return strconv.FormatInt(int64(t), 10)
	case json.Number:
		return t.String()
	case string:
		return t
	default:
		return fmt.Sprint(t)
	}
}

func normalizeID(raw json.RawMessage) string {
	s := strings.TrimSpace(string(raw))
	s = strings.Trim(s, `"`)
	return s
}

func commandString(v any) string {
	switch t := v.(type) {
	case string:
		return t
	case []any:
		parts := make([]string, 0, len(t))
		for _, item := range t {
			if s, ok := item.(string); ok {
				parts = append(parts, s)
			} else {
				b, _ := json.Marshal(item)
				parts = append(parts, string(b))
			}
		}
		return strings.Join(parts, " ")
	default:
		if v == nil {
			return ""
		}
		b, _ := json.Marshal(v)
		return string(b)
	}
}

func strField(m map[string]any, key string) string {
	if m == nil {
		return ""
	}
	if s, ok := m[key].(string); ok {
		return s
	}
	return ""
}

func firstNonEmptyString(vals ...string) string {
	for _, v := range vals {
		if v != "" {
			return v
		}
	}
	return ""
}
