//go:build !windows

package update

import (
	"errors"
	"os/exec"
	"path/filepath"
	"syscall"
)

func defaultOpenArtifact(opener, path string) error {
	if !filepath.IsAbs(opener) {
		return errors.New("opener must be an absolute path")
	}
	cmd := exec.Command(opener, path)
	cmd.Stdin = nil
	cmd.Stdout = nil
	cmd.Stderr = nil
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	if err := cmd.Start(); err != nil {
		return err
	}
	return cmd.Process.Release()
}
