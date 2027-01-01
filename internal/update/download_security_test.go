package update

import (
	"context"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func TestInitialURLValidationMatrix(t *testing.T) {
	repo := DefaultRepository
	tag := "v0.2.0"
	name := productName + "-0.2.0-macos-arm64.dmg"
	good := assetDownloadURL(tag, name)
	if _, err := validateAssetInitialURL(good, repo, tag, name); err != nil {
		t.Fatalf("valid asset URL rejected: %v", err)
	}
	bad := []string{
		"http://github.com/" + repo + "/releases/download/" + tag + "/" + name,
		"https://user:pass@github.com/" + repo + "/releases/download/" + tag + "/" + name,
		"https://github.com:8443/" + repo + "/releases/download/" + tag + "/" + name,
		"https://github.com./" + repo + "/releases/download/" + tag + "/" + name,
		"https://GitHub.com/" + repo + "/releases/download/" + tag + "/" + name,
		"https://github.com.evil.example/" + repo + "/releases/download/" + tag + "/" + name,
		"https://127.0.0.1/" + repo + "/releases/download/" + tag + "/" + name,
		good + "?download=1",
		good + "#frag",
		good + "/..",
		strings.Replace(good, "/releases/download/", "/releases//download/", 1),
		"https://github.com/other/repo/releases/download/" + tag + "/" + name,
		"https://github.com/" + repo + "/releases/download/v0.3.0/" + name,
		"https://github.com/" + repo + "/releases/download/" + tag + "/other.dmg",
		"https://github.com/" + repo + "/releases/download/" + tag + "/../" + name,
		"https://github.com/" + repo + "/releases/download/" + tag + "/" + name + "%20",
	}
	for _, raw := range bad {
		if _, err := validateAssetInitialURL(raw, repo, tag, name); err == nil {
			t.Errorf("invalid asset URL accepted: %s", raw)
		}
	}
	if got := validateReleaseHTMLURL(releaseHTMLURL(tag), repo, tag); got != releaseHTMLURL(tag) {
		t.Fatalf("valid release URL rejected: %q", got)
	}
	badRelease := []string{
		"http://github.com/" + repo + "/releases/tag/" + tag,
		"https://user@github.com/" + repo + "/releases/tag/" + tag,
		"https://github.com:8443/" + repo + "/releases/tag/" + tag,
		"https://github.com./" + repo + "/releases/tag/" + tag,
		"https://github.com.evil.example/" + repo + "/releases/tag/" + tag,
		releaseHTMLURL(tag) + "?x=1",
		releaseHTMLURL(tag) + "#x",
		releaseHTMLURL(tag) + "/extra",
		"https://github.com/" + repo + "/releases/tag/v0.3.0",
		"https://github.com/" + repo + "/releases/tag/" + tag + "%2F",
	}
	for _, raw := range badRelease {
		if got := validateReleaseHTMLURL(raw, repo, tag); got != "" {
			t.Errorf("invalid release URL accepted: %s -> %q", raw, got)
		}
	}
}

func TestAssetRedirectAllowlist(t *testing.T) {
	okURLs := []string{
		"https://github.com/" + DefaultRepository + "/releases/download/v0.2.0/x.dmg",
		"https://objects.githubusercontent.com/some/path?sig=abc&expires=1",
		"https://release-assets.githubusercontent.com/path",
		"https://foo.bar.githubusercontent.com/path",
	}
	for _, raw := range okURLs {
		u, err := url.Parse(raw)
		if err != nil {
			t.Fatalf("parse %s: %v", raw, err)
		}
		if err := validateAssetRedirectURL(u); err != nil {
			t.Errorf("valid asset redirect rejected %s: %v", raw, err)
		}
	}
	badURLs := []string{
		"http://objects.githubusercontent.com/path",
		"https://api.github.com/repos/x",
		"https://evilgithubusercontent.com/path",
		"https://.githubusercontent.com/path",
		"https://githubusercontent.com/path",
		"https://github.com.evil.example/path",
		"https://github.com./path",
		"https://github.com:8443/path",
		"https://user:pass@github.com/path",
		"https://127.0.0.1/path",
		"https://[::1]/path",
		"https://GitHub.com/path",
		"https://github.com/path%2Fencoded",
		"https://github.com./path#frag",
	}
	for _, raw := range badURLs {
		u, err := url.Parse(raw)
		if err != nil {
			t.Fatalf("parse %s: %v", raw, err)
		}
		if err := validateAssetRedirectURL(u); err == nil {
			t.Errorf("invalid asset redirect accepted: %s", raw)
		}
	}
}

func TestDownloadRedirectMatrix(t *testing.T) {
	data := []byte("redirect-asset-data")
	assetPath := "/" + DefaultRepository + "/releases/download/v0.2.0/" + productName + "-0.2.0-macos-arm64.dmg"

	t.Run("allowed githubusercontent redirect", func(t *testing.T) {
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
		target := "https://objects.githubusercontent.com/signed/asset?sig=1"
		h.setAssetResp(func(*http.Request) (*http.Response, error) {
			return resp(302, nil, map[string]string{"Location": target}), nil
		})
		h.setExtra(func(req *http.Request) (*http.Response, bool) {
			if req.URL.String() == target {
				return resp(200, data, nil), true
			}
			return nil, false
		})
		svc := h.newService(t)
		if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
			t.Fatalf("Check: %v", err)
		}
		if _, err := svc.StartDownload(); err != nil {
			t.Fatalf("StartDownload: %v", err)
		}
		st := waitDownloadTerminal(t, svc)
		if st.State != "ready" || st.Staged == nil || st.Error != nil {
			t.Fatalf("allowed redirect failed: %+v", st)
		}
		if h.dt.hitCount("objects.githubusercontent.com") != 1 {
			t.Fatalf("expected one hit on redirect host, got %d", h.dt.hitCount("objects.githubusercontent.com"))
		}
	})

	disallowed := []string{
		"http://github.com" + assetPath,
		"https://user:pass@github.com" + assetPath,
		"https://github.com:8443" + assetPath,
		"https://github.com." + assetPath,
		"https://github.com.evil.example" + assetPath,
		"https://evilgithubusercontent.com" + assetPath,
		"https://evil.example" + assetPath,
		"https://api.github.com/repos/" + DefaultRepository + "/releases/latest",
		"https://127.0.0.1" + assetPath,
		"https://[::1]" + assetPath,
		"https://github.com" + assetPath + "%2Fencoded",
	}
	for _, target := range disallowed {
		t.Run("rejected "+target, func(t *testing.T) {
			h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
			cacheDir := t.TempDir()
			h.setAssetResp(func(*http.Request) (*http.Response, error) {
				return resp(302, nil, map[string]string{"Location": target}), nil
			})
			svc := h.newService(t, func(o *Options) { o.CacheDir = cacheDir })
			if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
				t.Fatalf("Check: %v", err)
			}
			before := len(h.requestSnapshot())
			if _, err := svc.StartDownload(); err != nil {
				t.Fatalf("StartDownload: %v", err)
			}
			st := waitDownloadTerminal(t, svc)
			if st.State != "error" || st.Error == nil || st.Error.Code != ErrCodeDownloadFailed || st.Download == nil || st.Download.State != "failed" {
				t.Fatalf("expected download failure for redirect %s: %+v", target, st)
			}
			reqs := h.requestSnapshot()[before:]
			if len(reqs) != 1 || reqs[0] != assetDownloadURL("v0.2.0", h.assetName) {
				t.Fatalf("disallowed redirect target was contacted: %v", reqs)
			}
			assertNoArtifacts(t, cacheDir, "v0.2.0", h.assetName)
		})
	}

	t.Run("redirect hop limit", func(t *testing.T) {
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
		cacheDir := t.TempDir()
		base := "https://objects.githubusercontent.com/hop/"
		h.setAssetResp(func(*http.Request) (*http.Response, error) {
			return resp(302, nil, map[string]string{"Location": base + "0"}), nil
		})
		h.setExtra(func(req *http.Request) (*http.Response, bool) {
			if strings.HasPrefix(req.URL.String(), base) {
				return resp(302, nil, map[string]string{"Location": base + "next"}), true
			}
			return nil, false
		})
		svc := h.newService(t, func(o *Options) { o.CacheDir = cacheDir })
		if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
			t.Fatalf("Check: %v", err)
		}
		if _, err := svc.StartDownload(); err != nil {
			t.Fatalf("StartDownload: %v", err)
		}
		st := waitDownloadTerminal(t, svc)
		if st.State != "error" || st.Error == nil || st.Error.Code != ErrCodeDownloadFailed {
			t.Fatalf("expected redirect limit failure: %+v", st)
		}
		if hits := h.dt.hitCount("objects.githubusercontent.com"); hits > MaxRedirects {
			t.Fatalf("followed too many redirect hops: %d", hits)
		}
		assertNoArtifacts(t, cacheDir, "v0.2.0", h.assetName)
	})

	t.Run("checksum redirect allowed to asset host", func(t *testing.T) {
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
		target := "https://objects.githubusercontent.com/sums/SHA256SUMS.txt"
		h.setSumResp(func(*http.Request) (*http.Response, error) {
			return resp(302, nil, map[string]string{"Location": target}), nil
		})
		h.setExtra(func(req *http.Request) (*http.Response, bool) {
			if req.URL.String() == target {
				return resp(200, h.checksum, nil), true
			}
			return nil, false
		})
		svc := h.newService(t)
		res, err := svc.Check(context.Background(), CheckParams{})
		if err != nil {
			t.Fatalf("Check with allowed checksum redirect: %v", err)
		}
		if res.Asset == nil || !res.ChecksumVerified {
			t.Fatalf("checksum redirect result: %+v", res)
		}
	})

	checksumBad := []string{
		"http://api.github.com/repos/" + DefaultRepository + "/releases/latest",
		apiURL("/releases?per_page=30"),
		"https://evil.example/SHA256SUMS.txt",
		"https://user:pass@github.com/" + DefaultRepository + "/releases/download/v0.2.0/SHA256SUMS.txt",
		"https://github.com./" + DefaultRepository + "/releases/download/v0.2.0/SHA256SUMS.txt",
		"https://github.com:8443/" + DefaultRepository + "/releases/download/v0.2.0/SHA256SUMS.txt",
	}
	for _, target := range checksumBad {
		t.Run("checksum redirect rejected "+target, func(t *testing.T) {
			h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
			h.setSumResp(func(*http.Request) (*http.Response, error) {
				return resp(302, nil, map[string]string{"Location": target}), nil
			})
			svc := h.newService(t)
			_, err := svc.Check(context.Background(), CheckParams{})
			if CodeOf(err) != ErrCodeCheckFailed {
				t.Fatalf("Check error = %v, want %s", err, ErrCodeCheckFailed)
			}
			reqs := h.requestSnapshot()
			if len(reqs) != 2 || reqs[0] != apiURL("/releases/latest") || reqs[1] != assetDownloadURL("v0.2.0", "SHA256SUMS.txt") {
				t.Fatalf("checksum redirect target was contacted: %v", reqs)
			}
			for _, r := range reqs {
				if r == target {
					t.Fatalf("disallowed target requested: %s", target)
				}
			}
		})
	}

	apiBad := []string{
		"http://api.github.com/repos/" + DefaultRepository + "/releases/latest",
		"https://github.com/" + DefaultRepository + "/releases/latest",
		"https://api.github.com.evil.example/releases/latest",
		"https://api.github.com:8443/releases/latest",
		"https://user:pass@api.github.com/releases/latest",
		"https://api.github.com./releases/latest",
		"https://127.0.0.1/releases/latest",
		"https://api.github.com/repos/" + DefaultRepository + "/releases%2Flatest",
	}
	for _, target := range apiBad {
		t.Run("api redirect rejected "+target, func(t *testing.T) {
			h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
			h.setAPIResp(func(*http.Request) (*http.Response, error) {
				return resp(302, nil, map[string]string{"Location": target}), nil
			})
			svc := h.newService(t)
			_, err := svc.Check(context.Background(), CheckParams{})
			if CodeOf(err) != ErrCodeCheckFailed {
				t.Fatalf("Check error = %v, want %s", err, ErrCodeCheckFailed)
			}
			reqs := h.requestSnapshot()
			if len(reqs) != 1 || reqs[0] != apiURL("/releases/latest") {
				t.Fatalf("API redirect target was contacted: %v", reqs)
			}
			if h.sumCall != 0 || h.assetCall != 0 {
				t.Fatalf("asset requests after rejected API redirect")
			}
		})
	}

	t.Run("api redirect allowed same host", func(t *testing.T) {
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
		redirectTo := apiURL("/releases/latest") + "?redirected=1"
		h.setAPIResp(func(req *http.Request) (*http.Response, error) {
			if req.URL.String() == apiURL("/releases/latest") {
				return resp(302, nil, map[string]string{"Location": redirectTo}), nil
			}
			return jsonResp(200, h.release, nil), nil
		})
		h.setExtra(func(req *http.Request) (*http.Response, bool) {
			if req.URL.String() == redirectTo {
				return jsonResp(200, h.release, nil), true
			}
			return nil, false
		})
		svc := h.newService(t)
		res, err := svc.Check(context.Background(), CheckParams{})
		if err != nil {
			t.Fatalf("Check with allowed API redirect: %v", err)
		}
		if res.LatestVersion != "0.2.0" || res.Asset == nil {
			t.Fatalf("unexpected result: %+v", res)
		}
		reqs := h.requestSnapshot()
		if len(reqs) < 2 || reqs[1] != redirectTo {
			t.Fatalf("allowed API redirect not followed: %v", reqs)
		}
	})
}

