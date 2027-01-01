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
	"sync"
	"sync/atomic"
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

// RPCNotification is a JSON-RPC 2.0 server-initiated notification frame (no id).
type RPCNotification struct {
	JSONRPC string `json:"jsonrpc"`
	Method  string `json:"method"`
	Params  any    `json:"params,omitempty"`
}

// PushEvent is delivered to subscribed clients under notification method "events.push".
type PushEvent struct {
	Event    string `json:"event"`
	ThreadID string `json:"thread_id,omitempty"`
	TraceID  string `json:"trace_id,omitempty"`
	TsMs     int64  `json:"ts_ms"`
	Seq      uint64 `json:"seq,omitempty"`
	Data     any    `json:"data,omitempty"`
}

// NotificationMethodEventsPush is the JSON-RPC notification method for all daemon pushes.
const NotificationMethodEventsPush = "events.push"

const (
	CodeInvalidRequest  = -32600
	CodeMethodNotFound  = -32601
	CodeInvalidParams   = -32602
	CodeInternalError   = -32603
	CodeUnauthenticated = -32001
	CodeConflict        = -32009
)

// Stable, locale-independent error codes consumed by UI localization and CLI tooling.
const (
	ErrCodeUnauthenticated       = "ERR_UNAUTHENTICATED"
	ErrCodeInvalidRequest        = "ERR_INVALID_REQUEST"
	ErrCodeInvalidParams         = "ERR_INVALID_PARAMS"
	ErrCodeMethodNotFound        = "ERR_METHOD_NOT_FOUND"
	ErrCodeInternal              = "ERR_INTERNAL"
	ErrCodeNotFound              = "ERR_NOT_FOUND"
	ErrCodeConflict              = "ERR_CONFLICT"
	ErrCodeApprovalExpired       = "ERR_APPROVAL_EXPIRED"
	ErrCodeApprovalNotFound      = "ERR_APPROVAL_NOT_FOUND"
	ErrCodeApprovalFinalized     = "ERR_APPROVAL_FINALIZED"
	ErrCodePathEscape            = "ERR_PATH_ESCAPE"
	ErrCodeSymlinkBlocked        = "ERR_SYMLINK_BLOCKED"
	ErrCodeNonTTYBlocked         = "ERR_NON_TTY_BLOCKED"
	ErrCodeLeaseInvalid          = "ERR_LEASE_INVALID"
	ErrCodeLeaseRevoked          = "ERR_LEASE_REVOKED"
	ErrCodeLeaseExpired          = "ERR_LEASE_EXPIRED"
	ErrCodeTurnRunning           = "ERR_TURN_RUNNING"
	ErrCodeTurnNotFound          = "ERR_TURN_NOT_FOUND"
	ErrCodeDriverUnavailable     = "ERR_DRIVER_UNAVAILABLE"
	ErrCodeDriverQuotaExhausted  = "ERR_DRIVER_QUOTA_EXHAUSTED"
	ErrCodeDriverRateLimited     = "ERR_DRIVER_RATE_LIMITED"
	ErrCodeCheckpointNotFound    = "ERR_CHECKPOINT_NOT_FOUND"
	ErrCodeCheckpointUnavailable = "ERR_CHECKPOINT_UNAVAILABLE"
	ErrCodeSubagentNotFound      = "ERR_SUBAGENT_NOT_FOUND"
	ErrCodeSubagentNotAllowed    = "ERR_SUBAGENT_NOT_ALLOWED"
	ErrCodeMCPScopeDenied        = "ERR_MCP_SCOPE_DENIED"
	ErrCodeWorktreeGit           = "ERR_WORKTREE_GIT"
	ErrCodeWorktreeConflict      = "ERR_WORKTREE_CONFLICT"
	ErrCodeAdapterChecksum       = "ERR_ADAPTER_CHECKSUM_MISMATCH"
	ErrCodeSkillHashMismatch     = "ERR_SKILL_HASH_MISMATCH"
	ErrCodeSecretMissing         = "ERR_SECRET_MISSING"
	ErrCodeRemoteHostUnavailable = "ERR_REMOTE_HOST_UNAVAILABLE"
	ErrCodeRemoteApprovalDenied  = "ERR_REMOTE_APPROVAL_DENIED"
	ErrCodeCancelled             = "ERR_CANCELLED"
	ErrCodeTimeout               = "ERR_TIMEOUT"
	ErrCodeDaemonAlreadyRunning  = "ERR_DAEMON_ALREADY_RUNNING"
	ErrCodeConnectionClosed      = "ERR_CONNECTION_CLOSED"
	ErrCodeUpdateCheckFailed     = "ERR_UPDATE_CHECK_FAILED"
	ErrCodeUpdateNoAsset         = "ERR_UPDATE_NO_ASSET"
	ErrCodeUpdateNoChecksum      = "ERR_UPDATE_NO_CHECKSUM"
	ErrCodeUpdateNotChecked      = "ERR_UPDATE_NOT_CHECKED"
	ErrCodeUpdateNotAvailable    = "ERR_UPDATE_NOT_AVAILABLE"
	ErrCodeUpdateDownloadFailed  = "ERR_UPDATE_DOWNLOAD_FAILED"
	ErrCodeUpdateChecksum        = "ERR_UPDATE_CHECKSUM_MISMATCH"
	ErrCodeUpdateBusy            = "ERR_UPDATE_BUSY"
	ErrCodeUpdateNotStaged       = "ERR_UPDATE_NOT_STAGED"
	ErrCodeUpdateUnsupported     = "ERR_UPDATE_UNSUPPORTED"
	ErrCodeUpdateInstallFailed   = "ERR_UPDATE_INSTALL_FAILED"
)

