package transport

import (
	"context"
	"crypto/subtle"
	"encoding/binary"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net"
	"os"
	"path/filepath"
	"sync"
	"time"

	"oneagent/internal/diag"
)

// RPCRequest is a 4-byte length-prefixed JSON-RPC 2.0 request frame.
type RPCRequest struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      any             `json:"id,omitempty"`
	Method  string          `json:"method"`
	Params  json.RawMessage `json:"params,omitempty"`
	TraceID string          `json:"trace_id,omitempty"`
}

// RPCErrorObj is a JSON-RPC 2.0 error object with a stable, locale-independent error_code.
type RPCErrorObj struct {
	Code      int    `json:"code"`
	ErrorCode string `json:"error_code,omitempty"`
	Message   string `json:"message"`
}

func (e *RPCErrorObj) Error() string {
	if e.ErrorCode != "" {
		return fmt.Sprintf("rpc error %d (%s): %s", e.Code, e.ErrorCode, e.Message)
	}
	return fmt.Sprintf("rpc error %d: %s", e.Code, e.Message)
}

// RPCResponse is a 4-byte length-prefixed JSON-RPC 2.0 response frame.
type RPCResponse struct {
	JSONRPC string       `json:"jsonrpc"`
	ID      any          `json:"id,omitempty"`
	Result  any          `json:"result,omitempty"`
	Error   *RPCErrorObj `json:"error,omitempty"`
	TraceID string       `json:"trace_id,omitempty"`
}

const (
	CodeInvalidRequest  = -32600
	CodeMethodNotFound  = -32601
	CodeInvalidParams   = -32602
	CodeInternalError   = -32603
	CodeUnauthenticated = -32001
)

// Stable, locale-independent error codes consumed by UI localization and CLI tooling.
const (
	ErrCodeUnauthenticated   = "ERR_UNAUTHENTICATED"
	ErrCodeInvalidRequest    = "ERR_INVALID_REQUEST"
	ErrCodeInvalidParams     = "ERR_INVALID_PARAMS"
	ErrCodeMethodNotFound    = "ERR_METHOD_NOT_FOUND"
	ErrCodeInternal          = "ERR_INTERNAL"
	ErrCodeApprovalExpired   = "ERR_APPROVAL_EXPIRED"
	ErrCodeApprovalNotFound  = "ERR_APPROVAL_NOT_FOUND"
	ErrCodeApprovalFinalized = "ERR_APPROVAL_FINALIZED"
	ErrCodePathEscape        = "ERR_PATH_ESCAPE"
	ErrCodeSymlinkBlocked    = "ERR_SYMLINK_BLOCKED"
	ErrCodeNonTTYBlocked     = "ERR_NON_TTY_BLOCKED"
	ErrCodeLeaseInvalid      = "ERR_LEASE_INVALID"
	ErrCodeLeaseRevoked      = "ERR_LEASE_REVOKED"
	ErrCodeLeaseExpired      = "ERR_LEASE_EXPIRED"
)

// HandlerFunc handles one authenticated control-plane JSON-RPC method.
type HandlerFunc func(ctx context.Context, params json.RawMessage) (any, *RPCErrorObj)

// IPCServer serves length-prefixed JSON-RPC over a local Unix Domain Socket (or test listener).
type IPCServer struct {
	bootToken   string
	authTimeout time.Duration
	handlers    map[string]HandlerFunc
	mu          sync.RWMutex
	ln          net.Listener
	conns       map[net.Conn]struct{}
	wg          sync.WaitGroup
}

// NewIPCServer creates an IPCServer requiring bootToken on the first auth.hello frame.
func NewIPCServer(bootToken string) *IPCServer {
	return &IPCServer{
		bootToken:   bootToken,
		authTimeout: 5 * time.Second,
		handlers:    make(map[string]HandlerFunc),
		conns:       make(map[net.Conn]struct{}),
	}
}

// Handle registers a method handler.
func (s *IPCServer) Handle(method string, fn HandlerFunc) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.handlers[method] = fn
}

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

