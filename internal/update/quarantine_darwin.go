//go:build darwin

package update

import "os/exec"

// setQuarantine best-effort applies com.apple.quarantine so Gatekeeper
// evaluates the staged DMG before open.
func setQuarantine(path string) {
	cmd := exec.Command("/usr/bin/xattr", "-w", "com.apple.quarantine", "0081;00000000;"+productName+";", path)
	_ = cmd.Run()
}
