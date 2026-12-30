// The engine of the browser labs: kuberoot's and kubepkg's own code behind a
// small set of simulated machines, devices and clocks.
package main

import (
	"encoding/json"
	"fmt"
	"strings"

	"sigs.k8s.io/yaml"
)

// request is what a page asks: an operation of a lab, on the text of its
// editor or on one of its machines.
type request struct {
	Lab  string `json:"lab"`
	Op   string `json:"op"`
	Text string `json:"text"`
	Node int    `json:"node"`
}

// table is a part of the answer the page shows.
type table struct {
	Title string     `json:"title"`
	Head  []string   `json:"head"`
	Rows  [][]string `json:"rows"`
}

// answer is the state of a lab after an operation.
type answer struct {
	Text   string   `json:"text,omitempty"`   // what the editor starts with
	Tables []table  `json:"tables,omitempty"` // what happened
	Lines  []string `json:"lines,omitempty"`  // a log or a generated file
	// Problem is a mistake in the learner's text: nothing ran.
	Problem string `json:"problem,omitempty"`
	// Missing is what the check still asks for; empty when the lab is done.
	Missing string `json:"missing,omitempty"`
}

// lab is one exercise. do answers "start", its own operations and "check".
type lab interface {
	do(r request) answer
}

type bench struct{ labs map[string]lab }

func newBench() *bench {
	return &bench{map[string]lab{
		"machines": newMachines(), "packages": &packages{}, "signals": &signals{}, "waves": &waves{}, "firewall": &firewall{},
	}}
}

func (b *bench) answer(raw string) (string, error) {
	var r request
	if err := json.Unmarshal([]byte(raw), &r); err != nil {
		return "", err
	}
	l, ok := b.labs[r.Lab]
	if !ok {
		return "", fmt.Errorf("there is no lab %q", r.Lab)
	}
	out, err := json.Marshal(l.do(r))
	return string(out), err
}

// documents splits a YAML file at its --- lines.
func documents(text string) []string {
	var out []string
	for _, d := range strings.Split("\n"+text, "\n---") {
		if strings.TrimSpace(d) != "" {
			out = append(out, d)
		}
	}
	return out
}

// read parses one YAML document; a field its type does not have is a mistake,
// as it is for kubectl.
func read(text string, into any) error {
	if err := yaml.UnmarshalStrict([]byte(text), into); err != nil {
		return fmt.Errorf("the file has a mistake: %s", strings.TrimPrefix(err.Error(), "error unmarshaling JSON: "))
	}
	return nil
}
