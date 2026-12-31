package orchestrator

import (
	"context"
	"fmt"
	"log/slog"
	"strconv"
	"strings"
	"time"

	"oneagent/internal/diag"
)

// DiffLine is one line inside a unified diff hunk.
type DiffLine struct {
	Kind    string `json:"kind"` // context | add | del
	OldLine int    `json:"old_line,omitempty"`
	NewLine int    `json:"new_line,omitempty"`
	Content string `json:"content"`
}

// DiffHunk is one @@ hunk of a unified diff.
type DiffHunk struct {
	Header   string     `json:"header"`
	OldStart int        `json:"old_start"`
	OldCount int        `json:"old_count"`
	NewStart int        `json:"new_start"`
	NewCount int        `json:"new_count"`
	Lines    []DiffLine `json:"lines"`
}

// DiffFile describes changed lines for a single file path.
type DiffFile struct {
	Path    string     `json:"path"`
	OldPath string     `json:"old_path,omitempty"`
	Added   int        `json:"added"`
	Removed int        `json:"removed"`
	Hunks   []DiffHunk `json:"hunks"`
}

// GitDiffResult is the structured response of the `git.diff` RPC.
type GitDiffResult struct {
	ThreadID string     `json:"thread_id"`
	Root     string     `json:"root"`
	Patch    string     `json:"patch"`
	Files    []DiffFile `json:"files"`
	Added    int        `json:"added"`
	Removed  int        `json:"removed"`
}

