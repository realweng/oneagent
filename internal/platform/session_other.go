//go:build !windows && !darwin && !linux

package platform

func platformSessionScopeKey() string { return "" }
