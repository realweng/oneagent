package orchestrator

import (
	"context"
	"database/sql"
	"encoding/json"
	"errors"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"regexp"
	"strings"
	"sync"
	"time"

	"oneagent/internal/acp"
	"oneagent/internal/diag"
	"oneagent/internal/drivererr"
	"oneagent/internal/id"
	"oneagent/internal/storage"
)

// Event kinds persisted in events/<thread_id>.ndjson and pushed as events.push notifications.
const (
	EventTurnStarted      = "turn.started"
	EventTurnDelta        = "turn.delta"
	EventToolUpdate       = "tool.update"
	EventApprovalCreated  = "approval.created"
	EventApprovalResolved = "approval.resolved"
	EventTurnCompleted    = "turn.completed"
	EventTurnFailed       = "turn.failed"
	EventThreadUpdated    = "thread.updated"
	EventUserMessage      = "user_message"
	EventSystemNotice     = "system_notice"
	EventContextUsage     = "context.usage"
	EventContextCompacted = "context.compacted"
	EventDriverHandoff    = "driver.handoff"
	EventSubagentSpawned  = "subagent.spawned"
	EventCheckpointUpdate = "checkpoint.updated"
)

var (
	ErrWorkspaceNotFound       = errors.New("workspace not found")
	ErrThreadNotFound          = errors.New("thread not found")
	ErrTurnRunning             = errors.New("a turn is already running for this thread")
	ErrTurnNotFound            = errors.New("turn not found")
	ErrWorktreeGit             = errors.New("git worktree operation failed")
	ErrWorktreeConflict        = errors.New("worktree merge conflict detected; merge aborted")
	ErrAdapterChecksumMismatch = errors.New("hot-patch adapter sha256 checksum mismatch")
	ErrSkillHashMismatch       = errors.New("skill file hash mismatch against skills.lock.json")
	ErrSubagentNotFound        = errors.New("subagent not found")
	ErrSubagentNotAllowed      = errors.New("thread is not a subagent")
	ErrCheckpointNotFound      = errors.New("checkpoint not found")
	ErrCheckpointUnavailable   = errors.New("checkpoint unavailable: workspace is not a git repository")
)

// OutboundEvent is an orchestrator-level real-time event forwarded by the daemon to subscribed clients.
type OutboundEvent struct {
	Event    string
	ThreadID string
	TraceID  string
	Seq      uint64
	Data     any
}

// Workspace is a registered project root.
type Workspace struct {
	ID          string `json:"id"`
	Name        string `json:"name"`
	RootPath    string `json:"root_path"`
	IsGitRepo   bool   `json:"is_git_repo"`
	CreatedAtMs int64  `json:"created_at_ms"`
	UpdatedAtMs int64  `json:"updated_at_ms"`
}

// Thread is a persistent parallel agent conversation bound to a workspace or worktree.
type Thread struct {
	ID              string `json:"id"`
	ProjectID       string `json:"project_id,omitempty"`
	Title           string `json:"title"`
	DriverID        string `json:"driver_id"`
	DriverSessionID string `json:"driver_session_id,omitempty"`
	WorkspacePath   string `json:"workspace_path"`
	WorktreePath    string `json:"worktree_path,omitempty"`
	WorktreeBranch  string `json:"worktree_branch,omitempty"`
	BaseCommitSHA   string `json:"base_commit_sha,omitempty"`
	Model           string `json:"model,omitempty"`
	ReasoningEffort string `json:"reasoning_effort,omitempty"`
	PermissionMode  string `json:"permission_mode,omitempty"`
	ParentThreadID  string `json:"parent_thread_id,omitempty"`
	Role            string `json:"role,omitempty"`
	IsolationMode   string `json:"isolation_mode,omitempty"`
	IsArchived      bool   `json:"is_archived"`
	LastEventSeq    uint64 `json:"last_event_seq"`
	CreatedAtMs     int64  `json:"created_at_ms"`
	UpdatedAtMs     int64  `json:"updated_at_ms"`
	Status          string `json:"status"`

	contextSummary string
}

// Turn is one prompt execution within a thread.
type Turn struct {
	ID              string  `json:"id"`
	ThreadID        string  `json:"thread_id"`
	TraceID         string  `json:"trace_id"`
	State           string  `json:"state"`
	StartedAtMs     int64   `json:"started_at_ms"`
	EndedAtMs       int64   `json:"ended_at_ms,omitempty"`
	Model           string  `json:"model,omitempty"`
	ReasoningEffort string  `json:"reasoning_effort,omitempty"`
	PermissionMode  string  `json:"permission_mode,omitempty"`
	InputTokens     int     `json:"input_tokens,omitempty"`
	OutputTokens    int     `json:"output_tokens,omitempty"`
	CacheReadTokens int     `json:"cache_read_tokens,omitempty"`
	TTFTMs          int64   `json:"ttft_ms,omitempty"`
	GenTPS          float64 `json:"gen_tps,omitempty"`
}

// CreateThreadRequest holds validated params for thread.create.
type CreateThreadRequest struct {
	ProjectID       string `json:"project_id"`
	Title           string `json:"title"`
	DriverID        string `json:"driver_id"`
	WorkspacePath   string `json:"workspace_path"`
	WorktreeEnabled bool   `json:"worktree_enabled"`
	Branch          string `json:"branch"`
	Model           string `json:"model,omitempty"`
	ReasoningEffort string `json:"reasoning_effort,omitempty"`
	PermissionMode  string `json:"permission_mode,omitempty"`
}

// UpdateThreadConfigRequest holds params for thread.update_config. Nil fields remain unchanged.
type UpdateThreadConfigRequest struct {
	ThreadID        string  `json:"thread_id"`
	Model           *string `json:"model,omitempty"`
	ReasoningEffort *string `json:"reasoning_effort,omitempty"`
	PermissionMode  *string `json:"permission_mode,omitempty"`
}

// CompactThreadRequest holds params for thread.compact.
type CompactThreadRequest struct {
	ThreadID  string `json:"thread_id"`
	FocusNote string `json:"focus_note,omitempty"`
	Automatic bool   `json:"automatic,omitempty"`
}

// CompactThreadResult is returned by thread.compact.
type CompactThreadResult struct {
	ThreadID        string  `json:"thread_id"`
	Method          string  `json:"method"` // native | core_summary
	Summary         string  `json:"summary"`
	FocusNote       string  `json:"focus_note,omitempty"`
	PreviousSession string  `json:"previous_session_id,omitempty"`
	TokensBefore    int     `json:"tokens_before"`
	TokensAfter     int     `json:"tokens_after"`
	ContextPercent  float64 `json:"context_percent"`
	CompactedAtMs   int64   `json:"compacted_at_ms"`
}

// StartTurnRequest holds params for turn.start.
type StartTurnRequest struct {
	ThreadID        string            `json:"thread_id"`
	Prompt          string            `json:"prompt"`
	DriverID        string            `json:"driver_id"`
	Model           string            `json:"model,omitempty"`
	ReasoningEffort string            `json:"reasoning_effort,omitempty"`
	PermissionMode  string            `json:"permission_mode,omitempty"`
	SecretEnv       map[string]string `json:"secret_env,omitempty"`
}

// StartTurnResult is returned immediately by turn.start while the turn runs asynchronously.
type StartTurnResult struct {
	TurnID   string `json:"turn_id"`
	ThreadID string `json:"thread_id"`
	TraceID  string `json:"trace_id"`
	State    string `json:"state"`
	DriverID string `json:"driver_id"`
}

// SessionManagerOptions configures a SessionManager.
type SessionManagerOptions struct {
	DataDir        string
	SelfExecutable string
	ApprovalTTL    time.Duration
	DriverResolver DriverResolverFunc
	EnvResolver    *EnvResolver
	AdapterLoader  *AdapterLoader
	SkillVerifier  func(ctx context.Context, workspacePath string) error
	OnEvent        func(OutboundEvent)
}

type activeTurn struct {
	threadID string
	turnID   string
	traceID  string
	cancel   context.CancelFunc

	mu        sync.Mutex
	client    *acp.Client
	sessionID string
}

func (a *activeTurn) setClient(c *acp.Client) {
	a.mu.Lock()
	a.client = c
	a.mu.Unlock()
}

func (a *activeTurn) setSessionID(sid string) {
	a.mu.Lock()
	a.sessionID = sid
	a.mu.Unlock()
}

