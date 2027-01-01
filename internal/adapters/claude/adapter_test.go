package claude_test

import (
	"bufio"
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"slices"
	"strings"
	"testing"
	"time"

	"oneagent/internal/adapters/claude"
)

func TestBuildArgsIncludesStrictMCPAndResume(t *testing.T) {
	fresh := claude.BuildArgs("")
	if !slices.Contains(fresh, "--strict-mcp-config") {
		t.Fatalf("missing --strict-mcp-config in %v", fresh)
	}
	if !slices.Contains(fresh, "--permission-prompts") || !slices.Contains(fresh, "host") {
		t.Fatalf("missing --permission-prompts host in %v", fresh)
	}
	if slices.Contains(fresh, "--resume") {
		t.Fatalf("unexpected --resume for fresh session: %v", fresh)
	}

	resumed := claude.BuildArgs("sess_abc123")
	idx := slices.Index(resumed, "--resume")
	if idx < 0 || idx+1 >= len(resumed) || resumed[idx+1] != "sess_abc123" {
		t.Fatalf("expected --resume sess_abc123 in %v", resumed)
	}
}

func TestAdapterACPHandshakeAndSessionLoad(t *testing.T) {
	in := strings.Join([]string{
		`{"jsonrpc":"2.0","id":1,"method":"initialize","params":{"protocolVersion":1}}`,
		`{"jsonrpc":"2.0","id":2,"method":"session/load","params":{"sessionId":"claude-sess-42","cwd":"/tmp"}}`,
		`{"jsonrpc":"2.0","id":3,"method":"session/new","params":{"cwd":"/tmp"}}`,
	}, "\n") + "\n"

	var out bytes.Buffer
	ad := &claude.Adapter{
		In:  strings.NewReader(in),
		Out: &out,
	}
	if err := ad.Run(context.Background()); err != nil {
		t.Fatalf("Run: %v", err)
	}

	lines := strings.Split(strings.TrimSpace(out.String()), "\n")
	if len(lines) != 3 {
		t.Fatalf("expected 3 responses, got %d: %s", len(lines), out.String())
	}

	var initResp struct {
		Result struct {
			ProtocolVersion int `json:"protocolVersion"`
		} `json:"result"`
	}
	if err := json.Unmarshal([]byte(lines[0]), &initResp); err != nil {
		t.Fatalf("unmarshal init: %v", err)
	}
	if initResp.Result.ProtocolVersion != 1 {
		t.Fatalf("protocolVersion = %d, want 1", initResp.Result.ProtocolVersion)
	}

	var newResp struct {
		Result struct {
			SessionID string `json:"sessionId"`
		} `json:"result"`
	}
	if err := json.Unmarshal([]byte(lines[2]), &newResp); err != nil {
		t.Fatalf("unmarshal new: %v", err)
	}
	if newResp.Result.SessionID != "claude-sess-42" {
		t.Fatalf("sessionId = %q, want claude-sess-42", newResp.Result.SessionID)
	}
}

func writeFakeClaude(t *testing.T) (string, string) {
	t.Helper()
	if runtime.GOOS == "windows" {
		t.Skip("POSIX shebang fake CLI fixture; adapter execution is covered on Unix hosts")
	}
	dir := t.TempDir()
	outFile := filepath.Join(dir, "outcomes.log")
	script := filepath.Join(dir, "claude")
	body := `#!/usr/bin/env python3
import sys, json, os
out = os.environ.get("FAKE_CLAUDE_OUT", "")
def emit(o):
    sys.stdout.write(json.dumps(o) + "\n")
    sys.stdout.flush()
emit({"type": "system", "subtype": "init", "session_id": "claude-fake-sess-1"})
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    try:
        msg = json.loads(line)
    except Exception:
        continue
    if msg.get("type") != "user":
        continue
    emit({"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": "Hel"}}})
    emit({"type": "stream_event", "event": {"type": "content_block_delta", "delta": {"type": "text_delta", "text": "lo"}}})
    emit({"type": "stream_event", "event": {"type": "content_block_start", "content_block": {"type": "tool_use", "id": "toolu_1", "name": "Bash"}}})
    emit({"type": "control_request", "request_id": "req_1", "request": {"subtype": "can_use_tool", "tool_name": "Bash", "input": {"command": "echo hi"}}})
    allow = False
    for l2 in sys.stdin:
        l2 = l2.strip()
        if not l2:
            continue
        try:
            r = json.loads(l2)
        except Exception:
            continue
        if r.get("type") == "control_response":
            resp = r.get("response", {}).get("response", {})
            allow = resp.get("behavior") == "allow"
            break
    if out:
        with open(out, "a") as f:
            f.write(("allow" if allow else "deny") + "\n")
    emit({"type": "assistant", "message": {"role": "assistant", "content": [{"type": "tool_use", "id": "toolu_1", "name": "Bash", "input": {"command": "echo hi"}}]}})
    emit({"type": "result", "subtype": "success", "result": "done", "stop_reason": "end_turn", "session_id": "claude-fake-sess-1"})
`
	if err := os.WriteFile(script, []byte(body), 0o755); err != nil {
		t.Fatalf("write fake claude: %v", err)
	}
	return script, outFile
}

