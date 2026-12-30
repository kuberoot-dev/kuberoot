package main

import (
	"fmt"
	"strings"

	"github.com/kuberoot-dev/kuberoot/pkg/provision"
)

// machines is the lab about three nodes that rebuild each other. What to do
// next is decided by provision.Plan, the function kuberoot-provisioner runs;
// the machines and the cluster store are simulated here.
type machines struct {
	node []machine
	// members are the machines the store counts, whether they answer or not;
	// the store works while more than half of them do.
	members map[int]bool
	ca      string
	marker  bool // the object the learner must not lose
	lost    bool // it was lost at some time
	down    bool // the cluster stopped answering at some time
	minute  int
	log     []string
}

type machine struct {
	ca         string // of the cluster on its disk, "" when the disk is empty
	installing bool
	booting    bool
	disk       int // which disk it has, counted from 1
}

func newMachines() *machines {
	m := &machines{}
	m.reset()
	return m
}

func (m *machines) reset() {
	*m = machines{ca: "ca-0", marker: true, members: map[int]bool{0: true, 1: true, 2: true}}
	for range 3 {
		m.node = append(m.node, machine{ca: m.ca, disk: 1})
	}
}

// up counts the members that hold the cluster's store, and says whether they
// are more than half of all members.
func (m *machines) up() (int, bool) {
	n := 0
	for i := range m.members {
		if m.node[i].ca == m.ca && !m.node[i].booting {
			n++
		}
	}
	return n, 2*n > len(m.members)
}

// look is what the provisioner would see of the machines now.
func (m *machines) look() []provision.Node {
	_, quorum := m.up()
	out := make([]provision.Node, len(m.node))
	for i, n := range m.node {
		out[i] = provision.Node{
			Name: fmt.Sprintf("demo-%d", i), Address: fmt.Sprintf("10.0.0.%d", 10+i),
			Reachable: !n.booting, Live: n.ca == "", Installing: n.installing, ClusterCA: n.ca,
			// A cluster of one's own always works; the common one needs a majority.
			Ready: n.ca != "" && !n.booting && (n.ca != m.ca || quorum),
		}
	}
	return out
}

func (m *machines) say(format string, args ...any) {
	m.log = append(m.log, fmt.Sprintf("%3d min  ", m.minute)+fmt.Sprintf(format, args...))
}

// step lets a minute pass: what was under way ends, and the provisioner looks
// once and acts.
func (m *machines) step() {
	m.minute++
	for i := range m.node {
		n := &m.node[i]
		if n.installing {
			n.installing, n.ca = false, fmt.Sprintf("ca-%d-disk-%d", i, n.disk)
		}
		n.booting = false
	}
	nodes := m.look()
	actions := provision.Plan(nodes, m.ca)
	for _, a := range actions {
		n, name := &m.node[a.Node], nodes[a.Node].Name
		switch a.Kind {
		case provision.Install:
			n.installing = true
			m.say("%s: Install: its disk is empty", name)
		case provision.Join:
			// The ticket takes the machine's old membership out of the store.
			m.members[a.Node] = true
			n.ca, n.booting = m.ca, true
			m.say("%s: Join through %s", name, nodes[a.Via].Name)
		case provision.Found:
			m.ca, m.members = n.ca, map[int]bool{a.Node: true}
			m.marker, m.lost = false, true
			m.say("%s: Found: every disk was new, so its empty cluster is the cluster now", name)
		}
	}
	if len(actions) == 0 {
		if _, quorum := m.up(); !quorum {
			m.say("nothing to do: too few members are left to let another one in")
		} else {
			m.say("nothing to do")
		}
	}
}

func (m *machines) do(r request) answer {
	switch r.Op {
	case "start", "reset":
		m.reset()
	case "minute":
		m.step()
	case "replace":
		if r.Node < 0 || r.Node >= len(m.node) {
			return answer{Problem: "there is no such machine"}
		}
		n := &m.node[r.Node]
		*n = machine{disk: n.disk + 1}
		m.say("demo-%d: you replaced its disk", r.Node)
	}
	n, quorum := m.up()
	if !quorum {
		m.down = true
	}
	a := answer{Lines: m.log}
	rows := make([][]string, len(m.node))
	served := strings.Join(provision.Endpoints(m.look(), m.ca), " ")
	for i, view := range m.look() {
		state := "member of the cluster"
		switch {
		case m.node[i].booting:
			state = "starting"
		case m.node[i].installing:
			state = "installing"
		case view.Live:
			state = "empty disk, runs from its boot media"
		case view.ClusterCA != m.ca:
			state = "installed, with a cluster of its own"
		case !quorum:
			state = "member of a cluster without a majority"
		}
		behind := "no"
		if strings.Contains(served+" ", view.Address+" ") {
			behind = "yes"
		}
		rows[i] = []string{view.Name, fmt.Sprint(m.node[i].disk), state, behind}
	}
	a.Tables = []table{{fmt.Sprintf("After %d minutes: %d of %d members answer", m.minute, n, len(m.members)),
		[]string{"Machine", "Disk", "State", "Gets requests"}, rows}}
	a.Missing = m.missing(n)
	return a
}

func (m *machines) missing(members int) string {
	switch {
	case m.lost:
		return "The cluster's data is gone: all three disks were new at once. Start over."
	case m.down:
		return "The cluster stopped answering: most of its members lost their disks. Start over."
	}
	for i, n := range m.node {
		if n.disk == 1 {
			return fmt.Sprintf("demo-%d still has its first disk.", i)
		}
	}
	if members < len(m.node) {
		return "Not every machine is a member again. Let more time pass."
	}
	return ""
}
