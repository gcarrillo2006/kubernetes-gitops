# Cluster API

Client clusters ("tenant clusters") are Cluster API clusters created from a
`TenantCluster` object by the operator in `platform/cluster-provisioner`. On
Proxmox they are Talos Linux VMs on VLAN 60, built from the `proxmox-talos`
ClusterClass.

```
tenants/<client>/<cluster>.yaml   TenantCluster (what the portal will write)
        │  cluster-provisioner (operator)
        ▼
Cluster (topology, class proxmox-<bootstrap>)  in namespace tenant-<client>
        │  CAPI core + CAPMOX + Talos providers
        ▼
Proxmox VMs in pool "capi", cloned from a template in pool "templates"
```

| Folder | What |
|---|---|
| `providers/` | Cluster API Operator provider objects: core, kubeadm, Talos, Proxmox (CAPMOX), in-cluster IPAM; GCP/AWS/Azure/Metal3 ready but not enabled |
| `classes/` | Shared ClusterClasses in namespace `capi-classes`, one file per class, named after it ([classes/proxmox/README.md](classes/proxmox/README.md)) |
| `vm-templates/` | Jobs that create the Proxmox VM templates the classes clone ([vm-templates/README.md](vm-templates/README.md)) |

## Sync order (Argo CD)

| Wave | Application | Source |
|---|---|---|
| 1 | `cluster-api-operator` | Helm chart `cluster-api-operator` |
| 2 | `capi-providers` | `providers/` |
| 3 | `capi-classes` | `classes/` |
| 3 | `cluster-provisioner` | `platform/cluster-provisioner/` (built from repo `infrastructure/cluster-provisioner`) |
| 4 | `tenants` (ApplicationSet) | `tenants/<client>/` |

`vm-templates/` is not synced: its Jobs run by hand, once per OS release.

## Versions

| Component | Version | Notes |
|---|---|---|
| Cluster API core, kubeadm | v1.14.5 | v1beta2 contract |
| CAPMOX (Proxmox) | v0.9.2, patched build `v0.9.2-patched.1` | see *Known issues* |
| Talos bootstrap (CABPT) / control plane (CACPPT) | v0.7.0-rc.0 / v0.6.0-rc.0 | release candidates: the first with v1beta2 and `TalosControlPlaneTemplate`; move to the final releases when out |
| In-cluster IPAM | v1.1.1 | |
| CAPVC (vCluster) | v0.3.0, vcluster chart 0.38.0 | v1beta1 contract; chart version set in the operator |
| Talos Linux | v1.14.8 | Kubernetes 1.32 - 1.37 |

Renovate opens PRs for all of them (`providers/*.yaml` carry `# renovate:` comments).

## Network

| | |
|---|---|
| Tenant VLAN | 60 on `vmbr0` (VLAN-aware bridge; the Proxmox host has no address on it) |
| Subnet | `10.10.0.0/24`, gateway and DNS `10.10.0.1` (router), switch `10.10.0.2` |
| API VIPs | `10.10.0.10` - `.49`, one per cluster |
| Node addresses | `10.10.0.50` - `.249`, a range per cluster (control plane + workers + 1 spare) |

Router firewall (stateful):

| From | To | Allow |
|---|---|---|
| Management nodes, VLAN 50 | `10.10.0.0/24` | TCP **50000** (Talos API: bootstrap, health) and **6443** (Kubernetes API: node refs, upgrades, Argo CD) |
| `10.10.0.0/24` | internet | yes (image pulls, time) |
| `10.10.0.0/24` | VLANs 10, 30, 40, 50, router admin | **no**: tenants never reach Proxmox, NFS, Gitea or the LAN |

Cilium masquerades pod traffic, so the management cluster reaches VLAN 60 from
the node addresses. Without TCP 50000 a cluster stops at "context deadline
exceeded" / `WaitingForTalosBoot`.

## Proxmox setup (once)

Two API users, each limited to what it needs:

| User | Token secret | Can do |
|---|---|---|
| `capmox@pve` | `capmox-system/capmox-variables` (hand-made) | full VM rights only in pool `capi`; clone from pool `templates`; VLAN 60; disks on `local-lvm`; cloud-init ISOs on `local`; read nodes |
| `image-builder@pve` | `image-builder/image-builder-proxmox` (sealed, in `vm-templates/`) | VMs only in pool `templates`; VLANs 50 and 60; disks on `local-lvm`; uploads to `local`; read node `pve` |

