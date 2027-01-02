package platform

import (
	"crypto/rand"
	"encoding/hex"
	"fmt"
	"os"
	"path/filepath"
	"runtime"
)

// RuntimePaths defines OS-specific directories and socket/token locations.
type RuntimePaths struct {
	DataDir       string
	RunDir        string
	SocketPath    string
	BootTokenPath string
	LockPath      string
	// SessionScope is the sanitized OS login-session scope used for default
	// paths. It is empty for explicit ONEAGENT_DATA_DIR overrides and when no
	// reliable platform session identifier is available.
	SessionScope string
}

// DefaultRuntimePaths resolves standard paths for the current OS (or ONEAGENT_DATA_DIR override).
func DefaultRuntimePaths() (RuntimePaths, error) {
	if override := os.Getenv("ONEAGENT_DATA_DIR"); override != "" {
		return PathsFromRoot(override), nil
	}
	home, err := os.UserHomeDir()
	if err != nil {
		return RuntimePaths{}, fmt.Errorf("resolve home dir: %w", err)
	}
	sessionScope := SessionScopeKey()
	switch runtime.GOOS {
	case "darwin":
		base := filepath.Join(home, "Library", "Application Support", "OneAgent")
		paths := PathsFromRoot(sessionScopedRoot(base, sessionScope))
		paths.SessionScope = sessionScope
		return paths, nil
	case "windows":
		localAppData := os.Getenv("LOCALAPPDATA")
		if localAppData == "" {
			localAppData = filepath.Join(home, "AppData", "Local")
		}
		base := filepath.Join(localAppData, "OneAgent")
		paths := PathsFromRoot(sessionScopedRoot(base, sessionScope))
		paths.SessionScope = sessionScope
		pipeName, err := defaultWindowsPipeName()
		if err != nil {
			return RuntimePaths{}, fmt.Errorf("resolve windows named pipe: %w", err)
		}
		paths.SocketPath = pipeName
		return paths, nil
	default: // linux and others
		dataHome := os.Getenv("XDG_DATA_HOME")
		if dataHome == "" {
			dataHome = filepath.Join(home, ".local", "share")
		}
		dataBase := filepath.Join(dataHome, "oneagent")
		dataDir := sessionScopedRoot(dataBase, sessionScope)
		runtimeBase := os.Getenv("XDG_RUNTIME_DIR")
		var runDir string
		if runtimeBase != "" {
			runDir = sessionScopedRoot(filepath.Join(runtimeBase, "oneagent"), sessionScope)
		} else {
			runDir = filepath.Join(dataDir, "run")
		}
		return RuntimePaths{
			DataDir:       dataDir,
			RunDir:        runDir,
			SocketPath:    filepath.Join(runDir, "oneagentd.sock"),
			BootTokenPath: filepath.Join(runDir, "ipc_boot_token"),
			LockPath:      filepath.Join(runDir, "oneagentd.lock"),
			SessionScope:  sessionScope,
		}, nil
	}
}

// PathsFromRoot builds a self-contained RuntimePaths tree under root (used for tests & overrides).
func PathsFromRoot(root string) RuntimePaths {
	runDir := filepath.Join(root, "run")
	return RuntimePaths{
		DataDir:       root,
		RunDir:        runDir,
		SocketPath:    filepath.Join(runDir, "oneagentd.sock"),
		BootTokenPath: filepath.Join(runDir, "ipc_boot_token"),
		LockPath:      filepath.Join(runDir, "oneagentd.lock"),
	}
}

// WriteBootToken generates a fresh 256-bit random token and writes it with 0600 permissions.
func WriteBootToken(tokenPath string) (string, error) {
	if err := os.MkdirAll(filepath.Dir(tokenPath), 0o700); err != nil {
		return "", err
	}
	var raw [32]byte
	if _, err := rand.Read(raw[:]); err != nil {
		return "", err
	}
	tok := hex.EncodeToString(raw[:])
	tmp := tokenPath + ".tmp"
	if err := os.WriteFile(tmp, []byte(tok+"\n"), 0o600); err != nil {
		return "", err
	}
	if err := os.Chmod(tmp, 0o600); err != nil {
		_ = os.Remove(tmp)
		return "", err
	}
	if err := os.Rename(tmp, tokenPath); err != nil {
		_ = os.Remove(tmp)
		return "", err
	}
	return tok, nil
}