func (a *activeTurn) snapshot() (*acp.Client, string) {
	a.mu.Lock()
	defer a.mu.Unlock()
	return a.client, a.sessionID
}

// SessionManager coordinates workspace/thread/turn persistence, ACP driver dispatch, and approvals.
type SessionManager struct {
	store       *storage.Store
	opts        SessionManagerOptions
	approvals   *ApprovalEngine
	worktrees   *WorktreeManager
	envResolver *EnvResolver

	mu     sync.Mutex
	active map[string]*activeTurn // keyed by thread_id

	evMu    sync.Mutex
	lastSeq map[string]uint64

	capMu            sync.Mutex
	kimiCapCache     map[string]kimiCapCacheEntry
	kimiModeConfigID map[string]string
	acpCommands      map[string][]SlashCommandCapability

	ctxMu       sync.Mutex
	lastContext map[string]TurnMetrics
	compacting  map[string]bool
}

// NewSessionManager builds a SessionManager. Approvals must be the daemon-shared ApprovalEngine.
func NewSessionManager(store *storage.Store, approvals *ApprovalEngine, opts SessionManagerOptions) *SessionManager {
	if opts.ApprovalTTL <= 0 {
		opts.ApprovalTTL = 45 * time.Second
	}
	if opts.EnvResolver == nil {
		opts.EnvResolver = DefaultEnvResolver()
	}
	if opts.DriverResolver == nil {
		opts.DriverResolver = DefaultDriverResolverWithEnv(opts.SelfExecutable, opts.EnvResolver)
	}
	if approvals == nil {
		approvals = NewApprovalEngine()
	}
	return &SessionManager{
		store:       store,
		opts:        opts,
		approvals:   approvals,
		worktrees:   NewWorktreeManager(),
		envResolver: opts.EnvResolver,
		active:      make(map[string]*activeTurn),
		lastSeq:     make(map[string]uint64),
	}
}

// EnvResolver returns the environment/PATH resolver used for driver subprocesses.
func (m *SessionManager) EnvResolver() *EnvResolver { return m.envResolver }

// Approvals returns the shared ApprovalEngine.
func (m *SessionManager) Approvals() *ApprovalEngine { return m.approvals }

// Worktrees returns the WorktreeManager used for thread worktree management.
func (m *SessionManager) Worktrees() *WorktreeManager { return m.worktrees }

func (m *SessionManager) emit(ev OutboundEvent) {
	if m.opts.OnEvent != nil {
		m.opts.OnEvent(ev)
	}
}

// Close cancels all active turns (daemon shutdown).
func (m *SessionManager) Close() {
	m.mu.Lock()
	active := make([]*activeTurn, 0, len(m.active))
	for _, at := range m.active {
		active = append(active, at)
	}
	m.mu.Unlock()
	for _, at := range active {
		at.cancel()
	}
}

// ResolveDriver resolves the DriverSpec for driverID, honoring hot-patch adapter overrides.
func (m *SessionManager) ResolveDriver(ctx context.Context, driverID, workspacePath string) (DriverSpec, error) {
	if m.opts.AdapterLoader != nil {
		spec, err := m.opts.AdapterLoader.Resolve(ctx, driverID, workspacePath)
		if err != nil {
			return DriverSpec{}, err
		}
		if spec != nil {
			return *spec, nil
		}
	}
	return m.opts.DriverResolver(ctx, driverID, workspacePath)
}

// ---------------- Workspaces ----------------

// ListWorkspaces returns all registered workspaces ordered by recency.
func (m *SessionManager) ListWorkspaces(ctx context.Context) ([]Workspace, error) {
	rows, err := m.store.Reader().QueryContext(ctx, `
		SELECT id, name, root_path, is_git_repo, created_at_ms, updated_at_ms
		FROM projects ORDER BY updated_at_ms DESC, id ASC;`)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Workspace{}
	for rows.Next() {
		var w Workspace
		var isGit int
		if err := rows.Scan(&w.ID, &w.Name, &w.RootPath, &isGit, &w.CreatedAtMs, &w.UpdatedAtMs); err != nil {
			return nil, err
		}
		w.IsGitRepo = isGit != 0
		out = append(out, w)
	}
	return out, rows.Err()
}

// AddWorkspace registers (or returns the existing) workspace for rootPath.
func (m *SessionManager) AddWorkspace(ctx context.Context, name, rootPath string) (Workspace, error) {
	if strings.TrimSpace(rootPath) == "" {
		return Workspace{}, fmt.Errorf("%w: root_path is required", ErrInvalidParams)
	}
	abs, err := filepath.Abs(rootPath)
	if err != nil {
		return Workspace{}, err
	}
	if canon, err := filepath.EvalSymlinks(abs); err == nil {
		abs = canon
	}
	fi, err := os.Stat(abs)
	if err != nil || !fi.IsDir() {
		return Workspace{}, fmt.Errorf("%w: workspace path %q is not a directory", ErrInvalidParams, rootPath)
	}
	if strings.TrimSpace(name) == "" {
		name = filepath.Base(abs)
	}
	var existing Workspace
	var isGit int
	err = m.store.Reader().QueryRowContext(ctx, `
		SELECT id, name, root_path, is_git_repo, created_at_ms, updated_at_ms
		FROM projects WHERE root_path = ?;`, abs).Scan(&existing.ID, &existing.Name, &existing.RootPath, &isGit, &existing.CreatedAtMs, &existing.UpdatedAtMs)
	if err == nil {
		existing.IsGitRepo = isGit != 0
		return existing, nil
	}
	if !errors.Is(err, sql.ErrNoRows) {
		return Workspace{}, err
	}
	now := time.Now().UnixMilli()
	w := Workspace{
		ID:          id.New(id.PrefixProject),
		Name:        strings.TrimSpace(name),
		RootPath:    abs,
		IsGitRepo:   IsGitRepo(ctx, abs),
		CreatedAtMs: now,
		UpdatedAtMs: now,
	}
	err = m.store.WithWriteTx(ctx, func(conn *sql.Conn) error {
		isGit := 0
		if w.IsGitRepo {
			isGit = 1
		}
		_, err := conn.ExecContext(ctx, `
			INSERT INTO projects (id, name, root_path, is_git_repo, created_at_ms, updated_at_ms)
			VALUES (?, ?, ?, ?, ?, ?);`, w.ID, w.Name, w.RootPath, isGit, now, now)
		return err
	})
	if err != nil {
		return Workspace{}, err
	}
	return w, nil
}

// IsGitRepo reports whether dir is inside a git work tree.
func IsGitRepo(ctx context.Context, dir string) bool {
	if dir == "" {
		return false
	}
	out, err := runGit(ctx, "-C", dir, "rev-parse", "--is-inside-work-tree")
	return err == nil && strings.TrimSpace(out) == "true"
}

// ---------------- Threads ----------------

const threadSelectColumns = `
	t.id, COALESCE(t.project_id,''), t.title, t.driver_id, COALESCE(t.driver_session_id,''),
	t.workspace_path, COALESCE(t.worktree_path,''), COALESCE(t.worktree_branch,''), COALESCE(t.base_commit_sha,''),
	COALESCE(t.model,''), COALESCE(t.effort,''), COALESCE(t.permission_mode,''),
	t.is_archived, t.last_event_seq, t.created_at_ms, t.updated_at_ms,
	COALESCE((SELECT state FROM turns WHERE thread_id = t.id ORDER BY started_at_ms DESC LIMIT 1), ''),
	COALESCE(t.context_summary,''),
	COALESCE(t.parent_thread_id,''), COALESCE(t.role,'primary'), COALESCE(t.isolation_mode,'')`

func scanThread(sc interface{ Scan(...any) error }) (Thread, error) {
	var t Thread
	var archived int
	var lastState string
	err := sc.Scan(
		&t.ID, &t.ProjectID, &t.Title, &t.DriverID, &t.DriverSessionID,
		&t.WorkspacePath, &t.WorktreePath, &t.WorktreeBranch, &t.BaseCommitSHA,
		&t.Model, &t.ReasoningEffort, &t.PermissionMode,
		&archived, &t.LastEventSeq, &t.CreatedAtMs, &t.UpdatedAtMs, &lastState,
		&t.contextSummary,
		&t.ParentThreadID, &t.Role, &t.IsolationMode,
	)
	if err != nil {
		return Thread{}, err
	}
	t.IsArchived = archived != 0
	t.Status = normalizeThreadStatus(lastState)
	return t, nil
}

