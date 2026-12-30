# kubepkg in Cozystack

kubepkg installs software into Kubernetes. Packages say what they need, and before anything changes you see the plan. This application puts it into a cluster that you ordered as Cozystack's own **Kubernetes** application. A kuberoot cluster has it already.

## Order it

Set `cluster` to the name of the cluster as the dashboard shows it. For a cluster called `apps` in the tenant `example`:

```yaml
apiVersion: apps.cozystack.io/v1alpha1
kind: Kubepkg
metadata:
  name: apps
  namespace: tenant-example
spec:
  cluster: apps
```

The cluster needs a node for kubepkg's pod. The installation is finished when this says `True`:

```bash
kubectl -n tenant-example get helmrelease kubepkg-apps-operator
```

One cluster holds one kubepkg. A second order for the same cluster fails with a message about who owns the resources.

## Use it

Get the command as [the installation guide](../../../../../../INSTALL.md#kubepkg) says, and the kubeconfig of the cluster:

```bash
kubectl -n tenant-example get tenantsecret kubernetes-apps-admin-kubeconfig -o jsonpath='{.data.super-admin\.conf}' | base64 -d >apps.conf
export KUBECONFIG=$PWD/apps.conf
kubepkg search cert-manager
kubepkg plan cert-manager
kubepkg install cert-manager --yes
```

## Settings

| Setting | Default | |
|---|---|---|
| `cluster` | none | The Kubernetes cluster in this tenant. Required |
| `recipes` | `true` | Subscribe to [the project's repository](https://github.com/kuberoot-dev/kubepkg-recipes) under the name `main`. Its index is checked with the project's key |
| `repositories` | none | More repositories, each with `name`, `url` and `publicKeys` |
| `replicas` | `1` | Replicas of the operator; one works, the others wait |
| `imagePolicy` | `off` | What happens in the namespaces of packages to an image that no package pinned: `off`, `warn` or `enforce` |

Deleting the order removes the operator. The packages it installed keep running, and so do its custom resource definitions with your subscriptions in them.
