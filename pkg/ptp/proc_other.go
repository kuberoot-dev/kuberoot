//go:build !linux

package ptp

import "errors"

// HardwareClock needs Linux.
func HardwareClock(iface string) (string, error) {
	return "", errors.New("PTP hardware clocks need Linux")
}

func place(pid int, priority int32) error { return nil }
