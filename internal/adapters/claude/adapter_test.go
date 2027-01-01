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

// writeFakeClaude returns the path of a cross-platform fake Claude CLI: the test
// binary itself, re-executed as the fake stream-json process (see TestMain in
// fakecli_test.go). No shebang script or Python runtime is required, so the
// adapter's real exec.Command path is exercised on Windows as well as Unix.
func writeFakeClaude(t *testing.T) (string, string) {
	t.Helper()
	exe, err := os.Executable()
	if err != nil {
		t.Fatalf("resolve test executable: %v", err)
	}
	t.Setenv("ONEAGENT_FAKE_CLAUDE_CLI", "1")
	dir := t.TempDir()
	outFile := filepath.Join(dir, "outcomes.log")
	return exe, outFile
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

func TestAdapterReturnsErrorWhenClaudeExitsWithoutResult(t *testing.T) {
	exe, err := os.Executable()
	if err != nil {
		t.Fatalf("resolve test executable: %v", err)
	}
	t.Setenv("ONEAGENT_FAKE_CLAUDE_CLI", "1")
	t.Setenv("ONEAGENT_FAKE_CLAUDE_MODE", "exit-nonzero")

	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	ad := &claude.Adapter{ClaudePath: exe, In: inR, Out: outW}
	runDone := make(chan error, 1)
	go func() { runDone <- ad.Run(context.Background()) }()
	defer func() {
		_ = inW.Close()
		select {
		case <-runDone:
		case <-time.After(3 * time.Second):
		}
	}()

	frames := make(chan map[string]any, 32)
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
			t.Fatalf("write adapter input: %v", err)
		}
	}
	next := func() map[string]any {
		select {
		case m, ok := <-frames:
			if !ok {
				t.Fatal("adapter output closed before prompt error response")
			}
			return m
		case <-time.After(5 * time.Second):
			t.Fatal("adapter hung: no ACP error returned after claude exited without result")
			return nil
		}
	}
	send(map[string]any{"jsonrpc": "2.0", "id": 1, "method": "session/new", "params": map[string]any{"cwd": t.TempDir()}})
	if m := next(); m["id"] == nil {
		t.Fatalf("expected session/new response, got %v", m)
	}
	send(map[string]any{"jsonrpc": "2.0", "id": 2, "method": "session/prompt", "params": map[string]any{
		"sessionId": "claude-pending-test",
		"prompt":    []map[string]any{{"type": "text", "text": "hello"}},
	}})
	// Skip any non-prompt frames (none expected) until the prompt id=2 response arrives.
	deadline := time.After(5 * time.Second)
	for {
		select {
		case m, ok := <-frames:
			if !ok {
				t.Fatal("adapter output closed before prompt error response")
			}
			if fmt.Sprint(m["id"]) != "2" {
				continue
			}
			errObj, _ := m["error"].(map[string]any)
			if errObj == nil {
				t.Fatalf("expected ACP error response, got %v", m)
			}
			msg, _ := errObj["message"].(string)
			if !strings.Contains(msg, "exit code 7") {
				t.Fatalf("error message missing exit code: %q", msg)
			}
			if !strings.Contains(msg, "simulated claude crash") {
				t.Fatalf("error message missing stderr summary: %q", msg)
			}
			return
		case <-deadline:
			t.Fatal("adapter hung: no ACP error returned after claude exited without result")
		}
	}
}

func TestBuildArgsWithConfigIncludesModelEffortAndPermissionMode(t *testing.T) {
	args := claude.BuildArgsWithConfig("sess_cfg", "claude-opus-5-6", "high", "acceptEdits")
	checks := map[string]string{
		"--model":           "claude-opus-5-6",
		"--effort":          "high",
		"--permission-mode": "acceptEdits",
		"--resume":          "sess_cfg",
	}
	for flag, want := range checks {
		idx := slices.Index(args, flag)
		if idx < 0 || idx+1 >= len(args) || args[idx+1] != want {
			t.Fatalf("expected %s %s in %v", flag, want, args)
		}
	}
}

func TestAdapterSessionConfigOptionAndUsageForwarding(t *testing.T) {
	fakePath, outFile := writeFakeClaude(t)
	t.Setenv("FAKE_CLAUDE_OUT", outFile)
	argsFile := filepath.Join(t.TempDir(), "claude-args.log")
	t.Setenv("FAKE_CLAUDE_ARGS_OUT", argsFile)

	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	ad := &claude.Adapter{ClaudePath: fakePath, In: inR, Out: outW}
	runDone := make(chan error, 1)
	go func() { runDone <- ad.Run(context.Background()) }()
	defer func() {
		_ = inW.Close()
		<-runDone
	}()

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
			t.Fatalf("write adapter input: %v", err)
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
	send(map[string]any{"jsonrpc": "2.0", "id": 1, "method": "session/new", "params": map[string]any{"cwd": t.TempDir()}})
	if m := next(); m["id"] == nil {
		t.Fatalf("expected session/new response, got %v", m)
	}
	send(map[string]any{"jsonrpc": "2.0", "id": 2, "method": "session/set_config_option", "params": map[string]any{
		"sessionId": "claude-pending-x", "configId": "model", "value": "claude-opus-5-6",
	}})
	if m := next(); fmt.Sprint(m["id"]) != "2" {
		t.Fatalf("expected set_config_option response id=2, got %v", m)
	}
	send(map[string]any{"jsonrpc": "2.0", "id": 3, "method": "session/set_config_option", "params": map[string]any{
		"sessionId": "claude-pending-x", "configId": "reasoning_effort", "value": "high",
	}})
	if m := next(); fmt.Sprint(m["id"]) != "3" {
		t.Fatalf("expected set_config_option response id=3, got %v", m)
	}
	send(map[string]any{"jsonrpc": "2.0", "id": 4, "method": "session/set_config_option", "params": map[string]any{
		"sessionId": "claude-pending-x", "configId": "permission_mode", "value": "plan",
	}})
	if m := next(); fmt.Sprint(m["id"]) != "4" {
		t.Fatalf("expected set_config_option response id=4, got %v", m)
	}
	send(map[string]any{"jsonrpc": "2.0", "id": 5, "method": "session/prompt", "params": map[string]any{
		"sessionId": "claude-pending-x",
		"prompt":    []map[string]any{{"type": "text", "text": "hello"}},
	}})
	var final map[string]any
	for {
		m := next()
		if m["method"] == "session/request_permission" {
			idRaw, _ := json.Marshal(m["id"])
			send(map[string]any{"jsonrpc": "2.0", "id": json.RawMessage(idRaw), "result": map[string]any{
				"outcome": map[string]any{"outcome": "selected", "optionId": "allow_once"},
			}})
			continue
		}
		if fmt.Sprint(m["id"]) == "5" {
			final = m
			break
		}
	}
	res, _ := final["result"].(map[string]any)
	usage, _ := res["usage"].(map[string]any)
	if usage == nil || usage["input_tokens"] != float64(100) || usage["output_tokens"] != float64(20) {
		t.Fatalf("ACP result missing forwarded usage: %+v", final)
	}
	raw, err := os.ReadFile(argsFile)
	if err != nil {
		t.Fatalf("read claude args: %v", err)
	}
	argLine := string(raw)
	for _, want := range []string{"--model claude-opus-5-6", "--effort high", "--permission-mode plan"} {
		if !strings.Contains(argLine, want) {
			t.Fatalf("claude argv %q missing %q", argLine, want)
		}
	}
}
