//go:build !darwin && !linux

package cli

import "os"

func isInteractiveTTY() bool {
	if v, ok := os.LookupEnv("ONEAGENT_TEST_TTY"); ok {
		return v == "1"
	}
	fi, err := os.Stdin.Stat()
	if err != nil {
		return false
	}
	return (fi.Mode() & os.ModeCharDevice) != 0
}
