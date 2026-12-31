package orchestrator_test

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"strings"
	"sync"
	"testing"
	"time"

	"oneagent/internal/diag"
	"oneagent/internal/orchestrator"
)

type fakeSSHRunner struct {
	mu    sync.Mutex
	calls []orchestrator.SSHExecRequest
	fn    func(ctx context.Context, req orchestrator.SSHExecRequest) error
}

func (f *fakeSSHRunner) Run(ctx context.Context, req orchestrator.SSHExecRequest) error {
	f.mu.Lock()
	f.calls = append(f.calls, req)
	fn := f.fn
	f.mu.Unlock()
	if fn != nil {
		return fn(ctx, req)
	}
	return nil
}

func (f *fakeSSHRunner) callCount() int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return len(f.calls)
}

func baseSSHRequest() orchestrator.SSHBridgeRequest {
	return orchestrator.SSHBridgeRequest{
		Host:       "devbox.internal",
		LeaseToken: "oal_0123456789abcdef0123456789abcdef",
		Method:     "tools/list",
		Params:     json.RawMessage(`{"cursor":""}`),
	}
}

func TestSSHBridgeValidationAndRemoteCommandQuoting(t *testing.T) {
	ctx := context.Background()
	runner := &fakeSSHRunner{}
	bridge := orchestrator.NewSSHBridge(orchestrator.SSHBridgeOptions{Runner: runner})

	bad := []orchestrator.SSHBridgeRequest{
		{Host: "-oProxyCommand=evil", LeaseToken: "oal_0123456789abcdef", Method: "tools/list"},
		{Host: "host with space", LeaseToken: "oal_0123456789abcdef", Method: "tools/list"},
		{Host: "ok", LeaseToken: "", Method: "tools/list"},
		{Host: "ok", LeaseToken: "short", Method: "tools/list"},
		{Host: "ok", LeaseToken: "oal_0123456789abcdef", Method: "bad method"},
		{Host: "ok", LeaseToken: "oal_0123456789abcdef", Method: "tools/list", RemoteBinary: "-evil"},
		{Host: "ok", LeaseToken: "oal_0123456789abcdef", Method: "tools/list", TokenEnv: "bad-env"},
		{Host: "ok", LeaseToken: "oal_0123456789abcdef", Method: "tools/list", IdentityFile: "-i"},
		{Host: "ok", LeaseToken: "oal_0123456789abcdef", Method: "tools/list", Params: json.RawMessage(`{bad`)},
		{Host: "ok", Port: 70000, LeaseToken: "oal_0123456789abcdef", Method: "tools/list"},
	}
	for i, req := range bad {
		if _, err := bridge.Call(ctx, req); !errors.Is(err, orchestrator.ErrSSHBridgeConfig) {
			t.Fatalf("case %d err = %v, want ErrSSHBridgeConfig", i, err)
		}
	}
	if runner.callCount() != 0 {
		t.Fatalf("invalid requests must not execute ssh, got %d calls", runner.callCount())
	}

	got := orchestrator.BuildSSHRemoteCommand("oneagent", "ONEAGENT_MCP_TOKEN", "abc'def")
	want := `ONEAGENT_MCP_TOKEN='abc'\''def' 'oneagent' mcp-stdio --token-env ONEAGENT_MCP_TOKEN`
	if got != want {
		t.Fatalf("BuildSSHRemoteCommand = %q, want %q", got, want)
	}
}

