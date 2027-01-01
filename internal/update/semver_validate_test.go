package update

import (
	"bytes"
	"context"
	"strings"
	"testing"
)

func TestSemverParseAndCompare(t *testing.T) {
	valid := []string{"0.1.0", "v0.2.0", "1.2.3-alpha.1", "1.0.0-0.3.7", "1.0.0+build.5", "v2.0.0-rc.1+sha.abc"}
	for _, tag := range valid {
		if _, err := ParseTag(tag); err != nil {
			t.Fatalf("ParseTag(%q) unexpected error: %v", tag, err)
		}
	}
	invalid := []string{"", "v", "1", "1.2", "1.2", "v1.2.03", "1.2.3-01", "1.2.3-", "1.2.3+", "1.2.3-..", "1.2.3-alpha..1", "../1.2.3", "v1.2.3/evil", "v1.2.3 ", "v1.2.3~rc1"}
	for _, tag := range invalid {
		if _, err := ParseTag(tag); err == nil {
			t.Fatalf("ParseTag(%q) expected error", tag)
		}
	}
	cases := []struct {
		a, b string
		want int
	}{
		{"1.0.0", "1.0.0", 0},
		{"1.0.0", "1.0.1", -1},
		{"1.10.0", "1.2.0", 1},
		{"1.0.0-alpha", "1.0.0", -1},
		{"1.0.0-alpha", "1.0.0-alpha.1", -1},
		{"1.0.0-alpha.1", "1.0.0-alpha.beta", -1},
		{"1.0.0-beta", "1.0.0-beta.2", -1},
		{"1.0.0-beta.2", "1.0.0-beta.11", -1},
		{"1.0.0-rc.1", "1.0.0", -1},
		{"0.1.0-dev", "0.1.0", -1},
		{"0.1.0", "0.2.0", -1},
		{"2.0.0+abc", "2.0.0+def", 0},
	}
	for _, tc := range cases {
		a, err := ParseTag(tc.a)
		if err != nil {
			t.Fatalf("parse %q: %v", tc.a, err)
		}
		b, err := ParseTag(tc.b)
		if err != nil {
			t.Fatalf("parse %q: %v", tc.b, err)
		}
		if got := CompareVersions(a, b); got != tc.want {
			t.Fatalf("CompareVersions(%q,%q)=%d want %d", tc.a, tc.b, got, tc.want)
		}
	}
}

func TestCurrentVersionFailClosed(t *testing.T) {
	ft := &fakeTransport{}
	svc := newTestService(t, Options{CurrentVersion: "not-a-version", Transport: ft, Platform: "darwin", Arch: "arm64"})
	_, err := svc.Check(context.Background(), CheckParams{})
	if err == nil || CodeOf(err) != ErrCodeCheckFailed {
		t.Fatalf("expected check failed for invalid current version, got %v", err)
	}
	if ft.hitCount("api.github.com") != 0 {
		t.Fatalf("invalid current version must not contact network")
	}
	if st := svc.Status(); st.State != "error" || st.Error == nil || st.Error.Code != ErrCodeCheckFailed {
		t.Fatalf("unexpected status: %+v", st)
	}
}

func TestAssetSelectionRealReleaseNames(t *testing.T) {
	cases := []struct {
		platform, arch, linuxKind string
		tag, version              string
		wantName, wantKind        string
	}{
		{"linux", "amd64", "deb", "v0.2.0", "0.2.0", packageName + "_0.2.0-1_amd64.deb", "deb"},
		{"linux", "arm64", "deb", "v0.2.0-rc.1", "0.2.0-rc.1", packageName + "_0.2.0~rc.1-1_arm64.deb", "deb"},
		{"linux", "amd64", "rpm", "v0.2.0", "0.2.0", packageName + "-0.2.0-1.x86_64.rpm", "rpm"},
		{"linux", "arm64", "rpm", "v0.2.0-rc.1", "0.2.0~rc.1", packageName + "-0.2.0~rc.1-1.aarch64.rpm", "rpm"},
		{"windows", "amd64", "", "v0.2.0", "0.2.0", productName + "-0.2.0-windows-x64.msix", "msix"},
		{"windows", "arm64", "", "v0.2.0", "0.2.0", productName + "-0.2.0-windows-arm64.msix", "msix"},
		{"darwin", "arm64", "", "v0.2.0", "0.2.0", productName + "-0.2.0-macos-arm64.dmg", "dmg"},
		{"darwin", "amd64", "", "v0.2.0-rc.1", "0.2.0-rc.1", productName + "-0.2.0-rc.1-macos-x86_64.dmg", "dmg"},
	}
	for _, tc := range cases {
		// For Linux, version must match tag stripped of v with ~ substitution handled by helper.
		ver := tc.version
		if strings.HasPrefix(tc.tag, "v") {
			ver = strings.TrimPrefix(tc.tag, "v")
		}
		gotName, gotKind, err := expectedAssetName(tc.tag, ver, tc.platform, tc.arch, tc.linuxKind)
		if err != nil {
			t.Fatalf("expectedAssetName(%+v): %v", tc, err)
		}
		// Normalize expected prerelease version for Linux ~ transform.
		want := tc.wantName
		if tc.linuxKind != "" {
			want = strings.ReplaceAll(want, "0.2.0-rc.1", "0.2.0~rc.1")
		}
		if gotName != want || gotKind != tc.wantKind {
			t.Fatalf("got (%q,%q) want (%q,%q)", gotName, gotKind, want, tc.wantKind)
		}
		if kind, ok := assetKindForName(gotName); !ok || kind != gotKind {
			t.Fatalf("assetKindForName(%q)=(%q,%v), want %q", gotName, kind, ok, gotKind)
		}
	}
}

