package ptp

import (
	"context"
	"errors"
	"os"
	"path/filepath"
	"runtime"
	"strconv"
	"strings"
	"testing"
	"time"

	"github.com/kuberoot-dev/kuberoot/pkg/apis/node"
)

func TestValidate(t *testing.T) {
	good := node.PTPClockSpec{Interface: "enp1s0", Domain: 24, Transport: "L2", Options: map[string]string{"logSyncInterval": "-4"}}
	if err := Validate(good); err != nil {
		t.Fatal(err)
	}
	for _, bad := range []node.PTPClockSpec{
		{},
		{Interface: "eth0; reboot"},
		{Interface: "eth0", Domain: 256},
		{Interface: "eth0", Transport: "UDP"},
		{Interface: "eth0", Timestamping: "onestep"},
		{Interface: "eth0", DelayMechanism: "e2e"},
		{Interface: "eth0", SystemClock: "sync"},
		{Interface: "eth0", Priority: 100},
		{Interface: "eth0", Priority1: 300},
		{Interface: "eth0", Options: map[string]string{"domainNumber": "3"}},
		{Interface: "eth0", Options: map[string]string{"uds_address": "/tmp/x"}},
		{Interface: "eth0", Options: map[string]string{"logSyncInterval": "0\n[eth1]"}},
		{Interface: "eth0", Options: map[string]string{"log sync": "0"}},
	} {
		if Validate(bad) == nil {
			t.Errorf("%+v passed", bad)
		}
	}
}

func TestConfig(t *testing.T) {
	got := Config(node.PTPClockSpec{Interface: "eth1", Domain: 24, Transport: "L2",
		Options: map[string]string{"tx_timestamp_timeout": "50", "logSyncInterval": "-4"}}, "/run/x.sock")
	want := `[global]
domainNumber 24
clientOnly 1
priority1 128
network_transport L2
time_stamping hardware
delay_mechanism E2E
uds_address /run/x.sock
uds_ro_address /run/x.sock.ro
logSyncInterval -4
tx_timestamp_timeout 50
[eth1]
`
	if got != want {
		t.Fatalf("config:\n%s\nwant:\n%s", got, want)
	}
	if c := Config(node.PTPClockSpec{Interface: "eth1", GrandmasterCapable: true, Priority1: 10}, "/s"); !strings.Contains(c, "clientOnly 0\npriority1 10\n") {
		t.Fatalf("a clock that may lead:\n%s", c)
	}
	if !SyncsSystemClock(node.PTPClockSpec{Interface: "eth1"}) || SyncsSystemClock(node.PTPClockSpec{Timestamping: "software"}) ||
		SyncsSystemClock(node.PTPClockSpec{SystemClock: "Free"}) {
		t.Fatal("phc2sys runs only with a hardware clock to follow, unless the system clock is left alone")
	}
	if got := strings.Join(Phc2sysArgs(node.PTPClockSpec{Domain: 24, GrandmasterCapable: true}, "/s"), " "); got != "-a -rr -z /s -n 24 -m -q" {
		t.Fatalf("phc2sys %s", got)
	}
}

// pmcOutput is linuxptp 4.4's pmc answering the three requests a clock's
// status is read with.
const pmcOutput = `sending: GET PORT_DATA_SET
	507c6f.fffe.1fb16c-1 seq 0 RESPONSE MANAGEMENT PORT_DATA_SET
		portIdentity            507c6f.fffe.1fb16c-1
		portState               SLAVE
		logMinDelayReqInterval  0
		peerMeanPathDelay       0
		logAnnounceInterval     1
		announceReceiptTimeout  3
		logSyncInterval         0
		delayMechanism          1
		logMinPdelayReqInterval 0
		versionNumber           2
sending: GET TIME_STATUS_NP
	507c6f.fffe.1fb16c-0 seq 1 RESPONSE MANAGEMENT TIME_STATUS_NP
		master_offset              -27
		ingress_time               1765141370271929105
		cumulativeScaledRateOffset +0.000000000
		scaledLastGmPhaseChange    0
		gmTimeBaseIndicator        0
		lastGmPhaseChange          0x0000'0000000000000000.0000
		gmPresent                  true
		gmIdentity                 001b21.fffe.6f6c5a
sending: GET CURRENT_DATA_SET
	507c6f.fffe.1fb16c-0 seq 2 RESPONSE MANAGEMENT CURRENT_DATA_SET
		stepsRemoved     1
		offsetFromMaster -27.0
		meanPathDelay    513.6
`

func TestParsePmc(t *testing.T) {
	st := ParsePmc(pmcOutput)
	if st.PortState != "SLAVE" || st.OffsetNanoseconds != -27 || !st.GrandmasterPresent ||
		st.GrandmasterIdentity != "001b21.fffe.6f6c5a" || st.StepsRemoved != 1 || st.MeanPathDelayNanoseconds != 514 {
		t.Fatalf("%+v", st)
	}
}

// fake writes a program that stays up with its arguments in its command
// line, as ptp4l and phc2sys do.
func fake(t *testing.T, dir, name, body string) string {
	t.Helper()
	p := filepath.Join(dir, name)
	if err := os.WriteFile(p, []byte("#!/bin/sh\n"+body+"\n"), 0o755); err != nil {
		t.Fatal(err)
	}
	return p
}

