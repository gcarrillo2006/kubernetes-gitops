# Logging

Loki as the log store, Grafana Alloy as the collector, surfaced in the
existing Grafana. Lives in the `monitoring` namespace alongside Prometheus.

| Piece | What it does | Defined in |
|---|---|---|
| Loki | Stores and indexes logs | `loki-values.yaml` |
| Alloy (DaemonSet) | Tails `/var/log/pods` on every node, pushes to Loki | `alloy-values.yaml` |
| Grafana datasource | Makes Loki queryable in Explore | `loki-datasource.yaml` |
| Alloy (etcd hosts) | Ships the external etcd machines' journals | `etcd-hosts/` |

## Why `monitoring` and not its own namespace

Tailing pod logs means mounting `/var/log` from the host. The
`disallow-host-path` Kyverno ValidatingPolicy excludes a fixed list of
namespaces, and `monitoring` is on it — anywhere else this DaemonSet produces
a policy finding on every node. The policies are all `Audit`, so it would not
be blocked, but a finding nobody intends is how people learn to ignore the
report.

## Install

```bash
helm repo add grafana https://grafana.github.io/helm-charts
helm repo update
```

```bash
helm upgrade --install loki grafana/loki \
  --namespace monitoring --version 7.7.0 \
  --values platform/logging/loki-values.yaml --wait --timeout 15m
```

```bash
helm upgrade --install alloy grafana/alloy \
  --namespace monitoring --version 1.16.0 \
  --values platform/logging/alloy-values.yaml --wait --timeout 10m
```

```bash
kubectl apply -f platform/logging/loki-datasource.yaml
```

Then Grafana → Explore → **Loki**:

```
{namespace="kube-system"}
{app="infrastructure-portal"} |= "error"
{node="kube-agent-01", container="cilium-agent"}
```

## Two things that bit during the first install

**Alloy crash-looped on a read-only root.** `readOnlyRootFilesystem: true`
with Alloy's default `storagePath` of `/tmp/alloy` gives it nowhere to write:

```
Error: failed to create the remotecfg service: mkdir /tmp/alloy: read-only file system
```

Fixed by pointing `storagePath` at an explicitly mounted volume rather than by
relaxing the security context. That volume is a **hostPath**, not an emptyDir,
on purpose: it holds the positions file recording how far Alloy has read into
each log. An emptyDir is wiped on every pod restart, after which Alloy re-reads
every current log file from the top and pushes duplicates of everything still
on disk.

**Alloy runs as root.** Files under `/var/log/pods` are root-owned and not
world-readable, so file-based collection cannot satisfy
`require-run-as-nonroot`. This is inherent, not an oversight. The only way
around it is `loki.source.kubernetes`, which reads through the kubelet API and
needs no hostPath — at the cost of apiserver load that scales with pod count,
and missed lines across log rotation.

## Loki storage — do not scale this up

Loki runs in `SingleBinary` mode with the `filesystem` store on an RWX PVC from
the `nfs` StorageClass. NFS was chosen over topolvm so Loki is not pinned to
one node the way Grafana and the registry are.

**`singleBinary.replicas` must stay at 1.** Loki's own docs advise against
POSIX-shared filesystems for this store because the TSDB index and WAL depend
on locking and rename semantics NFS implements loosely. One replica means one
writer and no contention. Two writers against the same NFS directory will
corrupt the index. To scale out, move to object storage (MinIO/S3) — that is
the mode Loki expects for multiple writers.

Retention is 30 days (`limits_config.retention_period`), enforced by the
compactor — `retention_period` alone does nothing without
`compactor.retention_enabled: true`.

## etcd logs — the host-side half

**This cluster's etcd is external.** The apiserver points at
`https://10.0.60.{11,12,13}:2379`; there are no etcd pods. The in-cluster
DaemonSet therefore cannot see etcd's logs at all, and no amount of cluster
configuration changes that — the logs are journald entries on three machines
outside the cluster.

Getting them requires running a collector **on those hosts**. `etcd-hosts/`
holds a validated Alloy config for exactly that.

### Before you start

Two things are unverified, because those hosts are not reachable from the
cluster or from the admin workstation — every port (2379, 2381, 22) is
filtered in that direction:

1. **The unit name.** `systemctl list-units --type=service | grep -i etcd`.
   The config keeps `etcd.service`; adjust if it differs, or drop the filter
   if etcd runs as a container.
2. **Reachability to Loki.** The etcd hosts must reach
   `https://loki.example.com` (the Cilium Gateway VIP `10.10.2.19`).
   Traffic in the opposite direction is firewalled, so do not assume this
   direction is open:
   ```bash
   curl -sv https://loki.example.com/ready --resolve loki.example.com:443:10.10.2.19
   ```
   There is no public DNS record for that name, so the hosts need an internal
   resolver that knows it or an `/etc/hosts` entry.

### Install, on each of the three hosts

```bash
# 1. Alloy
ARCH=$(dpkg --print-architecture 2>/dev/null || echo amd64)
curl -fsSL -O "https://github.com/grafana/alloy/releases/download/v1.22.0/alloy-linux-${ARCH}.zip"
unzip -o "alloy-linux-${ARCH}.zip" && sudo install -m 0755 "alloy-linux-${ARCH}" /usr/local/bin/alloy
```

```bash
# 2. User, directories, config
sudo useradd --system --no-create-home --shell /usr/sbin/nologin alloy || true
sudo usermod -aG systemd-journal alloy          # read the journal
sudo mkdir -p /etc/alloy /var/lib/alloy/journal
sudo chown -R alloy:alloy /var/lib/alloy
sudo cp config.alloy /etc/alloy/config.alloy    # from platform/logging/etcd-hosts/
```

```bash
# 3. Check the config parses before starting anything
sudo /usr/local/bin/alloy validate /etc/alloy/config.alloy
```

```bash
# 4. Service
sudo cp alloy.service /etc/systemd/system/      # from platform/logging/etcd-hosts/
sudo systemctl daemon-reload
sudo systemctl enable --now alloy
sudo systemctl status alloy --no-pager
```

### Confirm it worked

In Grafana → Explore → Loki:

```
{job="etcd-host"}
{job="etcd-host", unit="etcd.service"} |= "took too long"
```

`took too long` / `apply request took too long` are etcd's usual complaints
when disk latency is hurting the cluster, which is the main reason to want
these logs next to the Prometheus metrics.

## Security note on the Loki endpoint

`loki.example.com` has a real Let's Encrypt certificate (DNS-01) but **no
public DNS record**, matching how `prometheus` and `alertmanager` are exposed.
It differs from those in one way that matters: it accepts **writes**. Loki runs
with `auth_enabled: false`, so anything that can reach the VIP on 443 can push
arbitrary log lines into it. On this LAN that is the same trust boundary the
other two already sit behind, but it is a write path, not a read path — worth
knowing before that VIP is ever exposed more widely. Putting a bearer token or
mTLS in front of the push path is the fix if that changes.
