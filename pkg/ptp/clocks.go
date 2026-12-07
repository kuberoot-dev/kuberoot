package ptp

import (
	"bufio"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"math"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"syscall"
	"time"

	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"

	"github.com/kuberoot-dev/kuberoot/pkg/apis/node"
	"github.com/kuberoot-dev/kuberoot/pkg/atomicfile"
)

var (
	// StateDir keeps the clocks' specs; RunDir their configurations,
	// management sockets and processes; LogDir their output.
	StateDir = "/var/lib/kuberoot/ptpclocks"
	RunDir   = "/run/kuberoot/ptp"
	LogDir   = "/var/log/kuberoot/ptp"
	Ptp4l    = "/usr/bin/ptp4l"
	Phc2sys  = "/usr/bin/phc2sys"
	Pmc      = "/usr/bin/pmc"
	// RestartDelay: a program that exits is started again after this.
	RestartDelay = 10 * time.Second
	// LogLimit: a log longer than this is moved aside (one old log kept).
	LogLimit int64 = 4 << 20
)

// hardwareClock finds an interface's PTP hardware clock (HardwareClock).
var hardwareClock = HardwareClock

// Clocks are the PTP clocks of the node.
type Clocks struct {
	mu     sync.Mutex
	status map[string]observed
}

// observed is what the management socket said last.
type observed struct {
	at  time.Time
	st  node.PTPClockStatus
	err error
}

func (c *Clocks) specFile(n string) string { return filepath.Join(StateDir, n+".json") }

// ConfFile is ptp4l's configuration for the clock; Socket its management
// socket.
func ConfFile(n string) string { return filepath.Join(RunDir, n+".conf") }
func Socket(n string) string   { return filepath.Join(RunDir, n+".sock") }

// LogFile is a program's output: ptp4l or phc2sys.
func LogFile(n, program string) string { return filepath.Join(LogDir, n+"."+program+".log") }

func pidFile(n, program string) string { return filepath.Join(RunDir, n+"."+program+".pid") }

// Save keeps a clock's spec; Apply then makes the node match it.
func (c *Clocks) Save(name string, spec node.PTPClockSpec) error {
	if err := os.MkdirAll(StateDir, 0o700); err != nil {
		return err
	}
	raw, err := json.Marshal(spec)
	if err != nil {
		return err
	}
	return atomicfile.WriteFile(c.specFile(name), raw, 0o600)
}

func (c *Clocks) Load(name string) (node.PTPClockSpec, error) {
	var spec node.PTPClockSpec
	raw, err := os.ReadFile(c.specFile(name))
	if err != nil {
		return spec, err
	}
	return spec, json.Unmarshal(raw, &spec)
}

// Names lists the node's clocks.
func (c *Clocks) Names() []string {
	files, _ := filepath.Glob(filepath.Join(StateDir, "*.json"))
	var out []string
	for _, f := range files {
		out = append(out, strings.TrimSuffix(filepath.Base(f), ".json"))
	}
	sort.Strings(out)
	return out
}

// InterfaceTaken names another clock on the same interface, if any.
func (c *Clocks) InterfaceTaken(name, iface string) string {
	for _, n := range c.Names() {
		if s, err := c.Load(n); err == nil && n != name && s.Interface == iface {
			return n
		}
	}
	return ""
}

// program is one of a clock's processes, with the arguments it runs with.
type program struct {
	name, binary string
	args         []string
}

func (c *Clocks) programs(name string, spec node.PTPClockSpec) []program {
	ps := []program{{"ptp4l", Ptp4l, Ptp4lArgs(ConfFile(name))}}
	if SyncsSystemClock(spec) {
		ps = append(ps, program{"phc2sys", Phc2sys, Phc2sysArgs(Defaults(spec), Socket(name))})
	}
	return ps
}

// Apply runs the clock's programs with its configuration; programs running
// with another are restarted, and those it no longer needs stopped.
func (c *Clocks) Apply(name string, spec node.PTPClockSpec) error {
	spec = Defaults(spec)
	if spec.Timestamping == TimestampingHardware {
		if _, err := hardwareClock(spec.Interface); err != nil {
			return err
		}
	}
	for _, d := range []string{RunDir, LogDir} {
		if err := os.MkdirAll(d, 0o700); err != nil {
			return err
		}
	}
	conf := Config(spec, Socket(name))
	if old, _ := os.ReadFile(ConfFile(name)); string(old) != conf {
		if err := atomicfile.WriteFile(ConfFile(name), []byte(conf), 0o600); err != nil {
			return err
		}
	}
	want := c.programs(name, spec)
	running := map[string]bool{}
	for _, p := range want {
		running[p.name] = true
	}
	for _, p := range []string{"ptp4l", "phc2sys"} {
		if !running[p] {
			if err := stop(name, p); err != nil {
				return err
			}
		}
	}
	for _, p := range want {
		rotate(LogFile(name, p.name))
		key := configKey(p, conf, spec.Priority)
		pid := pidOf(name, p.name)
		if pid != 0 && startedWith(name, p.name) == key {
			continue
		}
		if pid != 0 {
			if err := stop(name, p.name); err != nil {
				return err
			}
		} else if startedWith(name, p.name) == key {
			// It ran with this configuration and exited: not again at once.
			if info, err := os.Stat(pidFile(name, p.name) + ".config"); err == nil && time.Since(info.ModTime()) < RestartDelay {
				continue
			}
		}
		if err := start(name, p, key, spec.Priority); err != nil {
			return err
		}
	}
	return nil
}

