package v1alpha1

import metav1 "k8s.io/apimachinery/pkg/apis/meta/v1"

// OSConfig is the operating system of one node: its desired settings and what
// the node reports about itself. There is exactly one, named after the node.
// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
// +genclient:nonNamespaced
type OSConfig struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   OSConfigSpec   `json:"spec,omitempty"`
	Status OSConfigStatus `json:"status,omitempty"`
}

type OSConfigSpec struct {
	// Nameservers replace the DNS servers handed out by DHCP.
	// +listType=atomic
	Nameservers []string `json:"nameservers,omitempty"`
	// Sysctls are kernel parameters applied on top of the distro defaults.
	Sysctls map[string]string `json:"sysctls,omitempty"`
	// HugePages are the huge pages to reserve, by page size (2Mi, 1Gi) on
	// top of the distribution's; pods ask for them as hugepages-2Mi and
	// hugepages-1Gi. They are reserved at boot, before the kubelet starts
	// and counts them: a change takes effect at the next boot.
	HugePages map[string]int64 `json:"hugePages,omitempty"`
	// RebootRequestedAt reboots the node when set to a time after its last boot.
	RebootRequestedAt *metav1.Time `json:"rebootRequestedAt,omitempty"`
}

type OSConfigStatus struct {
	Distro        string `json:"distro,omitempty"`
	Version       string `json:"version,omitempty"`
	KernelVersion string `json:"kernelVersion,omitempty"`
	Architecture  string `json:"architecture,omitempty"`
	Hostname      string `json:"hostname,omitempty"`
	// +listType=atomic
	Addresses   []string    `json:"addresses,omitempty"`
	BootTime    metav1.Time `json:"bootTime,omitempty"`
	MemoryTotal int64       `json:"memoryTotal,omitempty"`
	MemoryFree  int64       `json:"memoryFree,omitempty"`
	// HugePages are the huge pages reserved now, per page size the kernel
	// supports.
	HugePages map[string]int64 `json:"hugePages,omitempty"`
	// GPUs the node's NVIDIA driver drives.
	// +listType=atomic
	GPUs []NodeGPU `json:"gpus,omitempty"`
	// StateStorage is the health of the state partition, mounted on /var:
	// the cluster store, the services' logs and the node's own state. It is
	// unset on a node without one, such as one running from live media.
	StateStorage *StateStorage `json:"stateStorage,omitempty"`
}

// StateStorage is what the node sees of its state partition, observed
// without writing to it.
type StateStorage struct {
	// State is Healthy; Full when less is free than the space reserve (5 %, at most 64 MiB); ReadOnly when
	// the kernel remounted it read-only after a filesystem error; Failing
	// when reading the device fails or does not finish.
	State string `json:"state"`
	// Message says why the state is not Healthy.
	Message string `json:"message,omitempty"`
	// Device is the block device of the partition.
	Device         string `json:"device,omitempty"`
	TotalBytes     int64  `json:"totalBytes,omitempty"`
	AvailableBytes int64  `json:"availableBytes,omitempty"`
	// Errors is how many errors the filesystem recorded since it was made.
	Errors int64 `json:"errors,omitempty"`
	// ReserveReleased: at this boot the partition was full, and the space
	// kept in reserve for the node was freed so its services could start.
	ReserveReleased bool `json:"reserveReleased,omitempty"`
}

// NodeGPU is a GPU of the node.
type NodeGPU struct {
	// Index is the GPU's device minor: /dev/nvidia<index>, and its name as a
	// CDI device, nvidia.com/gpu=<index>.
	Index int32  `json:"index"`
	Model string `json:"model,omitempty"`
	UUID  string `json:"uuid,omitempty"`
	BusID string `json:"busID,omitempty"`
}

// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
type OSConfigList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`

	Items []OSConfig `json:"items"`
}

// NodeService is one of the processes the node init supervises.
// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
// +genclient:nonNamespaced
type NodeService struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   NodeServiceSpec   `json:"spec,omitempty"`
	Status NodeServiceStatus `json:"status,omitempty"`
}

type NodeServiceSpec struct {
	// RestartedAt restarts the service whenever it changes, like kubectl rollout restart.
	RestartedAt *metav1.Time `json:"restartedAt,omitempty"`
}

type NodeServiceStatus struct {
	State     string      `json:"state,omitempty"`
	PID       int32       `json:"pid,omitempty"`
	Restarts  int32       `json:"restarts"`
	StartedAt metav1.Time `json:"startedAt,omitempty"`
	LastExit  string      `json:"lastExit,omitempty"`
	// MemoryBytes and CPUUsageSeconds come from the service cgroup.
	MemoryBytes     int64 `json:"memoryBytes,omitempty"`
	CPUUsageSeconds int64 `json:"cpuUsageSeconds,omitempty"`
	// Alternative is the build of the service this node runs, for a service
	// the distribution offers in alternative builds.
	Alternative string `json:"alternative,omitempty"`
}

// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
type NodeServiceList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`

	Items []NodeService `json:"items"`
}

