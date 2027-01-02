//go:build windows

package platform

import (
	"errors"
	"fmt"

	"golang.org/x/sys/windows"
)

// CurrentUserSID returns the string SID (S-1-...) of the current process user token.
func CurrentUserSID() (string, error) {
	token := windows.GetCurrentProcessToken()
	tu, err := token.GetTokenUser()
	if err != nil {
		return "", fmt.Errorf("get token user: %w", err)
	}
	if tu == nil || tu.User.Sid == nil {
		return "", errors.New("token user has no SID")
	}
	sid := tu.User.Sid.String()
	if sid == "" {
		return "", errors.New("empty user SID")
	}
	return sid, nil
}

// DefaultWindowsPipeName returns the per-user, per-login-session control-plane
// Named Pipe endpoint: \\.\pipe\oneagentd-<user_sid>[-<session_scope>].
func DefaultWindowsPipeName() (string, error) {
	sid, err := CurrentUserSID()
	if err != nil {
		return "", err
	}
	name := `\\.\pipe\oneagentd-` + sid
	if scope := SessionScopeKey(); scope != "" {
		name += "-" + scope
	}
	return name, nil
}

func defaultWindowsPipeName() (string, error) {
	return DefaultWindowsPipeName()
}
