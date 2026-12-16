#!/usr/bin/env bash
# Seal a Secret for Git. Reads plaintext from the live cluster or from stdin,
# never writes plaintext to disk, and keeps only name/namespace/type/data
# (annotations such as kubectl's last-applied-configuration would otherwise be
# copied into the sealed file UNENCRYPTED).
#
#   scripts/seal-secret.sh <namespace> <name> <out.yaml>          # from the live Secret
#   kubectl create secret generic NAME -n NS --from-literal=k=v --dry-run=client -o json \
#     | scripts/seal-secret.sh - - <out.yaml>                      # from stdin
#
# Uses the committed public key (platform/sealed-secrets/pub-cert.pem), so
# it also works without cluster access when reading from stdin.
#
# Opt-in: SEAL_KEEP_LABELS=1 also keeps metadata.labels (needed for Secrets that
# consumers find by label, e.g. Argo CD cluster/repo Secrets). Off by default so
# tool-owned labels on live Secrets (Argo CD tracking, Helm) are never copied.
set -euo pipefail
[ $# -eq 3 ] || { sed -n 2,11p "$0"; exit 2; }
ns=$1 name=$2 out=$3
cert="$(git -C "$(dirname "$0")" rev-parse --show-toplevel)/platform/sealed-secrets/pub-cert.pem"

if [ "$ns" = - ]; then src=$(cat); else src=$(kubectl get secret -n "$ns" "$name" -o json); fi

printf '%s' "$src" | python3 -I -c '
import json, sys
s = json.load(sys.stdin)
m = s["metadata"]
meta = {"name": m["name"], "namespace": m["namespace"]}
if sys.argv[1] == "1" and m.get("labels"): meta["labels"] = m["labels"]
clean = {"apiVersion": "v1", "kind": "Secret", "metadata": meta,
         "type": s.get("type", "Opaque")}
if s.get("data"): clean["data"] = s["data"]
if s.get("stringData"): clean["stringData"] = s["stringData"]
json.dump(clean, sys.stdout)
' "${SEAL_KEEP_LABELS:-0}" | kubeseal --cert "$cert" --scope strict -o yaml > "$out.tmp"
mv "$out.tmp" "$out"
echo "sealed $(grep -m1 '  name:' "$out" | awk '{print $2}') -> $out"
