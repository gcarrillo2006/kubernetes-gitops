# Gitea: git.example.com

The Git server Argo CD reads from. Two Gitea pods, a two-instance Postgres and a small
Valkey, so a node drain or failure never takes it down.

| | |
|---|---|
| Chart | `gitea-charts/gitea` 12.7.0 (Gitea 1.27.0), release `gitea`, namespace `gitea` |
| Gitea | 2 replicas on different non-GPU nodes, PDB `maxUnavailable: 1`, rolling updates (`maxSurge: 1`) |
| Repositories | PVC `gitea-shared-storage`, ReadWriteMany, 20 Gi on NFS (`10.10.1.10:/srv/nfs/gitea/gitea-shared-storage`), static PV in `storage.yaml` |
| Database | CloudNativePG `gitea-db`, 2 instances on different nodes, 5 Gi each on `topolvm-provisioner` |
| Queue / cache | Valkey `gitea-valkey` (`valkey.yaml`), 1 pod, append-only file on NFS; password in SealedSecret `gitea-valkey` |
| Sessions / issue search | database (`session.PROVIDER: db`, `ISSUE_INDEXER_TYPE: db`); code search off |
| Access | https://git.example.com, private LAN VIP 10.10.2.22, DNS-only Cloudflare record |
| Sign-up | Disabled; sign-in required to see anything |
| SSH | Off. Push and pull over HTTPS. |

## Install / upgrade

```sh
helm repo add gitea-charts https://dl.gitea.com/charts/
kubectl apply --server-side --field-manager=homelab -f platform/gitea/gitea.yaml \
  -f platform/gitea/storage.yaml -f platform/gitea/gitea-valkey.sealedsecret.yaml -f platform/gitea/valkey.yaml \
  -f platform/gitea/backup.yaml
# once only: admin credentials (never in Git)
kubectl -n gitea create secret generic gitea-admin \
  --from-literal=username=gitea_admin --from-literal=password="$(openssl rand -base64 24 | tr -d '/+=')"
helm upgrade --install gitea gitea-charts/gitea --version 12.7.0 -n gitea -f platform/gitea/gitea-values.yaml
```
Gitea is installed directly, not by Argo CD, because Argo CD bootstraps from it.

## Node drains and upgrades

Nothing in `gitea` blocks `kubectl drain`, and Gitea stays up throughout:

- **Gitea pods:** the PDB lets one go at a time; the other keeps serving.
- **Database:** when a node with the primary is cordoned, CloudNativePG switches the
  primary to the other instance (about 10 s, during which Gitea gets "connection
  refused" and retries), then the old primary is evicted as a replica. Its disk is
  local (TopoLVM), so that replica stays Pending until its node is back.
- **Valkey:** one pod; it moves to another node in seconds and keeps its data (NFS).

Multi-replica rules the chart enforces: a ReadWriteMany volume, a shared queue/cache,
no `bleve` indexer, and no `GIT_GC_REPOS` cron.

## Log in

```sh
kubectl -n gitea get secret gitea-admin -o jsonpath='{.data.password}' | base64 -d; echo
```
User `gitea_admin`. Create your own user under **Site Administration → User Accounts**
and add it as an owner of the `infrastructure` organization; keep `gitea_admin` for
break-glass. `passwordMode: keepUpdated` resets the admin password to the Secret on
every start, so change it by editing the Secret, not in the UI.

## Push this repository

`infrastructure/kubernetes` exists (private, empty). The repo's `origin` already points
at it:
```sh
git push -u origin main
```
Git asks for a username and password: use your Gitea user and an access token
(**Settings → Applications**, scope `write:repository`) as the password.

## Argo CD read access (in place)

Gitea's deploy keys are SSH-only and SSH is off, so Argo CD uses a read-only user:

| | |
|---|---|
| Gitea user | `argocd`, restricted (sees only what its teams grant) |
| Team | `infrastructure/readers`: **Read** on code, all repositories of the org |
| Token | `argocd-repo-server`, scope `read:repository` (writes return 403) |
| Argo CD | Secret `argocd/repo-git-kubernetes`, label `argocd.argoproj.io/secret-type=repository` |

The token exists only in that Secret. To rotate it, sign in as `gitea_admin`, open
**Site Administration → User Accounts → argocd**, set a new password, sign in as
`argocd`, create a new `read:repository` token, delete the old one, then:
```sh
kubectl -n argocd patch secret repo-git-kubernetes --type merge \
  -p '{"stringData":{"password":"<new token>"}}'
```
To give Argo CD another repository of the `infrastructure` org, nothing changes in
Gitea (the team covers all of them); add a Secret per repo URL, or turn this one into a
`repo-creds` template for the `https://git.example.com/infrastructure` prefix.

## Backups

- **Repositories:** on NFS, so they are covered by whatever backs up
  `10.10.1.10:/srv/nfs`.
- **Database:** CronJob `gitea-db-backup` (`backup.yaml`) runs `pg_dump` every night at
  03:30 (Europe/Madrid) on **kube-agent-gpu-02**, into PVC `gitea-db-backups` (5 Gi,
  TopoLVM on gpu-02's own disk: away from both database nodes and from NFS). Keeps
  14 days, never fewer than the newest 7. If gpu-02 is off, that night is skipped.
  Run one now: `kubectl -n gitea create job --from=cronjob/gitea-db-backup gitea-db-backup-manual`.
  Restore into an empty database with Gitea scaled to 0:
  `pg_restore --clean --if-exists --no-owner -d gitea /backups/daily-gitea-<ts>.dump`.
  The first dump was restore-tested on 2026-12-11 (all 116 tables, counts matched live).
  The PVC's StorageClass reclaims with Delete: deleting the PVC deletes the dumps.
- **Full restore point:** `kubectl -n gitea exec deploy/gitea -- gitea dump -c /data/gitea/conf/app.ini --file /data/manual-backups/<name>.tar.gz --type tar.gz --tempdir /data/tmp`
  writes to the NFS volume. `pre-ha-20261211.tar.gz` there is the state before the move
  to two replicas.

## Later

- **Ceph:** only the Rook operator is installed; there is no CephCluster and no free
  disks. Once one exists, create a ReadWriteMany PVC on CephFS, copy `/data` across with
  Gitea scaled to 0, and point `persistence.claimName` at it.
- **CI:** Gitea Actions plus an `act_runner` Deployment can build the operator and portal
  images.
