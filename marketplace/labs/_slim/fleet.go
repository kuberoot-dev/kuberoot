package fleet

// Added to the package when the labs are built (go build -overlay), beside
// rollout.go as it is: a door to the function the fleet center calls once a
// pass, and to what it needs of the package's other files.

import (
	"time"

	v1 "github.com/kuberoot-dev/kuberoot/pkg/apis/fleet/v1alpha1"
)

// NodeView is what a rollout sees of a node.
type NodeView = nodeView

// Plan is plan.
func Plan(r *v1.FleetRollout, nodes map[string]NodeView, now time.Time) (v1.FleetRolloutStatus, []string, error) {
	return plan(r, nodes, now)
}
