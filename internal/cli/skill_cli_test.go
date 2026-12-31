package cli_test

import (
	"bytes"
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"

	"oneagent/internal/cli"
	"oneagent/internal/orchestrator"
)

func TestSkillCLILockVerifyStatus(t *testing.T) {
	ws := t.TempDir()
	skillDir := filepath.Join(ws, ".oneagent", "skills", "alpha")
	if err := os.MkdirAll(skillDir, 0o755); err != nil {
		t.Fatal(err)
	}
	skillFile := filepath.Join(skillDir, "SKILL.md")
	if err := os.WriteFile(skillFile, []byte("# Alpha\n"), 0o644); err != nil {
		t.Fatal(err)
	}

	var out, errBuf bytes.Buffer
	code := cli.ExecuteWithIO([]string{"skill", "lock", "--workspace", ws}, strings.NewReader(""), &out, &errBuf)
	if code != 0 {
		t.Fatalf("skill lock code=%d stderr=%s", code, errBuf.String())
	}
	var lock orchestrator.SkillLock
	if err := json.Unmarshal(out.Bytes(), &lock); err != nil {
		t.Fatalf("skill lock output JSON: %v (%s)", err, out.String())
	}
	if lock.Version != 1 || len(lock.Files) != 1 || lock.Files[0].Path != ".oneagent/skills/alpha/SKILL.md" {
		t.Fatalf("unexpected lock output: %+v", lock)
	}
	if _, err := os.Stat(filepath.Join(ws, orchestrator.SkillLockFilename)); err != nil {
		t.Fatalf("skills.lock.json missing: %v", err)
	}

	out.Reset()
	errBuf.Reset()
	code = cli.ExecuteWithIO([]string{"skill", "verify", "--workspace", ws}, strings.NewReader(""), &out, &errBuf)
	if code != 0 {
		t.Fatalf("skill verify code=%d stderr=%s", code, errBuf.String())
	}
	var state orchestrator.SkillLockState
	if err := json.Unmarshal(out.Bytes(), &state); err != nil || !state.Valid || state.FileCount != 1 {
		t.Fatalf("verify output = %s err=%v", out.String(), err)
	}

	// Drift blocks with ERR_SKILL_HASH_MISMATCH.
	if err := os.WriteFile(skillFile, []byte("# Alpha tampered\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	out.Reset()
	errBuf.Reset()
	code = cli.ExecuteWithIO([]string{"skill", "verify", "--workspace", ws}, strings.NewReader(""), &out, &errBuf)
	if code == 0 || !strings.Contains(errBuf.String(), "ERR_SKILL_HASH_MISMATCH") {
		t.Fatalf("verify drift code=%d stderr=%q", code, errBuf.String())
	}

	out.Reset()
	errBuf.Reset()
	code = cli.ExecuteWithIO([]string{"skill", "status", "--workspace", ws}, strings.NewReader(""), &out, &errBuf)
	if code != 0 {
		t.Fatalf("skill status code=%d stderr=%s", code, errBuf.String())
	}
	state = orchestrator.SkillLockState{}
	if err := json.Unmarshal(out.Bytes(), &state); err != nil {
		t.Fatalf("status JSON: %v", err)
	}
	if state.Valid || !state.Locked || len(state.DriftFiles) != 1 {
		t.Fatalf("unexpected drift status: %+v", state)
	}

	// Re-locking restores a clean verification.
	out.Reset()
	errBuf.Reset()
	if code := cli.ExecuteWithIO([]string{"skill", "lock", "--workspace", ws}, strings.NewReader(""), &out, &errBuf); code != 0 {
		t.Fatalf("relock code=%d stderr=%s", code, errBuf.String())
	}
	out.Reset()
	errBuf.Reset()
	if code := cli.ExecuteWithIO([]string{"skill", "verify", "--workspace", ws}, strings.NewReader(""), &out, &errBuf); code != 0 {
		t.Fatalf("verify after relock code=%d stderr=%s", code, errBuf.String())
	}
}

func TestSkillCLIVerifyUnlockedWorkspaceReportsNotLocked(t *testing.T) {
	ws := t.TempDir()
	var out, errBuf bytes.Buffer
	code := cli.ExecuteWithIO([]string{"skill", "verify", "--workspace", ws}, strings.NewReader(""), &out, &errBuf)
	if code != 0 {
		t.Fatalf("verify unlocked code=%d stderr=%s", code, errBuf.String())
	}
	var state orchestrator.SkillLockState
	if err := json.Unmarshal(out.Bytes(), &state); err != nil {
		t.Fatalf("verify unlocked JSON: %v (%s)", err, out.String())
	}
	if state.Locked || !state.Valid || state.FileCount != 0 {
		t.Fatalf("unexpected unlocked status: %+v", state)
	}
}

func TestSkillCLIHelpMissingFlagAndCustomLock(t *testing.T) {
	var out, errBuf bytes.Buffer
	if code := cli.ExecuteWithIO([]string{"skill", "--help"}, strings.NewReader(""), &out, &errBuf); code != 0 || !strings.Contains(out.String(), "Usage: oneagent skill") {
		t.Fatalf("skill --help code=%d out=%q err=%q", code, out.String(), errBuf.String())
	}
	out.Reset()
	errBuf.Reset()
	if code := cli.ExecuteWithIO([]string{"skill", "status", "--workspace"}, strings.NewReader(""), &out, &errBuf); code != 2 || !strings.Contains(errBuf.String(), "requires a value") {
		t.Fatalf("trailing --workspace code=%d stderr=%q", code, errBuf.String())
	}

	ws := t.TempDir()
	skillDir := filepath.Join(ws, ".oneagent", "skills", "alpha")
	if err := os.MkdirAll(skillDir, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(skillDir, "SKILL.md"), []byte("# Alpha\n"), 0o644); err != nil {
		t.Fatal(err)
	}
	out.Reset()
	errBuf.Reset()
	if code := cli.ExecuteWithIO([]string{"skill", "lock", "--workspace", ws, "--lock", "custom.lock.json"}, strings.NewReader(""), &out, &errBuf); code != 0 {
		t.Fatalf("custom lock code=%d stderr=%s", code, errBuf.String())
	}
	out.Reset()
	errBuf.Reset()
	if code := cli.ExecuteWithIO([]string{"skill", "verify", "--workspace", ws, "--lock", "custom.lock.json"}, strings.NewReader(""), &out, &errBuf); code != 0 {
		t.Fatalf("custom verify code=%d stderr=%s", code, errBuf.String())
	}
	var state orchestrator.SkillLockState
	if err := json.Unmarshal(out.Bytes(), &state); err != nil {
		t.Fatalf("custom verify JSON: %v (%s)", err, out.String())
	}
	if !state.Valid || !state.Locked || !strings.HasSuffix(state.LockPath, "custom.lock.json") {
		t.Fatalf("custom lock status = %+v", state)
	}
}