// Kubeconfig is a credential for the Kubernetes cluster this node serves or belongs to.
// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
// +genclient:nonNamespaced
type Kubeconfig struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	// Server is the API server URL written into the kubeconfig.
	Server string `json:"server,omitempty"`
	// Kubeconfig is the complete file, ready to save.
	Kubeconfig string `json:"kubeconfig,omitempty"`
}

// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
type KubeconfigList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`

	Items []Kubeconfig `json:"items"`
}

// Disk is a block device of the node.
// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
// +genclient:nonNamespaced
type Disk struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Status DiskStatus `json:"status,omitempty"`
}

type DiskStatus struct {
	SizeBytes int64  `json:"sizeBytes,omitempty"`
	Model     string `json:"model,omitempty"`
	Removable bool   `json:"removable,omitempty"`
	// Role is what kuberoot uses the disk for: BootMedia, System or empty when free.
	Role string `json:"role,omitempty"`
	// +listType=atomic
	Partitions []DiskPartition `json:"partitions,omitempty"`
}

type DiskPartition struct {
	Name      string `json:"name"`
	Label     string `json:"label,omitempty"`
	SizeBytes int64  `json:"sizeBytes,omitempty"`
}

// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
type DiskList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`

	Items []Disk `json:"items"`
}

// Installation writes kuberoot from the boot media onto a disk of this node.
// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
// +genclient:nonNamespaced
type Installation struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   InstallationSpec   `json:"spec,omitempty"`
	Status InstallationStatus `json:"status,omitempty"`
}

type InstallationSpec struct {
	// Disk is the name of the target disk; everything on it is erased.
	Disk string `json:"disk"`
	// Reboot into the installed system when done.
	Reboot bool `json:"reboot,omitempty"`
	// Restore installs the state of a control plane from one of its state
	// backups instead of this node's own: the node comes back as that
	// control plane, with its identity, certificates and cluster store.
	Restore *InstallationRestore `json:"restore,omitempty"`
}

type InstallationRestore struct {
	// URL of the state archive, such as a presigned link to object storage.
	URL string `json:"url"`
	// SHA256 of the archive, as its StateBackup reports it. Required: the
	// archive holds the cluster's certificate authorities.
	Sha256 string `json:"sha256"`
	// Identity is the age secret key (AGE-SECRET-KEY-1...) an encrypted
	// archive opens with. It is used once and never shown back.
	Identity string `json:"identity,omitempty"`
}

type InstallationStatus struct {
	Phase       string       `json:"phase,omitempty"`
	Message     string       `json:"message,omitempty"`
	Progress    int32        `json:"progress"`
	StartedAt   *metav1.Time `json:"startedAt,omitempty"`
	CompletedAt *metav1.Time `json:"completedAt,omitempty"`
}

// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
type InstallationList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`

	Items []Installation `json:"items"`
}

// BootEntry is one of the two root slots as the bootloader sees it.
// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
// +genclient:nonNamespaced
type BootEntry struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   BootEntrySpec   `json:"spec,omitempty"`
	Status BootEntryStatus `json:"status,omitempty"`
}

type BootEntrySpec struct {
	// Preferred makes this slot the default for the next boot: a manual rollback.
	Preferred bool `json:"preferred,omitempty"`
}

type BootEntryStatus struct {
	// Failure is the last failed boot attempt, retained across reboots.
	Failure string `json:"failure,omitempty"`
	Release string `json:"release,omitempty"`
	// State is Good, Trying (on probation, with boot attempts left) or Bad.
	State       string `json:"state,omitempty"`
	TriesLeft   int32  `json:"triesLeft,omitempty"`
	Booted      bool   `json:"booted,omitempty"`
	Default     bool   `json:"default,omitempty"`
	SortVersion int32  `json:"sortVersion,omitempty"`
}

// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
type BootEntryList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`

	Items []BootEntry `json:"items"`
}

// Upgrade stages a new release into the inactive slot and boots it on probation.
// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
// +genclient:nonNamespaced
type Upgrade struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   UpgradeSpec   `json:"spec,omitempty"`
	Status UpgradeStatus `json:"status,omitempty"`
}

