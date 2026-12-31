package claude_test

import (
	"bytes"
	"context"
	"encoding/json"
	"slices"
	"strings"
	"testing"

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
