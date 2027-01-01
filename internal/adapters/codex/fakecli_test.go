package codex_test

import (
	"bufio"
	"encoding/json"
	"os"
	"strings"
	"testing"
)

// TestMain also serves as the entry point for the fake Codex CLI used by the
// adapter tests. When ONEAGENT_FAKE_CODEX_CLI=1 the test binary runs as the
// fake `codex app-server` JSON-RPC process instead of the Go test suite, so the
// fixture works on Windows and Unix alike without a POSIX shebang script or a
// Python runtime. ONEAGENT_FAKE_CODEX_MODE selects the variant:
// "failing-item" for the item/completed + failed turn fixture, otherwise the
// standard approval-bridge fixture. FAKE_CODEX_OUT receives decision log lines.
func TestMain(m *testing.M) {
	if os.Getenv("ONEAGENT_FAKE_CODEX_CLI") == "1" {
		runFakeCodexCLI()
		os.Exit(0)
	}
	os.Exit(m.Run())
}

func runFakeCodexCLI() {
	if os.Getenv("ONEAGENT_FAKE_CODEX_MODE") == "exit-nonzero" {
		_, _ = os.Stderr.WriteString("fatal: simulated codex app-server crash\n")
		os.Exit(9)
	}
	failingItem := os.Getenv("ONEAGENT_FAKE_CODEX_MODE") == "failing-item"
	out := os.Getenv("FAKE_CODEX_OUT")
	reqOut := os.Getenv("FAKE_CODEX_REQ_OUT")
	enc := json.NewEncoder(os.Stdout)
	emit := func(v any) { _ = enc.Encode(v) }
	logLine := func(msg string) {
		if out == "" {
			return
		}
		f, err := os.OpenFile(out, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
		if err != nil {
			return
		}
		_, _ = f.WriteString(msg + "\n")
		_ = f.Close()
	}

	sc := bufio.NewScanner(os.Stdin)
	sc.Buffer(make([]byte, 64*1024), 4*1024*1024)
	for sc.Scan() {
		line := strings.TrimSpace(sc.Text())
		if line == "" {
			continue
		}
		var msg map[string]any
		if err := json.Unmarshal([]byte(line), &msg); err != nil {
			continue
		}
		method, _ := msg["method"].(string)
		mid := msg["id"]
		params, _ := msg["params"].(map[string]any)
		if reqOut != "" && method != "" {
			if b, merr := json.Marshal(map[string]any{"method": method, "params": params}); merr == nil {
				if f, ferr := os.OpenFile(reqOut, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600); ferr == nil {
					_, _ = f.Write(append(b, '\n'))
					_ = f.Close()
				}
			}
		}

		switch method {
		case "initialize":
			userAgent := "codex-fake/0.1"
			if failingItem {
				userAgent = "codex-fake/0.2"
			}
			emit(map[string]any{"jsonrpc": "2.0", "id": mid, "result": map[string]any{"userAgent": userAgent}})
		case "newConversation":
			if failingItem {
				emit(map[string]any{"jsonrpc": "2.0", "id": mid, "result": map[string]any{"conversationId": "conv_fail_1"}})
				continue
			}
			logLine("newConversation")
			emit(map[string]any{"jsonrpc": "2.0", "id": mid, "result": map[string]any{"conversationId": "conv_fake_1", "model": "fake-model"}})
		case "resumeConversation":
			conv, _ := params["conversationId"].(string)
			if failingItem {
				emit(map[string]any{"jsonrpc": "2.0", "id": mid, "result": map[string]any{"conversationId": conv}})
				continue
			}
			if conv == "" {
				conv = "conv_fake_1"
			}
			logLine("resumeConversation:" + conv)
			emit(map[string]any{"jsonrpc": "2.0", "id": mid, "result": map[string]any{"conversationId": conv}})
		case "interruptConversation":
			emit(map[string]any{"jsonrpc": "2.0", "id": mid, "result": map[string]any{}})
		case "sendUserTurn":
			conv, _ := params["conversationId"].(string)
			if failingItem {
				if conv == "" {
					conv = "conv_fail_1"
				}
				emit(map[string]any{"jsonrpc": "2.0", "id": mid, "result": map[string]any{"turnId": "turn_fail"}})
				emit(map[string]any{"jsonrpc": "2.0", "method": "item/completed", "params": map[string]any{"conversationId": conv, "item": map[string]any{"type": "agentMessage", "id": "msg_1", "text": "full answer"}}})
				emit(map[string]any{"jsonrpc": "2.0", "method": "turn/completed", "params": map[string]any{"conversationId": conv, "turn": map[string]any{"status": "failed", "error": map[string]any{"message": "boom failure"}}}})
				continue
			}
			if conv == "" {
				conv = "conv_fake_1"
			}
			emit(map[string]any{"jsonrpc": "2.0", "id": mid, "result": map[string]any{"turnId": "turn_1"}})
			emit(map[string]any{"jsonrpc": "2.0", "method": "codex/event", "params": map[string]any{"conversationId": conv, "msg": map[string]any{"type": "agent_message_delta", "delta": "Hel"}}})
			emit(map[string]any{"jsonrpc": "2.0", "method": "codex/event", "params": map[string]any{"conversationId": conv, "msg": map[string]any{"type": "agent_message_delta", "delta": "lo"}}})
			emit(map[string]any{"jsonrpc": "2.0", "id": 900, "method": "execCommandApproval", "params": map[string]any{"conversationId": conv, "callId": "call_1", "command": []any{"bash", "-lc", "echo hi"}, "cwd": "/tmp", "reason": "run command"}})
			decision := "missing"
			for sc.Scan() {
				l2 := strings.TrimSpace(sc.Text())
				if l2 == "" {
					continue
				}
				var r map[string]any
				if err := json.Unmarshal([]byte(l2), &r); err != nil {
					continue
				}
				if id, ok := r["id"].(float64); ok && id == 900 {
					if res, hasResult := r["result"]; hasResult {
						decision = "unknown"
						if resMap, ok := res.(map[string]any); ok {
							if d, ok := resMap["decision"].(string); ok {
								decision = d
							}
						}
						break
					}
				}
			}
			logLine(decision)
			emit(map[string]any{"jsonrpc": "2.0", "method": "codex/event", "params": map[string]any{"conversationId": conv, "msg": map[string]any{"type": "exec_command_begin", "call_id": "call_1", "command": []any{"bash", "-lc", "echo hi"}}}})
			emit(map[string]any{"jsonrpc": "2.0", "method": "codex/event", "params": map[string]any{"conversationId": conv, "msg": map[string]any{"type": "exec_command_end", "call_id": "call_1", "exit_code": 0}}})
			emit(map[string]any{"jsonrpc": "2.0", "method": "codex/event", "params": map[string]any{"conversationId": conv, "msg": map[string]any{
				"type": "task_complete", "last_agent_message": "done",
				"usage": map[string]any{"input_tokens": 90, "output_tokens": 15, "cache_read_input_tokens": 30},
			}}})
		}
	}
}