On the Proxmox host:
```sh
pveum role add CAPMOX-Audit -privs "Sys.Audit"
pveum role add CAPMOX-AllocateSpace -privs "Datastore.AllocateSpace"
pveum pool add capi --comment "Cluster API tenant VMs"
pveum pool add templates --comment "VM templates for Cluster API"
pveum user add capmox@pve
pveum user token add capmox@pve capi -privsep 0
pveum acl modify / -user capmox@pve -role CAPMOX-Audit -propagate 0
pveum acl modify /nodes -user capmox@pve -role CAPMOX-Audit
pveum acl modify /pool/capi -user capmox@pve -role PVEVMAdmin -propagate 0
pveum acl modify /pool/templates -user capmox@pve -role PVETemplateUser -propagate 0
pveum acl modify /sdn/zones/localnetwork/vmbr0/60 -user capmox@pve -role PVESDNUser -propagate 0
pveum acl modify /storage/local-lvm -user capmox@pve -role CAPMOX-AllocateSpace -propagate 0
pveum acl modify /storage/local -user capmox@pve -role PVEDatastoreAdmin -propagate 0
pvesm set local --content vztmpl,backup,iso,import
```
The image-builder user is in [vm-templates/README.md](vm-templates/README.md).
Then the CAPMOX credentials (the `proxmox` provider becomes Ready within a minute):
```sh
kubectl -n capmox-system create secret generic capmox-variables \
  --from-literal=PROXMOX_URL=https://pve.example.com:8006 \
  --from-literal=PROXMOX_TOKEN='capmox@pve!capi' \
  --from-literal=PROXMOX_SECRET='<token secret>'
```
`providers/proxmox.yaml` turns on TLS verification (`--proxmox-insecure=false`);
`pve.example.com` has a Let's Encrypt certificate ([docs/proxmox.md](../../docs/proxmox.md)).

Cloud providers (GCP/AWS/Azure) need their own credential Secrets before their
file is enabled in `providers/kustomization.yaml`; each file's header says which.

## Day to day

| Task | Change |
|---|---|
| New client cluster | add `tenants/<client>/<cluster>.yaml` ([tenants/README.md](../../tenants/README.md)) |
| Scale or upgrade a cluster | edit its file (`kubernetesVersion`, replicas) |
| Delete a cluster | remove its file, then prune it in Argo CD; CAPMOX deletes its VMs |
| New Talos release | bump the version in `vm-templates/talos-template.yaml`, merge, run its **Create Job** action, then bump the `talos` default in `classes/proxmox/proxmox-talos.yaml` |
| Change a Talos template object | add a new `-vN` template and point the class at it (Talos templates are immutable) |
| Upgrade a CAPI provider | merge the Renovate PR (or bump `spec.version` in `providers/`) |
| Release the operator | build the image on gpu-02, regenerate `platform/cluster-provisioner/install.yaml`, bump `newTag` there |

## Troubleshooting

```sh
# What a cluster is waiting for
kubectl -n tenant-<client> get cluster,machines,proxmoxmachines
kubectl -n tenant-<client> get taloscontrolplane -o jsonpath='{range .items[0].status.conditions[*]}{.type}={.status} {.message}{"\n"}{end}'
# Is the generated Talos config valid? (runs in the cluster; the config holds secrets)
kubectl run talos-validate -n tenant-<client> --rm -i --restart=Never --image=ghcr.io/siderolabs/talosctl:v1.14.8 \
  --overrides='{"spec":{"containers":[{"name":"v","image":"ghcr.io/siderolabs/talosctl:v1.14.8","args":["validate","--config","/c/value","--mode","cloud","--strict"],"volumeMounts":[{"name":"c","mountPath":"/c"}]}],"volumes":[{"name":"c","secret":{"secretName":"<machine>-bootstrap-data"}}]}}'
# Controller logs
kubectl -n capmox-system logs deploy/capmox-controller-manager --since=10m | grep -i error
kubectl -n cacppt-system logs deploy/cacppt-controller-manager --since=10m | grep -i error
```