func normalizeThreadStatus(lastTurnState string) string {
	switch lastTurnState {
	case "running", "approval_pending":
		return lastTurnState
	case "completed":
		return "completed"
	default:
		return "idle"
	}
}

// ListThreads returns threads optionally filtered by project and archived flag.
func (m *SessionManager) ListThreads(ctx context.Context, projectID string, includeArchived bool) ([]Thread, error) {
	query := `SELECT ` + threadSelectColumns + ` FROM threads t WHERE 1=1`
	args := []any{}
	if projectID != "" {
		query += ` AND t.project_id = ?`
		args = append(args, projectID)
	}
	if !includeArchived {
		query += ` AND t.is_archived = 0`
	}
	query += ` ORDER BY t.updated_at_ms DESC, t.id DESC;`
	rows, err := m.store.Reader().QueryContext(ctx, query, args...)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []Thread{}
	for rows.Next() {
		t, err := scanThread(rows)
		if err != nil {
			return nil, err
		}
		out = append(out, t)
	}
	return out, rows.Err()
}

// GetThread fetches one thread by id.
func (m *SessionManager) GetThread(ctx context.Context, threadID string) (Thread, error) {
	if threadID == "" {
		return Thread{}, fmt.Errorf("%w: thread_id is required", ErrInvalidParams)
	}
	row := m.store.Reader().QueryRowContext(ctx, `SELECT `+threadSelectColumns+` FROM threads t WHERE t.id = ?;`, threadID)
	t, err := scanThread(row)
	if errors.Is(err, sql.ErrNoRows) {
		return Thread{}, fmt.Errorf("%w: %q", ErrThreadNotFound, threadID)
	}
	return t, err
}

// CreateThread persists a new thread, optionally provisioning an isolated git worktree.
func (m *SessionManager) CreateThread(ctx context.Context, req CreateThreadRequest) (Thread, error) {
	end := diag.StartSpan(ctx, "orchestrator", "thread.create")
	title := strings.TrimSpace(req.Title)
	if title == "" {
		title = "New Thread"
	}
	driverID := strings.TrimSpace(req.DriverID)
	if driverID == "" {
		driverID = "claude"
	}
	workspacePath := strings.TrimSpace(req.WorkspacePath)
	if workspacePath == "" && req.ProjectID != "" {
		err := m.store.Reader().QueryRowContext(ctx, `SELECT root_path FROM projects WHERE id = ?;`, req.ProjectID).Scan(&workspacePath)
		if errors.Is(err, sql.ErrNoRows) {
			end(slog.String("err_code", "ERR_NOT_FOUND"))
			return Thread{}, fmt.Errorf("%w: project %q", ErrWorkspaceNotFound, req.ProjectID)
		}
		if err != nil {
			end(slog.String("err_code", "ERR_INTERNAL"))
			return Thread{}, err
		}
	}
	if workspacePath == "" {
		end(slog.String("err_code", "ERR_INVALID_PARAMS"))
		return Thread{}, fmt.Errorf("%w: project_id or workspace_path is required", ErrInvalidParams)
	}
	absWS, err := filepath.Abs(workspacePath)
	if err != nil {
		end(slog.String("err_code", "ERR_INVALID_PARAMS"))
		return Thread{}, err
	}
	if canon, err := filepath.EvalSymlinks(absWS); err == nil {
		absWS = canon
	}
	if fi, err := os.Stat(absWS); err != nil || !fi.IsDir() {
		end(slog.String("err_code", "ERR_INVALID_PARAMS"))
		return Thread{}, fmt.Errorf("%w: workspace_path %q is not a directory", ErrInvalidParams, workspacePath)
	}

	cfgModel, cfgEffort, cfgMode := "", "", ""
	if strings.TrimSpace(req.Model) != "" || strings.TrimSpace(req.ReasoningEffort) != "" || strings.TrimSpace(req.PermissionMode) != "" {
		caps := m.DriverCapabilities(ctx, driverID, absWS)
		var cerr error
		cfgModel, cfgEffort, cfgMode, cerr = normalizeDriverConfig(caps, driverID, req.Model, req.ReasoningEffort, req.PermissionMode)
		if cerr != nil {
			end(slog.String("err_code", "ERR_INVALID_PARAMS"))
			return Thread{}, cerr
		}
	}

	now := time.Now().UnixMilli()
	thr := Thread{
		ID:              id.New(id.PrefixThread),
		ProjectID:       req.ProjectID,
		Title:           title,
		DriverID:        driverID,
		WorkspacePath:   absWS,
		Model:           cfgModel,
		ReasoningEffort: cfgEffort,
		PermissionMode:  cfgMode,
		CreatedAtMs:     now,
		UpdatedAtMs:     now,
		Status:          "idle",
		Role:            "primary",
	}
	if thr.ProjectID == "" {
		// Best-effort link to a registered workspace with the same root path.
		_ = m.store.Reader().QueryRowContext(ctx, `SELECT id FROM projects WHERE root_path = ?;`, absWS).Scan(&thr.ProjectID)
	}

	if req.WorktreeEnabled {
		if !IsGitRepo(ctx, absWS) {
			end(slog.String("err_code", "ERR_WORKTREE_GIT"))
			return Thread{}, fmt.Errorf("%w: workspace %q is not a git repository", ErrWorktreeGit, absWS)
		}
		branch := strings.TrimSpace(req.Branch)
		if branch == "" {
			branch = "wt/" + thr.ID
		}
		wtDir := filepath.Join(m.opts.DataDir, "worktrees", thr.ID)
		if _, err := m.worktrees.CreateWorktree(ctx, absWS, wtDir, branch, "HEAD"); err != nil {
			end(slog.String("err_code", "ERR_WORKTREE_GIT"))
			return Thread{}, fmt.Errorf("%w: %v", ErrWorktreeGit, err)
		}
		thr.WorktreePath = wtDir
		thr.WorktreeBranch = branch
		if out, err := runGit(ctx, "-C", absWS, "rev-parse", "HEAD"); err == nil {
			thr.BaseCommitSHA = strings.TrimSpace(out)
		}
	}

	err = m.store.WithWriteTx(ctx, func(conn *sql.Conn) error {
		if thr.ProjectID == "" {
			_, err := conn.ExecContext(ctx, `
				INSERT INTO threads (id, project_id, title, driver_id, workspace_path, worktree_path, worktree_branch, base_commit_sha, model, effort, permission_mode, created_at_ms, updated_at_ms)
				VALUES (?, NULL, ?, ?, ?, NULLIF(?, ''), NULLIF(?, ''), NULLIF(?, ''), NULLIF(?, ''), NULLIF(?, ''), NULLIF(?, ''), ?, ?);`,
				thr.ID, thr.Title, thr.DriverID, thr.WorkspacePath, thr.WorktreePath, thr.WorktreeBranch, thr.BaseCommitSHA,
				thr.Model, thr.ReasoningEffort, thr.PermissionMode, now, now)
			return err
		}
		_, err := conn.ExecContext(ctx, `
			INSERT INTO threads (id, project_id, title, driver_id, workspace_path, worktree_path, worktree_branch, base_commit_sha, model, effort, permission_mode, created_at_ms, updated_at_ms)
			VALUES (?, ?, ?, ?, ?, NULLIF(?, ''), NULLIF(?, ''), NULLIF(?, ''), NULLIF(?, ''), NULLIF(?, ''), NULLIF(?, ''), ?, ?);`,
			thr.ID, thr.ProjectID, thr.Title, thr.DriverID, thr.WorkspacePath, thr.WorktreePath, thr.WorktreeBranch, thr.BaseCommitSHA,
			thr.Model, thr.ReasoningEffort, thr.PermissionMode, now, now)
		return err
	})
	if err != nil {
		if thr.WorktreePath != "" {
			cleanupCtx, cleanupCancel := context.WithTimeout(context.Background(), 10*time.Second)
			_ = m.worktrees.RemoveWorktree(cleanupCtx, absWS, thr.WorktreePath, true)
			_, _ = runGit(cleanupCtx, "-C", absWS, "branch", "-D", thr.WorktreeBranch)
			cleanupCancel()
		}
		end(slog.String("err_code", "ERR_INTERNAL"))
		return Thread{}, err
	}
	end(slog.String("thread_id", thr.ID), slog.Bool("worktree", req.WorktreeEnabled))
	m.emit(OutboundEvent{Event: EventThreadUpdated, ThreadID: thr.ID, Data: thr})
	return thr, nil
}