func TestSSHBridgeReadOnlyCallRunsBatchModeSSHAndParsesResult(t *testing.T) {
	ctx := context.Background()
	req := baseSSHRequest()
	runner := &fakeSSHRunner{fn: func(_ context.Context, execReq orchestrator.SSHExecRequest) error {
		raw, _ := io.ReadAll(execReq.Stdin)
		var sent map[string]any
		if err := json.Unmarshal(raw, &sent); err != nil {
			t.Fatalf("stdin JSON invalid: %v (%q)", err, raw)
		}
		if sent["method"] != "tools/list" || sent["jsonrpc"] != "2.0" {
			t.Fatalf("unexpected JSON-RPC request: %+v", sent)
		}
		_, _ = io.WriteString(execReq.Stdout, "\n"+`{"jsonrpc":"2.0","id":1,"result":{"ok":true,"method":"tools/list","scope":"read"}}`+"\n")
		return nil
	}}
	bridge := orchestrator.NewSSHBridge(orchestrator.SSHBridgeOptions{Runner: runner})
	resp, err := bridge.Call(ctx, req)
	if err != nil {
		t.Fatalf("Call: %v", err)
	}
	if resp.Approved || resp.ApprovalID != "" {
		t.Fatalf("read-only method should not require approval: %+v", resp)
	}
	if resp.RemoteMethod != "tools/list" || !strings.Contains(string(resp.Result), `"ok":true`) {
		t.Fatalf("unexpected response: %+v (result=%s)", resp, string(resp.Result))
	}
	if runner.callCount() != 1 {
		t.Fatalf("runner calls = %d, want 1", runner.callCount())
	}
	execReq := runner.calls[0]
	if execReq.Host != req.Host {
		t.Fatalf("host = %q, want %q", execReq.Host, req.Host)
	}
	joinedArgs := strings.Join(execReq.Args, " ")
	if !strings.Contains(joinedArgs, "BatchMode=yes") || !strings.Contains(joinedArgs, "-T") {
		t.Fatalf("ssh args missing BatchMode/-T: %v", execReq.Args)
	}
	wantCmd := `ONEAGENT_MCP_TOKEN='` + req.LeaseToken + `' 'oneagent' mcp-stdio --token-env ONEAGENT_MCP_TOKEN`
	if execReq.RemoteCommand != wantCmd {
		t.Fatalf("remote command = %q, want %q", execReq.RemoteCommand, wantCmd)
	}
}