func configKey(p program, conf string, priority int32) string {
	return strings.Join(append([]string{p.binary}, p.args...), " ") + "\npriority " +
		strconv.Itoa(int(priority)) + "\n" + conf
}

func start(name string, p program, key string, priority int32) error {
	log, err := os.OpenFile(LogFile(name, p.name), os.O_CREATE|os.O_APPEND|os.O_WRONLY, 0o600)
	if err != nil {
		return err
	}
	defer log.Close()
	cmd := exec.Command(p.binary, p.args...)
	cmd.Stdout, cmd.Stderr = log, log
	// A session of its own: the clock outlives the node API.
	cmd.SysProcAttr = &syscall.SysProcAttr{Setsid: true}
	if err := cmd.Start(); err != nil {
		return fmt.Errorf("start %s: %w", p.name, err)
	}
	go func() { _ = cmd.Wait() }()
	// The node's own CPUs, at the priority asked for: a real-time loop on
	// the other CPUs does not take the clock's time.
	if err := place(cmd.Process.Pid, priority); err != nil {
		_ = cmd.Process.Kill()
		return fmt.Errorf("%s: %w", p.name, err)
	}
	if err := os.WriteFile(pidFile(name, p.name)+".config", []byte(key), 0o600); err != nil {
		return err
	}
	return os.WriteFile(pidFile(name, p.name), []byte(strconv.Itoa(cmd.Process.Pid)), 0o600)
}

func startedWith(name, program string) string {
	raw, _ := os.ReadFile(pidFile(name, program) + ".config")
	return string(raw)
}

// pidOf is the program's process when it runs, 0 otherwise.
func pidOf(name, program string) int {
	raw, err := os.ReadFile(pidFile(name, program))
	if err != nil {
		return 0
	}
	pid, err := strconv.Atoi(strings.TrimSpace(string(raw)))
	if err != nil || pid <= 0 {
		return 0
	}
	cmdline, err := os.ReadFile(fmt.Sprintf("/proc/%d/cmdline", pid))
	if err != nil || !strings.Contains(string(cmdline), filepath.Join(RunDir, name+".")) {
		return 0
	}
	if stat, err := os.ReadFile(fmt.Sprintf("/proc/%d/stat", pid)); err == nil && strings.Contains(string(stat), ") Z ") {
		return 0
	}
	return pid
}

func stop(name, program string) error {
	pid := pidOf(name, program)
	if pid == 0 {
		_ = os.Remove(pidFile(name, program))
		return nil
	}
	_ = syscall.Kill(pid, syscall.SIGTERM)
	for i := 0; i < 20 && pidOf(name, program) != 0; i++ {
		time.Sleep(250 * time.Millisecond)
	}
	if pidOf(name, program) != 0 {
		_ = syscall.Kill(pid, syscall.SIGKILL)
		for i := 0; i < 20 && pidOf(name, program) != 0; i++ {
			time.Sleep(250 * time.Millisecond)
		}
	}
	if pidOf(name, program) != 0 {
		return fmt.Errorf("%s of clock %s does not exit", program, name)
	}
	_ = os.Remove(pidFile(name, program))
	return nil
}

// rotate moves a log past LogLimit aside. The programs keep writing at the
// end of the file they opened (O_APPEND), so it is copied and truncated.
func rotate(path string) {
	info, err := os.Stat(path)
	if err != nil || info.Size() < LogLimit {
		return
	}
	src, err := os.Open(path)
	if err != nil {
		return
	}
	defer src.Close()
	dst, err := os.OpenFile(path+".1", os.O_CREATE|os.O_TRUNC|os.O_WRONLY, 0o600)
	if err != nil {
		return
	}
	_, err = io.Copy(dst, src)
	if cerr := dst.Close(); err == nil && cerr == nil {
		_ = os.Truncate(path, 0)
	}
}

// Delete stops a clock and forgets it.
func (c *Clocks) Delete(name string) error {
	for _, p := range []string{"phc2sys", "ptp4l"} {
		if err := stop(name, p); err != nil {
			return err
		}
	}
	for _, f := range []string{c.specFile(name), ConfFile(name), pidFile(name, "ptp4l") + ".config", pidFile(name, "phc2sys") + ".config"} {
		if err := os.Remove(f); err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
	}
	c.mu.Lock()
	delete(c.status, name)
	c.mu.Unlock()
	return nil
}

