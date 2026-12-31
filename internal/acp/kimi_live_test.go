package acp_test

import (
	"context"
	"os"
	"path/filepath"
	"testing"
	"time"

	"oneagent/internal/acp"
)

func TestKimiACPLiveHandshake(t *testing.T) {
	if os.Getenv("ONEAGENT_SKIP_LIVE_ACP") == "1" {
		t.Skip("live ACP test skipped via ONEAGENT_SKIP_LIVE_ACP=1")
	}
	home, err := os.UserHomeDir()
	if err != nil {
		t.Skip("no home dir")
	}
	kimiBin := filepath.Join(home, ".kimi-code", "bin", "kimi")
	if _, err := os.Stat(kimiBin); err != nil {
		t.Skipf("native kimi v2 binary not found at %s", kimiBin)
	}

	ctx, cancel := context.WithTimeout(context.Background(), 12*time.Second)
	defer cancel()

	c, err := acp.Start(ctx, t.TempDir(), kimiBin, []string{"acp"}, nil, nil, nil)
	if err != nil {
		t.Fatalf("acp.Start(kimi acp): %v", err)
	}
	defer c.Close()

	initRes, err := c.Initialize(ctx)
	if err != nil {
		t.Fatalf("Initialize: %v", err)
	}
	if initRes.ProtocolVersion != 1 {
		t.Fatalf("protocolVersion = %d, want 1", initRes.ProtocolVersion)
	}

	sess, err := c.NewSession(ctx, t.TempDir(), nil)
	if err != nil {
		t.Fatalf("NewSession: %v", err)
	}
	if sess.SessionID == "" {
		t.Fatal("expected non-empty sessionId from live kimi acp")
	}
	t.Logf("live kimi acp handshake succeeded: protocolVersion=%d sessionId=%s", initRes.ProtocolVersion, sess.SessionID)
}