// Serve accepts connections on ln until ctx is canceled or ln is closed.
func (s *IPCServer) Serve(ctx context.Context, ln net.Listener) error {
	s.mu.Lock()
	s.ln = ln
	s.mu.Unlock()

	go func() {
		<-ctx.Done()
		_ = ln.Close()
		s.mu.Lock()
		for c := range s.conns {
			_ = c.Close()
		}
		s.mu.Unlock()
	}()

	for {
		conn, err := ln.Accept()
		if err != nil {
			if ctx.Err() != nil || errors.Is(err, net.ErrClosed) {
				s.wg.Wait()
				return nil
			}
			return err
		}
		s.mu.Lock()
		s.conns[conn] = struct{}{}
		s.mu.Unlock()

		s.wg.Add(1)
		go func(c net.Conn) {
			defer func() {
				s.mu.Lock()
				delete(s.conns, c)
				s.mu.Unlock()
				s.wg.Done()
			}()
			s.serveConn(ctx, c)
		}(conn)
	}
}

func (s *IPCServer) serveConn(ctx context.Context, conn net.Conn) {
	defer conn.Close()

	// Enforce first-frame auth.hello within authTimeout.
	_ = conn.SetReadDeadline(time.Now().Add(s.authTimeout))
	raw, authReadDur, err := readFrameTimed(conn)
	if err != nil {
		return
	}
	authStart := time.Now()
	var authReq RPCRequest
	if err := json.Unmarshal(raw, &authReq); err != nil || authReq.Method != "auth.hello" {
		authTraceID := authReq.TraceID
		if authTraceID == "" && diag.Enabled() {
			authTraceID = diag.NewTraceID()
		}
		bytesOut, writeDur, _ := writeRPCRespTimed(conn, RPCResponse{
			JSONRPC: "2.0",
			ID:      authReq.ID,
			TraceID: authTraceID,
			Error:   &RPCErrorObj{Code: CodeUnauthenticated, ErrorCode: ErrCodeUnauthenticated, Message: "first frame must be auth.hello"},
		})
		if diag.Enabled() {
			diag.RecordEvent(diag.ContextWithTraceID(ctx, authTraceID), "ipc", "auth.hello",
				slog.Float64("dur_ms", diag.RoundMS(time.Since(authStart)+authReadDur)),
				slog.Float64("read_ms", diag.RoundMS(authReadDur)),
				slog.Float64("write_ms", diag.RoundMS(writeDur)),
				slog.Int("bytes_in", len(raw)),
				slog.Int("bytes_out", bytesOut),
				slog.String("err_code", ErrCodeUnauthenticated),
			)
		}
		return
	}
	authTraceID := authReq.TraceID
	if authTraceID == "" && diag.Enabled() {
		authTraceID = diag.NewTraceID()
	}
	var hello struct {
		Token string `json:"ipc_boot_token"`
	}
	if err := json.Unmarshal(authReq.Params, &hello); err != nil ||
		subtle.ConstantTimeCompare([]byte(hello.Token), []byte(s.bootToken)) != 1 {
		bytesOut, writeDur, _ := writeRPCRespTimed(conn, RPCResponse{
			JSONRPC: "2.0",
			ID:      authReq.ID,
			TraceID: authTraceID,
			Error:   &RPCErrorObj{Code: CodeUnauthenticated, ErrorCode: ErrCodeUnauthenticated, Message: "invalid ipc_boot_token"},
		})
		if diag.Enabled() {
			diag.RecordEvent(diag.ContextWithTraceID(ctx, authTraceID), "ipc", "auth.hello",
				slog.Float64("dur_ms", diag.RoundMS(time.Since(authStart)+authReadDur)),
				slog.Float64("read_ms", diag.RoundMS(authReadDur)),
				slog.Float64("write_ms", diag.RoundMS(writeDur)),
				slog.Int("bytes_in", len(raw)),
				slog.Int("bytes_out", bytesOut),
				slog.Int("token_bytes", len(hello.Token)),
				slog.String("err_code", ErrCodeUnauthenticated),
			)
		}
		return
	}
	authBytesOut, authWriteDur, err := writeRPCRespTimed(conn, RPCResponse{
		JSONRPC: "2.0",
		ID:      authReq.ID,
		TraceID: authTraceID,
		Result:  map[string]any{"authenticated": true},
	})
	if diag.Enabled() {
		diag.RecordEvent(diag.ContextWithTraceID(ctx, authTraceID), "ipc", "auth.hello",
			slog.Float64("dur_ms", diag.RoundMS(time.Since(authStart)+authReadDur)),
			slog.Float64("read_ms", diag.RoundMS(authReadDur)),
			slog.Float64("write_ms", diag.RoundMS(authWriteDur)),
			slog.Int("bytes_in", len(raw)),
			slog.Int("bytes_out", authBytesOut),
			slog.Int("token_bytes", len(hello.Token)),
		)
	}
	if err != nil {
		return
	}
	// Clear auth deadline for subsequent requests.
	_ = conn.SetReadDeadline(time.Time{})

	for {
		if ctx.Err() != nil {
			return
		}
		payload, readDur, err := readFrameTimed(conn)
		if err != nil {
			return
		}
		reqStart := time.Now()
		var req RPCRequest
		if err := json.Unmarshal(payload, &req); err != nil {
			bytesOut, writeDur, _ := writeRPCRespTimed(conn, RPCResponse{
				JSONRPC: "2.0",
				Error:   &RPCErrorObj{Code: CodeInvalidRequest, ErrorCode: ErrCodeInvalidRequest, Message: "malformed json-rpc request"},
			})
			if diag.Enabled() {
				diag.RecordEvent(ctx, "ipc", "invalid_request",
					slog.Float64("dur_ms", diag.RoundMS(time.Since(reqStart)+readDur)),
					slog.Float64("read_ms", diag.RoundMS(readDur)),
					slog.Float64("write_ms", diag.RoundMS(writeDur)),
					slog.Int("bytes_in", len(payload)),
					slog.Int("bytes_out", bytesOut),
					slog.String("err_code", ErrCodeInvalidRequest),
				)
			}
			continue
		}

		traceID := req.TraceID
		if traceID == "" && diag.Enabled() {
			traceID = diag.NewTraceID()
		}
		reqCtx := ctx
		if traceID != "" {
			reqCtx = diag.ContextWithTraceID(ctx, traceID)
		}

		s.mu.RLock()
		h, ok := s.handlers[req.Method]
		s.mu.RUnlock()
		if !ok {
			bytesOut, writeDur, _ := writeRPCRespTimed(conn, RPCResponse{
				JSONRPC: "2.0",
				ID:      req.ID,
				TraceID: traceID,
				Error:   &RPCErrorObj{Code: CodeMethodNotFound, ErrorCode: ErrCodeMethodNotFound, Message: fmt.Sprintf("unknown method %q", req.Method)},
			})
			if diag.Enabled() {
				diag.RecordEvent(reqCtx, "ipc", req.Method,
					slog.Float64("dur_ms", diag.RoundMS(time.Since(reqStart)+readDur)),
					slog.Float64("read_ms", diag.RoundMS(readDur)),
					slog.Float64("write_ms", diag.RoundMS(writeDur)),
					slog.Int("bytes_in", len(payload)),
					slog.Int("bytes_out", bytesOut),
					slog.String("err_code", ErrCodeMethodNotFound),
				)
			}
			continue
		}

		var dispatchStart time.Time
		if diag.Enabled() {
			dispatchStart = time.Now()
		}
		res, rpcErr := h(reqCtx, req.Params)
		var dispatchDur time.Duration
		if diag.Enabled() {
			dispatchDur = time.Since(dispatchStart)
		}

		resp := RPCResponse{JSONRPC: "2.0", ID: req.ID, TraceID: traceID}
		if rpcErr != nil {
			resp.Error = rpcErr
		} else {
			resp.Result = res
		}
		bytesOut, writeDur, writeErr := writeRPCRespTimed(conn, resp)
		if diag.Enabled() {
			attrs := []slog.Attr{
				slog.Float64("dur_ms", diag.RoundMS(time.Since(reqStart)+readDur)),
				slog.Float64("read_ms", diag.RoundMS(readDur)),
				slog.Float64("dispatch_ms", diag.RoundMS(dispatchDur)),
				slog.Float64("write_ms", diag.RoundMS(writeDur)),
				slog.Int("bytes_in", len(payload)),
				slog.Int("bytes_out", bytesOut),
			}
			if rpcErr != nil && rpcErr.ErrorCode != "" {
				attrs = append(attrs, slog.String("err_code", rpcErr.ErrorCode))
			} else if writeErr != nil {
				attrs = append(attrs, slog.String("err_code", ErrCodeInternal))
			}
			diag.RecordEvent(reqCtx, "ipc", req.Method, attrs...)
		}
		if writeErr != nil {
			return
		}
	}
}