func TestSSHBridgeToolCallRequiresLocalApprovalAllowAndDeny(t *testing.T) {
	ctx := context.Background()
	runner := &fakeSSHRunner{fn: func(_ context.Context, execReq orchestrator.SSHExecRequest) error {
		_, _ = io.WriteString(execReq.Stdout, `{"jsonrpc":"2.0","id":1,"result":{"ok":true,"ran":true}}`+"\n")
		return nil
	}}
	events := make(chan orchestrator.OutboundEvent, 16)
	approvals := orchestrator.NewApprovalEngine()
	bridge := orchestrator.NewSSHBridge(orchestrator.SSHBridgeOptions{
		Approvals: approvals,
		Runner:    runner,
		OnEvent:   func(ev orchestrator.OutboundEvent) { events <- ev },
	})

	req := baseSSHRequest()
	req.Method = "tools/call"
	req.ThreadID = "thr_ssh_1"
	req.RiskLevel = "low"
	req.Params = json.RawMessage(`{"name":"run_shell","arguments":{"cmd":"uname -a","api_key":"super-secret-value"},"lease_token":"nested-lease-secret"}`)
	type callResult struct {
		resp orchestrator.SSHBridgeResponse
		err  error
	}
	done := make(chan callResult, 1)
	go func() {
		resp, err := bridge.Call(ctx, req)
		done <- callResult{resp: resp, err: err}
	}()

	var created orchestrator.ApprovalRecord
	deadline := time.After(3 * time.Second)
	for {
		select {
		case ev := <-events:
			if ev.Event == orchestrator.EventApprovalCreated {
				created, _ = ev.Data.(orchestrator.ApprovalRecord)
				goto createdSeen
			}
		case <-deadline:
			t.Fatal("timed out waiting for approval.created")
		}
	}
createdSeen:
	if created.ID == "" || created.RiskLevel != "high" || created.ThreadID != "thr_ssh_1" || !strings.Contains(created.ToolName, "tools/call") {
		t.Fatalf("unexpected approval record: %+v", created)
	}
	if strings.Contains(created.Command, req.LeaseToken) || strings.Contains(created.Command, "super-secret-value") || strings.Contains(created.Command, "nested-lease-secret") {
		t.Fatalf("approval command leaked secret material: %q", created.Command)
	}
	if !strings.Contains(created.Command, "[REDACTED]") {
		t.Fatalf("approval command should redact sensitive param keys: %q", created.Command)
	}
	if runner.callCount() != 0 {
		t.Fatalf("ssh must not run before approval, calls=%d", runner.callCount())
	}
	if _, err := approvals.ResolveContext(ctx, created.ID, true, "tester", "ok"); err != nil {
		t.Fatalf("resolve allow: %v", err)
	}
	res := <-done
	if res.err != nil {
		t.Fatalf("approved Call: %v", res.err)
	}
	if !res.resp.Approved || res.resp.ApprovalID != created.ID || !strings.Contains(string(res.resp.Result), `"ran":true`) {
		t.Fatalf("unexpected approved response: %+v", res.resp)
	}
	select {
	case ev := <-events:
		if ev.Event != orchestrator.EventApprovalResolved {
			t.Fatalf("expected approval.resolved, got %s", ev.Event)
		}
	case <-time.After(2 * time.Second):
		t.Fatal("missing approval.resolved event")
	}

	// Deny path: no runner invocation and ErrSSHRemoteDenied.
	runnerDeny := &fakeSSHRunner{}
	bridgeDeny := orchestrator.NewSSHBridge(orchestrator.SSHBridgeOptions{
		Approvals: approvals, Runner: runnerDeny,
		OnEvent: func(ev orchestrator.OutboundEvent) { events <- ev },
	})
	done2 := make(chan callResult, 1)
	go func() {
		resp, err := bridgeDeny.Call(ctx, req)
		done2 <- callResult{resp: resp, err: err}
	}()
	var created2 orchestrator.ApprovalRecord
	deadline = time.After(3 * time.Second)
	for {
		select {
		case ev := <-events:
			if ev.Event == orchestrator.EventApprovalCreated {
				created2, _ = ev.Data.(orchestrator.ApprovalRecord)
				goto denySeen
			}
		case <-deadline:
			t.Fatal("timed out waiting for second approval.created")
		}
	}
denySeen:
	if _, err := approvals.ResolveContext(ctx, created2.ID, false, "tester", "nope"); err != nil {
		t.Fatalf("resolve deny: %v", err)
	}
	res2 := <-done2
	if !errors.Is(res2.err, orchestrator.ErrSSHRemoteDenied) {
		t.Fatalf("denied Call err = %v, want ErrSSHRemoteDenied", res2.err)
	}
	if runnerDeny.callCount() != 0 {
		t.Fatalf("denied call must not execute ssh")
	}
}

