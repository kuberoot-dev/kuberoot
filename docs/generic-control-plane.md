# The generic control plane for router and iot

The router and iot distributions keep their whole configuration in the
Kubernetes API, with RBAC, audit and watch, but they run no pods: the node is
its kernel, its init, the API and one controller. Until now they carried the
full `kube-apiserver` anyway, with every workload API, the admission plugins
that guard pods and nodes, and the controllers that keep the `kubernetes`
Service in step. They now run `kuberoot-apiserver`, the generic control plane
of [KEP-4080](https://github.com/kubernetes/enhancements/issues/4080): the API
server of Kubernetes without the container domain.

## What kuberoot-apiserver is

Kubernetes ships the generic control plane as a sample,
`k8s.io/kubernetes/pkg/controlplane/apiserver/samples/generic`. It serves
namespaces, secrets, config maps, service accounts and their tokens, events,
resource quotas, RBAC, leases, certificate signing requests, admission
configuration (webhooks and admission policies), flow control, storage
version migration, CRDs and API aggregation. It serves no pods, nodes,
services, endpoints, deployments, jobs, storage or networking objects.

The sample alone cannot run a kuberoot node, because the node API reaches
the cluster API through aggregation. `kuberoot-node` serves
`node.kuberoot.dev` and a validating webhook on the node's own address, and
kinit registered both through a Service without a selector and an
EndpointSlice that pointed at the node. The generic plane has neither kind,
the sample resolves a Service only through cluster DNS, which a router does
not run, and it switches off the controller that checks whether a remote
APIService answers; without that check the aggregator never marks the
APIService Available and answers every request to it with 503.

`kuberoot-apiserver` (`build/generic-apiserver/main.go.in`) is the sample
with two additions and one changed constant:

- `--service-endpoint namespace/name=host[:port]` says where a Service is
  served. The aggregator, admission webhooks and CRD conversion webhooks all
  resolve through it; a Service it does not list resolves as
  `name.namespace.svc`, as in the sample.
- A controller asks every remote APIService for its discovery document, as
  the upstream remote availability controller does (with the front proxy's
  client certificate and the `system:kube-aggregator` identity), and records
  the outcome in the APIService's `Available` condition every ten seconds.
- The CRD server is told that one API server serves the store, as
  `kube-apiserver` is by its default `--apiserver-count`. The sample says
  three, and the CRD server then queues each new CRD to be established after
  five seconds. On the router and iot machines that delayed item at times
  never reached the queue (its counter of additions stayed at zero) and the
  CRDs stayed `Installing`, so the distribution's own kinds were not served;
  with one they are queued at once.

`scripts/build-generic-apiserver.sh` builds it inside the source tree of the
Kubernetes release in `build/components.env`, static, stamped with that release's
version and with the build tags of the upstream release, so it carries
exactly the libraries of the `kube-apiserver` it replaces. `scripts/build-binaries.sh` builds it, and
`scripts/build-rootfs.sh` installs it instead of `kube-apiserver`, for every
distribution whose profile starts `/usr/bin/kuberoot-apiserver`.

## What changed in the distributions

The router and iot profiles start `/usr/bin/kuberoot-apiserver` under the
service name `kube-apiserver`, so everything that addresses the API server by
name (readiness, restarts, the node API's service view) is unchanged. They
pass `--service-endpoint=kube-system/kuberoot-node={{.Node.IP}}` and no
longer pass `--service-cluster-ip-range`, `--endpoint-reconciler-type` and
`--enable-aggregator-routing`, which only `kube-apiserver` accepts. On such a
profile kinit registers the node API with the APIService and the webhook
alone: a single Service or EndpointSlice in the add-ons would fail the whole
`kubectl apply`, and with it the distribution's CRDs.

A distribution whose profile starts no kubelet and no container runtime gets
no container stack in its root filesystem either: `scripts/build-rootfs.sh`
leaves out the kubelet, kube-proxy, kube-scheduler, containerd with its shim
and `ctr`, runc and the CNI plugins. Router and iot are such distributions;
every distribution that runs pods is built as before.

The controller manager stays as it was: its garbage collector, namespace,
service account, token, root CA publisher and cluster role aggregation
controllers work against the generic plane unchanged.

## What router and iot use, and what the generic plane serves

| Used by | Resources | Generic plane |
|---|---|---|
| kuberoot-router, kuberoot-devices | CRDs `router.kuberoot.dev`, `devices.kuberoot.dev`, their status, watch | served |
| kinit add-ons | ClusterRoles, ClusterRoleBindings, a ConfigMap, the intents CRDs, ValidatingAdmissionPolicies and their bindings | served |
| kuberoot-devices | Secrets with device credentials | served |
| kuberoot-node | Secrets, ConfigMaps, CertificateSigningRequests, TokenReviews and SubjectAccessReviews for delegated authentication | served |
| node API registration | APIService `v1alpha1.node.kuberoot.dev`, ValidatingWebhookConfiguration `kuberoot-node-state-storage` | served; the Service they name resolved by `--service-endpoint` |
| node API registration | Service and EndpointSlice `kube-system/kuberoot-node` | not served, no longer created |

## Gaps

These are the places where something in kuberoot expects the container
domain. The first was on the path a router runs and is fixed here; the
others are not on it.

- `kuberoot-node` asked the cluster for its Nodes to find the other members
  of the fleet, and did not remember a failure: on the generic plane every
  request to the node API listed Nodes again and logged the NotFound,
  several times a second. It now takes NotFound as a fleet of one and
  caches it for ten seconds, like an answer. Its pod network, real-time
  deadline and node label loops also read Nodes and Pods, but they start
  only with `--routes-kubeconfig`, which the router and iot profiles do not
  pass, and its upgrade health gate reads them with the kubelet's
  credentials, which these nodes do not have.
- `kuberoot-devices --advertise-address` publishes a Service and an
  EndpointSlice so that a Prometheus in the cluster can scrape the node. On
  the generic plane it logs the refusal every ten seconds. The iot profile
  does not pass the flag; a metrics scrape on such a node reads the address
  directly.
- A role with `packages: true` registers the kubepkg image policy webhook
  through a Service. On the generic plane kinit logs an error and leaves
  the webhook out, instead of an add-on apply that never succeeds. Neither
  router nor iot runs packages.
- Admission plugins of `kube-apiserver` that the generic plane does not run
  are all about pods, nodes, storage and ingress (LimitRanger, Priority,
  PodSecurity, NodeRestriction, DefaultStorageClass, RuntimeClass and the
  like), and guard no object a router or a gateway has.

## Before and after

Two measurements compare the same Kubernetes release, v1.37.2, on both
planes. `.github/workflows/generic-plane.yml` builds the router and iot
images from the base of the change (kube-apiserver) and from its head
(kuberoot-apiserver) and runs both.

### The API server alone

`hack/generic-plane/bench.sh` starts kine, the API server and the controller
manager on a GitHub runner with the arguments of the router profile, applies
the router's CRDs and waits 30 seconds. It then applies a fixed light load:
100 ConfigMaps and 100 router Routes are created, three watches are opened,
and every object is patched three times, four requests at a time. The table
gives run 47224691073. Over three runs the API server's resident memory at
rest stayed within 279 to 286 MB on kube-apiserver and within 202 to 219 MB
on kuberoot-apiserver; the counts of goroutines, resources and keys did not
change at all.

| | kube-apiserver | kuberoot-apiserver | change |
|---|---:|---:|---:|
| binary size | 95.9 MB | 88.9 MB | −7% |
| resources served (`kubectl api-resources`) | 80 | 39 | −41 |
| start to `/readyz` | 2.28 s | 1.93 s | −15% |
| resident memory at rest | 284.6 MB | 202.7 MB | −29% |
| resident memory after the load | 291.5 MB | 214.7 MB | −26% |
| goroutines at rest | 2586 | 1361 | −47% |
| goroutines after the load | 2598 | 1373 | −47% |
| keys in the store at rest | 219 | 198 | −21 |
| keys in the store after the load | 422 | 401 | −21 |
| controller manager, resident memory at rest | 82.5 MB | 78.4 MB | −5% |

Both binaries are built from the same source tree of v1.37.2 with the build
tags of the upstream release (`selinux,notest,grpcnotrace`): `kube-apiserver`
built that way by the workflow is byte for byte the size of the released one,
95,891,618 bytes. Without those tags the same `kube-apiserver` is 119 MB, which
is why the first build of `kuberoot-apiserver`, without them, came out at
111 MB. The time the load took varied more between runs (13 to 18 seconds)
than between the planes, so it is not compared here.

The resources that disappear are the whole container domain: pods, nodes,
services, endpoints and EndpointSlices, deployments, replica sets, stateful
sets, daemon sets, jobs and cron jobs, persistent volumes and claims, storage
classes, CSI objects, volume attachments, ingresses and network policies,
limit ranges, priority and runtime classes, pod disruption budgets, horizontal
autoscalers, resource claims and slices, service CIDRs and IP addresses,
component statuses and bindings. The keys that disappear from the store are
objects that kube-apiserver creates at start for APIs the generic plane does
not serve, such as the `kubernetes` Service and the default priority
classes.

### The router and the gateway on a machine

`hack/e2e/generic-plane.sh` installs each image on a QEMU/KVM machine with
two vCPUs and 2 GiB of memory and boots it from its disk. On every image it
checks that the cluster API is ready, that the distribution's add-ons are
applied and that `node.kuberoot.dev` is Available and answers through the
cluster API. It then gives each distribution its job. The router receives an
Interface with a second address on `eth1` and a Route through the API; the
address answers ping from the host and the Route reports Applied. The gateway
receives a Device that probes an HTTP server on the host, and
`kuberoot-devices` reads it within five seconds. All four images passed.
Sixty seconds later the run records the figures. The memory is the API
server's cgroup as the node API reports it, and the objects are the sum over
every resource that can be listed.

| | router before | router after | iot before | iot after |
|---|---:|---:|---:|---:|
| resources served | 93 | 52 | 88 | 47 |
| API server memory | 381.0 MB | 265.1 MB | 290.7 MB | 215.3 MB |
| goroutines | 2695 | 1470 | 2583 | 1346 |
| objects | 254 | 228 | 251 | 223 |

The node serves more resources than the bench because the node API
(`node.kuberoot.dev`, 11 resources) and the two intents CRDs are registered
there too. The memory is lower by 116 MB on the router and by 75 MB on the
gateway, about 30% and 26%.

A restart of the API server took 63 seconds to `/readyz` on all four images.
That time is set by the supervisor, which waits for the old process to stop,
and not by the API server, so the bench's start-to-ready figure is the one
that compares the planes.

### The root filesystem

The workflow lists each image's `rootfs.squashfs` and adds up its files.
Run 47239578968 built both distributions on the generic plane, with the
container stack and without it.

| | router with | router without | iot with | iot without |
|---|---:|---:|---:|---:|
| `rootfs.squashfs` | 316.2 MB | 233.2 MB | 313.4 MB | 230.4 MB |
| files, uncompressed | 1102.1 MB | 841.2 MB | 1094.4 MB | 833.6 MB |
| files | 191 | 180 | 167 | 156 |

The eleven files left out take 260.8 MB uncompressed and 83 MB of the
compressed image, a quarter of it on both distributions. Both images without
them passed the same checks as before: on the router the address applied
through the API answered ping and the Route reported Applied, on the gateway
the Device was read, and on both the node API was Available through the
cluster API. The API server's figures did not change.

### Screencasts

The resources a router serves, before and after:

![kubectl api-resources on kube-apiserver](img/generic-plane/api-resources-before.gif)

![kubectl api-resources on kuberoot-apiserver](img/generic-plane/api-resources-after.gif)

The router at work on the generic plane: the node API registered through
`--service-endpoint`, the Interface and the Route applied, the new address
answering and the node's services running.

![the router on kuberoot-apiserver](img/generic-plane/router-after.gif)

The same scene on kube-apiserver is `img/generic-plane/router-before.gif`.
The `.cast` files next to the GIFs are the asciinema recordings they were
rendered from.
