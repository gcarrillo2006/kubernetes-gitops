# tenants: client clusters

One folder per client. The `tenants` ApplicationSet
(`argocd/tenants/tenants.yaml`) turns every folder here into an Argo CD
Application `tenant-<client>` that syncs it into namespace `tenant-<client>`.
Folders starting with `_` (like `_examples`) are ignored.

```
tenants/
  acme/                      # client "acme" -> namespace tenant-acme
    web-prod.yaml            # TenantCluster (provider: proxmox)
    analytics.yaml           # TenantCluster (provider: gke)
  globex/
    main.yaml                # TenantCluster (provider: aks)
    azure-identity.yaml      # AzureClusterIdentity for this client's subscription
```

The folder name must be a DNS label (lowercase letters, digits, `-`).

## Add a client cluster

1. Create `tenants/<client>/` and add a TenantCluster file (copy one from
   `_examples/`; drop `metadata.namespace`, the Application sets it).
2. Merge to `main`. Argo CD creates `tenant-<client>`, the operator renders the CAPI
   objects, and the Application stays *Progressing* until the cluster is Ready.
3. Kubeconfigs, in `tenant-<client>`:
   - `<cluster>-kubeconfig-public` (key `config`): the one to give the client.
     It points at `https://api.<cluster>.<client>.example.com:6443`
     (`status.apiEndpoint`). vclusters and Talos clusters; kubeadm
     clusters have none.
   - `<cluster>-kubeconfig` (key `value`): in-cluster address, for the
     platform (Cluster API, Argo CD).

## Providers

| `provider` | Runs on | Needs |
|---|---|---|
| `proxmox` | Proxmox VMs (CAPMOX), Talos by default | `spec.proxmox`: `bootstrap` (`talos` → class `proxmox-talos`, `kubeadm` → `proxmox-kubeadm`), an API VIP from `10.10.0.10-49` and a node range from `10.10.0.50-249` |
| `vcluster` | virtual cluster inside the management cluster (CAPVC) | nothing: optional `spec.vcluster.size` (`small`/`medium`/`large`); no workers; one per client folder |
| `gcp` | GCE VMs (CAPG) | ClusterClass `gcp-kubeadm`, `gcp.yaml` provider enabled |
| `baremetal` | Metal3 hosts | ClusterClass `metal3-kubeadm`, Metal3 stack |
| `gke` | GKE | `gcp.yaml` provider enabled with GKE + MachinePool |
| `eks` | EKS | `aws.yaml` provider enabled with MachinePool, CAPA IAM roles |
| `aks` | AKS | `azure.yaml` provider enabled, an `AzureClusterIdentity` in the client folder |

ClusterClasses are shared by all clients in namespace `capi-classes`
(`platform/cluster-api/classes`); providers live in
`platform/cluster-api/providers`.

## Change or delete

- **Change:** edit the file. `provider` is immutable.
- **Delete a cluster:** remove its file. Auto-prune is off, so it only shows as
  OutOfSync; prune it in the Argo CD UI to tear the cluster down (the operator deletes
  the CAPI Cluster and waits until the machines are gone).
- **Remove a client:** delete its folder. The Application goes away but its
  TenantClusters stay (`preserveResourcesOnDeletion`); delete them on purpose first.

## Allowed objects

The `tenants` AppProject only accepts TenantCluster, AzureClusterIdentity,
InClusterIPPool and ConfigMap objects, in `tenant-*` namespaces. Credentials
(Secrets) are never in Git; create them in the client's namespace by hand.

## Workloads in a client's cluster

A client folder can also carry what runs *inside* its cluster
(full example: `_examples/vc-client/`):

```
tenants/<client>/
  vc-small.yaml                 TenantCluster (synced by "tenants")
  argocd/appproject.yaml        AppProject tenant-<client>: only cluster tenant-<client>
  argocd/cluster.sealedsecret.yaml   registers the cluster in Argo CD (generated)
  apps/<app>/                   one Argo CD Application "<client>-<app>", namespace <app>
```

1. Add the TenantCluster and wait until it is Ready.
2. `scripts/seal-tenant-cluster.sh <client> <tenantcluster>` writes
   `argocd/cluster.sealedsecret.yaml`. Commit it with `argocd/appproject.yaml`.
3. Add `apps/<app>/` folders (plain manifests or a `kustomization.yaml`).

Notes:
- Re-run the script when the cluster is recreated or its certificate renewed
  (vcluster client certificates last a year).
- Removing the folder keeps the AppProject and the cluster Secret in `argocd`
  (no cascading deletes): delete `appproject/tenant-<client>` and
  `secret/cluster-tenant-<client>` there by hand after the cluster is gone.
- Ingresses created in a vcluster are copied to the host and served by Cilium.
  Their hosts must be the client's domains or names under them: by default
  `<client>.example.com` (`<client>` = the folder name); other domains are set in
  [`platform/tenant-guardrails/tenant-domains.yaml`](../platform/tenant-guardrails/tenant-domains.yaml).
  They cannot have a rule without a host or a `defaultBackend`. The API server enforces this
  ([`platform/tenant-guardrails`](../platform/tenant-guardrails/ingress-hosts.yaml));
  a refused Ingress stays in the vcluster with a `SyncError` event saying why.
  DNS for the client's hostnames is not automatic yet.

