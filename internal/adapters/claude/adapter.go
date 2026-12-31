package claude

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os/exec"
	"sync"
	"time"
)

// Adapter bridges OneAgent's frozen ACP v1 stdio protocol to Claude Code's
// bidirectional stream-json CLI (--strict-mcp-config + --permission-prompts host).
type Adapter struct {
	ClaudePath string
	In         io.Reader
	Out        io.Writer

	outMu           sync.Mutex
	cwd             string
	driverSessionID string

	procMu    sync.Mutex
	cmd       *exec.Cmd
	procStdin io.WriteCloser
}

// Run serves ACP v1 stdio until EOF or context cancellation.
func (a *Adapter) Run(ctx context.Context) error {
	if a.ClaudePath == "" {
		a.ClaudePath = "claude"
	}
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
		}
		if err := json.Unmarshal(line, &req); err != nil {
			continue
		}
		switch req.Method {
		case "initialize":
			_ = a.writeACP(map[string]any{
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
		case "session/new":
			var p struct {
				Cwd string `json:"cwd"`
			}
			_ = json.Unmarshal(req.Params, &p)
			a.cwd = p.Cwd
			// Defer actual claude process spawn until first prompt, or mint placeholder session_id on init.
			_ = a.writeACP(map[string]any{
				"jsonrpc": "2.0",
				"id":      req.ID,
				"result": map[string]any{
					"sessionId": a.driverSessionID,
				},
			})
		case "session/load":
			var p struct {
				SessionID string `json:"sessionId"`
				Cwd       string `json:"cwd"`
			}
			_ = json.Unmarshal(req.Params, &p)
			a.driverSessionID = p.SessionID
			if p.Cwd != "" {
				a.cwd = p.Cwd
			}
			_ = a.writeACP(map[string]any{
				"jsonrpc": "2.0",
				"id":      req.ID,
				"result":  map[string]any{"loaded": true},
			})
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
			if err := a.runTurn(ctx, req.ID, text); err != nil {
				_ = a.writeACP(map[string]any{
					"jsonrpc": "2.0",
					"id":      req.ID,
					"error":   map[string]any{"code": -32000, "message": err.Error()},
				})
			}
		case "session/cancel":
			a.cancelActiveTurn()
		}
	}
	return sc.Err()
}

// BuildArgs constructs the spike-verified Claude Code CLI arguments.
// Always includes --strict-mcp-config to prevent hanging third-party user MCP servers.
func BuildArgs(resumeSessionID string) []string {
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
	return args
}

func (a *Adapter) runTurn(ctx context.Context, acpReqID json.RawMessage, promptText string) error {
	args := BuildArgs(a.driverSessionID)
	cmd := exec.CommandContext(ctx, a.ClaudePath, args...)
	if a.cwd != "" {
		cmd.Dir = a.cwd
	}
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return err
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return err
	}
	if err := cmd.Start(); err != nil {
		return fmt.Errorf("start claude: %w", err)
	}
	a.procMu.Lock()
	a.cmd = cmd
	a.procStdin = stdin
	a.procMu.Unlock()
	defer func() {
		a.procMu.Lock()
		a.cmd = nil
		a.procStdin = nil
		a.procMu.Unlock()
		_ = stdin.Close()
		_ = cmd.Wait()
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
		return err
	}

	sc := bufio.NewScanner(stdout)
	sc.Buffer(make([]byte, 64*1024), 4*1024*1024)
	for sc.Scan() {
		var frame map[string]any
		if err := json.Unmarshal(sc.Bytes(), &frame); err != nil {
			continue
		}
		if sid, ok := frame["session_id"].(string); ok && sid != "" {
			a.driverSessionID = sid
		}
		typ, _ := frame["type"].(string)
		switch typ {
		case "stream_event":
			// Forward heartbeat/partial delta as ACP session/update so daemon refreshes active timer.
			_ = a.writeACP(map[string]any{
				"jsonrpc": "2.0",
				"method":  "session/update",
				"params": map[string]any{
					"sessionId": a.driverSessionID,
					"update":    frame,
				},
			})
		case "assistant":
			_ = a.writeACP(map[string]any{
				"jsonrpc": "2.0",
				"method":  "session/update",
				"params": map[string]any{
					"sessionId": a.driverSessionID,
					"update":    frame,
				},
			})
		case "result":
			_ = a.writeACP(map[string]any{
				"jsonrpc": "2.0",
				"id":      acpReqID,
				"result": map[string]any{
					"sessionId":  a.driverSessionID,
					"stopReason": frame["stop_reason"],
					"result":     frame["result"],
				},
			})
			return nil
		}
	}
	return sc.Err()
}

func (a *Adapter) cancelActiveTurn() {
	a.procMu.Lock()
	stdin := a.procStdin
	cmd := a.cmd
	a.procMu.Unlock()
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

func (a *Adapter) writeACP(v any) error {
	b, err := json.Marshal(v)
	if err != nil {
		return err
	}
	b = append(b, '\n')
	a.outMu.Lock()
	defer a.outMu.Unlock()
	_, err = a.Out.Write(b)
	return err
}