func TestClockLifecycle(t *testing.T) {
	if runtime.GOOS != "linux" {
		t.Skip("reads /proc")
	}
	dir := t.TempDir()
	StateDir, RunDir, LogDir = filepath.Join(dir, "state"), filepath.Join(dir, "run"), filepath.Join(dir, "log")
	Ptp4l = fake(t, dir, "ptp4l", `echo "ptp4l[1.0]: port 1: LISTENING to UNCALIBRATED"; while :; do sleep 1; done`)
	Phc2sys = fake(t, dir, "phc2sys", `echo "phc2sys[2.0]: CLOCK_REALTIME phc offset       -12 s2 freq  -4521 delay    498"; while :; do sleep 1; done`)
	Pmc = fake(t, dir, "pmc", "cat <<'EOF'\n"+pmcOutput+"EOF")
	hardwareClock = func(iface string) (string, error) {
		if iface == "eth1" {
			return "/dev/ptp0", nil
		}
		return "", errors.New("interface " + iface + " has no PTP hardware clock: use timestamping: software")
	}
	defer func() { hardwareClock = HardwareClock }()

	c := &Clocks{}
	spec := node.PTPClockSpec{Interface: "eth1", Domain: 24}
	if err := c.Save("plant", spec); err != nil {
		t.Fatal(err)
	}
	if other := c.InterfaceTaken("second", "eth1"); other != "plant" {
		t.Fatalf("eth1 taken by %q", other)
	}
	if err := c.Apply("plant", spec); err != nil {
		t.Fatal(err)
	}
	defer c.Delete("plant")
	ptp4l, phc2sys := pidOf("plant", "ptp4l"), pidOf("plant", "phc2sys")
	if ptp4l == 0 || phc2sys == 0 {
		t.Fatalf("ptp4l %d, phc2sys %d", ptp4l, phc2sys)
	}
	conf, _ := os.ReadFile(ConfFile("plant"))
	if !strings.Contains(string(conf), "domainNumber 24\n") || !strings.HasSuffix(string(conf), "[eth1]\n") {
		t.Fatalf("configuration:\n%s", conf)
	}
	// Applied again unchanged, nothing restarts.
	if err := c.Apply("plant", spec); err != nil || pidOf("plant", "ptp4l") != ptp4l {
		t.Fatalf("restarted without a change: %v", err)
	}
	c.Observe(context.Background(), "plant", spec)
	deadline := time.Now().Add(5 * time.Second)
	var st node.PTPClockStatus
	for {
		st = c.Status("plant", spec)
		if st.SystemClockOffsetNanoseconds != 0 || time.Now().After(deadline) {
			break
		}
		time.Sleep(50 * time.Millisecond)
	}
	if st.Phase != "Synchronized" || st.PortState != "SLAVE" || st.OffsetNanoseconds != -27 || st.PHC != "/dev/ptp0" ||
		st.SystemClockOffsetNanoseconds != -12 || st.PID != int32(ptp4l) || st.SystemClockPID != int32(phc2sys) {
		t.Fatalf("status %+v", st)
	}
	// Software timestamping: ptp4l steers the system clock, phc2sys stops,
	// and ptp4l restarts with its new configuration.
	spec.Timestamping = "software"
	if err := c.Apply("plant", spec); err != nil {
		t.Fatal(err)
	}
	if pidOf("plant", "phc2sys") != 0 || pidOf("plant", "ptp4l") == 0 || pidOf("plant", "ptp4l") == ptp4l {
		t.Fatalf("after the change: ptp4l %d (was %d), phc2sys %d", pidOf("plant", "ptp4l"), ptp4l, pidOf("plant", "phc2sys"))
	}
	// A card without a hardware clock cannot timestamp in hardware.
	if err := c.Apply("plant", node.PTPClockSpec{Interface: "eth0"}); err == nil || !strings.Contains(err.Error(), "software") {
		t.Fatalf("hardware timestamping without a hardware clock: %v", err)
	}
	ptp4l = pidOf("plant", "ptp4l")
	if err := c.Delete("plant"); err != nil {
		t.Fatal(err)
	}
	if pidOf("plant", "ptp4l") != 0 || len(c.Names()) != 0 {
		t.Fatal("a deleted clock still runs")
	}
	// A process that is gone, or exited and not yet reaped, has no command line.
	if raw, _ := os.ReadFile("/proc/" + strconv.Itoa(ptp4l) + "/cmdline"); strings.Contains(string(raw), RunDir) {
		t.Fatalf("ptp4l %d still runs", ptp4l)
	}
}

func TestRotate(t *testing.T) {
	dir := t.TempDir()
	LogLimit = 10
	defer func() { LogLimit = 4 << 20 }()
	log := filepath.Join(dir, "a.log")
	if err := os.WriteFile(log, []byte("0123456789abc"), 0o600); err != nil {
		t.Fatal(err)
	}
	rotate(log)
	old, _ := os.ReadFile(log + ".1")
	now, _ := os.ReadFile(log)
	if string(old) != "0123456789abc" || len(now) != 0 {
		t.Fatalf("rotated %q, left %q", old, now)
	}
}
