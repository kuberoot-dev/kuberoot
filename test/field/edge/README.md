# Edge field tests

Scenarios that exercise the kuberoot edge distribution the way a remote site
node is used: WAN outages, power cuts, failed upgrades, storage faults, clock
skew, node replacement, restore and fleet rollout. The same scenarios run
against k3s on Ubuntu and Talos Linux for comparison. Everything runs in QEMU
guests inside one Linux pod with KVM; nothing here touches the host network.

The scripts expect a pod with `/dev/kvm`, a persistent volume on `/work`,
`TMPDIR=/work/tmp` and the scripts at `/work/field-edge/scripts`; `pod.json`
is an example spec. `render.py` is the shared asciicast retimer, installed at
`/work/scripts/render.py`. Workstation-side helpers (`sync-baselines.py`,
`archive-stopped-disk.py`) read `FIELD_KUBE_CONTEXT`, `FIELD_NAMESPACE`,
`FIELD_POD` and `FIELD_ARTICLE_ROOT` from the environment.

Results are appended to `/work/field-edge/results.jsonl`; each case keeps its
evidence under `/work/field-edge/results/`. Fixture failures are recorded as
`invalid-fixture` and retried only with a written review (`retry.json`).

## Network and storage method

All products use the same unprivileged QEMU socket multicast L2 fabric, with
unique multicast groups/ports per segment. Small Linux gateway VMs perform
routing, NAT, tc netem/tbf and nft blackholes inside the guest. Host NET_ADMIN,
TUN and namespace policy changes are neither needed nor requested. Observer
application probes traverse the DUT; management user-net hostfwd is separate.
Before forwarding comparisons measure direct client-to-sink and Linux-router
ceilings; results are relative to this fabric, never hardware line rate. If
fabric-limited, report DUT CPU cores per Gbit/s. Storage faults use QEMU throttle
groups, guest state filesystem filling and blkdebug EIO; power cuts kill QEMU;
clock tests use per-VM RTC. No host device-mapper is used.

Use `KUBECONFIG=~/workshop.txt kubectl --context <context> -n <namespace>`
for workshop access. All scripts and QEMU run **inside kr-edge-stand**;
Mac activity is restricted to source editing, git and kubectl.

## Files and verification

- `preflight.py --record`: read-only capability/tool/space checks, append to
  `/work/field-edge/preflight.jsonl`; exit 2 means blocked. This is not a field
  test outcome. Run with `/work/bin` on PATH.
- `lib.sh`: guarded 2-vCPU/4096-MiB/32-GiB raw `cache=none` UEFI QEMU launch,
  userspace multicast fixture, and command typing. It refuses missing prerequisites.
  The launch fixture has been used for the completed baseline and corrected E1 release run.
  Before three-VM tests stop the old Phase 1 VM; total guest RAM must fit 14Gi.
- `workload.py`: `/http` returns exactly 1024 bytes; `/append` accepts numbered
  1024-byte records and acknowledges only after fsync; `/records` exports bytes
  for post-recovery comparison. Run HTTP as ten replicas, append as one replica
  on its own persistent volume. The cached golden images contain the digest-pinned workload; each trial
  verifies its availability before fault injection.
- `observer.py`: outside-DUT 20 HTTP requests/s and 10 appends/s. Records UTC,
  monotonic timing, response correctness, failures and fsyncs its evidence file.
  Dispatch exhaustion is an explicit driver error, not reduced offered load.
  Use a new append data file and a new observer output per repetition; IDs start
  at zero. Continue the same observer across fault/recovery; do not restart it
  against existing records. The ConfigMap create/read/delete observer runs at 0.2 Hz.
- `check-records.py OBSERVER RECOVERED`: compares acknowledged IDs and exact
  contents, reports missing/corrupt/duplicate records. Unacknowledged successful
  writes are valid unknown outcomes and are not counted as acknowledged loss.
- `selftest.sh`: five seconds against a real local HTTP server, verifies 100
  HTTP replies and 50 durable acknowledgements, torn-tail recovery, and detection
  of deliberate loss. It tests the harness, not virtual power-loss durability.

The self-test passed inside the workshop pod. No image build or VM ran on Mac.
Baseline execution is complete. E1 runs on all four products before any E2
image builds. Prepared E2–E10 drivers require runtime execution and diagnosis;
script presence is not a result.

## Revised fixture and measurements

`prepare-gateway.sh` boots a 512 MiB Debian bookworm VM. The verified official
cloud image lives under `downloads/`; NoCloud seed is a virtio disk because the
cloud kernel did not discover the SATA CD seed. `gateway-command.sh` executes
its displayed SSH command inside this guest. `wan-impairment.sh` applies clean,
blackhole, loss/jitter or 2 Mbit/s profiles there. Management SSH terminates on
the gateway, so a WAN blackhole does not silently block the local observer.

`prepare-kuberoot.sh` installs published v0.1.0 on a fresh raw 32 GiB disk,
with DHCP on the multicast LAN. After installation, detach the install medium
and start the installed disk. Preserve installation serial output first.
`E-B1.py` samples whole-node kubelet telemetry and QMP virtual-block write
counters every 30 seconds for 1800 seconds. `availableBytes` is kubelet's
availability metric, not a direct /proc/meminfo MemAvailable reading. Filesystem
used bytes refer to the kubelet-reported state filesystem, not both A/B slots.
`start-baseline.sh` waits for disk compaction to end and add-ons to become ready,
settles for 180 seconds, then records the baseline and appends its JSON result.
A missing sample makes the run incomplete; raw errors remain in the sample log.

`capture.sh NAME SCRIPT` records real typed commands with asciinema, retimes
idle gaps, renders GIF/PNG inside the pod and refuses GIFs over 8 MiB.
`qmp.py SOCKET COMMAND [JSON_ARGUMENTS]` makes an actual QMP call, reporting
errors. `deploy-workload.sh` requires PYTHON_IMAGE pinned by digest, deploys ten
HTTP replicas plus an fsync append service on a PVC. Deployment/observer trials
remain separate from completed suite results.

## Execution status and next stages

The baseline rows E-B1, E-B2 and E-B3 are complete for all four products.
Corrected E1 release, main and k3s passed. Talos failed the offline recovery gate;
its native time-sync wait, WAN-assisted recovery and retained records are captured.
`continue-after-main.py` waits for all sixty main E2 v2 cases before starting
`run-table-tail.sh`: other E2 products, separate health-fix reruns, then E3–E10
in table order, with a coverage audit after every row. Product failures are
retained; incomplete fixtures require explicit review. PR #63 contains the
proposed application-health fix, still awaiting fixed-image runtime validation.
Historical preparation notes below do not override current machine records.
Use the article STAND_LOG and machine records for the current runtime position.
Do not open the completion PR before the entire table and required fixes finish.

