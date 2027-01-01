package platform

import (
	"errors"
	"os"
	"strconv"
	"strings"
)

// ErrAlreadyLocked is returned when another process (or instance) already holds the OS lock.
var ErrAlreadyLocked = errors.New("another instance already holds the lock")

// ReadLockPID reads the PID stored in a lock file (0 when unavailable/invalid).
func ReadLockPID(lockPath string) int {
	b, err := os.ReadFile(lockPath)
	if err != nil {
		return 0
	}
	pid, err := strconv.Atoi(strings.TrimSpace(string(b)))
	if err != nil || pid <= 0 {
		return 0
	}
	return pid
}
