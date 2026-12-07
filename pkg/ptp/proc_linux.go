package ptp

import (
	"fmt"
	"os"
	"strings"

	"golang.org/x/sys/unix"

	"github.com/kuberoot-dev/kuberoot/pkg/rt"
)

// Hardware timestamping as ptp4l needs it: of sent and received packets,
// reported from the network card's clock.
const hardwareTimestamping = unix.SOF_TIMESTAMPING_TX_HARDWARE | unix.SOF_TIMESTAMPING_RX_HARDWARE |
	unix.SOF_TIMESTAMPING_RAW_HARDWARE

// HardwareClock is the interface's PTP hardware clock, /dev/ptp<N>; an
// error says why ptp4l cannot timestamp in hardware there.
func HardwareClock(iface string) (string, error) {
	fd, err := unix.Socket(unix.AF_INET, unix.SOCK_DGRAM|unix.SOCK_CLOEXEC, 0)
	if err != nil {
		return "", err
	}
	defer unix.Close(fd)
	info, err := unix.IoctlGetEthtoolTsInfo(fd, iface)
	if err != nil {
		return "", fmt.Errorf("interface %s: %w", iface, err)
	}
	if info.So_timestamping&hardwareTimestamping != hardwareTimestamping || info.Phc_index < 0 {
		return "", fmt.Errorf("interface %s has no PTP hardware clock: use timestamping: software", iface)
	}
	return fmt.Sprintf("/dev/ptp%d", info.Phc_index), nil
}

// place puts a clock's process on the node's own CPUs, those with a timer
// tick, and at a SCHED_FIFO priority when one is asked for.
func place(pid int, priority int32) error {
	online, _ := rt.ParseCPUList(readTrim(rt.Online))
	tickless, _ := rt.ParseCPUList(readTrim(rt.NohzFull))
	skip := map[int]bool{}
	for _, c := range tickless {
		skip[c] = true
	}
	var set unix.CPUSet
	n := 0
	for _, c := range online {
		if !skip[c] {
			set.Set(c)
			n++
		}
	}
	if n > 0 {
		if err := unix.SchedSetaffinity(pid, &set); err != nil {
			return fmt.Errorf("CPUs: %w", err)
		}
	}
	if priority > 0 {
		attr := &unix.SchedAttr{Size: unix.SizeofSchedAttr, Policy: unix.SCHED_FIFO, Priority: uint32(priority)}
		if err := unix.SchedSetAttr(pid, attr, 0); err != nil {
			return fmt.Errorf("SCHED_FIFO %d: %w", priority, err)
		}
	}
	return nil
}

func readTrim(path string) string {
	raw, _ := os.ReadFile(path)
	return strings.TrimSpace(string(raw))
}
