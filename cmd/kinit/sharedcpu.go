package main

import (
	"fmt"
	"os"
	"path/filepath"
)

// With the kubelet's strict-cpu-reservation, pods that do not hold whole
// CPUs (Burstable, BestEffort, Guaranteed with part of a CPU) run only on
// the CPUs outside reservedSystemCPUs that no pod holds whole: the shared
// pool. The kubelet hands out the whole CPUs from that same pool and does
// not keep one back, so pods asking for whole CPUs can take every one of
// them. The others are then left without a CPU, and at its next restart the
// kubelet refuses its own records, an empty shared pool beside whole-CPU
// assignments ("default cpuset cannot be empty"), until the node reboots.
//
// A static pod of the node, sharedCPUPod, requests a thousandth of a CPU.
// The scheduler and the kubelet count requests against the node's
// allocatable CPUs, and whole CPUs come only out of what is left, so with
// it in place Guaranteed pods can hold at most all but one of those CPUs:
// one stays in the shared pool. A pod that would take the last one is
// refused with Insufficient cpu by the scheduler, or OutOfcpu by the
// kubelet when it names the node itself. It starts with the kubelet,
// before any other pod, and is node-critical, so the kubelet makes room for
// it on admission rather than leave it out.

// staticPodDir is where the kubelet reads the node's static pods.
const staticPodDir = kubeDir + "/manifests"

// sharedCPUPodFile is the keeper's manifest.
const sharedCPUPodFile = "kuberoot-shared-cpu.yaml"

// containerdSandboxImage is containerd's own pause image, which every pod
// sandbox runs, so the keeper needs no image of its own.
const containerdSandboxImage = "registry.k8s.io/pause:3.10.2"

const sharedCPUPod = `apiVersion: v1
kind: Pod
metadata:
  name: kuberoot-shared-cpu
  namespace: kube-system
  labels: {app.kubernetes.io/name: kuberoot-shared-cpu}
spec:
  priorityClassName: system-node-critical
  hostNetwork: true
  automountServiceAccountToken: false
  containers:
  - name: keep
    image: %s
    imagePullPolicy: IfNotPresent
    resources:
      requests: {cpu: 1m, memory: 4Mi}
    securityContext:
      allowPrivilegeEscalation: false
      readOnlyRootFilesystem: true
      runAsNonRoot: true
      runAsUser: 65534
      capabilities: {drop: [ALL]}
`

// strictCPUReservation tells whether the distribution's kubelet keeps every
// pod off reservedSystemCPUs.
func strictCPUReservation(kubelet map[string]any) bool {
	opts, _ := kubelet["cpuManagerPolicyOptions"].(map[string]any)
	return kubelet["cpuManagerPolicy"] == "static" && fmt.Sprint(opts["strict-cpu-reservation"]) == "true"
}

// sharedCPUKeeper gives the kubelet the keeper when its CPU manager is
// strict: the fields to add to its configuration, and the manifest to write
// (empty when the keeper must go).
func sharedCPUKeeper(kubelet map[string]any, sandboxImage string) (extra map[string]any, dir, manifest string) {
	dir = staticPodDir
	if d, ok := kubelet["staticPodPath"].(string); ok && d != "" {
		dir = d
	}
	if !strictCPUReservation(kubelet) {
		return nil, dir, ""
	}
	if sandboxImage == "" {
		sandboxImage = containerdSandboxImage
	}
	return map[string]any{"staticPodPath": dir}, dir, fmt.Sprintf(sharedCPUPod, sandboxImage)
}

// writeSharedCPUKeeper writes the keeper's manifest, or removes it when the
// kubelet no longer needs it.
func writeSharedCPUKeeper(dir, manifest string) error {
	path := filepath.Join(dir, sharedCPUPodFile)
	if manifest == "" {
		if err := os.Remove(path); err != nil && !os.IsNotExist(err) {
			return err
		}
		return nil
	}
	return writeFiles(map[string]string{path: manifest})
}