Observer `--kubeconfig` enables a separate 0.2 Hz ConfigMap create/read/delete
loop. API probe failures do not masquerade as acknowledged application records.
For WAN impairment, ingress is redirected to IFB *inside the gateway guest*;
LAN egress must remain untouched so local service probes are not artificially
delayed by a WAN fault. Blackholes also block gateway upstream DNS queries.
`storage-stressor.py` uses guest filesystem fallocate; this consumes guest free
extents without writing 30 GiB of zeros onto the lab PVC. It tests ENOSPC, not
physical flash wear or host PVC exhaustion.

The shared builder PVC is full. `build-main.sh` builds in this pod after idle
sampling, using source commit 1b29543967ae6fce971f0bf818000a6b04374b52. It reuses
the unchanged release kernel/userland and the previously validated exact
kubepkg commit 22170c1213a4, rebuilds all kuberoot binaries and the initrd,
and signs with the existing private test-series key. Never publish that key.

The fix lane reruns, on main after the field-test fixes, the rows where the
1b29543 lane found kuberoot defects: E4 (the ext4 root reserve), E7 (NodePort
addresses) and E10 (a revoked site's status). `build-main-fix.sh <commit>`
builds it in `build-fix/` from the commit's source archive, with the kubepkg
version that commit pins, its edge profile and its `rootfs/` overlay, signed
with the same test-series key. `run-fix-lane.sh` prepares the golden disk as
the main lane did and runs the three rows; `select-product.sh fix` selects it.
A later round of fixes gets its own lane: `build-main-fix.sh <commit> fix2`
builds in `build-fix2/`, `FIX_LANE=fix2 run-fix-lane.sh` runs it, and the lane
takes its commit, version and directories from that build.
`FIX_TESTS` picks the trials a lane reruns, from `storage`, `replacement`,
`fleet`, `window` (E9) and `upgrade` (E2); the default is the first three.
`upgrade` builds the lane's fault and negative bundles once and runs all E2
cases with the application health checks and a healthy control, because on
main the pod-network and wrong-content faults are caught only by those
checks. `E9_WINDOWS` sets how many one-hour periods E9 observes (2 by default):
a 358 MB bundle needs three 10-minute windows at 2 Mbit/s even when the
download resumes.

E5 runs on Talos too, on its own fresh cluster `ha-talos-e5`, because E7
replaces a node in `ha-talos`; the lane waits until every node's API server
answers before the baseline.

The E10 fleet uses the stand's whole guest memory budget, so
`run-fleet-tests.sh` stops its VMs and managers with `stop-fleet-field.sh`
however the trial ends; the disks stay for review.

W uses an explicit static, node-affine PV on `/var/lib/field-records` on all
single-node products. This avoids adding a provisioner only to Talos and makes
the persistence substrate explicit. The declared 1 GiB PV capacity is not a
filesystem quota. This local volume does not provide application failover in
HA; do not claim replicated append availability from etcd majority tests.
The API probe loop uses the `field` namespace and records its own errors.

`run-baseline-products.sh` is the current sequential baseline queue: wait for
release completion, gracefully stop it, build/install/sample main, then k3s,
then Talos. It stops on setup errors for diagnosis. `sync-baselines.py` performs
only light kubectl/file operations on the Mac and publishes completed records
and copied artifacts; matplotlib rendering stays inside the pod. Completing
this loop is only E-B1, not completion of the suite.

`E6.py` is an unexecuted RTC/API checkpoint driver. It deliberately does not
claim full E6 pass from API recovery alone: application recovery, TLS diagnosis,
CA expiry derivation and every manual recovery operation remain mandatory.

The block fixture was exercised with real scratch I/O on QEMU 7.2.22:
`check-block-fixture.sh` wrote data, enabled a 100 IOPS throttle, reopened the
raw node onto a blkdebug filter, observed a real EIO write failure, removed the
filter and verified successful writes/readback. This is a harness check, not E4.
`BLOCK_FAULTS=1 vm_start 1` selects the explicit file → raw → throttle graph;
`block-fault.py` changes limits and swaps the raw node's child to/from blkdebug.
No VM reboot or host block device manipulation is required to inject/relieve EIO.
The guest may still need recovery after its filesystem reacts to EIO; that is
an outcome to measure, not something the harness should conceal.
See the [QMP blockdev-reopen reference](https://www.qemu.org/docs/master/interop/qemu-qmp-ref.html#command-blockdev-reopen)
and [QEMU 7.2.22 blkdebug implementation](https://github.com/qemu/qemu/blob/v7.2.22/block/blkdebug.c).

`run-cold-boots.sh` runs E-B2 only after the four idle baselines. It caches the
pinned workload image, cleanly stops each golden disk, and creates a fresh raw
and NVRAM clone per repetition. Each repetition has its own real terminal GIF;
the first also records QEMU serial boot. Node Ready must have a fresh heartbeat.
Failed disks are retained. The Ubuntu NoCloud seed remains attached on later
boots to preserve disk order and datasource identity. `publish-boot.py` records
explicit artifact transfer paths; the Mac sync process publishes only after
copying them. All four products completed ten boot-readiness-v2 repetitions; early invalid
driver attempts remain preserved separately.

Density HTTPS probes use strict mTLS with the kubeconfig's TLS server name,
including when connecting through the localhost tunnel. They measure complete
fresh-connection HTTPS requests, not kubectl process startup. The observer's
ConfigMap operations similarly preserve strict TLS verification.

The strict-TLS client and observer were checked against the prepared k3s API
and a real harness HTTP/fsync service respectively: 100 HTTP requests, 50 append
acks, 50 recovered records, no corrupt/duplicate/missing records. This is not W
running on the DUT and is not an E1/E3 pass. Gateway IFB/netem/tbf setup and cleanup
were exercised inside the Linux VM, with actual packet counters; no pod network
capabilities were requested. Realized impairment and product recovery remain
scenario measurements.

`archive-stopped-disk.py SOURCE DESTINATION` streams a stopped owned Phase-1 disk
to a Mac archive to relieve the 40 GiB PVC. It refuses attached disks, hashes the
stream, rechecks the source hash, writes a manifest, and only then removes the
source inside our pod. Restoring that file with kubectl cp restores the original
bytes. Never archive an active disk or another workload's files. The Mac runs
only a file transfer and SHA256, not VM or build tools.

`serial-follow.py` reads the actual QEMU serial file, follows truncation on
restart, and runs `date -u` every 30 seconds and at the boundaries. Its stop file
ends the capture cleanly; no synthetic console events are inserted. E-B2/E3/E1
use it for serial GIFs. `E4.py` implements individual fresh-clone storage/W
subcases (100/20 IOPS, 90/95/100% fullness, EIO). It is not yet runtime-validated
and deliberately labels a W-only success as a subcase: upgrade safety must be
checked separately before E4 as a whole can pass. The guest-local ENOSPC
injector is a critical-priority pod with an independent HTTP relief endpoint;
it mounts the DUT state directory, never the workshop host/PVC.

Talos 1.14 generates multi-document configs. The single-node patch removes the
control-plane NoSchedule taint in `KubeNodeConfig` and removes `HostnameConfig.auto`
with `$patch: delete` before setting the static hostname. Legacy v1alpha1 fields
conflict with generated documents; `auto: null` does not delete the default.
The rejected configurations were preparation failures, not baseline results.
See [Talos 1.14 workload scheduling](https://docs.siderolabs.com/talos/v1.14/deploy-and-manage-workloads/workloads-on-controlplane)
and [HostnameConfig](https://docs.siderolabs.com/talos/v1.14/reference/configuration/network/hostnameconfig).

For Talos's default `console=tty0`, `vga-capture.py` additionally records the real
QEMU framebuffer and its UTC/monotonic frame timing. Serial captures remain
available and are not filled with invented kernel output. `bound-cast.py` caps
long playback after idle retiming by scaling timestamps uniformly; it preserves
every event and never rewrites the original asciicast.

The test-only `fixture-agent.go` refuses to run outside an installed kuberoot
root. Fault bundles use it for a crashing init service, volatile nft pod/DNS
drops, a volatile wrong-content HTTP redirect, and an incompatible rewrite of
the dedicated W record file. `build-fault-bundles.sh` signs them with the existing
lab key only after matching the baked trusted public key. These bundles and
`E2-kuberoot.py` still await runtime execution; they are not production changes
or evidence that rollback/application health gates work. The `/health` endpoint
on W can expose incompatible record formatting without changing its append/HTTP
contract. An OS rollback cannot undo arbitrary persistent-data migrations.

Cold-boot measurement protocol `boot-readiness-v2` waits for DNS and the new
NodePort response until the common 300-second power-on deadline. A Ready pod
alone does not imply CoreDNS/Service forwarding is ready. All unsuccessful DNS
attempts retain timestamps, return codes and output. The first three release
runs used an erroneous one-shot four-second exec timeout; those records and
forensic disks remain, and `rerun-boot-fixture-failures.sh` repeats them into
separate paths before density. Statistical summaries use v2 when available;
the original failed attempts remain individually visible. The aggregate PNG
contains measured milestones only; missing values are not assigned a time.

`prepare-ha-kuberoot.sh` follows the real media/Installation/JoinTicket flow in
`hack/e2e/etcd-ha.sh`. `ha-vm.sh` allocates three separate raw 32-GiB disks, fresh
OVMF vars, 2 vCPU/4 GiB per control plane, with a 13-GiB aggregate guest guard.
The pod still has its shared six-CPU quota (three VMs are not independent hosts).
Peer addresses 10.79.0.11–13 only exist on multicast 230.79.0.1:17901. Separate
user-net ports expose authenticated APIs for observation during a peer split.
`partition-etcd.py` performs real ConfigMap writes to all three endpoints,
isolates the observed leader with QMP set_link, reboots it, heals, then isolates
all three. It checks every acknowledged value after healing. These are quorum
assertions, not claims that a local application PVC replicates across nodes.
The HA driver is preparation until its actual result and captures are published.

Talos bad-release preparation uses its documented extension-service mechanism:
[extension services](https://docs.siderolabs.com/talos/v1.14/build-and-extend-talos/custom-images-and-development/extension-services),
[system extension packaging](https://docs.siderolabs.com/talos/v1.14/build-and-extend-talos/custom-images-and-development/building-a-system-extension).
`build-talos-faults.sh` extracts the pinned vendor imager binary and boot assets,
then uses `input.systemExtensions[].ociPath` from the v1.14.7 imager API. This
avoids requiring Docker, mounts, or additional pod privileges. The extension is
explicitly test-only; its process refuses non-kuberoot guests unless QEMU carries
the `field-edge-fault-test` SMBIOS serial. Its nft rules are volatile and its
persistent mutation is confined to the workload's own record file. All image
manifests/layers are hash-verified and pins retained. Preparation is not evidence
of a product result; images must actually build, install and demonstrate the
specified fault before any E2 outcome is assigned.

The guest ENOSPC injector reserves unwritten filesystem extents with fallocate;
it does not intentionally write a disk full of zeroes. E4 also monitors free
space on the owned PVC during fill and cancels its own filler below 768 MiB.
A host-capacity cancellation is a fixture limitation, not a DUT failure.

Failed cold-boot disks are preserved as qemu-img-verified compressed deltas
against `cold-boot-forensic-base.qcow2`. That backing snapshot is independent of
the original golden raw disk, so later workload preparation cannot invalidate
forensic images. Successful cold-boot clones are disposable; their raw measured
outputs and complete captures remain. No running VM disk is compressed.

`clock-drift-trials.py` records the requested RTC separately from observed guest
wall time (HTTP Date, guest date where supported, serial/VGA). Each case blocks
WAN/NTP, preserves strict certificate verification, corrects RTC by power cycle,
and requires both W and authenticated ConfigMap operations to recover. Ubuntu
may require an explicitly logged SSH `date` correction if persisted time defeats
the RTC change. The public server-CA expiry is read from the actual kubeconfig;
private keys are never emitted. Every manual recovery remains in the result.

Fault evidence is mandatory: E2 records the injected service log and verifies
wrong HTTP bytes or failed workload connectivity while the Kubernetes API still
answers. A missing/nonfunctional injector is `invalid-fixture`, never a product
rollback pass. Network faults affect both forwarded pod traffic and host-origin
workload/DNS traffic; wrong-content NAT targets only the HTTP NodePort in both
prerouting and output. The append NodePort and API port remain separate.

After the four real E1 windows, `after-wan-prepare.sh` waits for their queue to
finish before compiling images. Capacity preparation removes only stopped
Phase-1 installer media whose every boot payload and trust file matches retained
source artifacts. The public manifest retains original hashes, loader entries,
and exact recreation commands; guest disks and credentials stay intact. FAT/GPT
metadata of recreated media can differ. No cleanup runs during a measurement.

## Current checkpoint (2026-11-26)

The preceding preparation notes preserve implementation history; the authoritative
per-run outcomes are `results/edge.jsonl` and the article's `RESULTS.md`. All four
products now have 61 idle samples, ten valid v2 cold boots and density curves.
Density stopped at the default 110-pod scheduling limit (107 workload pods on
kuberoot/k3s, 103 on Talos), not demonstrated memory exhaustion. W and the
authenticated ConfigMap observer are deployed and exercised.

The release E1 run failed the strict zero-pre-reset-error criterion (18 HTTP/append
timeouts); all acknowledged records survived, with 39.645 s recovery. This is
preserved as a failed observation. Cumulative UDP receive-buffer drops on the
multicast fabric need correlation before attributing the timeouts to a product.
`fabric-monitor.py` samples network counters and individual multicast socket
drops without changing the active fixture. No heavy build runs during these
measurements.

`prepare-negative-bundles.sh` creates distinct tampered and untrusted-signature
fixtures. The tampered bundle retains its original signature but gets a fresh
transport SHA256; the untrusted bundle has identical payload bytes and a
different signing key, absent from the guest. Neither case bypasses validation.
Private test keys stay in the owned PVC and are excluded from publication.

The E2 kuberoot lane runner uses ten fresh clones per fault/trust case. It stops
on an invalid injector, preserves all product failures, and snapshots stopped
trial disks against an immutable forensic base. A bad network/content fixture
keeps its init process alive; otherwise an accidental injector crash would
confound application-health testing with init-service health. The release
test-key lane is labelled separately from the published release, using the
Phase-1 repack with unchanged release binaries and an explicit lab trust root.
`bundle-server.py` serves only public bundle/signature/archive names and logs
actual transmitted bytes and Range requests for later maintenance-window tests.

`after-wan-prepare.sh` waits for all four E1 captures and the WAN queue to finish,
then audits the full WAN windows, prepares capacity and builds only the main
fault lane before running its E2 trials. It does not prebuild all competitors
on the shared 40-GiB PVC. Future lanes remain required; queue completion is not
suite completion. `prepare-ha-k3s.sh` prepares three actual embedded-etcd servers
on fresh Ubuntu raw disks, binds peer/advertise addresses to the peer-only LAN
and records the observed leader through authenticated etcd metrics. It still
requires runtime validation in E5. No secrets are printed or published.

The E1 evaluator now checks both pre-reset continuity and the remaining WAN
window after the first sustained 60-second recovery; whole-window audits retain
every failed request. The original release run is already failed and has a
supplementary audit under the same criterion. `chart-wan.py` plots actual
per-minute failures and client latency, including timeouts, alongside the real
power-cut timestamp.

`upgrade-power-phase.py` is an unexecuted E3 hook: it observes an actual Upgrade
phase, waits the seeded offset, confirms the phase again and pauses QEMU before
the recorded kill. Both pause and kill timestamps are retained; recovery starts
from the earlier effective outage. Download shaping and a 5-MiB/s write cap make
the respective phases observable; both are confined to the fixture. A missed
phase is not counted as a successful injection. The other products need their
own real upgrade hooks before upgrade-phase coverage can be claimed.

`storage-churn.py` implements the S07 background load: 50 pods each write about
1 KiB/s to stdout, and one oldest Ready pod is replaced every ten seconds.
Its actual ready counts, replacement commands and errors are retained. These
pods are additional to W and system components. E4 still needs live execution
and its upgrade-safety checks; a script's presence is not coverage.

`s3-presign.py` creates private SigV4 GET URLs without printing their query
strings. Against the real rclone S3 fixture, exact object bytes were returned
for a valid URL and a modified signature received HTTP 403. This enables E8 to
fetch directly from S3 instead of exporting an object to an unrelated HTTP
server. StateBackup/restore itself has not yet run in this suite.

E1's zero-error continuity gate is a deliberately strict laboratory interpretation
of local-service survival. Report the observed error rate and each recovery,
durability and missing-image gate separately; isolated connect timeouts do not
establish total service loss or its cause. `capture-tcp-handshakes.py` captures
only SYN/RST headers for W's two ports inside the gateway VM, never API traffic
or application payload. It changes no network settings.

## Corrected gateway fixture (2026-11-26, 09:31 UTC)

The 512-MiB Debian gateway defaulted to only 4096 conntrack entries. Real kernel
logs show table-full packet drops from 06:39 onward, overlapping the release,
main and partial k3s E1 observations. Those measurements are retained with
explicit `wan-gateway-v1-invalid` fixture-audit records; they cannot establish
a DUT defect. The k3s run was stopped after diagnosis, with its partial capture
and disk preserved. Talos was not run under the known-broken gateway.

The fix is entirely inside the gateway VM: persist
`net.netfilter.nf_conntrack_max=65536`. All products repeat the same full hour as
`E1-gateway-v2-*`, using fresh raw clones and unchanged W/fault timings.
`gateway-monitor.py` samples occupancy/limit/drop counters each second; any new
conntrack drop invalidates the run. No host sysctl, namespace capability or
network label changes are involved. E2 waits for all four corrected E1 runs.

The TLS registry preparation uses the validated `controlplane-fixed.yaml`, which
retains the static edge-talos hostname and scheduling configuration; the older
generated controlplane file and intermediate without-legacy file are not the
active config. The registry CA is a laboratory transport CA, not an image
signature policy. The real Distribution registry/cosign preparation script is
unexecuted and remains separate from completed product tests.

E2 Talos now has a real installer-extension driver and separate corrupt-blob / foreign-cosign-image fixtures. Only the lab transport CA is configured; default image authorization remains unchanged. The driver records extension logs, HTTP fault proof, boot IDs, actual upgrade output, serial/VGA and full boot-partition digests for negative cases. Runtime validation is pending; prepared code is not a completed test.

`capacity-at-wan-boundary.py` pauses only the queue parent after a measured run and ACPI shutdown, while its compressor finishes. `deduplicate-forensic-disks.py` preserves historical failed disks as verified qcow2 deltas against an immutable first failed disk, comparing all logical bytes before replacing the old standalone file. The backing file must never be deleted.

The prepared k3s E2 lane uses a fresh Ubuntu installation of official v1.37.1+k3s1 (SHA256 `92b94582eb7b34a8cf532e6006842b9ed215a6783cf56a3dd6271fd35243b2c0`) as A, then the unchanged official baseline v1.37.2+k3s1 binary as B. It never downgrades an existing datastore. A declared laboratory Debian package carries B and the intentional systemd service; this is not an upstream k3s Debian package. Positive E2 trials also request the pinned native Ubuntu kernel candidate, recording whether it changes the kernel (see below). The actual APT verifier handles a foreign-signed repository and a corrupted package. Only the laboratory trusted repository public key is added. Native defaults for unattended-upgrades remain enabled. Runtime validation is pending.

E3/E4/E5 queue wrappers now publish each completed run before advancing. They are prepared, not yet executed. E3 release upgrade phases use the explicitly named release-testkey lane: GitHub v0.1.0 assets contain boot files and SHA256SUMS, but no signed upgrade bundle. Competitor upgrade-phase hooks and E4 upgrade-safety hooks still require implementation/runtime validation; writes-only or storage/W results must never be labelled full-row completion.

Prepared E8 restores control-plane state directly from an encrypted S3 object using a private presigned GET URL; app records have an independently encrypted snapshot and declared RPO. Negative inputs target an existing good disk, then check boot partition digests and whether the original workload still starts. The old source disk is quarantined offline, not used by the restore. Private manifests, age identities and signed URLs are excluded; serial publication explicitly redacts query strings/private identities while original evidence remains on the PVC. Runtime validation, old-ticket replay and the Talos snapshot reference are still pending.

Bulk completed observer samples and record files are gzip-compressed by the publisher, with decompressed SHA256 equality checked before unlinking the original. Plain command/output `.txt` transcripts are always retained uncompressed. `gzip -dc raw/<name>.jsonl.gz` recovers exact original samples; no observations are dropped. This bounds local and PVC usage across hundreds of trials.

Prepared E9 uses two real 600-second connectivity windows separated by a real hour, with a 2 Mbit/s gateway cap. Actual signed bundle size is recorded; unreachable requested 50/90% cuts are reported rather than fabricated. IPv4 forwarded byte counters and product download progress are separate metrics. Talos window comparison remains to be implemented/validated.

Prepared E10 runs three real sites behind separate cloned Linux gateway VMs and distinct multicast groups. Sites have 3 GiB each, center datastore VM 2 GiB, four gateways including the retained shared fixture 512 MiB each: 13 GiB guest total. Two supervised native fleet-manager processes run in the owned pod against the center datastore. Their Lease takeover is a process-failure comparison within one physical failure domain. Guest vCPUs share the pod 6 CPU quota. Runtime checks include canary stopping, center VM restart, active manager kill, independently authenticated restricted inventory reader denied node proxy, and offline-site revocation/reconnect. E10 has not yet run.

### E7 replacement and identity audit

`run-replacement-tests.sh` reuses the stopped three-control-plane fixtures from
E5 and creates a separate Talos three-control-plane fixture. The append volume
is explicitly pinned to surviving node 1. `ha-vm.sh` uses multicast for peer
traffic and QEMU user-net port forwards for observation. Removing the node-3
6443 forward is an **API-path** fault, not a claim that kube-apiserver stopped.
No workshop namespace labels or pod privileges are changed.

`replace-kuberoot-node.sh`, `replace-talos-node.sh` and
`replace-k3s-node.sh` retain the stopped original disk, install a new disk with
new management/peer MACs, and use the respective node API or declared cloud-init
provisioning. The k3s lane explicitly reuses its join token; the Talos lane reuses
cluster secrets. Neither reuse is presented as credential rotation. Command and
credential-type inventories are public; private configs remain on the PVC.

`node-identity-probe.py collect` uses a declared diagnostic Pod with a read-only
hostPath to collect the real old kubelet client certificate privately. This is
privileged diagnostic access through the guest Kubernetes API, not an SSH repair
shell. Only the **guest** `field` namespace permits those diagnostic Pods.
After removal, `probe` sends a real SelfSubjectReview with the retained credential.
Successful authentication disproves revocation; network failure or mere RBAC
Forbidden does not prove it. Keys and certificates are excluded from publishing.
`k3s-membership-audit.py` reads the authenticated embedded-etcd JSON gateway
through another diagnostic Pod; Kubernetes Node count alone is insufficient.

The Talos 1.14 HA config uses the schemas for
[LinkConfig](https://docs.siderolabs.com/talos/v1.14/reference/configuration/network/linkconfig),
[LinkAliasConfig](https://docs.siderolabs.com/talos/v1.14/reference/configuration/network/linkaliasconfig),
[KubeNodeConfig](https://docs.siderolabs.com/talos/v1.14/reference/configuration/kubernetes/kubenodeconfig)
and [KubeFlannelCNIConfig](https://docs.siderolabs.com/talos/v1.14/reference/configuration/kubernetes/kubeflannelcniconfig).
Merged configuration is validated by the pinned `talosctl` before apply.
These scripts are preparation until their actual result records exist.

E3's k3s APT lane uses `prepare-k3s-good-package.sh` and
`k3s-power-phase.py`: the unchanged official B binary is packaged without a fault
agent. Its actual phases are partial APT download, partial dpkg `.dpkg-new`
write, installed binary before reboot, and a verified new boot ID with uptime
below 120 seconds. k3s is not assigned fictitious inactive slots or probation.
Every seeded cut freezes a twice-observed phase using QMP, records that pause as
the outage start, then kills QEMU. This laboratory package is not an upstream
k3s Debian distribution; E3's APT binary-write phase leaves the kernel unchanged. E2 positive cases additionally request the pinned native Ubuntu kernel candidate.

E8's `replay-preloss-membership.py` boots and installs a separate blank worker
with MAC `52:54:00:78:00:02`, then applies an unused 24-hour Membership issued
before the source snapshot. The restored control plane remains online. A real
new Node demonstrates acceptance; an unavailable API/timeout does not prove
rejection. The initial source disk remains quarantined. This tests the saved
Membership credential class, not all conceivable copied credentials. The
second guest uses the same userspace LAN; a DHCP reservation is configured
inside the owned gateway VM. The replay's serial capture and public result are
published separately from private membership material.

`E8-talos.py` is the native Talos etcd-snapshot reference. It streams a real
snapshot to external local S3, shuts down and quarantines the source, then boots
a blank replacement and calls `talosctl bootstrap --recover-from` with normal
hash checking. It measures snapshot-marker recovery and restores application
data from a separately captured snapshot. Native etcd snapshot data is plaintext
and stays in private fixture storage; only its size/hash and public results are
published. Machine configuration and snapshot secrets never enter transcripts.

Talos E3 uses `talos-power-phase.py` with the official unchanged v1.14.7
installer mirrored by digest. This is an explicitly declared same-version
reinstall, not a fabricated release. It verifies native installer output for UKI
writes, reads the actual EFI LoaderEntryDefault for selection changes, and uses
the real Upgrade META tag `0x06` plus changed boot ID for fallback-pending boot.
Talos removes that tag on Running+Ready; this is not kuberoot's probation timer.
The implementation is checked against the pinned upstream
[upgrade CLI](https://github.com/siderolabs/talos/blob/55021d7c274f6bc207bf18efa2a684a31a35cd9f/cmd/talosctl/cmd/talos/upgrade.go),
[sd-boot implementation](https://github.com/siderolabs/talos/blob/55021d7c274f6bc207bf18efa2a684a31a35cd9f/internal/app/machined/pkg/runtime/v1alpha1/bootloader/sdboot/sdboot.go)
and [fallback controller](https://github.com/siderolabs/talos/blob/55021d7c274f6bc207bf18efa2a684a31a35cd9f/internal/app/machined/pkg/controllers/runtime/drop_upgrade_fallback.go).
These references define observation hooks, not test results.

Forensic disk sharing uses `share-disk-blocks.py`: create an empty qcow2 overlay
on the stopped source, **safe rebase** it onto an immutable reference so QEMU
materializes only differing clusters, compress the resulting overlay, then
compare every logical byte with the original. `qemu-img convert -B` by itself
retains allocated source clusters and did not reduce these historical disks.
The helper never removes original evidence. Callers replace/unlink originals
only after successful comparison; backing files remain permanently retained.
A real 2 MiB fixture with a 4 KiB mutation passed round-trip comparison in the
pod and produced a 270336-byte allocated delta.

Terminal PNGs show the last 30 actual wrapped transcript lines. Full command
output is always retained in the corresponding raw text file; the bounded PNG
avoids a many-thousand-pixel scrolling screenshot.

E9 includes the native Talos lifecycle upgrade API. `talos-upgrade-pty.py` gives
`talosctl` a real 110×30 PTY because the pinned CLI suppresses layer percentages
when stdout is not a terminal. The actual stream is retained verbatim. The cut
threshold is the native percentage of the **largest compressed OCI layer**,
matched against the pinned manifest size; this differs explicitly from
kuberoot's whole-bundle percentage. Gateway wire bytes are measured separately,
never substituted for payload progress. Both lanes keep the actual artifact
size and run two real 600-second connected windows 3600 seconds apart.

E4 invokes `storage-upgrade-audit.py` during full-state and EIO faults, using a
real signed kuberoot bundle, the declared good k3s APT package, or native Talos
`--no-reboot` upgrade. Native command/status evidence is retained. A terminal
success while every disk write returns EIO is flagged; state ENOSPC alone does
not imply the separate boot partition is unwritable. Success during state
ENOSPC therefore triggers an actual fresh-boot validation after relief. An API
timeout is not reported as a safe rejection. The official release's unavailable
signing key is not substituted silently: the named `release-testkey` lane covers
its upgrade-safety cases with unchanged release binaries.

The guest storage injector also exposes read-only metadata for known datastore,
WAL and local backup paths. E4 saves file sizes before/during/after faults. This
is an observation of default compaction/retention behavior, not an inferred
retention guarantee. No datastore contents, private keys, or backup payloads are
published. The only hostPath mounts are inside the product VM's Kubernetes.

Stopped E5 control-plane disks are retained as exact verified qcow2 deltas,
then materialized and compared back to 32 GiB raw disks before E7 starts them.
E7 preserves new final snapshots separately (`after-E7.qcow2`) and moves the
retired third node's original disk/config/snapshot into `n3-retired`; it is never
used as the replacement disk. Per-node MACs are saved with the VM definition.
This keeps historical evidence on the 40 GiB PVC without changing measured
running-disk format or comparing competitors concurrently.

E2 k3s positive trials also request the native Ubuntu `linux-image-virtual`
candidate captured during preparation, using Ubuntu's normal signed APT sources.
The requested package version, before/after `uname -r`, native APT output and
whether the kernel actually changed are recorded. If the cloud image already
contains that candidate, an APT no-op is not called a kernel upgrade. Negative
signer/hash trials stay confined to the laboratory package and must leave all
boot files unchanged. No unattended-upgrades setting is disabled for the test.

## Completion audit and final service evidence

Run `python3 audit-suite.py /work/field-edge/results.jsonl` inside the pod (or
against the copied article `results/edge.jsonl`). It checks exact product,
protocol, fault and repetition coverage, excludes invalid fixtures, and accepts
unavailable cells only when an explicit reason is recorded. A nonzero exit
means cells remain. This is a coverage audit, not proof that product gates,
required fixes, captures or publication are complete.

All E2 products additionally require the final 60 seconds of external HTTP,
append and ConfigMap probes to succeed with at least 99% of scheduled request
counts present. This evidence gate prevents boot-state rollback alone from
being reported as application recovery. Observer overload invalidates the
fixture. Incorrect HTTP content and acknowledged-record corruption remain
separate measurements.

`chart-storage.py` draws actual per-minute external W failures, API operation p99 and request counts, with UTC-derived fault/relief markers. Missing series produce no invented graph. `artifact_descriptions.py` distinguishes console, observer, integrity, boot-slot and chart evidence in the article manifest.

## Sequential continuation

After E2 main has completed and its findings have been reviewed, run
`bash run-table-tail.sh` inside the pod. It calls the other E2 lanes, then
E3–E10 in table order, checking machine-record coverage after each stage.
Preparation checkpoints retain logs and refuse to overwrite interrupted setup.
Completed trials are skipped by their runners; a partial trial requires evidence
review and fixture repair. Product failures remain visible and do not become
unsupported merely because an assertion failed. Completion of this wrapper
alone does not satisfy required product fixes, reruns, artifact inspection,
article conclusions or the final unmerged PR.

`audit-suite.py RECORDS --through E3` limits the audit to that point in table
order. Its unavailable-cell exception requires an explicitly recorded reason.

E2 provenance records include both the baseline image and the actual test
payload: kuberoot target bundle SHA256/version, Talos installer manifest digest
(the upgrade request uses `@sha256:`), and k3s laboratory package plus signed APT
index digests. The base-image hash alone does not identify an injected release.

### E1 when the Kubernetes API stays unavailable

The observed Talos offline reboot left etcd/kubelet/trustd waiting for time sync
(`TimeStatus.synced=false`). `E1-talos-time-sync-scene.sh` records those real
states without changing NTP or the guest configuration. The original E1 scene
can exit on its missing-image API request; `continue-failed-wan.py` retains that
failed recording, waits for its parent queue to end, and performs the planned
WAN relief only after the full hour. It records relief time, observes another
340 seconds, exports the original observer evidence and preserves the stopped
disk before publication. This is a collection continuation, not a guest repair.
An unobservable missing-image error or unavailable durable log remains a failed
or unknown gate, never a fabricated Kubernetes object or zero data loss.
Supplementary real captures and their integrity manifests accompany the record.

`build-health-image.sh` prepares the separate fix52db7b1 image only after the
original main E2 wrong-content and incompatible-state findings are recorded.
It refuses active DUTs and checks the exact tested source hashes. The source
worktree is independent, all kuberoot binaries/initrd are rebuilt, the pinned
main kernel/userland and laboratory signing trust are retained. A fresh
`prepare-health-golden.sh` installation is exposed as the `health` lane;
original main records/golden images remain unchanged. These image/preparation
scripts have not yet run. Unit/codegen success is not a field rerun result.

### E2 control-client disconnection (before the first E2 run)

Research S05 says “Disconnect the manager immediately after reboot.” The E2
lane implements this with one submitted upgrade: kuberoot's one-shot kubectl
request has already exited, APT/reboot SSH commands have ended, and the original
Talos upgrade client is terminated in the observer VM when the target boot is
observed. Remaining product calls read status/logs; W still performs its declared
ConfigMap workload. No upgrade, rollback or repair command is sent after reboot.
WAN remains available equally for all products. This avoids introducing an
additional complete-WAN/NTP fault into the application-fault experiment; that
fault and the observed Talos dependency are retained in E1. The protocol is
`upgrade-client-disconnect-v1`; earlier prepared scripts had not executed E2.

### Application-health reruns after original E2 findings

After all original main trials and the comparison lanes, build the fixed image
with `build-health-image.sh`, install a fresh fixed A with
`prepare-health-golden.sh`, then run
`build-fault-bundles.sh /work/field-edge/build-health/out/amd64 health` and
`run-health-upgrade-tests.sh`. The latter runs ten fresh clones each of a
healthy control, broken pod network, wrong content, and incompatible state. Both A and B contain
the health-gate implementation. The control has its own release version and
no fault service; its successful acceptance is a separate observation.

`application-health-checks.json` checks the complete 1024-byte W response via
NodePort and the append service's record-format health endpoint. The exact
checks are included in the public Upgrade request and result. Original main
and release trials never receive these options. State-format damage and ACK
loss remain failures even if the OS correctly rolls back; no data repair is
performed. Build and rerun scripts are preparation, not measured evidence.

`run-table-tail.sh` runs all original E2 comparisons, then the fixed control and
c/d reruns before E3. Preparation checkpoints retain interrupted work for
diagnosis. A passing control and wrong-content rollback are required; the
incompatible-state case must demonstrate OS rollback but may still fail its
data gate. A fix PR and review of the captured evidence remain separate tasks.

E2 kuberoot rollback timing is checked against three times (300 seconds plus
the maximum of the ten measured E-B2 power-on-to-new-pod times), separately
from the driver safety timeout. The reference product and allowance are stored
in each applicable result. Fixed-main reruns use the same original-main
reference; release-testkey uses the unchanged release baseline.

E2 protocol `upgrade-client-disconnect-v2` corrects a measured harness issue:
the original fixed 65-second tail included normal workload startup after slot A
returned, leaving less than a full minute of healthy traffic. That original
trial and its result are retained. V2 starts checking after 65 seconds and
continues until a complete fresh 60-second HTTP/append/API window succeeds,
with a 240-second observation limit. This allows up to 180 seconds for service
recovery plus 60 seconds of confirmation. Only external observer records decide
success; no reboot, retry or repair is issued. All products use this rule.
The observer runtime is extended accordingly; the native OS rollback budget
is unchanged. V2 result, capture and observer filenames are separate, and only
V2 repetitions count toward E2 matrix coverage.

At stopped-DUT preservation boundaries, E2 may use a completed same-product
forensic image as the immutable backing for the next trial, reducing duplicate
OS payload storage. Its completed marker and absence of a live raw disk are
required. Safe rebase and full logical-byte comparison are still mandatory
before removing the new stopped raw disk. All backing images remain retained;
this changes evidence storage only, never the fresh raw disks used for trials.

`continue-after-main.py --parent PID` waits for the actual main runner to exit,
requires ten valid v2 records for every main E2 case, then invokes the full
table continuation. It never treats an early runner exit as completion.

To stay within the fixed PVC quota, stopped E2 repeats after repetition 1 with
status passed and zero ACK loss retire only their disposable raw clone after
publication. A retirement manifest records the exact result and allocated
bytes. The first disk of every case and every failed disk remain preserved;
all client records, slot observations, transcripts and captures remain retained.
This rule does not apply to other scenarios or any invalid/failed E2 trial.

The first main v2 pod-network trial verified the fault while the target slot
was nevertheless marked Good. The fixed health-gate lane therefore also runs
ten pod-network trials, in addition to the healthy control and c/d cases.
This is protection with explicitly configured application checks; it is not
a claim that the default API-only gate detects every data-plane failure.

Before an E2 capture, if PVC free space is below 5 GiB,
`prepare-run-capacity.py` may retire only `build-main/gocache`, a reproducible
Go compiler cache. It refuses any active DUT or Go compiler and writes a
before/after byte-count manifest. Source, module cache, built artifacts and
measurement evidence are not in this cleanup target.

### Unexpected storage errors during E2

E2 injects service faults, not storage errors. `upgrade-fault-trial.py` therefore
records QMP block error counters before shutdown and classifies unexpected I/O
failures as `invalid-fixture`. A native preboot Upgrade failure ends observation
without waiting for the rollback deadline. Keep the original capture, client
records and stopped disk; never count this as an observed service-fault rollback.
An explicit `retry.json` in a published, preserved invalid directory may name a
new `-attempt2` directory with a nonempty review reason. `reviewed-retry.py`
validates the record and disk preservation before the runner follows it.

`eio-diagnosis-scene.sh` and `eio-block-counters.py` preserve the exact supplemental
commands used for the main init-crash repetition 2 incident (2026-11-26).
They inspect native Upgrade/BootEntry state and live QMP write/read/flush errors.
The observed eight write errors occurred before the target boot; their cause
was not established. A successful subsequent scratch-file test would not
prove that the original storage fault was fixed.

`monitor-trial-resources.py` records PVC free bytes and pod memory counters every
five seconds until the named trial has a result. Future E2 observation rows also
include current PVC headroom. `archive-e2-retry-boundary.py` records the exact
incident-specific Mac maintenance invocation: it waits for the retry and its
rendered capture, verifies three unused Phase-1 disks in the established local
archive, then resumes the outer queue. The DUT is never paused for archiving.

### Direct-I/O diagnosis after a second preboot failure

Main pod-network repetition 2 also failed before target boot: 32 QEMU write
errors, with more than 5 GiB free on the PVC and no new OOM/memory-limit events.
The result is invalid and its disk/captures are retained. `io-probe/direct-io-alignment-probe.c`
is compiled only in the pod and creates a new scratch file using O_EXCL (initially 64 KiB, then a sparse
32 GiB file for approximately 12 MiB of scatter/gather write probes).
It records STATX_DIOALIGN and real scalar/vector direct-I/O return codes; no
measured image is opened for writing. Local statx reports memory alignment 512
and offset/length alignment 4096. Aligned scalar and split-vector tests pass.

`io-probe/qemu-io-diagnostic.c` is a diagnostic-only LD_PRELOAD pass-through for QEMU's
pread64/pwrite64/pwritev64 calls. It does not modify calls or results and logs
only offsets, lengths, alignment counts and return codes, never guest bytes.
`io-diagnostic-scene.sh` uses it in a separate non-scored experiment; its timing
must not be mixed into product results. Runtime ptrace is unavailable, and no
additional privileges are requested. Initial live QEMU probes correctly select
4096 request / 512 buffer alignment, so the alignment-probing hypothesis is
not yet established for the observed failures.

After two separately preserved preboot backend incidents, the kuberoot E2
runner permits at most three identical attempts when all of these are proved:
positive service-fault case, native preboot failure, nonzero QMP backend errors,
no target boot, no verified intended fault, published invalid result and a
fully preserved stopped disk. `review-backend-retry.py` writes an explicit
review marker for the next unique directory. Product failures, signature tests,
postboot errors and other fixture failures do not qualify. No cache/fabric/image
change or guest repair is performed; all invalid attempts remain visible. The
third backend-invalid attempt still stops for diagnosis. This is not a claim
that the underlying storage fault has been repaired.

### Disk retention for the full matrix

Public records, transcripts, GIFs, screenshots and exported client data are
retained for every attempt. Full stopped disks are retained for the first case,
all backend-invalid attempts, and every new failure signature. Within the
40 GiB PVC, `retire-known-e2-repeat.py` may remove a later stopped raw disk only
when its failed outcome, reason, image/commit, target payload, fault proof,
client failure counters and integrity conclusions match the retained first
case exactly, and all published public evidence exists. A new data-loss count,
new API failure, backend error or changed reason prevents retirement. Unknown
integrity is never converted into zero loss. A per-trial retirement manifest
states precisely which full disk is kept and which repeat is no longer kept.
This supersedes earlier chronological notes about retaining every failed disk.

All three E2 product drivers now record QMP backend errors through
`block_observations.py`; unexpected disk errors invalidate an E2 measurement
on competitors as well as kuberoot. E4 intentional storage faults are separate.

### Host-call observation variant for later E2 measurements

After the third recurring preboot backend failure, subsequent E2 drivers for
all products enable the same metadata-only observer built by
`build-io-observation.sh`. `io_observation.py` checks the source/binary SHA256
build manifest before launch and records both hashes in each result. Calls,
buffers, return codes and errno pass through unchanged; only diagnostic metadata
is appended. A real scalar/vector/sparse direct-I/O self-test gave byte-identical
return-code output with and without the observer and logged actual EINVALs.
This establishes pass-through behavior for those probes, not zero timing cost.
Wall-clock durations are kept as measured without adjustment; earlier runs
without `metrics.host_io_observation` used no host-call observer. Curves label
this variant. The initial separate diagnostic experiment stays excluded.

`chart-upgrade-trial.py` plots actual HTTP content correctness, fsync append ACKs
and ConfigMap probes in ten-second bins, plus cumulative acknowledged records.
Unknown record integrity remains unknown. Upgrade/BGood/rollback markers use
saved observations only. Charts render in the pod after each E2 experiment;
`backfill-e2-service-curves.py` adds a separate artifact manifest for earlier
published runs without changing their measured records.

The metadata-only E2 host I/O observer also records failed preadv64/fsync/fdatasync calls. Per-run source and library SHA256 distinguish observer revisions; successful flushes and data are not logged, and underlying calls/results/errno are preserved. A live QEMU keeps its mapped library revision until it exits.

Subsequent E2 trials retain `qmp-events.jsonl`: a passive QMP connection sends only the capability handshake, then records actual events with receipt UTC. `metrics.qmp_event_recording` declares its presence. Older runs have block counters but no continuous QMP event log. This helps distinguish guest-visible I/O failures from failed wrapped host syscalls; neither is silently treated as a product defect.

The passive recorder was checked against the running third main init-crash retry: it received the real guest RESET at 2026-11-26T18:18:17.974841Z. That diagnostic connection began mid-trial at18:17:21Z and is kept separately; it is not a complete event history of that run.

Capacity policy for completed E1: `retire-completed-e1-disks.py` may remove the three successful v2 release/main/k3s after-fault clone disks at an idle boundary below7GiB free. A Mac SHA256/size receipt covers every public artifact; the helper rechecks published success/loss0, artifact existence, absence of active DUTs and all QCOW2 backing references. Each disk SHA256 and deletion are recorded in a manifest. Golden images, firmware, failed/invalid disks and all public evidence remain. The three successful full-disk states themselves are no longer retained after retirement.

E3 also records block counters immediately before the cut and after recovery. Unexpected block I/O errors make the isolated power-loss result invalid, with both counter snapshots retained; this does not erase the outcome or establish its root cause. Upgrade phase hooks already pause at the selected phase, so the read-only counter query occurs while paused. For ordinary writes, the exact actual cut timestamp remains the timing reference. E4 deliberately injected EIO is not subject to this exclusion.
