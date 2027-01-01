package codex_test

import (
	"bufio"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"testing"
	"time"

	"oneagent/internal/adapters/codex"
)

func writeFakeCodex(t *testing.T) (string, string) {
	t.Helper()
	if runtime.GOOS == "windows" {
		t.Skip("POSIX shebang fake CLI fixture; adapter execution is covered on Unix hosts")
	}
	dir := t.TempDir()
	outFile := filepath.Join(dir, "decisions.log")
	script := filepath.Join(dir, "codex")
	body := `#!/usr/bin/env python3
import sys, json, os
out = os.environ.get("FAKE_CODEX_OUT", "")
def emit(o):
    sys.stdout.write(json.dumps(o) + "\n")
    sys.stdout.flush()

def log(msg):
    if out:
        with open(out, "a") as f:
            f.write(msg + "\n")

for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    try:
        msg = json.loads(line)
    except Exception:
        continue
    method = msg.get("method")
    mid = msg.get("id")
    if method == "initialize":
        emit({"jsonrpc": "2.0", "id": mid, "result": {"userAgent": "codex-fake/0.1"}})
    elif method == "newConversation":
        log("newConversation")
        emit({"jsonrpc": "2.0", "id": mid, "result": {"conversationId": "conv_fake_1", "model": "fake-model"}})
    elif method == "resumeConversation":
        log("resumeConversation:" + str(msg.get("params", {}).get("conversationId", "")))
        emit({"jsonrpc": "2.0", "id": mid, "result": {"conversationId": msg.get("params", {}).get("conversationId", "conv_fake_1")}})
    elif method == "interruptConversation":
        emit({"jsonrpc": "2.0", "id": mid, "result": {}})
    elif method == "sendUserTurn":
        conv = msg.get("params", {}).get("conversationId", "conv_fake_1")
        emit({"jsonrpc": "2.0", "id": mid, "result": {"turnId": "turn_1"}})
        emit({"jsonrpc": "2.0", "method": "codex/event", "params": {"conversationId": conv, "msg": {"type": "agent_message_delta", "delta": "Hel"}}})
        emit({"jsonrpc": "2.0", "method": "codex/event", "params": {"conversationId": conv, "msg": {"type": "agent_message_delta", "delta": "lo"}}})
        emit({"jsonrpc": "2.0", "id": 900, "method": "execCommandApproval", "params": {"conversationId": conv, "callId": "call_1", "command": ["bash", "-lc", "echo hi"], "cwd": "/tmp", "reason": "run command"}})
        decision = "missing"
        for l2 in sys.stdin:
            l2 = l2.strip()
            if not l2:
                continue
            try:
                r = json.loads(l2)
            except Exception:
                continue
            if r.get("id") == 900 and "result" in r:
                decision = r["result"].get("decision", "unknown")
                break
        log(decision)
        emit({"jsonrpc": "2.0", "method": "codex/event", "params": {"conversationId": conv, "msg": {"type": "exec_command_begin", "call_id": "call_1", "command": ["bash", "-lc", "echo hi"]}}})
        emit({"jsonrpc": "2.0", "method": "codex/event", "params": {"conversationId": conv, "msg": {"type": "exec_command_end", "call_id": "call_1", "exit_code": 0}}})
        emit({"jsonrpc": "2.0", "method": "codex/event", "params": {"conversationId": conv, "msg": {"type": "task_complete", "last_agent_message": "done"}}})
`
	if err := os.WriteFile(script, []byte(body), 0o755); err != nil {
		t.Fatalf("write fake codex: %v", err)
	}
	return script, outFile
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

func writeFailingItemCodex(t *testing.T) string {
	t.Helper()
	if runtime.GOOS == "windows" {
		t.Skip("POSIX shebang fake CLI fixture; adapter execution is covered on Unix hosts")
	}
	dir := t.TempDir()
	script := filepath.Join(dir, "codex")
	body := `#!/usr/bin/env python3
import sys, json
def emit(o):
    sys.stdout.write(json.dumps(o) + "\n")
    sys.stdout.flush()
for line in sys.stdin:
    line = line.strip()
    if not line:
        continue
    try:
        msg = json.loads(line)
    except Exception:
        continue
    method = msg.get("method")
    mid = msg.get("id")
    if method == "initialize":
        emit({"jsonrpc": "2.0", "id": mid, "result": {"userAgent": "codex-fake/0.2"}})
    elif method == "newConversation":
        emit({"jsonrpc": "2.0", "id": mid, "result": {"conversationId": "conv_fail_1"}})
    elif method == "resumeConversation":
        emit({"jsonrpc": "2.0", "id": mid, "result": {"conversationId": msg.get("params", {}).get("conversationId", "")}})
    elif method == "sendUserTurn":
        conv = msg.get("params", {}).get("conversationId", "conv_fail_1")
        emit({"jsonrpc": "2.0", "id": mid, "result": {"turnId": "turn_fail"}})
        emit({"jsonrpc": "2.0", "method": "item/completed", "params": {"conversationId": conv, "item": {"type": "agentMessage", "id": "msg_1", "text": "full answer"}}})
        emit({"jsonrpc": "2.0", "method": "turn/completed", "params": {"conversationId": conv, "turn": {"status": "failed", "error": {"message": "boom failure"}}}})
    elif method == "interruptConversation":
        emit({"jsonrpc": "2.0", "id": mid, "result": {}})
`
	if err := os.WriteFile(script, []byte(body), 0o755); err != nil {
		t.Fatalf("write failing fake codex: %v", err)
	}
	return script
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
