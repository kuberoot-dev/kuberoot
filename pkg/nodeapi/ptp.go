package nodeapi

import (
	"context"
	"fmt"
	"time"

	apierrors "k8s.io/apimachinery/pkg/api/errors"
	metainternalversion "k8s.io/apimachinery/pkg/apis/meta/internalversion"
	metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"
	"k8s.io/apimachinery/pkg/runtime"
	"k8s.io/apimachinery/pkg/types"
	"k8s.io/apimachinery/pkg/watch"
	"k8s.io/apiserver/pkg/registry/rest"

	"github.com/kuberoot-dev/kuberoot/pkg/apis/node"
	"github.com/kuberoot-dev/kuberoot/pkg/ptp"
)

// ptpHost is the node's PTP clocks, kept on disk, made to match their
// specs and observed every few seconds.
type ptpHost struct {
	*objects
	clocks *ptp.Clocks
}

func newPTPHost() *ptpHost {
	return &ptpHost{objects: newObjects(), clocks: &ptp.Clocks{}}
}

// run applies and observes every clock, each on its own, until ctx ends.
func (h *ptpHost) run(ctx context.Context) {
	for {
		for _, n := range h.clocks.Names() {
			h.async("ptpclock/"+n, func() error {
				s, err := h.clocks.Load(n)
				if err != nil {
					return err
				}
				err = h.clocks.Apply(n, s)
				h.clocks.Observe(ctx, n, s)
				return err
			})
		}
		select {
		case <-ctx.Done():
			return
		case <-h.poke:
		case <-time.After(10 * time.Second):
		}
	}
}

// ptpClockStorage serves the node's PTP clocks.
type ptpClockStorage struct{ h *ptpHost }

var (
	_ rest.Creater         = ptpClockStorage{}
	_ rest.Updater         = ptpClockStorage{}
	_ rest.GracefulDeleter = ptpClockStorage{}
)

func (ptpClockStorage) New() runtime.Object     { return &node.PTPClock{} }
func (ptpClockStorage) NewList() runtime.Object { return &node.PTPClockList{} }
func (ptpClockStorage) Destroy()                {}
func (ptpClockStorage) NamespaceScoped() bool   { return false }
func (ptpClockStorage) GetSingularName() string { return "ptpclock" }

func (s ptpClockStorage) object(name string) (*node.PTPClock, error) {
	spec, err := s.h.clocks.Load(name)
	if err != nil {
		return nil, apierrors.NewNotFound(node.Resource("ptpclocks"), name)
	}
	c := &node.PTPClock{ObjectMeta: metav1.ObjectMeta{Name: name, UID: types.UID(string(nodeUID()) + "-ptpclock-" + name)},
		Spec: spec, Status: s.h.clocks.Status(name, spec)}
	if e := s.h.errOf("ptpclock/" + name); e != "" {
		c.Status.Phase, c.Status.Message = "Failed", e
	}
	c.ResourceVersion = resourceVersion(c.Spec, c.Status)
	return c, nil
}

func (s ptpClockStorage) Get(_ context.Context, name string, _ *metav1.GetOptions) (runtime.Object, error) {
	return s.object(name)
}

func (s ptpClockStorage) List(context.Context, *metainternalversion.ListOptions) (runtime.Object, error) {
	list := &node.PTPClockList{}
	for _, n := range s.h.clocks.Names() {
		if c, err := s.object(n); err == nil {
			list.Items = append(list.Items, *c)
		}
	}
	return list, nil
}

func (s ptpClockStorage) snapshot(context.Context) (map[string]runtime.Object, error) {
	out := map[string]runtime.Object{}
	for _, n := range s.h.clocks.Names() {
		if c, err := s.object(n); err == nil {
			out[n] = c
		}
	}
	return out, nil
}

func (s ptpClockStorage) Watch(ctx context.Context, opts *metainternalversion.ListOptions) (watch.Interface, error) {
	return pollWatch(ctx, opts, s.New, s.snapshot), nil
}

