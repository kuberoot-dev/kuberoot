# kuberoot

[Русская версия](README.ru.md)

kuberoot builds Kubernetes distributions that boot straight on hardware. Each one is a single image with its own Linux kernel, a small init that brings up Kubernetes, and a node that is managed through the Kubernetes API itself: there is no SSH, no shell and no separate node tool, `kubectl` reaches the node. Most distributions install everything above the base as a [kubepkg](https://github.com/kuberoot-dev/kubepkg) package, so a distribution is a base plus a meta package, the way a Linux distribution is a kernel plus packages.

The repository builds nine distributions: `edge`, a general-purpose cluster for one to a few nodes; [`slim`](#the-slim-profile), a low-memory riscv64 node for the in-browser trainer; `router`, Kubernetes without containers that runs a network router; `hypervisor`, virtual machines on KVM with their disks replicated between nodes, moved off a node that fails; `ai`, language models served as processes of the nodes behind one OpenAI-compatible endpoint, with new versions rolled out and back by the cluster; `rt`, a real-time controller whose pods get whole CPUs with no timer tick on a fully preemptible kernel; `iot`, a gateway with no containers that reads devices over Modbus and sends on what they say, its changes undone by themselves when they cut a device off; `observability`, a monitoring cluster outside what it watches, which reads servers' BMCs, switches, PDUs and probes of services natively and tells the outside world, by its heartbeats, that it still works; and `workstation`, people's desktops as virtual machines of the cluster, opened from a browser or an RDP client.

**[Install it](INSTALL.md)** in Cozystack, on any Kubernetes with KubeVirt, in a virtual machine or on bare hardware, or [try its code in your browser](https://kuberoot-dev.github.io/kuberoot/lab/) first.

> Status: experimental. The `edge` distribution passes the Kubernetes conformance suite (462 of 462 on a three-node cluster, Kubernetes 1.37.2), but the API of the node and the layout of the state may still change.

## Background

kuberoot puts into practice the essay [The Inevitable Future of Kubernetes: why the orchestrator should follow the path of Linux](https://blog.aenix.io/the-inevitable-future-of-kubernetes-why-the-orchestrator-should-follow-the-path-of-the-linux-367f49916712) by Timur Tukaev. Kubernetes has grown into a platform for everything, and every team that adopts it assembles its own; like Linux, it needs distributions built for particular needs. The essay was [discussed on r/kubernetes](https://www.reddit.com/r/kubernetes/comments/1hnb6fr/the_inevitable_future_of_kubernetes_why_the/), with a comment from Tim Hockin, and Matt Duggan answered it with a post of his own, [Kubernetes as a Distro](https://matduggan.com/kubernetes-as-a-distro/).

## What a node is

- **Kernel**: Linux 6.18 built for the distribution, with every driver built in, for amd64 and arm64 (and riscv64, for emulators: see below), the virtual hardware of KVM and Hyper-V (VMBus storage, network and video) included. The only modules a node loads are the ones its profile names (DRBD for replicated storage), signed with the build's key; after them, loading modules is switched off.
- **kinit**: PID 1. It mounts the read-only root and the state partition, brings up the network, issues the node's certificates and runs the services of the node's role: containerd, kubelet and kube-proxy everywhere, plus kine (the cluster store on SQLite), the API server, the controller manager and the scheduler on the control plane.
- **Node API**: every node serves `node.kuberoot.dev`, aggregated into the cluster API, so `kubectl get disks`, `kubectl get bootentries` or `kubectl create upgrade` act on a node. It works before a cluster exists, which is how a node is installed.
- **Pod network**: VXLAN between nodes, or plain routes on a flat network, or none, for a CNI package such as Cilium.
- **Container runtime**: containerd, or CRI-O for a distribution whose profile says `runtime: cri-o` and whose image carries it: CRI-O restores containers from checkpoints, which containerd's CRI does not.
- **Alternative builds**: a profile may offer a service in several builds (`alternatives`, each its own program and arguments). On its first boot a node picks one at random and keeps it, so the nodes of a cluster run a mix of them. With `switch`, a build that keeps crashing (an exit kinit did not ask for, within a minute of starting, `crashes` times within `within`) is replaced by the next one, at most once per boot and once per `cooldown`, and never while the booted slot is on probation: a failing release is rolled back to the other slot instead. `nodeservices` shows the build in `status.alternative`, and the node is labelled `alternative.kuberoot.dev/<service>=<build>`.
- **Packages**: the kubepkg operator runs on the control plane and installs the distribution's packages; the `edge` meta package and the platform packages live in [kubepkg-recipes](https://github.com/kuberoot-dev/kubepkg-recipes). The slim profile bundles its two add-ons directly and does not run the package operator.

## The router distribution

`router` keeps only the part of Kubernetes that holds and watches configuration: kine, the API server, a controller manager for garbage collection, and the node API. There is no kubelet, container runtime, kube-proxy or scheduler. The router's configuration is resources of `router.kuberoot.dev`, with RBAC, audit, watch and GitOps as for any resource, and `kuberoot-router` makes the node match them:

| Resource | What it configures |
|---|---|
| `Interface` | a link's addresses and MTU, or a VLAN on a parent link |
| `Route` | a static route |
| `NATRule` | masquerade behind an outgoing link, or a port forwarded to a host |
| `FirewallZone`, `FirewallRule` | zones of links, what may reach the router and what may cross between zones |
| `DHCPServer` | DHCP on a link, and a DNS cache for it |
| `BGPRouter`, `BGPPeer` | the router's AS and announced networks, and its BGP sessions |
| `Safeguard` | changes on trial, undone unless confirmed in time |

A home gateway, with a LAN on `eth1` behind the uplink `eth0`:

```yaml
apiVersion: router.kuberoot.dev/v1alpha1
kind: Interface
metadata: {name: lan}
spec: {link: eth1, addresses: [192.168.10.1/24]}
---
apiVersion: router.kuberoot.dev/v1alpha1
kind: NATRule
metadata: {name: out}
spec: {masquerade: {outLink: eth0, sources: [192.168.10.0/24]}}
---
apiVersion: router.kuberoot.dev/v1alpha1
kind: DHCPServer
metadata: {name: lan}
spec: {link: eth1, rangeStart: 192.168.10.100, rangeEnd: 192.168.10.199}
---
apiVersion: router.kuberoot.dev/v1alpha1
kind: FirewallZone
metadata: {name: wan}
spec: {links: [eth0], input: Drop, management: true}
---
apiVersion: router.kuberoot.dev/v1alpha1
kind: FirewallZone
metadata: {name: lan}
spec: {links: [eth1], input: Accept, forwardTo: [wan]}
```

Every resource reports in its status whether the node runs it and, if not, why; interfaces report their state, DHCP servers their leases, BGP peers their sessions. A DHCP server offers an address as soon as no lease holds it, without pinging it first, and tells clients apart by their hardware address, so hosts cloned with the same client identifier still get addresses of their own; hosts with fixed addresses belong outside the pool or in a static lease. `BGPRouter.status.routes` also shows a bounded snapshot of the kernel's main routing table (up to 256 next hops), including destination, gateway, link, metric and the actual route protocol; `routesTruncated` and `routesError` make incomplete observations explicit. Static `Route` resources use protocol 107; BIRD routes keep BIRD's protocol. The firewall filters only once a zone exists, and the router's API stays open on management zones whatever the rules say. The connection tracking table is sized from memory (the power of two nearest one entry per 8 KiB: 262144 on 2 GiB, where the kernel's own default is 65536), and the API and node API on management zones, like traffic on loopback, are not tracked at all, so forwarded sessions that fill the table do not lock administrators out. Another size is set with `net.netfilter.nf_conntrack_max` in the node's `OSConfig` (`spec.sysctls`), and the router leaves it alone. The node boots with the ruleset of its last confirmed configuration already loaded, before any interface has an address, so links no zone opens stay closed while the router's controller starts; a router that was never configured boots open. The router's controller then runs that confirmed configuration from disk as soon as it starts, without waiting for the API, so the node forwards even when the API server is slow to start or cannot start at all, for one when the disk holding its store is full; changes made through the API apply once it answers. With a `Safeguard`, every change runs on trial: unless `spec.confirm` names its revision in time, the router goes back to the last confirmed configuration, so a change that cuts the administrators off undoes itself.


A `BGPPeer` can restrict imports and exports with exact-prefix allow lists and
stop a session that exceeds an accepted-prefix limit:

```yaml
apiVersion: router.kuberoot.dev/v1alpha1
kind: BGPPeer
metadata: {name: customer}
spec:
  address: 198.18.0.2
  asn: 65001
  importPolicy:
    prefixes: [203.0.113.0/24]
  exportPolicy:
    prefixes: [192.0.2.0/24]
  maxPrefixes: 1000
```

The policies match exact canonical prefixes of the peer's address family;
`203.0.113.0/24` does not allow its more-specific routes or a default route.
An empty policy (`{}`) rejects everything. An omitted import policy retains
`BGPRouter.spec.import`, and global `import: None` still rejects imports.
Exports are restricted to local static announcements in
`BGPRouter.spec.announce`; an export policy cannot enable transit export.
`maxPrefixes` counts accepted routes and disables the session on overflow;
zero disables the limit. BIRD resets this limit when reconfigured or restarted.

For a router upgrade to check the data path, set
`Safeguard.spec.forwardingChecks` to up to eight HTTP(S) observer endpoints.
Each endpoint must return HTTP 200 only while its independent client-to-sink
probe forwards through this router. For example:

```yaml
apiVersion: router.kuberoot.dev/v1alpha1
kind: Safeguard
metadata: {name: default}
spec:
  confirmWithin: 60s
  forwardingChecks: [https://observer.example.net/router/site-1]
```

During boot probation all checks must succeed throughout the healthy window,
in addition to service and API readiness. Requests have a two-second timeout,
HTTPS certificates are verified, and redirects are rejected. Unavailable
observers prevent promotion; provision their reachability accordingly. With
no forwarding checks configured, the existing service/API-only assessment
remains in effect. These checks gate OS boot promotion, not configuration
confirmation. A local API readiness URL does not prove that packets forward.

Direct node API mutations also produce Kubernetes Metadata audit events on
`kuberoot-node` stderr, retained in its supervisor log and readable through
`nodeservices/log`. Events identify actor, object and response status without
recording request or response bodies.

## The hypervisor distribution

`hypervisor` runs virtual machines on KVM with cloud-hypervisor: no libvirt, and no pods. A machine is a resource of the cluster:

```yaml
apiVersion: vm.kuberoot.dev/v1alpha1
kind: VirtualMachine
metadata: {name: web}
spec:
  cpus: 2
  memory: 2Gi
  replicas: 3
  disk: {size: 20Gi, image: "https://example.org/images/debian-13-uefi.qcow2"}
```

`kuberoot-vmctl`, on the control plane, places the machine's disk on as many nodes as it has replicas and the machine on one of them. The disk is a DRBD volume: every write reaches the other nodes before it is done, and a node cut off from the majority stops writing. When the machine's node has been down for half a minute, the machine starts on another node holding its disk, with the same disk and address; the node that comes back catches up and drops its copy of the machine. Machines share one network across the nodes (a bridge on each, joined by VXLAN), with a gateway on the control plane for DHCP and the way out.

A running machine moves to another node alive when its `spec.node` changes to another of its replica nodes: the disk is writable on both for the moment of the move, the machine's memory is copied over while it runs, and it goes on there with the same disk and address, without a reboot. A move that does not finish in ten minutes, or loses a node on the way, is called off and the machine stays where it was; `status.failedMigration` names the node until `spec.node` changes again.

Each node serves its part through the node API: `volumes` (the disks on it, with their DRBD role and state), `machines` (the machines it runs) and `machines/console` (a machine's serial console). The kubelet stays for what the cluster knows of its nodes, their registration and heartbeat; no pods run.

## The ai distribution

`ai` is a cluster for inference and training: edge, pods and packages included, with a way of its own to serve language models that needs no pods and no container images. Each node runs llama-server, built into the image, as a process of its own. A model is a resource of the cluster:

```yaml
apiVersion: ai.kuberoot.dev/v1alpha1
kind: Model
metadata: {name: qwen}
spec:
  replicas: 3
  contextSize: 4096
  parallel: 2
  source:
    url: https://example.org/models/qwen2.5-0.5b-instruct-q4_k_m.gguf
    sha256: 74a4da8c9fdbcd15bd1f6d01d621410d31c6fc00986f5eb687824e7b93d7a9db
```

`kuberoot-aictl`, on the control plane, places the model on as many nodes as it has replicas. Each node downloads the weights, uses them only if they match their hash, and starts the server. The control plane serves every model at one OpenAI-compatible endpoint, port 8000: `/v1/models`, and `/v1/chat/completions` and the other `/v1` calls, routed by the model the request names to its ready replicas in turn, with streamed answers passed through as they come. The endpoint has no authentication of its own yet: it is meant for a network the cluster trusts.

A new `spec.source` is a new version. It goes to one node first; once it is ready there and answers a trial request, the other nodes take it one at a time, each after the one before serves it, so the model never loses more than one replica to the change. A version that fails to start on the first node, is not ready there in fifteen minutes, or does not answer, is rolled back: every node stays on the version before, and `status.failedVersion` keeps it from being tried again until `spec.source` changes. `status.previous` is the version before the current one; its weights stay on the nodes, and setting `spec.source` back to it rolls the model back at once.

Each node serves its part through the node API: `modelservers` (the models it serves, their phase and the weights they run) and `modelservers/log` (the server's output).

### GPUs and packages

The ai distribution is edge with pods and packages, so everything else for AI work comes as kubepkg packages: GPU sharing, queues, serving engines, training and vector databases, and ready-made combinations of them.

The NVIDIA driver is part of the image, not a container that installs it. The open kernel modules are built against kuberoot's kernel and signed with its key, the only modules it loads. The CUDA driver library, NVML, nvidia-smi and the GSP firmware come from the same driver release. A node with NVIDIA GPUs loads the driver at boot. kuberoot-node creates the device files and describes the GPUs to containerd as CDI devices (`nvidia.com/gpu=0`, `=all`), for a device plugin to hand them to pods, and OSConfig lists them in `status.gpus`; kuberoot-aictl labels such nodes `nvidia.com/gpu.present=true` for GPU packages to find them, and the NVIDIA CDI hook in the image refreshes a container's loader cache for the driver libraries it is given. A node without NVIDIA GPUs goes on without the driver. A Model can run on GPUs too: `spec.gpus` per replica places it only on nodes with as many free and runs it with every layer on the GPUs, served by the engine its source names: a llama-server built for CUDA (Turing to Hopper), published beside each release. An engine is fetched like the weights, by the nodes that run it, so the image stays small and the engine changes without the OS; a new engine is a new version of the model and rolls out like new weights. GPUs given to models are best kept from the device plugin's pods. The driver is shipped for amd64 only: an arm64 node reports no GPUs, so a Model that asks for them is not placed there, and its node API refuses a model server with GPUs, saying why.

### The operator agent

`kuberoot-agent` watches the cluster and asks a language model what to do about what it finds: nodes not ready, services of nodes restarting, model servers that fail, models short of replicas. The model is one the cluster serves, or any OpenAI-compatible endpoint. It never acts. It proposes a `Remedy`, one of five actions: restart a node's service, restart a model's server on a node, roll a model back to the version before, reboot a node, or escalate (change nothing and leave it to a person). The model picks only the action, held to the ones open for the problem by a JSON schema. What the action applies to comes from the problem, not from the model.

```yaml
apiVersion: ai.kuberoot.dev/v1alpha1
kind: Agent
metadata: {name: default}
spec:
  model: qwen
  autoApprove: []      # actions that run without a person, e.g. [RestartModelServer]
  maxPerHour: 4
```

A remedy runs once a person approves it (`kubectl patch remedy <name> --type merge -p '{"spec":{"approved":true}}'`), or at once if the Agent's `autoApprove` lists its action. `kuberoot-aictl` runs it, one a pass and no more than `maxPerHour`. It refuses, whoever approved it, to reboot the control plane or to reboot a node while another is down. The agent has an identity of its own: its role reads the cluster and creates remedies, and an admission policy keeps it from approving, changing or removing any. Remedies, with the agent's reason and the evidence it was shown, are the record of what it did and wanted to do.
## The rt distribution

`rt` is a real-time controller: a control loop runs in a pod and wakes on time. The kernel is fully preemptible (PREEMPT_RT). CPUs 0 and 1 keep the node's own work, its interrupts and RCU callbacks; from CPU 2 on, CPUs run with no timer tick while one task runs on them. The kubelet hands whole CPUs out of those to Guaranteed pods that ask for whole CPUs, with their memory from the NUMA node of their CPUs, so the loop has its CPUs to itself:

```yaml
apiVersion: v1
kind: Pod
metadata: {name: loop}
spec:
  containers:
  - name: loop
    image: registry.example.org/plant/loop:1.4
    command: [chrt, --fifo, "80", /loop]
    securityContext:
      capabilities: {add: [SYS_NICE]}
    resources:
      requests: {cpu: "1", memory: 256Mi}
      limits: {cpu: "1", memory: 256Mi}
```

A task with CAP_SYS_NICE runs at a real-time priority (SCHED_FIFO); real-time tasks may take a CPU whole, and the kernel's fair server keeps the node's own work running beside them.

CPUs 0 and 1 belong to the node alone (the kubelet's `strict-cpu-reservation`): pods of the Burstable and BestEffort classes, and Guaranteed pods that ask for part of a CPU, run on the CPUs past them that no pod holds whole, and the kubelet moves them off a CPU when it gives that CPU to a Guaranteed pod. So the kubelet, containerd and the node API keep their CPUs even when a pod spins at a real-time priority, including a loop that starts before the kubelet has moved it to its own CPUs. Those pods need at least one such CPU, and the kubelet does not keep one back on its own: had Guaranteed pods taken every CPU past the first two, the others would have nowhere to run, and the kubelet would refuse its own records at its next restart. So the node keeps one. kinit gives the kubelet a static pod, `kube-system/kuberoot-shared-cpu`, which requests a thousandth of a CPU; the scheduler and the kubelet count it, and whole CPUs come only out of what is left, so Guaranteed pods hold at most all but one of the CPUs past the first two. A pod that would take the last one stays pending with `Insufficient cpu`, or is refused with `OutOfcpu` when it names the node itself. On a node of four CPUs, that is one CPU for whole-CPU pods and one for the rest.

The node's own processes stay on CPUs 0 and 1 too. kinit keeps itself and every service it starts (containerd, the kubelet, the control plane and its datastore, the node API) in a cgroup limited to the kubelet's `reservedSystemCPUs`, so the scheduler never wakes them on a CPU that a pod holds whole. A LatencyTest runs cyclictest outside that cgroup, on the CPUs it measures.

A loop that must finish its work by a deadline, every period, asks for SCHED_DEADLINE instead: the kernel then reserves it a share of the CPU and runs it before anything else when its deadline comes first (earliest deadline first). The pod names the reservation in an annotation per container, `deadline.rt.kuberoot.dev/<container>`:

```yaml
apiVersion: v1
kind: Pod
metadata:
  name: loop
  annotations:
    deadline.rt.kuberoot.dev/loop: runtime=200us,deadline=1ms,period=1ms
spec:
  readinessGates:
  - conditionType: rt.kuberoot.dev/deadline
  containers:
  - name: loop
    image: registry.example.org/plant/loop:1.4
    resources:
      requests: {cpu: "1", memory: 256Mi}
      limits: {cpu: "1", memory: 256Mi}
```

The kernel admits a deadline task only if it may run on every CPU of its scheduling domain, and a pod's CPUs are a few of the node's. So `kuberoot-node` makes the container's CPUs a domain of their own, a cpuset partition, and then gives the container's first process the reservation; the process needs no privileges of its own, and its children run under the normal policy. The partition has its own deadline bandwidth: the kernel admits reservations on it up to 95% of each CPU, the 5% its fair server keeps for the node's own work included, and refuses what does not fit. Further threads of the container may ask for reservations of their own (`sched_setattr`, `chrt --deadline`, with CAP_SYS_NICE) within what is left. The CPUs return to the shared pool when the pod goes.

The outcome is the pod's condition `rt.kuberoot.dev/deadline`: true with the process, reservation and CPUs, or false with the reason and an event. Listed in `readinessGates`, it keeps the pod unready until the loop runs with its reservation. A pod that cannot have one is refused when it is made: the container must ask for whole CPUs, in a pod of the Guaranteed class, and the values are durations with runtime <= deadline <= period (deadline or period may be left out: each then equals the other).

Timer migration is off (`kernel.timer_migration=0`), so the timer a real-time task sleeps on fires on the task's own CPU instead of on CPU 0 or 1, from where the wake-up would have to cross CPUs. Timers that pods set on a CPU before it went to a real-time task do not stay there: since Linux 6.9 the kernel hands the timers of an idle or tickless CPU to a CPU that runs. A timer that falls due on the CPU of a loop spinning at a real-time priority is run by the CPU's `ktimers` thread, which has the lowest real-time priority, so it waits until the loop sleeps and the timer tick stays on meanwhile; a loop that sleeps every period, as control loops do, gives it the CPU.

A loop that keeps its buffers in huge pages asks for them as it asks for memory, `hugepages-2Mi` or `hugepages-1Gi` in its requests and limits; its memory then misses the TLB less and, once touched, never faults. The node reserves huge pages at boot, before the kubelet starts and counts them, and the pages are taken out of the node's memory whether pods use them or not. So the distribution reserves none, and a node sets its own, by page size, in its OSConfig; a change takes effect at the next boot, and `status.hugePages` shows what is reserved now:

```shell
kubectl patch osconfig plc-1 --type merge -p '{"spec":{"hugePages":{"2Mi":512,"1Gi":2}}}'
```

How late the node wakes a real-time task is a resource of the node API, `latencytests`: cyclictest runs a SCHED_FIFO thread on each CPU asked for, the CPUs without a timer tick by default, and the test reports per CPU and overall the least, mean and most latency and the 99th and 99.99th percentiles.

With `policy: deadline` the test measures deadline tasks: each CPU becomes a partition of its own for the test's length, with a thread that reserves `runtimeMicroseconds` (a tenth of the interval by default) every `intervalMicroseconds` and reports how late each period's job started. The test takes its CPUs whole, so it runs only on CPUs no pod holds.

```yaml
apiVersion: node.kuberoot.dev/v1alpha1
kind: LatencyTest
metadata: {name: baseline}
spec: {durationSeconds: 300}
```

A test that qualifies a node, before it takes real work or after an upgrade, runs for a day, as rt-tests and OpenShift's latency tests advise (12 to 24 hours under a load like the production one), and says whether the node met a limit: with `maxLatencyMicroseconds` set, a test that saw a later wake-up on any CPU ends `Failed`, keeps its results, and lists those CPUs in `status.overLimitCPUs`. A rollout can wait for the phase. A test runs for at most a week, and tests run one at a time, in the order they were made. It measures five minutes at a time and adds each stretch to its results, so the status shows the test so far while it runs (`status.measuredSeconds`), and a test that ends early keeps what it measured, marked `partial`: one stopped with `spec.stop: true` ends `Stopped`, unless it already broke its limit, and one the node was running when it restarted ends `Failed` and says how far it got. Only the stretch in progress when the node went down is lost.

```yaml
apiVersion: node.kuberoot.dev/v1alpha1
kind: LatencyTest
metadata: {name: qualify}
spec: {durationSeconds: 86400, maxLatencyMicroseconds: 50}
```

The interrupts of the node's devices go to CPUs 0 and 1 (`irqaffinity`), and so do the queues of multi-queue devices such as NVMe drives and network cards, which the kernel spreads over all CPUs itself and which cannot be moved by hand (`isolcpus=managed_irq`): a queue is served on a CPU of real-time work only when no CPU of the node's own is among those it was made for.

A controller that acts on a shared timeline, such as the motion of axes on several machines or samples taken at the same instant across a substation, needs its clock to agree with the others to the microsecond, which is what PTP (IEEE 1588) gives. The node API's `ptpclocks` run a PTP clock on a network interface: ptp4l keeps the network card's own hardware clock to the network's grandmaster, and phc2sys keeps the system clock to the card's. Both are processes of the node, not pods, and run on CPUs 0 and 1, so a loop spinning on the real-time CPUs does not take their time; `priority` runs them at a real-time priority among the node's own work. A clock only follows a grandmaster unless `grandmasterCapable` is set, and further ptp4l options go in `options`:

```yaml
apiVersion: node.kuberoot.dev/v1alpha1
kind: PTPClock
metadata: {name: plant}
spec:
  interface: enp1s0
  domain: 24
  transport: L2
  priority: 10
  options: {logSyncInterval: "-3"}
```

The clock's status is what ptp4l reports through its management socket: the port's state (`Synchronized` once it follows a grandmaster), the grandmaster's identity, the offset from it and the mean path delay, and phc2sys's last offset of the system clock; the subresource `ptpclocks/log` is ptp4l's output, as `modelservers/log` is a model server's. Hardware timestamping needs a card with a PTP hardware clock, and the rt kernel carries the drivers of the common ones: Intel I210/I350 (igb), I225/I226 (igc), 82599 and X5xx (ixgbe), X710 (i40e), E810 (ice, with its DDP package built into the kernel, without which the card has no hardware clock), the e1000e family, and NVIDIA ConnectX-4 and later (mlx5). A virtual machine's virtio-net card has no hardware clock: there `timestamping: software` makes ptp4l timestamp in the kernel and steer the system clock itself.

The distribution needs four CPUs or more. The kernel is built for it apart from the other distributions' (`distros/rt/kernel.config`); its CPU layout is part of the kernel's own command line on amd64; an arm64 kernel cannot add arguments to the boot loader's, so there the layout travels next to the kernel (`kernel.args`) and goes into its boot entries.

## The iot distribution

`iot` is a gateway: it reads devices on the plant floor and sends on what they say. Like the router, it is Kubernetes without containers. The node keeps its devices and routes in its own API server as `devices.kuberoot.dev` resources, and `kuberoot-devices`, a process of the node, does the work. There is no kubelet, container runtime, kube-proxy or scheduler. The node is its kernel, its init, the API server and one controller.

```yaml
apiVersion: devices.kuberoot.dev/v1alpha1
kind: Device
metadata: {name: press-7}
spec:
  protocol: modbus-tcp
  address: 10.0.5.20:502
  every: 1s
  points:
  - {name: temperature, kind: holding, register: 0, type: int16, scale: "0.1", unit: "C"}
  - {name: running, kind: coil, register: 0}
---
apiVersion: devices.kuberoot.dev/v1alpha1
kind: Route
metadata: {name: overheat}
spec:
  device: press-7
  points: [temperature]
  when: "running && temperature > 80"
  to:
    mqtt: {broker: "tcp://broker.plant:1883", topic: factory/press-7/alarm, qos: 1}
```

A Device is read on its schedule over one Modbus TCP connection, or over a serial line, or from an OPC UA server. Its status shows whether it answers, and its values (`kubectl get devices` lists them). A Route sends every reading to an MQTT topic, or, with `when`, a CEL expression over the device's points, only each time the expression becomes true. A route that keeps its device and condition across a change remembers whether the condition held, so a change does not send the same alarm twice.

Devices on an RS-485 line take `protocol: modbus-rtu`, the serial port as the address, and their own unit addresses. Devices on one port share it: the node opens the port once and they take turns on it, so their requests never interleave, and one that stops answering leaves the line working for the others. A line runs at one speed and framing, so devices that ask a port for different `serial` settings are refused. The kernel has the usual USB adapters (FTDI, CH34x, CP210x, PL2303) and CDC ACM devices.

```yaml
apiVersion: devices.kuberoot.dev/v1alpha1
kind: Device
metadata: {name: meter-3}
spec:
  protocol: modbus-rtu
  address: /dev/ttyUSB0
  unitID: 3
  serial: {baudRate: 19200, parity: even}   # 9600 8N1 when left out
  points:
  - {name: power, kind: input, register: 12, type: float32, unit: kW}
---
apiVersion: devices.kuberoot.dev/v1alpha1
kind: Device
metadata: {name: line-2}
spec:
  protocol: opc-ua
  address: opc.tcp://10.0.5.30:4840
  opcua: {securityPolicy: Basic256Sha256, subscribe: true}
  credentials: {name: line-2-opcua}   # tls.crt, tls.key, server.crt or ca.crt; username, password
  points:
  - {name: speed, nodeID: "ns=2;s=Line2.Speed", unit: "m/min"}
  - {name: jammed, nodeID: "ns=2;s=Line2.Jammed", type: bool}
```

An OPC UA device is read by node ID: every point in one request each period, or, with `subscribe`, the server reports changes, sampled each period, and the node keeps what it last sent. Values carry their own types; `type: bool` makes a route take one as true or false. With `Basic256Sha256` the node presents its certificate and key from the credentials (`tls.crt`, `tls.key`, an RSA key, with the application URI the certificate names) and trusts the server only by a pinned `server.crt` or a CA in `ca.crt`, or with `tls.insecureSkipVerify`. A username and password go when the credentials hold them. `hack/plc-sim` plays both: `plc-sim serve -rtu` serves its PLC over RTU framing on a TCP socket, which a VM's serial port can connect to, and `opcua_sim.py` is an OPC UA server on asyncua, an implementation other than the client's.

Changes run on trial under a Safeguard (`kind: Safeguard`, named `default`). A change that makes a device that was answering go silent, or a broker that was taking messages unreachable, is undone at once: the node goes back to the last confirmed configuration, keeps it across reboots, and marks the resources it does not run `RolledBack` with the reason. A change that runs its trial healthy becomes final by itself, or only by `spec.confirm` with `autoConfirm: false`.

Why without pods: a gateway does one job, close to the devices, often on small hardware and with nobody nearby. Here the protocol code, the configuration and the operating system are one image, upgraded together with A/B slots and rolled back together. The configuration is typed and checked when it is written. It goes through RBAC and audit, can be reviewed like code, and is undone by itself when it cuts a device off. On a test node the whole system took about 630 MiB, most of it the API server; `kuberoot-devices` took 35 MiB, and 42 MiB reading a Modbus device and an OPC UA server over Basic256Sha256.

## The observability distribution

`observability` is a monitoring cluster that stands outside what it watches, so it still sees and alerts when that is down. It is edge, with pods and packages: VictoriaMetrics, VictoriaLogs, alerting and Perses dashboards come from the `kuberoot-observability` meta package. What it watches beyond software are `devices.kuberoot.dev` resources, read by `kuberoot-devices` on the control plane with no exporters to run:

```yaml
apiVersion: devices.kuberoot.dev/v1alpha1
kind: Device
metadata: {name: bmc-a3-01}
spec:
  protocol: redfish
  address: https://10.0.9.11
  every: 30s
  tls: {insecureSkipVerify: true}
  credentials: {name: bmc-rack-a3}     # a Secret in kube-system: username, password
---
apiVersion: devices.kuberoot.dev/v1alpha1
kind: Device
metadata: {name: pdu-a3}
spec:
  protocol: snmp
  address: 10.0.9.20
  snmp: {version: "3"}
  credentials: {name: snmp-noc}        # username, authProtocol, authPassword, privProtocol, privPassword
  points:
  - {name: load, oid: 1.3.6.1.4.1.318.1.1.12.2.3.1.1.2.1, scale: "0.1", unit: A}
---
apiVersion: devices.kuberoot.dev/v1alpha1
kind: Device
metadata: {name: portal}
spec: {protocol: http, address: "https://portal.example.org/healthz", every: 15s}
---
apiVersion: devices.kuberoot.dev/v1alpha1
kind: Heartbeat
metadata: {name: outside}
spec:
  url: https://hc.example.org/ping/0b6f...
  every: 1m
  query:
    url: http://vmsingle-victoria-metrics.monitoring.svc:8428
    expr: max(time() - timestamp(kuberoot_device_up)) < 120
```

A BMC reports what it has: the daemon walks its Redfish systems, chassis and managers and names the values after them, as `temperature_cpu1_temp_celsius`, `fan_..._rpm`, `power_..._watts`, `psu_..._health` (0 OK, 1 warning, 2 critical) and the entries of its logs. An SNMP device reads the OIDs its points name, over version 2c or 3. A probe (`http`, `tcp`, `icmp`) measures `up`, `latency_seconds` and the HTTP `status`. A service that is down is a reading too. Every value is a Prometheus metric, `kuberoot_device_value{device,point}` with `kuberoot_device_up`, on the node's port 9790, behind the Service `kube-system/kuberoot-devices` that the daemon keeps on the node's address. The meta package scrapes it, shows it in a Perses dashboard (dashboards and datasources are `PersesDashboard` and `PersesGlobalDatasource` resources), and alerts on devices that stop answering and on health that turns critical. Changes run on trial under a Safeguard, as on iot: one that breaks a target that worked is undone.

The heartbeat is the dead man's switch: it calls a URL outside the cluster every period, and only while its query finds what it looks for, so a cluster that stopped collecting falls as silent as one that is down, and the outside service alerts. The meta package's `Watchdog` alert, always firing, serves the same end for the alerting chain when Alertmanager routes it to such a service.

## The workstation distribution

`workstation` keeps people's desktops in the cluster: VDI without Citrix or vCenter. It is the hypervisor distribution with workspaces on top. A workspace is a virtual machine with a desktop and a replicated disk. It keeps running when the laptop that opened it closes, and it moves between nodes like any machine: on a test cluster a desktop session held open through the gateway kept answering, its slowest frame under 10 ms, while the desktop moved alive to another node.

```yaml
apiVersion: workstation.kuberoot.dev/v1alpha1
kind: Workspace
metadata: {name: anna}
spec:
  owner: anna
  cpus: 2
  memory: 2Gi
  disk: 6Gi
```

`kuberoot-wsctl`, on the control plane, makes the workspace a VirtualMachine from a cloud image (Ubuntu 24.04 unless `spec.image` names another). The image's cloud-init installs the desktop at the first boot: the owner's account, Xfce, a VNC server that keeps the session running between connections, and xrdp for RDP clients. The workspace is `Provisioning` until its desktop answers, then `Ready`. Its status gives the address to open it at in a browser (`status.url`) and the one for an RDP client (`status.rdp`). The Secret `status.credentials` names holds the workspace's token and the owner's password.

The gateway is part of `kuberoot-wsctl`, a process of the control plane node, at `https://<node>:6080`. It serves noVNC and carries noVNC's WebSocket to the desktop's VNC server, which then asks for the owner's password. Each workspace also gets an RDP port of its own on the node, passed through to xrdp. cloud-hypervisor has no graphical console, so the desktop is served by the guest itself; the cluster gives the way in.

The gateway speaks only TLS; a plain HTTP request gets an error. Its certificate comes from the cluster's CA, for the node's name and address, unless a `kubernetes.io/tls` Secret `workstation/gateway-tls` gives one, which the gateway takes up within seconds.

Without single sign-on a browser is let in by the workspace's token in `status.url`. The Secret `workstation/gateway-oidc` turns sign-in with an OpenID provider on (Dex, Keycloak, Entra ID, Google and so on), and the tokens stop opening anything:

```yaml
apiVersion: v1
kind: Secret
metadata: {name: gateway-oidc, namespace: workstation}
stringData:
  issuerURL: https://sso.example.org/dex
  clientID: workspaces
  # clientSecret: ...           for a confidential client; PKCE is used either way
  # redirectURL: https://workspaces.example.org/callback   https://<host>/callback by default
  # usernameClaim: preferred_username
  # groupsClaim: groups
  # usernamePrefix / groupsPrefix: as the API server's --oidc-username-prefix
  # ca.crt: the provider's CA, when it is not a public one
```

The gateway signs people in with the authorization code flow and PKCE and lists the workspaces each may open at `/`. A workspace is open to the person `spec.user` names (the owner when unset), and to whoever RBAC lets `get` the `workspaces/desktop` subresource, by user or group:

```yaml
apiVersion: rbac.authorization.k8s.io/v1
kind: ClusterRole
metadata: {name: open-shared-desktop}
rules:
- apiGroups: [workstation.kuberoot.dev]
  resources: [workspaces/desktop]
  resourceNames: [shared]
  verbs: [get]
```

A desktop connection opens with a ticket the gateway signs for that workspace and person, valid for five minutes; the connection then stays as long as it is open, through a live migration too. In the browser the ticket rides in noVNC's WebSocket address. For RDP the gateway hands out an `.rdp` file whose `loadbalanceinfo` carries the ticket; mstsc sends it as the routing token, FreeRDP with `/load-balance-info:`. The gateway checks it in the connection request and passes the request on without it, so xrdp sees an ordinary client. An RDP connection without a valid ticket for that workspace is closed before it reaches the desktop. Sessions and tickets are signed with a key the gateway makes when it starts: a restart signs everyone out.

The machine's cloud-init data comes from the machines' gateway, not from a seed disk: a VirtualMachine may carry `userData`, inline or in a Secret, which the gateway serves to that machine's address only, and the machine finds it through its DMI serial number (`ds=nocloud;s=…`). Any VirtualMachine of the hypervisor distribution can use it.

A Windows desktop fits the same way: a Windows image with RDP enabled and its own unattended setup in place of cloud-init, and RemoteApp to open single applications rather than a whole desktop. It needs licences, which is why the demonstration uses Linux.

## Several control planes

A single control plane keeps the cluster's state in kine on SQLite: no peers, nothing to tune. A cluster that should survive the loss of a control plane keeps it in etcd instead, chosen when the cluster is created: boot the first node with `kuberoot.datastore=etcd` (on the boot media, `mkimage -args kuberoot.datastore=etcd`). The choice stays with the cluster; a cluster created on kine stays on kine.

On etcd, the first control plane runs a member of the store, with an authority of its own for the store's peers and clients, apart from the cluster's, which also signs kubelets' certificates. More control planes join through the node API, like workers, with the role and the address the other members reach them at:

```yaml
apiVersion: node.kuberoot.dev/v1alpha1
kind: JoinTicket
metadata: {name: cp-2}
spec:
  nodeName: kuberoot-dcaf7a
  role: ControlPlane
  address: 10.0.0.12
```

The ticket adds the node to the store as a learner, which gets its vote once it has caught up with the others, and hands it what every control plane holds the same: the cluster's authorities, the service account key and the key Secrets are encrypted with. Applied as the node's `Membership`, it runs an API server, a controller manager and a scheduler of its own; controllers and the package manager elect a leader among control planes. Three control planes keep the cluster working when one is lost; five, when two are.

Workers that join a cluster of several control planes reach the API through a balancer on the node, in the node API: it forwards each connection to a control plane that answers and follows the control planes in the cluster's `kubernetes` Service as they come and go. No virtual address and no load balancer outside the cluster are needed, so it works on any network.

`etcdmembers`, on a control plane, lists the store's members; deleting one removes it, as replacing a lost control plane needs: remove its member, then join the new node. A control plane that leaves its cluster (deleting its `Membership`) takes itself out of the store first. Install control planes before they join: an installation carries the store of a single member, not of one member among others. Moving an existing cluster from kine to etcd is not automatic: create the new cluster on etcd and move workloads over (Velero, or the packages and their data).

The store's certificates are renewed without stopping it. A node reissues them on every boot, and a control plane that stays up starts a rotation itself once a third of a certificate's validity is left (a year's certificates after eight months, the ten-year authority after six years and eight months); `etcdcertificates` shows when. A rotation can also be started by hand, of the certificates, or of the authority as well:

```yaml
apiVersion: node.kuberoot.dev/v1alpha1
kind: EtcdRotation
metadata: {name: new-authority}
spec:
  authority: true
```

The store keeps the rotation, so every control plane shows the same one, with the phase each member has completed. Members take each step one at a time, under a lock in the store and only while every member answers, so the store keeps its majority. Replacing the authority takes three phases: every member trusts the new authority beside the old one; members take certificates from the new authority; members stop trusting the old one. A member never presents a certificate another member does not trust. etcd and its clients read certificates on every new connection, so new certificates need no restart, and a renewal of the certificates alone restarts nothing. They read their trust once at start, though: in the first and last phases of replacing the authority, a member's API server and etcd restart. The API server goes first: it leaves the cluster's `kubernetes` Service while etcd still answers and serves what it has in flight, so clients that reach it through the Service, or through a worker's balancer, move to the other control planes before etcd stops; a client pinned to that one control plane's address sees it gone for the restart. A rotation cannot be stopped halfway; it waits for a member that is down and finishes when it is back. Control planes do not join while one runs.

A lab, not for clusters that matter: [a store in the model of Kubernetes resources](docs/resource-store.md), replicated by etcd's Raft library and speaking etcd's API, runs in etcd's place on an image built with `KUBEROOT_STORE_LAB=1` and booted with `kuberoot.datastore=kuberoot-store`. No image carries it otherwise.

## A fleet of edge nodes

Shops, towers and plants each run a node of their own, a cluster of one, often behind NAT and on a poor link. A fleet manages them from one central cluster, the center, without inbound ports on the nodes: every node calls the center and keeps the connection open, and the center reaches the node API through it, HTTP/2 inside the connection the node dialed. The center is `kuberoot-fleet`, which the edge control plane runs when booted with `kuberoot.fleet-center` (or `kuberoot.fleet-center=<host:port>,...` to name the address nodes reach it at through NAT); it applies its own resources, so any cluster can run it with a kubeconfig. The node side is part of the node API, nothing to install, no containers.

A node joins with a one-time token. Creating a `FleetNode` in the center issues it: a Secret in `kube-system` holds a ready `FleetEnrollment`, which an operator on site, or the boot media, applies to the node. The token expires a day after it is issued (`--enrollment-ttl` of the center, or the FleetNode's `spec.enrollmentTTL`; `0` for no limit), when it is shown in the FleetNode's `status.enrollmentExpires`; an expired token is refused. Deleting the Secret revokes the token, and the center issues a new one in its place:

```yaml
apiVersion: fleet.kuberoot.dev/v1alpha1
kind: FleetNode
metadata: {name: shop-12, labels: {region: north, site: shop-12}}
---
# from Secret kube-system/fleet-enroll-shop-12, applied to the node itself
apiVersion: node.kuberoot.dev/v1alpha1
kind: FleetEnrollment
metadata: {name: center}
spec:
  name: shop-12
  servers: [fleet.example.org:7443]
  caHash: sha256:4769fc58...   # the center's authority, pinned
  token: ...                   # works once, until it expires
```

Both ends are pinned. The node talks only to a center whose authority hashes to `caHash`. When the token is spent, the center pins the node's own authority, the one every kuberoot node has for its node API, and from then on opens the node's connection only for a client certificate that authority issued for the node's name. Deleting the FleetNode, or the node's FleetEnrollment, ends the membership.

The `FleetNode` is the inventory: whether the node is connected and since when, the release and slot it booted and their state, its services, health and when it was last seen, with labels for site, region or hardware (`fleet.kuberoot.dev/arch` and `/distro` are kept from what the node reports). `spec.release` is the release the node should run: whenever the node is connected the center stages it with the node's own `Upgrade` and reads the outcome back from its boot entries, so a node that ran out of boot attempts and went back to its previous slot is `RolledBack`, seen as such after any reboot or restart of the center, and not given that release again.

A `FleetRollout` sets the release node by node, in waves:

```yaml
apiVersion: fleet.kuberoot.dev/v1alpha1
kind: FleetRollout
metadata: {name: release-0.9.0}
spec:
  release:
    version: 0.9.0
    url: https://releases.example.org/kuberoot-0.9.0-amd64.tar
    sha256: f5fa3786...
  selector: {matchLabels: {region: north}}
  waves: ["1", "10%", "100%"]   # how many nodes have it once each wave is through
  maxFailures: 0
  offline: Wait                 # or Skip
  soak: 30m                     # optional: how long a wave runs before the next
  maintenanceWindows:           # optional: the only times waves start
  - {start: "2026-11-08T22:00:00Z", duration: 2h}
```

The nodes are picked when the rollout starts, of those that have enrolled, and taken in order of name. A node that enrolls or gets the selector's labels later joins the last wave while the rollout is under way (`lateNodes: Join`, the default; `Ignore` leaves it out): it never goes ahead of the waves that test the release, and a rollout that is Complete or Stopped takes no more nodes. A wave starts once every node of the waves before it is updated (and has soaked, if asked). A node that rolls the release back or cannot stage it is a failure, and more than `maxFailures` stop the rollout: the nodes it has not reached keep what they run, and a stopped rollout starts again only when its spec changes. `paused: true` holds the next wave. `maintenanceWindows`, a list of a `start` time and a `duration`, keeps the rollout to those times: outside them no wave starts and no node is given the release, while nodes that already have it go on; windows that have ended are ignored, so a list kept filled ahead of time, by hand or by a generator, is enough, and the rollout's message names the next window. A node that is offline when its wave comes holds the wave (`Wait`) or is left behind (`Skip`); either way its release is set and it takes it when it connects again. A node keeps running without the center; the center only acts when it hears from the node. A node belongs to the newest rollout that gave it a release.

The center also serves a connected node's API to its users, at `https://<center>:7443/nodes/<name>/`: `kubectl` with the center's client certificate and the center's authority (ConfigMap `kube-system/kuberoot-fleet-ca`, server name `kuberoot-fleet`) reaches the node's `nodeservices`, `bootentries` and the rest, for whoever the center's RBAC allows `get` on `fleetnodes/proxy`.

The center runs as several replicas: every control plane of a highly available edge cluster booted with `kuberoot.fleet-center` runs one, and any cluster can run more with a kubeconfig. The replica holding the Lease `kube-system/kuberoot-fleet` leads: it alone listens on 7443 and acts, while the others wait without listening, so nodes, and a load balancer if there is one, find it by who answers. Every replica writes the addresses it is reached at into the ConfigMap `kube-system/kuberoot-fleet-centers`; enrollments name them all, and the leader gives every connected node the full list without breaking its connection. When the leader goes away, a node tries the other addresses until the next leader answers, and the new leader waits a little (`--settle`, two minutes) for the nodes connected before to come back before it counts them offline or moves a rollout on. A leader that loses the Lease exits and starts over as a follower. Everything the center knows is in its cluster's resources, so nothing is lost on a takeover: a rollout goes on from the wave it was in, and nodes that were updating report how it went when they connect again. Run outside kuberoot, the center needs, besides the fleet API, Leases, ConfigMaps and Secrets in its namespace.

What it does not do yet: the center acts on a node as a node admin, so whoever holds the center holds the fleet; the node's own cluster API (pods, `devices`) is not reached through the center, only its node API; and it was tried on four nodes, not thousands.

## Without internet

A node pulls images from public registries and its packages from kubepkg-recipes on GitHub. With `kuberoot.registry-mirror=<url>` on the kernel command line, it takes them from a registry of your own instead, and a node with no internet boots, runs CoreDNS and starts pods:

```text
kuberoot.registry-mirror=http://10.10.1.254:7788
```

A mirror for all registries keeps each registry under its own path, the layout `kubepkg bundle import` fills: `registry.k8s.io/pause` is `<mirror>/registry.k8s.io/pause`. kinit then writes a containerd `hosts.toml` for docker.io, registry.k8s.io, ghcr.io and quay.io pointing at the mirror (any other registry goes through `_default`, which asks the mirror for the repository and names the registry in containerd's `ns` parameter), with the registry itself as the fallback while the node is online. The kubepkg operator gets `--mirror` (and `--plain-http-registry` for an `http://` mirror), and the repository becomes the one in the mirror, `oci://<mirror>/kuberoot-dev.github.io/kubepkg-recipes:index/index.yaml`, still checked with the image's key, unless `kuberoot.repo` names another. A mirror may have a path (`https://registry.internal/kubepkg`). `registry=url` mirrors one registry with a plain mirror of it, such as a pull-through cache, for images only: `kuberoot.registry-mirror=docker.io=https://hub-cache.internal,quay.io=https://quay-cache.internal`. The setting carries over to the installed system like the other node settings.

To fill a mirror, bundle the distribution's packages and the images you run, and import them:

```bash
kubepkg bundle create kuberoot-edge --repo https://kuberoot-dev.github.io/kubepkg-recipes/index.yaml \
  --public-key kubepkg-recipes.pub -o edge.tar
kubepkg bundle import edge.tar --public-key kubepkg-recipes.pub --mirror oci://registry.internal:5000 --plain-http
crane copy registry.k8s.io/pause:3.10 registry.internal:5000/registry.k8s.io/pause:3.10
```

## Node API

The state partition, mounted on `/var`, holds the cluster store, the services' logs and the node's own state. kinit keeps 5 % of it, at most 64 MiB, in reserve; a node that boots with the partition full frees the reserve first, so the store and the API start and the API can be used to make room, and lays it out again once there is room. After an I/O error the kernel stops writes to the partition, and the node API says so in `osconfigs` and in the services' logs; on a node whose cluster store is kine there, an admission webhook of the node API then refuses changes to the router's resources at once, saying why, where kine would hold each write until the API server timed it out. Services whose log cannot be opened still start, without a log.

On the edge distribution the kubelet evicts pods for disk pressure only when less than 5 % of the state partition is free, and it lifts the pressure 30 seconds after room is made instead of the default five minutes. An edge node is usually a cluster of one, where an evicted pod has no other node to move to and every new pod waits until the pressure is lifted.

| Resource | What it does |
|---|---|
| `osconfigs` | the node's operating system settings (DNS servers, sysctls, huge pages reserved at boot, reboots), and the health of its state partition (`status.stateStorage`: Healthy, Full, ReadOnly or Failing, read without writing to it) |
| `nodeservices` | the services kinit runs, their state and logs |
| `disks` | block devices |
| `installations` | writes the system onto a disk, from boot media |
| `bootentries` | the two root slots and which one boots |
| `upgrades` | stages a signed release into the inactive slot |
| `memberships`, `jointickets` | joins nodes to a cluster, as workers or control planes |
| `etcdmembers` | the members of the cluster store, on a control plane that runs etcd |
| `etcdrotations` | rotations of the cluster store's certificates, and of its authority |
| `etcdcertificates` | the control plane's certificates for the cluster store, and when each is renewed |
| `statebackups` | the control plane's state archives |
| `volumes`, `machines` | virtual machines' disks and machines (hypervisor) |
| `modelservers` | the language models the node serves (ai) |
| `latencytests` | the real-time latency the node delivers (rt) |
| `ptpclocks` | PTP clocks on the node's network interfaces: ptp4l and phc2sys, and how closely they follow the grandmaster (rt) |
| `fleetenrollments` | makes the node a node of a fleet: it calls the center and keeps the connection open |

## Install in Cozystack

In a [Cozystack](https://cozystack.io) cloud, a kuberoot cluster can be ordered from the dashboard, like a database. The machines boot the distribution's own image and install themselves; an administrator's kubeconfig appears when they are done. With three nodes, a machine that lost its disk is installed and joined again while the cluster keeps answering. The same catalog offers kubepkg for clusters you already have there, this documentation, and five exercises in the browser.

An administrator of Cozystack 1.7.1 or later connects it once:

```bash
cozypkg tap oci://ghcr.io/kuberoot-dev/kuberoot/catalog:v0.1.0
cozypkg add kuberoot.apps
```

[The installation guide](INSTALL.md#in-cozystack) goes through it step by step, and [marketplace/](marketplace/README.md) says how it works and how to boot an image of your own with it.

## Installing and upgrading

A node boots from media (`mkimage` writes a disk image with the kernel, the initramfs and the root filesystem). On the live system, an `Installation` partitions a disk: an EFI partition with systemd-boot, two root slots and a state partition. The node's identity, its membership of a cluster and, on a control plane, a snapshot of the cluster store move onto the disk with it.

Machines that all boot one image, such as virtual machines, get their settings from a disk of their own instead of media made for each: a small ISO 9660 disk labelled `KUBEROOT-SEED` with a file `args`, kernel arguments as `mkimage -args` takes them, and the files of `mkimage -trust` that go onto media, `serving-ca.crt`, `serving-ca.key` and `admin-ca.crt`. KubeVirt makes such a disk from a Secret. Only a system running from boot media reads it, never an installed one; the installation carries the settings over. Two arguments are meant for it: `kuberoot.node-name=<name>` names the node on its first boot, and `kuberoot.api-names=<name or address>,...` adds names the cluster API is reached by, such as a load balancer's, to its certificate.

An `Upgrade` downloads a signed release bundle, writes it to the inactive slot and boots it on probation. Every service must stay running without restarts and the node must stay Ready for 30 seconds within five minutes. A service that exits five times without a requested restart (about a minute of crashing, given kinit's growing backoff) fails the attempt immediately, even if the node API cannot start. One crash-looping boot keeps the other attempts, since a dependency or the hardware can recover by the next boot; when the same service crash-loops on the next boot too, the fault comes with the release, the slot gives up the attempts it has left and the node returns to the previous Good slot right away. Otherwise systemd-boot returns to it after the third failed attempt. Slow starts still get five minutes. If the node API never assesses the boot, kinit provides an eight-minute backstop. Without another Good slot, the node stays up for repair.

A site may be online only for short windows. When the link drops during the download, the `Upgrade` stays in `Downloading`, says in `status.message` when it tries again, and then asks the server for the rest of the bundle with an HTTP range request instead of starting over. A transfer that receives nothing for a minute counts as a dropped link. The part already received stays on the state partition, so after a reboot an `Upgrade` with the same URL continues it as well; `If-Range` makes the server send the whole bundle again if it has changed in the meantime. Only an answer that waiting cannot change, such as 404, fails the `Upgrade`. Nothing is unpacked until the whole bundle has arrived and its signature checks out.

Services that stay up do not prove that the workloads work: pod networking can be down, or an application can serve the wrong content, while the node is Ready. `spec.healthChecks` adds the workloads to the probation. With any check set, the node must also be Ready in the cluster, and every check must pass in the same 30-second window as the services; a check that does not pass within the five minutes fails the attempt (`status.failure` of the boot entry names the last failing check), and after the last attempt the node returns to its Good slot. A check is either a URL, fetched with GET from the node (no proxy, client credentials or redirects; HTTPS against the system roots; one three-second budget per round) and compared with `statusCode` (200 by default) and, when set, the SHA256 of the whole body (at most 1 MiB), or `pods`: the pods matching `selector` in `namespace` that are scheduled on this node must all be Ready, and at least `minReady` of them (1 by default). At most eight checks are allowed.

```yaml
apiVersion: node.kuberoot.dev/v1alpha1
kind: Upgrade
metadata:
  name: to-0.2.0
spec:
  url: https://releases.example/edge-0.2.0.tar
  sha256: <bundle sha256>
  reboot: true
  healthChecks:
  - url: http://10.78.0.11:30080/http
    bodySHA256: 46efa8ba88ef0f5afd690e05d0cd86e7d6c3d4dac84d7cfcd2c8d9621f294a0d
  - url: http://10.78.0.11:30081/health
  - pods:
      namespace: shop
      selector: app=web
      minReady: 2
```

The checks are kept in the new slot's boot entry, so they hold across its reboots and need no API to be read. The release that boots must know the field (a release from before it ignores the checks), and the running release must know it to accept the `Upgrade`. A rollback returns the operating system, not data a release already rewrote: a check that catches an incompatible state migration stops the release from being kept, but the data it changed stays as it is.

`kubectl get bootentries -o yaml` shows `status.failure`: the last failed attempt, the service, its exit count, last exit result and up to 2 KiB of its log, or the expired deadline. The reason survives reboot and rollback; staging a new release clears it.

Control planes of a cluster on etcd take an upgrade one at a time, and the cluster keeps answering while they do. `hack/e2e/etcd-ha.sh` checks this on three QEMU machines, run by the `e2e-etcd` workflow on GitHub's runners for every pull request that changes the image's components, the store, or how nodes install, upgrade and back up: three control planes installed from the previous image take the current one with an `Upgrade` each, one after the other, while a marker object is written through one API server and read back through another every two seconds; one of them is rolled back to its old slot and forward again, and comes back as the same member of the store; then a `StateBackup` of the first is uploaded encrypted, the cluster is lost, and the first control plane is installed from it on a blank disk with the marker as it was at the backup. The move from etcd 3.7.2 to 3.7.3 (Kubernetes 1.37.1 to 1.37.2) passed it without a failed write or read.

## Backups of the control plane

A control plane keeps its state in one place: the cluster store, its certificate authorities and its identity. The node API archives it every hour, and on request with `kubectl create statebackup`, keeps the latest twelve locally -- within a tenth of the filesystem, whichever bound is reached first -- and, when the Secret `kube-system/kuberoot-state-backup` says so, uploads them to S3-compatible storage:

```yaml
apiVersion: v1
kind: Secret
metadata:
  name: kuberoot-state-backup
  namespace: kube-system
stringData:
  interval: 1h
  keep: "12"
  maxBytes: "2147483648"    # room the archives may take, a tenth of the filesystem by default
  encryptionRecipient: age1...        # archives are encrypted to this age key
  s3Endpoint: https://s3.example.org
  s3Bucket: backups
  s3AccessKey: ...
  s3SecretKey: ...
```

Archives hold the cluster's keys and every Secret, so they leave the node only encrypted (`age-keygen` makes a key pair; the secret key stays with you). To bring a lost control plane back on new hardware, boot the new machine from media and install it from a backup:

```yaml
apiVersion: node.kuberoot.dev/v1alpha1
kind: Installation
metadata:
  name: restore
spec:
  disk: vda
  reboot: true
  restore:
    url: https://...      # a presigned link to the archive
    sha256: ...           # as the StateBackup reports it
    identity: AGE-SECRET-KEY-1...
```

The node comes back as the same node, with the same name, certificates and cluster. On etcd, the archive holds a snapshot of the store, and the restored node starts the store from it as its only member; the other control planes join it again.

## riscv64: a node for emulators

The edge and slim distributions can be built for riscv64, as a single node for virtual machines and emulators: the DevOps trainer's RV64 engine in the browser runs it. The machine it needs is RV64GC with Sv39 paging under OpenSBI, with neither the vector nor the hypervisor extension, devices on virtio over MMIO or PCI (block, network, console, entropy) and a clock (QEMU's goldfish RTC, or UEFI's). It boots two ways: from OpenSBI with the kernel and initrd given directly, or from UEFI firmware (EDK2) through systemd-boot, as other nodes do.

The image is smaller than the other architectures': a kernel with only the virt platform and virtio built in, no debug information and so no BTF, no DRBD and no modules; a root without etcd (kine is the store, so no control plane joins it), without the other distributions' programs, and with squashfs blocks of 16 KiB. Upstream publishes neither Kubernetes nor a pause image for riscv64: `scripts/build-kubernetes.sh` builds the release's own source, and the root carries a pause image of its own, which kinit imports into containerd. A node with less than 1.5 GiB runs its Go services with `GOGC=25`.

```sh
hack/hetzner.sh build riscv64    # cross-built in the amd64 builder
hack/hetzner.sh media riscv64
qemu-system-riscv64 -M virt -cpu rv64,v=false,h=false,sv39=on -smp 4 -m 1280 -nographic \
  -kernel vmlinuz.efi -initrd initrd.cpio \
  -append "kuberoot.root=PARTLABEL=KUBEROOT-MEDIA:/kuberoot/rootfs.squashfs console=ttyS0" \
  -drive file=media.img,if=none,format=raw,id=d0,readonly=on -device virtio-blk-device,drive=d0 \
  -netdev user,id=n0,hostfwd=tcp::50000-:50000,hostfwd=tcp::6443-:6443 -device virtio-net-device,netdev=n0 \
  -device virtio-rng-device
```

Baseline edge measurements before slim and zram, in QEMU 10 without KVM (TCG, 4 vCPUs on an x86 server):

| | |
|---|---|
| kernel (`vmlinuz.efi`, the uncompressed Image) | 22 MiB, 6.3 MiB compressed with zstd |
| `initrd.cpio` (kinit) | 20 MiB |
| `rootfs.squashfs` | 273 MiB |
| boot media | 413 MiB |
| node API answers | 16–22 s after power-on |
| node Ready | 82 s at 1152 MiB (86 s on a CPU with nothing beyond RV64GC: `imafdc`, Zicsr, Zifencei, Zicntr), 70 s at 1280 MiB, 71–78 s at 2 GiB |
| a busybox pod Running | 7–16 s after `kubectl run` |
| memory with the add-ons and a pod (1152 MiB) | 404 MiB anonymous, 744 MiB working set, 348 MiB available |
| state (`/var`) with CoreDNS, local-path and busybox pulled | 174 MiB |

In that baseline, at 1 GiB the node becomes Ready (120–150 s) but thrashes once its add-ons start: the page cache left for a dozen Go programs read from squashfs is too small. 1152 MiB was the lowest stable size in that test. The add-ons install as on other nodes; metrics-server stays in `ImagePullBackOff`, as upstream publishes no riscv64 image of it. Booted by EDK2, the node reaches kinit, but on QEMU the firmware's clock is not the host's time, so a node that already has certificates finds them not yet valid; the OpenSBI path reads the goldfish RTC and has the right time.


### The slim profile

`slim` is the small single-node trainer profile. Build it in the workshop builder:

```sh
KUBEROOT_DISTRO=slim hack/hetzner.sh build riscv64
hack/hetzner.sh media riscv64
```

The API server, controller manager, scheduler, kubelet, kube-proxy and kine run in one `kuberoot-control` process, with one Go runtime, `GOGC=25` and a shared `GOMEMLIMIT` soft limit of 40% of usable RAM, capped at 300 MiB. kinit passes their normal rendered flags in a private JSON file; the agents start after the API server is ready. An exit of any component restarts the group. The usual component names are multicall symlinks and still accept their normal CLI flags; workers retain their separate agents and kubelet-certificate startup barrier. Logging and feature-gate settings are shared by the process.

CoreDNS and the default local-path provisioner are bundled manifests with image digest pins, including the storage helper image. There is no metrics-server, package operator or intents controller. Pods, Deployments, Services, DNS, RBAC and PVCs use the normal Kubernetes APIs. Additional packages are not installed automatically.

Below 1.5 GiB of usable RAM, kinit enables LZ4 zram swap: logical capacity is half `MemTotal`, with compressed backing memory capped at a quarter of `MemTotal`. The kernel and page metadata account for the difference between guest RAM and `MemTotal`. kubelet already permits host swap; the slim eviction threshold is 20 MiB available. The profile uses `vm.swappiness=180` and disables swap read-ahead to retain executable pages instead of repeatedly decompressing squashfs under TCG. `GOMEMLIMIT` covers Go runtime memory; SQLite's C allocations, the kernel and pod workloads are outside it.

`scripts/build-slim.sh` uses the pinned Kubernetes and kine sources. Its source overlay makes the upstream signal context reusable; it preserves the component command implementations. SQLite uses cgo in a statically linked binary. LLVM lld >=18 is required for current riscv64 libc relocations; `hack/hetzner.sh` prepares LLVM 20 in its bookworm builder. Kubernetes build caches and temporaries stay under `WORK`, and Kubernetes commands are built sequentially with cache cleanup. Debug information that the final binary strips is not generated during compilation.

The measurement harness is in `hack/slim/`: run its QEMU command only in the test pod, and `measure.py` in the builder. Each memory size uses a fresh live boot, including a fresh tmpfs `/var`; measurements cover settled CoreDNS/local-path, then three idle BusyBox pods, and 30 authenticated `GET /api/v1/nodes` requests in each phase. Ready time comes from the Node condition timestamp. The harness records node memory from kubelet's summary API, API errors, and service/pod restarts. It waits 180 seconds after the add-ons become ready and 120 seconds after all three load pods are running. RSS is anonymous resident memory, while working set includes active file pages and kernel memory; neither is a Go heap measurement. These are bounded smoke tests with idle BusyBox pods, not a capacity guarantee for arbitrary lesson workloads.

Measured on 2026-11-21 with QEMU 10.0.0 TCG, 4 vCPUs, on an AMD EPYC 9454P host (test pod limited to 4 CPUs). Image: Linux 6.18.62, Kubernetes v1.37.2, kine v0.17.2. [Raw samples, restart counts and image hashes](hack/slim/results-2026-11-21.json) are checked in.

| RAM MiB | Ready s | Idle RSS / WS MiB | 3 pods RSS / WS MiB | Idle API p50 / p95 ms | 3 pods API p50 / p95 ms | Result |
|---:|---:|---:|---:|---:|---:|---|
| 512 | 132.2 | — | — | — | — | API timeouts; incomplete |
| 640 | 48.4 | 204.3 / 330.5 | — | 52.5 / 72.0 | — | API timeouts; incomplete |
| 768 | 44.8 | 230.8 / 407.3 | 246.4 / 409.8 | 47.9 / 61.9 | 49.0 / 95.9 | pass |
| 1024 | 46.1 | 267.5 / 548.2 | 288.0 / 588.8 | 50.1 / 64.6 | 35.8 / 51.1 | pass |

At 768 and 1024 MiB, all 60 API requests per run succeeded, with no service or pod restarts. The 768 MiB run used 191.3 MiB of logical swap backed by 109.4 MiB of compressed RAM; the 1024 MiB run used no swap. Runs lasted 7.1 and 6.6 minutes respectively. The squashfs is about 142 MiB. Missing values mean the phase did not complete, not zero memory or latency.

The minimum that completed both phases was **768 MiB**. At 512 MiB the node became Ready but the API timed out before the add-ons settled. At 640 MiB an idle sample was possible, but the three-pod phase failed with API timeouts. A Ready condition alone is therefore insufficient to qualify either smaller size.

## Layout

| Path | |
|---|---|
| `cmd/kinit` | PID 1 |
| `cmd/kuberoot-node` | the node API server |
| `cmd/kuberoot-installer` | the installer's console interface |
| `cmd/kuberoot-intents` | lowers typed intents to Kubernetes primitives |
| `cmd/kuberoot-router` | the router controller |
| `cmd/kuberoot-vmctl` | the virtual machines controller |
| `cmd/kuberoot-aictl` | the models controller and endpoint |
| `cmd/kuberoot-devices` | the devices controller of the iot distribution |
| `cmd/kuberoot-wsctl` | the workspaces controller and their gateway |
| `cmd/kuberoot-fleet` | the center of a fleet of nodes |
| `cmd/kuberoot-pause` | the pod sandbox process of riscv64 nodes |
| `cmd/mkimage`, `cmd/kuberoot-release` | boot media and signed releases |
| `pkg/` | the libraries behind them |
| `distros/` | the distributions: services, modules, add-ons, packages |
| `kernel/` | kernel configuration and versions |
| `rootfs/` | files of the root filesystem |
| `scripts/` | the build steps |

## Building

Builds run in a container with the toolchain, not on the workstation: `scripts/` hold the steps (kernel, DRBD, binaries, root filesystem, initramfs, bundle). An amd64 builder builds arm64 and riscv64 too: the kernel and DRBD with a cross compiler, Go without cgo (except the slim shared runtime with static SQLite), and the glibc runtime, systemd-boot and Alpine's programs from those distributions' packages for the architecture (systemd-boot for riscv64 from Debian trixie). `hack/hetzner.sh` drives a builder pod in a Kubernetes cluster and runs them there; `hack/hetzner/` has the builder, a registry and the VM definitions the author tests nodes with.

```sh
hack/hetzner.sh build amd64      # kernel if missing, binaries, root filesystem, initramfs
hack/hetzner.sh bundle amd64     # a signed release bundle
hack/hetzner.sh media amd64      # boot media
hack/hetzner.sh build arm64      # the same for arm64
hack/hetzner.sh build riscv64    # riscv64, Kubernetes from source
hack/hetzner.sh test             # go test ./...
```

### Releases

A version tag (`v1.2.3`, pushed by the maintainer) runs `.github/workflows/release.yml`: the edge distribution is built for amd64 and arm64 on GitHub's runners of each architecture, and for riscv64 cross-built on amd64, and the tag's release gets what boot media is written from (`edge-<arch>-vmlinuz.efi`, `-initrd.cpio`, `-rootfs.squashfs`, `-systemd-boot.efi`, `-VERSION`), `mkimage` for Linux, macOS and Windows on amd64 and arm64, `SHA256SUMS`, and `kuberoot-edge.json` with the version, the Kubernetes version and each file's path in a build's output, size and sha256. Media is not published as such: whoever writes it does so with `mkimage -trust` of their own, so only their credentials reach the node. A manual run of the workflow publishes an existing tag again.

The same assets can come from the builder instead, when the runners cannot build them:

```sh
KUBEROOT_VERSION=1.2.3 hack/hetzner.sh build amd64
KUBEROOT_VERSION=1.2.3 hack/hetzner.sh build arm64
hack/hetzner.sh assets 1.2.3     # packaged in the builder, copied to out/release-1.2.3
gh release upload v1.2.3 out/release-1.2.3/* -R kuberoot-dev/kuberoot --clobber
```

## License

Apache License 2.0, see [LICENSE](LICENSE).