// ArchiveThread marks a thread archived and cancels any active turn on it.
func (m *SessionManager) ArchiveThread(ctx context.Context, threadID string) (Thread, error) {
	end := diag.StartSpan(ctx, "orchestrator", "thread.archive")
	if _, err := m.GetThread(ctx, threadID); err != nil {
		end(slog.String("err_code", "ERR_NOT_FOUND"))
		return Thread{}, err
	}
	m.cancelActive(threadID)
	now := time.Now().UnixMilli()
	err := m.store.WithWriteTx(ctx, func(conn *sql.Conn) error {
		_, err := conn.ExecContext(ctx, `UPDATE threads SET is_archived = 1, updated_at_ms = ? WHERE id = ?;`, now, threadID)
		return err
	})
	if err != nil {
		end(slog.String("err_code", "ERR_INTERNAL"))
		return Thread{}, err
	}
	thr, err := m.GetThread(ctx, threadID)
	if err == nil {
		m.emit(OutboundEvent{Event: EventThreadUpdated, ThreadID: threadID, Data: thr})
	}
	end()
	return thr, err
}

// ---------------- Turns ----------------

func (m *SessionManager) setActive(at *activeTurn) bool {
	m.mu.Lock()
	defer m.mu.Unlock()
	if _, exists := m.active[at.threadID]; exists {
		return false
	}
	m.active[at.threadID] = at
	return true
}

func (m *SessionManager) unregisterActive(threadID string, at *activeTurn) {
	m.mu.Lock()
	defer m.mu.Unlock()
	if cur, ok := m.active[threadID]; ok && cur == at {
		delete(m.active, threadID)
	}
}

func (m *SessionManager) cancelActive(threadID string) *activeTurn {
	m.mu.Lock()
	at := m.active[threadID]
	m.mu.Unlock()
	if at != nil {
		at.cancel()
	}
	return at
}

// ActiveTurn returns a snapshot of the active turn id/trace for a thread (if any).
func (m *SessionManager) ActiveTurn(threadID string) (turnID, traceID string, ok bool) {
	m.mu.Lock()
	defer m.mu.Unlock()
	at, exists := m.active[threadID]
	if !exists {
		return "", "", false
	}
	return at.turnID, at.traceID, true
}

var validEnvName = regexp.MustCompile(`^[A-Za-z_][A-Za-z0-9_]*$`)

func validateSecretEnv(secretEnv map[string]string) error {
	if len(secretEnv) > 32 {
		return fmt.Errorf("%w: secret_env supports at most 32 entries", ErrInvalidParams)
	}
	for k, v := range secretEnv {
		if !validEnvName.MatchString(k) || strings.HasPrefix(k, "ONEAGENT_") {
			return fmt.Errorf("%w: invalid secret_env name %q", ErrInvalidParams, k)
		}
		if len(v) > 64*1024 {
			return fmt.Errorf("%w: secret_env value for %q is too large", ErrInvalidParams, k)
		}
		if strings.ContainsRune(v, 0) {
			return fmt.Errorf("%w: secret_env value for %q contains NUL", ErrInvalidParams, k)
		}
	}
	return nil
}

// StartTurn validates, persists, and asynchronously launches one ACP turn.
func (m *SessionManager) StartTurn(ctx context.Context, req StartTurnRequest) (StartTurnResult, error) {
	end := diag.StartSpan(ctx, "orchestrator", "turn.start")
	prompt := strings.TrimSpace(req.Prompt)
	if prompt == "" {
		end(slog.String("err_code", "ERR_INVALID_PARAMS"))
		return StartTurnResult{}, fmt.Errorf("%w: prompt is required", ErrInvalidParams)
	}
	if err := validateSecretEnv(req.SecretEnv); err != nil {
		end(slog.String("err_code", "ERR_INVALID_PARAMS"))
		return StartTurnResult{}, err
	}
	thread, err := m.GetThread(ctx, req.ThreadID)
	if err != nil {
		errCode := "ERR_NOT_FOUND"
		if errors.Is(err, ErrThreadNotFound) {
			errCode = "ERR_NOT_FOUND"
		}
		end(slog.String("err_code", errCode))
		return StartTurnResult{}, err
	}
	if thread.IsArchived {
		end(slog.String("err_code", "ERR_CONFLICT"))
		return StartTurnResult{}, fmt.Errorf("%w: thread %q is archived", ErrConflict, thread.ID)
	}
	driverID := thread.DriverID
	if strings.TrimSpace(req.DriverID) != "" {
		driverID = strings.TrimSpace(req.DriverID)
	}
	workDir := thread.WorktreePath
	if workDir == "" {
		workDir = thread.WorkspacePath
	}
	caps := m.DriverCapabilities(ctx, driverID, workDir)
	effModel := firstNonEmpty(req.Model, thread.Model)
	effEffort := firstNonEmpty(req.ReasoningEffort, thread.ReasoningEffort)
	effMode := firstNonEmpty(req.PermissionMode, thread.PermissionMode)
	cfgModel, cfgEffort, cfgMode, cfgErr := normalizeDriverConfig(caps, driverID, effModel, effEffort, effMode)
	if cfgErr != nil {
		end(slog.String("err_code", "ERR_INVALID_PARAMS"))
		return StartTurnResult{}, cfgErr
	}
	metricModel := firstNonEmpty(cfgModel, caps.DefaultModel)
	metricEffort := cfgEffort
	if metricEffort == "" {
		// Only surface a default effort when the selected model supports effort.
		for _, mc := range caps.Models {
			if mc.ID == metricModel && mc.SupportsEffort {
				metricEffort = firstNonEmpty(mc.DefaultEffort, caps.DefaultEffort)
				break
			}
		}
	}
	metricMode := firstNonEmpty(cfgMode, caps.DefaultPermissionMode)
	if err := m.verifySkillsForTurn(ctx, thread, workDir); err != nil {
		errCode := errorCodeForSkillErr(err)
		end(slog.String("err_code", errCode))
		return StartTurnResult{}, err
	}
	spec, err := m.ResolveDriver(ctx, driverID, workDir)
	if err != nil {
		end(slog.String("err_code", "ERR_DRIVER_UNAVAILABLE"))
		return StartTurnResult{}, err
	}

	traceID := diag.TraceIDFromContext(ctx)
	if traceID == "" {
		traceID = diag.NewTraceID()
	}
	now := time.Now().UnixMilli()
	turn := Turn{
		ID:              id.New(id.PrefixTurn),
		ThreadID:        thread.ID,
		TraceID:         traceID,
		State:           "running",
		StartedAtMs:     now,
		Model:           metricModel,
		ReasoningEffort: metricEffort,
		PermissionMode:  metricMode,
	}
	at := &activeTurn{
		threadID: thread.ID,
		turnID:   turn.ID,
		traceID:  turn.TraceID,
	}
	turnCtx, cancel := context.WithCancel(context.Background())
	at.cancel = cancel
	// Acquire the per-thread active slot before touching the DB so a rejected concurrent
	// turn.start never leaves a synthetic turn row shadowing the real running turn's status.
	if !m.setActive(at) {
		cancel()
		end(slog.String("err_code", "ERR_TURN_RUNNING"))
		return StartTurnResult{}, fmt.Errorf("%w: thread %q", ErrTurnRunning, thread.ID)
	}
	err = m.store.WithWriteTx(ctx, func(conn *sql.Conn) error {
		if _, err := conn.ExecContext(ctx, `
			INSERT INTO turns (id, thread_id, trace_id, state, started_at_ms, model, effort, permission_mode)
			VALUES (?, ?, ?, 'running', ?, NULLIF(?, ''), NULLIF(?, ''), NULLIF(?, ''));`,
			turn.ID, turn.ThreadID, turn.TraceID, now, turn.Model, turn.ReasoningEffort, turn.PermissionMode); err != nil {
			return err
		}
		if driverID != thread.DriverID {
			if _, err := conn.ExecContext(ctx, `UPDATE threads SET driver_id = ?, updated_at_ms = ? WHERE id = ?;`, driverID, now, thread.ID); err != nil {
				return err
			}
		}
		return nil
	})
	if err != nil {
		m.unregisterActive(thread.ID, at)
		cancel()
		end(slog.String("err_code", "ERR_INTERNAL"))
		return StartTurnResult{}, err
	}

	userMsgPayload := map[string]any{"turn_id": turn.ID, "role": "user", "text": prompt, "thread_id": thread.ID}
	userSeq, _ := m.appendEvent(ctx, thread.ID, storage.EventRecord{
		TurnID:  turn.ID,
		Kind:    EventUserMessage,
		Payload: mustJSON(userMsgPayload),
	})
	m.emit(OutboundEvent{Event: EventUserMessage, ThreadID: thread.ID, TraceID: turn.TraceID, Seq: userSeq, Data: userMsgPayload})
	startedPayload := map[string]any{
		"turn_id": turn.ID, "thread_id": thread.ID, "driver_id": driverID, "state": "running",
		"model": turn.Model, "reasoning_effort": turn.ReasoningEffort, "permission_mode": turn.PermissionMode,
	}
	startedSeq, _ := m.appendEvent(ctx, thread.ID, storage.EventRecord{
		TurnID:  turn.ID,
		Kind:    EventTurnStarted,
		Payload: mustJSON(startedPayload),
	})
	m.emit(OutboundEvent{Event: EventTurnStarted, ThreadID: thread.ID, TraceID: turn.TraceID, Seq: startedSeq, Data: startedPayload})

	thread.DriverID = driverID
	// Capture a pre-turn git snapshot before any write operations run.
	if _, cpErr := m.CreateTurnCheckpoint(ctx, thread.ID, turn.ID, "Before turn"); cpErr != nil && !errors.Is(cpErr, ErrCheckpointUnavailable) {
		diag.RecordEvent(ctx, "orchestrator", "checkpoint.create_failed",
			slog.String("thread_id", thread.ID),
			slog.String("turn_id", turn.ID),
			slog.String("err_code", "ERR_CHECKPOINT_CREATE"),
		)
	}
	go m.runTurn(turnCtx, thread, turn, prompt, driverID, req.SecretEnv, spec, at, caps, cfgModel, cfgEffort, cfgMode)

	end(slog.String("turn_id", turn.ID), slog.String("driver_id", driverID))
	return StartTurnResult{
		TurnID:   turn.ID,
		ThreadID: thread.ID,
		TraceID:  turn.TraceID,
		State:    "running",
		DriverID: driverID,
	}, nil
}

