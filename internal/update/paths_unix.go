//go:build !windows

package update

import (
	"encoding/hex"
	"errors"
	"os"
	"syscall"
)

func checkDirSecurity(path string) error {
	fi, err := os.Lstat(path)
	if err != nil {
		return err
	}
	if !fi.IsDir() || fi.Mode()&os.ModeSymlink != 0 {
		return errors.New("cache directory is not a real directory")
	}
	st, ok := fi.Sys().(*syscall.Stat_t)
	if !ok {
		return errors.New("unable to inspect cache directory ownership")
	}
	if int(st.Uid) != os.Geteuid() {
		return errors.New("cache directory is not owned by the current user")
	}
	if fi.Mode().Perm()&0o077 != 0 {
		return errors.New("cache directory permissions are too broad")
	}
	return nil
}

func secureOpenRead(path string) (*os.File, error) {
	fd, err := syscall.Open(path, syscall.O_RDONLY|syscall.O_NOFOLLOW|syscall.O_CLOEXEC, 0)
	if err != nil {
		return nil, err
	}
	f := os.NewFile(uintptr(fd), path)
	if f == nil {
		_ = syscall.Close(fd)
		return nil, errors.New("unable to wrap file descriptor")
	}
	return f, nil
}

func fsyncDir(path string) error {
	fd, err := syscall.Open(path, syscall.O_RDONLY|syscall.O_DIRECTORY|syscall.O_CLOEXEC, 0)
	if err != nil {
		return err
	}
	defer syscall.Close(fd)
	return syscall.Fsync(fd)
}

func freeDiskBytes(path string) (uint64, error) {
	var st syscall.Statfs_t
	if err := syscall.Statfs(path, &st); err != nil {
		return 0, err
	}
	return uint64(st.Bavail) * uint64(st.Bsize), nil
}

func hexDecode(s string) ([]byte, error) {
	if len(s) != 64 {
		return nil, errors.New("invalid hex digest")
	}
	return hex.DecodeString(s)
}
