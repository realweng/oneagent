//go:build windows

package update

import (
	"encoding/hex"
	"errors"
	"os"
	"syscall"
	"unsafe"
)

const (
	fileFlagOpenReparsePoint  = 0x00200000
	fileAttributeReparsePoint = 0x0400
	invalidFileAttributes     = 0xffffffff
)

var (
	kernel32                       = syscall.NewLazyDLL("kernel32.dll")
	procCreateFileW                = kernel32.NewProc("CreateFileW")
	procGetFileAttributesW         = kernel32.NewProc("GetFileAttributesW")
	procGetFileInformationByHandle = kernel32.NewProc("GetFileInformationByHandle")
)

func isReparsePoint(path string) bool {
	p, err := syscall.UTF16PtrFromString(path)
	if err != nil {
		return true
	}
	r, _, _ := procGetFileAttributesW.Call(uintptr(unsafe.Pointer(p)))
	if uint32(r) == invalidFileAttributes {
		return false
	}
	return uint32(r)&fileAttributeReparsePoint != 0
}

func checkDirSecurity(path string) error {
	fi, err := os.Lstat(path)
	if err != nil {
		return err
	}
	if !fi.IsDir() || fi.Mode()&os.ModeSymlink != 0 {
		return errors.New("cache directory is not a real directory")
	}
	if isReparsePoint(path) {
		return errors.New("cache directory is a reparse point")
	}
	return nil
}

func isReparsePointHandle(handle uintptr) bool {
	var info syscall.ByHandleFileInformation
	r, _, _ := procGetFileInformationByHandle.Call(handle, uintptr(unsafe.Pointer(&info)))
	if r == 0 {
		return true
	}
	return info.FileAttributes&fileAttributeReparsePoint != 0
}

func secureOpenRead(path string) (*os.File, error) {
	if isReparsePoint(path) {
		return nil, errors.New("reparse point rejected")
	}
	p, err := syscall.UTF16PtrFromString(path)
	if err != nil {
		return nil, err
	}
	// OPEN_REPARSE_POINT opens the link itself; verify the opened handle's
	// attributes (not a second path lookup) and reject any reparse point.
	r, _, callErr := procCreateFileW.Call(
		uintptr(unsafe.Pointer(p)),
		uintptr(syscall.GENERIC_READ),
		uintptr(syscall.FILE_SHARE_READ),
		0,
		uintptr(syscall.OPEN_EXISTING),
		fileFlagOpenReparsePoint,
		0,
	)
	if r == uintptr(syscall.InvalidHandle) {
		if callErr != nil && callErr != syscall.Errno(0) {
			return nil, callErr
		}
		return nil, errors.New("unable to open file")
	}
	if isReparsePointHandle(r) {
		_ = syscall.CloseHandle(syscall.Handle(r))
		return nil, errors.New("reparse point rejected")
	}
	f := os.NewFile(r, path)
	if f == nil {
		_ = syscall.CloseHandle(syscall.Handle(r))
		return nil, errors.New("unable to wrap file handle")
	}
	return f, nil
}

func fsyncDir(string) error { return nil }

func freeDiskBytes(string) (uint64, error) { return 0, nil }

func hexDecode(s string) ([]byte, error) {
	if len(s) != 64 {
		return nil, errors.New("invalid hex digest")
	}
	return hex.DecodeString(s)
}
