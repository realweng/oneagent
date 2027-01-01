package acp

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"os/exec"
	"sync"
	"sync/atomic"
	"time"

	"oneagent/internal/diag"
)

// RPCMessage represents a single newline-delimited JSON-RPC 2.0 frame on ACP v1 stdio.
type RPCMessage struct {
	JSONRPC string          `json:"jsonrpc"`
	ID      json.RawMessage `json:"id,omitempty"`
	Method  string          `json:"method,omitempty"`
	Params  json.RawMessage `json:"params,omitempty"`
	Result  json.RawMessage `json:"result,omitempty"`
	Error   *RPCError       `json:"error,omitempty"`
}

type RPCError struct {
	Code    int             `json:"code"`
	Message string          `json:"message"`
	Data    json.RawMessage `json:"data,omitempty"`
}

// HandoffErrorData captures structured driver handoff metadata carried in RPCError.Data.
type HandoffErrorData struct {
	ErrorCode               string   `json:"error_code"`
	SuggestedHandoffDrivers []string `json:"suggested_handoff_drivers"`
}

func (e *RPCError) Error() string {
	return fmt.Sprintf("acp rpc error %d: %s", e.Code, e.Message)
}

// InitializeResult captures key ACP v1 initialize fields.
// Non-empty AuthMethods MUST NOT trigger a disconnect (fixes legacy prototype bug).
type InitializeResult struct {
	ProtocolVersion   int             `json:"protocolVersion"`
	AgentCapabilities json.RawMessage `json:"agentCapabilities,omitempty"`
	AuthMethods       json.RawMessage `json:"authMethods,omitempty"`
}

// SessionNewResult is returned by session/new.
type SessionNewResult struct {
	SessionID     string          `json:"sessionId"`
	ConfigOptions json.RawMessage `json:"configOptions,omitempty"`
}

// PermissionHandler handles incoming ACP v1 session/request_permission calls from the agent/adapter.
type PermissionHandler func(ctx context.Context, params json.RawMessage) (any, *RPCError)

// UpdateHandler receives streaming session/update notifications from the agent/adapter.
type UpdateHandler func(params json.RawMessage)

// Client speaks frozen ACP v1 over newline-delimited stdio JSON-RPC 2.0.
type Client struct {
	cmd       *exec.Cmd
	stdin     io.WriteCloser
	stdout    io.ReadCloser
	writeMu   sync.Mutex
	nextID    atomic.Uint64
	pendingMu sync.Mutex
	pending   map[string]chan RPCMessage
	onUpdate  UpdateHandler
	onPerm    PermissionHandler
	doneCh    chan struct{}
	readErr   error

	// Prompt TTFB tracking for active session/prompt calls (protected by promptMu).
	promptMu          sync.Mutex
	promptStart       time.Time
	promptTTFB        time.Duration
	promptHasTTFB     bool
	promptActive      bool
	promptUpdateBytes int
}

// ParseLine validates and parses one NDJSON ACP v1 frame (also used by FuzzParseAcpLine).
func ParseLine(line []byte) (RPCMessage, error) {
	var msg RPCMessage
	if err := json.Unmarshal(line, &msg); err != nil {
		return RPCMessage{}, err
	}
	if msg.JSONRPC != "2.0" {
		return RPCMessage{}, fmt.Errorf("unexpected jsonrpc version %q", msg.JSONRPC)
	}
	return msg, nil
}

// Start spawns an ACP v1 stdio process (native CLI or `oneagent internal adapter <name>`).
func Start(ctx context.Context, cwd string, command string, args []string, env []string, onUpdate UpdateHandler, onPerm PermissionHandler) (*Client, error) {
	cmd := exec.CommandContext(ctx, command, args...)
	if cwd != "" {
		cmd.Dir = cwd
	}
	if len(env) > 0 {
		cmd.Env = env
	}
	stdin, err := cmd.StdinPipe()
	if err != nil {
		return nil, fmt.Errorf("acp stdin pipe: %w", err)
	}
	stdout, err := cmd.StdoutPipe()
	if err != nil {
		return nil, fmt.Errorf("acp stdout pipe: %w", err)
	}
	if err := cmd.Start(); err != nil {
		return nil, fmt.Errorf("start acp process %s: %w", command, err)
	}
	c := &Client{
		cmd:      cmd,
		stdin:    stdin,
		stdout:   stdout,
		pending:  make(map[string]chan RPCMessage),
		onUpdate: onUpdate,
		onPerm:   onPerm,
		doneCh:   make(chan struct{}),
	}
	go c.readLoop(ctx)
	return c, nil
}

