package platform

import (
	"os"
	"path/filepath"
	"strings"
)

// SessionScopeKey resolves the sanitized login-session scope for the current
// process. An explicit ONEAGENT_SESSION_ID override is honored first for
// deterministic tests/automation; otherwise each OS provides its native login
// session identifier. An empty result means no reliable session identifier is
// available and callers should retain the legacy per-user path layout.
func SessionScopeKey() string {
	if raw := strings.TrimSpace(os.Getenv("ONEAGENT_SESSION_ID")); raw != "" {
		if key := sanitizeSessionKey("custom-" + raw); key != "" {
			return key
		}
	}
	if raw := strings.TrimSpace(platformSessionScopeKey()); raw != "" {
		if key := sanitizeSessionKey(raw); key != "" {
			return key
		}
	}
	return ""
}

// sanitizeSessionKey applies byte-wise, cross-platform-identical sanitization:
// keep ASCII [A-Za-z0-9._-], replace everything else with '-', cap at 64 bytes,
// and reject empty/'.'/'..' results. The output is safe as one path component.
func sanitizeSessionKey(raw string) string {
	raw = strings.TrimSpace(raw)
	if raw == "" {
		return ""
	}
	out := make([]byte, 0, len(raw))
	for i := 0; i < len(raw) && len(out) < 64; i++ {
		c := raw[i]
		if (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9') ||
			c == '.' || c == '_' || c == '-' {
			out = append(out, c)
		} else {
			out = append(out, '-')
		}
	}
	key := string(out)
	if key == "" || key == "." || key == ".." {
		return ""
	}
	return key
}

func sessionScopedRoot(base, key string) string {
	if key == "" {
		return base
	}
	return filepath.Join(base, "sessions", key)
}
