package main

import (
	"fmt"
	"time"


	fleetv1 "github.com/kuberoot-dev/kuberoot/pkg/apis/fleet/v1alpha1"
	"github.com/kuberoot-dev/kuberoot/pkg/fleet"
)

// waves is the lab about a release that breaks some nodes, and only after a
// while. Every pass is the fleet center's own plan; the forty stores and
// their hours are simulated.
type waves struct {
	bad, good *run
}

const rollout = `apiVersion: fleet.kuberoot.dev/v1alpha1
kind: FleetRollout
metadata:
  name: stores
spec:
  release:
    version: 2.4.0
    url: https://releases.example/edge-2.4.0.tar
    sha256: 5f70bf18a086007016e948b04aed3b82103a36bea41755b6cddfaf10ace3c6ef
  waves: [1, "10%", "100%"]
  maxFailures: 0
  offline: Wait
`

const (
	stores     = 40
	pass       = 10 * time.Minute
	limit      = 72 * time.Hour
	breaksIn   = 90 * time.Minute // how long an old store runs 2.4.0 before it rolls back
	mostBroken = 4
)

// run is one rollout from start to end.
type run struct {
	version, phase, message string
	got, updated            int
	took                    time.Duration
}

// old stores have the hardware 2.4.0 does not work on.
func old(i int) bool { return i%3 == 0 }

// offline stores have no connection during the rollout.
func offline(i int) bool { return i == 2 || i == 17 }

// simulate runs a rollout of a release to all stores.
func simulate(spec fleetv1.FleetRolloutSpec, breaks bool) (run, [][]string, error) {
	start := time.Date(2026, 12, 1, 6, 0, 0, 0, time.UTC)
	r := &fleetv1.FleetRollout{Spec: spec}
	r.Name, r.Generation = "stores", 1
	nodes, given := map[string]fleet.NodeView{}, map[string]time.Time{}
	index := map[string]int{}
	for i := 1; i <= stores; i++ {
		name := fmt.Sprintf("store-%02d", i)
		index[name] = i
		nodes[name] = fleet.NodeView{Connected: !offline(i), Enrolled: true}
	}
	var rows [][]string
	out := run{version: spec.Release.Version}
	for now := start; now.Sub(start) <= limit; now = now.Add(pass) {
		for name, since := range given {
			n := nodes[name]
			if !n.Connected {
				continue
			}
			n.Update = &fleetv1.UpdateStatus{Version: spec.Release.Version, Phase: fleetv1.UpdateVerifying}
			switch age := now.Sub(since); {
			case breaks && old(index[name]) && age >= breaksIn:
				n.Update.Phase, n.Update.Message = fleetv1.UpdateRolledBack, "the kubelet stopped answering"
			case age >= pass:
				n.Update.Phase = fleetv1.UpdateUpdated
			}
			nodes[name] = n
		}
		status, assign, err := fleet.Plan(r, nodes, now)
		if err != nil {
			return out, nil, err
		}
		r.Status = status
		for _, name := range assign {
			n := nodes[name]
			release := spec.Release
			n.Release, n.Rollout = &release, r.Name
			nodes[name], given[name] = n, now
			if n.Connected {
				out.got++
			}
		}
		if status.Message != out.message {
			rows = append(rows, []string{now.Sub(start).String(), status.Phase, status.Wave, fmt.Sprint(out.got), status.Message})
		}
		out.phase, out.message, out.took = status.Phase, status.Message, now.Sub(start)
		if status.Phase == fleetv1.RolloutComplete || status.Phase == fleetv1.RolloutStopped {
			break
		}
	}
	for _, n := range nodes {
		if n.Update != nil && n.Update.Phase == fleetv1.UpdateUpdated {
			out.updated++
		}
	}
	return out, rows, nil
}

func (w *waves) do(r request) answer {
	switch r.Op {
	case "start", "reset":
		*w = waves{}
		return answer{Text: rollout}
	case "check":
		return answer{Missing: w.missing()}
	}
	*w = waves{}
	var f fleetv1.FleetRollout
	if err := read(r.Text, &f); err != nil {
		return answer{Problem: err.Error()}
	}
	if f.Spec.Selector != nil || f.Spec.Paused || len(f.Spec.MaintenanceWindows) > 0 {
		return answer{Problem: "this lab has all stores in one rollout: leave selector, paused and maintenanceWindows out"}
	}
	spec := f.Spec
	head := []string{"After", "Phase", "Wave", "Stores with the release", "Message"}
	var tables []table
	for _, release := range []struct {
		version string
		breaks  bool
		into    **run
	}{{"2.4.0", true, &w.bad}, {"2.4.1", false, &w.good}} {
		spec.Release.Version = release.version
		result, rows, err := simulate(spec, release.breaks)
		if err != nil {
			return answer{Problem: err.Error()}
		}
		*release.into = &result
		title := release.version + ", which stops working on the older stores after an hour and a half"
		if !release.breaks {
			title = release.version + ", with the mistake corrected"
		}
		tables = append(tables, table{title, head, rows})
	}
	return answer{Tables: tables}
}

func (w *waves) missing() string {
	switch {
	case w.bad == nil:
		return "Run the rollout first."
	case w.bad.phase != fleetv1.RolloutStopped && w.bad.phase != fleetv1.RolloutComplete:
		return fmt.Sprintf("After three days 2.4.0 is still under way: %s.", w.bad.message)
	case w.bad.got > mostBroken:
		return fmt.Sprintf("2.4.0 reached %d stores before anybody noticed. Four are the most the company can repair in a day.", w.bad.got)
	case w.bad.phase != fleetv1.RolloutStopped:
		return "2.4.0 was not stopped, although stores went back from it."
	case w.good.phase != fleetv1.RolloutComplete:
		return fmt.Sprintf("2.4.1 did not arrive in three days: %s.", w.good.message)
	}
	return ""
}

