package update

import (
	"crypto/subtle"
	"encoding/hex"
	"errors"
	"fmt"
	"net"
	"net/url"
	"path"
	"path/filepath"
	"regexp"
	"strings"
	"unicode"
	"unicode/utf8"
)

const (
	packageName = "oneagent"
	productName = "OneAgent"
)

var (
	repoSlugRe     = regexp.MustCompile(`^[A-Za-z0-9](?:[A-Za-z0-9-]{0,38})/[A-Za-z0-9._-]{1,100}$`)
	assetNameRe    = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9._+~-]*$`)
	debAssetRe     = regexp.MustCompile(`^` + regexp.QuoteMeta(packageName) + `_[0-9][0-9A-Za-z.+~]*-1_(amd64|arm64)\.deb$`)
	rpmAssetRe     = regexp.MustCompile(`^` + regexp.QuoteMeta(packageName) + `-[0-9][0-9A-Za-z.+~]*-1\.(x86_64|aarch64)\.rpm$`)
	msixAssetRe    = regexp.MustCompile(`^` + regexp.QuoteMeta(productName) + `-[0-9][0-9A-Za-z.+~-]*-windows-(x64|arm64)\.msix$`)
	dmgAssetRe     = regexp.MustCompile(`^` + regexp.QuoteMeta(productName) + `-[0-9][0-9A-Za-z.+~-]*-macos-(arm64|x86_64)\.dmg$`)
	sha256HexRe    = regexp.MustCompile(`^[0-9a-f]{64}$`)
	checksumLineRe = regexp.MustCompile(`^([0-9a-fA-F]{64}) [ *](.+)$`)
	ansiEscapeRe   = regexp.MustCompile("\x1b(?:\\[[0-?]*[ -/]*[@-~]|\\][^\x07]*(?:\x07|\x1b\\\\)|[@-_])")
)

// ValidateRepositorySlug checks an owner/repo slug.
func ValidateRepositorySlug(slug string) bool {
	if !repoSlugRe.MatchString(slug) {
		return false
	}
	for _, part := range strings.Split(slug, "/") {
		if part == "" || part == "." || part == ".." || strings.HasSuffix(part, ".") {
			return false
		}
	}
	return true
}

// RepositoryFromEnv returns the validated override when valid, else
// DefaultRepository. The boolean is false only when a non-empty override was
// present but invalid, so callers can warn without echoing the raw value.
func RepositoryFromEnv(raw string) (string, bool) {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return DefaultRepository, true
	}
	if ValidateRepositorySlug(raw) {
		return raw, true
	}
	return DefaultRepository, false
}

func normalizeArch(arch string) (string, bool) {
	switch strings.ToLower(strings.TrimSpace(arch)) {
	case "amd64", "x86_64", "x64":
		return "amd64", true
	case "arm64", "aarch64":
		return "arm64", true
	default:
		return strings.ToLower(strings.TrimSpace(arch)), false
	}
}

func linuxArchToken(arch string) (deb, rpm string) {
	switch arch {
	case "amd64":
		return "amd64", "x86_64"
	case "arm64":
		return "arm64", "aarch64"
	default:
		return "", ""
	}
}

func validateAssetName(name string) error {
	if name == "" || len(name) > 255 {
		return errors.New("invalid asset name length")
	}
	if filepath.Base(name) != name || strings.ContainsAny(name, `/\`) {
		return errors.New("invalid asset path")
	}
	if strings.HasPrefix(name, ".") || strings.HasSuffix(name, ".") || strings.Contains(name, "..") {
		return errors.New("invalid asset name")
	}
	if !assetNameRe.MatchString(name) {
		return errors.New("invalid asset characters")
	}
	for _, r := range name {
		if r < 0x21 || r > 0x7e {
			return errors.New("invalid asset characters")
		}
	}
	stem := name
	if i := strings.IndexByte(stem, '.'); i >= 0 {
		stem = stem[:i]
	}
	switch strings.ToUpper(stem) {
	case "CON", "PRN", "AUX", "NUL", "COM1", "COM2", "COM3", "COM4", "COM5", "COM6", "COM7", "COM8", "COM9", "LPT1", "LPT2", "LPT3", "LPT4", "LPT5", "LPT6", "LPT7", "LPT8", "LPT9":
		return errors.New("reserved asset name")
	}
	return nil
}

func assetKindForName(name string) (string, bool) {
	if validateAssetName(name) != nil {
		return "", false
	}
	switch {
	case debAssetRe.MatchString(name):
		return "deb", true
	case rpmAssetRe.MatchString(name):
		return "rpm", true
	case msixAssetRe.MatchString(name):
		return "msix", true
	case dmgAssetRe.MatchString(name):
		return "dmg", true
	default:
		return "", false
	}
}

func expectedAssetName(tag, version, platform, arch, linuxKind string) (string, string, error) {
	if err := validateTagForUse(tag); err != nil {
		return "", "", err
	}
	var name, kind string
	switch platform {
	case "darwin":
		if arch == "amd64" {
			name, kind = productName+"-"+version+"-macos-x86_64.dmg", "dmg"
		} else if arch == "arm64" {
			name, kind = productName+"-"+version+"-macos-arm64.dmg", "dmg"
		} else {
			return "", "", newError(ErrCodeUnsupported, "unsupported architecture")
		}
	case "windows":
		if arch != "amd64" && arch != "arm64" {
			return "", "", newError(ErrCodeUnsupported, "unsupported architecture")
		}
		archTok := "x64"
		if arch == "arm64" {
			archTok = "arm64"
		}
		name, kind = productName+"-"+version+"-windows-"+archTok+".msix", "msix"
	case "linux":
		debArch, rpmArch := linuxArchToken(arch)
		if debArch == "" {
			return "", "", newError(ErrCodeUnsupported, "unsupported architecture")
		}
		linuxVersion := strings.ReplaceAll(version, "-", "~")
		switch linuxKind {
		case "deb":
			name, kind = packageName+"_"+linuxVersion+"-1_"+debArch+".deb", "deb"
		case "rpm":
			name, kind = packageName+"-"+linuxVersion+"-1."+rpmArch+".rpm", "rpm"
		default:
			return "", "", newError(ErrCodeUnsupported, "unsupported Linux package format")
		}
	default:
		return "", "", newError(ErrCodeUnsupported, "unsupported platform")
	}
	if err := validateAssetName(name); err != nil {
		return "", "", newError(ErrCodeCheckFailed, "invalid expected asset name")
	}
	if gotKind, ok := assetKindForName(name); !ok || gotKind != kind {
		return "", "", newError(ErrCodeCheckFailed, "asset naming contract mismatch")
	}
	return name, kind, nil
}

func validateTagForUse(tag string) error {
	if _, err := ParseTag(tag); err != nil {
		return err
	}
	if !releaseTagShape.MatchString(tag) || strings.HasSuffix(tag, ".") || strings.Contains(tag, "..") {
		return newError(ErrCodeCheckFailed, "invalid release tag")
	}
	if filepath.Base(tag) != tag || strings.ContainsAny(tag, `/\`) {
		return newError(ErrCodeCheckFailed, "invalid release tag")
	}
	return nil
}

func parseURLStrict(raw string) (*url.URL, error) {
	u, err := url.Parse(raw)
	if err != nil || u == nil {
		return nil, errors.New("invalid URL")
	}
	if u.Scheme != "https" || u.Opaque != "" || u.User != nil {
		return nil, errors.New("URL must be HTTPS without userinfo")
	}
	if u.ForceQuery || u.RawQuery != "" {
		return nil, errors.New("URL query rejected")
	}
	if u.Host == "" || u.Hostname() == "" || strings.HasSuffix(u.Host, ":") {
		return nil, errors.New("URL missing host")
	}
	host := u.Hostname()
	if strings.HasSuffix(host, ".") || strings.Contains(host, "%") {
		return nil, errors.New("invalid URL host")
	}
	if ip := net.ParseIP(host); ip != nil {
		return nil, errors.New("IP literal host rejected")
	}
	if p := u.Port(); p != "" && p != "443" {
		return nil, errors.New("non-default port rejected")
	}
	if host != strings.ToLower(host) {
		return nil, errors.New("invalid URL host")
	}
	if u.Fragment != "" {
		return nil, errors.New("URL fragment rejected")
	}
	if u.RawPath != "" {
		return nil, errors.New("encoded URL path rejected")
	}
	return u, nil
}

func validateAPIURL(u *url.URL) error {
	if u == nil || u.Scheme != "https" || u.User != nil || u.Fragment != "" {
		return errors.New("invalid API URL")
	}
	if strings.HasSuffix(u.Host, ":") {
		return errors.New("API URL host rejected")
	}
	if u.Hostname() != "api.github.com" || (u.Port() != "" && u.Port() != "443") {
		return errors.New("API URL host rejected")
	}
	if strings.HasSuffix(u.Hostname(), ".") || strings.Contains(u.Hostname(), "%") {
		return errors.New("API URL host rejected")
	}
	if u.RawPath != "" {
		return errors.New("encoded API URL path rejected")
	}
	return nil
}

func validateAssetRedirectURL(u *url.URL) error {
	if u == nil || u.Scheme != "https" || u.User != nil || u.Fragment != "" {
		return errors.New("invalid asset URL")
	}
	if strings.HasSuffix(u.Host, ":") {
		return errors.New("invalid asset URL host")
	}
	host := u.Hostname()
	if host == "" || strings.HasSuffix(host, ".") || strings.Contains(host, "%") || host != strings.ToLower(host) {
		return errors.New("invalid asset URL host")
	}
	if net.ParseIP(host) != nil {
		return errors.New("IP literal asset host rejected")
	}
	if p := u.Port(); p != "" && p != "443" {
		return errors.New("non-default port rejected")
	}
	if host != "github.com" {
		suffix := ".githubusercontent.com"
		if !strings.HasSuffix(host, suffix) || len(host) <= len(suffix) {
			return errors.New("asset URL host not allowed")
		}
	}
	if u.RawPath != "" {
		return errors.New("encoded asset URL path rejected")
	}
	return nil
}

func validateAssetInitialURL(raw, repo, tag, name string) (*url.URL, error) {
	u, err := parseURLStrict(raw)
	if err != nil {
		return nil, err
	}
	if u.RawQuery != "" {
		return nil, errors.New("asset URL query rejected")
	}
	if u.Hostname() != "github.com" {
		return nil, errors.New("asset URL host rejected")
	}
	expected := "/" + repo + "/releases/download/" + tag + "/" + name
	if u.Path != expected || path.Clean(u.Path) != expected {
		return nil, errors.New("asset URL path rejected")
	}
	return u, nil
}

func validateReleaseHTMLURL(raw, repo, tag string) string {
	u, err := parseURLStrict(raw)
	if err != nil || u.RawQuery != "" {
		return ""
	}
	if u.Hostname() != "github.com" || u.Scheme != "https" || u.User != nil {
		return ""
	}
	expected := "/" + repo + "/releases/tag/" + tag
	if u.Path != expected || path.Clean(u.Path) != expected {
		return ""
	}
	return u.String()
}

// parseChecksums parses a strict SHA256SUMS file. Malformed lines, duplicate
// subjects, invalid names, and overlong lines fail closed.
func parseChecksums(data []byte) (map[string][]byte, error) {
	if len(data) > MaxChecksumBytes {
		return nil, errors.New("checksum file too large")
	}
	out := make(map[string][]byte)
	folded := make(map[string]string)
	lines := strings.Split(string(data), "\n")
	for _, line := range lines {
		if strings.HasSuffix(line, "\r") {
			line = strings.TrimSuffix(line, "\r")
		}
		if line == "" {
			continue
		}
		if len(line) > 4096 {
			return nil, errors.New("checksum line too long")
		}
		if strings.HasPrefix(line, `\`) {
			return nil, errors.New("escaped checksum subject rejected")
		}
		m := checksumLineRe.FindStringSubmatch(line)
		if m == nil {
			return nil, errors.New("malformed checksum line")
		}
		digest, err := hex.DecodeString(m[1])
		if err != nil || len(digest) != 32 {
			return nil, errors.New("malformed checksum digest")
		}
		subject := m[2]
		for strings.HasPrefix(subject, "./") {
			subject = strings.TrimPrefix(subject, "./")
		}
		if err := validateAssetName(subject); err != nil {
			return nil, errors.New("invalid checksum subject")
		}
		if _, dup := out[subject]; dup {
			return nil, errors.New("duplicate checksum subject")
		}
		lower := strings.ToLower(subject)
		if prev, ok := folded[lower]; ok && prev != subject {
			return nil, errors.New("case-fold checksum collision")
		}
		folded[lower] = subject
		out[subject] = digest
	}
	if len(out) == 0 {
		return nil, errors.New("empty checksum file")
	}
	return out, nil
}

func digestsEqual(a, b []byte) bool {
	if len(a) != len(b) {
		return false
	}
	return subtle.ConstantTimeCompare(a, b) == 1
}

func sanitizeText(s string, maxBytes int) string {
	if s == "" {
		return ""
	}
	s = strings.ToValidUTF8(s, "")
	s = ansiEscapeRe.ReplaceAllString(s, "")
	s = strings.ReplaceAll(s, "\r\n", "\n")
	s = strings.ReplaceAll(s, "\r", "\n")
	var b strings.Builder
	b.Grow(len(s))
	for _, r := range s {
		if r == '\n' || r == '\t' {
			b.WriteRune(r)
			continue
		}
		if r < 0x20 || r == 0x7f || (r >= 0x80 && r <= 0x9f) {
			continue
		}
		if unicode.Is(unicode.Cf, r) {
			// Strip bidi/format controls including U+202A-202E, U+2066-2069, U+200E/F.
			continue
		}
		b.WriteRune(r)
	}
	out := b.String()
	if maxBytes > 0 && len(out) > maxBytes {
		out = truncateUTF8(out, maxBytes)
	}
	return out
}

func truncateUTF8(s string, maxBytes int) string {
	if len(s) <= maxBytes {
		return s
	}
	if maxBytes <= 0 {
		return ""
	}
	cut := maxBytes
	for cut > 0 && !utf8.RuneStart(s[cut]) {
		cut--
	}
	return s[:cut]
}

func validateSHA256Hex(s string) bool {
	return sha256HexRe.MatchString(s)
}

func posixShellQuote(s string) string {
	return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'"
}

func filepathWithin(root, target string) bool {
	root = filepath.Clean(root)
	target = filepath.Clean(target)
	rel, err := filepath.Rel(root, target)
	if err != nil {
		return false
	}
	return rel != "." && rel != ".." && !strings.HasPrefix(rel, ".."+string(filepath.Separator)) && filepath.IsLocal(rel)
}

func sha256Hex(bytes []byte) string { return fmt.Sprintf("%x", bytes) }
