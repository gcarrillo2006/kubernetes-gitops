# Sealed Secrets: secrets in Git, encrypted

The controller (`kube-system/sealed-secrets-controller`, chart 2.22.0 / v0.41.2,
Application `argocd/platform/sealed-secrets.yaml`) decrypts `SealedSecret`
objects into normal Secrets. Only this cluster's private key can decrypt them, so the
`*.sealedsecret.yaml` files are safe to commit.

In this public copy every `encryptedData` value is the placeholder
`REPLACE_WITH_KUBESEAL_OUTPUT`: re-seal each secret against your own controller
before syncing. Fetch your controller's public key first (it is not committed here):
`kubeseal --fetch-cert > platform/sealed-secrets/pub-cert.pem`.

`pub-cert.pem` is the public key: anyone can encrypt with it, nobody can decrypt.

## Seal a secret

```sh
# A new secret (plaintext only on stdin, never on disk):
kubectl create secret generic my-secret -n my-ns --from-literal=password='...' \
  --dry-run=client -o json | scripts/seal-secret.sh - - path/to/my-secret.sealedsecret.yaml

# An existing Secret in the cluster:
scripts/seal-secret.sh my-ns my-secret path/to/my-secret.sealedsecret.yaml
```
Commit the `.sealedsecret.yaml`. Sealing is `--scope strict`: the result only decrypts
with that exact name and namespace.

To let a SealedSecret take over a Secret that already exists (created by hand), annotate
the live Secret first, or the controller refuses to overwrite it:
```sh
kubectl annotate secret -n my-ns my-secret sealedsecrets.bitnami.com/managed=true
```
After that, change the value by re-sealing and committing; edits made with `kubectl`
are overwritten.

## Already sealed

| Secret | File |
|---|---|
| `cert-manager/cloudflare-api-token` | `platform/cert-manager/cloudflare-api-token.sealedsecret.yaml` |
| `kube-system/cloudflare-api-token` (external-dns) | `platform/external-dns/cloudflare-api-token.sealedsecret.yaml` |
| `llm-serving/hf-token-secret` | `apps/llm-serving/base/hf-token-secret.sealedsecret.yaml` |

## Back up the private key (do this now)

If the cluster or `kube-system` is lost, these keys are the only way to decrypt what is
in Git. Store them **outside** the repo (password manager, offline disk):
```sh
kubectl get secret -n kube-system -l sealedsecrets.bitnami.com/sealed-secrets-key -o yaml \
  > sealed-secrets-key-backup.yaml     # git-ignored; move it somewhere safe, then delete it
```
Restore on a new cluster: apply that file before installing the controller.

The controller adds a new key every 30 days and keeps the old ones, so take a fresh
backup after each renewal (or periodically), and refresh `pub-cert.pem`:
`kubeseal --fetch-cert > platform/sealed-secrets/pub-cert.pem`.

## Guard rails

- `.gitignore` excludes `.env`, keys, kubeconfigs, `secret.yaml`, `*-secret.yaml`,
  `*.unsealed.yaml`.
- `.githooks/pre-commit` runs gitleaks on staged changes and rejects any plaintext
  `kind: Secret` with values. Enable it per clone: `git config core.hooksPath .githooks`.
