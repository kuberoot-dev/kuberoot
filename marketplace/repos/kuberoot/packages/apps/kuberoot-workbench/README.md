# Kuberoot Workbench

Orders a kuberoot cluster, the handbook, and the labs as one application. Each part is a separate release, `kuberoot-workbench-<name>-cluster`, `-handbook`, and `-lab`, and each can be left out.

The administrator's kubeconfig is in the Secret `kuberoot-workbench-<name>-cluster-admin-kubeconfig`. Set `storageClass` if the data in the cluster matters: without it a node loses its disk when its virtual machine restarts. The other settings of the cluster keep the defaults of the kuberoot application. For different ones, order that application by itself.