type UpgradeSpec struct {
	// URL of the release bundle.
	URL string `json:"url"`
	// SHA256 of the bundle; checked when set.
	Sha256 string `json:"sha256,omitempty"`
	// Reboot into the new slot when staged.
	Reboot bool `json:"reboot,omitempty"`
	// HealthChecks gate the new slot's probation on its workloads. When any
	// is set, the node must be Ready and every check must pass together for
	// the whole 30-second healthy window before the slot becomes Good; a
	// check that never passes within the five-minute probation fails the
	// attempt, and after the last attempt the node returns to its Good slot.
	// The checks are stored in the new slot's boot entry, so the release that
	// boots must understand them: an older one ignores them.
	// +listType=atomic
	// +optional
	HealthChecks []UpgradeHealthCheck `json:"healthChecks,omitempty"`
}

// UpgradeHealthCheck is one workload check: set url, or pods.
type UpgradeHealthCheck struct {
	// URL is fetched with GET from the node itself, without proxy, client
	// credentials or redirects; HTTPS verifies against the system roots.
	// +optional
	URL string `json:"url,omitempty"`
	// StatusCode the URL must answer with; 200 when unset.
	// +optional
	StatusCode int32 `json:"statusCode,omitempty"`
	// BodySHA256 is the SHA256 of the complete response body (at most 1 MiB).
	// +optional
	BodySHA256 string `json:"bodySHA256,omitempty"`
	// Pods must be Ready.
	// +optional
	Pods *UpgradePodsCheck `json:"pods,omitempty"`
}

// UpgradePodsCheck requires the selected pods scheduled on this node to be
// Ready: all of them, and at least minReady.
type UpgradePodsCheck struct {
	Namespace string `json:"namespace"`
	// Selector is a label selector, such as "app=web,tier!=batch".
	Selector string `json:"selector"`
	// MinReady is how many selected pods on this node must exist and be
	// Ready; 1 when unset.
	// +optional
	MinReady int32 `json:"minReady,omitempty"`
}

type UpgradeStatus struct {
	Phase    string `json:"phase,omitempty"`
	Message  string `json:"message,omitempty"`
	Progress int32  `json:"progress"`
	Slot     string `json:"slot,omitempty"`
	Release  string `json:"release,omitempty"`
}

// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
type UpgradeList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`

	Items []Upgrade `json:"items"`
}

// Membership makes this node a member of a cluster run by another node. There is
// at most one, named "cluster"; deleting it turns the node back into a
// standalone single-node cluster.
// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
// +genclient:nonNamespaced
type Membership struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   MembershipSpec   `json:"spec,omitempty"`
	Status MembershipStatus `json:"status,omitempty"`
}

type MembershipSpec struct {
	// Role of this node in the cluster: Worker, or ControlPlane, which runs
	// a member of the cluster store and an API server of its own.
	Role string `json:"role"`
	// Server is the cluster API server URL.
	Server string `json:"server"`
	// Servers are the API server URLs of every control plane; a worker given
	// them reaches whichever answers, through a balancer on the node.
	// +listType=atomic
	Servers []string `json:"servers,omitempty"`
	// ControlPlane is what a joining control plane shares with the others:
	// set for the ControlPlane role only.
	ControlPlane *ControlPlaneShare `json:"controlPlane,omitempty"`
	// ClusterCA is the PEM bundle of the cluster CA.
	ClusterCA string `json:"clusterCA"`
	// BootstrapToken lets the kubelet request its client certificate.
	BootstrapToken string `json:"bootstrapToken"`
	// FrontProxyCA is the PEM bundle the cluster API server forwards requests with.
	FrontProxyCA string `json:"frontProxyCA,omitempty"`
	// NodeAPICert and NodeAPIKey are the serving certificate, signed by the
	// cluster CA, the node API presents to the cluster.
	NodeAPICert string `json:"nodeAPICert"`
	NodeAPIKey  string `json:"nodeAPIKey"`
	// PodCIDR and ServiceCIDR are the cluster's address ranges.
	PodCIDR string `json:"podCIDR,omitempty"`
	// PodNetwork is how the cluster carries pod traffic between nodes
	// (vxlan, host-gw, or none when a CNI package does); every node of a
	// cluster must use the same.
	PodNetwork  string `json:"podNetwork,omitempty"`
	ServiceCIDR string `json:"serviceCIDR,omitempty"`
}

// ControlPlaneShare is the keys every control plane of a cluster holds the
// same, and the cluster store the new one joins. The node keeps the keys
// with its own and drops them from the membership.
type ControlPlaneShare struct {
	ClusterCAKey      string `json:"clusterCAKey"`
	FrontProxyCAKey   string `json:"frontProxyCAKey"`
	ServiceAccountKey string `json:"serviceAccountKey"`
	ServiceAccountPub string `json:"serviceAccountPub"`
	// EncryptionKey encrypts Secrets at rest; every API server needs the same.
	EncryptionKey string `json:"encryptionKey"`
	// EtcdCA and EtcdCAKey: the store's own authority, apart from the
	// cluster's, which also signs kubelets' certificates.
	EtcdCA    string `json:"etcdCA"`
	EtcdCAKey string `json:"etcdCAKey"`
	// EtcdInitialCluster names the store's members, this node among them,
	// as etcd's --initial-cluster does.
	EtcdInitialCluster string `json:"etcdInitialCluster"`
	// Store is the kind of store the node runs a member of: etcd when
	// empty, or kuberoot-store, the resource store lab in etcd's place.
	Store string `json:"store,omitempty"`
}

type MembershipStatus struct {
	Phase   string `json:"phase,omitempty"`
	Message string `json:"message,omitempty"`
}

// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
type MembershipList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`

	Items []Membership `json:"items"`
}

