# kuberoot in Cozystack

This application gives you a Kubernetes cluster of your own. Its nodes are virtual machines that boot the image of a kuberoot distribution. There is no Ubuntu under it and no SSH: kubectl manages the machine as well as the cluster.

## Order one

Choose a distribution. The defaults suit a first `edge` cluster.

| Distribution | What you get | Nodes | Least memory and disk of a node |
|---|---|---|---|
| `edge` | A cluster for ordinary workloads, with kubepkg | 1 or 3 | 2Gi, 10Gi |
| `router` | A network router whose firewall, address translation, DHCP and VPN are Kubernetes resources; it runs no pods | 1 | 1Gi, 6Gi |
| `iot` | A gateway that reads machines over Modbus and other protocols and passes on what they say; it runs no pods | 1 | 1Gi, 6Gi |
| `observability` | A monitoring cluster with VictoriaMetrics, VictoriaLogs, alerts and dashboards, for watching things outside it | 1 or 3 | 4Gi, 20Gi |
| `ai` | Language models served by the nodes at one OpenAI-compatible address, port 8000 | 1 or 3 | 4Gi, 20Gi |
| `hypervisor` | Virtual machines as Kubernetes resources; it runs no pods | 1 | 2Gi, 10Gi |
| `workstation` | People's desktops, opened in a browser, port 6080 | 1 | 4Gi, 20Gi |

`hypervisor` and `workstation` run virtual machines inside the virtual machine, so the hosts of Cozystack have to allow nested virtualization. We have tested three nodes with `edge`; `observability` and `ai` accept three and have been tested with one. The [overview](../../../../../../README.md) describes every distribution.

## Use it

The Secret `kuberoot-<name>-admin-kubeconfig` appears when the cluster is ready. It has the same keys as the one of Cozystack's own Kubernetes application:

| Key | For |
|---|---|
| `admin.svc`, `super-admin.svc` | pods of the hosting cluster |
| `admin.conf`, `super-admin.conf` | everybody who reaches `host` or the load balancer; without either it holds the address inside the cluster |

For a look from your computer, without a load balancer:

```bash
kubectl -n tenant-example get tenantsecret kuberoot-demo-admin-kubeconfig -o jsonpath='{.data.admin\.svc}' \
  | base64 -d | sed 's#server: .*#server: https://127.0.0.1:6443#' >kuberoot.conf
kubectl -n tenant-example port-forward deployment/kuberoot-demo-provisioner 6443:6443
```

```bash
kubectl --kubeconfig kuberoot.conf get nodes
kubectl --kubeconfig kuberoot.conf get disks,bootentries,nodeservices
```

The second command shows the machine: its disks, the systems it can boot and the services it runs. `router` and `iot` answer only the second, because they have no kubelet and so no `nodes`.

On `edge`, `observability` and `ai`, kubepkg installs more. On the others you create the resources of the distribution, such as a `FirewallZone` on the router or a `Device` on iot.

On `hypervisor` and `workstation`, set `replicas: 1` in every `VirtualMachine` and `Workspace`. By default their disks are kept on three nodes, and with one node they would stay `Pending`.

## What happens to the data

A node keeps its system, the images and the volumes of its pods on one disk. Without a `storageClass` that disk exists as long as the instance of its virtual machine. A reboot from inside keeps it. A restart from Cozystack, an eviction or the failure of the host gives the machine a new, empty one.

**Three nodes** repair that. kuberoot-provisioner installs the machine again and lets it join, and the cluster keeps answering, as long as only one node is affected at a time. In our tests a node was a member again after two and a half to three minutes. Volumes of pods that were on the lost disk stay lost.

**A single node** starts with an empty cluster. Set `storageClass` to keep the disk: in our test the node was back about a minute after its instance was replaced, with its cluster and the pods in it. Three nodes can't have one, because a restarted machine gets a new address, and the members of the cluster's store know each other by address.

Everything in the cluster is lost if all three nodes lose their disks at once.

## Settings

| Setting | Default | |
|---|---|---|
| `distribution` | `edge` | See above |
| `nodes` | `1` | 1 or 3. Set it before the first installation |
| `cores` | `2` | vCPUs of a node |
| `memory` | `4Gi` | Memory of a node |
| `memoryRequest` | `1Gi` | What the host sets aside for a node. Less than `memory` fits more nodes on a host, which may run out of memory and stop some. Empty means all of `memory` |
| `diskSize` | `20Gi` | Disk of a node |
| `storageClass` | empty | A persistent disk, for a single node |
| `external` | `false` | Publish the API through a load balancer |
| `host` | empty | Name or address for access from outside. It goes into the certificate, so set it before the first installation |
| `args` | none | More kernel arguments, such as `kuberoot.pod-cidr=10.50.0.0/16`. The [README](../../../../../../README.md) names them where it describes what they do |
| `image` | empty | Another boot image, see [the catalog's README](../../../../../README.md#boot-another-image) |

`cores` and `memory` can change later and take effect when the machines restart, which gives machines without a `storageClass` new disks. With three nodes, restart one at a time and wait until `kubectl get nodes` shows it as Ready.

## Look at an installation

```bash
kubectl -n tenant-example get vmi -l app.kubernetes.io/instance=kuberoot-demo
kubectl -n tenant-example logs deployment/kuberoot-demo-provisioner
```

The log has one line for every change: a machine that runs from its boot media, its installation, its restart from its own disk, and the moment it is ready, or the reason why it is not.
