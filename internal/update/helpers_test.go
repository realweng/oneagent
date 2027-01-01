package update

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"io"
	"net/http"
	"os"
	"strings"
	"sync"
	"testing"
	"time"
)

type fakeTransport struct {
	mu      sync.Mutex
	hits    map[string]int
	handler func(req *http.Request) (*http.Response, error)
}

func (f *fakeTransport) RoundTrip(req *http.Request) (*http.Response, error) {
	f.mu.Lock()
	if f.hits == nil {
		f.hits = map[string]int{}
	}
	f.hits[req.URL.Host]++
	handler := f.handler
	f.mu.Unlock()
	if handler == nil {
		return resp(http.StatusNotFound, nil, nil), nil
	}
	return handler(req)
}

func (f *fakeTransport) hitCount(host string) int {
	f.mu.Lock()
	defer f.mu.Unlock()
	return f.hits[host]
}

func resp(status int, body []byte, headers map[string]string) *http.Response {
	r := &http.Response{
		StatusCode: status,
		Header:     make(http.Header),
		Body:       io.NopCloser(bytes.NewReader(body)),
	}
	r.ContentLength = int64(len(body))
	for k, v := range headers {
		r.Header.Set(k, v)
	}
	return r
}

func jsonResp(status int, v any, headers map[string]string) *http.Response {
	b, _ := json.Marshal(v)
	return resp(status, b, headers)
}

func apiURL(path string) string {
	return "https://api.github.com/repos/" + DefaultRepository + path
}

func assetDownloadURL(tag, name string) string {
	return "https://github.com/" + DefaultRepository + "/releases/download/" + tag + "/" + name
}

func releaseHTMLURL(tag string) string {
	return "https://github.com/" + DefaultRepository + "/releases/tag/" + tag
}

func makeRelease(tag, version, notes string, assets ...githubAsset) githubRelease {
	return githubRelease{
		TagName:     tag,
		Name:        productName + " " + version,
		Body:        notes,
		HTMLURL:     releaseHTMLURL(tag),
		PublishedAt: "2027-01-01T00:00:00Z",
		Assets:      assets,
	}
}

func sha256String(b []byte) string {
	h := sha256.Sum256(b)
	return hex.EncodeToString(h[:])
}

func checksumBody(entries map[string][]byte) []byte {
	var b strings.Builder
	for name, digest := range entries {
		b.WriteString(hex.EncodeToString(digest))
		b.WriteString("  ")
		b.WriteString(name)
		b.WriteString("\n")
	}
	return []byte(b.String())
}

func newTestService(t *testing.T, opts Options) *Service {
	t.Helper()
	if opts.CurrentVersion == "" {
		opts.CurrentVersion = "0.1.0"
	}
	if opts.Platform == "" {
		opts.Platform = "darwin"
	}
	if opts.Arch == "" {
		opts.Arch = "arm64"
	}
	if opts.CacheDir == "" {
		opts.CacheDir = t.TempDir()
	}
	// testing.T.TempDir may be created with 0755 depending on umask; the update
	// cache contract requires private 0700 directories owned by the user.
	if fi, err := os.Stat(opts.CacheDir); err == nil && fi.IsDir() {
		if err := os.Chmod(opts.CacheDir, 0o700); err != nil {
			t.Fatalf("chmod cache dir: %v", err)
		}
	}
	if opts.Now == nil {
		opts.Now = func() time.Time { return time.Date(2027, 1, 1, 0, 0, 0, 0, time.UTC) }
	}
	if opts.Env == nil {
		opts.Env = func(string) string { return "" }
	}
	if opts.LookPath == nil {
		opts.LookPath = func(string) (string, error) { return "", io.EOF }
	}
	svc, err := NewService(opts)
	if err != nil {
		t.Fatalf("NewService: %v", err)
	}
	t.Cleanup(svc.Close)
	return svc
}

func waitFor(t *testing.T, timeout time.Duration, cond func() bool) {
	t.Helper()
	deadline := time.Now().Add(timeout)
	for time.Now().Before(deadline) {
		if cond() {
			return
		}
		time.Sleep(5 * time.Millisecond)
	}
	t.Fatalf("condition not met within %s", timeout)
}

func waitDownloadTerminal(t *testing.T, svc *Service) Status {
	t.Helper()
	var st Status
	waitFor(t, 5*time.Second, func() bool {
		st = svc.Status()
		if st.State == "downloading" || st.State == "checking" || st.State == "installing" {
			return false
		}
		if st.Download == nil {
			return false
		}
		switch st.Download.State {
		case "ready", "failed", "canceled":
			return true
		}
		return false
	})
	return st
}

type blockingBody struct {
	ctx    context.Context
	prefix []byte
	done   bool
}

func (b *blockingBody) Read(p []byte) (int, error) {
	if !b.done && len(b.prefix) > 0 {
		n := copy(p, b.prefix)
		b.prefix = b.prefix[n:]
		return n, nil
	}
	b.done = true
	<-b.ctx.Done()
	return 0, b.ctx.Err()
}

func (b *blockingBody) Close() error { return nil }
