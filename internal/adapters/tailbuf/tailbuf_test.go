package tailbuf

import (
	"bytes"
	"strings"
	"sync"
	"testing"
)

func TestBufferDefaultAndEmpty(t *testing.T) {
	for _, max := range []int{0, -16} {
		b := New(max)
		if b.max != 8*1024 {
			t.Fatalf("New(%d).max = %d, want %d", max, b.max, 8*1024)
		}
		if b.Len() != 0 || len(b.Bytes()) != 0 || b.String() != "" || b.Summary(32) != "" {
			t.Fatalf("expected empty buffer for New(%d)", max)
		}
	}
}

func TestBufferWriteAndCopyIsolation(t *testing.T) {
	b := New(16)
	n, err := b.Write([]byte("hello "))
	if err != nil || n != 6 {
		t.Fatalf("Write 1 = (%d, %v), want (6, nil)", n, err)
	}
	n, err = b.Write([]byte("world"))
	if err != nil || n != 5 {
		t.Fatalf("Write 2 = (%d, %v), want (5, nil)", n, err)
	}
	if b.Len() != 11 || b.String() != "hello world" {
		t.Fatalf("unexpected buffer state: len=%d str=%q", b.Len(), b.String())
	}
	cp := b.Bytes()
	cp[0] = 'X'
	if b.String() != "hello world" {
		t.Fatalf("Bytes() did not return an isolated copy: %q", b.String())
	}
}

func TestBufferRingTruncation(t *testing.T) {
	b := New(8)
	if _, err := b.Write([]byte("12345")); err != nil {
		t.Fatal(err)
	}
	// Partial overflow (5 + 6 = 11 > 8).
	if _, err := b.Write([]byte("6789ab")); err != nil {
		t.Fatal(err)
	}
	if got := b.String(); got != "456789ab" || b.Len() != 8 {
		t.Fatalf("after partial overflow: got %q (len=%d), want %q", got, b.Len(), "456789ab")
	}

	// Single write exactly equal to max.
	if n, err := b.Write([]byte("ABCDEFGH")); err != nil || n != 8 {
		t.Fatalf("exact write = (%d, %v)", n, err)
	}
	if got := b.String(); got != "ABCDEFGH" {
		t.Fatalf("after exact write: got %q, want %q", got, "ABCDEFGH")
	}

	// Single write larger than max retains only the trailing max bytes.
	big := bytes.Repeat([]byte("z"), 100)
	copy(big[len(big)-8:], "TAILBYTE")
	if n, err := b.Write(big); err != nil || n != len(big) {
		t.Fatalf("big write = (%d, %v)", n, err)
	}
	if got := b.String(); got != "TAILBYTE" || b.Len() != 8 {
		t.Fatalf("after big write: got %q (len=%d), want %q", got, b.Len(), "TAILBYTE")
	}
}

func TestBufferSummaryNormalizationAndTruncation(t *testing.T) {
	b := New(128)
	if _, err := b.Write([]byte("   \n\t  \r\n ")); err != nil {
		t.Fatal(err)
	}
	if got := b.Summary(10); got != "" {
		t.Fatalf("whitespace-only Summary = %q, want empty", got)
	}

	if _, err := b.Write([]byte("  err:\tfirst\nline   second\r\nline  ")); err != nil {
		t.Fatal(err)
	}
	if got := b.Summary(0); got != "err: first line second line" {
		t.Fatalf("Summary(0) = %q", got)
	}
	if got := b.Summary(100); got != "err: first line second line" {
		t.Fatalf("Summary(100) = %q", got)
	}
	if got := b.Summary(11); got != "…second line" {
		t.Fatalf("Summary(11) = %q, want %q", got, "…second line")
	}

	// Multibyte UTF-8 rune boundary safety.
	ub := New(128)
	if _, err := ub.Write([]byte("前缀内容\n失败原因：权限不足")); err != nil {
		t.Fatal(err)
	}
	got := ub.Summary(4)
	if got != "…权限不足" {
		t.Fatalf("UTF-8 Summary(4) = %q, want %q", got, "…权限不足")
	}
}

func TestBufferConcurrentReadWrite(t *testing.T) {
	b := New(64)
	var wg sync.WaitGroup
	for g := 0; g < 6; g++ {
		wg.Add(1)
		go func(id int) {
			defer wg.Done()
			chunk := []byte(strings.Repeat(string(rune('a'+id)), 15) + "\n")
			for i := 0; i < 200; i++ {
				if _, err := b.Write(chunk); err != nil {
					t.Errorf("Write: %v", err)
				}
			}
		}(g)
	}
	for g := 0; g < 4; g++ {
		wg.Add(1)
		go func() {
			defer wg.Done()
			for i := 0; i < 200; i++ {
				if n := b.Len(); n > 64 {
					t.Errorf("Len exceeded max: %d", n)
				}
				if raw := b.Bytes(); len(raw) > 64 {
					t.Errorf("Bytes exceeded max: %d", len(raw))
				}
				_ = b.String()
				_ = b.Summary(20)
			}
		}()
	}
	wg.Wait()
	if b.Len() != 64 {
		t.Fatalf("expected full buffer after concurrent writes, got %d", b.Len())
	}
}
