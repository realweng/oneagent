package orchestrator

import (
	"context"
	"database/sql"
	"errors"
	"fmt"
	"strings"
	"time"

	"oneagent/internal/id"
)

const (
	maxDiffCommentBytes   = 16 * 1024
	maxDiffFilePathBytes  = 1024
	maxDiffAuthorBytes    = 128
	maxDiffCommentLineNum = 10_000_000
)

// DiffComment is a persisted inline review comment anchored to a diff file/line.
type DiffComment struct {
	ID          string `json:"id"`
	ThreadID    string `json:"thread_id"`
	FilePath    string `json:"file_path"`
	LineNumber  int    `json:"line_number"`
	Author      string `json:"author"`
	Body        string `json:"body"`
	State       string `json:"state"`
	CreatedAtMs int64  `json:"created_at_ms"`
}

// AddDiffComment persists an inline review comment for a thread's diff.
func (m *SessionManager) AddDiffComment(ctx context.Context, threadID, filePath string, lineNumber int, author, body string) (DiffComment, error) {
	threadID = strings.TrimSpace(threadID)
	filePath = strings.TrimSpace(filePath)
	body = strings.TrimSpace(body)
	author = strings.TrimSpace(author)
	if threadID == "" || filePath == "" || body == "" {
		return DiffComment{}, fmt.Errorf("%w: thread_id, file_path and body are required", ErrInvalidParams)
	}
	if lineNumber < 1 || lineNumber > maxDiffCommentLineNum {
		return DiffComment{}, fmt.Errorf("%w: line_number must be between 1 and %d", ErrInvalidParams, maxDiffCommentLineNum)
	}
	if len(body) > maxDiffCommentBytes {
		return DiffComment{}, fmt.Errorf("%w: comment body exceeds %d bytes", ErrInvalidParams, maxDiffCommentBytes)
	}
	if len(filePath) > maxDiffFilePathBytes || strings.ContainsAny(filePath, "\x00\r\n") {
		return DiffComment{}, fmt.Errorf("%w: invalid file_path", ErrInvalidParams)
	}
	if author != "" && (len(author) > maxDiffAuthorBytes || strings.ContainsAny(author, "\x00\r\n")) {
		return DiffComment{}, fmt.Errorf("%w: invalid author", ErrInvalidParams)
	}
	if author == "" {
		author = "user"
	}
	if _, err := m.GetThread(ctx, threadID); err != nil {
		return DiffComment{}, err
	}
	c := DiffComment{
		ID:          id.New(id.PrefixComment),
		ThreadID:    threadID,
		FilePath:    filePath,
		LineNumber:  lineNumber,
		Author:      author,
		Body:        body,
		State:       "open",
		CreatedAtMs: time.Now().UnixMilli(),
	}
	if err := m.store.WithWriteTx(ctx, func(conn *sql.Conn) error {
		_, err := conn.ExecContext(ctx, `
			INSERT INTO diff_comments (id, thread_id, file_path, line_number, author, body, state, created_at_ms)
			VALUES (?, ?, ?, ?, ?, ?, ?, ?);`,
			c.ID, c.ThreadID, c.FilePath, c.LineNumber, c.Author, c.Body, c.State, c.CreatedAtMs)
		return err
	}); err != nil {
		return DiffComment{}, err
	}
	return c, nil
}

// ListDiffComments returns all persisted comments for a thread ordered by file, line, creation time.
func (m *SessionManager) ListDiffComments(ctx context.Context, threadID string) ([]DiffComment, error) {
	if _, err := m.GetThread(ctx, threadID); err != nil {
		return nil, err
	}
	rows, err := m.store.Reader().QueryContext(ctx, `
		SELECT id, thread_id, file_path, line_number, author, body, state, created_at_ms
		FROM diff_comments
		WHERE thread_id = ?
		ORDER BY file_path ASC, line_number ASC, created_at_ms ASC, id ASC;`, threadID)
	if err != nil {
		return nil, err
	}
	defer rows.Close()
	out := []DiffComment{}
	for rows.Next() {
		var c DiffComment
		if err := rows.Scan(&c.ID, &c.ThreadID, &c.FilePath, &c.LineNumber, &c.Author, &c.Body, &c.State, &c.CreatedAtMs); err != nil {
			return nil, err
		}
		out = append(out, c)
	}
	return out, rows.Err()
}

// DeleteDiffComment removes one persisted comment.
func (m *SessionManager) DeleteDiffComment(ctx context.Context, commentID string) error {
	commentID = strings.TrimSpace(commentID)
	if commentID == "" {
		return fmt.Errorf("%w: comment_id is required", ErrInvalidParams)
	}
	var affected int64
	err := m.store.WithWriteTx(ctx, func(conn *sql.Conn) error {
		res, err := conn.ExecContext(ctx, `DELETE FROM diff_comments WHERE id = ?;`, commentID)
		if err != nil {
			return err
		}
		affected, _ = res.RowsAffected()
		return nil
	})
	if err != nil {
		return err
	}
	if affected == 0 {
		return fmt.Errorf("%w: %q", ErrDiffCommentNotFound, commentID)
	}
	return nil
}

// AssembleFixPrompt builds the next-turn Agent fix prompt from a thread's open inline comments.
func (m *SessionManager) AssembleFixPrompt(ctx context.Context, threadID, locale string) (string, int, error) {
	comments, err := m.ListDiffComments(ctx, threadID)
	if err != nil {
		return "", 0, err
	}
	open := make([]DiffComment, 0, len(comments))
	for _, c := range comments {
		if c.State == "open" || c.State == "sent" {
			open = append(open, c)
		}
	}
	if len(open) == 0 {
		return "", 0, nil
	}
	var b strings.Builder
	if strings.HasPrefix(strings.ToLower(locale), "zh") {
		b.WriteString("请根据以下行内评审意见修改当前改动，并运行相关测试验证；完成后逐条说明处理结果：\n")
	} else {
		b.WriteString("Please address the following inline review comments in the current changes and verify with relevant tests; summarize how each item was handled when done:\n")
	}
	for i, c := range open {
		fmt.Fprintf(&b, "%d. `%s:%d` — %s\n", i+1, c.FilePath, c.LineNumber, strings.ReplaceAll(c.Body, "\n", "\n   "))
	}
	prompt := strings.TrimRight(b.String(), "\n")
	// Mark assembled open comments as sent in one transaction so state reflects consumption.
	if err := m.store.WithWriteTx(ctx, func(conn *sql.Conn) error {
		for _, c := range open {
			if c.State != "open" {
				continue
			}
			if _, err := conn.ExecContext(ctx, `UPDATE diff_comments SET state = 'sent' WHERE id = ? AND state = 'open';`, c.ID); err != nil {
				return err
			}
		}
		return nil
	}); err != nil {
		return "", 0, err
	}
	return prompt, len(open), nil
}

// ErrDiffCommentNotFound is returned when deleting a non-existent comment.
var ErrDiffCommentNotFound = errors.New("diff comment not found")
