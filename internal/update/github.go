package update

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"net"
	"net/http"
	"net/url"
	"os"
	"strings"
	"time"
)

type githubAsset struct {
	Name               string `json:"name"`
	BrowserDownloadURL string `json:"browser_download_url"`
	Size               int64  `json:"size"`
}

type githubRelease struct {
	TagName     string        `json:"tag_name"`
	Name        string        `json:"name"`
	Body        string        `json:"body"`
	Draft       bool          `json:"draft"`
	Prerelease  bool          `json:"prerelease"`
	PublishedAt string        `json:"published_at"`
	HTMLURL     string        `json:"html_url"`
	Assets      []githubAsset `json:"assets"`
}

type resolvedRelease struct {
	release     githubRelease
	version     Version
	versionText string
	asset       AssetInfo
	downloadURL string
}

type httpClients struct {
	api      *http.Client
	checksum *http.Client
	download *http.Client
}

func newHTTPClients(opts Options) *httpClients {
	apiTransport := opts.Transport
	checksumTransport := opts.Transport
	downloadTransport := opts.Transport
	if downloadTransport == nil {
		downloadTransport = &http.Transport{
			Proxy: http.ProxyFromEnvironment,
			DialContext: (&net.Dialer{
				Timeout:   10 * time.Second,
				KeepAlive: 30 * time.Second,
			}).DialContext,
			TLSHandshakeTimeout:   10 * time.Second,
			ResponseHeaderTimeout: 20 * time.Second,
			ExpectContinueTimeout: 5 * time.Second,
			IdleConnTimeout:       90 * time.Second,
			DisableCompression:    true,
		}
	}
	if apiTransport == nil {
		apiTransport = &http.Transport{
			Proxy: http.ProxyFromEnvironment,
			DialContext: (&net.Dialer{
				Timeout:   10 * time.Second,
				KeepAlive: 30 * time.Second,
			}).DialContext,
			TLSHandshakeTimeout:   10 * time.Second,
			ResponseHeaderTimeout: 20 * time.Second,
			DisableCompression:    true,
		}
	}
	if checksumTransport == nil {
		checksumTransport = &http.Transport{
			Proxy: http.ProxyFromEnvironment,
			DialContext: (&net.Dialer{
				Timeout:   10 * time.Second,
				KeepAlive: 30 * time.Second,
			}).DialContext,
			TLSHandshakeTimeout:   10 * time.Second,
			ResponseHeaderTimeout: 20 * time.Second,
			DisableCompression:    true,
		}
	}
	return &httpClients{
		api: &http.Client{
			Transport:     apiTransport,
			Timeout:       DefaultAPITimeout,
			CheckRedirect: redirectChecker(true),
		},
		checksum: &http.Client{
			Transport:     checksumTransport,
			Timeout:       DefaultAPITimeout,
			CheckRedirect: redirectChecker(false),
		},
		download: &http.Client{
			Transport:     downloadTransport,
			Timeout:       0,
			CheckRedirect: redirectChecker(false),
		},
	}
}

func redirectChecker(api bool) func(req *http.Request, via []*http.Request) error {
	return func(req *http.Request, via []*http.Request) error {
		if len(via) >= MaxRedirects {
			return errors.New("too many redirects")
		}
		if req == nil || req.URL == nil {
			return errors.New("invalid redirect URL")
		}
		if api {
			return validateAPIURL(req.URL)
		}
		return validateAssetRedirectURL(req.URL)
	}
}