| Symptom | Cause |
|---|---|
| `not authorized to access endpoint` (CAPMOX) | a Proxmox grant is missing. CAPMOX hides the detail: repeat the call with the capmox token (e.g. a `clone`) to see which privilege |
| VMs cloned but never started, ProxmoxMachine `Ready` | the clone failed once (e.g. permissions) and CAPMOX's state machine stayed in `CloningFailed`: delete the Cluster and its VMs, create it again |
| `WaitingForCloudInit` forever | the class must skip CAPMOX's cloud-init check for Talos (`checks.skipCloudInitStatus`) |
| Talos port 50000 refused | Talos rejected its config: run `talosctl validate` above |
| `context deadline exceeded` to `:50000` / `:6443` | firewall or routing to VLAN 60 (see *Network*) |

## Known issues

- **CAPMOX v0.9.2 cannot delete VMs on Proxmox >= 9.2.31** (fixed here by a patched
  build). It checks the VM ID with go-proxmox v0.8.2, which only knows the old
  message "VM <id> already exists"; Proxmox now says "guest ID <id> is already in
  use", so every delete failed and Machines stayed `Deleting`. The image
  `registry.example.com/platform/cluster-api-provider-proxmox:v0.9.2-patched.1`
  (repo `infrastructure/cluster-api-provider-proxmox`, branch `patched/v0.9.2`, one
  commit on top of the release, built on gpu-02) accepts both messages. Drop it
  (`imageUrl`, `imagePullSecrets` and `registry-pull.sealedsecret.yaml` in
  `providers/`) once an upstream release includes go-proxmox's fix; until then a
  CAPMOX version bump needs the patch rebuilt on the new tag.
- **Ubuntu templates** (`proxmox-kubeadm`) need DHCP on the build VLAN, which VLAN 50
  does not have; the Talos path needs no build.

## Virtual clusters (provider: vcluster)

For small clients that don't need their own nodes. A TenantCluster with
`provider: vcluster` becomes a CAPI `Cluster` plus a CAPVC `VCluster`; CAPVC installs
the vcluster chart into the tenant namespace (release named after the
TenantCluster). Ready in about a minute, no VMs, no IPs to allocate.

