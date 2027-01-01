package update

import (
	"encoding/json"
	"os"
	"path/filepath"
	"strings"
	"testing"
)

func readFixture(t *testing.T, name string) []byte {
	t.Helper()
	b, err := os.ReadFile(filepath.Join("testdata", name))
	if err != nil {
		t.Fatalf("read fixture %s: %v", name, err)
	}
	return b
}

func TestContractFixturesDecode(t *testing.T) {
	var idle Status
	if err := json.Unmarshal(readFixture(t, "contract_idle_status.json"), &idle); err != nil {
		t.Fatalf("decode idle status: %v", err)
	}
	if idle.State != "idle" || idle.Check != nil || idle.Download != nil || idle.Staged != nil || idle.LastInstall != nil || idle.Error != nil {
		t.Fatalf("unexpected idle status: %+v", idle)
	}
	if idle.Repository != DefaultRepository {
		t.Fatalf("fixture repository %q != DefaultRepository %q", idle.Repository, DefaultRepository)
	}

	var chk CheckResult
	if err := json.Unmarshal(readFixture(t, "contract_check_asset_error.json"), &chk); err != nil {
		t.Fatalf("decode asset_error check: %v", err)
	}
	if chk.Asset != nil || chk.AssetError == nil || chk.AssetError.Code != ErrCodeNoAsset || chk.ChecksumVerified || chk.PublisherVerified {
		t.Fatalf("unexpected asset_error check: %+v", chk)
	}

	var assetChk CheckResult
	if err := json.Unmarshal(readFixture(t, "contract_check_with_asset.json"), &assetChk); err != nil {
		t.Fatalf("decode asset check: %v", err)
	}
	if assetChk.Asset == nil || assetChk.AssetError != nil || assetChk.Asset.Kind != "dmg" || !assetChk.ChecksumVerified {
		t.Fatalf("unexpected asset check: %+v", assetChk)
	}

	var ready Status
	if err := json.Unmarshal(readFixture(t, "contract_ready_status.json"), &ready); err != nil {
		t.Fatalf("decode ready status: %v", err)
	}
	if ready.State != "ready" || ready.Check == nil || ready.Download == nil || ready.Staged == nil || !ready.Staged.Verified || ready.LastInstall == nil {
		t.Fatalf("unexpected ready status: %+v", ready)
	}
	if ready.Download.Percent != 100 || ready.Download.TotalBytes != 123456 {
		t.Fatalf("unexpected download status: %+v", ready.Download)
	}
	if ready.LastInstall.Message != installMsgDarwinLaunched {
		t.Fatalf("ready fixture last_install message = %q", ready.LastInstall.Message)
	}

	var withHint, withoutHint InstallResult
	if err := json.Unmarshal(readFixture(t, "contract_install_with_hint.json"), &withHint); err != nil {
		t.Fatalf("decode install with hint: %v", err)
	}
	if err := json.Unmarshal(readFixture(t, "contract_install_without_hint.json"), &withoutHint); err != nil {
		t.Fatalf("decode install without hint: %v", err)
	}
	if withHint.CommandHint == "" || withHint.Status != "staged" || !withHint.ManualInstallRequired {
		t.Fatalf("unexpected install with hint: %+v", withHint)
	}
	if withoutHint.CommandHint != "" || withoutHint.Status != "installer_launched" || withoutHint.Message != installMsgDarwinLaunched {
		t.Fatalf("unexpected install without hint: %+v", withoutHint)
	}
}

func TestContractIdleStatusGoldenKeys(t *testing.T) {
	st := Status{
		CurrentVersion: "0.1.0",
		Platform:       "darwin",
		Arch:           "arm64",
		Repository:     DefaultRepository,
		State:          "idle",
	}
	b, err := json.Marshal(st)
	if err != nil {
		t.Fatalf("marshal: %v", err)
	}
	if strings.Contains(string(b), "null") {
		t.Fatalf("idle status must not contain null: %s", b)
	}
	var m map[string]any
	if err := json.Unmarshal(b, &m); err != nil {
		t.Fatalf("unmarshal map: %v", err)
	}
	want := map[string]bool{"current_version": true, "platform": true, "arch": true, "repository": true, "state": true}
	if len(m) != len(want) {
		t.Fatalf("idle status keys = %v, want exactly %v", m, want)
	}
	for k := range want {
		if _, ok := m[k]; !ok {
			t.Fatalf("idle status missing key %q: %v", k, m)
		}
	}
}

func TestContractFieldsHaveNoNullWhenOmitted(t *testing.T) {
	c := CheckResult{
		UpdateAvailable: true,
		CurrentVersion:  "0.1.0",
		LatestVersion:   "0.2.0",
		LatestTag:       "v0.2.0",
		AssetError:      &ErrorInfo{Code: ErrCodeNoAsset, Message: "none"},
		CheckedAt:       "2027-01-01T00:00:00Z",
	}
	b, _ := json.Marshal(c)
	if strings.Contains(string(b), "\"asset\"") || strings.Contains(string(b), "null") {
		t.Fatalf("absent asset must be omitted, got %s", b)
	}
	if !strings.Contains(string(b), `"asset_error"`) {
		t.Fatalf("asset_error missing: %s", b)
	}
}

func TestDefaultCacheDirWindowsUnvirtualized(t *testing.T) {
	home := t.TempDir()
	t.Setenv("HOME", home)
	t.Setenv("ONEAGENT_DATA_DIR", "")
	got := DefaultCacheDir("windows", "/data")
	want := filepath.Join(home, dotDirName, "updates")
	if got != want {
		// os.UserHomeDir may use USERPROFILE on some platforms; only assert structure.
		if !strings.HasSuffix(got, filepath.Join(dotDirName, "updates")) {
			t.Fatalf("DefaultCacheDir(windows) = %q, want suffix %q", got, filepath.Join(dotDirName, "updates"))
		}
	}
	if got := DefaultCacheDir("linux", "/data"); got != filepath.Join("/data", "updates") {
		t.Fatalf("DefaultCacheDir(linux) = %q", got)
	}
}

func TestDefaultCacheDirWindowsHonorsDataDirOverride(t *testing.T) {
	t.Setenv("HOME", t.TempDir())
	t.Setenv("ONEAGENT_DATA_DIR", "/override/data")
	if got, want := DefaultCacheDir("windows", "/override/data"), filepath.Join("/override/data", "updates"); got != want {
		t.Fatalf("DefaultCacheDir(windows override) = %q, want %q", got, want)
	}
	if got, want := DefaultCacheDir("windows", ""), ""; got != want {
		t.Fatalf("DefaultCacheDir(windows empty override) = %q, want empty", got)
	}
}
