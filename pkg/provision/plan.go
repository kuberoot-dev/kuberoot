// Package provision turns virtual machines that boot kuberoot's media into a
// cluster, and keeps them one: it installs each machine onto its disk, makes
// the first of them a cluster, joins the others, and joins a machine again
// that came back with an empty disk. Everything goes through the node API.
package provision

// Node is what the provisioner sees of one machine in one look.
type Node struct {
	Name    string
	Address string
	// Reachable: its node API answers and knows the provisioner's identity.
	Reachable bool
	// Live: it runs from the boot media, not from its disk.
	Live bool
	// Installing: an installation onto its disk runs or is done, and the
	// machine has not rebooted yet.
	Installing bool
	// ClusterCA is the authority of the cluster it runs or is a member of.
	ClusterCA string
	// Ready: its API server says it is ready.
	Ready bool
	// Problem is why it is not reachable or not ready, as far as is known.
	Problem string
}

// ActionKind is a step the provisioner takes.
type ActionKind string

const (
	// Install writes the system onto the machine's disk and reboots it.
	Install ActionKind = "Install"
	// Found makes the machine's own cluster the application's cluster.
	Found ActionKind = "Found"
	// Join makes the machine a control plane of the cluster, with a ticket
	// from the machine Via.
	Join ActionKind = "Join"
)

// Action is one step for one machine; Node and Via index the nodes.
type Action struct {
	Kind      ActionKind
	Node, Via int
	// Lost: every machine lost its disk, and with it the cluster known
	// until now. Found then starts a new, empty one.
	Lost bool
}

// Plan decides what to do next from what the machines look like. clusterCA is
// the authority of the application's cluster, empty before there is one.
//
// A machine whose disk is new runs a cluster of its own with an authority of
// its own: that is how it is told from a member. Members join one at a time,
// because the cluster store takes one new member at a time.
func Plan(nodes []Node, clusterCA string) []Action {
	var actions []Action
	for i, n := range nodes {
		if n.Reachable && n.Live && !n.Installing {
			actions = append(actions, Action{Kind: Install, Node: i})
		}
	}
	installed := func(n Node) bool { return n.Reachable && !n.Live && n.ClusterCA != "" }
	if clusterCA == "" {
		if len(nodes) > 0 && installed(nodes[0]) && nodes[0].Ready {
			actions = append(actions, Action{Kind: Found, Node: 0})
		}
		return actions
	}
	members, strangers, via := 0, []int{}, -1
	for i, n := range nodes {
		switch {
		case !installed(n):
		case n.ClusterCA == clusterCA:
			members++
			if n.Ready && via < 0 {
				via = i
			}
		default:
			strangers = append(strangers, i)
		}
	}
	switch {
	case via >= 0 && len(strangers) > 0:
		actions = append(actions, Action{Kind: Join, Node: strangers[0], Via: via})
	case members == 0 && len(strangers) == len(nodes) && nodes[0].Ready:
		actions = append(actions, Action{Kind: Found, Node: 0, Lost: true})
	}
	return actions
}

// Endpoints are the addresses that serve the cluster: members that are ready.
// A machine that runs a cluster of its own is never among them.
func Endpoints(nodes []Node, clusterCA string) []string {
	var out []string
	for _, n := range nodes {
		if clusterCA != "" && n.Reachable && !n.Live && n.Ready && n.ClusterCA == clusterCA {
			out = append(out, n.Address)
		}
	}
	return out
}
