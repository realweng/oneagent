//go:build !windows

package transport

import (
	"net"
	"time"
)

// rawDialLocal opens an unauthenticated connection to the Unix socket endpoint for tests
// that need to send a frame before the auth.hello handshake.
func rawDialLocal(endpoint string) (net.Conn, error) {
	return net.DialTimeout("unix", endpoint, time.Second)
}