// Observe asks ptp4l for its port and time status and remembers the
// answer for Status.
func (c *Clocks) Observe(ctx context.Context, name string, spec node.PTPClockSpec) {
	var o observed
	o.at = time.Now()
	if pidOf(name, "ptp4l") != 0 {
		ctx, cancel := context.WithTimeout(ctx, 5*time.Second)
		defer cancel()
		out, err := exec.CommandContext(ctx, Pmc, "-u", "-b", "0", "-s", Socket(name), "-d", strconv.Itoa(int(spec.Domain)),
			"GET PORT_DATA_SET", "GET TIME_STATUS_NP", "GET CURRENT_DATA_SET").Output()
		if err != nil {
			o.err = fmt.Errorf("pmc: %w", err)
		} else {
			o.st = ParsePmc(string(out))
		}
	}
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.status == nil {
		c.status = map[string]observed{}
	}
	c.status[name] = o
}

// ParsePmc reads pmc's answers to GET PORT_DATA_SET, TIME_STATUS_NP and
// CURRENT_DATA_SET: lines of a field name and its value.
func ParsePmc(out string) node.PTPClockStatus {
	var st node.PTPClockStatus
	sc := bufio.NewScanner(strings.NewReader(out))
	for sc.Scan() {
		f := strings.Fields(sc.Text())
		if len(f) != 2 {
			continue
		}
		switch f[0] {
		case "portState":
			st.PortState = f[1]
		case "master_offset":
			st.OffsetNanoseconds, _ = strconv.ParseInt(f[1], 10, 64)
		case "gmPresent":
			st.GrandmasterPresent = f[1] == "true"
		case "gmIdentity":
			st.GrandmasterIdentity = f[1]
		case "stepsRemoved":
			n, _ := strconv.ParseInt(f[1], 10, 32)
			st.StepsRemoved = int32(n)
		case "meanPathDelay":
			if v, err := strconv.ParseFloat(f[1], 64); err == nil {
				st.MeanPathDelayNanoseconds = int64(math.Round(v))
			}
		}
	}
	return st
}

// lastOffset is the system clock's offset in phc2sys's last report:
// "CLOCK_REALTIME phc offset -12 s2 freq ...".
func lastOffset(log string) (int64, bool) {
	raw, err := os.ReadFile(log)
	if err != nil {
		return 0, false
	}
	lines := strings.Split(strings.TrimSpace(string(raw)), "\n")
	for i := len(lines) - 1; i >= 0 && i >= len(lines)-50; i-- {
		f := strings.Fields(lines[i])
		for j := 0; j+1 < len(f); j++ {
			if f[j] == "offset" {
				if v, err := strconv.ParseInt(f[j+1], 10, 64); err == nil {
					return v, true
				}
			}
		}
	}
	return 0, false
}

// Status tells where the clock is: its programs, its port, its offset.
func (c *Clocks) Status(name string, spec node.PTPClockSpec) node.PTPClockStatus {
	spec = Defaults(spec)
	c.mu.Lock()
	o := c.status[name]
	c.mu.Unlock()
	st := o.st
	if !o.at.IsZero() {
		t := metav1.NewTime(o.at)
		st.UpdatedAt = &t
	}
	st.PID = int32(pidOf(name, "ptp4l"))
	if SyncsSystemClock(spec) {
		st.SystemClockPID = int32(pidOf(name, "phc2sys"))
		if v, ok := lastOffset(LogFile(name, "phc2sys")); ok {
			st.SystemClockOffsetNanoseconds = v
		}
	}
	if spec.Timestamping == TimestampingHardware {
		if phc, err := hardwareClock(spec.Interface); err == nil {
			st.PHC = phc
		}
	}
	switch {
	case st.PID == 0:
		st.Phase, st.Message = "Starting", lastLine(LogFile(name, "ptp4l"))
		if startedWith(name, "ptp4l") != "" {
			// Started with this configuration and gone: the next pass
			// tries again.
			st.Phase = "Failed"
		}
	case SyncsSystemClock(spec) && st.SystemClockPID == 0:
		st.Phase, st.Message = "Failed", "phc2sys exited: "+lastLine(LogFile(name, "phc2sys"))
	case o.err != nil:
		st.Phase, st.Message = "Running", o.err.Error()
	case st.PortState == "SLAVE":
		st.Phase = "Synchronized"
	default:
		st.Phase = "Running"
	}
	return st
}

func lastLine(path string) string {
	raw, err := os.ReadFile(path)
	if err != nil {
		return ""
	}
	lines := strings.Split(strings.TrimSpace(string(raw)), "\n")
	return lines[len(lines)-1]
}
