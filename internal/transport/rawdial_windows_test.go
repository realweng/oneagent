//go:build windows

package transport

import (
	"net"
	"time"

	"golang.org/x/sys/windows"
)

// rawDialLocal opens an unauthenticated Named Pipe connection for tests that need to send
// a frame before the auth.hello handshake. The endpoint is normalized like DialNamedPipe.
func rawDialLocal(endpoint string) (net.Conn, error) {
	name, err := normalizePipeName(endpoint)
	if err != nil {
		return nil, err
	}
	namePtr, err := windows.UTF16PtrFromString(name)
	if err != nil {
		return nil, err
	}
	deadline := time.Now().Add(pipeDefaultConnectTimeout)
	for {
		h, derr := windows.CreateFile(
			namePtr,
			windows.GENERIC_READ|windows.GENERIC_WRITE,
			0,
			nil,
			windows.OPEN_EXISTING,
			windows.FILE_FLAG_OVERLAPPED,
			0,
		)
		if derr == nil {
			mode := uint32(windows.PIPE_READMODE_BYTE)
			_ = windows.SetNamedPipeHandleState(h, &mode, nil, nil)
			return &pipeConn{h: h, name: name}, nil
		}
		if (derr == windows.ERROR_PIPE_BUSY || derr == windows.ERROR_FILE_NOT_FOUND) && time.Now().Before(deadline) {
			time.Sleep(20 * time.Millisecond)
			continue
		}
		return nil, derr
	}
}
