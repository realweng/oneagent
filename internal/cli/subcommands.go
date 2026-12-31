package cli

import (
	"bufio"
	"bytes"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"strconv"
	"strings"

	"oneagent/internal/platform"
	"oneagent/internal/transport"
)

func dialLocalDaemon() (*transport.IPCClient, error) {
	paths, err := platform.DefaultRuntimePaths()
	if err != nil {
		return nil, err
	}
	tokBytes, err := os.ReadFile(paths.BootTokenPath)
	if err != nil {
		return nil, fmt.Errorf("read boot token (%s): %w (is `oneagent daemon` running?)", paths.BootTokenPath, err)
	}
	return transport.DialUnix(paths.SocketPath, string(bytes.TrimSpace(tokBytes)))
}

// runApprove enforces an interactive TTY guard so unattended scripts/agents cannot self-approve.
func runApprove(args []string, stdout, stderr io.Writer) int {
	if !isInteractiveTTY() {
		fmt.Fprintf(stderr, "error [%s]: `oneagent approve` requires an interactive TTY (non-TTY approval blocked)\n", transport.ErrCodeNonTTYBlocked)
		return 1
	}
	if len(args) < 2 {
		fmt.Fprintln(stderr, "usage: oneagent approve <approval_id> <--allow|--deny> [--reason <text>]")
		return 2
	}
	approvalID := args[0]
	var allow, deny bool
	var reason string
	for i := 1; i < len(args); i++ {
		switch args[i] {
		case "--allow":
			allow = true
		case "--deny":
			deny = true
		case "--reason":
			if i+1 < len(args) {
				reason = args[i+1]
				i++
			}
		}
	}
	if allow == deny {
		fmt.Fprintln(stderr, "error: specify exactly one of --allow or --deny")
		return 2
	}
	client, err := dialLocalDaemon()
	if err != nil {
		fmt.Fprintf(stderr, "approve error: %v\n", err)
		return 1
	}
	defer client.Close()

	var res map[string]any
	if err := client.Call("approval.resolve", map[string]any{
		"approval_id": approvalID,
		"allow":       allow,
		"actor":       "cli-tty",
		"reason":      reason,
	}, &res); err != nil {
		fmt.Fprintf(stderr, "approval.resolve error: %v\n", err)
		return 1
	}
	enc := json.NewEncoder(stdout)
	enc.SetIndent("", "  ")
	_ = enc.Encode(res)
	return 0
}

func runToken(args []string, stdout, stderr io.Writer) int {
	if len(args) == 0 {
		fmt.Fprintln(stderr, "usage: oneagent token <issue|validate|revoke> ...")
		return 2
	}
	client, err := dialLocalDaemon()
	if err != nil {
		fmt.Fprintf(stderr, "token error: %v\n", err)
		return 1
	}
	defer client.Close()

	switch args[0] {
	case "issue":
		threadID, scope := "", "read"
		ttlSec := 900
		for i := 1; i < len(args); i++ {
			switch args[i] {
			case "--thread":
				if i+1 < len(args) {
					threadID = args[i+1]
					i++
				}
			case "--scope":
				if i+1 < len(args) {
					scope = args[i+1]
					i++
				}
			case "--ttl":
				if i+1 < len(args) {
					if v, err := strconv.Atoi(args[i+1]); err == nil {
						ttlSec = v
					}
					i++
				}
			}
		}
		var out map[string]any
		if err := client.Call("token.issue", map[string]any{
			"thread_id":   threadID,
			"scope":       scope,
			"ttl_seconds": ttlSec,
		}, &out); err != nil {
			fmt.Fprintf(stderr, "token.issue error: %v\n", err)
			return 1
		}
		_ = json.NewEncoder(stdout).Encode(out)
		return 0
	case "validate":
		if len(args) < 2 {
			fmt.Fprintln(stderr, "usage: oneagent token validate <token>")
			return 2
		}
		var out map[string]any
		if err := client.Call("token.validate", map[string]string{"token": args[1]}, &out); err != nil {
			fmt.Fprintf(stderr, "token.validate error: %v\n", err)
			return 1
		}
		_ = json.NewEncoder(stdout).Encode(out)
		return 0
	case "revoke":
		if len(args) < 2 {
			fmt.Fprintln(stderr, "usage: oneagent token revoke <token>")
			return 2
		}
		var out map[string]any
		if err := client.Call("token.revoke", map[string]string{"token": args[1]}, &out); err != nil {
			fmt.Fprintf(stderr, "token.revoke error: %v\n", err)
			return 1
		}
		_ = json.NewEncoder(stdout).Encode(out)
		return 0
	default:
		fmt.Fprintf(stderr, "unknown token subcommand %q\n", args[0])
		return 2
	}
}

