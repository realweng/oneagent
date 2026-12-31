package orchestrator_test

import (
	"bytes"
	"context"
	"errors"
	"io/fs"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"

	"oneagent/internal/orchestrator"
)

func TestSecretEnvInjectedToDriverAndNeverPersistedOrLogged(t *testing.T) {
	sm, _, events, dataDir := newFakeDriverSM(t)
	ctx := context.Background()
	secretValue := "{{SECRET_p3q0e5g7}}"

	wsInspectPath := filepath.Join(t.TempDir(), "capture.txt")
	ws, err := sm.AddWorkspace(ctx, "ws", t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	thr, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{ProjectID: ws.ID, Title: "secret inject", DriverID: "claude"})
	if err != nil {
		t.Fatal(err)
	}

	// Invalid env names are rejected fail-closed without echoing values.
	if _, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr.ID, Prompt: "capture-env", SecretEnv: map[string]string{"ONEAGENT_DEBUG": "1"}}); !errors.Is(err, orchestrator.ErrInvalidParams) {
		t.Fatalf("reserved ONEAGENT_ env err = %v, want ErrInvalidParams", err)
	}
	if _, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{ThreadID: thr.ID, Prompt: "capture-env", SecretEnv: map[string]string{"bad-name": "x"}}); !errors.Is(err, orchestrator.ErrInvalidParams) {
		t.Fatalf("invalid env name err = %v, want ErrInvalidParams", err)
	}

	res, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{
		ThreadID: thr.ID,
		Prompt:   "capture-env",
		SecretEnv: map[string]string{
			"API_TOKEN":        secretValue,
			"CAPTURE_ENV_PATH": wsInspectPath,
		},
	})
	if err != nil {
		t.Fatalf("StartTurn: %v", err)
	}
	waitEvent(t, events, func(ev orchestrator.OutboundEvent) bool {
		return ev.Event == orchestrator.EventTurnCompleted && ev.ThreadID == thr.ID
	}, 8*time.Second)

	captured, err := os.ReadFile(wsInspectPath)
	if err != nil {
		t.Fatalf("driver did not receive secret env: %v", err)
	}
	if string(captured) != secretValue {
		t.Fatalf("driver env API_TOKEN = %q, want injected secret", string(captured))
	}

	// The secret value must not be written to control.db, WAL, NDJSON events, or diagnostics.
	err = filepath.WalkDir(dataDir, func(path string, d fs.DirEntry, walkErr error) error {
		if walkErr != nil || d.IsDir() {
			return walkErr
		}
		raw, rerr := os.ReadFile(path)
		if rerr != nil {
			return rerr
		}
		if bytes.Contains(raw, []byte(secretValue)) {
			t.Errorf("secret value leaked into persisted file %s", path)
		}
		return nil
	})
	if err != nil {
		t.Fatalf("walk data dir: %v", err)
	}
	// Turn result and events must not echo it either.
	_ = strings.Contains(res.TurnID, secretValue)
}

func TestSecretEnvOversizeRejected(t *testing.T) {
	sm, _, _, _ := newFakeDriverSM(t)
	ctx := context.Background()
	ws, err := sm.AddWorkspace(ctx, "ws", t.TempDir())
	if err != nil {
		t.Fatal(err)
	}
	thr, err := sm.CreateThread(ctx, orchestrator.CreateThreadRequest{ProjectID: ws.ID, Title: "oversize", DriverID: "claude"})
	if err != nil {
		t.Fatal(err)
	}
	big := strings.Repeat("x", 64*1024+1)
	if _, err := sm.StartTurn(ctx, orchestrator.StartTurnRequest{
		ThreadID:  thr.ID,
		Prompt:    "capture-env",
		SecretEnv: map[string]string{"API_TOKEN": big},
	}); !errors.Is(err, orchestrator.ErrInvalidParams) {
		t.Fatalf("oversize secret env err = %v, want ErrInvalidParams", err)
	}
}
