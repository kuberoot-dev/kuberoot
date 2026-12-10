# rt field tests

The stand and the first tests of the field suite for the `rt` distribution:
how late a node wakes a real-time task, and what a control loop in a pod
sees, on kuberoot rt and on the products people use for the same job.
Everything runs in QEMU guests inside one Linux pod with KVM (`pod.json`,
`pvc.json`); nothing runs on a workstation. The test plan and the limits of
measuring latency in virtual machines on a shared host are in the article
repository (test-suites/rt.md, research/rt-scenarios.md).

## Stand

- `pod.json`: a Guaranteed pod (requests = limits, 10 whole CPUs), so the
  kubelet's static CPU manager gives it cores of its own and no CFS quota.
  `lib.sh` pins the VMs on them (`pin_layout`, `pin_vcpus`): QEMU threads on
  a housekeeping core, the DUT's vCPUs 2 and 3 alone on a physical core
  each (sibling idle), vCPUs 0-1 on another core, the 2-vCPU plant's loop on
  a core of its own. VMs run with `-overcommit cpu-pm=on`: a halted vCPU
  keeps its core instead of letting the host idle it in C2.
  `floor.sh` measures the stand's noise floor alone.
- `podsetup.sh` (copied to `/work/podsetup.sh`; the pod runs it on start)
  installs QEMU, OVMF, asciinema, agg, rt-tests (cyclictest, hackbench),
  rtla, stress-ng, iperf3, fio, Go and kubectl. Package caches live on the
  volume.
- `lib.sh`: the VM roles and their shape, clones of golden disks, SSH into
  Linux guests, the pod's CFS throttling counters (`pod_cpustat`), the
  noise probe and the results file.
  - DUT: 4 vCPU (0–1 housekeeping, 2–3 real-time), 6 GiB, UEFI, virtio disk
    with `cache=none`, `-cpu host`. eth0 is QEMU user networking (SSH,
    node API, Kubernetes API, the stand's registry at 10.0.2.2:5000), eth1
    a socket-multicast L2 segment to the plant (DUT 10.79.0.11/24).
  - plant: 1 vCPU, 1 GiB, a clone of the null image (10.79.0.2/24).
  - null: the null image with the DUT's shape and no eth1, for the noise
    floor.
  - Every run boots a fresh copy-on-write clone of a golden disk.
- `fetch-images.sh` downloads the competitors' images and checks them
  against the publishers' checksums.
- `build-kuberoot.sh` builds kuberoot rt from a commit, step by step as
  `hack/e2e/build-image.sh` does, in the pod (the root filesystem step in an
  Alpine chroot, because the pod has no Docker).
- `build-probe.sh` builds the measurement image `10.0.2.2:5000/rt-probe:v1`
  (static busybox, cyclictest 2.11, `p1`, `rtcheck`), packed by
  `probe-image.py` and served read-only by `registry.py`, so runs pull
  nothing from the internet. The golden images already hold it.

## Products

Each product gets kuberoot rt's kernel arguments (`nohz_full=2-3
rcu_nocbs=2-3 isolcpus=managed_irq,2-3 irqaffinity=0-1 skew_tick=1`, no
`isolcpus=domain`), its kubelet settings (static CPU manager with
`full-pcpus-only` and `strict-cpu-reservation`, `reservedSystemCPUs:
0-1`, Static memory manager with 1124Mi reserved, `single-numa-node`
topology manager) and its sysctls (`sched_rt_runtime_us=950000`,
`timer_migration=0`, `watchdog=0`). Package timers and automatic updates are
off on the general-purpose systems, as kuberoot has none.

| Product | Prepared by | Notes |
|---|---|---|
| `kuberoot` | `prepare-kuberoot.sh` | the build of `build-kuberoot.sh`, installed with the node API's `Installation` |
| `ubuntu` | `prepare-linux.sh ubuntu` (`products/ubuntu.sh`) | Ubuntu 26.04, `ubuntu-realtime`, Canonical Kubernetes (`k8s` snap) |
| `debian` | `prepare-linux.sh debian` (`products/debian.sh`) | Debian 13, `linux-image-rt-amd64`, k3s |
| `centos` | `prepare-linux.sh centos` (`products/centos.sh`) | CentOS Stream 10, `kernel-rt`, kubeadm, containerd/runc/CNI at kuberoot's versions |
| `talos` | `prepare-talos.sh` | Talos Linux with `preempt=full`: the kernel without PREEMPT_RT, as a control |
| `null` | `prepare-linux.sh null` (`products/null.sh`) | Debian 13 RT without Kubernetes: the plant and the noise floor |

`prepare-all.sh` prepares them in turn; they share the DUT's forwarded
ports, so one at a time.

## Tests

- `rt-b0-preflight.sh <product>`: RT-B0. The round's noise floor on the null
  VM (`rtla osnoise` and cyclictest, 5 minutes each, with the pod's
  throttling), then on the DUT: the settings, read by the same privileged
  inspector pod (`inspect.sh`) on every product, kuberoot included, and the
  kubelet's `/configz`; whether a Guaranteed pod with CAP_SYS_NICE may use
  SCHED_FIFO (`rtcheck`); cyclictest for 5 minutes from a Guaranteed pod on
  two whole CPUs with the arguments of kuberoot's `LatencyTest`.
  `b0-record.py` writes the results line: pass when the settings match the
  declared configuration and FIFO is allowed; latency is recorded, not
  judged.
- `p1-check.sh <product> [rate] [seconds]`: P1, the cart-pole over UDP
  (`p1/p1.c`). The plant VM integrates the physics and sends a sensor frame
  every period; the controller answers from a Guaranteed pod on one whole
  CPU (host network, SCHED_FIFO 80, memory locked). The plant counts late
  answers, the longest run of them, watchdog trips (force off after 20 ms
  without an answer) and falls, and checks its own wake-ups: a run in which
  the plant itself woke late is marked invalid.

Results: one JSON line per run in `/work/field-rt/results/rt.jsonl`
(test, product, versions, round and order, VM shape, load and fault,
samples, per-CPU min/avg/p99/p99.99/max in µs, misses, longest miss run,
falls, the pod's throttling during the run and the floor of the round,
pass/fail with the reason, the evidence directory).

## What the numbers mean here

The guests share a host with other workloads, their vCPUs are threads of a
pod with a CFS quota of 6 CPUs and are not pinned. Absolute latencies are
those of this stand, not of the products on hardware; only rankings on
identical VMs, effects against the same node's baseline and functional
results are claimed. A run during which the pod was throttled is kept and
flagged (`quota_throttled`).
