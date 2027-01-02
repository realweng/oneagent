//go:build linux

package platform

import (
	"os"
	"strings"
)

// platformSessionScopeKey prefers the process-independent kernel audit session
// ID from /proc/self/sessionid (4294967295 means unset), then logind's
// XDG_SESSION_ID fallback. Preferring the kernel ID keeps GUI, terminal, and
// ssh processes inside one login session on the same scope even when some
// processes lack XDG_SESSION_ID in their environment.
func platformSessionScopeKey() string {
	if b, err := os.ReadFile("/proc/self/sessionid"); err == nil {
		raw := strings.TrimSpace(string(b))
		if raw != "" && raw != "4294967295" {
			return "audit-" + raw
		}
	}
	if raw := strings.TrimSpace(os.Getenv("XDG_SESSION_ID")); raw != "" {
		return "xdg-" + raw
	}
	return ""
}
