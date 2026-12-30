# The kuberoot catalog for Cozystack

This directory is a package repository for the [Cozystack](https://cozystack.io) marketplace. After an administrator connects it, tenants find five applications under **Kubernetes Distributions**:

| Application | Kind | What it installs |
|---|---|---|
| [kuberoot](repos/kuberoot/packages/apps/kuberoot/README.md) | `Kuberoot` | A cluster of one of the distributions, on virtual machines of the tenant |
| [kubepkg](repos/kuberoot/packages/apps/kubepkg/README.md) | `Kubepkg` | The package manager, in a Kubernetes cluster that the tenant has already |
| [kuberoot-handbook](repos/kuberoot/packages/apps/kuberoot-handbook/README.md) | `KuberootHandbook` | The documentation |
| [kuberoot-lab](repos/kuberoot/packages/apps/kuberoot-lab/README.md) | `KuberootLab` | Five exercises in the browser |
| [kuberoot-workbench](repos/kuberoot/packages/apps/kuberoot-workbench/README.md) | `KuberootWorkbench` | A cluster, the handbook and the labs in one order |

[The installation guide](../INSTALL.md) says how to connect it and how to order from it.

The artifact and the images are signed by the workflows of this repository, without a key that somebody would have to keep:

```bash
cosign verify ghcr.io/kuberoot-dev/kuberoot/catalog:v0.1.0 \
  --certificate-identity https://github.com/kuberoot-dev/kuberoot/.github/workflows/publish.yml@refs/heads/main \
  --certificate-oidc-issuer https://token.actions.githubusercontent.com
```

## How a cluster comes up

kuberoot has no installer to run over SSH, and an ordinary way to install it is by hand: write media with your own keys, boot from it, and send an `Installation` to the node. Here `kuberoot-provisioner`, one small pod for each order, does the same.

1. It makes the keys that the machines trust and writes a settings disk for each of them, a Secret that KubeVirt attaches as an ISO image labelled `KUBEROOT-SEED`. The machines wait for this Secret. No key is in the chart, in the release or in the boot image.
2. The machine boots from its boot media, a containerDisk that is the same for everybody. kinit finds the settings disk and opens the node API with the keys on it.
3. The provisioner sends an `Installation` for the empty disk. The machine restarts from that disk.
4. The first machine that is ready founds the cluster. The others join it with a `JoinTicket` and a `Membership`, one at a time, and become members of its etcd.
5. The provisioner copies the administrator's kubeconfig from a node into the Secret `<release>-admin-kubeconfig`, and points the Service at the machines that are ready. The Service has no selector, because a machine with a new disk serves an API too, that of an empty cluster of its own, until it has joined.

It goes on looking. A machine that comes back with an empty disk goes through the steps from 3 on, and the ticket removes its predecessor from the store. The decisions are one function without side effects, `Plan` in [pkg/provision](../pkg/provision/plan.go). The first lab runs it.

The machine's network interface is bridged to its pod, so a node has the address of its pod, and nodes reach each other without a tunnel. That address changes when KubeVirt makes a new instance.

## Boot another image

A distribution built on kuberoot needs no chart of its own to run here. Its image has to be a containerDisk with media made by kuberoot's `mkimage`, from kuberoot 0.3.0 or later: earlier releases don't read the settings disk.

1. Build the distribution. The result is a directory with `vmlinuz.efi`, `initrd.cpio`, `rootfs.squashfs`, `systemd-boot.efi` and `VERSION`.
2. Make the containerDisk from it with this repository's script. It puts neither keys nor settings on the disk, so the image can be public.

   ```bash
   marketplace/tools/node-disk.sh out/amd64 amd64 ghcr.io/example/mydistro/node:v1.0.0
   docker push ghcr.io/example/mydistro/node:v1.0.0
   ```

3. Order `Kuberoot` with `image` set to it. `distribution` then only says which sizes, which number of nodes and which ports are accepted; choose the one your profile is derived from. `args` takes the kernel arguments of your distribution.

A catalog of your own can offer it under its own name. Its application renders a HelmRelease that takes the chart from this catalog, `chartRef` to the ExternalArtifact `kuberoot-apps-default-kuberoot` in `cozy-system`, and sets `image`; [the workbench](repos/kuberoot/packages/apps/kuberoot-workbench/templates/_helpers.tpl) does that. The administrator has to connect this catalog as well. To depend on nothing, copy the chart instead and add your image to `files/distributions.yaml`. The chart and the provisioner know nothing about a distribution beyond that file.

What the provisioner expects of a node is the node API on port 50000, the resources `osconfigs`, `disks`, `installations`, `kubeconfigs`, `jointickets` and `memberships` in it, and the Kubernetes API on port 6443. For three nodes the control plane has to run on etcd.

## Why this way

**Virtual machines** because a distribution is a kernel, an init and a node. Cozystack's own Kubernetes application runs the control plane as pods, which would leave nothing of kuberoot to try.

**The project's own image** because it installs in a minute and is what you would run on hardware. Nothing of another distribution is under it.

**A controller instead of a Job** because three nodes without persistent volumes are only worth having if somebody brings a lost one back.

**kubepkg into a Cozystack cluster**, because every kuberoot distribution with pods has it already. Its chart is a copy of the published one, and `make vendor` compares them.

## What can't be ordered

- `rt` promises that a program meets deadlines of microseconds. That needs CPUs that belong to the machine, a host whose own kernel does not interrupt them, and a clock that is not emulated. A virtual machine on a shared host has none of these.
- `slim` exists for riscv64 only, where it runs in the emulator of a training site.

## The handbook and the labs

`site/` turns the Markdown of this repository into the handbook and fails on a link that leads nowhere. `labs/` compiles the code of kuberoot and kubepkg to WebAssembly. The applications that serve them share one image, `ghcr.io/kuberoot-dev/kuberoot/site`, and the same files are published on GitHub Pages.

Four packages of kuberoot also hold servers and clients that a browser can't run. For the build, `labs/build.sh` leaves those files out and changes none of the others. The module has 29 MB, or 6 MB compressed.

## Work on it

```bash
make -C marketplace check       # charts, entries, references; every check is also tried on a broken copy
make -C marketplace vendor      # the copy of kubepkg's chart is the published one
make -C marketplace validate    # Cozystack's validator; tools/cozypkg.sh downloads it
make -C marketplace gen         # the catalog entries, after a change of a schema, an icon or appdefs.yaml
make -C marketplace lab-test    # builds the site and solves every lab in a browser, needs Docker
```

`tools/sandbox-e2e.sh` installs the applications into a namespace with helm, on any cluster with KubeVirt, and uses what they made: it routes through the router, overheats a press on iot, asks a model on ai, and erases a node of three.

## Publish a version

The catalog has versions of its own. Its charts name the kuberoot release whose images they boot.

1. Release kuberoot with a tag `vX.Y.Z`. Then run `gh workflow run images.yml --ref main -f tag=vX.Y.Z`, which builds the boot image of every distribution in `files/distributions.yaml`, and the provisioner's. Set that version in `files/distributions.yaml`, in `provisionerImage` and in the chart's `appVersion`.
2. Set the catalog's version in `index/kuberoot.yaml`, in the `image` of the handbook and the lab, and in `INSTALL.md`, and run `make gen check`.
3. After the merge, push the tag `catalog-vX.Y.Z`.
4. Run `gh workflow run publish.yml --ref main -f version=vX.Y.Z`. It has to run from `main`: the ref is part of the identity that signs, and the index names one identity for all versions.

New packages on ghcr.io are private until somebody makes them public in their settings.
