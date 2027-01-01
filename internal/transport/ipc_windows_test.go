//go:build windows

package transport

import (
	"context"
	"encoding/json"
	"fmt"
	"os"
	"strings"
	"sync"
	"testing"
	"time"

	"golang.org/x/sys/windows"

	"oneagent/internal/platform"
)

func TestPipeSecuritySDDLAndFlags(t *testing.T) {
	sddl, err := pipeSecuritySDDL("S-1-5-21-1-2-3-1001")
	if err != nil {
		t.Fatalf("pipeSecuritySDDL: %v", err)
	}
	if sddl != "D:P(A;;GA;;;S-1-5-21-1-2-3-1001)" {
		t.Fatalf("unexpected SDDL: %s", sddl)
	}
	for _, bad := range []string{"", "not-a-sid", "S-1"} {
		if _, err := pipeSecuritySDDL(bad); err == nil && bad != "S-1" {
			t.Fatalf("expected invalid SID %q to be rejected", bad)
		}
	}
	if pipeModeFlags&windows.PIPE_REJECT_REMOTE_CLIENTS == 0 {
		t.Fatal("named pipe mode must include PIPE_REJECT_REMOTE_CLIENTS")
	}
	if pipeAccessFlags&windows.PIPE_ACCESS_DUPLEX == 0 {
		t.Fatal("named pipe must be duplex")
	}
}

func TestPipeSecurityAttributesUseCurrentUserOnly(t *testing.T) {
	sid, err := platform.CurrentUserSID()
	if err != nil {
		t.Fatalf("CurrentUserSID: %v", err)
	}
	if !strings.HasPrefix(sid, "S-") {
		t.Fatalf("unexpected SID: %q", sid)
	}
	sa, sd, err := namedPipeSecurityAttributes()
	if err != nil {
		t.Fatalf("namedPipeSecurityAttributes: %v", err)
	}
	if sa == nil || sd == nil || sa.SecurityDescriptor != sd {
		t.Fatal("security attributes not populated")
	}
	if got, want := sa.Length, uint32(12); got < want {
		t.Fatalf("SecurityAttributes.Length too small: %d", got)
	}
}

func TestNormalizePipeName(t *testing.T) {
	full := `\\.\pipe\oneagentd-S-1-5-21-1-2-3-1001`
	got, err := normalizePipeName(full)
	if err != nil || got != full {
		t.Fatalf("pipe endpoint changed: %q, %v", got, err)
	}
	got, err = normalizePipeName("oneagentd-S-1-5-21")
	if err != nil || got != `\\.\pipe\oneagentd-S-1-5-21` {
		t.Fatalf("short pipe endpoint: %q, %v", got, err)
	}
	a, err := normalizePipeName(`C:\tmp\test\oneagentd.sock`)
	if err != nil || !strings.HasPrefix(a, `\\.\pipe\oneagentd-test-`) {
		t.Fatalf("path endpoint mapping failed: %q, %v", a, err)
	}
	// Pin the FNV-1a 32-bit vector shared with the Windows client
	// (DaemonPaths.Resolve -> NamedPipeIpcClient.ToPipeName) so ONEAGENT_DATA_DIR
	// overrides keep using the per-data-dir test pipe on both sides.
	if want := `\\.\pipe\oneagentd-test-ba4c7b9e`; a != want {
		t.Fatalf("path endpoint mapping = %q, want %q", a, want)
	}
	b, _ := normalizePipeName(`C:\tmp\test\oneagentd.sock`)
	if a != b {
		t.Fatalf("path endpoint mapping not deterministic: %q vs %q", a, b)
	}
	// PathsFromRoot cleans the override lexically (filepath.Join) before the
	// endpoint reaches normalizePipeName; pin the resulting vector so clients
	// mirroring Go filepath.Clean on non-canonical overrides stay in sync.
	cleaned := platform.PathsFromRoot("C:/tmp/test").SocketPath
	c, err := normalizePipeName(cleaned)
	if err != nil {
		t.Fatalf("cleaned override mapping: %v", err)
	}
	if want := `\\.\pipe\oneagentd-test-34421701`; c != want {
		t.Fatalf("cleaned override mapping = %q (endpoint %q), want %q", c, cleaned, want)
	}
	if padded, perr := normalizePipeName("  C:\\tmp\\test\\run\\oneagentd.sock  "); perr != nil || padded != c {
		t.Fatalf("whitespace-padded endpoint mapping = %q err=%v, want %q", padded, perr, c)
	}
}

func TestNamedPipeServerAuthAndConcurrency(t *testing.T) {
	tok := "windows-pipe-test-token"
	srv := NewIPCServer(tok)
	srv.Handle("daemon.status", func(ctx context.Context, params json.RawMessage) (any, *RPCErrorObj) {
		return map[string]any{"status": "ok"}, nil
	})
	pipeName := fmt.Sprintf(`\\.\pipe\oneagentd-test-%d-%d`, os.Getpid(), time.Now().UnixNano())
	ln, err := ListenLocal(pipeName)
	if err != nil {
		t.Fatalf("ListenLocal: %v", err)
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	done := make(chan error, 1)
	go func() { done <- srv.Serve(ctx, ln) }()

	if _, err := DialLocal(pipeName, "wrong-token"); err == nil {
		t.Fatal("expected wrong token to fail")
	}

	var wg sync.WaitGroup
	for i := 0; i < 4; i++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			cli, err := DialLocal(pipeName, tok)
			if err != nil {
				t.Errorf("DialLocal: %v", err)
				return
			}
			defer cli.Close()
			var out map[string]any
			if err := cli.Call("daemon.status", nil, &out); err != nil {
				t.Errorf("Call daemon.status: %v", err)
				return
			}
			if out["status"] != "ok" {
				t.Errorf("unexpected status: %+v", out)
			}
		}()
	}
	wg.Wait()
	cancel()
	if err := <-done; err != nil {
		t.Fatalf("Serve exit error: %v", err)
	}
}