// JoinTicket is issued by the control plane node: everything another node needs
// to join, ready to apply to that node as a Membership.
// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
// +genclient:nonNamespaced
type JoinTicket struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   JoinTicketSpec   `json:"spec,omitempty"`
	Status JoinTicketStatus `json:"status,omitempty"`
}

type JoinTicketSpec struct {
	// NodeName is the node that will use the ticket; its node API certificate
	// is issued for this name only.
	NodeName string `json:"nodeName"`
	// Role the node joins as: Worker, the default, or ControlPlane.
	Role string `json:"role,omitempty"`
	// Address of a joining control plane, where the other members of the
	// cluster store reach it.
	Address string `json:"address,omitempty"`
	// TTL of the ticket and its bootstrap token: one hour by default, one day at most.
	TTL *metav1.Duration `json:"ttl,omitempty"`
}

type JoinTicketStatus struct {
	Expires *metav1.Time `json:"expires,omitempty"`
	// Membership is a complete Membership manifest for the joining node.
	Membership string `json:"membership,omitempty"`
}

// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
type JoinTicketList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`

	Items []JoinTicket `json:"items"`
}

// StateBackup is an archive of a control plane's state: its identity and
// certificates, the kubelet's credentials and a consistent snapshot of the
// cluster store. The node takes one on a schedule and on request (create
// one), keeps the latest locally and uploads them to object storage when
// kube-system/kuberoot-state-backup says where. Installation.spec.restore
// brings a control plane back from one.
// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
// +genclient:nonNamespaced
type StateBackup struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Status StateBackupStatus `json:"status,omitempty"`
}

type StateBackupStatus struct {
	CreatedAt metav1.Time `json:"createdAt"`
	SizeBytes int64       `json:"sizeBytes"`
	Sha256    string      `json:"sha256"`
	// Encrypted to the age recipients of kube-system/kuberoot-state-backup;
	// restoring it needs one of their identities.
	Encrypted bool `json:"encrypted,omitempty"`
	// Location in object storage once uploaded.
	Location string `json:"location,omitempty"`
	// Message says why the last upload failed.
	Message string `json:"message,omitempty"`
}

// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
type StateBackupList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`

	Items []StateBackup `json:"items"`
}

// Volume is a disk for virtual machines on this node: a file, replicated
// with DRBD to the same volume on other nodes when peers are given. The
// node it runs on is its primary.
// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
// +genclient:nonNamespaced
type Volume struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   VolumeSpec   `json:"spec,omitempty"`
	Status VolumeStatus `json:"status,omitempty"`
}

type VolumeSpec struct {
	SizeBytes int64 `json:"sizeBytes"`
	// Minor of the DRBD device, /dev/drbd<minor>, and its port; the same on
	// every node of the volume.
	Minor int32 `json:"minor"`
	Port  int32 `json:"port"`
	// NodeID of this node in the volume, unique among its peers.
	NodeID int32 `json:"nodeID"`
	// Peers are the volume on the other nodes.
	Peers []VolumePeer `json:"peers,omitempty"`
	// Primary: this node writes to the volume (runs the machine using it).
	Primary bool `json:"primary,omitempty"`
	// AllowTwoPrimaries lets a second node write while a machine moves
	// between them alive; only one of them runs it at any moment.
	AllowTwoPrimaries bool `json:"allowTwoPrimaries,omitempty"`
	// Image is written onto the volume when it is created, here: a URL of a
	// qcow2 or raw disk image. Only one node of a volume gets an image.
	Image string `json:"image,omitempty"`
}

type VolumePeer struct {
	Node    string `json:"node"`
	Address string `json:"address"`
	NodeID  int32  `json:"nodeID"`
}

