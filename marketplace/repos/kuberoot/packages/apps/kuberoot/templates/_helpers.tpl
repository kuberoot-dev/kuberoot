{{- define "kuberoot.selector" -}}
app.kubernetes.io/name: kuberoot
app.kubernetes.io/instance: {{ .Release.Name }}
{{- end }}

{{- define "kuberoot.labels" -}}
{{ include "kuberoot.selector" . }}
app.kubernetes.io/version: {{ .Chart.AppVersion | quote }}
app.kubernetes.io/managed-by: {{ .Release.Service }}
{{- end }}

{{- /* What files/distributions.yaml says about the chosen distribution, as YAML. */ -}}
{{- define "kuberoot.distribution" -}}
{{- $all := .Files.Get "files/distributions.yaml" | fromYaml }}
{{- $one := index $all .Values.distribution }}
{{- if not $one }}{{ fail (printf "no distribution %s; there are %s" .Values.distribution (keys $all | sortAlpha | join ", ")) }}{{ end }}
{{- toYaml $one }}
{{- end }}

{{- /* Mebibytes in a quantity such as 2Gi or 1536Mi; the schema allows only these two units. */ -}}
{{- define "kuberoot.mebibytes" -}}
{{- if hasSuffix "Gi" . -}}{{ mul 1024 (trimSuffix "Gi" . | int) }}{{- else -}}{{ trimSuffix "Mi" . | int }}{{- end -}}
{{- end }}

{{- /* What can't work is refused here, before a virtual machine starts. */ -}}
{{- define "kuberoot.check" -}}
{{- $v := .Values }}
{{- $d := include "kuberoot.distribution" . | fromYaml }}
{{- if gt (int $v.nodes) (int $d.maxNodes) }}
{{- fail (printf "%s runs on %v node, and nodes is %v" $v.distribution $d.maxNodes $v.nodes) }}
{{- end }}
{{- if lt (include "kuberoot.mebibytes" $v.memory | int) (include "kuberoot.mebibytes" $d.memory | int) }}
{{- fail (printf "memory is %s, and a node of %s needs at least %s" $v.memory $v.distribution $d.memory) }}
{{- end }}
{{- if and $v.memoryRequest (gt (include "kuberoot.mebibytes" $v.memoryRequest | int) (include "kuberoot.mebibytes" $v.memory | int)) }}
{{- fail (printf "memoryRequest is %s, more than memory, %s" $v.memoryRequest $v.memory) }}
{{- end }}
{{- if lt (trimSuffix "Gi" $v.diskSize | int) (trimSuffix "Gi" $d.disk | int) }}
{{- fail (printf "diskSize is %s, and a node of %s needs at least %s" $v.diskSize $v.distribution $d.disk) }}
{{- end }}
{{- if and $v.storageClass (gt (int $v.nodes) 1) }}
{{- fail "storageClass works with one node: a restarted virtual machine has a new address, and the cluster store of several nodes knows its members by theirs" }}
{{- end }}
{{- if gt (len .Release.Name) 50 }}
{{- fail (printf "the name %s is too long: node names are made from it, and 50 characters is the most that fits" .Release.Name) }}
{{- end }}
{{- end }}
