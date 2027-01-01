package update

import (
	"regexp"
	"strconv"
	"strings"
)

// Version is a parsed SemVer 2.0 version (build metadata retained for validation).
type Version struct {
	Raw    string
	Major  uint64
	Minor  uint64
	Patch  uint64
	Pre    []string
	Build  []string
	HasPre bool
}

var (
	releaseTagShape = regexp.MustCompile(`^v?[0-9][0-9A-Za-z.+~-]*$`)
	identifierRe    = regexp.MustCompile(`^[0-9A-Za-z-]+$`)
)

// ParseTag parses a strict release tag (optional leading "v"). It fails closed on
// invalid tags, path separators, trailing dots, "..", or unusual characters.
func ParseTag(tag string) (Version, error) {
	if tag == "" || len(tag) > 128 {
		return Version{}, newError(ErrCodeCheckFailed, "invalid release tag")
	}
	if !releaseTagShape.MatchString(tag) {
		return Version{}, newError(ErrCodeCheckFailed, "invalid release tag")
	}
	if strings.HasSuffix(tag, ".") || strings.Contains(tag, "..") {
		return Version{}, newError(ErrCodeCheckFailed, "invalid release tag")
	}
	raw := tag
	if strings.HasPrefix(raw, "v") {
		raw = raw[1:]
	}
	return parseVersionString(raw, tag)
}

// ParseCurrentVersion parses the daemon's own version. It accepts an optional
// leading "v" and the same strict SemVer grammar as release tags, plus the
// Debian/RPM package convention that encodes the prerelease "-" as "~"
// (for example "0.2.0~rc.1" for daemon version 0.2.0-rc.1). Release tags
// themselves remain strict SemVer and never accept "~".
func ParseCurrentVersion(v string) (Version, error) {
	v = strings.TrimSpace(v)
	if v == "" {
		return Version{}, newError(ErrCodeCheckFailed, "invalid current version")
	}
	normalized := strings.ReplaceAll(v, "~", "-")
	if !releaseTagShape.MatchString(normalized) || strings.HasSuffix(normalized, ".") || strings.Contains(normalized, "..") {
		return Version{}, newError(ErrCodeCheckFailed, "invalid current version")
	}
	raw := strings.TrimPrefix(normalized, "v")
	ver, err := parseVersionString(raw, v)
	if err != nil {
		return Version{}, newError(ErrCodeCheckFailed, "invalid current version")
	}
	return ver, nil
}

func parseVersionString(raw, original string) (Version, error) {
	ver := Version{Raw: original}
	core := raw
	if i := strings.IndexByte(core, '+'); i >= 0 {
		build := core[i+1:]
		core = core[:i]
		if build == "" {
			return Version{}, newError(ErrCodeCheckFailed, "invalid version")
		}
		parts := strings.Split(build, ".")
		for _, p := range parts {
			if p == "" || !identifierRe.MatchString(p) {
				return Version{}, newError(ErrCodeCheckFailed, "invalid version")
			}
		}
		ver.Build = parts
	}
	if i := strings.IndexByte(core, '-'); i >= 0 {
		pre := core[i+1:]
		core = core[:i]
		if pre == "" {
			return Version{}, newError(ErrCodeCheckFailed, "invalid version")
		}
		parts := strings.Split(pre, ".")
		for _, p := range parts {
			if p == "" || !identifierRe.MatchString(p) {
				return Version{}, newError(ErrCodeCheckFailed, "invalid version")
			}
			if isNumericIdent(p) && len(p) > 1 && p[0] == '0' {
				return Version{}, newError(ErrCodeCheckFailed, "invalid version")
			}
		}
		ver.Pre = parts
		ver.HasPre = true
	}
	parts := strings.Split(core, ".")
	if len(parts) != 3 {
		return Version{}, newError(ErrCodeCheckFailed, "invalid version")
	}
	nums := make([]uint64, 3)
	for i, p := range parts {
		if p == "" || len(p) > 1 && p[0] == '0' {
			return Version{}, newError(ErrCodeCheckFailed, "invalid version")
		}
		n, err := strconv.ParseUint(p, 10, 64)
		if err != nil {
			return Version{}, newError(ErrCodeCheckFailed, "invalid version")
		}
		nums[i] = n
	}
	ver.Major, ver.Minor, ver.Patch = nums[0], nums[1], nums[2]
	return ver, nil
}

func isNumericIdent(s string) bool {
	if s == "" {
		return false
	}
	for i := 0; i < len(s); i++ {
		if s[i] < '0' || s[i] > '9' {
			return false
		}
	}
	return true
}

// CompareVersions returns -1, 0, or 1 per SemVer 2.0 precedence (build ignored).
func CompareVersions(a, b Version) int {
	if c := cmpUint(a.Major, b.Major); c != 0 {
		return c
	}
	if c := cmpUint(a.Minor, b.Minor); c != 0 {
		return c
	}
	if c := cmpUint(a.Patch, b.Patch); c != 0 {
		return c
	}
	switch {
	case !a.HasPre && !b.HasPre:
		return 0
	case !a.HasPre && b.HasPre:
		return 1
	case a.HasPre && !b.HasPre:
		return -1
	}
	n := len(a.Pre)
	if len(b.Pre) < n {
		n = len(b.Pre)
	}
	for i := 0; i < n; i++ {
		pa, pb := a.Pre[i], b.Pre[i]
		if pa == pb {
			continue
		}
		an, bn := isNumericIdent(pa), isNumericIdent(pb)
		switch {
		case an && bn:
			if len(pa) != len(pb) {
				if len(pa) < len(pb) {
					return -1
				}
				return 1
			}
			if pa < pb {
				return -1
			}
			return 1
		case an:
			return -1
		case bn:
			return 1
		default:
			if pa < pb {
				return -1
			}
			return 1
		}
	}
	if len(a.Pre) < len(b.Pre) {
		return -1
	}
	if len(a.Pre) > len(b.Pre) {
		return 1
	}
	return 0
}

func cmpUint(a, b uint64) int {
	switch {
	case a < b:
		return -1
	case a > b:
		return 1
	default:
		return 0
	}
}
