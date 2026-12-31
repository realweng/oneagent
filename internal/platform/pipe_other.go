//go:build !windows

package platform

import "errors"

func defaultWindowsPipeName() (string, error) {
	return "", errors.New("named pipes are only available on Windows")
}
