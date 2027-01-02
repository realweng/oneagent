//go:build darwin

package platform

import (
	"fmt"
	"os"
	"strings"
	"syscall"
	"unsafe"
)

// auditinfoAddr mirrors Darwin's struct auditinfo_addr (48 bytes on 64-bit).
type auditinfoAddr struct {
	Auid   uint32
	Mask   auMask
	Termid auTidAddr
	Asid   int32
	Flags  uint64
}

type auMask struct {
	Success uint32
	Failure uint32
}

type auTidAddr struct {
	Port int32
	Type uint32
	Addr [4]uint32
}

// platformSessionScopeKey prefers the kernel audit session ID (stable for all
// processes in the same macOS security/login session), then SECURITYSESSIONID.
func platformSessionScopeKey() string {
	var info auditinfoAddr
	r1, _, errno := syscall.Syscall(
		syscall.SYS_GETAUDIT_ADDR,
		uintptr(unsafe.Pointer(&info)),
		unsafe.Sizeof(info),
		0,
	)
	if errno == 0 && r1 == 0 && info.Asid > 0 {
		return fmt.Sprintf("asid-%d", info.Asid)
	}
	if raw := strings.TrimSpace(os.Getenv("SECURITYSESSIONID")); raw != "" {
		return "sec-" + raw
	}
	return ""
}