func (s *Service) apiRequest(ctx context.Context, endpoint, etag string) ([]byte, string, bool, error) {
	raw := "https://api.github.com/repos/" + s.opts.Repository + endpoint
	u, err := url.Parse(raw)
	if err != nil || validateAPIURL(u) != nil {
		return nil, "", false, newError(ErrCodeCheckFailed, "invalid GitHub API URL")
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
	if err != nil {
		return nil, "", false, newError(ErrCodeCheckFailed, "failed to build GitHub API request")
	}
	req.Header.Set("Accept", "application/vnd.github+json")
	req.Header.Set("X-GitHub-Api-Version", "2022-11-28")
	req.Header.Set("User-Agent", productName+"/"+s.opts.CurrentVersion)
	req.Header.Set("Accept-Encoding", "identity")
	if etag != "" {
		req.Header.Set("If-None-Match", etag)
	}
	resp, err := s.clients.api.Do(req)
	if err != nil {
		if errors.Is(ctx.Err(), context.Canceled) {
			return nil, "", false, newError(ErrCodeCancelledExternal, "update check cancelled")
		}
		if errors.Is(ctx.Err(), context.DeadlineExceeded) {
			return nil, "", false, newError(ErrCodeCheckFailed, "GitHub API request timed out")
		}
		return nil, "", false, newError(ErrCodeCheckFailed, "GitHub API request failed")
	}
	defer resp.Body.Close()
	switch {
	case resp.StatusCode == http.StatusNotModified:
		if etag == "" {
			return nil, "", false, newError(ErrCodeCheckFailed, "unexpected GitHub API 304 response")
		}
		if refreshed := resp.Header.Get("ETag"); refreshed != "" {
			return nil, refreshed, true, nil
		}
		return nil, etag, true, nil
	case resp.StatusCode == http.StatusForbidden || resp.StatusCode == http.StatusTooManyRequests:
		return nil, "", false, newError(ErrCodeCheckFailed, "GitHub API rate limit or access denied")
	case resp.StatusCode == http.StatusNotFound:
		return nil, "", false, newError(ErrCodeCheckFailed, "no published release found")
	case resp.StatusCode != http.StatusOK:
		return nil, "", false, errorf(ErrCodeCheckFailed, "GitHub API returned HTTP %d", resp.StatusCode)
	}
	body, err := readBoundedResponse(resp, MaxAPIResponseBytes)
	if err != nil {
		return nil, "", false, newError(ErrCodeCheckFailed, "GitHub API response rejected")
	}
	return body, resp.Header.Get("ETag"), false, nil
}

func readBoundedResponse(resp *http.Response, limit int) ([]byte, error) {
	if resp == nil || resp.Body == nil {
		return nil, errors.New("empty response")
	}
	if enc := strings.TrimSpace(strings.ToLower(resp.Header.Get("Content-Encoding"))); enc != "" && enc != "identity" {
		return nil, errors.New("unexpected content encoding")
	}
	if resp.ContentLength > int64(limit) {
		return nil, errors.New("response too large")
	}
	data, err := io.ReadAll(io.LimitReader(resp.Body, int64(limit)+1))
	if err != nil {
		return nil, err
	}
	if len(data) > limit {
		return nil, errors.New("response too large")
	}
	return data, nil
}

func (s *Service) fetchRelease(ctx context.Context, includePrerelease bool, etag string) (githubRelease, string, bool, error) {
	endpoint := "/releases/latest"
	useETag := ""
	if includePrerelease {
		endpoint = "/releases?per_page=30"
	} else {
		useETag = etag
	}
	body, newETag, notModified, err := s.apiRequest(ctx, endpoint, useETag)
	if err != nil {
		return githubRelease{}, "", false, err
	}
	if notModified {
		return githubRelease{}, newETag, true, nil
	}
	if includePrerelease {
		var releases []githubRelease
		if err := json.Unmarshal(body, &releases); err != nil {
			return githubRelease{}, "", false, newError(ErrCodeCheckFailed, "invalid GitHub releases response")
		}
		var best *githubRelease
		var bestVer Version
		for i := range releases {
			rel := releases[i]
			if rel.Draft {
				continue
			}
			ver, err := ParseTag(rel.TagName)
			if err != nil {
				continue
			}
			if best == nil || CompareVersions(ver, bestVer) > 0 {
				copyRel := rel
				best = &copyRel
				bestVer = ver
			}
		}
		if best == nil {
			return githubRelease{}, "", false, newError(ErrCodeCheckFailed, "no published release found")
		}
		return *best, newETag, false, nil
	}
	var rel githubRelease
	if err := json.Unmarshal(body, &rel); err != nil {
		return githubRelease{}, "", false, newError(ErrCodeCheckFailed, "invalid GitHub release response")
	}
	if rel.Draft {
		return githubRelease{}, "", false, newError(ErrCodeCheckFailed, "no published release found")
	}
	if _, err := ParseTag(rel.TagName); err != nil {
		return githubRelease{}, "", false, newError(ErrCodeCheckFailed, "release has an invalid tag")
	}
	return rel, newETag, false, nil
}

func detectLinuxKind(env func(string) string, lookPath func(string) (string, error), osReleasePath string) string {
	var data []byte
	if osReleasePath != "" {
		data, _ = os.ReadFile(osReleasePath)
	} else {
		if env != nil {
			if override := strings.TrimSpace(env("ONEAGENT_OS_RELEASE")); override != "" {
				if strings.ContainsAny(override, "=\n\r") {
					// Inline os-release content (test/container override).
					data = []byte(override)
				} else if b, err := os.ReadFile(override); err == nil {
					data = b
				}
			}
		}
		if len(data) == 0 {
			data, _ = os.ReadFile("/etc/os-release")
		}
	}
	if len(data) > 0 {
		tokens := []string{}
		for _, line := range strings.Split(string(data), "\n") {
			line = strings.TrimSpace(line)
			var val string
			switch {
			case strings.HasPrefix(line, "ID="):
				val = strings.TrimPrefix(line, "ID=")
			case strings.HasPrefix(line, "ID_LIKE="):
				val = strings.TrimPrefix(line, "ID_LIKE=")
			default:
				continue
			}
			val = strings.Trim(val, `"'`)
			for _, t := range strings.Fields(strings.ToLower(val)) {
				tokens = append(tokens, t)
			}
		}
		for _, t := range tokens {
			switch t {
			case "debian", "ubuntu", "linuxmint", "pop":
				return "deb"
			case "rhel", "fedora", "centos", "rocky", "almalinux", "opensuse", "suse", "sles":
				return "rpm"
			}
		}
	}
	if lookPath != nil {
		if _, err := lookPath("dpkg"); err == nil {
			return "deb"
		}
		if _, err := lookPath("rpm"); err == nil {
			return "rpm"
		}
	}
	return "deb"
}

func (s *Service) selectAssetForRelease(ctx context.Context, rel githubRelease, ver Version, versionText string) (AssetInfo, string, error) {
	kind := ""
	if s.opts.Platform == "linux" {
		kind = detectLinuxKind(s.opts.Env, s.opts.LookPath, s.opts.OSReleasePath)
	}
	expectedName, expectedKind, err := expectedAssetName(rel.TagName, versionText, s.opts.Platform, s.opts.Arch, kind)
	if err != nil {
		return AssetInfo{}, "", err
	}
	var matches []githubAsset
	for _, a := range rel.Assets {
		if a.Name == expectedName {
			matches = append(matches, a)
		}
	}
	if len(matches) != 1 {
		return AssetInfo{}, "", newError(ErrCodeNoAsset, "release has no matching asset for this platform")
	}
	a := matches[0]
	if err := validateAssetName(a.Name); err != nil {
		return AssetInfo{}, "", newError(ErrCodeNoAsset, "release asset name is invalid")
	}
	if a.Size <= 0 || a.Size > MaxAssetBytes {
		return AssetInfo{}, "", newError(ErrCodeNoAsset, "release asset size is out of range")
	}
	u, err := validateAssetInitialURL(a.BrowserDownloadURL, s.opts.Repository, rel.TagName, a.Name)
	if err != nil {
		return AssetInfo{}, "", newError(ErrCodeNoAsset, "release asset URL is invalid")
	}
	digest, err := s.fetchChecksumDigest(ctx, rel, a.Name)
	if err != nil {
		return AssetInfo{}, "", err
	}
	info := AssetInfo{Name: a.Name, Size: a.Size, SHA256: sha256Hex(digest), Kind: expectedKind}
	return info, u.String(), nil
}

func (s *Service) fetchChecksumDigest(ctx context.Context, rel githubRelease, assetName string) ([]byte, error) {
	var sums *githubAsset
	matches := 0
	for i := range rel.Assets {
		if rel.Assets[i].Name == "SHA256SUMS.txt" {
			matches++
			sums = &rel.Assets[i]
		}
	}
	if matches != 1 {
		return nil, newError(ErrCodeNoChecksum, "release must include exactly one SHA256SUMS.txt")
	}
	if sums.Size <= 0 || sums.Size > MaxChecksumBytes {
		return nil, newError(ErrCodeNoChecksum, "SHA256SUMS.txt size is out of range")
	}
	u, err := validateAssetInitialURL(sums.BrowserDownloadURL, s.opts.Repository, rel.TagName, "SHA256SUMS.txt")
	if err != nil {
		return nil, newError(ErrCodeNoChecksum, "SHA256SUMS.txt URL is invalid")
	}
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, u.String(), nil)
	if err != nil {
		return nil, newError(ErrCodeCheckFailed, "failed to build checksum request")
	}
	req.Header.Set("User-Agent", productName+"/"+s.opts.CurrentVersion)
	req.Header.Set("Accept-Encoding", "identity")
	resp, err := s.clients.checksum.Do(req)
	if err != nil {
		if errors.Is(ctx.Err(), context.Canceled) {
			return nil, newError(ErrCodeCancelledExternal, "update check cancelled")
		}
		return nil, newError(ErrCodeCheckFailed, "failed to fetch SHA256SUMS.txt")
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusOK {
		return nil, newError(ErrCodeCheckFailed, "failed to fetch SHA256SUMS.txt")
	}
	body, err := readBoundedResponse(resp, MaxChecksumBytes)
	if err != nil {
		return nil, newError(ErrCodeCheckFailed, "SHA256SUMS.txt response rejected")
	}
	checksums, err := parseChecksums(body)
	if err != nil {
		return nil, newError(ErrCodeCheckFailed, "SHA256SUMS.txt is malformed")
	}
	digest, ok := checksums[assetName]
	if !ok {
		return nil, newError(ErrCodeNoChecksum, "SHA256SUMS.txt has no entry for the selected asset")
	}
	if len(digest) != 32 {
		return nil, newError(ErrCodeCheckFailed, "SHA256SUMS.txt is malformed")
	}
	return digest, nil
}

func parseReleaseVersion(rel githubRelease) (Version, string, error) {
	ver, err := ParseTag(rel.TagName)
	if err != nil {
		return Version{}, "", newError(ErrCodeCheckFailed, "release has an invalid tag")
	}
	versionText := strings.TrimPrefix(rel.TagName, "v")
	if versionText == "" {
		return Version{}, "", newError(ErrCodeCheckFailed, "release has an invalid tag")
	}
	return ver, versionText, nil
}