// NewFromPipes creates an ACP Client over arbitrary io.WriteCloser/io.ReadCloser (ideal for unit tests).
func NewFromPipes(ctx context.Context, stdin io.WriteCloser, stdout io.ReadCloser, onUpdate UpdateHandler, onPerm PermissionHandler) *Client {
	c := &Client{
		stdin:    stdin,
		stdout:   stdout,
		pending:  make(map[string]chan RPCMessage),
		onUpdate: onUpdate,
		onPerm:   onPerm,
		doneCh:   make(chan struct{}),
	}
	go c.readLoop(ctx)
	return c
}

func (c *Client) readLoop(ctx context.Context) {
	defer close(c.doneCh)
	sc := bufio.NewScanner(c.stdout)
	sc.Buffer(make([]byte, 64*1024), 4*1024*1024)
	for sc.Scan() {
		line := sc.Bytes()
		if len(line) == 0 {
			continue
		}
		msg, err := ParseLine(line)
		if err != nil {
			continue
		}
		// Incoming server->client request (has method + id, e.g., session/request_permission)
		if msg.Method != "" && len(msg.ID) > 0 {
			rawLen := len(line)
			go c.handleIncomingRequest(ctx, msg, rawLen)
			continue
		}
		// Incoming notification (has method, no id, e.g., session/update)
		if msg.Method != "" {
			if msg.Method == "session/update" {
				if diag.Enabled() {
					c.recordPromptUpdate(len(line))
				}
				if c.onUpdate != nil {
					c.onUpdate(msg.Params)
				}
			}
			continue
		}
		// Response to an outbound request
		if len(msg.ID) > 0 {
			key := string(msg.ID)
			c.pendingMu.Lock()
			ch, ok := c.pending[key]
			if ok {
				delete(c.pending, key)
			}
			c.pendingMu.Unlock()
			if ok {
				ch <- msg
			}
		}
	}
	c.readErr = sc.Err()
	// Unblock any pending callers on EOF
	c.pendingMu.Lock()
	for k, ch := range c.pending {
		close(ch)
		delete(c.pending, k)
	}
	c.pendingMu.Unlock()
}

func (c *Client) recordPromptUpdate(bytesIn int) {
	c.promptMu.Lock()
	defer c.promptMu.Unlock()
	if !c.promptActive {
		return
	}
	c.promptUpdateBytes += bytesIn
	if !c.promptHasTTFB {
		c.promptTTFB = time.Since(c.promptStart)
		c.promptHasTTFB = true
	}
}

func (c *Client) handleIncomingRequest(ctx context.Context, msg RPCMessage, bytesIn int) {
	end := diag.StartSpan(ctx, "acp", msg.Method)
	resp := map[string]any{
		"jsonrpc": "2.0",
		"id":      msg.ID,
	}
	var errCode string
	if msg.Method == "session/request_permission" && c.onPerm != nil {
		res, rpcErr := c.onPerm(ctx, msg.Params)
		if rpcErr != nil {
			resp["error"] = rpcErr
			errCode = fmt.Sprintf("ACP_%d", rpcErr.Code)
		} else {
			resp["result"] = res
		}
	} else {
		// Fail-closed default when no permission handler is registered.
		resp["error"] = &RPCError{Code: -32601, Message: fmt.Sprintf("unhandled method %q", msg.Method)}
		errCode = "ERR_METHOD_NOT_FOUND"
	}
	bytesOut, writeErr := c.writeJSONBytes(resp)
	if writeErr != nil && errCode == "" {
		errCode = "ERR_ACP_WRITE"
	}
	if diag.Enabled() {
		attrs := []slog.Attr{
			slog.Int("bytes_in", bytesIn),
			slog.Int("bytes_out", bytesOut),
		}
		if errCode != "" {
			attrs = append(attrs, slog.String("err_code", errCode))
		}
		end(attrs...)
	}
}

func (c *Client) writeJSON(v any) error {
	_, err := c.writeJSONBytes(v)
	return err
}

func (c *Client) writeJSONBytes(v any) (int, error) {
	b, err := json.Marshal(v)
	if err != nil {
		return 0, err
	}
	b = append(b, '\n')
	c.writeMu.Lock()
	defer c.writeMu.Unlock()
	_, err = c.stdin.Write(b)
	return len(b), err
}

