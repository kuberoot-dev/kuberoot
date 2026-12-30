# Installing kuberoot

[What kuberoot is](README.md)

There are two things to install here. **kuberoot** is a family of small Kubernetes distributions, each a complete system that boots on a machine of its own. **kubepkg** is a package manager that you add to a Kubernetes cluster you already have.

## What you will get

| Application | What it gives you | Cozystack | Any Kubernetes | Your own computer |
|---|---|---|---|---|
| kuberoot | A new Kubernetes cluster of one distribution, on virtual machines that boot its image | yes | yes, with KubeVirt | yes, in a virtual machine |
| kubepkg | A package manager that shows what it will change before it changes it, and rolls back | yes, in a cluster that you ordered there | yes | with kind |
| kuberoot Handbook | This documentation as a site | yes | yes | [online](https://kuberoot-dev.github.io/kuberoot/handbook/) |
| kuberoot Lab | Five exercises with the code of both projects, in the browser | yes | yes | [online](https://kuberoot-dev.github.io/kuberoot/lab/) |
| kuberoot Workbench | A cluster, the handbook and the labs in one order | yes | no: it needs Flux and the catalog of Cozystack; install the three | no |

On a real machine, read [On bare hardware](#on-bare-hardware).

## In Cozystack

### What you need

- Cozystack 1.7.1 or later, the first release whose `cozypkg` checks the signature of a repository.
- For connecting it, administrator access to the Cozystack cluster, and the command `flux`, which `cozypkg` calls. The [Flux documentation](https://fluxcd.io/flux/installation/#install-the-flux-cli) says how to install it. For ordering, the kubeconfig of a tenant or the role `super-admin` in it. The role `admin` covers only the applications that come with Cozystack.
- For a kuberoot cluster, virtual machines in Cozystack. Its nodes request 1 GiB of memory each unless you change `memoryRequest`, and may use 4 GiB. They take no volume unless you choose a storage class; their disks then lie on the host that runs them, 20 GiB for a node at most.
- For the distributions `hypervisor` and `workstation`, hosts that allow nested virtualization.
- For kubepkg, a cluster ordered as Cozystack's own **Kubernetes** application in the same tenant.

### Get cozypkg

Linux, amd64 (for arm64 replace `amd64` in all names):

```bash
curl -fsSLO https://github.com/cozystack/cozystack/releases/download/v1.8.1/cozypkg-linux-amd64.tar.gz
curl -fsSLO https://github.com/cozystack/cozystack/releases/download/v1.8.1/cozypkg-checksums.txt
sha256sum --check --ignore-missing cozypkg-checksums.txt
tar -xzf cozypkg-linux-amd64.tar.gz cozypkg
sudo install cozypkg /usr/local/bin/
```

macOS, Apple silicon (for Intel replace `arm64` with `amd64`):

```bash
curl -fsSLO https://github.com/cozystack/cozystack/releases/download/v1.8.1/cozypkg-darwin-arm64.tar.gz
curl -fsSLO https://github.com/cozystack/cozystack/releases/download/v1.8.1/cozypkg-checksums.txt
shasum -a 256 --check --ignore-missing cozypkg-checksums.txt
tar -xzf cozypkg-darwin-arm64.tar.gz cozypkg
sudo install cozypkg /usr/local/bin/
```

### Administrator: connect the repository

```bash
cozypkg tap oci://ghcr.io/kuberoot-dev/kuberoot/catalog:v0.1.1
```

This registers the repository and installs nothing. To put its applications into the catalog, create a `Package`:

```bash
kubectl apply -f - <<'EOF'
apiVersion: cozystack.io/v1alpha1
kind: Package
metadata:
  name: kuberoot.apps
spec:
  variant: default
EOF
```

`cozypkg add kuberoot.apps` creates the same `Package` and asks for the variant in the terminal. There is one, so press Enter:

```
PackageSource: kuberoot.apps
Available variants:
  1. default
Select variant [1]:
```

`cozypkg` 1.8.1 can also ask about packages of the platform itself that this catalog does not need, such as `cozystack.keycloak`, and Enter installs them. If you see such a question, press Ctrl-C: nothing is created before the last answer. The manifest of the `Package` asks nothing.

The applications are there when this lists five:

```bash
kubectl get applicationdefinitions | grep -E 'kuberoot|kubepkg'
```

The API server of Cozystack then restarts to learn the new kinds, which takes up to three minutes. Until it is done, an order can fail with `no matches for kind`. Wait for it:

```bash
until kubectl api-resources --api-group=apps.cozystack.io 2>/dev/null | grep kuberoot; do sleep 5; done
kubectl -n cozy-system rollout status deployment/cozystack-api
```

### Tenant: order a cluster

In the dashboard, open **Kubernetes Distributions** in the catalog, choose **kuberoot**, give it a name and press the button that creates it. All settings have defaults, which give a cluster of one `edge` node.

The same as a manifest, for a tenant called `example`:

```yaml
apiVersion: apps.cozystack.io/v1alpha1
kind: Kuberoot
metadata:
  name: demo
  namespace: tenant-example
spec:
  distribution: edge
  nodes: 1
```

The cluster is ready when its kubeconfig exists. One node takes a minute or two, three nodes about four minutes, and longer on a busy host:

```bash
kubectl -n tenant-example wait tenantsecret/kuberoot-demo-admin-kubeconfig --for=create --timeout=15m
```

### Use the cluster

From your computer, through the Cozystack cluster:

```bash
kubectl -n tenant-example get tenantsecret kuberoot-demo-admin-kubeconfig -o jsonpath='{.data.admin\.svc}' \
  | base64 -d | sed 's#server: .*#server: https://127.0.0.1:6443#' >kuberoot.conf
kubectl -n tenant-example port-forward deployment/kuberoot-demo-provisioner 6443:6443
```

Forwarding a port, here and below, takes the rights of a platform administrator: the roles of a tenant do not include it.

In another terminal:

```bash
kubectl --kubeconfig kuberoot.conf get nodes
```

Pods of the same tenant use the key `admin.svc` of that Secret as it is. For an address of its own, order the cluster with `external: true`; the key `admin.conf` then holds a kubeconfig that works from anywhere the address is reached.

[kuberoot in Cozystack](marketplace/repos/kuberoot/packages/apps/kuberoot/README.md) explains the distributions and all settings.

### Tenant: add kubepkg to a cluster

If the tenant has a cluster called `apps`, ordered as Cozystack's own **Kubernetes** application, this installs kubepkg into it. A kuberoot cluster has kubepkg from the start.

```yaml
apiVersion: apps.cozystack.io/v1alpha1
kind: Kubepkg
metadata:
  name: apps
  namespace: tenant-example
spec:
  cluster: apps
```

[kubepkg in Cozystack](marketplace/repos/kuberoot/packages/apps/kubepkg/README.md) continues from here.

The handbook and the labs get an address when you set their `host`. Without one, `kubectl -n tenant-example port-forward service/kuberoot-lab-demo 8080:80` opens the labs at http://127.0.0.1:8080/lab/.

### Update and remove

To update, the administrator runs `cozypkg tap` with the new version. Running clusters follow in part: the provisioner is replaced at once, while a virtual machine keeps the image it started from until it is restarted.

A tenant removes an order in the dashboard, or with

```bash
kubectl -n tenant-example delete kuberoots.apps.cozystack.io demo
```

This deletes the machines with their disks, and the kubeconfig. The administrator takes the applications out of the catalog with

```bash
cozypkg del kuberoot.apps
cozypkg untap kuberoot.apps
```

Remove the orders first: afterwards nothing manages them any more.

## On any Kubernetes

### kubepkg

kubepkg needs a cluster in which you are the administrator, and Helm 3.8 or later.

```bash
helm install kubepkg oci://ghcr.io/kuberoot-dev/charts/kubepkg --version 1.3.1 \
  --namespace kubepkg-system --create-namespace --wait
```

Get the command `kubepkg` for your computer:

```bash
os=$(uname -s | tr '[:upper:]' '[:lower:]')
arch=$(uname -m | sed 's/x86_64/amd64/; s/aarch64/arm64/')
curl -fsSLO "https://github.com/kuberoot-dev/kubepkg/releases/download/v1.3.1/kubepkg-${os}-${arch}"
curl -fsSLO https://github.com/kuberoot-dev/kubepkg/releases/download/v1.3.1/SHA256SUMS
sha256sum --check --ignore-missing SHA256SUMS   # on macOS: shasum -a 256 --check --ignore-missing SHA256SUMS
sudo install "kubepkg-${os}-${arch}" /usr/local/bin/kubepkg
```

Subscribe the cluster to a repository. This one belongs to the project, and its index is signed:

```bash
curl -fsSLO https://raw.githubusercontent.com/kuberoot-dev/kubepkg-recipes/main/keys/index.pub
kubepkg repo add main https://kuberoot-dev.github.io/kubepkg-recipes/index.yaml --public-key index.pub
```

Look at what an installation would do, then do it:

```bash
kubepkg search cert-manager
kubepkg plan cert-manager
kubepkg install cert-manager --yes
kubepkg list
```

`kubepkg remove cert-manager --yes` removes the package. `helm uninstall kubepkg --namespace kubepkg-system` removes kubepkg. The custom resource definitions of both stay behind, with whatever objects of theirs still exist.

### A kuberoot cluster on KubeVirt

A node of kuberoot is a whole machine, so inside another Kubernetes cluster it needs [KubeVirt](https://kubevirt.io), which runs virtual machines as pods. The hosts need `/dev/kvm`. If KubeVirt is not installed yet, an administrator installs it:

```bash
kubectl apply -f https://github.com/kubevirt/kubevirt/releases/download/v1.9.0/kubevirt-operator.yaml
kubectl apply -f https://github.com/kubevirt/kubevirt/releases/download/v1.9.0/kubevirt-cr.yaml
kubectl -n kubevirt wait kubevirt/kubevirt --for=condition=Available --timeout=15m
```

In a cluster made by kind, let its node answer ARP requests for the pods. Without this the virtual machine starts, but no other pod reaches it. For a cluster called `kind`, which is kind's own default:

```bash
docker exec kind-control-plane sysctl -w net.ipv4.conf.all.proxy_arp=1
```

A machine uses the address of its pod and looks for the other pods on its own network segment, while kind connects every pod by a link of its own. We have tested this application on kind with this setting. In another cluster whose network routes between pods the hosts may need the same.

After that you need rights in one namespace only:

```bash
helm install demo oci://ghcr.io/kuberoot-dev/charts/kuberoot --version 0.1.1 \
  --namespace kuberoot --create-namespace
kubectl -n kuberoot wait secret/demo-admin-kubeconfig --for=create --timeout=15m
```

Its API:

```bash
kubectl -n kuberoot get secret demo-admin-kubeconfig -o jsonpath='{.data.admin\.svc}' \
  | base64 -d | sed 's#server: .*#server: https://127.0.0.1:6443#' >kuberoot.conf
kubectl -n kuberoot port-forward deployment/demo-provisioner 6443:6443
```

In another terminal:

```bash
kubectl --kubeconfig kuberoot.conf get nodes
```

The API answers first. A node may still say `NotReady` when you look for the first time.

The settings of the application are the values of the chart, for example `--set distribution=router` or `--set nodes=3`. `storageClass` also needs KubeVirt's [Containerized Data Importer](https://github.com/kubevirt/containerized-data-importer), which Cozystack includes. Without KubeVirt, boot kuberoot [in a virtual machine of your own](#on-your-own-computer).

The handbook and the labs need nothing but a cluster:

```bash
helm install kuberoot-handbook oci://ghcr.io/kuberoot-dev/charts/kuberoot-handbook --version 0.1.1 --namespace kuberoot --create-namespace --wait
helm install kuberoot-lab oci://ghcr.io/kuberoot-dev/charts/kuberoot-lab --version 0.1.1 --namespace kuberoot --wait
kubectl -n kuberoot port-forward service/kuberoot-lab 8080:80
```

The labs are then at http://127.0.0.1:8080/lab/.

`helm uninstall demo --namespace kuberoot` removes the cluster with everything in it.

## On your own computer

The handbook and the labs are [online](https://kuberoot-dev.github.io/kuberoot/). kubepkg works in any local cluster, such as one made by [kind](https://kind.sigs.k8s.io), with the commands [above](#kubepkg). A kuberoot node boots in a virtual machine.

### Make the boot disk

On Linux with an x86-64 processor:

```bash
VERSION=v0.3.0
for f in SHA256SUMS mkimage-linux-amd64 edge-amd64-{VERSION,vmlinuz.efi,initrd.cpio,rootfs.squashfs,systemd-boot.efi}; do
  curl -fLO --no-progress-meter "https://github.com/kuberoot-dev/kuberoot/releases/download/${VERSION}/${f}"
done
sha256sum --check --ignore-missing SHA256SUMS
mkdir edge
for f in VERSION vmlinuz.efi initrd.cpio rootfs.squashfs systemd-boot.efi; do mv "edge-amd64-${f}" "edge/${f}"; done
install -m 0755 mkimage-linux-amd64 mkimage
./mkimage -artifacts edge -arch amd64 -version "${VERSION#v}" -trust trust -out kuberoot.img
```

On another computer take its own `mkimage`: `mkimage-linux-arm64`, `mkimage-darwin-arm64`, `mkimage-darwin-amd64` or `mkimage-windows-amd64.exe`. For a node with an Arm processor replace `amd64` in the names of the `edge` files and after `-arch` with `arm64`. macOS checks with `shasum -a 256 --check --ignore-missing SHA256SUMS`.

`mkimage` makes a certificate authority for this node in the directory `trust` and puts what the node needs of it on the disk. Keep the directory. A node has no password and no shell, and nobody can manage it without these keys.

### In a virtual machine

This needs QEMU with KVM and the OVMF firmware; on Debian and Ubuntu the packages are `qemu-system-x86`, `qemu-utils` and `ovmf`.

```bash
qemu-img create -f qcow2 disk.qcow2 20G
cp /usr/share/OVMF/OVMF_VARS_4M.fd vars.fd
qemu-system-x86_64 -name kuberoot -machine q35,accel=kvm -cpu host -smp 2 -m 4096 \
  -drive if=pflash,format=raw,unit=0,readonly=on,file=/usr/share/OVMF/OVMF_CODE_4M.fd \
  -drive if=pflash,format=raw,unit=1,file=vars.fd \
  -drive if=virtio,format=qcow2,file=disk.qcow2 \
  -drive if=virtio,format=raw,file=kuberoot.img \
  -nic user,model=virtio-net-pci,hostfwd=tcp:127.0.0.1:50000-:50000,hostfwd=tcp:127.0.0.1:6443-:6443 \
  -serial file:console.log -display none -daemonize
```

The machine runs from the boot disk now, and its own disk is empty. Tell kubectl where it is, and look at its disks. The first answer can take half a minute:

```bash
sed -i "s/NODE-ADDRESS/127.0.0.1/" trust/admin.kubeconfig
kubectl --kubeconfig trust/admin.kubeconfig get disks
```

`vda` is the empty disk. Install kuberoot onto it:

```bash
kubectl --kubeconfig trust/admin.kubeconfig apply -f - <<'EOF'
apiVersion: node.kuberoot.dev/v1alpha1
kind: Installation
metadata:
  name: vda
spec:
  disk: vda
  reboot: true
EOF
```

The machine restarts from its own disk. About a minute later it is a cluster, and gives you a kubeconfig for it:

```bash
kubectl --kubeconfig trust/admin.kubeconfig get kubeconfigs admin -o jsonpath='{.kubeconfig}' >kuberoot.conf
kubectl --kubeconfig kuberoot.conf get nodes
```

`trust/admin.kubeconfig` manages the machine: its disks, its upgrades and its services. `kuberoot.conf` belongs to the Kubernetes cluster that runs on it. To stop the machine, end the process: `pkill -f 'qemu-system-x86_64 -name kuberoot'`.

### On bare hardware

The steps are the same, with a USB stick in place of the second disk. The computer needs UEFI firmware with Secure Boot switched off, 2 GiB of memory, a wired network with DHCP, and a disk whose contents you can do without.

Find the name of the stick with `lsblk`, and write the image to it. This erases the stick, here `/dev/sdX`:

```bash
sudo dd if=kuberoot.img of=/dev/sdX bs=4M conv=fsync status=progress
```

Boot the computer from the stick. Read its address from your DHCP server or from its screen, and put it into `trust/admin.kubeconfig` in place of `NODE-ADDRESS`. List the disks, and use the name of the right one in the `Installation` in place of `vda`:

```bash
kubectl --kubeconfig trust/admin.kubeconfig get disks
```

The installation erases that disk. Take the stick out when the computer restarts. [Installing and upgrading](README.md#installing-and-upgrading) explains the resources used here, and [Several control planes](README.md#several-control-planes) adds more machines.

## When it does not work

`kuberoot-demo` and `tenant-example` stand for your release and its namespace.

**The kubeconfig does not appear.** The provisioner says what it is waiting for. Its log has one line for every change of a machine:

```console
$ kubectl -n tenant-example logs deployment/kuberoot-demo-provisioner
kuberoot-demo-0: not started
kuberoot-demo-0: no answer: Get "https://10.244.0.37:50000/...": connect: no route to host
kuberoot-demo-0: runs from its boot media
kuberoot-demo-0: installing onto its disk
kuberoot-demo-0: installing
kuberoot-demo-0: runs from its disk, not ready yet: readyz: etcd-readiness, ...
kuberoot-demo-0: ready
```

- It stays at `not started`: look at the machine and its pod with `kubectl -n tenant-example get vmi,pods` and `kubectl -n tenant-example get events --sort-by=.lastTimestamp`. A message with `exceeded quota` means that the quota of the namespace is too small for the machine; free some or ask the administrator for more. `didn't have free resources (cpu, memory)` or `Insufficient devices.kubevirt.io/kvm` mean that no host has room, or none has `/dev/kvm`.
- It stays at `no answer`: on a busy host the first boot has taken us two and a half minutes. After ten minutes delete the machine's instance, `kubectl -n tenant-example delete vmi kuberoot-demo-0`, and it starts again. If it still gets no answer, although `kubectl -n tenant-example logs -l kubevirt.io=virt-launcher -c guest-console-log --tail=-1 | grep eth0` shows the address of the node, the network does not carry traffic from pods to the machine. [On kind](#a-kuberoot-cluster-on-kubevirt) one setting repairs that.

**`kubectl port-forward service/kuberoot-demo` says `invalid service ... Service is defined without a selector`.** Forward to `deployment/kuberoot-demo-provisioner`, as above. It passes connections on to the nodes.

**`kubectl port-forward` says `unable to listen on any of the requested ports`.** Something on your computer uses port 6443 already, such as another cluster. Take another one in both places, for example `26443:6443` and `https://127.0.0.1:26443`. If you miss this message, kubectl talks to that other program and fails with a timeout or a certificate error.

**A kubeconfig from the key `admin.conf` does not connect from outside.** Without `external: true` or a `host` this key holds the address inside the cluster. Both have to be set when the cluster is ordered, because the address is part of the certificate.

**The cluster is empty after a restart.** A single node without a `storageClass` gets a new disk with every new instance of its virtual machine. [What happens to the data](marketplace/repos/kuberoot/packages/apps/kuberoot/README.md#what-happens-to-the-data) says how to avoid it.

**`kubepkg repo add` says that the index is not signed by a trusted key**, or the subscription does not become ready. Take the key again from the address above, and look at the reason:

```bash
kubectl get repositories.kubepkg.dev main -o jsonpath='{.status.conditions[*].message}'
```

**On your own computer kubectl says `connection refused`.** The machine is still booting. Its last messages are in `console.log`. If the file is empty, the firmware found no boot disk: check the path of `kuberoot.img`. `Could not access KVM kernel module` from QEMU means that your user can't open `/dev/kvm`, or that virtualization is switched off in the firmware of the computer.

If none of this helps, [open an issue](https://github.com/kuberoot-dev/kuberoot/issues) with the log of the provisioner or `console.log`.
