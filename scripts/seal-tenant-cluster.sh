#!/usr/bin/env bash
# Register a client's cluster in Argo CD, the GitOps way: builds the Argo CD
# cluster Secret from the cluster's CAPI kubeconfig and SEALS it into
# tenants/<client>/argocd/cluster.sealedsecret.yaml. Commit that file; the
# tenant-argocd ApplicationSet applies it and Argo CD can then deploy
# tenants/<client>/apps/* into the cluster (as cluster "tenant-<client>").
#
#   scripts/seal-tenant-cluster.sh <client> <tenantcluster>
#
# Needs kubectl on the management cluster and the TenantCluster Ready (its
# <tenantcluster>-kubeconfig Secret must exist). The kubeconfig only passes
# through pipes and /dev/fd, never a file. Re-run when the cluster is
# recreated or its client certificate is renewed (vcluster: yearly).
#
# For a vcluster the server is its in-cluster Service as
# https://<tenantcluster>.tenant-<client> (resolved through the pods' DNS search
# path): the vcluster certificate lists that name but not the .svc form. For
# VM clusters, the API server address in the kubeconfig.
set -euo pipefail
[ $# -eq 2 ] || { sed -n 2,18p "$0"; exit 2; }
client=$1 tc=$2 ns="tenant-$1"
here="$(cd "$(dirname "$0")" && pwd)"
root="$(git -C "$here" rev-parse --show-toplevel)"
outdir="${root}/tenants/${client}/argocd"
[ -d "${root}/tenants/${client}" ] || { echo "no tenants/${client}/ - is '${client}' a client?" >&2; exit 1; }
mkdir -p "$outdir"

provider=$(kubectl -n "$ns" get tenantcluster "$tc" -o jsonpath='{.spec.provider}')
server=""
[ "$provider" = vcluster ] && server="https://${tc}.${ns}:443"

kubectl config view --raw -o json --kubeconfig <(
  kubectl -n "$ns" get secret "${tc}-kubeconfig" -o jsonpath='{.data.value}' | base64 -d) \
| python3 -I -c '
import json, sys
kc = json.load(sys.stdin)
client, server = sys.argv[1], sys.argv[2]
cluster = kc["clusters"][0]["cluster"]
user = kc["users"][0]["user"]
tls = {"caData": cluster["certificate-authority-data"]}
config = {"tlsClientConfig": tls}
if user.get("client-certificate-data"):
    tls["certData"] = user["client-certificate-data"]
    tls["keyData"] = user["client-key-data"]
elif user.get("token"):
    config["bearerToken"] = user["token"]
else:
    sys.exit("kubeconfig has neither a client certificate nor a token")
name = "tenant-" + client
secret = {
  "apiVersion": "v1", "kind": "Secret", "type": "Opaque",
  "metadata": {"name": "cluster-" + name, "namespace": "argocd",
               "labels": {"argocd.argoproj.io/secret-type": "cluster",
                          "platform.example.com/tenant": client}},
  "stringData": {"name": name, "server": server or cluster["server"],
                 "config": json.dumps(config)},
}
json.dump(secret, sys.stdout)
' "$client" "$server" \
  | SEAL_KEEP_LABELS=1 "${here}/seal-secret.sh" - - "${outdir}/cluster.sealedsecret.yaml"
