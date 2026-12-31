package storage

import (
	"context"
	"database/sql"
	"fmt"
	"log/slog"
	"os"
	"path/filepath"
	"sync"
	"time"

	_ "modernc.org/sqlite"

	"oneagent/internal/diag"
)

// Store manages the hybrid persistence layer: small WAL SQLite control.db + per-Thread NDJSON logs.
type Store struct {
	dataDir string
	dbPath  string
	writer  *sql.DB
	reader  *sql.DB
	writeMu sync.Mutex
	events  *EventLogStore
}

// Open initializes control.db with v3.0 WAL PRAGMAs and prepares the events/ directory.
func Open(ctx context.Context, dataDir string) (*Store, error) {
	if err := os.MkdirAll(dataDir, 0o700); err != nil {
		return nil, fmt.Errorf("mkdir data dir: %w", err)
	}
	eventsDir := filepath.Join(dataDir, "events")
	if err := os.MkdirAll(eventsDir, 0o700); err != nil {
		return nil, fmt.Errorf("mkdir events dir: %w", err)
	}
	dbPath := filepath.Join(dataDir, "control.db")

	writer, err := openPool(ctx, dbPath, 1)
	if err != nil {
		return nil, fmt.Errorf("open writer pool: %w", err)
	}
	if err := migrate(ctx, writer, dbPath); err != nil {
		_ = writer.Close()
		return nil, err
	}
	reader, err := openPool(ctx, dbPath, 2)
	if err != nil {
		_ = writer.Close()
		return nil, fmt.Errorf("open reader pool: %w", err)
	}

	return &Store{
		dataDir: dataDir,
		dbPath:  dbPath,
		writer:  writer,
		reader:  reader,
		events:  NewEventLogStore(eventsDir),
	}, nil
}

func openPool(ctx context.Context, dbPath string, maxOpen int) (*sql.DB, error) {
	dsn := fmt.Sprintf("file:%s?_pragma=busy_timeout(5000)&_pragma=foreign_keys(ON)&_pragma=journal_mode(WAL)&_pragma=synchronous(NORMAL)&_pragma=cache_size(-1000)&_pragma=wal_autocheckpoint(1000)", filepath.ToSlash(dbPath))
	db, err := sql.Open("sqlite", dsn)
	if err != nil {
		return nil, err
	}
	db.SetMaxOpenConns(maxOpen)
	db.SetMaxIdleConns(maxOpen)
	if err := db.PingContext(ctx); err != nil {
		_ = db.Close()
		return nil, err
	}
	return db, nil
}

// Close closes both writer and reader SQLite pools.
func (s *Store) Close() error {
	var err1, err2 error
	if s.reader != nil {
		err1 = s.reader.Close()
	}
	if s.writer != nil {
		err2 = s.writer.Close()
	}
	if err1 != nil {
		return err1
	}
	return err2
}

// Writer returns the single-writer database handle (serialize calls with WithWriteTx).
func (s *Store) Writer() *sql.DB { return s.writer }

// Reader returns the read-only connection pool.
func (s *Store) Reader() *sql.DB { return s.reader }

// Events returns the per-Thread append-only NDJSON event log store.
func (s *Store) Events() *EventLogStore { return s.events }

// DBPath returns the path to control.db.
func (s *Store) DBPath() string { return s.dbPath }

// WithWriteTx runs fn inside an explicit BEGIN IMMEDIATE transaction on the single writer connection.
func (s *Store) WithWriteTx(ctx context.Context, fn func(conn *sql.Conn) error) error {
	var totalStart time.Time
	debugOn := diag.Enabled()
	if debugOn {
		totalStart = time.Now()
	}
	s.writeMu.Lock()
	var lockWait time.Duration
	if debugOn {
		lockWait = time.Since(totalStart)
	}
	defer s.writeMu.Unlock()

	conn, err := s.writer.Conn(ctx)
	if err != nil {
		if debugOn {
			s.emitWriteTxDiag(ctx, totalStart, lockWait, 0, err)
		}
		return err
	}
	defer conn.Close()

	if _, err := conn.ExecContext(ctx, `BEGIN IMMEDIATE;`); err != nil {
		if debugOn {
			s.emitWriteTxDiag(ctx, totalStart, lockWait, 0, err)
		}
		return fmt.Errorf("begin immediate: %w", err)
	}
	if err := fn(conn); err != nil {
		_, _ = conn.ExecContext(context.Background(), `ROLLBACK;`)
		if debugOn {
			s.emitWriteTxDiag(ctx, totalStart, lockWait, 0, err)
		}
		return err
	}
	var commitStart time.Time
	if debugOn {
		commitStart = time.Now()
	}
	if _, err := conn.ExecContext(ctx, `COMMIT;`); err != nil {
		if debugOn {
			s.emitWriteTxDiag(ctx, totalStart, lockWait, time.Since(commitStart), err)
		}
		return fmt.Errorf("commit: %w", err)
	}
	if debugOn {
		s.emitWriteTxDiag(ctx, totalStart, lockWait, time.Since(commitStart), nil)
	}
	return nil
}

func (s *Store) emitWriteTxDiag(ctx context.Context, totalStart time.Time, lockWait, commitDur time.Duration, err error) {
	durMs := diag.RoundMS(time.Since(totalStart))
	attrs := []slog.Attr{
		slog.Float64("dur_ms", durMs),
		slog.Float64("lock_wait_ms", diag.RoundMS(lockWait)),
		slog.Float64("commit_ms", diag.RoundMS(commitDur)),
	}
	if durMs > 20.0 {
		attrs = append(attrs, slog.Bool("slow", true))
	}
	if err != nil {
		attrs = append(attrs, slog.String("err_code", "ERR_SQLITE_TX"))
	}
	diag.RecordEvent(ctx, "storage", "sqlite.write_tx", attrs...)
}

// GetSetting reads a JSON-encoded value from the settings table.
func (s *Store) GetSetting(ctx context.Context, key string) (string, bool, error) {
	var val string
	err := s.reader.QueryRowContext(ctx, `SELECT value_json FROM settings WHERE key = ?;`, key).Scan(&val)
	if err == sql.ErrNoRows {
		return "", false, nil
	}
	if err != nil {
		return "", false, err
	}
	return val, true, nil
}

// SetSetting upserts a JSON-encoded value in the settings table under the single writer lock.
func (s *Store) SetSetting(ctx context.Context, key, valueJSON string) error {
	nowMs := time.Now().UTC().UnixMilli()
	return s.WithWriteTx(ctx, func(conn *sql.Conn) error {
		_, err := conn.ExecContext(ctx, `
			INSERT INTO settings (key, value_json, updated_at_ms)
			VALUES (?, ?, ?)
			ON CONFLICT(key) DO UPDATE SET value_json = excluded.value_json, updated_at_ms = excluded.updated_at_ms;
		`, key, valueJSON, nowMs)
		return err
	})
}