type VolumeStatus struct {
	// Phase: Creating, Ready or Failed.
	Phase   string `json:"phase,omitempty"`
	Message string `json:"message,omitempty"`
	// Device to give a machine, such as /dev/drbd100.
	Device string `json:"device,omitempty"`
	// Role (Primary, Secondary) and DiskState (UpToDate, Inconsistent...) as DRBD reports them.
	Role      string `json:"role,omitempty"`
	DiskState string `json:"diskState,omitempty"`
	// Quorum: this node may write.
	Quorum bool `json:"quorum,omitempty"`
	// PeerStates: the connection to each peer; PeerDisks: their disks.
	PeerStates map[string]string `json:"peerStates,omitempty"`
	PeerDisks  map[string]string `json:"peerDisks,omitempty"`
	// ImageWritten: the volume's data exists, written here or synced from
	// a peer; an image is never written over it.
	ImageWritten bool `json:"imageWritten,omitempty"`
}

// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
type VolumeList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`

	Items []Volume `json:"items"`
}

// Machine is a virtual machine on this node, run by cloud-hypervisor on KVM
// with no pod and no libvirt.
// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
// +genclient:nonNamespaced
type Machine struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   MachineSpec   `json:"spec,omitempty"`
	Status MachineStatus `json:"status,omitempty"`
}

type MachineSpec struct {
	CPUs      int32 `json:"cpus"`
	MemoryMiB int64 `json:"memoryMiB"`
	// Volumes on this node, by name, as the machine's disks in order.
	Volumes []string `json:"volumes"`
	// MAC of the machine's network interface on the machines' network.
	MAC string `json:"mac,omitempty"`
	// Running: the machine is started when true and shut down when false.
	Running bool `json:"running"`
	// Receive starts the machine empty, waiting for a running machine to
	// arrive at this URL (tcp:<address>:<port>) and go on from there.
	Receive string `json:"receive,omitempty"`
	// SendTo sends the running machine, alive, to a node receiving it at
	// this URL; the machine then runs there, and stops here.
	SendTo string `json:"sendTo,omitempty"`
	// SystemSerial is the machine's DMI system serial number: cloud-init in
	// the guest reads its data source from it (ds=nocloud;s=<url>).
	SystemSerial string `json:"systemSerial,omitempty"`
}

type MachineStatus struct {
	// Phase: Starting, Running, Receiving, Sending, Sent, Stopped or Failed.
	Phase     string       `json:"phase,omitempty"`
	Message   string       `json:"message,omitempty"`
	PID       int32        `json:"pid,omitempty"`
	StartedAt *metav1.Time `json:"startedAt,omitempty"`
}

// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
type MachineList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`

	Items []Machine `json:"items"`
}

// ModelServer is a language model this node serves, run by llama-server as
// a process of the node: no pod, no container image.
// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
// +genclient:nonNamespaced
type ModelServer struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   ModelServerSpec   `json:"spec,omitempty"`
	Status ModelServerStatus `json:"status,omitempty"`
}

type ModelServerSpec struct {
	// URL of the model's weights, a GGUF file, and their SHA-256: the
	// weights are used only when they match it.
	URL    string `json:"url"`
	SHA256 string `json:"sha256"`
	// Model is the name clients ask for.
	Model string `json:"model"`
	// Port the server listens on, on every address of the node.
	Port int32 `json:"port"`
	// ContextSize in tokens, shared by the Parallel requests served at once.
	ContextSize int32 `json:"contextSize,omitempty"`
	Parallel    int32 `json:"parallel,omitempty"`
	// Threads for generation; all the node's CPUs when 0.
	Threads int32 `json:"threads,omitempty"`
	// GPUs: NVIDIA GPUs of the node the server runs the model on, all of its
	// layers; none runs it on the CPUs. A server on GPUs needs an engine
	// built for CUDA.
	GPUs int32 `json:"gpus,omitempty"`
	// EngineURL and EngineSHA256 name the program that serves the model in
	// place of the llama-server built into the image, fetched like the
	// weights and used only when it matches its hash.
	EngineURL    string `json:"engineURL,omitempty"`
	EngineSHA256 string `json:"engineSHA256,omitempty"`
}

type ModelServerStatus struct {
	// Phase: Downloading, Loading, Ready or Failed.
	Phase   string `json:"phase,omitempty"`
	Message string `json:"message,omitempty"`
	PID     int32  `json:"pid,omitempty"`
	// SHA256 of the weights the running server has loaded.
	SHA256 string `json:"sha256,omitempty"`
	// EngineSHA256 of the program the running server is, when not the
	// built-in one.
	EngineSHA256 string `json:"engineSHA256,omitempty"`
	// GPUIndexes are the GPUs the server was given.
	// +listType=atomic
	GPUIndexes []int32 `json:"gpuIndexes,omitempty"`
	// Downloaded bytes of the weights, while they download.
	Downloaded int64        `json:"downloaded,omitempty"`
	StartedAt  *metav1.Time `json:"startedAt,omitempty"`
}

// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
type ModelServerList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`

	Items []ModelServer `json:"items"`
}

// LatencyTest measures how late the node wakes a real-time task: cyclictest
// runs a thread at a real-time priority on each CPU asked for, wakes it at a
// fixed interval, and records how long after the due time it ran.
// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
// +genclient:nonNamespaced
type LatencyTest struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   LatencyTestSpec   `json:"spec,omitempty"`
	Status LatencyTestStatus `json:"status,omitempty"`
}

type LatencyTestSpec struct {
	// DurationSeconds the test runs; 60 when 0, at most 604800 (a week).
	// Published practice qualifies a node over 12 to 24 hours under load.
	DurationSeconds int32 `json:"durationSeconds,omitempty"`
	// MaxLatencyMicroseconds is the most a wake-up may be late, on any CPU
	// measured: a test that saw a later one fails, with its results, and
	// says on which CPUs. 0 sets no limit.
	MaxLatencyMicroseconds int64 `json:"maxLatencyMicroseconds,omitempty"`
	// CPUs to measure, as a list like 2-3; the CPUs kept for real-time work
	// (those without a timer tick) when empty, or all CPUs if none is.
	CPUs string `json:"cpus,omitempty"`
	// Policy of the measuring threads: fifo (SCHED_FIFO at Priority, the
	// default) or deadline (SCHED_DEADLINE, a reservation of
	// RuntimeMicroseconds every IntervalMicroseconds, each measured CPU made
	// a scheduling domain of its own for the test's length).
	Policy string `json:"policy,omitempty"`
	// Priority of the measuring threads, SCHED_FIFO; 95 when 0.
	Priority int32 `json:"priority,omitempty"`
	// IntervalMicroseconds between wake-ups; 1000 when 0. Under deadline,
	// the period and the deadline.
	IntervalMicroseconds int32 `json:"intervalMicroseconds,omitempty"`
	// RuntimeMicroseconds the deadline threads reserve every period; a
	// tenth of the interval when 0.
	RuntimeMicroseconds int32 `json:"runtimeMicroseconds,omitempty"`
	// Stop ends a test before its duration: what it measured so far stays,
	// marked partial. The only field a test may change.
	Stop bool `json:"stop,omitempty"`
}

type LatencyTestStatus struct {
	// Phase: Pending, Running, Succeeded, Stopped (by spec.stop) or Failed.
	// A test that saw a wake-up later than MaxLatencyMicroseconds failed.
	// The results grow while the test runs, a few minutes at a time.
	Phase      string       `json:"phase,omitempty"`
	Message    string       `json:"message,omitempty"`
	StartedAt  *metav1.Time `json:"startedAt,omitempty"`
	FinishedAt *metav1.Time `json:"finishedAt,omitempty"`
	// Kernel the test ran on, and whether it is fully preemptible.
	Kernel string `json:"kernel,omitempty"`
	// MeasuredSeconds the results cover; Partial when that is less than the
	// test's duration because it was stopped, failed or the node restarted.
	MeasuredSeconds int64 `json:"measuredSeconds,omitempty"`
	Partial         bool  `json:"partial,omitempty"`
	// Results per CPU, then the worst of them: latencies in microseconds.
	CPUs              []CPULatency `json:"cpus,omitempty"`
	MaxMicroseconds   int64        `json:"maxMicroseconds,omitempty"`
	P99Microseconds   int64        `json:"p99Microseconds,omitempty"`
	P9999Microseconds int64        `json:"p9999Microseconds,omitempty"`
	// OverLimitCPUs are the CPUs that woke a measuring thread later than
	// MaxLatencyMicroseconds.
	// +listType=atomic
	OverLimitCPUs []int32 `json:"overLimitCPUs,omitempty"`
}

// CPULatency is what one CPU's measuring thread saw.
type CPULatency struct {
	CPU               int32 `json:"cpu"`
	Samples           int64 `json:"samples"`
	MinMicroseconds   int64 `json:"minMicroseconds"`
	AvgMicroseconds   int64 `json:"avgMicroseconds"`
	MaxMicroseconds   int64 `json:"maxMicroseconds"`
	P99Microseconds   int64 `json:"p99Microseconds"`
	P9999Microseconds int64 `json:"p9999Microseconds"`
}

// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
type LatencyTestList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`

	Items []LatencyTest `json:"items"`
}