// ParseUnifiedDiff parses `git diff` unified output into structured files/hunks/lines.
func ParseUnifiedDiff(patch string) []DiffFile {
	files := []DiffFile{}
	var cur *DiffFile
	var curHunk *DiffHunk
	oldLine, newLine := 0, 0

	flushHunk := func() {
		if cur != nil && curHunk != nil {
			if curHunk.Lines == nil {
				curHunk.Lines = []DiffLine{}
			}
			cur.Hunks = append(cur.Hunks, *curHunk)
			curHunk = nil
		}
	}
	flushFile := func() {
		flushHunk()
		if cur != nil {
			if cur.Hunks == nil {
				cur.Hunks = []DiffHunk{}
			}
			files = append(files, *cur)
			cur = nil
		}
	}

	lines := strings.Split(patch, "\n")
	// git diff output is newline-terminated; drop the empty tail element so it never becomes a phantom line.
	if len(lines) > 0 && lines[len(lines)-1] == "" {
		lines = lines[:len(lines)-1]
	}
	for _, raw := range lines {
		line := strings.TrimSuffix(raw, "\r")
		if strings.HasPrefix(line, "diff --git ") {
			flushFile()
			cur = &DiffFile{Hunks: []DiffHunk{}}
			parts := strings.Fields(line)
			if len(parts) >= 4 {
				cur.Path = trimDiffPrefix(parts[3])
				cur.OldPath = trimDiffPrefix(parts[2])
			}
			continue
		}
		if cur == nil {
			continue
		}
		// Inside a hunk, lines starting with "--- "/"+++ " are deletions/additions whose content
		// begins with "-- "/"++ " (e.g. SQL comments); only treat them as file headers outside hunks.
		if curHunk != nil {
			if strings.HasPrefix(line, "@@ ") {
				flushHunk()
				h := &DiffHunk{Header: line, Lines: []DiffLine{}}
				if os, oc, ns, nc, ok := parseHunkHeader(line); ok {
					h.OldStart, h.OldCount, h.NewStart, h.NewCount = os, oc, ns, nc
					oldLine, newLine = os, ns
				}
				curHunk = h
				continue
			}
			if strings.HasPrefix(line, `\`) {
				continue // "\ No newline at end of file"
			}
			if line == "" {
				// Bare empty lines are not valid unified-diff content (git prefixes context with a space); ignore.
				continue
			}
			switch line[0] {
			case '+':
				curHunk.Lines = append(curHunk.Lines, DiffLine{Kind: "add", NewLine: newLine, Content: line[1:]})
				newLine++
				cur.Added++
			case '-':
				curHunk.Lines = append(curHunk.Lines, DiffLine{Kind: "del", OldLine: oldLine, Content: line[1:]})
				oldLine++
				cur.Removed++
			case ' ':
				curHunk.Lines = append(curHunk.Lines, DiffLine{Kind: "context", OldLine: oldLine, NewLine: newLine, Content: line[1:]})
				oldLine++
				newLine++
			}
			continue
		}
		switch {
		case strings.HasPrefix(line, "--- "):
			p := trimDiffPrefix(strings.TrimPrefix(line, "--- "))
			if p != "/dev/null" && p != "" {
				cur.OldPath = p
			} else {
				cur.OldPath = ""
			}
		case strings.HasPrefix(line, "+++ "):
			p := trimDiffPrefix(strings.TrimPrefix(line, "+++ "))
			if p != "/dev/null" && p != "" {
				cur.Path = p
			}
		case strings.HasPrefix(line, "@@ "):
			flushHunk()
			h := &DiffHunk{Header: line, Lines: []DiffLine{}}
			if os, oc, ns, nc, ok := parseHunkHeader(line); ok {
				h.OldStart, h.OldCount, h.NewStart, h.NewCount = os, oc, ns, nc
				oldLine, newLine = os, ns
			}
			curHunk = h
		}
	}
	flushFile()
	return files
}

func trimDiffPrefix(p string) string {
	p = strings.TrimSpace(p)
	p = strings.Trim(p, `"`)
	if strings.HasPrefix(p, "a/") || strings.HasPrefix(p, "b/") {
		return p[2:]
	}
	return p
}

func parseHunkHeader(h string) (oldStart, oldCount, newStart, newCount int, ok bool) {
	// @@ -194,6 +194,10 @@ optional context
	fields := strings.Fields(h)
	if len(fields) < 3 {
		return 0, 0, 0, 0, false
	}
	parseRange := func(s string) (int, int, bool) {
		if len(s) == 0 {
			return 0, 0, false
		}
		if idx := strings.IndexByte(s, ','); idx >= 0 {
			start, err1 := strconv.Atoi(s[:idx])
			count, err2 := strconv.Atoi(s[idx+1:])
			return start, count, err1 == nil && err2 == nil
		}
		start, err := strconv.Atoi(s)
		return start, 1, err == nil
	}
	oldStart, oldCount, ok1 := parseRange(strings.TrimPrefix(fields[1], "-"))
	newStart, newCount, ok2 := parseRange(strings.TrimPrefix(fields[2], "+"))
	return oldStart, oldCount, newStart, newCount, ok1 && ok2
}

// GetGitDiff computes the uncommitted diff for a thread's worktree (or workspace root).
func (m *SessionManager) GetGitDiff(ctx context.Context, threadID string) (GitDiffResult, error) {
	end := diag.StartSpan(ctx, "orchestrator", "git.diff")
	thread, err := m.GetThread(ctx, threadID)
	if err != nil {
		end(slog.String("err_code", "ERR_NOT_FOUND"))
		return GitDiffResult{}, err
	}
	root := thread.WorkspacePath
	if thread.WorktreePath != "" {
		root = thread.WorktreePath
	}
	res := GitDiffResult{ThreadID: threadID, Root: root, Files: []DiffFile{}}
	if root == "" {
		end()
		return res, nil
	}
	start := time.Now()
	out, gitErr := runGit(ctx, "-C", root, "diff", "--no-color", "--no-ext-diff", "HEAD", "--")
	if gitErr != nil && !strings.Contains(out, "diff --git") {
		// Unborn HEAD or non-git workspace: retry against the working tree and index.
		if out2, err2 := runGit(ctx, "-C", root, "diff", "--no-color", "--no-ext-diff", "--"); err2 == nil {
			out = out2
			gitErr = nil
		}
	}
	if gitErr != nil && !strings.Contains(out, "diff --git") {
		// Non-git directory: return an empty diff rather than failing the UI inspector.
		end(slog.Float64("git_ms", diag.RoundMS(time.Since(start))), slog.Int("bytes_in", len(out)))
		return res, nil
	}
	res.Patch = out
	res.Files = ParseUnifiedDiff(out)
	for _, f := range res.Files {
		res.Added += f.Added
		res.Removed += f.Removed
	}
	end(
		slog.Float64("git_ms", diag.RoundMS(time.Since(start))),
		slog.Int("bytes_in", len(out)),
		slog.Int("files", len(res.Files)),
	)
	return res, nil
}

// GitDiffStatusString returns a compact summary for diagnostics/logging.
func GitDiffStatusString(r GitDiffResult) string {
	return fmt.Sprintf("files=%d +%d -%d", len(r.Files), r.Added, r.Removed)
}
