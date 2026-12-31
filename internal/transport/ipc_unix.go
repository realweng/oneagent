//go:build !windows

package transport

import (
	"fmt"
	"net"
	"os"
	"path/filepath"
	"time"
)

// ListenUnix binds a 0600 Unix domain socket inside a 0700 directory.
func ListenUnix(socketPath string) (net.Listener, error) {
	dir := filepath.Dir(socketPath)
	if err := os.MkdirAll(dir, 0o700); err != nil {
		return nil, fmt.Errorf("mkdir socket dir: %w", err)
	}
	_ = os.Chmod(dir, 0o700)
	_ = os.Remove(socketPath)
	ln, err := net.Listen("unix", socketPath)
	if err != nil {
		return nil, fmt.Errorf("listen unix %s: %w", socketPath, err)
	}
	if err := os.Chmod(socketPath, 0o600); err != nil {
		_ = ln.Close()
		return nil, fmt.Errorf("chmod socket: %w", err)
	}
	return ln, nil
}

// ListenLocal binds the platform-native local IPC endpoint. On Unix this is a 0600
// Unix domain socket; on Windows it is a current-user-only Named Pipe.
func ListenLocal(endpoint string) (net.Listener, error) {
	return ListenUnix(endpoint)
}

// DialUnix connects to a local Unix domain socket and performs auth.hello.
func DialUnix(socketPath, bootToken string) (*IPCClient, error) {
	conn, err := net.DialTimeout("unix", socketPath, 3*time.Second)
	if err != nil {
		return nil, err
	}
	return newAuthenticatedIPCClient(conn, bootToken)
}

// DialLocal connects to the platform-native local IPC endpoint and performs auth.hello.
func DialLocal(endpoint, bootToken string) (*IPCClient, error) {
	return DialUnix(endpoint, bootToken)
}
