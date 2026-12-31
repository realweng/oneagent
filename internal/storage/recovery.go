package storage

import (
	"context"
	"database/sql"
	"time"
)

// RecoverySummary reports how many interrupted rows were converged on daemon startup.
type RecoverySummary struct {
	InterruptedTurns  int64
	CancelledApproval int64
}

// RecoverAfterRestart converges orphaned running/approval_pending turns and pending approvals.
func (s *Store) RecoverAfterRestart(ctx context.Context) (RecoverySummary, error) {
	now := time.Now().UnixMilli()
	var sum RecoverySummary
	err := s.WithWriteTx(ctx, func(conn *sql.Conn) error {
		res1, err := conn.ExecContext(ctx, `
			UPDATE turns
			SET state = 'interrupted_daemon_restart', ended_at_ms = ?
			WHERE state IN ('running', 'approval_pending');
		`, now)
		if err != nil {
			return err
		}
		sum.InterruptedTurns, _ = res1.RowsAffected()

		res2, err := conn.ExecContext(ctx, `
			UPDATE approval_requests
			SET state = 'cancelled_daemon_restart', resolved_by = 'daemon_recovery', resolved_at_ms = ?
			WHERE state = 'pending';
		`, now)
		if err != nil {
			return err
		}
		sum.CancelledApproval, _ = res2.RowsAffected()
		return nil
	})
	return sum, err
}