// Call sends a JSON-RPC 2.0 request and awaits the matching response or ctx timeout.
func (c *Client) Call(ctx context.Context, method string, params any, out any) error {
	debugOn := diag.Enabled()
	end := diag.StartSpan(ctx, "acp", method)
	var callStart time.Time
	isPrompt := method == "session/prompt"
	if debugOn {
		callStart = time.Now()
		if isPrompt {
			c.promptMu.Lock()
			c.promptStart = callStart
			c.promptTTFB = 0
			c.promptHasTTFB = false
			c.promptActive = true
			c.promptUpdateBytes = 0
			c.promptMu.Unlock()
			defer func() {
				c.promptMu.Lock()
				c.promptActive = false
				c.promptMu.Unlock()
			}()
		}
	}

	idNum := c.nextID.Add(1)
	idKey := fmt.Sprintf("%d", idNum)
	ch := make(chan RPCMessage, 1)

	c.pendingMu.Lock()
	c.pending[idKey] = ch
	c.pendingMu.Unlock()

	req := map[string]any{
		"jsonrpc": "2.0",
		"id":      idNum,
		"method":  method,
		"params":  params,
	}
	bytesOut, err := c.writeJSONBytes(req)
	if err != nil {
		c.pendingMu.Lock()
		delete(c.pending, idKey)
		c.pendingMu.Unlock()
		end(slog.Int("bytes_out", bytesOut), slog.String("err_code", "ERR_ACP_WRITE"))
		return err
	}

	select {
	case <-ctx.Done():
		c.pendingMu.Lock()
		delete(c.pending, idKey)
		c.pendingMu.Unlock()
		end(slog.Int("bytes_out", bytesOut), slog.String("err_code", "ERR_ACP_TIMEOUT"))
		return ctx.Err()
	case msg, ok := <-ch:
		if !ok {
			end(slog.Int("bytes_out", bytesOut), slog.String("err_code", "ERR_ACP_EOF"))
			return errors.New("acp stream closed before response")
		}
		bytesIn := len(msg.Result)
		if msg.Error != nil {
			end(
				slog.Int("bytes_out", bytesOut),
				slog.Int("bytes_in", bytesIn),
				slog.String("err_code", fmt.Sprintf("ACP_%d", msg.Error.Code)),
			)
			return msg.Error
		}
		if debugOn {
			ttfb := time.Since(callStart)
			if isPrompt {
				c.promptMu.Lock()
				if c.promptHasTTFB {
					ttfb = c.promptTTFB
				}
				bytesIn += c.promptUpdateBytes
				c.promptMu.Unlock()
			}
			end(
				slog.Int("bytes_out", bytesOut),
				slog.Int("bytes_in", bytesIn),
				slog.Float64("ttfb_ms", diag.RoundMS(ttfb)),
			)
		}
		if out != nil && len(msg.Result) > 0 {
			return json.Unmarshal(msg.Result, out)
		}
		return nil
	}
}

// Initialize performs the ACP v1 handshake with a 15-second default timeout.
// Non-empty authMethods are preserved in the result without aborting the session.
func (c *Client) Initialize(ctx context.Context) (*InitializeResult, error) {
	hCtx, cancel := context.WithTimeout(ctx, 15*time.Second)
	defer cancel()
	params := map[string]any{
		"protocolVersion": 1,
		"clientCapabilities": map[string]any{
			"fs":       map[string]bool{"readTextFile": true, "writeTextFile": true},
			"terminal": true,
		},
		"clientInfo": map[string]string{
			"name":    "oneagent",
			"version": "0.1.0",
		},
	}
	var res InitializeResult
	if err := c.Call(hCtx, "initialize", params, &res); err != nil {
		return nil, err
	}
	return &res, nil
}

// NewSession calls ACP v1 session/new and returns the CLI-assigned driver_session_id.
func (c *Client) NewSession(ctx context.Context, cwd string, mcpServers []any) (*SessionNewResult, error) {
	if mcpServers == nil {
		mcpServers = []any{}
	}
	var res SessionNewResult
	if err := c.Call(ctx, "session/new", map[string]any{
		"cwd":        cwd,
		"mcpServers": mcpServers,
	}, &res); err != nil {
		return nil, err
	}
	return &res, nil
}

// Cancel sends an ACP v1 session/cancel notification.
func (c *Client) Cancel(sessionID string) error {
	return c.writeJSON(map[string]any{
		"jsonrpc": "2.0",
		"method":  "session/cancel",
		"params":  map[string]string{"sessionId": sessionID},
	})
}

// Close closes stdin and waits briefly for the process to exit.
func (c *Client) Close() error {
	_ = c.stdin.Close()
	if c.cmd != nil && c.cmd.Process != nil {
		done := make(chan error, 1)
		go func() { done <- c.cmd.Wait() }()
		select {
		case err := <-done:
			return err
		case <-time.After(2 * time.Second):
			_ = c.cmd.Process.Kill()
			return <-done
		}
	}
	return nil
}
