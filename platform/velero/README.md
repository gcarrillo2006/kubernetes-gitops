# Velero: backups and disaster recovery

Daily at 02:30, Velero backs up **every namespace** to a Cloudflare R2 bucket
(prefix `homelab/`) and keeps each backup 30 days (`values.yaml`, schedule
`velero-daily`).

| What | How |
|---|---|
| Kubernetes objects (including Secrets) | Velero tarballs in R2 |
| Volume data | Kopia through the node-agent DaemonSet, encrypted with the repository password (`velero-repo-credentials`, sealed) |
| Skipped volumes | scratch (`emptyDir`), model caches (80Gi and up), PostgreSQL data, Prometheus/Alertmanager, Loki, Valkey: `volume-policy.yaml` |
| PostgreSQL (gitea-db, postgres-ha) | not Velero: CloudNativePG's Barman Cloud plugin archives every WAL segment and takes a daily base backup to `s3://disaster-recovery/cnpg/<namespace>/`, kept 30 days (see Databases below) |

Everything else in the cluster is in Git and comes back through Argo CD; Velero
covers what Git does not: volume data, Cluster API and TenantCluster state,
vCluster data, Gitea repositories.

## R2 setup (once)

1. Cloudflare dashboard → R2 → create the bucket (no public access).
2. R2 → **Manage API tokens** → create a token with **Object Read & Write**,
   limited to that bucket. Note the Access Key ID and Secret Access Key.
3. Put the bucket name and its S3 endpoint in `values.yaml` (`bucket`, `s3Url`).
   Copy the endpoint from the bucket's **Settings → S3 API**: a bucket in a
   jurisdiction has it in the host (`<account>.us.r2...`, `.eu.`), and the
   plain `<account>.r2...` host answers `AccessDenied` for it.
   If the token has **Client IP Address Filtering**, it must include the
   cluster's public IP.
4. Seal the key pair (prompts; nothing is echoed or written in plain text):
   ```sh
   read -r "ID?R2 access key ID: "; read -rs "KEY?R2 secret access key: "; echo
   kubectl create secret generic velero-r2 -n velero \
     --from-file=cloud=<(printf '[default]\naws_access_key_id=%s\naws_secret_access_key=%s\n' "$ID" "$KEY") \
     --dry-run=client -o json | scripts/seal-secret.sh - - platform/velero/velero-r2.sealedsecret.yaml
   unset ID KEY
   ```

## Day to day

- Status: `velero backup get` (or the `velero` app in Argo CD; the BackupStorageLocation
  `r2` must be `Available`).
- Backup now: `velero backup create --from-schedule velero-daily`.
- Restore one namespace: `velero restore create --from-backup <backup> --include-namespaces <ns>`.

## Databases

Each database has an ObjectStore `r2` and a ScheduledBackup `<cluster>-daily`
next to its Cluster (e.g. `platform/gitea/db-backup-r2.yaml`).

- Status: `kubectl get backups.postgresql.cnpg.io -A` and the Cluster's
  `ContinuousArchiving` condition.
- Restore = a new Cluster bootstrapped from the archive, at the latest point or
  any time in the last 30 days:
  ```yaml
  spec:
    bootstrap:
      recovery:
        source: origin
        # recoveryTarget: { targetTime: "2026-12-15 10:00:00+00" }
    externalClusters:
      - name: origin
        plugin:
          name: barman-cloud.cloudnative-pg.io
          parameters:
            barmanObjectName: r2
            serverName: <original cluster name>
  ```
  Give the new Cluster a different `barmanObjectName` (or `serverName`) for its
  own archive, so it does not write over the one it restores from.

## Disaster recovery (cluster lost)

1. Rebuild the nodes and Kubernetes.
2. Restore the **Sealed Secrets private key** from its offline copy
   (`platform/sealed-secrets/README.md`). Without it, no sealed Secret in this
   repo, including Velero's R2 token and repository password, can be decrypted.
3. Bootstrap Argo CD (root `README.md`). Argo CD reinstalls everything,
   Velero included, which then lists the backups in R2.
4. Recreate the databases from R2 (Databases above), then restore the rest, e.g. `velero restore create --from-backup <latest> --exclude-namespaces argocd,kube-system,velero`.

## Security notes

- The object tarballs (Secrets included) are not encrypted by Velero: only the
  R2 token protects them. Keep the token limited to this bucket and don't reuse it.
- The R2 token and the Kopia password are sealed in Git; a lost cluster is
  recovered with the offline Sealed Secrets key.
