//go:build windows

package platform

import (
	"fmt"

	"golang.org/x/sys/windows"
)

// platformSessionScopeKey returns the Windows Terminal Services session ID.
func platformSessionScopeKey() string {
	var sessionID uint32
	if err := windows.ProcessIdToSessionId(windows.GetCurrentProcessId(), &sessionID); err != nil {
		return ""
	}
	return fmt.Sprintf("win-%d", sessionID)
}