// PTPClock is a PTP ordinary clock on one network interface of the node:
// ptp4l, run by the node as a process of its own, keeps the interface's
// hardware clock to the network's grandmaster (or, timestamping in
// software, the system clock), and phc2sys keeps the system clock to the
// interface's. Both run on the node's own CPUs, not on those of real-time
// work.
// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
// +genclient:nonNamespaced
type PTPClock struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   PTPClockSpec   `json:"spec,omitempty"`
	Status PTPClockStatus `json:"status,omitempty"`
}

type PTPClockSpec struct {
	// Interface the clock runs on; one clock per interface.
	Interface string `json:"interface"`
	// Domain of the PTP network, 0 to 255.
	Domain int32 `json:"domain,omitempty"`
	// Transport of PTP messages: UDPv4 (the default), UDPv6 or L2
	// (Ethernet frames, as telecom profiles use).
	Transport string `json:"transport,omitempty"`
	// Timestamping: hardware (the default), by the network card's own
	// clock, or software, for cards without one such as virtio-net.
	Timestamping string `json:"timestamping,omitempty"`
	// DelayMechanism: E2E (the default), P2P or Auto.
	DelayMechanism string `json:"delayMechanism,omitempty"`
	// GrandmasterCapable lets the clock become the network's grandmaster,
	// with Priority1 (128 when 0); by default it only follows one.
	GrandmasterCapable bool  `json:"grandmasterCapable,omitempty"`
	Priority1          int32 `json:"priority1,omitempty"`
	// SystemClock: Sync (the default) keeps the system clock to the
	// interface's hardware clock (phc2sys); Free leaves it alone. Under
	// software timestamping ptp4l steers the system clock itself.
	SystemClock string `json:"systemClock,omitempty"`
	// Priority runs ptp4l and phc2sys at this SCHED_FIFO priority, 1 to
	// 99; 0 runs them as normal tasks.
	Priority int32 `json:"priority,omitempty"`
	// Options are further options of ptp4l's global section, by name, as
	// ptp4l(8) lists them: logSyncInterval, tx_timestamp_timeout and so on.
	Options map[string]string `json:"options,omitempty"`
}

type PTPClockStatus struct {
	// Phase: Starting, Running (ptp4l runs and its port does not follow a
	// grandmaster), Synchronized (its port follows one) or Failed.
	Phase   string `json:"phase,omitempty"`
	Message string `json:"message,omitempty"`
	// PID of ptp4l, and SystemClockPID of phc2sys.
	PID            int32 `json:"pid,omitempty"`
	SystemClockPID int32 `json:"systemClockPID,omitempty"`
	// PHC is the interface's PTP hardware clock, /dev/ptp<N>.
	PHC string `json:"phc,omitempty"`
	// PortState of ptp4l's port: LISTENING, UNCALIBRATED, SLAVE, MASTER,
	// PASSIVE, FAULTY and so on.
	PortState string `json:"portState,omitempty"`
	// GrandmasterIdentity is the clock the network follows, and
	// GrandmasterPresent whether one is seen.
	GrandmasterIdentity string `json:"grandmasterIdentity,omitempty"`
	GrandmasterPresent  bool   `json:"grandmasterPresent,omitempty"`
	StepsRemoved        int32  `json:"stepsRemoved,omitempty"`
	// OffsetNanoseconds of the clock from its master, and the mean delay
	// of the path to it, at UpdatedAt.
	OffsetNanoseconds        int64 `json:"offsetNanoseconds,omitempty"`
	MeanPathDelayNanoseconds int64 `json:"meanPathDelayNanoseconds,omitempty"`
	// SystemClockOffsetNanoseconds is phc2sys's last offset of the system
	// clock from the interface's.
	SystemClockOffsetNanoseconds int64        `json:"systemClockOffsetNanoseconds,omitempty"`
	UpdatedAt                    *metav1.Time `json:"updatedAt,omitempty"`
}

// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
type PTPClockList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`

	Items []PTPClock `json:"items"`
}

// EtcdMember is a member of the cluster store, as a control plane node sees
// it; deleting one removes the member, as replacing a control plane needs.
// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
// +genclient:nonNamespaced
type EtcdMember struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Status EtcdMemberStatus `json:"status,omitempty"`
}

type EtcdMemberStatus struct {
	// ID of the member, in hexadecimal as etcdctl shows it.
	ID string `json:"id"`
	// PeerURLs, where the other members reach it, and ClientURLs, where API
	// servers do.
	// +listType=atomic
	PeerURLs []string `json:"peerURLs,omitempty"`
	// +listType=atomic
	ClientURLs []string `json:"clientURLs,omitempty"`
	// Learner: it receives the store but has no vote until it has caught up.
	Learner bool `json:"learner,omitempty"`
	// Leader: it leads the store now.
	Leader bool `json:"leader,omitempty"`
}

// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
type EtcdMemberList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`

	Items []EtcdMember `json:"items"`
}