func readFrameTimed(r io.Reader) ([]byte, time.Duration, error) {
	var hdr [4]byte
	if _, err := io.ReadFull(r, hdr[:]); err != nil {
		return nil, 0, err
	}
	var start time.Time
	if diag.Enabled() {
		start = time.Now()
	}
	n := binary.BigEndian.Uint32(hdr[:])
	if n == 0 {
		return nil, 0, ErrEmptyFrame
	}
	if n > MaxFrameBytes {
		return nil, 0, fmt.Errorf("%w: %d bytes", ErrFrameTooLarge, n)
	}
	buf := make([]byte, n)
	if _, err := io.ReadFull(r, buf); err != nil {
		return nil, 0, err
	}
	var dur time.Duration
	if diag.Enabled() {
		dur = time.Since(start)
	}
	return buf, dur, nil
}

func writeRPCRespTimed(conn net.Conn, resp RPCResponse) (int, time.Duration, error) {
	var start time.Time
	if diag.Enabled() {
		start = time.Now()
	}
	b, err := json.Marshal(resp)
	if err != nil {
		return 0, 0, err
	}
	err = WriteFrame(conn, b)
	var dur time.Duration
	if diag.Enabled() {
		dur = time.Since(start)
	}
	return len(b), dur, err
}

// IPCClient is a lightweight length-prefixed JSON-RPC client for CLI subcommands and tests.
type IPCClient struct {
	conn   net.Conn
	mu     sync.Mutex
	nextID uint64
}