// CancelTurn cancels the active turn for threadID or turnID.
func (m *SessionManager) CancelTurn(ctx context.Context, threadID, turnID string) (Turn, error) {
	end := diag.StartSpan(ctx, "orchestrator", "turn.cancel")
	m.mu.Lock()
	var target *activeTurn
	for _, at := range m.active {
		if (turnID != "" && at.turnID == turnID) || (turnID == "" && threadID != "" && at.threadID == threadID) {
			target = at
			break
		}
	}
	m.mu.Unlock()
	if target == nil {
		end(slog.String("err_code", "ERR_TURN_NOT_FOUND"))
		return Turn{}, fmt.Errorf("%w: thread=%q turn=%q", ErrTurnNotFound, threadID, turnID)
	}
	client, sid := target.snapshot()
	if client != nil && sid != "" && client.Cancel(sid) == nil {
		// Give the adapter a grace window to interrupt its child gracefully and return a
		// cancelled prompt result; force-kill the adapter only if it remains unresponsive.
		time.AfterFunc(4*time.Second, target.cancel)
	} else {
		target.cancel()
	}
	end(slog.String("turn_id", target.turnID))
	return Turn{ID: target.turnID, ThreadID: target.threadID, TraceID: target.traceID, State: "cancelled_by_user"}, nil
}

// verifySkillsForTurn enforces skill pins for the canonical workspace root and the effective
// turn directory (worktree). Settings locks and verifies the workspace root; a worktree without
// its own lockfile is checked against the workspace-root lock so worktree drift cannot bypass it.
func (m *SessionManager) verifySkillsForTurn(ctx context.Context, thread Thread, workDir string) error {
	if m.opts.SkillVerifier == nil {
		return nil
	}
	verifiedRoot := false
	if thread.WorkspacePath != "" {
		if err := m.opts.SkillVerifier(ctx, thread.WorkspacePath); err != nil {
			return err
		}
		verifiedRoot = true
	}
	if workDir == "" || workDir == thread.WorkspacePath {
		if !verifiedRoot && workDir != "" {
			return m.opts.SkillVerifier(ctx, workDir)
		}
		return nil
	}
	if err := m.opts.SkillVerifier(ctx, workDir); err != nil {
		return err
	}
	if thread.WorkspacePath != "" {
		wsLock := filepath.Join(thread.WorkspacePath, SkillLockFilename)
		if _, err := os.Lstat(wsLock); err == nil {
			wtLock := filepath.Join(workDir, SkillLockFilename)
			if _, werr := os.Lstat(wtLock); errors.Is(werr, os.ErrNotExist) {
				if err := verifyWorktreeSkillsAgainstLock(ctx, workDir, wsLock); err != nil {
					return err
				}
			}
		}
	}
	return nil
}

func (m *SessionManager) buildDriverEnv(secretEnv map[string]string) []string {
	extra := map[string]string{}
	for k, v := range secretEnv {
		if !validEnvName.MatchString(k) || strings.HasPrefix(k, "ONEAGENT_") {
			continue
		}
		extra[k] = v
	}
	if diag.Enabled() {
		extra["ONEAGENT_DEBUG"] = "1"
	}
	if m.envResolver != nil {
		return m.envResolver.EnvWithPATH(os.Environ(), extra)
	}
	return ScrubEnv(os.Environ(), extra)
}

