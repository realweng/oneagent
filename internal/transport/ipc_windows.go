//go:build windows

package transport

import (
	"errors"
	"fmt"
	"hash/fnv"
	"io"
	"net"
	"os"
	"strings"
	"sync"
	"sync/atomic"
	"time"
	"unsafe"

	"golang.org/x/sys/windows"

	"oneagent/internal/platform"
)

const (
	pipePrefix                = `\\.\pipe\`
	pipeBufferSize            = 64 * 1024
	pipeAccessFlags           = windows.PIPE_ACCESS_DUPLEX | windows.FILE_FLAG_OVERLAPPED
	pipeModeFlags             = windows.PIPE_TYPE_BYTE | windows.PIPE_READMODE_BYTE | windows.PIPE_WAIT | windows.PIPE_REJECT_REMOTE_CLIENTS
	pipeDefaultConnectTimeout = 3 * time.Second
)

var (
	_ net.Listener = (*pipeListener)(nil)
	_ net.Conn     = (*pipeConn)(nil)
)

// pipeAddr implements net.Addr for Windows Named Pipe endpoints.
type pipeAddr string

func (a pipeAddr) Network() string { return "pipe" }
func (a pipeAddr) String() string  { return string(a) }

// pipeSecuritySDDL builds a protected DACL granting full access only to the current
// user SID. No Everyone/Anonymous/Remote ACEs are present.
func pipeSecuritySDDL(sid string) (string, error) {
	sid = strings.TrimSpace(sid)
	if sid == "" || !strings.HasPrefix(sid, "S-") {
		return "", fmt.Errorf("invalid user SID for named pipe DACL: %q", sid)
	}
	// D:P = protected DACL, A = allow, GA = GENERIC_ALL, SID = current user only.
	return "D:P(A;;GA;;;" + sid + ")", nil
}

// namedPipeSecurityAttributes builds the SecurityAttributes used by CreateNamedPipe.
// The returned descriptor must stay alive for the lifetime of the pipe listener.
func namedPipeSecurityAttributes() (*windows.SecurityAttributes, *windows.SECURITY_DESCRIPTOR, error) {
	sid, err := platform.CurrentUserSID()
	if err != nil {
		return nil, nil, err
	}
	sddl, err := pipeSecuritySDDL(sid)
	if err != nil {
		return nil, nil, err
	}
	sd, err := windows.SecurityDescriptorFromString(sddl)
	if err != nil {
		return nil, nil, fmt.Errorf("build named pipe security descriptor: %w", err)
	}
	sa := &windows.SecurityAttributes{
		Length:             uint32(unsafe.Sizeof(windows.SecurityAttributes{})),
		SecurityDescriptor: sd,
		InheritHandle:      0,
	}
	return sa, sd, nil
}

// normalizePipeName ensures endpoint is a valid \\.\pipe\... name. A non-pipe
// endpoint (for example a test path) maps deterministically to a per-endpoint
// pipe by trimming whitespace and hashing the trimmed endpoint as-is (no extra
// lexical clean; callers with filesystem paths clean first via filepath.Join in
// platform.PathsFromRoot, matching the Windows client's JoinWindowsPath).
func normalizePipeName(endpoint string) (string, error) {
	endpoint = strings.TrimSpace(endpoint)
	if endpoint == "" {
		return "", errors.New("empty named pipe endpoint")
	}
	if strings.HasPrefix(strings.ToLower(endpoint), pipePrefix) {
		return endpoint, nil
	}
	if !strings.ContainsAny(endpoint, `/\:`) {
		return pipePrefix + endpoint, nil
	}
	h := fnv.New32a()
	_, _ = h.Write([]byte(endpoint))
	return fmt.Sprintf("%soneagentd-test-%08x", pipePrefix, h.Sum32()), nil
}

// pipeListener is a multi-instance byte-mode Named Pipe net.Listener.
type pipeListener struct {
	name string
	sa   *windows.SecurityAttributes
	sd   *windows.SECURITY_DESCRIPTOR

	mu                sync.Mutex
	closed            bool
	pendingHandle     windows.Handle
	pendingEvent      windows.Handle
	pendingOverlapped *windows.Overlapped
}

// ListenLocal binds the platform-native local IPC endpoint. On Windows this creates
// a current-user-only Named Pipe with PIPE_REJECT_REMOTE_CLIENTS semantics.
func ListenLocal(endpoint string) (net.Listener, error) {
	return ListenNamedPipe(endpoint)
}

// ListenNamedPipe starts a Named Pipe listener at endpoint (or a normalized pipe name).
func ListenNamedPipe(endpoint string) (net.Listener, error) {
	name, err := normalizePipeName(endpoint)
	if err != nil {
		return nil, err
	}
	sa, sd, err := namedPipeSecurityAttributes()
	if err != nil {
		return nil, err
	}
	return &pipeListener{name: name, sa: sa, sd: sd}, nil
}

func (l *pipeListener) Accept() (net.Conn, error) {
	namePtr, err := windows.UTF16PtrFromString(l.name)
	if err != nil {
		return nil, err
	}
	h, err := windows.CreateNamedPipe(
		namePtr,
		pipeAccessFlags,
		pipeModeFlags,
		windows.PIPE_UNLIMITED_INSTANCES,
		pipeBufferSize,
		pipeBufferSize,
		0,
		l.sa,
	)
	if err != nil {
		l.mu.Lock()
		closed := l.closed
		l.mu.Unlock()
		if closed {
			return nil, net.ErrClosed
		}
		return nil, fmt.Errorf("create named pipe %s: %w", l.name, err)
	}
	ev, err := windows.CreateEvent(nil, 1, 0, nil)
	if err != nil {
		_ = windows.CloseHandle(h)
		return nil, fmt.Errorf("create named pipe event: %w", err)
	}
	ov := &windows.Overlapped{HEvent: ev}

	l.mu.Lock()
	if l.closed {
		l.mu.Unlock()
		_ = windows.CloseHandle(ev)
		_ = windows.CloseHandle(h)
		return nil, net.ErrClosed
	}
	l.pendingHandle = h
	l.pendingEvent = ev
	l.pendingOverlapped = ov
	l.mu.Unlock()

	err = windows.ConnectNamedPipe(h, ov)
	connectedImmediately := false
	switch {
	case err == nil || errors.Is(err, windows.ERROR_PIPE_CONNECTED):
		connectedImmediately = true
	case errors.Is(err, windows.ERROR_IO_PENDING):
		// Wait below.
	default:
		l.mu.Lock()
		closed := l.closed
		if l.pendingHandle == h {
			l.pendingHandle = 0
			l.pendingEvent = 0
			l.pendingOverlapped = nil
		}
		l.mu.Unlock()
		_ = windows.CloseHandle(ev)
		if !closed {
			_ = windows.CloseHandle(h)
			return nil, fmt.Errorf("connect named pipe %s: %w", l.name, err)
		}
		return nil, net.ErrClosed
	}

	if !connectedImmediately {
		event, werr := windows.WaitForSingleObject(ev, windows.INFINITE)
		l.mu.Lock()
		closed := l.closed
		if l.pendingHandle == h {
			l.pendingHandle = 0
			l.pendingEvent = 0
			l.pendingOverlapped = nil
		}
		l.mu.Unlock()
		if closed {
			_ = windows.CloseHandle(ev)
			return nil, net.ErrClosed
		}
		if werr != nil || event != uint32(windows.WAIT_OBJECT_0) {
			_ = windows.CancelIoEx(h, ov)
			_ = windows.CloseHandle(ev)
			_ = windows.CloseHandle(h)
			if werr != nil {
				return nil, fmt.Errorf("wait for pipe connection: %w", werr)
			}
			return nil, fmt.Errorf("wait for pipe connection: status %d", event)
		}
		var done uint32
		if gerr := windows.GetOverlappedResult(h, ov, &done, false); gerr != nil {
			_ = windows.CloseHandle(ev)
			_ = windows.CloseHandle(h)
			l.mu.Lock()
			closed = l.closed
			l.mu.Unlock()
			if closed {
				return nil, net.ErrClosed
			}
			return nil, fmt.Errorf("pipe connection result: %w", gerr)
		}
	} else {
		l.mu.Lock()
		closed := l.closed
		if l.pendingHandle == h {
			l.pendingHandle = 0
			l.pendingEvent = 0
			l.pendingOverlapped = nil
		}
		l.mu.Unlock()
		if closed {
			_ = windows.CloseHandle(ev)
			return nil, net.ErrClosed
		}
	}

	_ = windows.CloseHandle(ev)
	return &pipeConn{h: h, name: l.name}, nil
}

func (l *pipeListener) Close() error {
	l.mu.Lock()
	if l.closed {
		l.mu.Unlock()
		return nil
	}
	l.closed = true
	h := l.pendingHandle
	ev := l.pendingEvent
	ov := l.pendingOverlapped
	l.pendingHandle = 0
	l.pendingEvent = 0
	l.pendingOverlapped = nil
	l.mu.Unlock()
	if h != 0 {
		if ov != nil {
			_ = windows.CancelIoEx(h, ov)
		}
		if ev != 0 {
			_ = windows.SetEvent(ev)
		}
		_ = windows.CloseHandle(h)
	}
	return nil
}

func (l *pipeListener) Addr() net.Addr {
	return pipeAddr(l.name)
}

// pipeConn is an overlapped, full-duplex byte-mode Named Pipe net.Conn.
type pipeConn struct {
	h    windows.Handle
	name string

	writeMu   sync.Mutex
	readDL    atomic.Int64 // UnixNano; 0 means no deadline
	writeDL   atomic.Int64
	closed    atomic.Bool
	closeOnce sync.Once
	closeErr  error
}

func (c *pipeConn) Read(p []byte) (int, error) {
	if len(p) == 0 {
		return 0, nil
	}
	if c.closed.Load() {
		return 0, net.ErrClosed
	}
	ev, err := windows.CreateEvent(nil, 1, 0, nil)
	if err != nil {
		return 0, err
	}
	ov := &windows.Overlapped{HEvent: ev}
	var done uint32
	err = windows.ReadFile(c.h, p, &done, ov)
	if err == nil {
		_ = windows.CloseHandle(ev)
		if done == 0 {
			return 0, io.EOF
		}
		return int(done), nil
	}
	if !errors.Is(err, windows.ERROR_IO_PENDING) {
		_ = windows.CloseHandle(ev)
		return 0, c.mapIOError(err, false)
	}
	timeoutMs, expired := deadlineWaitMillis(c.readDL.Load())
	if expired {
		_ = windows.CancelIoEx(c.h, ov)
		var aborted uint32
		_ = windows.GetOverlappedResult(c.h, ov, &aborted, true)
		_ = windows.CloseHandle(ev)
		return 0, os.ErrDeadlineExceeded
	}
	n, werr := c.waitOverlapped(ov, ev, timeoutMs, false)
	_ = windows.CloseHandle(ev)
	if werr != nil {
		return 0, werr
	}
	if n == 0 {
		return 0, io.EOF
	}
	return int(n), nil
}

func (c *pipeConn) Write(p []byte) (int, error) {
	if len(p) == 0 {
		return 0, nil
	}
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	written := 0
	for written < len(p) {
		if c.closed.Load() {
			return written, net.ErrClosed
		}
		timeoutMs, expired := deadlineWaitMillis(c.writeDL.Load())
		if expired {
			return written, os.ErrDeadlineExceeded
		}
		ev, err := windows.CreateEvent(nil, 1, 0, nil)
		if err != nil {
			return written, err
		}
		ov := &windows.Overlapped{HEvent: ev}
		var done uint32
		err = windows.WriteFile(c.h, p[written:], &done, ov)
		if err == nil {
			_ = windows.CloseHandle(ev)
			if done == 0 {
				return written, io.ErrShortWrite
			}
			written += int(done)
			continue
		}
		if !errors.Is(err, windows.ERROR_IO_PENDING) {
			_ = windows.CloseHandle(ev)
			return written, c.mapIOError(err, true)
		}
		n, werr := c.waitOverlapped(ov, ev, timeoutMs, true)
		_ = windows.CloseHandle(ev)
		if werr != nil {
			return written, werr
		}
		if n == 0 {
			return written, io.ErrShortWrite
		}
		written += int(n)
	}
	return written, nil
}

func (c *pipeConn) waitOverlapped(ov *windows.Overlapped, ev windows.Handle, timeoutMs uint32, write bool) (uint32, error) {
	event, werr := windows.WaitForSingleObject(ev, timeoutMs)
	if werr != nil {
		_ = windows.CancelIoEx(c.h, ov)
		var aborted uint32
		_ = windows.GetOverlappedResult(c.h, ov, &aborted, true)
		return 0, c.mapIOError(werr, write)
	}
	switch event {
	case uint32(windows.WAIT_OBJECT_0):
		var done uint32
		if gerr := windows.GetOverlappedResult(c.h, ov, &done, false); gerr != nil {
			return 0, c.mapIOError(gerr, write)
		}
		return done, nil
	case uint32(windows.WAIT_TIMEOUT):
		_ = windows.CancelIoEx(c.h, ov)
		var aborted uint32
		_ = windows.GetOverlappedResult(c.h, ov, &aborted, true)
		return 0, os.ErrDeadlineExceeded
	default:
		_ = windows.CancelIoEx(c.h, ov)
		var aborted uint32
		_ = windows.GetOverlappedResult(c.h, ov, &aborted, true)
		if c.closed.Load() {
			return 0, net.ErrClosed
		}
		return 0, fmt.Errorf("named pipe overlapped wait status %d", event)
	}
}

func (c *pipeConn) mapIOError(err error, write bool) error {
	if err == nil {
		return nil
	}
	if c.closed.Load() {
		return net.ErrClosed
	}
	switch {
	case errors.Is(err, windows.ERROR_BROKEN_PIPE),
		errors.Is(err, windows.ERROR_PIPE_NOT_CONNECTED),
		errors.Is(err, windows.ERROR_NO_DATA):
		if write {
			return io.ErrClosedPipe
		}
		return io.EOF
	case errors.Is(err, windows.ERROR_OPERATION_ABORTED):
		return net.ErrClosed
	default:
		return err
	}
}

func (c *pipeConn) Close() error {
	c.closeOnce.Do(func() {
		c.closed.Store(true)
		// Cancel all pending overlapped I/O before closing the handle so blocked Read/Write
		// calls wake up and observe net.ErrClosed.
		_ = windows.CancelIoEx(c.h, nil)
		c.closeErr = windows.CloseHandle(c.h)
	})
	return c.closeErr
}

func (c *pipeConn) LocalAddr() net.Addr  { return pipeAddr(c.name) }
func (c *pipeConn) RemoteAddr() net.Addr { return pipeAddr(c.name) }

func (c *pipeConn) SetDeadline(t time.Time) error {
	var ns int64
	if !t.IsZero() {
		ns = t.UnixNano()
	}
	c.readDL.Store(ns)
	c.writeDL.Store(ns)
	return nil
}

func (c *pipeConn) SetReadDeadline(t time.Time) error {
	var ns int64
	if !t.IsZero() {
		ns = t.UnixNano()
	}
	c.readDL.Store(ns)
	return nil
}

func (c *pipeConn) SetWriteDeadline(t time.Time) error {
	var ns int64
	if !t.IsZero() {
		ns = t.UnixNano()
	}
	c.writeDL.Store(ns)
	return nil
}

func deadlineWaitMillis(deadlineNano int64) (uint32, bool) {
	if deadlineNano == 0 {
		return windows.INFINITE, false
	}
	remaining := time.Until(time.Unix(0, deadlineNano))
	if remaining <= 0 {
		return 0, true
	}
	ms := remaining.Milliseconds()
	if remaining%time.Millisecond != 0 {
		ms++
	}
	if ms < 1 {
		ms = 1
	}
	const maxWait = int64(^uint32(0) - 1)
	if ms > maxWait {
		ms = maxWait
	}
	return uint32(ms), false
}

// DialLocal connects to the platform-native local IPC endpoint and performs auth.hello.
func DialLocal(endpoint, bootToken string) (*IPCClient, error) {
	return DialNamedPipe(endpoint, bootToken)
}

// DialNamedPipe opens a client Named Pipe handle and performs the auth.hello handshake.
func DialNamedPipe(endpoint, bootToken string) (*IPCClient, error) {
	name, err := normalizePipeName(endpoint)
	if err != nil {
		return nil, err
	}
	namePtr, err := windows.UTF16PtrFromString(name)
	if err != nil {
		return nil, err
	}
	deadline := time.Now().Add(pipeDefaultConnectTimeout)
	var h windows.Handle
	for {
		h, err = windows.CreateFile(
			namePtr,
			windows.GENERIC_READ|windows.GENERIC_WRITE,
			0,
			nil,
			windows.OPEN_EXISTING,
			windows.FILE_FLAG_OVERLAPPED,
			0,
		)
		if err == nil {
			break
		}
		if (errors.Is(err, windows.ERROR_PIPE_BUSY) || errors.Is(err, windows.ERROR_FILE_NOT_FOUND)) && time.Now().Before(deadline) {
			time.Sleep(20 * time.Millisecond)
			continue
		}
		return nil, fmt.Errorf("connect named pipe %s: %w", name, err)
	}
	mode := uint32(windows.PIPE_READMODE_BYTE)
	_ = windows.SetNamedPipeHandleState(h, &mode, nil, nil)
	conn := &pipeConn{h: h, name: name}
	client, err := newAuthenticatedIPCClient(conn, bootToken)
	if err != nil {
		_ = conn.Close()
		return nil, err
	}
	return client, nil
}