// HandlerFunc handles one authenticated control-plane JSON-RPC method.
type HandlerFunc func(ctx context.Context, params json.RawMessage) (any, *RPCErrorObj)

type subCtxKey struct{}

// ConnSubscription is the connection-scoped handle exposed to the `events.subscribe` handler.
type ConnSubscription struct {
	cs *connState
}

// SubscriptionFromContext returns the connection-scoped event subscription handle.
func SubscriptionFromContext(ctx context.Context) (*ConnSubscription, bool) {
	cs, ok := ctx.Value(subCtxKey{}).(*connState)
	if !ok || cs == nil {
		return nil, false
	}
	return &ConnSubscription{cs: cs}, true
}

// SetFilter registers the connection with the push bus and applies thread/topic filters.
func (c *ConnSubscription) SetFilter(threadID string, topics []string) {
	cs := c.cs
	cs.subMu.Lock()
	cs.threadFilter = threadID
	cs.topics = make(map[string]bool, len(topics))
	for _, t := range topics {
		if t != "" {
			cs.topics[t] = true
		}
	}
	cs.subMu.Unlock()

	cs.srv.subMu.Lock()
	_, already := cs.srv.subs[cs]
	if !already {
		cs.srv.subs[cs] = struct{}{}
	}
	cs.srv.subMu.Unlock()
	if !already {
		go cs.writeLoop()
	}
}

type queuedPush struct {
	payload []byte
	ev      PushEvent
}

type connState struct {
	srv     *IPCServer
	conn    net.Conn
	writeMu sync.Mutex

	subMu        sync.RWMutex
	threadFilter string
	topics       map[string]bool
	pushCh       chan queuedPush
	closedPush   bool
}

func (cs *connState) matches(ev PushEvent) bool {
	cs.subMu.RLock()
	defer cs.subMu.RUnlock()
	if cs.threadFilter != "" && ev.ThreadID != cs.threadFilter {
		return false
	}
	if len(cs.topics) > 0 && !cs.topics[ev.Event] {
		return false
	}
	return true
}

func (cs *connState) writeLoop() {
	for msg := range cs.pushCh {
		// Re-check the filter at write time so events queued before a SetFilter change
		// are not delivered after re-subscription.
		if !cs.matches(msg.ev) {
			continue
		}
		if err := cs.writeFrame(msg.payload); err != nil {
			return
		}
	}
}

func (cs *connState) writeFrame(b []byte) error {
	cs.writeMu.Lock()
	defer cs.writeMu.Unlock()
	return WriteFrame(cs.conn, b)
}

func (cs *connState) writeRPCRespTimed(resp RPCResponse) (int, time.Duration, error) {
	var start time.Time
	if diag.Enabled() {
		start = time.Now()
	}
	b, err := json.Marshal(resp)
	if err != nil {
		return 0, 0, err
	}
	err = cs.writeFrame(b)
	var dur time.Duration
	if diag.Enabled() {
		dur = time.Since(start)
	}
	return len(b), dur, err
}