func (m *SessionManager) runTurn(ctx context.Context, thread Thread, turn Turn, prompt, driverID string, secretEnv map[string]string, spec DriverSpec, at *activeTurn, caps DriverCapabilities, cfgModel, cfgEffort, cfgMode string) {
	ctx = diag.ContextWithTraceID(ctx, turn.TraceID)
	spanEnd := diag.StartSpan(ctx, "orchestrator", "turn.run")
	defer spanEnd(slog.String("turn_id", turn.ID))

	window := modelContextWindow(caps, turn.Model)
	if window <= 0 {
		window = 200000
	}
	timing := &turnTiming{
		turnID:    turn.ID,
		threadID:  thread.ID,
		driverID:  driverID,
		model:     turn.Model,
		window:    window,
		threshold: DefaultCompactionThreshold,
	}
	var finalMetrics *TurnMetrics

	var finishOnce sync.Once
	finish := func(state, stopReason, errCode, errMsg string, extra ...map[string]any) {
		finishOnce.Do(func() {
			traceCtx := diag.ContextWithTraceID(context.Background(), turn.TraceID)
			now := time.Now().UnixMilli()
			_ = m.updateTurnRow(turn.ID, state, now, finalMetrics)
			payload := map[string]any{
				"turn_id":          turn.ID,
				"thread_id":        thread.ID,
				"state":            state,
				"stop_reason":      stopReason,
				"model":            turn.Model,
				"reasoning_effort": turn.ReasoningEffort,
				"permission_mode":  turn.PermissionMode,
			}
			if errCode != "" {
				payload["error_code"] = errCode
			}
			if errMsg != "" {
				payload["error"] = errMsg
			}
			for _, mExtra := range extra {
				for k, v := range mExtra {
					payload[k] = v
				}
			}
			if finalMetrics != nil {
				for k, v := range metricsToMap(*finalMetrics) {
					if k == "thread_id" || k == "turn_id" {
						continue
					}
					payload[k] = v
				}
			}
			payloadJSON := mustJSON(payload)
			isFailure := state != "completed" && state != "cancelled_by_user"
			// Final context.usage is persisted and emitted before completion so replay always sees it.
			if finalMetrics != nil {
				m.rememberContextMetrics(thread.ID, *finalMetrics)
				m.emitContextUsage(traceCtx, thread, turn.ID, *finalMetrics, true)
			}
			// Append turn.completed (and turn.failed for failed states) while the slot is still
			// held so NDJSON seq order is always completion before any subsequent turn's events;
			// then release the slot and emit under m.mu so a racing turn.start cannot publish
			// turn.started ahead of completion.
			completedSeq, _ := m.appendEvent(traceCtx, thread.ID, storage.EventRecord{
				TurnID:  turn.ID,
				Kind:    EventTurnCompleted,
				Payload: payloadJSON,
			})
			var failedSeq uint64
			if isFailure {
				failedSeq, _ = m.appendEvent(traceCtx, thread.ID, storage.EventRecord{
					TurnID:  turn.ID,
					Kind:    EventTurnFailed,
					Payload: payloadJSON,
				})
			}
			m.mu.Lock()
			if cur, ok := m.active[thread.ID]; ok && cur == at {
				delete(m.active, thread.ID)
			}
			m.emit(OutboundEvent{Event: EventTurnCompleted, ThreadID: thread.ID, TraceID: turn.TraceID, Seq: completedSeq, Data: payload})
			if isFailure {
				m.emit(OutboundEvent{Event: EventTurnFailed, ThreadID: thread.ID, TraceID: turn.TraceID, Seq: failedSeq, Data: payload})
			}
			m.mu.Unlock()
			if finalMetrics != nil && state == "completed" && finalMetrics.NeedsCompaction {
				go m.autoCompactIfNeeded(thread.ID)
			}
		})
	}
	defer func() {
		if r := recover(); r != nil {
			finish("failed_adapter_crash", "", "ERR_ADAPTER_PANIC", fmt.Sprintf("adapter runtime panic: %v", r))
		}
		m.unregisterActive(thread.ID, at)
		at.cancel()
	}()

	workDir := thread.WorktreePath
	if workDir == "" {
		workDir = thread.WorkspacePath
	}
	env := m.buildDriverEnv(secretEnv)
	onUpdate := func(raw json.RawMessage) {
		m.handleACPUpdate(ctx, thread, turn, timing, raw)
	}
	onPerm := func(pctx context.Context, raw json.RawMessage) (any, *acp.RPCError) {
		return m.handlePermission(ctx, raw, thread, turn)
	}

	client, err := acp.Start(ctx, workDir, spec.Command, spec.Args, env, onUpdate, onPerm)
	if err != nil {
		if ctx.Err() != nil {
			finish("cancelled_by_user", "", "ERR_CANCELLED", err.Error())
		} else {
			finish("failed_adapter_crash", "", "ERR_ACP_START", err.Error())
		}
		return
	}
	at.setClient(client)
	defer client.Close()

	initCtx, initCancel := context.WithTimeout(ctx, 20*time.Second)
	_, err = client.Initialize(initCtx)
	initCancel()
	if err != nil {
		if ctx.Err() != nil {
			finish("cancelled_by_user", "", "ERR_CANCELLED", err.Error())
		} else {
			finish("failed_adapter_crash", "", "ERR_ACP_INIT", err.Error())
		}
		return
	}

	sessionID := thread.DriverSessionID
	loaded := false
	if sessionID != "" {
		sessCtx, sessCancel := context.WithTimeout(ctx, 30*time.Second)
		var loadRes map[string]any
		err = client.Call(sessCtx, "session/load", map[string]any{
			"sessionId":  sessionID,
			"cwd":        workDir,
			"mcpServers": []any{},
		}, &loadRes)
		sessCancel()
		loaded = err == nil
	}
	if !loaded {
		sessCtx, sessCancel := context.WithTimeout(ctx, 30*time.Second)
		var sessRes acp.SessionNewResult
		err = client.Call(sessCtx, "session/new", map[string]any{
			"cwd":        workDir,
			"mcpServers": []any{},
		}, &sessRes)
		sessCancel()
		if err != nil {
			if ctx.Err() != nil {
				finish("cancelled_by_user", "", "ERR_CANCELLED", err.Error())
			} else {
				finish("failed_adapter_crash", "", "ERR_ACP_SESSION", err.Error())
			}
			return
		}
		sessionID = sessRes.SessionID
		_ = m.updateDriverSessionID(context.Background(), thread.ID, sessionID)
	}
	at.setSessionID(sessionID)
	m.applySessionDriverConfig(ctx, client, sessionID, driverID, cfgModel, cfgEffort, cfgMode, caps)

	driverPrompt := prompt
	if !loaded {
		if handoffPrompt := m.latestHandoffCapsulePrompt(ctx, thread.ID, driverID); handoffPrompt != "" {
			driverPrompt = "A cross-driver handoff capsule was prepared for you. Continue seamlessly from it.\n\n" +
				handoffPrompt + "\n\n[End of handoff capsule]\n\nUser request:\n" + prompt
		} else if strings.TrimSpace(thread.contextSummary) != "" {
			driverPrompt = "The conversation context was compacted. Continue seamlessly from this structured summary of earlier work.\n\n" +
				thread.contextSummary + "\n\n[End of compacted summary]\n\nUser request:\n" + prompt
		}
	}

	var promptRes struct {
		StopReason string          `json:"stopReason"`
		Result     any             `json:"result"`
		SessionID  string          `json:"sessionId"`
		Usage      json.RawMessage `json:"usage"`
		Meta       json.RawMessage `json:"_meta"`
		TokenUsage json.RawMessage `json:"tokenUsage"`
	}
	timing.markSent(time.Now())
	err = client.Call(ctx, "session/prompt", map[string]any{
		"sessionId": sessionID,
		"prompt":    []map[string]any{{"type": "text", "text": driverPrompt}},
	}, &promptRes)
	tSent, tFirstToken, tDone := timing.timestamps()
	if err != nil {
		if ctx.Err() != nil || errors.Is(err, context.Canceled) {
			finish("cancelled_by_user", "", "ERR_CANCELLED", "")
			return
		}
		limitCode := ""
		var suggested []string
		var rpcErr *acp.RPCError
		if errors.As(err, &rpcErr) && len(rpcErr.Data) > 0 {
			var hd acp.HandoffErrorData
			if jerr := json.Unmarshal(rpcErr.Data, &hd); jerr == nil && drivererr.IsLimitCode(hd.ErrorCode) {
				limitCode = hd.ErrorCode
				suggested = hd.SuggestedHandoffDrivers
			}
		}
		if limitCode == "" {
			if c, ok := drivererr.Classify(err.Error()); ok {
				limitCode = c
			}
		}
		if limitCode != "" {
			if len(suggested) == 0 {
				suggested = drivererr.SuggestedHandoffDrivers(driverID)
			}
			finish("failed_limit_exceeded", "", limitCode, err.Error(), map[string]any{
				"suggested_handoff_drivers": suggested,
			})
			return
		}
		finish("failed_adapter_crash", "", "ERR_ACP_PROMPT", err.Error())
		return
	}
	usage := parseTokenUsage(promptRes.Usage)
	if usage.isZero() {
		usage = parseTokenUsage(promptRes.Meta)
	}
	if usage.isZero() {
		usage = parseTokenUsage(promptRes.TokenUsage)
	}
	acpUsed, acpWindow := timing.acpContext()
	if usage.isZero() && acpUsed > 0 {
		usage = TokenUsage{InputTokens: acpUsed}
	}
	if acpWindow > 0 {
		window = acpWindow
	}
	metrics := computeTurnMetrics(thread.ID, turn.ID, driverID, turn.Model, usage, window, tSent, tFirstToken, tDone, DefaultCompactionThreshold)
	finalMetrics = &metrics
	if promptRes.SessionID != "" && promptRes.SessionID != thread.DriverSessionID {
		_ = m.updateDriverSessionID(context.Background(), thread.ID, promptRes.SessionID)
	}
	if promptRes.StopReason == "cancelled" || promptRes.StopReason == "canceled" {
		finish("cancelled_by_user", promptRes.StopReason, "ERR_CANCELLED", "")
		return
	}
	finish("completed", promptRes.StopReason, "", "")
}

