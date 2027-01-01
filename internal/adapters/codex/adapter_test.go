package codex_test

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"oneagent/internal/adapters/codex"
)

// writeFakeCodex returns the path of a cross-platform fake Codex CLI: the test
// binary itself, re-executed as the fake `codex app-server` process (see
// TestMain in fakecli_test.go). No shebang script or Python runtime is
// required, so the adapter's real exec.Command path is exercised on Windows as
// well as Unix.
func writeFakeCodex(t *testing.T) (string, string) {
	t.Helper()
	exe, err := os.Executable()
	if err != nil {
		t.Fatalf("resolve test executable: %v", err)
	}
	t.Setenv("ONEAGENT_FAKE_CODEX_CLI", "1")
	t.Setenv("ONEAGENT_FAKE_CODEX_MODE", "standard")
	dir := t.TempDir()
	outFile := filepath.Join(dir, "decisions.log")
	return exe, outFile
}

func TestBuildArgs(t *testing.T) {
	args := codex.BuildArgs()
	if len(args) != 1 || args[0] != "app-server" {
		t.Fatalf("BuildArgs = %v, want [app-server]", args)
	}
}

func TestCodexAdapterStreamTranslationAndPermissionBridge(t *testing.T) {
	fakePath, outFile := writeFakeCodex(t)
	t.Setenv("FAKE_CODEX_OUT", outFile)

	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	ad := &codex.Adapter{CodexPath: fakePath, In: inR, Out: outW}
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
	initResp := next()
	res, _ := initResp["result"].(map[string]any)
	if res == nil || res["protocolVersion"] != float64(1) {
		t.Fatalf("unexpected initialize response: %v", initResp)
	}
	send(map[string]any{"jsonrpc": "2.0", "id": 2, "method": "session/new", "params": map[string]any{"cwd": t.TempDir()}})
	if m := next(); m["id"] == nil {
		t.Fatalf("expected session/new response, got %v", m)
	}

	runPrompt := func(reqID int, optionID string) []map[string]any {
		send(map[string]any{"jsonrpc": "2.0", "id": reqID, "method": "session/prompt", "params": map[string]any{
			"sessionId": "conv_fake_1",
			"prompt":    []map[string]any{{"type": "text", "text": "run echo"}},
		}})
		var collected []map[string]any
		permAnswered := false
		for {
			m := next()
			collected = append(collected, m)
			if m["method"] == "session/request_permission" {
				params, _ := m["params"].(map[string]any)
				toolCall, _ := params["toolCall"].(map[string]any)
				if toolCall["title"] != "exec_command" || toolCall["kind"] != "execute" {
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

	collected := runPrompt(3, "allow_once")
	var deltaText strings.Builder
	sawToolCall, sawToolCompleted := false, false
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
				if upd["toolCallId"] == "call_1" && upd["title"] == "exec_command" && upd["kind"] == "execute" {
					sawToolCall = true
				}
			case "tool_call_update":
				if upd["toolCallId"] == "call_1" && upd["status"] == "completed" {
					sawToolCompleted = true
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
	if !sawToolCall || !sawToolCompleted {
		t.Fatalf("tool updates missing (call=%v completed=%v): %+v", sawToolCall, sawToolCompleted, collected)
	}
	if final == nil {
		t.Fatalf("missing final prompt response: %+v", collected)
	}
	res, _ = final["result"].(map[string]any)
	if res["stopReason"] != "end_turn" || res["sessionId"] != "conv_fake_1" {
		t.Fatalf("unexpected prompt result: %+v", final)
	}

	// Second turn resumes the conversation and denies the approval.
	collected2 := runPrompt(4, "reject_once")
	var final2 map[string]any
	for _, m := range collected2 {
		if fmt.Sprint(m["id"]) == "4" {
			final2 = m
		}
	}
	if final2 == nil {
		t.Fatalf("missing second prompt response")
	}
	res2, _ := final2["result"].(map[string]any)
	if res2["sessionId"] != "conv_fake_1" {
		t.Fatalf("second turn sessionId = %v", res2["sessionId"])
	}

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
		t.Fatalf("read decisions log: %v", err)
	}
	lines := strings.Split(strings.TrimSpace(string(raw)), "\n")
	want := []string{"newConversation", "approved", "resumeConversation:conv_fake_1", "denied"}
	if len(lines) != len(want) {
		t.Fatalf("decisions log = %q, want %q", lines, want)
	}
	for i := range want {
		if lines[i] != want[i] {
			t.Fatalf("decisions log[%d] = %q, want %q (full=%q)", i, lines[i], want[i], lines)
		}
	}
}

func TestCodexAdapterSessionLoadAndNewerNotificationShapes(t *testing.T) {
	fakePath, _ := writeFakeCodex(t)
	t.Setenv("FAKE_CODEX_OUT", "")
	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	ad := &codex.Adapter{CodexPath: fakePath, In: inR, Out: outW}
	go func() { _ = ad.Run(context.Background()) }()
	frames := make(chan map[string]any, 16)
	go func() {
		sc := bufio.NewScanner(outR)
		sc.Buffer(make([]byte, 64*1024), 4*1024*1024)
		for sc.Scan() {
			var m map[string]any
			if err := json.Unmarshal(sc.Bytes(), &m); err == nil {
				frames <- m
			}
		}
	}()
	send := func(v any) {
		b, _ := json.Marshal(v)
		_, _ = inW.Write(append(b, '\n'))
	}
	send(map[string]any{"jsonrpc": "2.0", "id": 1, "method": "session/load", "params": map[string]any{"sessionId": "conv_loaded", "cwd": "/tmp"}})
	select {
	case m := <-frames:
		res, _ := m["result"].(map[string]any)
		if res == nil || res["loaded"] != true {
			t.Fatalf("unexpected session/load response: %v", m)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for session/load response")
	}
	send(map[string]any{"jsonrpc": "2.0", "id": 2, "method": "session/new", "params": map[string]any{"cwd": "/tmp"}})
	select {
	case m := <-frames:
		res, _ := m["result"].(map[string]any)
		if res == nil || res["sessionId"] != "conv_loaded" {
			t.Fatalf("session/new after load should return loaded id, got %v", m)
		}
	case <-time.After(3 * time.Second):
		t.Fatal("timed out waiting for session/new response")
	}
	_ = inW.Close()
}

// writeFailingItemCodex returns the test binary re-executed in failing-item
// fake Codex mode (see TestMain in fakecli_test.go).
func writeFailingItemCodex(t *testing.T) string {
	t.Helper()
	exe, err := os.Executable()
	if err != nil {
		t.Fatalf("resolve test executable: %v", err)
	}
	t.Setenv("ONEAGENT_FAKE_CODEX_CLI", "1")
	t.Setenv("ONEAGENT_FAKE_CODEX_MODE", "failing-item")
	t.Setenv("FAKE_CODEX_OUT", "")
	return exe
}

func TestCodexAdapterPlaceholderSessionItemTextAndFailedTurn(t *testing.T) {
	fakePath := writeFailingItemCodex(t)
	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	ad := &codex.Adapter{CodexPath: fakePath, In: inR, Out: outW}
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
			t.Fatalf("write: %v", err)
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
	send(map[string]any{"jsonrpc": "2.0", "id": 1, "method": "initialize", "params": map[string]any{"protocolVersion": 1}})
	_ = next()
	send(map[string]any{"jsonrpc": "2.0", "id": 2, "method": "session/new", "params": map[string]any{"cwd": t.TempDir()}})
	newResp := next()
	newRes, _ := newResp["result"].(map[string]any)
	sid, _ := newRes["sessionId"].(string)
	if !strings.HasPrefix(sid, "codex-pending-") {
		t.Fatalf("session/new sessionId = %q, want codex-pending-* placeholder", sid)
	}
	send(map[string]any{"jsonrpc": "2.0", "id": 3, "method": "session/load", "params": map[string]any{"sessionId": sid, "cwd": "/tmp"}})
	loadResp := next()
	if loadResp["error"] == nil {
		t.Fatalf("session/load placeholder should error, got %v", loadResp)
	}
	send(map[string]any{"jsonrpc": "2.0", "id": 4, "method": "session/prompt", "params": map[string]any{
		"sessionId": sid, "prompt": []map[string]any{{"type": "text", "text": "hello"}},
	}})
	var text strings.Builder
	var final map[string]any
	for m := range frames {
		if m["method"] == "session/update" {
			p, _ := m["params"].(map[string]any)
			upd, _ := p["update"].(map[string]any)
			if upd["sessionUpdate"] == "agent_message_chunk" {
				c, _ := upd["content"].(map[string]any)
				text.WriteString(fmt.Sprint(c["text"]))
			}
		}
		if fmt.Sprint(m["id"]) == "4" {
			final = m
			break
		}
	}
	if text.String() != "full answer" {
		t.Fatalf("agent item text = %q, want full answer", text.String())
	}
	if final == nil || final["error"] == nil || final["result"] != nil {
		t.Fatalf("failed turn should return JSON-RPC error, got %v", final)
	}
	errObj, _ := final["error"].(map[string]any)
	if msg := fmt.Sprint(errObj["message"]); !strings.Contains(msg, "boom failure") {
		t.Fatalf("error message = %q, want boom failure", msg)
	}
	_ = inW.Close()
	select {
	case err := <-runDone:
		if err != nil {
			t.Fatalf("Run error: %v", err)
		}
	case <-time.After(5 * time.Second):
		t.Fatal("adapter Run did not exit")
	}
}

func TestCodexAdapterReturnsErrorWhenChildExitsWithoutResult(t *testing.T) {
	exe, err := os.Executable()
	if err != nil {
		t.Fatalf("resolve test executable: %v", err)
	}
	t.Setenv("ONEAGENT_FAKE_CODEX_CLI", "1")
	t.Setenv("ONEAGENT_FAKE_CODEX_MODE", "exit-nonzero")

	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	ad := &codex.Adapter{CodexPath: exe, In: inR, Out: outW}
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
	send(map[string]any{"jsonrpc": "2.0", "id": 1, "method": "session/new", "params": map[string]any{"cwd": t.TempDir()}})
	select {
	case <-frames:
	case <-time.After(5 * time.Second):
		t.Fatal("timed out waiting for session/new response")
	}
	send(map[string]any{"jsonrpc": "2.0", "id": 2, "method": "session/prompt", "params": map[string]any{
		"sessionId": "codex-pending-test",
		"prompt":    []map[string]any{{"type": "text", "text": "hello"}},
	}})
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
			if !strings.Contains(msg, "simulated codex app-server crash") {
				t.Fatalf("error message missing stderr summary: %q", msg)
			}
			if !strings.Contains(msg, "exit code 9") {
				t.Fatalf("error message missing exit code: %q", msg)
			}
			return
		case <-deadline:
			t.Fatal("codex adapter hung: no ACP error returned after child exit")
		}
	}
}

func TestCodexAdapterConfigOptionsPolicyAndUsage(t *testing.T) {
	fakePath, outFile := writeFakeCodex(t)
	t.Setenv("FAKE_CODEX_OUT", outFile)
	reqFile := filepath.Join(t.TempDir(), "codex-requests.jsonl")
	t.Setenv("FAKE_CODEX_REQ_OUT", reqFile)

	inR, inW := io.Pipe()
	outR, outW := io.Pipe()
	ad := &codex.Adapter{CodexPath: fakePath, In: inR, Out: outW}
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
			t.Fatalf("write adapter: %v", err)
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
	for _, cfg := range []map[string]any{
		{"sessionId": "x", "configId": "model", "value": "gpt-5.4-codex"},
		{"sessionId": "x", "configId": "reasoning_effort", "value": "high"},
		{"sessionId": "x", "configId": "permission_mode", "value": "suggest"},
	} {
		id := cfg["configId"]
		_ = id
		send(map[string]any{"jsonrpc": "2.0", "id": 2, "method": "session/set_config_option", "params": cfg})
		m := next()
		if fmt.Sprint(m["id"]) != "2" {
			t.Fatalf("expected set_config_option response, got %v", m)
		}
	}
	send(map[string]any{"jsonrpc": "2.0", "id": 3, "method": "session/prompt", "params": map[string]any{
		"sessionId": "conv-cfg",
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
		if fmt.Sprint(m["id"]) == "3" {
			final = m
			break
		}
	}
	res, _ := final["result"].(map[string]any)
	usage, _ := res["usage"].(map[string]any)
	if usage == nil || usage["input_tokens"] != float64(90) || usage["output_tokens"] != float64(15) {
		t.Fatalf("codex result missing normalized usage: %+v", final)
	}
	raw, err := os.ReadFile(reqFile)
	if err != nil {
		t.Fatalf("read codex requests: %v", err)
	}
	var sawNew, sawSend bool
	for _, line := range strings.Split(strings.TrimSpace(string(raw)), "\n") {
		if line == "" {
			continue
		}
		var rec struct {
			Method string         `json:"method"`
			Params map[string]any `json:"params"`
		}
		if json.Unmarshal([]byte(line), &rec) != nil {
			continue
		}
		check := func() {
			if rec.Params["approvalPolicy"] != "untrusted" || rec.Params["sandbox"] != "read-only" {
				t.Fatalf("%s missing suggest policy mapping: %+v", rec.Method, rec.Params)
			}
			if rec.Params["model"] != "gpt-5.4-codex" || rec.Params["effort"] != "high" {
				t.Fatalf("%s missing model/effort: %+v", rec.Method, rec.Params)
			}
		}
		if rec.Method == "newConversation" {
			sawNew = true
			check()
		}
		if rec.Method == "sendUserTurn" {
			sawSend = true
			check()
		}
	}
	if !sawNew || !sawSend {
		t.Fatalf("expected newConversation and sendUserTurn params in log: %s", string(raw))
	}
}
