package update

import (
	"crypto/sha256"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"testing"
)

type harness struct {
	t           *testing.T
	platform    string
	arch        string
	tag         string
	version     string
	assetName   string
	kind        string
	assetData   []byte
	checksum    []byte
	release     githubRelease
	dt          *fakeTransport
	osRelease   string
	etag        string
	assetCall   int
	apiCall     int
	sumCall     int
	lastIfNone  string
	assetResp   func(req *http.Request) (*http.Response, error)
	sumResp     func(req *http.Request) (*http.Response, error)
	apiResp     func(req *http.Request) (*http.Response, error)
	extra       func(req *http.Request) (*http.Response, bool)
	mu          sync.Mutex
	requestURLs []string
}

func newHarness(t *testing.T, platform, arch, linuxKind, tag, version string, assetData []byte) *harness {
	t.Helper()
	version = strings.TrimPrefix(tag, "v")
	name, kind, err := expectedAssetName(tag, version, platform, arch, linuxKind)
	if err != nil {
		t.Fatalf("expectedAssetName: %v", err)
	}
	h := &harness{
		t:         t,
		platform:  platform,
		arch:      arch,
		tag:       tag,
		version:   version,
		assetName: name,
		kind:      kind,
		assetData: append([]byte(nil), assetData...),
	}
	h.checksum = checksumBody(map[string][]byte{name: digestBytes(h.assetData)})
	asset := githubAsset{Name: name, BrowserDownloadURL: assetDownloadURL(tag, name), Size: int64(len(h.assetData))}
	sumAsset := githubAsset{Name: "SHA256SUMS.txt", BrowserDownloadURL: assetDownloadURL(tag, "SHA256SUMS.txt"), Size: int64(len(h.checksum))}
	h.release = makeRelease(tag, version, "Release notes", asset, sumAsset)
	h.release.Prerelease = strings.Contains(version, "-")
	if platform == "linux" {
		id := "ubuntu"
		if linuxKind == "rpm" {
			id = "fedora"
		}
		path := filepath.Join(t.TempDir(), "os-release")
		if err := os.WriteFile(path, []byte("ID="+id+"\n"), 0o600); err != nil {
			t.Fatalf("write os-release: %v", err)
		}
		h.osRelease = path
	}
	h.dt = &fakeTransport{handler: h.handle}
	return h
}

func digestBytes(b []byte) []byte {
	h := sha256Bytes(b)
	return h
}

func sha256Bytes(b []byte) []byte {
	h := sha256.Sum256(b)
	return h[:]
}

func (h *harness) handle(req *http.Request) (*http.Response, error) {
	h.mu.Lock()
	h.requestURLs = append(h.requestURLs, req.URL.String())
	apiResp := h.apiResp
	sumResp := h.sumResp
	assetResp := h.assetResp
	extra := h.extra
	h.mu.Unlock()
	if extra != nil {
		if r, handled := extra(req); handled {
			return r, nil
		}
	}
	u := req.URL.String()
	apiLatest := apiURL("/releases/latest")
	apiList := apiURL("/releases?per_page=30")
	sumURL := assetDownloadURL(h.tag, "SHA256SUMS.txt")
	assetURL := assetDownloadURL(h.tag, h.assetName)
	switch u {
	case apiLatest, apiList:
		h.mu.Lock()
		h.apiCall++
		h.lastIfNone = req.Header.Get("If-None-Match")
		h.mu.Unlock()
		if apiResp != nil {
			return apiResp(req)
		}
		if u == apiList {
			return jsonResp(200, []githubRelease{h.release}, nil), nil
		}
		if h.etag != "" {
			if req.Header.Get("If-None-Match") == h.etag {
				return resp(304, nil, map[string]string{"ETag": h.etag}), nil
			}
			return jsonResp(200, h.release, map[string]string{"ETag": h.etag}), nil
		}
		return jsonResp(200, h.release, nil), nil
	case sumURL:
		h.mu.Lock()
		h.sumCall++
		h.mu.Unlock()
		if sumResp != nil {
			return sumResp(req)
		}
		return resp(200, h.checksum, nil), nil
	case assetURL:
		h.mu.Lock()
		h.assetCall++
		h.mu.Unlock()
		if assetResp != nil {
			return assetResp(req)
		}
		return resp(200, h.assetData, nil), nil
	default:
		return resp(404, nil, nil), nil
	}
}

func (h *harness) newService(t *testing.T, mut ...func(*Options)) *Service {
	t.Helper()
	opts := Options{
		CurrentVersion: "0.1.0",
		Platform:       h.platform,
		Arch:           h.arch,
		CacheDir:       t.TempDir(),
		Transport:      h.dt,
		OSReleasePath:  h.osRelease,
	}
	for _, fn := range mut {
		fn(&opts)
	}
	return newTestService(t, opts)
}

func (h *harness) setAssetResp(fn func(*http.Request) (*http.Response, error)) {
	h.mu.Lock()
	h.assetResp = fn
	h.mu.Unlock()
}

func (h *harness) setSumResp(fn func(*http.Request) (*http.Response, error)) {
	h.mu.Lock()
	h.sumResp = fn
	h.mu.Unlock()
}

func (h *harness) setAPIResp(fn func(*http.Request) (*http.Response, error)) {
	h.mu.Lock()
	h.apiResp = fn
	h.mu.Unlock()
}

func (h *harness) setExtra(fn func(*http.Request) (*http.Response, bool)) {
	h.mu.Lock()
	h.extra = fn
	h.mu.Unlock()
}

func (h *harness) requestSnapshot() []string {
	h.mu.Lock()
	defer h.mu.Unlock()
	return append([]string(nil), h.requestURLs...)
}