// applySessionDriverConfig forwards per-turn model/effort/permission selections over ACP
// session/set_config_option. Internal adapters and native Kimi ACP map these to CLI flags/config.
func (m *SessionManager) applySessionDriverConfig(ctx context.Context, client *acp.Client, sessionID, driverID, model, effort, mode string, caps DriverCapabilities) {
	setOpt := func(configID, value string) bool {
		cctx, cancel := context.WithTimeout(ctx, 3*time.Second)
		defer cancel()
		var out map[string]any
		err := client.Call(cctx, "session/set_config_option", map[string]any{
			"sessionId": sessionID,
			"configId":  configID,
			"value":     value,
		}, &out)
		if err != nil {
			diag.RecordEvent(ctx, "orchestrator", "session.set_config_option",
				slog.String("driver_id", driverID),
				slog.String("config_id", configID),
				slog.String("err_code", "ERR_ACP_SET_CONFIG"),
			)
			return false
		}
		return true
	}
	if model != "" {
		setOpt("model", model)
	}
	if effort != "" {
		if !setOpt("reasoning_effort", effort) {
			setOpt("effort", effort)
		}
	}
	if mode != "" {
		candidates := []string{"permission_mode"}
		if driverID == "kimi" {
			m.capMu.Lock()
			discovered := m.kimiModeConfigID[driverID]
			m.capMu.Unlock()
			if discovered != "" && discovered != "permission_mode" {
				candidates = append([]string{discovered}, candidates...)
			}
			candidates = append(candidates, "mode", "approval_policy")
		}
		for _, cid := range candidates {
			if setOpt(cid, mode) {
				break
			}
		}
	}
}

// updateTurnRow persists terminal turn state plus token/TPS metrics in one transaction.
func (m *SessionManager) updateTurnRow(turnID, state string, endedAtMs int64, metrics *TurnMetrics) error {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	return m.store.WithWriteTx(ctx, func(conn *sql.Conn) error {
		var ended any
		if state != "running" && state != "approval_pending" {
			ended = endedAtMs
		}
		if metrics == nil {
			_, err := conn.ExecContext(context.Background(), `
				UPDATE turns SET state = ?, ended_at_ms = COALESCE(?, ended_at_ms) WHERE id = ?;`, state, ended, turnID)
			return err
		}
		_, err := conn.ExecContext(context.Background(), `
			UPDATE turns SET state = ?, ended_at_ms = COALESCE(?, ended_at_ms),
				input_tokens = ?, output_tokens = ?, cache_read_tokens = ?, ttft_ms = ?, gen_tps = ?
			WHERE id = ?;`,
			state, ended,
			metrics.InputTokens, metrics.OutputTokens, metrics.CacheReadInputTokens, metrics.TTFTMs, metrics.GenTPS,
			turnID)
		return err
	})
}

func (m *SessionManager) updateTurnState(turnID, state string, endedAtMs int64) error {
	ctx, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	return m.store.WithWriteTx(ctx, func(conn *sql.Conn) error {
		var ended any
		if state != "running" && state != "approval_pending" {
			ended = endedAtMs
		}
		_, err := conn.ExecContext(context.Background(), `
			UPDATE turns SET state = ?, ended_at_ms = COALESCE(?, ended_at_ms) WHERE id = ?;`, state, ended, turnID)
		return err
	})
}

func (m *SessionManager) updateDriverSessionID(ctx context.Context, threadID, sessionID string) error {
	return m.store.WithWriteTx(ctx, func(conn *sql.Conn) error {
		_, err := conn.ExecContext(ctx, `UPDATE threads SET driver_session_id = ?, updated_at_ms = ? WHERE id = ?;`,
			sessionID, time.Now().UnixMilli(), threadID)
		return err
	})
}

func (m *SessionManager) appendEvent(ctx context.Context, threadID string, rec storage.EventRecord) (uint64, error) {
	if rec.TsMs == 0 {
		rec.TsMs = time.Now().UnixMilli()
	}
	m.evMu.Lock()
	defer m.evMu.Unlock()
	seq, ok := m.lastSeq[threadID]
	if !ok {
		seedCtx, seedCancel := context.WithTimeout(context.Background(), 3*time.Second)
		var dbSeq uint64
		_ = m.store.Reader().QueryRowContext(seedCtx, `SELECT last_event_seq FROM threads WHERE id = ?;`, threadID).Scan(&dbSeq)
		seedCancel()
		if fileSeq, ferr := m.store.Events().LastSeq(threadID); ferr == nil && fileSeq > dbSeq {
			dbSeq = fileSeq
		}
		seq = dbSeq
	}
	rec.Seq = seq + 1
	if err := m.store.Events().AppendContext(ctx, threadID, rec); err != nil {
		return 0, err
	}
	m.lastSeq[threadID] = rec.Seq
	bg, cancel := context.WithTimeout(context.Background(), 3*time.Second)
	defer cancel()
	_ = m.store.WithWriteTx(bg, func(conn *sql.Conn) error {
		_, err := conn.ExecContext(bg, `UPDATE threads SET last_event_seq = ?, updated_at_ms = ? WHERE id = ?;`,
			rec.Seq, rec.TsMs, threadID)
		return err
	})
	return rec.Seq, nil
}

// ---------------- ACP permission bridge ----------------

type acpPermissionParams struct {
	SessionID string `json:"sessionId"`
	ToolName  string `json:"toolName"`
	Command   string `json:"command"`
	ToolCall  struct {
		ToolCallID string          `json:"toolCallId"`
		Title      string          `json:"title"`
		Kind       string          `json:"kind"`
		RawInput   json.RawMessage `json:"rawInput"`
	} `json:"toolCall"`
	RawInput json.RawMessage `json:"rawInput"`
	Options  []struct {
		OptionID string `json:"optionId"`
		Name     string `json:"name"`
		Kind     string `json:"kind"`
	} `json:"options"`
}

func (m *SessionManager) handlePermission(turnCtx context.Context, raw json.RawMessage, thread Thread, turn Turn) (any, *acp.RPCError) {
	var p acpPermissionParams
	_ = json.Unmarshal(raw, &p)

	toolName := firstNonEmpty(p.ToolCall.Title, p.ToolName, p.ToolCall.Kind, "tool")
	rawInput := p.ToolCall.RawInput
	if len(rawInput) == 0 {
		rawInput = p.RawInput
	}
	var input map[string]any
	if len(rawInput) > 0 {
		_ = json.Unmarshal(rawInput, &input)
	}
	command := p.Command
	if command == "" {
		command = firstStringField(input, "command", "cmd", "script")
	}
	if command == "" && len(rawInput) > 0 {
		s := string(rawInput)
		if len(s) > 512 {
			s = s[:512] + "…"
		}
		command = s
	}
	targetPath := firstStringField(input, "path", "file_path", "target_path", "filePath")
	risk := "medium"
	lowerTool := strings.ToLower(toolName + " " + p.ToolCall.Kind)
	if p.ToolCall.Kind == "execute" || command != "" ||
		strings.Contains(lowerTool, "shell") || strings.Contains(lowerTool, "bash") || strings.Contains(lowerTool, "exec") {
		risk = "high"
	}

	rec := m.approvals.RegisterContext(turnCtx, ApprovalRecord{
		ThreadID:   thread.ID,
		TurnID:     turn.ID,
		ToolName:   toolName,
		TargetPath: targetPath,
		Command:    command,
		RiskLevel:  risk,
	}, m.opts.ApprovalTTL)

	summary := firstNonEmpty(command, targetPath, toolName)
	_ = m.insertPendingApproval(context.Background(), rec, thread.DriverID, summary, raw)
	_ = m.updateTurnState(turn.ID, "approval_pending", time.Now().UnixMilli())
	approvalSeq, _ := m.appendEvent(context.Background(), thread.ID, storage.EventRecord{
		TurnID:  turn.ID,
		Kind:    EventApprovalCreated,
		Payload: mustJSON(rec),
	})
	m.emit(OutboundEvent{Event: EventApprovalCreated, ThreadID: thread.ID, TraceID: turn.TraceID, Seq: approvalSeq, Data: rec})

	final := m.approvals.Wait(turnCtx, rec.ID)

	aprState := "denied_by_user"
	switch final.Decision {
	case DecisionApproved:
		aprState = "approved"
	case DecisionDenied:
		aprState = "denied_by_user"
	case DecisionExpired:
		if turnCtx.Err() != nil {
			aprState = "cancelled_by_user"
		} else {
			aprState = "denied_timeout"
		}
	}
	bg := context.Background()
	_ = m.updateApprovalRowState(bg, final.ID, aprState, final.Actor)
	switch {
	case aprState == "approved" || aprState == "denied_by_user":
		_ = m.updateTurnState(turn.ID, "running", time.Now().UnixMilli())
	case aprState == "denied_timeout":
		_ = m.updateTurnState(turn.ID, "approval_timed_out", time.Now().UnixMilli())
	case aprState == "cancelled_by_user" && turnCtx.Err() != nil:
		// Turn finishing path owns final cancelled_by_user state.
	}
	recOut := final
	recOut.ThreadID = thread.ID
	recOut.TurnID = turn.ID
	recOut.Decision = ApprovalDecision(aprState)
	resolvedSeq, _ := m.appendEvent(bg, thread.ID, storage.EventRecord{
		TurnID:  turn.ID,
		Kind:    EventApprovalResolved,
		Payload: mustJSON(recOut),
	})
	m.emit(OutboundEvent{Event: EventApprovalResolved, ThreadID: thread.ID, TraceID: turn.TraceID, Seq: resolvedSeq, Data: recOut})

	if final.Decision == DecisionApproved {
		optID := chooseAllowOption(p.Options)
		return map[string]any{
			"outcome": map[string]any{"outcome": "selected", "optionId": optID},
		}, nil
	}
	return map[string]any{
		"outcome": map[string]any{"outcome": "cancelled"},
	}, nil
}

