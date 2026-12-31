//go:build darwin

package cli

import (
	"os"
	"syscall"
	"unsafe"
)

func isTerminalFD(fd uintptr) bool {
	var termios syscall.Termios
	_, _, errno := syscall.Syscall(syscall.SYS_IOCTL, fd, syscall.TIOCGETA, uintptr(unsafe.Pointer(&termios)))
	return errno == 0
}

func isInteractiveTTY() bool {
	if v, ok := os.LookupEnv("ONEAGENT_TEST_TTY"); ok {
		return v == "1"
	}
	return isTerminalFD(os.Stdin.Fd())
}