func TestAssetNameValidationAndAmbiguity(t *testing.T) {
	bad := []string{"", ".hidden", "name.", "a/b", `a\b`, "CON", "nul.msix", "COM1.deb", strings.Repeat("a", 256), "evil%.msix", "a..b.deb"}
	for _, name := range bad {
		if err := validateAssetName(name); err == nil {
			t.Fatalf("validateAssetName(%q) expected rejection", name)
		}
	}
	good := []string{packageName + "_0.2.0-1_amd64.deb", productName + "-0.2.0-macos-arm64.dmg", "SHA256SUMS.txt"}
	for _, name := range good {
		if err := validateAssetName(name); err != nil {
			t.Fatalf("validateAssetName(%q) unexpected error: %v", name, err)
		}
	}
	if _, _, err := expectedAssetName("v0.2.0", "0.2.0", "plan9", "amd64", ""); err == nil || CodeOf(err) != ErrCodeUnsupported {
		t.Fatalf("expected unsupported platform, got %v", err)
	}
}

func TestChecksumParserStrict(t *testing.T) {
	digestA := bytes.Repeat([]byte{0xab}, 32)
	digestB := bytes.Repeat([]byte{0xcd}, 32)
	good := []byte(strings.Repeat("ab", 32) + "  asset-one.dmg\r\n" + strings.Repeat("cd", 32) + " *asset-two.deb\n")
	got, err := parseChecksums(good)
	if err != nil {
		t.Fatalf("parseChecksums good: %v", err)
	}
	if !bytes.Equal(got["asset-one.dmg"], digestA) || !bytes.Equal(got["asset-two.deb"], digestB) {
		t.Fatalf("parsed digests mismatch: %+v", got)
	}
	valid := strings.Repeat("ab", 32)
	bad := [][]byte{
		[]byte("short  asset.dmg\n"),
		[]byte(valid + " asset.dmg\n"), // single space is not sha256sum text/binary form
		[]byte(valid + "  ../asset.dmg\n"),
		[]byte(valid + "  ./asset.dmg\n" + valid + "  asset.dmg\n"),
		[]byte(valid + "  ASSET.dmg\n" + valid + "  asset.dmg\n"),
		[]byte(valid + "  CON\n"),
		[]byte(strings.Repeat("a", 5000) + "\n"),
		[]byte("\\" + valid + "  asset.dmg\n"),
		[]byte("\n"),
	}
	for i, b := range bad {
		if _, err := parseChecksums(b); err == nil {
			t.Fatalf("bad checksum case %d accepted", i)
		}
	}
	// Normalized ./ duplicate on first occurrence is accepted and stripped.
	ok, err := parseChecksums([]byte(valid + "  ./asset.dmg\n"))
	if err != nil || !bytes.Equal(ok["asset.dmg"], digestA) {
		t.Fatalf("./ normalization failed: %v %+v", err, ok)
	}
}

func TestSanitizeText(t *testing.T) {
	in := "\x1b[31mhello\x1b[0m\r\nworld\u202eevil\x00\tkeep"
	out := sanitizeText(in, 100)
	if strings.Contains(out, "\x1b") || strings.ContainsAny(out, "\x00\u202e\r") {
		t.Fatalf("sanitized output still contains unsafe controls: %q", out)
	}
	if !strings.Contains(out, "hello") || !strings.Contains(out, "world") || !strings.Contains(out, "keep") {
		t.Fatalf("sanitized output lost text: %q", out)
	}
	if got := sanitizeText(strings.Repeat("é", 10), 5); len(got) > 5 {
		t.Fatalf("truncate exceeded bytes: %d", len(got))
	}
}

func TestPOSIXShellQuote(t *testing.T) {
	in := `/tmp/up dates/it's $(touch x) ` + "`id`" + ` "q".deb`
	q := posixShellQuote(in)
	if !strings.HasPrefix(q, "'") || !strings.HasSuffix(q, "'") {
		t.Fatalf("not single quoted: %s", q)
	}
	if strings.Count(q, "'\\''") != 1 {
		t.Fatalf("single quote not escaped: %s", q)
	}
}
