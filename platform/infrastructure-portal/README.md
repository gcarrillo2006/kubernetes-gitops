# infrastructure-portal (platform side)

The portal app itself is in `apps/infrastructure-portal`; its code is in the
`infrastructure/infrastructure-portal` repo. This folder holds what the app
project may not create:

- `cluster-rbac.yaml`: read-only access to TenantClusters cluster-wide (status
  only; specs hold no secrets). Applied by `argocd/platform/infrastructure-portal.yaml`.
- `tenant-access/`: a Role and RoleBinding put into every portal client's
  `tenant-<client>` namespace by the `portal-tenant-access` ApplicationSet,
  letting the portal read that client's `k8s-kubeconfig-public` Secret and
  nothing else.

## How an order becomes a cluster

1. The customer pays in Stripe Checkout; Stripe calls `/stripe/webhook`.
2. The portal commits `clients/<client>/k8s.yaml` (a TenantCluster) and a
   `README.md` to `infrastructure/tenants` as `portal-bot`, which can write to
   that repo only.
3. The `portal-tenants` ApplicationSet (project `portal-tenants`: TenantCluster
   objects in `tenant-*` namespaces, nothing else) syncs the folder; the
   operator creates the cluster; the portal shows the kubeconfig when Ready.
4. When the subscription ends, the portal deletes `k8s.yaml` (keeping the
   README so the Application stays) and Argo CD prunes the TenantCluster.

The ApplicationSet never deletes Applications (`applicationsSync:
create-update`), so a Git outage or a bad commit can't remove clusters in bulk.
