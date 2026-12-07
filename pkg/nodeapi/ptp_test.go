package nodeapi

import (
	"context"
	"path/filepath"
	"strings"
	"testing"

	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"

	"github.com/kuberoot-dev/kuberoot/pkg/apis/node"
	"github.com/kuberoot-dev/kuberoot/pkg/ptp"
)

func TestPTPClocksStorage(t *testing.T) {
	dir := t.TempDir()
	ptp.StateDir, ptp.RunDir, ptp.LogDir = filepath.Join(dir, "state"), filepath.Join(dir, "run"), filepath.Join(dir, "log")
	st := ptpClockStorage{newPTPHost()}
	ctx := context.Background()
	mk := func(name string, spec node.PTPClockSpec) error {
		_, err := st.Create(ctx, &node.PTPClock{ObjectMeta: metav1.ObjectMeta{Name: name}, Spec: spec}, nil, nil)
		return err
	}
	if err := mk("plant", node.PTPClockSpec{Interface: "eth1", Timestamping: "software"}); err != nil {
		t.Fatal(err)
	}
	if err := mk("again", node.PTPClockSpec{Interface: "eth1", Timestamping: "software"}); err == nil || !strings.Contains(err.Error(), "plant") {
		t.Fatalf("a second clock on eth1: %v", err)
	}
	if err := mk("bad", node.PTPClockSpec{Interface: "eth2", Transport: "IPX"}); err == nil {
		t.Fatal("an unknown transport passed")
	}
	obj, err := st.Get(ctx, "plant", nil)
	if err != nil {
		t.Fatal(err)
	}
	if c := obj.(*node.PTPClock); c.Status.Phase != "Starting" || c.Spec.Interface != "eth1" {
		t.Fatalf("a clock not yet applied: %+v", c)
	}
	list, _ := st.List(ctx, nil)
	if n := len(list.(*node.PTPClockList).Items); n != 1 {
		t.Fatalf("%d clocks listed", n)
	}
	if _, _, err := st.Delete(ctx, "plant", nil, nil); err != nil {
		t.Fatal(err)
	}
	if _, err := st.Get(ctx, "plant", nil); err == nil {
		t.Fatal("a deleted clock is still there")
	}
}