func runInspect(stdout, stderr io.Writer) int {
	client, err := dialLocalDaemon()
	if err != nil {
		fmt.Fprintf(stderr, "inspect error: %v\n", err)
		return 1
	}
	defer client.Close()

	var status map[string]any
	if err := client.Call("daemon.status", nil, &status); err != nil {
		fmt.Fprintf(stderr, "daemon.status error: %v\n", err)
		return 1
	}
	var pending map[string]any
	if err := client.Call("approval.list", nil, &pending); err != nil {
		fmt.Fprintf(stderr, "approval.list error: %v\n", err)
		return 1
	}
	enc := json.NewEncoder(stdout)
	enc.SetIndent("", "  ")
	_ = enc.Encode(map[string]any{
		"status":    status,
		"approvals": pending["pending"],
	})
	return 0
}

// runMCPStdio bridges newline-delimited JSON-RPC stdio frames to the local daemon's mcp.call RPC.
func runMCPStdio(args []string, stdin io.Reader, stdout, stderr io.Writer) int {
	var leaseToken, tokenEnv string
	for i := 0; i < len(args); i++ {
		switch args[i] {
		case "--token":
			if i+1 < len(args) {
				leaseToken = args[i+1]
				i++
			}
		case "--token-env":
			if i+1 < len(args) {
				tokenEnv = args[i+1]
				i++
			}
		}
	}
	if leaseToken == "" && tokenEnv != "" {
		leaseToken = strings.TrimSpace(os.Getenv(tokenEnv))
	}
	if leaseToken == "" {
		leaseToken = strings.TrimSpace(os.Getenv("ONEAGENT_MCP_LEASE_TOKEN"))
	}
	if leaseToken == "" {
		fmt.Fprintln(stderr, "error: --token, --token-env, or ONEAGENT_MCP_LEASE_TOKEN is required")
		return 2
	}

	client, err := dialLocalDaemon()
	if err != nil {
		fmt.Fprintf(stderr, "mcp-stdio dial error: %v\n", err)
		return 1
	}
	defer client.Close()

	sc := bufio.NewScanner(stdin)
	sc.Buffer(make([]byte, 64*1024), 4*1024*1024)
	for sc.Scan() {
		line := bytes.TrimSpace(sc.Bytes())
		if len(line) == 0 {
			continue
		}
		var req struct {
			JSONRPC string          `json:"jsonrpc"`
			ID      json.RawMessage `json:"id,omitempty"`
			Method  string          `json:"method"`
			Params  json.RawMessage `json:"params,omitempty"`
		}
		if err := json.Unmarshal(line, &req); err != nil {
			_ = json.NewEncoder(stdout).Encode(map[string]any{
				"jsonrpc": "2.0",
				"id":      nil,
				"error":   map[string]any{"code": -32700, "message": "parse error: " + err.Error()},
			})
			continue
		}
		var result any
		err := client.Call("mcp.call", map[string]any{
			"lease_token": leaseToken,
			"method":      req.Method,
			"params":      req.Params,
		}, &result)
		resp := map[string]any{
			"jsonrpc": "2.0",
			"id":      req.ID,
		}
		if err != nil {
			errMap := map[string]any{"code": -32001, "message": err.Error()}
			var rpcErr *transport.RPCErrorObj
			if errors.As(err, &rpcErr) && rpcErr.ErrorCode != "" {
				errMap["error_code"] = rpcErr.ErrorCode
			}
			resp["error"] = errMap
		} else {
			resp["result"] = result
		}
		_ = json.NewEncoder(stdout).Encode(resp)
	}
	if err := sc.Err(); err != nil {
		fmt.Fprintf(stderr, "mcp-stdio read error: %v\n", err)
		return 1
	}
	return 0
}