func assertNoArtifacts(t *testing.T, cacheDir, tag, assetName string) {
	t.Helper()
	tagDir := filepath.Join(cacheDir, tag)
	deadline := time.Now().Add(2 * time.Second)
	for {
		var bad string
		entries, err := os.ReadDir(tagDir)
		if err != nil && !os.IsNotExist(err) {
			t.Fatalf("read tag dir: %v", err)
		}
		for _, e := range entries {
			name := e.Name()
			if name == assetName || strings.HasSuffix(name, ".part") {
				bad = name
				break
			}
		}
		if bad == "" {
			return
		}
		if time.Now().After(deadline) {
			t.Fatalf("unexpected artifact left behind: %s", bad)
		}
		time.Sleep(5 * time.Millisecond)
	}
}

func TestDownloadIntegrityFailures(t *testing.T) {
	data := []byte("abcdefgh")
	assetPath := "/" + DefaultRepository + "/releases/download/v0.2.0/" + productName + "-0.2.0-macos-arm64.dmg"

	t.Run("checksum mismatch invalidates check etag and staged", func(t *testing.T) {
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
		h.etag = `"etag-mismatch"`
		cacheDir := t.TempDir()
		tampered := []byte("ABCDEFGH")
		h.setAssetResp(func(*http.Request) (*http.Response, error) {
			return resp(200, tampered, nil), nil
		})
		svc := h.newService(t, func(o *Options) { o.CacheDir = cacheDir })
		if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
			t.Fatalf("Check: %v", err)
		}
		if h.lastIfNone != "" {
			t.Fatalf("first check sent If-None-Match")
		}
		if _, err := svc.StartDownload(); err != nil {
			t.Fatalf("StartDownload: %v", err)
		}
		st := waitDownloadTerminal(t, svc)
		if st.State != "error" || st.Error == nil || st.Error.Code != ErrCodeChecksumMismatch || st.Staged != nil || st.Check != nil {
			t.Fatalf("unexpected checksum mismatch status: %+v", st)
		}
		if st.Download == nil || st.Download.State != "failed" {
			t.Fatalf("unexpected download status: %+v", st.Download)
		}
		assertNoArtifacts(t, cacheDir, "v0.2.0", h.assetName)
		if _, err := svc.StartDownload(); CodeOf(err) != ErrCodeNotChecked {
			t.Fatalf("StartDownload after mismatch = %v", err)
		}
		sumBefore := h.sumCall
		if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
			t.Fatalf("Check after mismatch: %v", err)
		}
		if h.lastIfNone != "" {
			t.Fatalf("etag not invalidated after mismatch: sent %q", h.lastIfNone)
		}
		if h.sumCall != sumBefore+1 {
			t.Fatalf("checksum not refetched after mismatch: before=%d after=%d", sumBefore, h.sumCall)
		}
	})

	t.Run("non-identity content encoding", func(t *testing.T) {
		h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
		h.setAssetResp(func(*http.Request) (*http.Response, error) {
			return resp(200, data, map[string]string{"Content-Encoding": "gzip"}), nil
		})
		svc := h.newService(t)
		if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
			t.Fatalf("Check: %v", err)
		}
		if _, err := svc.StartDownload(); err != nil {
			t.Fatalf("StartDownload: %v", err)
		}
		st := waitDownloadTerminal(t, svc)
		if st.State != "error" || st.Error == nil || st.Error.Code != ErrCodeDownloadFailed || st.Check == nil || st.Staged != nil {
			t.Fatalf("unexpected encoding failure status: %+v", st)
		}
		assertNoArtifacts(t, svc.opts.CacheDir, "v0.2.0", h.assetName)
	})

	contentLengthCases := []struct {
		name    string
		body    []byte
		length  int64
		message string
	}{
		{"header mismatch", data, int64(len(data)) - 1, "size"},
		{"exceeds limit", nil, MaxAssetBytes + 1, "exceeds size limit"},
		{"chunked shorter", data[:len(data)-1], -1, "size"},
		{"chunked longer", append(append([]byte{}, data...), 'X'), -1, "size"},
	}
	for _, tc := range contentLengthCases {
		t.Run(tc.name, func(t *testing.T) {
			h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
			h.setAssetResp(func(*http.Request) (*http.Response, error) {
				r := resp(200, tc.body, nil)
				r.ContentLength = tc.length
				if tc.length >= 0 {
					r.ContentLength = tc.length
				}
				return r, nil
			})
			svc := h.newService(t)
			if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
				t.Fatalf("Check: %v", err)
			}
			if _, err := svc.StartDownload(); err != nil {
				t.Fatalf("StartDownload: %v", err)
			}
			st := waitDownloadTerminal(t, svc)
			if st.State != "error" || st.Error == nil || st.Error.Code != ErrCodeDownloadFailed || st.Check == nil || st.Staged != nil {
				t.Fatalf("unexpected failure status: %+v", st)
			}
			if !strings.Contains(st.Error.Message, tc.message) {
				t.Fatalf("message %q does not contain %q", st.Error.Message, tc.message)
			}
			assertNoArtifacts(t, svc.opts.CacheDir, "v0.2.0", h.assetName)
		})
	}

	for _, status := range []int{http.StatusPartialContent, http.StatusInternalServerError, http.StatusFound} {
		t.Run("status "+http.StatusText(status), func(t *testing.T) {
			h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
			h.setAssetResp(func(*http.Request) (*http.Response, error) {
				return resp(status, data, nil), nil
			})
			svc := h.newService(t)
			if _, err := svc.Check(context.Background(), CheckParams{}); err != nil {
				t.Fatalf("Check: %v", err)
			}
			if _, err := svc.StartDownload(); err != nil {
				t.Fatalf("StartDownload: %v", err)
			}
			st := waitDownloadTerminal(t, svc)
			if st.State != "error" || st.Error == nil || st.Error.Code != ErrCodeDownloadFailed || st.Check == nil {
				t.Fatalf("unexpected status failure: %+v", st)
			}
			assertNoArtifacts(t, svc.opts.CacheDir, "v0.2.0", h.assetName)
		})
	}

	t.Run("checksum response bounds and encoding", func(t *testing.T) {
		for _, tc := range []struct {
			name string
			resp func(*http.Request) (*http.Response, error)
		}{
			{"too large", func(*http.Request) (*http.Response, error) {
				return resp(200, make([]byte, MaxChecksumBytes+1), nil), nil
			}},
			{"gzip", func(*http.Request) (*http.Response, error) {
				return resp(200, []byte("x"), map[string]string{"Content-Encoding": "gzip"}), nil
			}},
			{"404", func(*http.Request) (*http.Response, error) {
				return resp(404, nil, nil), nil
			}},
			{"malformed", func(*http.Request) (*http.Response, error) {
				return resp(200, []byte("not-a-checksum-line"), nil), nil
			}},
		} {
			t.Run(tc.name, func(t *testing.T) {
				h := newHarness(t, "darwin", "arm64", "", "v0.2.0", "0.2.0", data)
				h.setSumResp(tc.resp)
				svc := h.newService(t)
				if _, err := svc.Check(context.Background(), CheckParams{}); CodeOf(err) != ErrCodeCheckFailed {
					t.Fatalf("Check error = %v, want %s", err, ErrCodeCheckFailed)
				}
				if h.assetCall != 0 {
					t.Fatalf("asset requested despite checksum failure")
				}
			})
		}
	})

	_ = assetPath
}
