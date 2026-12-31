package orchestrator

import (
	"crypto/rand"
	"crypto/subtle"
	"encoding/hex"
	"errors"
	"fmt"
	"strings"
	"sync"
	"time"
)

// defaultScrubPrefixes lists sensitive host environment variables stripped from spawned agent subprocesses
// unless explicitly passed via extra.
var defaultScrubKeys = map[string]bool{
	"ONEAGENT_IPC_BOOT_TOKEN":  true,
	"ONEAGENT_MCP_LEASE_TOKEN": true,
	"ONEAGENT_MCP_TOKEN":       true,
	"ONEAGENT_TEST_TTY":        true,
	"AWS_SECRET_ACCESS_KEY":    true,
	"AWS_SESSION_TOKEN":        true,
	"GITHUB_TOKEN":             true,
	"GH_TOKEN":                 true,
	"GITLAB_TOKEN":             true,
	"NPM_TOKEN":                true,
	"DOCKER_AUTH_CONFIG":       true,
}

// ScrubEnv strips sensitive host secrets from base env and applies explicit overrides.
func ScrubEnv(base []string, extra map[string]string) []string {
	out := make([]string, 0, len(base)+len(extra)+1)
	seen := make(map[string]bool, len(extra)+1)

	for _, kv := range base {
		k, _, ok := strings.Cut(kv, "=")
		if !ok {
			continue
		}
		if _, override := extra[k]; override {
			continue
		}
		if defaultScrubKeys[k] || strings.HasPrefix(k, "ONEAGENT_SECRET_") {
			continue
		}
		out = append(out, kv)
		seen[k] = true
	}
	for k, v := range extra {
		out = append(out, k+"="+v)
		seen[k] = true
	}
	if !seen["ONEAGENT_MANAGED"] {
		out = append(out, "ONEAGENT_MANAGED=1")
	}
	return out
}

// Lease represents a scoped, time-limited mcp_lease_token bound to a thread.
type Lease struct {
	Token     string    `json:"token"`
	ThreadID  string    `json:"thread_id"`
	Scope     string    `json:"scope"`
	IssuedAt  time.Time `json:"issued_at"`
	ExpiresAt time.Time `json:"expires_at"`
	Revoked   bool      `json:"revoked"`
}

// LeaseStore manages scoped mcp_lease_token lifecycle in memory (with constant-time lookup).
type LeaseStore struct {
	mu     sync.RWMutex
	leases map[string]*Lease
}

func NewLeaseStore() *LeaseStore {
	return &LeaseStore{
		leases: make(map[string]*Lease),
	}
}

// Issue mints a new 256-bit hex mcp_lease_token valid for ttl.
func (s *LeaseStore) Issue(threadID, scope string, ttl time.Duration) (*Lease, error) {
	if ttl <= 0 {
		ttl = 15 * time.Minute
	}
	if scope == "" {
		scope = "read"
	}
	var raw [32]byte
	if _, err := rand.Read(raw[:]); err != nil {
		return nil, err
	}
	tok := "oal_" + hex.EncodeToString(raw[:])
	now := time.Now().UTC()
	l := &Lease{
		Token:     tok,
		ThreadID:  threadID,
		Scope:     scope,
		IssuedAt:  now,
		ExpiresAt: now.Add(ttl),
	}
	s.mu.Lock()
	s.leases[tok] = l
	s.mu.Unlock()
	cp := *l
	return &cp, nil
}

var (
	ErrLeaseInvalid = errors.New("invalid lease token")
	ErrLeaseRevoked = errors.New("lease token revoked")
	ErrLeaseExpired = errors.New("lease token expired")
)

// Validate checks whether token exists, is unrevoked, and has not expired.
func (s *LeaseStore) Validate(token string) (*Lease, error) {
	if token == "" {
		return nil, fmt.Errorf("%w: empty lease token", ErrLeaseInvalid)
	}
	s.mu.RLock()
	defer s.mu.RUnlock()

	var matched *Lease
	for k, l := range s.leases {
		if subtle.ConstantTimeCompare([]byte(k), []byte(token)) == 1 {
			matched = l
			break
		}
	}
	if matched == nil {
		return nil, ErrLeaseInvalid
	}
	if matched.Revoked {
		return nil, ErrLeaseRevoked
	}
	if time.Now().UTC().After(matched.ExpiresAt) {
		return nil, ErrLeaseExpired
	}
	cp := *matched
	return &cp, nil
}

// Revoke immediately invalidates a lease token.
func (s *LeaseStore) Revoke(token string) bool {
	s.mu.Lock()
	defer s.mu.Unlock()
	l, ok := s.leases[token]
	if !ok {
		return false
	}
	l.Revoked = true
	return true
}