| | |
|---|---|
| Kubernetes | `spec.kubernetesVersion`, image `ghcr.io/loft-sh/kubernetes:<version>` |
| Datastore | embedded SQLite, 5Gi on `topolvm-provisioner` (local disk: SQLite and NFS don't mix); deleted with the cluster |
| Quota (`spec.vcluster.size`) | what the client's workloads get: small 2 CPU/4Gi requests, 4/8Gi limits, 30 pods · medium 4/8Gi, 60 pods, 1 LB · large 8/16Gi, 120 pods, 1 LB. The vcluster's own control plane (1 CPU/1.5Gi limits) and CoreDNS are added on top. Change any time |
| Pod defaults | containers without resources get 200m CPU / 256Mi limits, 50m / 64Mi requests |
| Settings | all of the above (chart version, storage, vcluster pod resources, pod defaults, sizes, extra chart values) live in [`platform/cluster-provisioner/vcluster-config.yaml`](../cluster-provisioner/vcluster-config.yaml). Change it through a PR: the operator restarts with it, and existing vclusters pick it up within 10 minutes. A bad value stops the new operator pod from starting, while the old one keeps running |
| Isolation | chart NetworkPolicies: no egress to 10/8, 172.16/12, 192.168/16, 100.64/10; LimitRange defaults; workloads run as pods in the tenant namespace on the shared nodes |
| Storage for workloads | host StorageClasses are synced in (`nfs`, `topolvm-*`); quota caps `requests.storage` |
| Access | public: `https://api.<name>.<client>.example.com:6443`, kubeconfig Secret `<name>-kubeconfig-public` (key `config`); in-cluster: `<name>-kubeconfig` (key `value`). See *Client API access* |

Limits: one vcluster per tenant namespace (the quota and policies are per
namespace); no worker pools (rejected); a node failure moves the vcluster pod,
but its TopoLVM volume pins it to that node until the node is back.
Upgrading = change `kubernetesVersion` (one minor at a time). Moving a client to
its own Proxmox cluster is a migration (new TenantCluster), not an in-place change.

## Client API access

`https://api.<cluster>.<client>.example.com:6443` (`status.apiEndpoint`).

```
client -> public IP:6443 -> router forward -> 10.10.2.23:6443
       -> tenant-api Gateway (TLS passthrough, picks the cluster by SNI)
       -> the client's own API server (authenticates the client)
```

- **Gateway:** `platform/tenant-api`, one `kube-api` listener for `*.example.com`,
  routes accepted only from namespaces labelled `platform.example.com/tenant`
  (set by the `tenants` ApplicationSet). Nothing is decrypted on the platform.
- **Per cluster, from the operator** (`--public-api-domain=example.com`): a TLSRoute
  `<name>-api` (owned by the TenantCluster), the hostname in the API server
  certificate, and the `<name>-kubeconfig-public` Secret. Clients can't create
  TLSRoutes: vclusters don't sync them to the host.
- **DNS:** external-dns (`gateway-tlsroute` source, v0.22+) creates the name as a
  CNAME to `edge.example.com`, which `platform/ddns` keeps on the public IP.
  external-dns runs `upsert-only`, so a deleted cluster's record stays until
  removed in Cloudflare.
- **Why 6443, not 443:** the public IP's 443 already goes to the public-web
  Gateway. Cilium unprograms every 443 listener when TLS passthrough and HTTPS
  share the port (tried 2026-12-15: the sites went down for ~2 minutes), and a
  Cilium Gateway can't forward into another Cilium Gateway.
- **Router:** forward public TCP 6443 to 10.10.2.23.
- **Proxmox clusters (Talos):** the operator sets the ClusterClass variable
  `apiCertSANs` (Talos adds it to the API certificate through a
  `KubeAPIServerConfig` document), creates a selectorless Service +
  EndpointSlice `<name>-api` for the VIP, and writes `<name>-kubeconfig-public`
  from CAPI's `<name>-kubeconfig` with the public server. The Gateway reaches
  the VIP over VLAN 60, which the firewall allows from VLAN 50 on TCP 6443.
  `kubeadm` clusters stay private (their class has no `apiCertSANs`).

## Talos etcd backups

Every Proxmox cluster running Talos gets a CronJob `<cluster>-etcd-backup` in
its `tenant-<client>` namespace on the management cluster (operator flags
`--etcd-backup-*` in `platform/cluster-provisioner/kustomization.yaml`):

- **02:00 UTC nightly:** `talosctl etcd snapshot` over the cluster's VIP, using
  the admin talosconfig CACPPT stores in `<cluster>-talosconfig`.
- **Upload** to the DR bucket as
  `talos-etcd/<client>/<cluster>/<UTC time>.db`; snapshots older than 14 days
  are deleted by the same job.
- **Credentials:** the operator copies `velero/velero-r2` into the namespace as
  `etcd-backup-s3`, owned by the TenantCluster. Clients can't reach the
  management cluster, so the key never enters their cluster.
- **Run one now:** `kubectl -n tenant-<client> create job etcd-backup-now --from=cronjob/<cluster>-etcd-backup`.
- **Restore** (cluster lost): download the snapshot, create the cluster again
  with the same VIP, then on the first control-plane node run
  `talosctl -n <VIP> bootstrap --recover-from=./etcd.db`
  ([Talos disaster recovery](https://www.talos.dev/latest/advanced/disaster-recovery/)).
- kubeadm clusters have no backup (no Talos API).

vClusters are covered by Velero (their data is a volume in the namespace).

## Safety choices

- **No cascading deletes.** Child Applications have no `resources-finalizer`, so
  deleting one orphans its resources. Deleting `cluster-api-operator` with a cascade
  would remove the CAPI CRDs and every Cluster with them.
- **No auto-prune where it destroys things.** `capi-providers`, `capi-classes` and
  every `tenant-*` app have `prune: false`: removing a file leaves the object
  OutOfSync until someone prunes it on purpose.

## Not done yet

- A CNI choice for client clusters (Talos ships flannel; the `cni=cilium` label the
  operator sets is for a future ApplicationSet).
- Registering client clusters in Argo CD, so ApplicationSets can install add-ons.
- ClusterClasses `gcp-kubeadm`, `metal3-kubeadm`; the Metal3 stack.
