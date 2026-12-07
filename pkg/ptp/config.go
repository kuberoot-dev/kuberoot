// Package ptp runs the node's PTP clocks: ptp4l on a network interface,
// keeping its hardware clock to the network's grandmaster, and phc2sys,
// keeping the system clock to it. Both are processes of the node, started
// in a session of their own so that they outlive the node API, on the
// node's own CPUs.
package ptp

import (
	"fmt"
	"regexp"
	"sort"
	"strconv"
	"strings"

	"github.com/kuberoot-dev/kuberoot/pkg/apis/node"
)

// Values of the spec's enumerations.
const (
	TransportUDPv4 = "UDPv4"
	TransportUDPv6 = "UDPv6"
	TransportL2    = "L2"

	TimestampingHardware = "hardware"
	TimestampingSoftware = "software"

	SystemClockSync = "Sync"
	SystemClockFree = "Free"
)

// Defaults fills what a clock leaves unset.
func Defaults(s node.PTPClockSpec) node.PTPClockSpec {
	if s.Transport == "" {
		s.Transport = TransportUDPv4
	}
	if s.Timestamping == "" {
		s.Timestamping = TimestampingHardware
	}
	if s.DelayMechanism == "" {
		s.DelayMechanism = "E2E"
	}
	if s.Priority1 == 0 {
		s.Priority1 = 128
	}
	if s.SystemClock == "" {
		s.SystemClock = SystemClockSync
	}
	return s
}

var (
	ifaceName  = regexp.MustCompile(`^[A-Za-z0-9_.:@-]{1,15}$`)
	optionName = regexp.MustCompile(`^[A-Za-z][A-Za-z0-9_]*$`)
)

// managed are the ptp4l options the spec sets, which Options may not.
var managed = map[string]string{
	"domainNumber": "domain", "network_transport": "transport", "time_stamping": "timestamping",
	"delay_mechanism": "delayMechanism", "clientOnly": "grandmasterCapable", "slaveOnly": "grandmasterCapable",
	"priority1": "priority1", "uds_address": "", "uds_ro_address": "",
}

// Validate refuses a clock the node cannot run as asked.
func Validate(s node.PTPClockSpec) error {
	switch {
	case !ifaceName.MatchString(s.Interface):
		return fmt.Errorf("interface: the name of a network interface")
	case s.Domain < 0 || s.Domain > 255:
		return fmt.Errorf("domain: from 0 to 255")
	case s.Transport != "" && s.Transport != TransportUDPv4 && s.Transport != TransportUDPv6 && s.Transport != TransportL2:
		return fmt.Errorf("transport: UDPv4, UDPv6 or L2")
	case s.Timestamping != "" && s.Timestamping != TimestampingHardware && s.Timestamping != TimestampingSoftware:
		return fmt.Errorf("timestamping: hardware or software")
	case s.DelayMechanism != "" && s.DelayMechanism != "E2E" && s.DelayMechanism != "P2P" && s.DelayMechanism != "Auto":
		return fmt.Errorf("delayMechanism: E2E, P2P or Auto")
	case s.Priority1 < 0 || s.Priority1 > 255:
		return fmt.Errorf("priority1: from 0 to 255")
	case s.SystemClock != "" && s.SystemClock != SystemClockSync && s.SystemClock != SystemClockFree:
		return fmt.Errorf("systemClock: Sync or Free")
	case s.Priority < 0 || s.Priority > 99:
		return fmt.Errorf("priority: from 1 to 99, or 0 for a normal task")
	}
	for k, v := range s.Options {
		if !optionName.MatchString(k) {
			return fmt.Errorf("options: %q is not a ptp4l option name", k)
		}
		if field, ok := managed[k]; ok {
			if field == "" {
				return fmt.Errorf("options: the node sets %s", k)
			}
			return fmt.Errorf("options: %s is set by the field %s", k, field)
		}
		if strings.ContainsAny(v, "\n\r[]") || strings.TrimSpace(v) == "" {
			return fmt.Errorf("options: %s takes one value on one line", k)
		}
	}
	return nil
}

// Config is ptp4l's configuration for a clock whose management socket is
// at sock.
func Config(s node.PTPClockSpec, sock string) string {
	s = Defaults(s)
	clientOnly := "1"
	if s.GrandmasterCapable {
		clientOnly = "0"
	}
	lines := []string{
		"[global]",
		"domainNumber " + strconv.Itoa(int(s.Domain)),
		"clientOnly " + clientOnly,
		"priority1 " + strconv.Itoa(int(s.Priority1)),
		"network_transport " + s.Transport,
		"time_stamping " + s.Timestamping,
		"delay_mechanism " + s.DelayMechanism,
		"uds_address " + sock,
		// Read-only management on a socket of its own, not /var/run's.
		"uds_ro_address " + sock + ".ro",
	}
	keys := make([]string, 0, len(s.Options))
	for k := range s.Options {
		keys = append(keys, k)
	}
	sort.Strings(keys)
	for _, k := range keys {
		lines = append(lines, k+" "+strings.TrimSpace(s.Options[k]))
	}
	lines = append(lines, "["+s.Interface+"]")
	return strings.Join(lines, "\n") + "\n"
}

// SyncsSystemClock tells whether phc2sys runs for the clock: with a
// hardware clock to follow, unless the system clock is left alone.
func SyncsSystemClock(s node.PTPClockSpec) bool {
	s = Defaults(s)
	return s.Timestamping == TimestampingHardware && s.SystemClock == SystemClockSync
}

// Ptp4lArgs are ptp4l's arguments: its configuration, messages on standard
// output (the clock's log) and none to syslog, which the node has not.
func Ptp4lArgs(conf string) []string {
	return []string{"-f", conf, "-m", "-q"}
}

// Phc2sysArgs are phc2sys's arguments: it follows ptp4l's port states
// through its management socket and keeps the system clock to the clock
// ptp4l synchronises; a clock that may be grandmaster also gives the
// system clock to the interface's while its port leads.
func Phc2sysArgs(s node.PTPClockSpec, sock string) []string {
	r := "-r"
	if s.GrandmasterCapable {
		r = "-rr"
	}
	return []string{"-a", r, "-z", sock, "-n", strconv.Itoa(int(s.Domain)), "-m", "-q"}
}
