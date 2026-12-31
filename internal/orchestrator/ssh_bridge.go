package orchestrator

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"os"
	"os/exec"
	"regexp"
	"strconv"
	"strings"
	"sync/atomic"
	"time"

	"oneagent/internal/diag"
)

const (
	// DefaultSSHRemoteBinary is the single-binary entrypoint deployed on the remote dev machine.
	DefaultSSHRemoteBinary = "oneagent"
	// DefaultSSHTokenEnv is the environment variable consumed by `oneagent mcp-stdio --token-env`.
	DefaultSSHTokenEnv = "ONEAGENT_MCP_TOKEN"
	// DefaultSSHApprovalTTL bounds how long a remote tool call waits for local approval (fail-closed).
	DefaultSSHApprovalTTL = 5 * time.Minute
	// DefaultSSHCallTimeout bounds one ssh mcp-stdio request/response round trip.
	DefaultSSHCallTimeout = 60 * time.Second
	// maxSSHApprovalTTL bounds how long a remote-call approval can remain pending.
	maxSSHApprovalTTL = 30 * time.Minute
)

var (
	// ErrSSHBridgeConfig indicates invalid SSH bridge parameters (host/port/token/method).
	ErrSSHBridgeConfig = errors.New("invalid ssh bridge configuration")
	// ErrSSHRemoteDenied indicates the local ApprovalEngine denied or cancelled a remote call.
	ErrSSHRemoteDenied = errors.New("remote tool call denied by local approval")
	// ErrSSHRemoteUnavailable indicates ssh transport failure or an empty/invalid remote response.
	ErrSSHRemoteUnavailable = errors.New("ssh remote host unavailable")
	// ErrSSHRemoteFailed indicates the remote mcp-stdio returned a malformed JSON-RPC frame.
	ErrSSHRemoteFailed = errors.New("ssh remote bridge failed")
)

var (
	sshHostPattern   = regexp.MustCompile(`^[A-Za-z0-9_][A-Za-z0-9._@:%\[\]-]{0,253}$`)
	sshBinaryPattern = regexp.MustCompile(`^[A-Za-z0-9_./-]{1,255}$`)
	sshEnvPattern    = regexp.MustCompile(`^[A-Z_][A-Z0-9_]{0,63}$`)
	sshTokenPattern  = regexp.MustCompile(`^[A-Za-z0-9_.-]{8,256}$`)
	sshMethodPattern = regexp.MustCompile(`^[A-Za-z0-9_.:/-]{1,128}$`)
)

// SSHRemoteRPCError is a JSON-RPC error object returned by the remote mcp-stdio bridge.
type SSHRemoteRPCError struct {
	Code    int             `json:"code"`
	Message string          `json:"message"`
	Data    json.RawMessage `json:"data,omitempty"`
}

// SSHBridgeRequest is one JSON-RPC call to execute through
// `ssh -o BatchMode=yes <host> <remote-binary> mcp-stdio --token-env <token-env>`.
type SSHBridgeRequest struct {
	Host               string          `json:"host"`
	Port               int             `json:"port,omitempty"`
	IdentityFile       string          `json:"identity_file,omitempty"`
	RemoteBinary       string          `json:"remote_binary,omitempty"`
	TokenEnv           string          `json:"token_env,omitempty"`
	LeaseToken         string          `json:"lease_token"`
	ThreadID           string          `json:"thread_id,omitempty"`
	Method             string          `json:"method"`
	Params             json.RawMessage `json:"params,omitempty"`
	RiskLevel          string          `json:"risk_level,omitempty"`
	ApprovalTTLSeconds int             `json:"approval_ttl_seconds,omitempty"`
}

// SSHBridgeResponse captures the remote JSON-RPC outcome and any local approval ID.
type SSHBridgeResponse struct {
	Result       json.RawMessage    `json:"result,omitempty"`
	RemoteError  *SSHRemoteRPCError `json:"remote_error,omitempty"`
	ApprovalID   string             `json:"approval_id,omitempty"`
	Approved     bool               `json:"approved"`
	RemoteMethod string             `json:"remote_method,omitempty"`
}

// SSHExecRequest is the fully validated process invocation handed to an SSHCommandRunner.
type SSHExecRequest struct {
	Host          string
	Args          []string // ssh options/port/identity; host and remote command are appended by the runner
	RemoteCommand string
	Stdin         io.Reader
	Stdout        io.Writer
	Stderr        io.Writer
}