// DialUnix connects to a local Unix domain socket and performs auth.hello.
func DialUnix(socketPath, bootToken string) (*IPCClient, error) {
	conn, err := net.DialTimeout("unix", socketPath, 3*time.Second)
	if err != nil {
		return nil, err
	}
	c := &IPCClient{conn: conn}
	var out struct {
		Authenticated bool `json:"authenticated"`
	}
	if err := c.Call("auth.hello", map[string]string{"ipc_boot_token": bootToken}, &out); err != nil {
		_ = conn.Close()
		return nil, err
	}
	if !out.Authenticated {
		_ = conn.Close()
		return nil, errors.New("ipc authentication rejected")
	}
	return c, nil
}

// Call invokes a JSON-RPC method and unmarshals result into out (if non-nil).
func (c *IPCClient) Call(method string, params any, out any) error {
	return c.CallContext(context.Background(), method, params, out)
}

// CallContext invokes a JSON-RPC method carrying trace_id from ctx (if present or debug enabled).
func (c *IPCClient) CallContext(ctx context.Context, method string, params any, out any) error {
	c.mu.Lock()
	defer c.mu.Unlock()

	ctx, traceID := diag.EnsureTraceID(ctx)
	end := diag.StartSpan(ctx, "ipc.client", method)

	c.nextID++
	var rawParams json.RawMessage
	if params != nil {
		b, err := json.Marshal(params)
		if err != nil {
			end(slog.String("err_code", ErrCodeInvalidParams))
			return err
		}
		rawParams = b
	}
	reqBytes, err := json.Marshal(RPCRequest{
		JSONRPC: "2.0",
		ID:      c.nextID,
		Method:  method,
		Params:  rawParams,
		TraceID: traceID,
	})
	if err != nil {
		end(slog.String("err_code", ErrCodeInternal))
		return err
	}
	if err := WriteFrame(c.conn, reqBytes); err != nil {
		end(slog.Int("bytes_out", len(reqBytes)), slog.String("err_code", ErrCodeInternal))
		return err
	}
	respBytes, err := ReadFrame(c.conn)
	if err != nil {
		end(slog.Int("bytes_out", len(reqBytes)), slog.String("err_code", ErrCodeInternal))
		return err
	}
	var resp struct {
		Result json.RawMessage `json:"result"`
		Error  *RPCErrorObj    `json:"error"`
	}
	if err := json.Unmarshal(respBytes, &resp); err != nil {
		end(slog.Int("bytes_out", len(reqBytes)), slog.Int("bytes_in", len(respBytes)), slog.String("err_code", ErrCodeInternal))
		return err
	}
	if resp.Error != nil {
		end(slog.Int("bytes_out", len(reqBytes)), slog.Int("bytes_in", len(respBytes)), slog.String("err_code", resp.Error.ErrorCode))
		return resp.Error
	}
	end(slog.Int("bytes_out", len(reqBytes)), slog.Int("bytes_in", len(respBytes)))
	if out != nil && len(resp.Result) > 0 {
		return json.Unmarshal(resp.Result, out)
	}
	return nil
}

// Close closes the underlying IPC connection.
func (c *IPCClient) Close() error {
	return c.conn.Close()
}
