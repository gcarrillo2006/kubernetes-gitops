# infrastructure/kubernetes

> **Public, sanitized copy.** Domains are `example.com`, LAN addresses are
> placeholders in `10.10.0.0/16`, cloud account IDs are dummies, and every
> SealedSecret value is `REPLACE_WITH_KUBESEAL_OUTPUT`. To use it, replace the
> domain and addresses with yours and re-seal each secret against your own
> sealed-secrets controller (see [platform/sealed-secrets/README.md](platform/sealed-secrets/README.md)).

The GitOps repository: every Kubernetes object the clusters run, and nothing else.
Argo CD reads it from `https://git.example.com/infrastructure/kubernetes.git`
(branch `main`). Source code lives in each app's own repository; their CI builds
images and only commits image tags back here.

```
bootstrap/root.yaml      app of apps -> argocd/ (the only object applied by hand)
argocd/                  what Argo CD deploys, and in which order
  projects.yaml          AppProjects: platform | apps | tenants
  platform/              one Application per platform component
  apps/apps.yaml         ApplicationSet: one Application per apps/<app>/overlays/<cluster>
  tenants/tenants.yaml   ApplicationSet: one Application per tenants/<client> (its TenantClusters)
  tenants/tenant-argocd.yaml  per-client AppProject + cluster registration (tenants/<client>/argocd/)
  tenants/tenant-apps.yaml    client workloads into the client's cluster (tenants/<client>/apps/<app>/)
platform/<component>/    management-cluster components (values, manifests, sealed secrets, README)
apps/<app>/              business apps
  base/                  manifests shared by every cluster
  overlays/<cluster>/    per-cluster version: image tags, patches, target.yaml
tenants/<client>/        client clusters (TenantCluster objects); argocd/ and apps/<app>/ for workloads; _examples/ not synced
docs/                    runbooks that are not one component (Proxmox certificate, ...)
scripts/seal-secret.sh   encrypt a Secret for Git
scripts/seal-tenant-cluster.sh  register a client's cluster in Argo CD (sealed)
.githooks/pre-commit     blocks plaintext secrets
```

## Platform components

| Folder | What | Managed by |
|---|---|---|
| `argocd` | Argo CD config, health checks, OIDC via Authelia | hand (`kubectl apply`) |
| `sealed-secrets` | decrypts `*.sealedsecret.yaml` | Argo CD (wave 0) |
| `tenant-guardrails` | admission rules that keep clients apart; `tenant-domains.yaml` = the domains each client may use | Argo CD (wave 1) |
| `cluster-api`, `cluster-provisioner` | CAPI providers (incl. Talos), ClusterClasses, VM template Jobs, TenantCluster operator ([platform/cluster-api/README.md](platform/cluster-api/README.md)) | Argo CD (waves 1-3); `vm-templates/` Jobs by hand |
| `ci` | Gitea Actions runner + BuildKit on gpu-02 | Argo CD (wave 1) |
| `authelia`, `cert-manager`, `cilium`, `ddns`, `external-dns`, `gateway-api`, `gitea`, `gpu-operator`, `kyverno`, `logging`, `metrics-server`, `monitoring`, `network-policies`, `nfs-csi`, `pdb`, `registry`, `rook-ceph`, `topolvm` | the rest of the cluster | hand (Helm / `kubectl apply`), see each README or file header |

"Hand" components are next in line for Argo CD: add an Application in
`argocd/platform/` pointing at the folder (Helm chart + `valuesObject`, or a
`kustomization.yaml`), one component at a time, checking the diff before enabling sync.

## Apps

| App | Source repo | Deployed by |
|---|---|---|
| `infrastructure-portal` | `infrastructure/infrastructure-portal` (CI on gpu-02) | Argo CD, `overlays/homelab` |
| `llm-serving` | upstream images (vLLM, llama.cpp, ComfyUI) | Argo CD |

### Versions per cluster
Each `apps/<app>/overlays/<cluster>/` pins its own image tags, so clusters can run
different versions. Its `target.yaml` names the Argo CD cluster and namespace:
```yaml
cluster: in-cluster      # Argo CD cluster name
namespace: infrastructure-portal
```
- **New build:** the app's CI bumps the tag in the overlays it deploys to (by default `homelab`).
- **Promote:** copy the tag to another overlay (or run the app's workflow by hand with that cluster).
- **New cluster:** register it in Argo CD, copy an overlay folder, edit `target.yaml`.

## Sync order

| Wave | What |
|---|---|
| -1 | AppProjects |
| 0 | `sealed-secrets` |
| 1 | `cluster-api-operator` (Helm), `ci`, `tenant-guardrails` |
| 2 | `capi-providers` |
| 3 | `capi-classes`, `cluster-provisioner` |
| 4 | `tenants` → `tenant-<client>`; `tenant-argocd` → `tenant-<client>-argocd` |
| 5 | `apps` → `<app>-<cluster>`; `tenant-apps` → `<client>-<app>` |

Waves wait for health thanks to the Lua health checks in `platform/argocd/argocd-cm.yaml`.

## Rules

- **Only Kubernetes objects and their config.** No source code, Dockerfiles or build
  output; those belong in the app's repo.
- **No plaintext secrets.** Seal them (`platform/sealed-secrets/README.md`). The
  pre-commit hook enforces it; enable it once per clone: `git config core.hooksPath .githooks`.
- **No cascading deletes.** No Application has a `resources-finalizer`; the
  ApplicationSets preserve resources when an Application is removed.
- **Everything is installed by Argo CD.** No `helm install`/`upgrade` and no
  `kubectl apply` on the cluster: change the repo and merge. Argo CD's selfHeal
  reverts changes made by hand. The only exception is bootstrapping (below).
- **Sync speed:** Gitea's org webhook (`infrastructure` → `http://argocd-server.argocd.svc/api/webhook`,
  Gogs format, push events) makes Argo CD sync seconds after a merge; without it
  Argo CD polls every ~3 minutes. Gitea may only send webhooks to that host
  (`platform/gitea/gitea-values.yaml`). The webhook has no shared secret
  (Argo CD would need it in the hand-managed `argocd-secret`); anyone who can
  reach it can only make Argo CD re-read Git, not change what it deploys.
- **Secrets:** every Secret is sealed in Git (`scripts/seal-secret.sh`); none
  are created by hand. Exceptions: Argo CD's own `argocd-secret` and
  `argocd-initial-admin-secret`, and Secrets operators generate.
- **Backups:** Velero copies the cluster to Cloudflare R2 every night
  (`platform/velero/README.md`, including disaster recovery).
- **No auto-prune for infrastructure:** `capi-providers`, `capi-classes`, `sealed-secrets`
  and every `tenant-*` app need a deliberate prune.

## Bootstrap

```sh
kubectl create namespace argocd
kubectl apply -k platform/argocd --server-side            # Argo CD + config + health checks
kubectl apply -f bootstrap/root.yaml --server-side        # from here on, Argo CD manages everything (itself included)
```
Before that: back up the Sealed Secrets key, create the CI Secrets
(`platform/ci/README.md`), and push the operator image.