// SSHCommandRunner executes one ssh invocation. Tests inject a fake runner; production uses ExecSSHRunner.
type SSHCommandRunner interface {
	Run(ctx context.Context, req SSHExecRequest) error
}

// ExecSSHRunner launches the system `ssh` binary with a scrubbed local environment.
type ExecSSHRunner struct{}

// Run implements SSHCommandRunner.
func (ExecSSHRunner) Run(ctx context.Context, req SSHExecRequest) error {
	args := make([]string, 0, len(req.Args)+2)
	args = append(args, req.Args...)
	args = append(args, req.Host, req.RemoteCommand)
	cmd := exec.CommandContext(ctx, "ssh", args...)
	cmd.Env = ScrubEnv(os.Environ(), nil)
	cmd.Stdin = req.Stdin
	cmd.Stdout = req.Stdout
	cmd.Stderr = req.Stderr
	return cmd.Run()
}

// SSHBridgeOptions configures an SSHBridge.
type SSHBridgeOptions struct {
	Approvals   *ApprovalEngine
	Runner      SSHCommandRunner
	ApprovalTTL time.Duration
	CallTimeout time.Duration
	OnEvent     func(OutboundEvent)
}

// SSHBridge orchestrates remote dev-machine MCP calls over SSH and routes approval-gated
// remote tool calls through the local Fail-Closed ApprovalEngine.
type SSHBridge struct {
	opts SSHBridgeOptions
	seq  atomic.Uint64
}

// NewSSHBridge constructs an SSHBridge with sane fail-closed defaults.
func NewSSHBridge(opts SSHBridgeOptions) *SSHBridge {
	if opts.Runner == nil {
		opts.Runner = ExecSSHRunner{}
	}
	if opts.ApprovalTTL <= 0 {
		opts.ApprovalTTL = DefaultSSHApprovalTTL
	}
	if opts.CallTimeout <= 0 {
		opts.CallTimeout = DefaultSSHCallTimeout
	}
	return &SSHBridge{opts: opts}
}

func (b *SSHBridge) emit(event, threadID, traceID string, data any) {
	if b.opts.OnEvent != nil {
		b.opts.OnEvent(OutboundEvent{
			Event:    event,
			ThreadID: threadID,
			TraceID:  traceID,
			Data:     data,
		})
	}
}

func normalizeApprovalEventDecision(d ApprovalDecision) ApprovalDecision {
	switch d {
	case DecisionApproved:
		return DecisionApproved
	case DecisionDenied:
		return ApprovalDecision("denied_by_user")
	case DecisionExpired:
		return ApprovalDecision("denied_timeout")
	default:
		return ApprovalDecision("pending")
	}
}

// requiresRemoteApproval classifies which remote MCP methods are read-only/safe versus
// capability-bearing tool calls that must pass local human approval first.
func requiresRemoteApproval(method string) bool {
	switch method {
	case "tools/list", "ping", "initialize", "oneagent.get_task_status":
		return false
	default:
		return true
	}
}

func validateSSHRequest(req *SSHBridgeRequest) error {
	if strings.TrimSpace(req.Host) == "" || !sshHostPattern.MatchString(req.Host) {
		return fmt.Errorf("%w: invalid host", ErrSSHBridgeConfig)
	}
	if req.Port < 0 || req.Port > 65535 {
		return fmt.Errorf("%w: invalid port", ErrSSHBridgeConfig)
	}
	if req.IdentityFile != "" {
		if len(req.IdentityFile) > 4096 || strings.ContainsAny(req.IdentityFile, "\r\n\x00") || strings.HasPrefix(req.IdentityFile, "-") {
			return fmt.Errorf("%w: invalid identity_file", ErrSSHBridgeConfig)
		}
	}
	if req.RemoteBinary == "" {
		req.RemoteBinary = DefaultSSHRemoteBinary
	}
	if !sshBinaryPattern.MatchString(req.RemoteBinary) || strings.HasPrefix(req.RemoteBinary, "-") {
		return fmt.Errorf("%w: invalid remote_binary", ErrSSHBridgeConfig)
	}
	if req.TokenEnv == "" {
		req.TokenEnv = DefaultSSHTokenEnv
	}
	if !sshEnvPattern.MatchString(req.TokenEnv) {
		return fmt.Errorf("%w: invalid token_env", ErrSSHBridgeConfig)
	}
	if req.LeaseToken == "" || !sshTokenPattern.MatchString(req.LeaseToken) {
		return fmt.Errorf("%w: invalid or missing mcp_lease_token", ErrSSHBridgeConfig)
	}
	for field, value := range map[string]string{
		"host":          req.Host,
		"identity_file": req.IdentityFile,
		"remote_binary": req.RemoteBinary,
		"token_env":     req.TokenEnv,
		"thread_id":     req.ThreadID,
		"method":        req.Method,
	} {
		if strings.Contains(value, req.LeaseToken) {
			return fmt.Errorf("%w: lease token must not appear in %s", ErrSSHBridgeConfig, field)
		}
	}
	if req.Method == "" || !sshMethodPattern.MatchString(req.Method) {
		return fmt.Errorf("%w: invalid method", ErrSSHBridgeConfig)
	}
	if len(req.Params) > 0 && !json.Valid(req.Params) {
		return fmt.Errorf("%w: invalid params JSON", ErrSSHBridgeConfig)
	}
	if len(req.Params) > 1<<20 {
		return fmt.Errorf("%w: params too large", ErrSSHBridgeConfig)
	}
	return nil
}