func TestSSHBridgeApprovalExpiryAndUnavailableRedaction(t *testing.T) {
	ctx := context.Background()
	req := baseSSHRequest()
	req.Method = "tools/call"
	req.Params = json.RawMessage(`{}`)
	runner := &fakeSSHRunner{}
	bridge := orchestrator.NewSSHBridge(orchestrator.SSHBridgeOptions{
		Approvals:   orchestrator.NewApprovalEngine(),
		Runner:      runner,
		ApprovalTTL: 60 * time.Millisecond,
	})
	if _, err := bridge.Call(ctx, req); !errors.Is(err, orchestrator.ErrApprovalExpired) {
		t.Fatalf("expired approval err = %v, want ErrApprovalExpired", err)
	}
	if runner.callCount() != 0 {
		t.Fatalf("expired approval must not run ssh")
	}

	// Use a read-only method for transport failure cases (no approval needed).
	req.Method = "ping"
	req.Params = nil

	// Unavailable host: stderr containing the lease token must be redacted in returned error.
	failRunner := &fakeSSHRunner{fn: func(_ context.Context, execReq orchestrator.SSHExecRequest) error {
		_, _ = io.WriteString(execReq.Stderr, "ssh: permission denied for token "+req.LeaseToken+"\n")
		return errors.New("exit status 255")
	}}
	failBridge := orchestrator.NewSSHBridge(orchestrator.SSHBridgeOptions{Runner: failRunner})
	_, err := failBridge.Call(ctx, req)
	if !errors.Is(err, orchestrator.ErrSSHRemoteUnavailable) {
		t.Fatalf("runner failure err = %v, want ErrSSHRemoteUnavailable", err)
	}
	if strings.Contains(err.Error(), req.LeaseToken) {
		t.Fatalf("error leaked lease token: %v", err)
	}
	if !strings.Contains(err.Error(), diag.MaskSecret(req.LeaseToken)) {
		t.Fatalf("error missing redacted marker: %v", err)
	}

	// Malformed stdout maps to ErrSSHRemoteFailed.
	badRunner := &fakeSSHRunner{fn: func(_ context.Context, execReq orchestrator.SSHExecRequest) error {
		_, _ = io.WriteString(execReq.Stdout, "not-json\n")
		return nil
	}}
	badBridge := orchestrator.NewSSHBridge(orchestrator.SSHBridgeOptions{Runner: badRunner})
	if _, err := badBridge.Call(ctx, req); !errors.Is(err, orchestrator.ErrSSHRemoteFailed) {
		t.Fatalf("malformed response err = %v, want ErrSSHRemoteFailed", err)
	}

	// Remote JSON-RPC error has token redacted from message and data.
	remoteErrRunner := &fakeSSHRunner{fn: func(_ context.Context, execReq orchestrator.SSHExecRequest) error {
		body := map[string]any{
			"jsonrpc": "2.0",
			"id":      1,
			"error": map[string]any{
				"code":    -32001,
				"message": "bad token " + req.LeaseToken,
				"data":    map[string]any{"token": req.LeaseToken},
			},
		}
		raw, _ := json.Marshal(body)
		_, _ = execReq.Stdout.Write(append(raw, '\n'))
		return nil
	}}
	remoteErrBridge := orchestrator.NewSSHBridge(orchestrator.SSHBridgeOptions{Runner: remoteErrRunner})
	resp, err := remoteErrBridge.Call(ctx, req)
	if err != nil {
		t.Fatalf("remote JSON-RPC error should return response, got err=%v", err)
	}
	if resp.RemoteError == nil || resp.RemoteError.Code != -32001 {
		t.Fatalf("missing remote error: %+v", resp)
	}
	if strings.Contains(resp.RemoteError.Message, req.LeaseToken) || strings.Contains(string(resp.RemoteError.Data), req.LeaseToken) {
		t.Fatalf("remote error leaked token: %+v data=%s", resp.RemoteError, string(resp.RemoteError.Data))
	}
}

func TestSSHBridgeRejectsLeaseTokenInMetadataFields(t *testing.T) {
	ctx := context.Background()
	req := baseSSHRequest()
	token := req.LeaseToken
	cases := []func(*orchestrator.SSHBridgeRequest){
		func(r *orchestrator.SSHBridgeRequest) { r.Host = "host-" + token },
		func(r *orchestrator.SSHBridgeRequest) { r.ThreadID = "thr-" + token },
		func(r *orchestrator.SSHBridgeRequest) { r.Method = "tools/" + token },
		func(r *orchestrator.SSHBridgeRequest) { r.IdentityFile = "/tmp/" + token + ".pem" },
	}
	for i, mutate := range cases {
		r := req
		mutate(&r)
		runner := &fakeSSHRunner{}
		bridge := orchestrator.NewSSHBridge(orchestrator.SSHBridgeOptions{Runner: runner})
		_, err := bridge.Call(ctx, r)
		if !errors.Is(err, orchestrator.ErrSSHBridgeConfig) {
			t.Fatalf("case %d err = %v, want ErrSSHBridgeConfig", i, err)
		}
		if strings.Contains(err.Error(), token) {
			t.Fatalf("case %d error leaked lease token: %v", i, err)
		}
		if runner.callCount() != 0 {
			t.Fatalf("case %d must not execute ssh", i)
		}
	}
}