// IPCServer serves length-prefixed JSON-RPC over a local Unix Domain Socket (or test listener).
type IPCServer struct {
	bootToken   string
	authTimeout time.Duration
	handlers    map[string]HandlerFunc
	mu          sync.RWMutex
	ln          net.Listener
	conns       map[net.Conn]struct{}
	subs        map[*connState]struct{}
	subMu       sync.RWMutex
	wg          sync.WaitGroup
}

// NewIPCServer creates an IPCServer requiring bootToken on the first auth.hello frame.
func NewIPCServer(bootToken string) *IPCServer {
	return &IPCServer{
		bootToken:   bootToken,
		authTimeout: 5 * time.Second,
		handlers:    make(map[string]HandlerFunc),
		conns:       make(map[net.Conn]struct{}),
		subs:        make(map[*connState]struct{}),
	}
}

// Handle registers a method handler.
func (s *IPCServer) Handle(method string, fn HandlerFunc) {
	s.mu.Lock()
	defer s.mu.Unlock()
	s.handlers[method] = fn
}

// Publish broadcasts a server-initiated notification event to all subscribed connections.
func (s *IPCServer) Publish(ev PushEvent) {
	if ev.TsMs == 0 {
		ev.TsMs = time.Now().UnixMilli()
	}
	payload, err := json.Marshal(RPCNotification{
		JSONRPC: "2.0",
		Method:  NotificationMethodEventsPush,
		Params:  ev,
	})
	if err != nil {
		return
	}
	s.subMu.RLock()
	defer s.subMu.RUnlock()
	for cs := range s.subs {
		if !cs.matches(ev) {
			continue
		}
		select {
		case cs.pushCh <- queuedPush{payload: payload, ev: ev}:
		default:
			// Buffered push queue full: drop for slow consumer instead of blocking orchestrator.
		}
	}
}

func (s *IPCServer) detachConn(cs *connState) {
	s.subMu.Lock()
	delete(s.subs, cs)
	cs.subMu.Lock()
	if !cs.closedPush {
		cs.closedPush = true
		close(cs.pushCh)
	}
	cs.subMu.Unlock()
	s.subMu.Unlock()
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
			cs := &connState{
				srv:    s,
				conn:   c,
				pushCh: make(chan queuedPush, 256),
			}
			defer func() {
				s.detachConn(cs)
				s.mu.Lock()
				delete(s.conns, c)
				s.mu.Unlock()
				s.wg.Done()
			}()
			s.serveConn(ctx, cs)
		}(conn)
	}
}

