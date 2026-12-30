{{- /*
A virtual machine that boots any image made with kuberoot's mkimage. Its disks,
in the order the firmware tries them:

  system    empty at first; the installation makes it bootable
  media     the image, a containerDisk
  settings  the Secret <name>-seed, which kuberoot-provisioner writes: the
            node's name, its kernel arguments and the trust of its node API

Arguments: root, name, image, nested (hand the host's virtualization on).
*/ -}}
{{- define "kuberoot.machine" -}}
{{- $v := .root.Values }}
apiVersion: kubevirt.io/v1
kind: VirtualMachine
metadata:
  name: {{ .name }}
  labels: {{- include "kuberoot.labels" .root | nindent 4 }}
spec:
  runStrategy: Always
  {{- if $v.storageClass }}
  dataVolumeTemplates:
    - metadata:
        name: {{ .name }}
      spec:
        source: { blank: {} }
        storage:
          storageClassName: {{ $v.storageClass | quote }}
          resources: { requests: { storage: {{ $v.diskSize }} } }
  {{- end }}
  template:
    metadata:
      labels:
        {{- include "kuberoot.selector" .root | nindent 8 }}
        kuberoot.dev/node: {{ .name }}
    spec:
      evictionStrategy: None
      terminationGracePeriodSeconds: 60
      affinity:
        podAntiAffinity:
          preferredDuringSchedulingIgnoredDuringExecution:
            - weight: 100
              podAffinityTerm:
                topologyKey: kubernetes.io/hostname
                labelSelector:
                  matchLabels: {{- include "kuberoot.selector" .root | nindent 20 }}
      domain:
        cpu:
          cores: {{ $v.cores }}
          {{- if .nested }}
          model: host-passthrough
          {{- end }}
        memory:
          guest: {{ $v.memory }}
        firmware:
          bootloader: { efi: { secureBoot: false } }
        resources:
          requests:
            cpu: {{ mul 50 $v.cores }}m
            memory: {{ $v.memoryRequest | default $v.memory }}
          limits:
            cpu: {{ $v.cores | quote }}
            memory: {{ $v.memory }}
        devices:
          rng: {}
          disks:
            - { name: system, bootOrder: 1, disk: { bus: virtio } }
            - { name: media, bootOrder: 2, disk: { bus: virtio } }
            - { name: settings, disk: { bus: virtio } }
          # The node's address has to be the pod's: nodes and clients reach it there.
          interfaces:
            - { name: default, bridge: {} }
      networks:
        - { name: default, pod: {} }
      volumes:
        - name: system
          {{- if $v.storageClass }}
          dataVolume: { name: {{ .name }} }
          {{- else }}
          emptyDisk: { capacity: {{ $v.diskSize }} }
          {{- end }}
        - name: media
          containerDisk: { image: {{ .image | quote }} }
        - name: settings
          secret: { secretName: {{ .name }}-seed, volumeLabel: KUBEROOT-SEED }
{{- end }}
