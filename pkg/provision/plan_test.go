package provision

import (
	"reflect"
	"testing"
)

func live(name string) Node { return Node{Name: name, Address: name, Reachable: true, Live: true} }
func disk(name, ca string, ready bool) Node {
	return Node{Name: name, Address: name, Reachable: true, ClusterCA: ca, Ready: ready}
}

func TestPlan(t *testing.T) {
	down := Node{Name: "x"}
	installing := live("a")
	installing.Installing = true
	for _, c := range []struct {
		name  string
		nodes []Node
		ca    string
		want  []Action
	}{
		{"nothing answers yet", []Node{down}, "", nil},
		{"live machines are installed, all at once", []Node{live("a"), live("b"), live("c")}, "", []Action{{Kind: Install}, {Kind: Install, Node: 1}, {Kind: Install, Node: 2}}},
		{"an installation is not started twice", []Node{installing}, "", nil},
		{"only the first machine founds the cluster", []Node{installing, disk("b", "B", true)}, "", nil},
		{"not before its API server is ready", []Node{disk("a", "A", false)}, "", nil},
		{"the first machine founds the cluster", []Node{disk("a", "A", true), disk("b", "B", true)}, "", []Action{{Kind: Found}}},
		{"the others join one at a time", []Node{disk("a", "A", true), disk("b", "B", true), disk("c", "C", true)}, "A", []Action{{Kind: Join, Node: 1}}},
		{"a complete cluster is left alone", []Node{disk("a", "A", true), disk("b", "A", true), disk("c", "A", true)}, "A", nil},
		{"the first machine with a new disk joins the others", []Node{disk("a", "Z", true), disk("b", "A", true), disk("c", "A", true)}, "A", []Action{{Kind: Join, Via: 1}}},
		{"and is installed first", []Node{live("a"), disk("b", "A", true), disk("c", "A", true)}, "A", []Action{{Kind: Install}}},
		{"no ticket from a member that is not ready", []Node{disk("a", "A", false), disk("b", "B", true)}, "A", nil},
		{"a member that does not answer may still hold the cluster", []Node{down, disk("b", "B", true), disk("c", "C", true)}, "A", nil},
		{"every disk is new: the cluster is lost", []Node{disk("a", "X", true), disk("b", "Y", true)}, "A", []Action{{Kind: Found, Lost: true}}},
	} {
		if got := Plan(c.nodes, c.ca); !reflect.DeepEqual(got, c.want) {
			t.Errorf("%s:\n got %+v\nwant %+v", c.name, got, c.want)
		}
	}
}

func TestEndpointsLeaveOutMachinesOfTheirOwn(t *testing.T) {
	nodes := []Node{disk("a", "A", true), disk("b", "B", true), disk("c", "A", false), live("d")}
	if got := Endpoints(nodes, "A"); !reflect.DeepEqual(got, []string{"a"}) {
		t.Errorf("Endpoints = %v, want the member that is ready", got)
	}
	if got := Endpoints([]Node{{Name: "e", Reachable: true, Ready: true}}, ""); got != nil {
		t.Errorf("Endpoints = %v before there is a cluster", got)
	}
}
