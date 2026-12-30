package main

import (
	"fmt"
	"time"

	devv1 "github.com/kuberoot-dev/kuberoot/pkg/apis/devices/v1alpha1"
	"github.com/kuberoot-dev/kuberoot/pkg/devices"
)

// signals is the lab about a route that speaks up once. Decoding of the
// registers, the condition and the message are the iot distribution's; the
// pump's day is made up.
type signals struct {
	sent []int // which readings went out
	ran  bool
}

const pumpRoute = `apiVersion: devices.kuberoot.dev/v1alpha1
kind: Route
metadata:
  name: pump-overheats
spec:
  device: pump
  points: [temperature]
  when: temperature > 60
  to:
    mqtt: {broker: "tcp://10.0.0.5:1883", topic: plant/pump/alarm}
`

var pumpPoints = []devv1.Point{
	{Name: "temperature", Register: 0, Type: "int16", Scale: "0.1", Unit: "°C"},
	{Name: "running", Kind: "coil", Register: 0},
}

// day is what the pump's registers held, reading by reading. The pump
// overheats at two of them.
var day = []struct {
	at      string
	raw     int16
	running bool
	what    string
}{
	{"06:00", 215, false, "cold, stopped"},
	{"07:00", 640, true, "warm, as it should be"},
	{"08:00", 712, true, "warm"},
	{"09:00", 861, true, "overheats"},
	{"09:10", 874, true, "still too hot"},
	{"09:20", 902, false, "stopped; the heat spreads"},
	{"10:00", 580, false, "cools down"},
	{"11:00", 698, true, "runs again"},
	{"13:00", 32767, true, "the sensor's wire is broken"},
	{"13:20", 705, true, "the wire is repaired"},
	{"15:00", 846, true, "overheats again"},
	{"15:10", 688, true, "cools down"},
	{"18:00", 822, false, "stopped; washed with hot water"},
}

var overheats = map[int]bool{3: true, 10: true}

func (s *signals) do(r request) answer {
	switch r.Op {
	case "start", "reset":
		*s = signals{}
		a := s.show(nil)
		a.Text = pumpRoute
		return a
	case "check":
		return answer{Missing: s.missing()}
	}
	*s = signals{}
	var route devv1.Route
	if err := read(r.Text, &route); err != nil {
		return answer{Problem: err.Error()}
	}
	if route.Spec.Device != "pump" {
		return answer{Problem: fmt.Sprintf("there is no device %q, only pump", route.Spec.Device)}
	}
	condition, err := devices.Compile(route.Spec.When, pumpPoints)
	if err != nil {
		return answer{Problem: "when: " + err.Error()}
	}
	var edge devices.Edge
	var messages []string
	for i, d := range day {
		reading := devices.Reading{}
		for _, p := range pumpPoints {
			v, err := devices.Decode(p, []uint16{uint16(d.raw)}, d.running)
			if err != nil {
				return answer{Problem: err.Error()}
			}
			reading[p.Name] = v
		}
		send, err := edge.Send(condition, pumpPoints, reading)
		if err != nil {
			return answer{Problem: "when: " + err.Error()}
		}
		if send {
			at, _ := time.Parse("2006-01-02 15:04", "2026-12-01 "+d.at)
			s.sent = append(s.sent, i)
			messages = append(messages, string(devices.Message("pump", route.Spec, pumpPoints, reading, at)))
		}
	}
	s.ran = true
	return s.show(messages)
}

func (s *signals) show(messages []string) answer {
	sent := map[int]bool{}
	for _, i := range s.sent {
		sent[i] = true
	}
	t := table{Title: "The pump's day", Head: []string{"Time", "temperature", "running", "What happened", "Message"}}
	for i, d := range day {
		temperature, _ := devices.Decode(pumpPoints[0], []uint16{uint16(d.raw)}, false)
		message := ""
		if sent[i] {
			message = "sent"
		}
		t.Rows = append(t.Rows, []string{d.at, fmt.Sprint(temperature), fmt.Sprint(d.running), d.what, message})
	}
	return answer{Tables: []table{t}, Lines: messages}
}

func (s *signals) missing() string {
	if !s.ran {
		return "Run the day with your route first."
	}
	sent := map[int]bool{}
	for _, i := range s.sent {
		sent[i] = true
		if !overheats[i] {
			return fmt.Sprintf("At %s a message went out, and the pump had not just overheated: %s.", day[i].at, day[i].what)
		}
	}
	for i := range day {
		if overheats[i] && !sent[i] {
			return fmt.Sprintf("At %s the pump overheated, and nobody was told.", day[i].at)
		}
	}
	return ""
}