func chooseAllowOption(options []struct {
	OptionID string `json:"optionId"`
	Name     string `json:"name"`
	Kind     string `json:"kind"`
}) string {
	fallback := ""
	for _, opt := range options {
		k := strings.ToLower(opt.Kind)
		if strings.Contains(k, "allow") {
			if strings.Contains(k, "once") {
				return opt.OptionID
			}
			if fallback == "" {
				fallback = opt.OptionID
			}
		}
	}
	if fallback != "" {
		return fallback
	}
	if len(options) > 0 {
		return options[0].OptionID
	}
	return "allow_once"
}

func (m *SessionManager) handleACPUpdate(ctx context.Context, thread Thread, turn Turn, timing *turnTiming, raw json.RawMessage) {
	var env struct {
		Update json.RawMessage `json:"update"`
	}
	_ = json.Unmarshal(raw, &env)
	updRaw := env.Update
	if len(updRaw) == 0 {
		updRaw = raw
	}
	var upd map[string]any
	if err := json.Unmarshal(updRaw, &upd); err != nil {
		return
	}
	kind, _ := upd["sessionUpdate"].(string)
	switch kind {
	case "agent_message_chunk", "agent_thought_chunk":
		text := extractACPText(upd["content"])
		if text == "" {
			return
		}
		thought := kind == "agent_thought_chunk"
		payload := map[string]any{"turn_id": turn.ID, "thread_id": thread.ID, "text": text, "thought": thought}
		seq, _ := m.appendEvent(ctx, thread.ID, storage.EventRecord{
			TurnID:  turn.ID,
			Kind:    EventTurnDelta,
			Payload: mustJSON(payload),
		})
		m.emit(OutboundEvent{Event: EventTurnDelta, ThreadID: thread.ID, TraceID: turn.TraceID, Seq: seq, Data: payload})
		if !thought && timing != nil {
			if approx, ok := timing.noteDelta(text); ok {
				m.emitContextUsage(ctx, thread, turn.ID, approx, false)
			}
		}
	case "tool_call", "tool_call_update":
		toolCallID := firstNonEmpty(strField(upd, "toolCallId"), strField(upd, "tool_call_id"))
		title := firstNonEmpty(strField(upd, "title"), strField(upd, "name"))
		toolKind := strField(upd, "kind")
		status := firstNonEmpty(strField(upd, "status"), map[bool]string{true: "in_progress", false: "completed"}[kind == "tool_call"])
		payload := map[string]any{
			"turn_id":      turn.ID,
			"thread_id":    thread.ID,
			"tool_call_id": toolCallID,
			"title":        title,
			"kind":         toolKind,
			"status":       status,
		}
		seq, _ := m.appendEvent(ctx, thread.ID, storage.EventRecord{
			TurnID:  turn.ID,
			Kind:    EventToolUpdate,
			Payload: mustJSON(payload),
		})
		m.emit(OutboundEvent{Event: EventToolUpdate, ThreadID: thread.ID, TraceID: turn.TraceID, Seq: seq, Data: payload})
	case "available_commands_update":
		cmds := parseAvailableCommands(upd)
		if len(cmds) == 0 {
			return
		}
		m.capMu.Lock()
		if m.acpCommands == nil {
			m.acpCommands = make(map[string][]SlashCommandCapability)
		}
		existing := m.acpCommands[thread.DriverID]
		merged := dedupeSlashCommands(append(existing, cmds...))
		// Keep only ACP-advertised entries sourced from ACP; dedupeSlashCommands preserves first.
		m.acpCommands[thread.DriverID] = merged
		m.capMu.Unlock()
	case "usage_update":
		used := intField(upd, "used", "tokens_used", "context_used_tokens")
		size := intField(upd, "size", "context_window", "window")
		if timing != nil && (used > 0 || size > 0) {
			timing.setACPContext(used, size)
		}
	}
}

// ---------------- Approval persistence ----------------

func (m *SessionManager) insertPendingApproval(ctx context.Context, rec ApprovalRecord, driverID, summary string, raw json.RawMessage) error {
	if len(raw) == 0 {
		raw = json.RawMessage(`{}`)
	}
	tctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	return m.store.WithWriteTx(tctx, func(conn *sql.Conn) error {
		_, err := conn.ExecContext(tctx, `
			INSERT OR REPLACE INTO approval_requests
			(id, turn_id, thread_id, driver_id, tool_name, action_summary, target_path, raw_payload_json, state, expires_at_ms, created_at_ms, trace_id)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?, 'pending', ?, ?, ?);`,
			rec.ID, rec.TurnID, rec.ThreadID, driverID, rec.ToolName, summary, rec.TargetPath, string(raw),
			rec.ExpiresAt.UnixMilli(), rec.CreatedAt.UnixMilli(), rec.TraceID)
		return err
	})
}

func (m *SessionManager) updateApprovalRowState(ctx context.Context, approvalID, state, actor string) error {
	tctx, cancel := context.WithTimeout(ctx, 3*time.Second)
	defer cancel()
	return m.store.WithWriteTx(tctx, func(conn *sql.Conn) error {
		_, err := conn.ExecContext(tctx, `
			UPDATE approval_requests SET state = ?, resolved_by = NULLIF(?, ''), resolved_at_ms = ? WHERE id = ?;`,
			state, actor, time.Now().UnixMilli(), approvalID)
		return err
	})
}

// SyncApprovalResolution persists an approval resolution made through the RPC handler.
func (m *SessionManager) SyncApprovalResolution(ctx context.Context, rec ApprovalRecord) {
	state := "denied_by_user"
	switch rec.Decision {
	case DecisionApproved:
		state = "approved"
	case DecisionExpired:
		state = "denied_timeout"
	}
	_ = m.updateApprovalRowState(ctx, rec.ID, state, rec.Actor)
}

// ---------------- helpers ----------------

func firstNonEmpty(vals ...string) string {
	for _, v := range vals {
		if strings.TrimSpace(v) != "" {
			return v
		}
	}
	return ""
}

func strField(m map[string]any, key string) string {
	if m == nil {
		return ""
	}
	if v, ok := m[key].(string); ok {
		return v
	}
	return ""
}

func firstStringField(m map[string]any, keys ...string) string {
	if m == nil {
		return ""
	}
	for _, k := range keys {
		if v, ok := m[k].(string); ok && v != "" {
			return v
		}
	}
	return ""
}

func extractACPText(v any) string {
	switch t := v.(type) {
	case string:
		return t
	case []any:
		var b strings.Builder
		for _, item := range t {
			b.WriteString(extractACPText(item))
		}
		return b.String()
	case map[string]any:
		if txt, ok := t["text"].(string); ok {
			return txt
		}
		if txt, ok := t["delta"].(string); ok {
			return txt
		}
		if inner, ok := t["content"]; ok {
			return extractACPText(inner)
		}
	}
	return ""
}

func mustJSON(v any) json.RawMessage {
	b, err := json.Marshal(v)
	if err != nil {
		return json.RawMessage(`{}`)
	}
	return b
}

// ErrInvalidParams signals invalid RPC params.
var ErrInvalidParams = errors.New("invalid params")

// ErrConflict signals a state conflict.
var ErrConflict = errors.New("conflict")