func shellQuoteSingle(s string) string {
	return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'"
}

// BuildSSHRemoteCommand returns the remote shell command invoking mcp-stdio with the
// scoped lease token injected only into the remote token-env variable.
func BuildSSHRemoteCommand(remoteBinary, tokenEnv, leaseToken string) string {
	return fmt.Sprintf("%s=%s %s mcp-stdio --token-env %s",
		tokenEnv,
		shellQuoteSingle(leaseToken),
		shellQuoteSingle(remoteBinary),
		tokenEnv,
	)
}

func sanitizeSSHDetail(s, leaseToken string) string {
	if leaseToken != "" {
		s = strings.ReplaceAll(s, leaseToken, diag.MaskSecret(leaseToken))
	}
	s = strings.Map(func(r rune) rune {
		if r == '\n' || r == '\r' || r == '\x00' {
			return ' '
		}
		return r
	}, s)
	if len(s) > 512 {
		s = s[:512] + "…"
	}
	return strings.TrimSpace(s)
}

func redactSummaryJSON(v any) any {
	switch t := v.(type) {
	case map[string]any:
		out := make(map[string]any, len(t))
		for k, val := range t {
			if diag.IsSensitiveKey(k) {
				out[k] = "[REDACTED]"
				continue
			}
			out[k] = redactSummaryJSON(val)
		}
		return out
	case []any:
		out := make([]any, len(t))
		for i, val := range t {
			out[i] = redactSummaryJSON(val)
		}
		return out
	default:
		return v
	}
}

func summarizeRemoteCall(req SSHBridgeRequest) string {
	params := strings.TrimSpace(string(req.Params))
	if params == "" {
		params = "{}"
	} else {
		var decoded any
		if err := json.Unmarshal([]byte(params), &decoded); err == nil {
			if redacted, err := json.Marshal(redactSummaryJSON(decoded)); err == nil {
				params = string(redacted)
			}
		}
	}
	params = sanitizeSSHDetail(params, req.LeaseToken)
	return sanitizeSSHDetail(fmt.Sprintf("ssh %s: %s %s", req.Host, req.Method, params), req.LeaseToken)
}

type cappedBuffer struct {
	buf   bytes.Buffer
	limit int
}

func (c *cappedBuffer) Write(p []byte) (int, error) {
	if c.buf.Len()+len(p) > c.limit {
		return 0, fmt.Errorf("buffer exceeds %d bytes", c.limit)
	}
	return c.buf.Write(p)
}

// sshRPCResponse is one parsed JSON-RPC response line from remote mcp-stdio.
type sshRPCResponse struct {
	JSONRPC string             `json:"jsonrpc"`
	ID      json.RawMessage    `json:"id"`
	Method  string             `json:"method"`
	Result  json.RawMessage    `json:"result"`
	Error   *SSHRemoteRPCError `json:"error"`
}

func sshRPCIDMatches(raw json.RawMessage, reqID uint64) bool {
	if len(bytes.TrimSpace(raw)) == 0 {
		return false
	}
	dec := json.NewDecoder(bytes.NewReader(raw))
	dec.UseNumber()
	var v any
	if err := dec.Decode(&v); err != nil {
		return false
	}
	switch t := v.(type) {
	case json.Number:
		if i, err := t.Int64(); err == nil {
			return i >= 0 && uint64(i) == reqID
		}
	case string:
		return t == strconv.FormatUint(reqID, 10)
	}
	return false
}

