package claude_test

import (
	"bufio"
	"encoding/json"
	"os"
	"strings"
	"testing"
)

// TestMain also serves as the entry point for the fake Claude CLI used by the
// adapter tests. When ONEAGENT_FAKE_CLAUDE_CLI=1 the test binary runs as the
// fake `claude` stream-json process instead of the Go test suite, so the
// fixture works on Windows and Unix alike without a POSIX shebang script or a
// Python runtime.
func TestMain(m *testing.M) {
	if os.Getenv("ONEAGENT_FAKE_CLAUDE_CLI") == "1" {
		runFakeClaudeCLI()
		os.Exit(0)
	}
	os.Exit(m.Run())
}

func runFakeClaudeCLI() {
	if os.Getenv("ONEAGENT_FAKE_CLAUDE_MODE") == "exit-nonzero" {
		_, _ = os.Stderr.WriteString("fatal: simulated claude crash: invalid api key format\n")
		os.Exit(7)
	}
	out := os.Getenv("FAKE_CLAUDE_OUT")
	if argsOut := os.Getenv("FAKE_CLAUDE_ARGS_OUT"); argsOut != "" {
		f, err := os.OpenFile(argsOut, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
		if err == nil {
			_, _ = f.WriteString(strings.Join(os.Args[1:], " ") + "\n")
			_ = f.Close()
		}
	}
	enc := json.NewEncoder(os.Stdout)
	emit := func(v any) { _ = enc.Encode(v) }

	emit(map[string]any{"type": "system", "subtype": "init", "session_id": "claude-fake-sess-1"})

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
		if msg["type"] != "user" {
			continue
		}
		emit(map[string]any{"type": "stream_event", "event": map[string]any{"type": "content_block_delta", "delta": map[string]any{"type": "text_delta", "text": "Hel"}}})
		emit(map[string]any{"type": "stream_event", "event": map[string]any{"type": "content_block_delta", "delta": map[string]any{"type": "text_delta", "text": "lo"}}})
		emit(map[string]any{"type": "stream_event", "event": map[string]any{"type": "content_block_start", "content_block": map[string]any{"type": "tool_use", "id": "toolu_1", "name": "Bash"}}})
		emit(map[string]any{"type": "control_request", "request_id": "req_1", "request": map[string]any{"subtype": "can_use_tool", "tool_name": "Bash", "input": map[string]any{"command": "echo hi"}}})
		allow := false
		for sc.Scan() {
			l2 := strings.TrimSpace(sc.Text())
			if l2 == "" {
				continue
			}
			var r map[string]any
			if err := json.Unmarshal([]byte(l2), &r); err != nil {
				continue
			}
			if r["type"] == "control_response" {
				resp, _ := r["response"].(map[string]any)
				inner, _ := resp["response"].(map[string]any)
				allow = inner["behavior"] == "allow"
				break
			}
		}
		if out != "" {
			verdict := "deny"
			if allow {
				verdict = "allow"
			}
			appendFakeOutcome(out, verdict)
		}
		emit(map[string]any{"type": "assistant", "message": map[string]any{"role": "assistant", "content": []any{map[string]any{"type": "tool_use", "id": "toolu_1", "name": "Bash", "input": map[string]any{"command": "echo hi"}}}}})
		emit(map[string]any{
			"type": "result", "subtype": "success", "result": "done", "stop_reason": "end_turn", "session_id": "claude-fake-sess-1",
			"usage": map[string]any{
				"input_tokens": 100, "output_tokens": 20,
				"cache_read_input_tokens": 40, "cache_creation_input_tokens": 5,
			},
		})
	}
}

func appendFakeOutcome(path, line string) {
	f, err := os.OpenFile(path, os.O_APPEND|os.O_CREATE|os.O_WRONLY, 0o600)
	if err != nil {
		return
	}
	_, _ = f.WriteString(line + "\n")
	_ = f.Close()
}