func (s ptpClockStorage) valid(name string, spec node.PTPClockSpec) error {
	if err := ptp.Validate(spec); err != nil {
		return apierrors.NewBadRequest(err.Error())
	}
	if other := s.h.clocks.InterfaceTaken(name, spec.Interface); other != "" {
		return apierrors.NewBadRequest(fmt.Sprintf("interface %s already has the clock %s", spec.Interface, other))
	}
	return nil
}

func (s ptpClockStorage) Create(_ context.Context, obj runtime.Object, _ rest.ValidateObjectFunc, _ *metav1.CreateOptions) (runtime.Object, error) {
	c := obj.(*node.PTPClock)
	if c.Name == "" {
		return nil, apierrors.NewBadRequest("a PTP clock needs a name")
	}
	if err := s.valid(c.Name, c.Spec); err != nil {
		return nil, err
	}
	if _, err := s.h.clocks.Load(c.Name); err == nil {
		return nil, apierrors.NewAlreadyExists(node.Resource("ptpclocks"), c.Name)
	}
	if err := s.h.clocks.Save(c.Name, c.Spec); err != nil {
		return nil, apierrors.NewInternalError(err)
	}
	s.h.changed()
	return s.object(c.Name)
}

func (s ptpClockStorage) Update(ctx context.Context, name string, objInfo rest.UpdatedObjectInfo,
	_ rest.ValidateObjectFunc, _ rest.ValidateObjectUpdateFunc, _ bool, _ *metav1.UpdateOptions) (runtime.Object, bool, error) {
	current, err := s.object(name)
	if err != nil {
		return nil, false, err
	}
	updated, err := objInfo.UpdatedObject(ctx, current)
	if err != nil {
		return nil, false, err
	}
	spec := updated.(*node.PTPClock).Spec
	if err := s.valid(name, spec); err != nil {
		return nil, false, err
	}
	if err := s.h.clocks.Save(name, spec); err != nil {
		return nil, false, apierrors.NewInternalError(err)
	}
	s.h.changed()
	obj, err := s.object(name)
	return obj, false, err
}

func (s ptpClockStorage) Delete(_ context.Context, name string, _ rest.ValidateObjectFunc, _ *metav1.DeleteOptions) (runtime.Object, bool, error) {
	obj, err := s.object(name)
	if err != nil {
		return nil, false, err
	}
	l := s.h.lock("ptpclock/" + name)
	l.Lock()
	defer l.Unlock()
	if err := s.h.clocks.Delete(name); err != nil {
		return nil, false, apierrors.NewInternalError(err)
	}
	s.h.setErr("ptpclock/"+name, nil)
	return obj, true, nil
}

func (ptpClockStorage) ConvertToTable(_ context.Context, obj runtime.Object, _ runtime.Object) (*metav1.Table, error) {
	var items []runtime.Object
	switch o := obj.(type) {
	case *node.PTPClock:
		items = []runtime.Object{o}
	case *node.PTPClockList:
		for i := range o.Items {
			items = append(items, &o.Items[i])
		}
	}
	return table([]metav1.TableColumnDefinition{col("Name", "name"), col("Interface", ""), col("Phase", ""), col("Port", ""),
		col("Offset", ""), col("Delay", ""), col("Grandmaster", ""), col("PHC", ""), col("Message", "")},
		items, func(o runtime.Object) []any {
			c := o.(*node.PTPClock)
			return []any{c.Name, c.Spec.Interface, c.Status.Phase, c.Status.PortState,
				fmt.Sprintf("%dns", c.Status.OffsetNanoseconds), fmt.Sprintf("%dns", c.Status.MeanPathDelayNanoseconds),
				c.Status.GrandmasterIdentity, c.Status.PHC, c.Status.Message}
		}), nil
}

// ptpClockLog serves the output of a clock's ptp4l, as text.
type ptpClockLog struct{ h *ptpHost }

func (ptpClockLog) New() runtime.Object { return &node.PTPClock{} }
func (ptpClockLog) Destroy()            {}

func (l ptpClockLog) Get(_ context.Context, name string, _ *metav1.GetOptions) (runtime.Object, error) {
	if _, err := l.h.clocks.Load(name); err != nil {
		return nil, apierrors.NewNotFound(node.Resource("ptpclocks"), name)
	}
	return &logStream{path: ptp.LogFile(name, "ptp4l")}, nil
}