func (s *IPCServer) serveConn(ctx context.Context, cs *connState) {
	conn := cs.conn
	defer conn.Close()
	// Connection-scoped context so concurrent request handlers (e.g. ssh.call blocked on local
	// approval) are cancelled if the client disconnects or the server shuts down.
	connCtx, connCancel := context.WithCancel(ctx)
	defer connCancel()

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
		bytesOut, writeDur, _ := cs.writeRPCRespTimed(RPCResponse{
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
		bytesOut, writeDur, _ := cs.writeRPCRespTimed(RPCResponse{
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
	authBytesOut, authWriteDur, err := cs.writeRPCRespTimed(RPCResponse{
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
			bytesOut, writeDur, _ := cs.writeRPCRespTimed(RPCResponse{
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
		reqCtx := context.WithValue(connCtx, subCtxKey{}, cs)
		if traceID != "" {
			reqCtx = diag.ContextWithTraceID(reqCtx, traceID)
		}

		s.mu.RLock()
		h, ok := s.handlers[req.Method]
		s.mu.RUnlock()
		if !ok {
			bytesOut, writeDur, _ := cs.writeRPCRespTimed(RPCResponse{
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

		// Dispatch handlers concurrently on this connection so long-blocking calls (such as
		// ssh.call waiting for local approval) do not block approval.resolve or other RPCs on the
		// same full-duplex client connection. Responses are written with the per-connection
		// write mutex and matched by JSON-RPC id.
		s.wg.Add(1)
		go func(h HandlerFunc, req RPCRequest, reqCtx context.Context, payload []byte, reqStart time.Time, readDur time.Duration, traceID string) {
			defer s.wg.Done()
			var dispatchStart time.Time
			if diag.Enabled() {
				dispatchStart = time.Now()
			}
			var (
				res    any
				rpcErr *RPCErrorObj
			)
			func() {
				defer func() {
					if rec := recover(); rec != nil {
						res = nil
						rpcErr = &RPCErrorObj{Code: CodeInternalError, ErrorCode: ErrCodeInternal, Message: "internal handler error"}
					}
				}()
				res, rpcErr = h(reqCtx, req.Params)
			}()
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
			bytesOut, writeDur, writeErr := cs.writeRPCRespTimed(resp)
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
				} else {
					attrs = append(attrs, slog.String("err_code", ""))
				}
				diag.RecordEvent(reqCtx, "ipc", req.Method, attrs...)
			}
		}(h, req, reqCtx, payload, reqStart, readDur, traceID)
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

// IPCClient is a lightweight full-duplex length-prefixed JSON-RPC client for CLI subcommands and tests.
type IPCClient struct {
	conn    net.Conn
	writeMu sync.Mutex
	nextID  atomic.Uint64

	pendingMu sync.Mutex
	pending   map[string]chan clientResp
	events    chan PushEvent
	done      chan struct{}
	closeOnce sync.Once
	readErr   error
}

type clientResp struct {
	payload []byte
	err     error
}

type notificationsDisabledKey struct{}

// newAuthenticatedIPCClient wraps an established local transport connection with the
// length-prefixed JSON-RPC client and performs the mandatory auth.hello handshake.
func newAuthenticatedIPCClient(conn net.Conn, bootToken string) (*IPCClient, error) {
	c := &IPCClient{
		conn:    conn,
		pending: make(map[string]chan clientResp),
		events:  make(chan PushEvent, 256),
		done:    make(chan struct{}),
	}
	go c.readLoop()
	var out struct {
		Authenticated bool `json:"authenticated"`
	}
	authCtx, authCancel := context.WithTimeout(context.WithValue(context.Background(), notificationsDisabledKey{}, true), 5*time.Second)
	defer authCancel()
	if err := c.CallContext(authCtx, "auth.hello", map[string]string{"ipc_boot_token": bootToken}, &out); err != nil {
		_ = c.Close()
		return nil, err
	}
	if !out.Authenticated {
		_ = c.Close()
		return nil, errors.New("ipc authentication rejected")
	}
	return c, nil
}

func (c *IPCClient) readLoop() {
	defer close(c.done)
	for {
		payload, err := ReadFrame(c.conn)
		if err != nil {
			c.pendingMu.Lock()
			c.readErr = err
			for k, ch := range c.pending {
				select {
				case ch <- clientResp{err: err}:
				default:
				}
				delete(c.pending, k)
			}
			c.pendingMu.Unlock()
			close(c.events)
			return
		}
		var env struct {
			ID     json.RawMessage `json:"id"`
			Method string          `json:"method"`
			Params json.RawMessage `json:"params"`
		}
		if err := json.Unmarshal(payload, &env); err != nil {
			continue
		}
		if env.Method != "" && (len(env.ID) == 0 || string(env.ID) == "null") {
			var ev PushEvent
			if err := json.Unmarshal(env.Params, &ev); err == nil {
				select {
				case c.events <- ev:
				default:
				}
			}
			continue
		}
		key := normalizeRPCID(env.ID)
		c.pendingMu.Lock()
		ch, ok := c.pending[key]
		if ok {
			delete(c.pending, key)
		}
		c.pendingMu.Unlock()
		if ok {
			ch <- clientResp{payload: payload}
		}
	}
}

func normalizeRPCID(raw json.RawMessage) string {
	trimmed := string(raw)
	if len(trimmed) == 0 || trimmed == "null" {
		return ""
	}
	var num json.Number
	dec := json.NewDecoder(bytesReaderFromString(trimmed))
	dec.UseNumber()
	var v any
	if err := dec.Decode(&v); err == nil {
		if n, ok := v.(json.Number); ok {
			num = n
			if i, err := num.Int64(); err == nil {
				return fmt.Sprintf("%d", i)
			}
			return num.String()
		}
		return fmt.Sprintf("%v", v)
	}
	return trimmed
}

func bytesReaderFromString(s string) io.Reader {
	return &stringReader{s: s}
}

type stringReader struct {
	s string
	i int
}

func (r *stringReader) Read(p []byte) (int, error) {
	if r.i >= len(r.s) {
		return 0, io.EOF
	}
	n := copy(p, r.s[r.i:])
	r.i += n
	return n, nil
}

// Events returns the channel of server-initiated push events.
func (c *IPCClient) Events() <-chan PushEvent {
	return c.events
}

// Subscribe registers for server push events (topic/thread filtered) and returns the event channel.
func (c *IPCClient) Subscribe(ctx context.Context, topics []string, threadID string) (<-chan PushEvent, error) {
	params := map[string]any{}
	if threadID != "" {
		params["thread_id"] = threadID
	}
	if len(topics) > 0 {
		params["topics"] = topics
	}
	var out map[string]any
	if err := c.CallContext(ctx, "events.subscribe", params, &out); err != nil {
		return nil, err
	}
	return c.events, nil
}

// Call invokes a JSON-RPC method and unmarshals result into out (if non-nil).
func (c *IPCClient) Call(method string, params any, out any) error {
	return c.CallContext(context.Background(), method, params, out)
}

// CallContext invokes a JSON-RPC method carrying trace_id from ctx (if present or debug enabled).
func (c *IPCClient) CallContext(ctx context.Context, method string, params any, out any) error {
	var traceID string
	var end func(...slog.Attr)
	if ctx.Value(notificationsDisabledKey{}) == true {
		end = func(...slog.Attr) {}
	} else {
		ctx, traceID = diag.EnsureTraceID(ctx)
		end = diag.StartSpan(ctx, "ipc.client", method)
	}

	idNum := c.nextID.Add(1)
	key := keyForID(idNum)
	ch := make(chan clientResp, 1)
	c.pendingMu.Lock()
	select {
	case <-c.done:
		c.pendingMu.Unlock()
		end(slog.String("err_code", ErrCodeConnectionClosed))
		return errors.New("ipc connection closed")
	default:
	}
	c.pending[key] = ch
	c.pendingMu.Unlock()

	var rawParams json.RawMessage
	if params != nil {
		b, err := json.Marshal(params)
		if err != nil {
			c.removePending(key)
			end(slog.String("err_code", ErrCodeInvalidParams))
			return err
		}
		rawParams = b
	}
	reqBytes, err := json.Marshal(RPCRequest{
		JSONRPC: "2.0",
		ID:      idNum,
		Method:  method,
		Params:  rawParams,
		TraceID: traceID,
	})
	if err != nil {
		c.removePending(key)
		end(slog.String("err_code", ErrCodeInternal))
		return err
	}
	c.writeMu.Lock()
	werr := WriteFrame(c.conn, reqBytes)
	c.writeMu.Unlock()
	if werr != nil {
		c.removePending(key)
		end(slog.Int("bytes_out", len(reqBytes)), slog.String("err_code", ErrCodeConnectionClosed))
		return werr
	}

	var resp clientResp
	select {
	case resp = <-ch:
	case <-ctx.Done():
		c.removePending(key)
		code := ErrCodeCancelled
		if errors.Is(ctx.Err(), context.DeadlineExceeded) {
			code = ErrCodeTimeout
		}
		end(slog.Int("bytes_out", len(reqBytes)), slog.String("err_code", code))
		return ctx.Err()
	case <-c.done:
		select {
		case resp = <-ch:
		default:
			resp = clientResp{err: io.EOF}
		}
	}
	if resp.err != nil {
		end(slog.Int("bytes_out", len(reqBytes)), slog.String("err_code", ErrCodeConnectionClosed))
		return resp.err
	}
	respBytes := resp.payload
	var envelope struct {
		Result json.RawMessage `json:"result"`
		Error  *RPCErrorObj    `json:"error"`
	}
	if err := json.Unmarshal(respBytes, &envelope); err != nil {
		end(slog.Int("bytes_out", len(reqBytes)), slog.Int("bytes_in", len(respBytes)), slog.String("err_code", ErrCodeInternal))
		return err
	}
	if envelope.Error != nil {
		end(slog.Int("bytes_out", len(reqBytes)), slog.Int("bytes_in", len(respBytes)), slog.String("err_code", envelope.Error.ErrorCode))
		return envelope.Error
	}
	end(slog.Int("bytes_out", len(reqBytes)), slog.Int("bytes_in", len(respBytes)))
	if out != nil && len(envelope.Result) > 0 {
		return json.Unmarshal(envelope.Result, out)
	}
	return nil
}

func keyForID(id uint64) string {
	return fmt.Sprintf("%d", id)
}

func (c *IPCClient) removePending(key string) {
	c.pendingMu.Lock()
	delete(c.pending, key)
	c.pendingMu.Unlock()
}

// Close closes the underlying IPC connection.
func (c *IPCClient) Close() error {
	var err error
	c.closeOnce.Do(func() {
		err = c.conn.Close()
	})
	return err
}