// EtcdRotation replaces the certificates of the cluster store's members,
// and with spec.authority the store's authority too, one control plane at a
// time, so the store keeps its majority throughout. A rotation of the
// authority makes every member trust the new one before any presents a
// certificate it issued, and drops the old one only once none does. The
// store keeps the rotation, so every control plane serves the same one; one
// runs at a time. Control planes also start one themselves when a third of
// a certificate's validity is left.
// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
// +genclient:nonNamespaced
type EtcdRotation struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   EtcdRotationSpec   `json:"spec,omitempty"`
	Status EtcdRotationStatus `json:"status,omitempty"`
}

type EtcdRotationSpec struct {
	// Authority: replace the store's authority as well, not only the
	// certificates it issued.
	Authority bool `json:"authority,omitempty"`
}

type EtcdRotationStatus struct {
	// Phase: Trusting (members trust the new authority beside the old),
	// Reissuing (members take new certificates), Dropping (members stop
	// trusting the old authority), Done.
	Phase string `json:"phase,omitempty"`
	// Members are the store's members and the phase each has completed.
	// +listType=atomic
	Members     []EtcdRotationMember `json:"members,omitempty"`
	StartedAt   *metav1.Time         `json:"startedAt,omitempty"`
	CompletedAt *metav1.Time         `json:"completedAt,omitempty"`
}

type EtcdRotationMember struct {
	Name string `json:"name"`
	// Completed is the last phase the member completed.
	Completed string `json:"completed,omitempty"`
	// Message says why the member has not completed the current phase.
	Message string `json:"message,omitempty"`
}

// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
type EtcdRotationList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`

	Items []EtcdRotation `json:"items"`
}

// EtcdCertificate is one of this control plane's credentials for the
// cluster store: the authority, or a certificate it issued.
// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
// +genclient:nonNamespaced
type EtcdCertificate struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Status EtcdCertificateStatus `json:"status,omitempty"`
}

type EtcdCertificateStatus struct {
	Subject   string      `json:"subject"`
	Issuer    string      `json:"issuer"`
	NotBefore metav1.Time `json:"notBefore"`
	NotAfter  metav1.Time `json:"notAfter"`
	// RenewAfter: from then on, a third of its validity is left, and the
	// control plane starts a rotation.
	RenewAfter metav1.Time `json:"renewAfter"`
	// Trusted are the authorities trusted beside the one that signs, while
	// a rotation replaces it (the authority only).
	// +listType=atomic
	Trusted []string `json:"trusted,omitempty"`
}

// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
type EtcdCertificateList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`

	Items []EtcdCertificate `json:"items"`
}

// FleetEnrollment makes the node a node of a fleet: it calls the fleet's
// center and keeps the connection open, and the center reaches this node's
// API through it, so the node needs no inbound port. There is one, named
// center; the center issues it with the FleetNode, and its token works once.
// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
// +genclient:nonNamespaced
type FleetEnrollment struct {
	metav1.TypeMeta   `json:",inline"`
	metav1.ObjectMeta `json:"metadata,omitempty"`

	Spec   FleetEnrollmentSpec   `json:"spec,omitempty"`
	Status FleetEnrollmentStatus `json:"status,omitempty"`
}

type FleetEnrollmentSpec struct {
	// Name of the node in the fleet: its FleetNode.
	Name string `json:"name"`
	// Servers are the center's addresses, host:port, tried in turn.
	// +listType=atomic
	Servers []string `json:"servers"`
	// CAHash pins the center: sha256 of its certificate authority, as
	// sha256:<hex>. The node talks to no center that authority did not vouch for.
	CAHash string `json:"caHash"`
	// Token enrolls the node once; it is never handed back out.
	Token string `json:"token,omitempty"`
}

type FleetEnrollmentStatus struct {
	// Phase: Enrolling until the center accepted the node, then Connected
	// or Disconnected.
	Phase   string `json:"phase,omitempty"`
	Message string `json:"message,omitempty"`
	// Server the node is connected to, and since when.
	Server         string       `json:"server,omitempty"`
	ConnectedSince *metav1.Time `json:"connectedSince,omitempty"`
}

// +k8s:deepcopy-gen:interfaces=k8s.io/apimachinery/pkg/runtime.Object
type FleetEnrollmentList struct {
	metav1.TypeMeta `json:",inline"`
	metav1.ListMeta `json:"metadata,omitempty"`

	Items []FleetEnrollment `json:"items"`
}