// Call validates the request, optionally routes a remote tool call through the local
// ApprovalEngine (Fail-Closed), then executes one JSON-RPC line over `ssh -o BatchMode=yes`.
func (b *SSHBridge) Call(ctx context.Context, req SSHBridgeRequest) (resp SSHBridgeResponse, err error) {
	end := diag.StartSpan(ctx, "orchestrator", "ssh.bridge.call")
	stdout := &cappedBuffer{limit: 4 << 20}
	stderr := &cappedBuffer{limit: 64 << 10}
	bytesIn := len(req.Params)
	errCode := ""
	defer func() {
		attrs := []slog.Attr{
			slog.Int("bytes_in", bytesIn),
			slog.Int("bytes_out", stdout.buf.Len()+stderr.buf.Len()),
			slog.String("err_code", errCode),
		}
		if resp.RemoteError != nil && err == nil {
			attrs = append(attrs, slog.String("remote_error", "true"))
		}
		end(attrs...)
	}()

	resp = SSHBridgeResponse{RemoteMethod: req.Method}
	if err := validateSSHRequest(&req); err != nil {
		errCode = "ERR_INVALID_PARAMS"
		return resp, err
	}
	resp.RemoteMethod = req.Method
	traceID := diag.TraceIDFromContext(ctx)

	if requiresRemoteApproval(req.Method) {
		if b.opts.Approvals == nil {
			errCode = "ERR_REMOTE_APPROVAL_DENIED"
			return resp, fmt.Errorf("%w: approval engine unavailable (fail-closed)", ErrSSHRemoteDenied)
		}
		ttl := b.opts.ApprovalTTL
		if req.ApprovalTTLSeconds > 0 {
			maxSecs := int(maxSSHApprovalTTL / time.Second)
			secs := req.ApprovalTTLSeconds
			if secs > maxSecs {
				secs = maxSecs
			}
			ttl = time.Duration(secs) * time.Second
		}
		if ttl > maxSSHApprovalTTL {
			ttl = maxSSHApprovalTTL
		}
		// Remote executions are always high risk regardless of caller-supplied metadata.
		risk := strings.TrimSpace(req.RiskLevel)
		if risk != "high" {
			risk = "high"
		}
		threadID := req.ThreadID
		if threadID == "" {
			threadID = "ssh_remote"
		}
		rec := ApprovalRecord{
			ThreadID:   threadID,
			ToolName:   "ssh." + req.Method,
			TargetPath: req.Host,
			Command:    summarizeRemoteCall(req),
			RiskLevel:  risk,
		}
		reg := b.opts.Approvals.RegisterContext(ctx, rec, ttl)
		resp.ApprovalID = reg.ID
		b.emit(EventApprovalCreated, threadID, traceID, reg)

		resolved := b.opts.Approvals.Wait(ctx, reg.ID)
		eventRec := resolved
		eventRec.Decision = normalizeApprovalEventDecision(resolved.Decision)
		b.emit(EventApprovalResolved, threadID, traceID, eventRec)

		if resolved.Decision != DecisionApproved {
			if ctx.Err() != nil {
				if errors.Is(ctx.Err(), context.DeadlineExceeded) {
					errCode = "ERR_TIMEOUT"
				} else {
					errCode = "ERR_CANCELLED"
				}
				return resp, ctx.Err()
			}
			switch resolved.Decision {
			case DecisionExpired:
				errCode = "ERR_APPROVAL_EXPIRED"
				return resp, fmt.Errorf("%w: %s", ErrApprovalExpired, sanitizeSSHDetail(resolved.Reason, req.LeaseToken))
			default:
				errCode = "ERR_REMOTE_APPROVAL_DENIED"
				return resp, fmt.Errorf("%w: %s", ErrSSHRemoteDenied, sanitizeSSHDetail(resolved.Reason, req.LeaseToken))
			}
		}
		resp.Approved = true
	}

	callCtx, cancel := context.WithTimeout(ctx, b.opts.CallTimeout)
	defer cancel()

	reqID := b.seq.Add(1)
	params := req.Params
	if len(params) == 0 {
		params = json.RawMessage(`{}`)
	}
	frame, err := json.Marshal(map[string]any{
		"jsonrpc": "2.0",
		"id":      reqID,
		"method":  req.Method,
		"params":  params,
	})
	if err != nil {
		errCode = "ERR_INTERNAL"
		return resp, fmt.Errorf("%w: encode request", ErrSSHRemoteFailed)
	}
	bytesIn = len(frame) + 1

	args := []string{
		"-o", "BatchMode=yes",
		"-o", "ConnectTimeout=10",
		"-o", "ServerAliveInterval=30",
		"-o", "ServerAliveCountMax=3",
		"-T",
	}
	if req.Port > 0 {
		args = append(args, "-p", strconv.Itoa(req.Port))
	}
	if req.IdentityFile != "" {
		args = append(args, "-i", req.IdentityFile)
	}
	remoteBin := req.RemoteBinary
	tokenEnv := req.TokenEnv
	remoteCmd := BuildSSHRemoteCommand(remoteBin, tokenEnv, req.LeaseToken)

	execReq := SSHExecRequest{
		Host:          req.Host,
		Args:          args,
		RemoteCommand: remoteCmd,
		Stdin:         bytes.NewReader(append(frame, '\n')),
		Stdout:        stdout,
		Stderr:        stderr,
	}
	runErr := b.opts.Runner.Run(callCtx, execReq)
	if runErr != nil {
		if callCtx.Err() != nil {
			if errors.Is(callCtx.Err(), context.DeadlineExceeded) {
				errCode = "ERR_TIMEOUT"
			} else {
				errCode = "ERR_CANCELLED"
			}
			return resp, fmt.Errorf("%w: %v", callCtx.Err(), runErr)
		}
		detail := sanitizeSSHDetail(stderr.buf.String(), req.LeaseToken)
		errCode = "ERR_REMOTE_HOST_UNAVAILABLE"
		if detail != "" {
			return resp, fmt.Errorf("%w: %v: %s", ErrSSHRemoteUnavailable, runErr, detail)
		}
		return resp, fmt.Errorf("%w: %v", ErrSSHRemoteUnavailable, runErr)
	}

	if strings.TrimSpace(stdout.buf.String()) == "" {
		errCode = "ERR_REMOTE_HOST_UNAVAILABLE"
		detail := sanitizeSSHDetail(stderr.buf.String(), req.LeaseToken)
		if detail != "" {
			return resp, fmt.Errorf("%w: empty response: %s", ErrSSHRemoteUnavailable, detail)
		}
		return resp, fmt.Errorf("%w: empty response from remote mcp-stdio", ErrSSHRemoteUnavailable)
	}

	var (
		parsed     sshRPCResponse
		matched    bool
		sawInvalid bool
	)
	for _, rawLine := range bytes.Split(stdout.buf.Bytes(), []byte{'\n'}) {
		trimmed := bytes.TrimSpace(rawLine)
		if len(trimmed) == 0 {
			continue
		}
		var candidate sshRPCResponse
		if uerr := json.Unmarshal(trimmed, &candidate); uerr != nil {
			sawInvalid = true
			continue
		}
		if candidate.JSONRPC != "2.0" || candidate.Method != "" || !sshRPCIDMatches(candidate.ID, reqID) {
			if candidate.JSONRPC == "2.0" && candidate.Method == "" && (len(candidate.Result) > 0 || candidate.Error != nil) {
				sawInvalid = true
			}
			continue
		}
		parsed = candidate
		matched = true
		break
	}
	if !matched {
		errCode = "ERR_REMOTE_HOST_UNAVAILABLE"
		if sawInvalid {
			return resp, fmt.Errorf("%w: invalid or mismatched JSON-RPC response", ErrSSHRemoteFailed)
		}
		return resp, fmt.Errorf("%w: no matching JSON-RPC response from remote mcp-stdio", ErrSSHRemoteFailed)
	}
	if parsed.Error != nil {
		parsed.Error.Message = sanitizeSSHDetail(parsed.Error.Message, req.LeaseToken)
		if len(parsed.Error.Data) > 0 {
			sanitizedData := strings.ReplaceAll(string(parsed.Error.Data), req.LeaseToken, diag.MaskSecret(req.LeaseToken))
			if json.Valid([]byte(sanitizedData)) {
				parsed.Error.Data = json.RawMessage(sanitizedData)
			} else {
				parsed.Error.Data = nil
			}
		}
		resp.RemoteError = parsed.Error
		errCode = "ERR_REMOTE_RPC_ERROR"
		return resp, nil
	}
	if len(parsed.Result) == 0 {
		errCode = "ERR_REMOTE_HOST_UNAVAILABLE"
		return resp, fmt.Errorf("%w: remote JSON-RPC response missing result and error", ErrSSHRemoteFailed)
	}
	resp.Result = parsed.Result
	errCode = ""
	return resp, nil
}