func TestAdapterStreamJSONTranslationAndPermissionBridge(t *testing.T) {
	fakePath, outFile := writeFakeClaude(t)
	t.Setenv("FAKE_CLAUDE_OUT", outFile)

	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	ad := &claude.Adapter{ClaudePath: fakePath, In: inR, Out: outW}
	runDone := make(chan error, 1)
	go func() { runDone <- ad.Run(context.Background()) }()

	frames := make(chan map[string]any, 64)
	go func() {
		sc := bufio.NewScanner(outR)
		sc.Buffer(make([]byte, 64*1024), 4*1024*1024)
		for sc.Scan() {
			var m map[string]any
			if err := json.Unmarshal(sc.Bytes(), &m); err == nil {
				frames <- m
			}
		}
		close(frames)
	}()

	send := func(v any) {
		b, _ := json.Marshal(v)
		if _, err := inW.Write(append(b, '\n')); err != nil {
			t.Fatalf("write to adapter: %v", err)
		}
	}
	next := func() map[string]any {
		select {
		case m, ok := <-frames:
			if !ok {
				t.Fatal("adapter output closed early")
			}
			return m
		case <-time.After(5 * time.Second):
			t.Fatal("timed out waiting for adapter frame")
			return nil
		}
	}

	// initialize
	send(map[string]any{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": map[string]any{"protocolVersion": 1}})
	if m := next(); m["id"] == nil {
		t.Fatalf("expected initialize response, got %v", m)
	}
	send(map[string]any{"jsonrpc": "2.0", "id": 2, "method": "session/new", "params": map[string]any{"cwd": t.TempDir()}})
	if m := next(); m["id"] == nil {
		t.Fatalf("expected session/new response, got %v", m)
	}

	runPrompt := func(reqID int, optionID string) []map[string]any {
		send(map[string]any{"jsonrpc": "2.0", "id": reqID, "method": "session/prompt", "params": map[string]any{
			"sessionId": "claude-fake-sess-1",
			"prompt":    []map[string]any{{"type": "text", "text": "run bash"}},
		}})
		var collected []map[string]any
		permAnswered := false
		for {
			m := next()
			collected = append(collected, m)
			if m["method"] == "session/request_permission" {
				params, _ := m["params"].(map[string]any)
				toolCall, _ := params["toolCall"].(map[string]any)
				if toolCall["title"] != "Bash" || toolCall["kind"] != "execute" {
					t.Fatalf("unexpected permission toolCall: %+v", toolCall)
				}
				idRaw, _ := json.Marshal(m["id"])
				send(map[string]any{
					"jsonrpc": "2.0",
					"id":      json.RawMessage(idRaw),
					"result": map[string]any{
						"outcome": map[string]any{"outcome": "selected", "optionId": optionID},
					},
				})
				permAnswered = true
			}
			if fmt.Sprint(m["id"]) == fmt.Sprint(reqID) {
				break
			}
		}
		if !permAnswered {
			t.Fatalf("did not observe session/request_permission for prompt %d", reqID)
		}
		return collected
	}

	// Turn 1: allow.
	collected := runPrompt(3, "allow_once")
	var deltaText strings.Builder
	sawTool := false
	var final map[string]any
	for _, m := range collected {
		if m["method"] == "session/update" {
			p, _ := m["params"].(map[string]any)
			upd, _ := p["update"].(map[string]any)
			switch upd["sessionUpdate"] {
			case "agent_message_chunk":
				content, _ := upd["content"].(map[string]any)
				deltaText.WriteString(fmt.Sprint(content["text"]))
			case "tool_call":
				if upd["toolCallId"] == "toolu_1" && upd["title"] == "Bash" && upd["kind"] == "execute" {
					sawTool = true
				}
			}
		}
		if fmt.Sprint(m["id"]) == "3" {
			final = m
		}
	}
	if deltaText.String() != "Hello" {
		t.Fatalf("streamed text = %q, want Hello", deltaText.String())
	}
	if !sawTool {
		t.Fatalf("missing tool_call update for toolu_1: %+v", collected)
	}
	if final == nil {
		t.Fatalf("missing final prompt response: %+v", collected)
	}
	res, _ := final["result"].(map[string]any)
	if res["stopReason"] != "end_turn" || res["sessionId"] != "claude-fake-sess-1" {
		t.Fatalf("unexpected prompt result: %+v", final)
	}

	// Turn 2: deny.
	runPrompt(4, "reject_once")

	_ = inW.Close()
	select {
	case err := <-runDone:
		if err != nil {
			t.Fatalf("adapter Run returned error: %v", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("adapter Run did not exit after stdin close")
	}

	raw, err := os.ReadFile(outFile)
	if err != nil {
		t.Fatalf("read outcomes: %v", err)
	}
	lines := strings.Split(strings.TrimSpace(string(raw)), "\n")
	if len(lines) != 2 || lines[0] != "allow" || lines[1] != "deny" {
		t.Fatalf("fake claude outcomes = %q, want [allow deny]", string(raw))
	}
}
