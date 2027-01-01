// Package tailbuf provides a small concurrency-safe ring buffer that retains the
// trailing N bytes of a subprocess stderr stream for diagnostics.
package tailbuf

import (
	"strings"
	"sync"
)

// Buffer retains at most max trailing bytes written to it.
type Buffer struct {
	mu  sync.Mutex
	buf []byte
	max int
}

// New returns a Buffer keeping the last max bytes.
func New(max int) *Buffer {
	if max <= 0 {
		max = 8 * 1024
	}
	return &Buffer{max: max, buf: make([]byte, 0, min(max, 1024))}
}

func min(a, b int) int {
	if a < b {
		return a
	}
	return b
}

// Write implements io.Writer and always reports all bytes consumed.
func (b *Buffer) Write(p []byte) (int, error) {
	b.mu.Lock()
	defer b.mu.Unlock()
	if len(p) >= b.max {
		b.buf = append(b.buf[:0], p[len(p)-b.max:]...)
		return len(p), nil
	}
	overflow := len(b.buf) + len(p) - b.max
	if overflow > 0 {
		copy(b.buf, b.buf[overflow:])
		b.buf = b.buf[:len(b.buf)-overflow]
	}
	b.buf = append(b.buf, p...)
	return len(p), nil
}

// Bytes returns a copy of the retained bytes.
func (b *Buffer) Bytes() []byte {
	b.mu.Lock()
	defer b.mu.Unlock()
	out := make([]byte, len(b.buf))
	copy(out, b.buf)
	return out
}

// Len returns the number of retained bytes.
func (b *Buffer) Len() int {
	b.mu.Lock()
	defer b.mu.Unlock()
	return len(b.buf)
}

// String returns the retained bytes as a string.
func (b *Buffer) String() string {
	return string(b.Bytes())
}

// Summary returns a compact single-line tail summary capped at maxChars runes.
func (b *Buffer) Summary(maxChars int) string {
	s := strings.TrimSpace(b.String())
	if s == "" {
		return ""
	}
	// Collapse internal whitespace/newlines so the message stays readable in UI banners.
	s = strings.Join(strings.Fields(s), " ")
	runes := []rune(s)
	if maxChars > 0 && len(runes) > maxChars {
		s = "…" + string(runes[len(runes)-maxChars:])
	}
	return s
}