func TestSSHBridgeSkipsNotificationsAndValidatesResponseID(t *testing.T) {
	ctx := context.Background()
	// Notification / wrong-id / banner lines before the matching response are skipped.
	runner := &fakeSSHRunner{fn: func(_ context.Context, execReq orchestrator.SSHExecRequest) error {
		_, _ = io.WriteString(execReq.Stdout, "remote banner\n")
		_, _ = io.WriteString(execReq.Stdout, `{"jsonrpc":"2.0","method":"notifications/message","params":{"level":"info"}}`+"\n")
		_, _ = io.WriteString(execReq.Stdout, `{"jsonrpc":"2.0","id":999,"result":{"wrong":true}}`+"\n")
		_, _ = io.WriteString(execReq.Stdout, `{"jsonrpc":"2.0","id":1,"result":{"ok":true}}`+"\n")
		return nil
	}}
	bridge := orchestrator.NewSSHBridge(orchestrator.SSHBridgeOptions{Runner: runner})
	resp, err := bridge.Call(ctx, baseSSHRequest())
	if err != nil {
		t.Fatalf("Call with notification/mismatch prefix: %v", err)
	}
	if !strings.Contains(string(resp.Result), `"ok":true`) {
		t.Fatalf("unexpected result: %s", string(resp.Result))
	}

	// Wrong-id only response fails without accepting it.
	wrongRunner := &fakeSSHRunner{fn: func(_ context.Context, execReq orchestrator.SSHExecRequest) error {
		_, _ = io.WriteString(execReq.Stdout, `{"jsonrpc":"2.0","id":999,"result":{"wrong":true}}`+"\n")
		return nil
	}}
	wrongBridge := orchestrator.NewSSHBridge(orchestrator.SSHBridgeOptions{Runner: wrongRunner})
	if _, err := wrongBridge.Call(ctx, baseSSHRequest()); !errors.Is(err, orchestrator.ErrSSHRemoteFailed) {
		t.Fatalf("wrong-id response err = %v, want ErrSSHRemoteFailed", err)
	}

	// Matching id but missing both result and error is rejected.
	emptyRunner := &fakeSSHRunner{fn: func(_ context.Context, execReq orchestrator.SSHExecRequest) error {
		_, _ = io.WriteString(execReq.Stdout, `{"jsonrpc":"2.0","id":1}`+"\n")
		return nil
	}}
	emptyBridge := orchestrator.NewSSHBridge(orchestrator.SSHBridgeOptions{Runner: emptyRunner})
	if _, err := emptyBridge.Call(ctx, baseSSHRequest()); !errors.Is(err, orchestrator.ErrSSHRemoteFailed) {
		t.Fatalf("empty result/error response err = %v, want ErrSSHRemoteFailed", err)
	}
}

func TestSSHBridgeClampsApprovalTTLOverflow(t *testing.T) {
	ctx := context.Background()
	req := baseSSHRequest()
	req.Method = "tools/call"
	req.ApprovalTTLSeconds = int(^uint(0) >> 1) // max int, previously overflowed time.Duration
	events := make(chan orchestrator.OutboundEvent, 8)
	approvals := orchestrator.NewApprovalEngine()
	runner := &fakeSSHRunner{}
	bridge := orchestrator.NewSSHBridge(orchestrator.SSHBridgeOptions{
		Approvals: approvals,
		Runner:    runner,
		OnEvent:   func(ev orchestrator.OutboundEvent) { events <- ev },
	})
	done := make(chan error, 1)
	go func() {
		_, err := bridge.Call(ctx, req)
		done <- err
	}()
	var created orchestrator.ApprovalRecord
	deadline := time.After(2 * time.Second)
	for {
		select {
		case ev := <-events:
			if ev.Event == orchestrator.EventApprovalCreated {
				created, _ = ev.Data.(orchestrator.ApprovalRecord)
				goto got
			}
		case <-deadline:
			t.Fatal("timed out waiting for approval.created")
		}
	}
got:
	ttl := created.ExpiresAt.Sub(created.CreatedAt)
	if ttl <= 0 || ttl > 30*time.Minute {
		t.Fatalf("approval TTL = %v, want clamped >0 and <=30m", ttl)
	}
	if _, err := approvals.ResolveContext(ctx, created.ID, false, "tester", "no"); err != nil {
		t.Fatalf("resolve: %v", err)
	}
	if err := <-done; !errors.Is(err, orchestrator.ErrSSHRemoteDenied) {
		t.Fatalf("Call err = %v, want ErrSSHRemoteDenied", err)
	}
}
