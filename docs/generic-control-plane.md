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
with two additions and nothing else:

- `--service-endpoint namespace/name=host[:port]` says where a Service is
  served. The aggregator, admission webhooks and CRD conversion webhooks all
  resolve through it; a Service it does not list resolves as
  `name.namespace.svc`, as in the sample.
- A controller asks every remote APIService for its discovery document, as
  the upstream remote availability controller does (with the front proxy's
  client certificate and the `system:kube-aggregator` identity), and records
  the outcome in the APIService's `Available` condition every ten seconds.

`scripts/build-generic-apiserver.sh` builds it inside the source tree of the
Kubernetes release in `build/components.env`, static and stamped with that
release's version, so it carries exactly the libraries of the
`kube-apiserver` it replaces. `scripts/build-binaries.sh` builds it, and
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

These are the places where something in kuberoot still expects the container
domain. None of them is on the path router or iot run today.

- `kuberoot-devices --advertise-address` publishes a Service and an
  EndpointSlice so that a Prometheus in the cluster can scrape the node. On
  the generic plane it logs the refusal every ten seconds. The iot profile
  does not pass the flag; a metrics scrape on such a node reads the address
  directly.
- A role with `packages: true` registers the kubepkg image policy webhook
  through a Service. kinit refuses that combination on the generic plane
  with an error instead of an add-on apply that never succeeds. Neither
  router nor iot runs packages.
- `kuberoot-node` lists Nodes and Pods in its pod-network, real-time deadline
  and upgrade health loops. Those loops run only where a kubelet is
  configured, which router and iot do not have; on the generic plane a list
  there would fail with NotFound instead of returning an empty list.
- The root filesystem is shared by all distributions and still carries the
  kubelet, kube-proxy, kube-scheduler, containerd, runc and the CNI plugins,
  which router and iot never start. Only `kube-apiserver` was replaced here.
- Admission plugins of `kube-apiserver` that the generic plane does not run
  are all about pods, nodes, storage and ingress (LimitRanger, Priority,
  PodSecurity, NodeRestriction, DefaultStorageClass, RuntimeClass and the
  like), and guard no object a router or a gateway has.

## Before and after

FIGURES
