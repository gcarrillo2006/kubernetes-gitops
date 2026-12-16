#!/usr/bin/env bash
# Generate new Authelia secrets as SEALED files for Git. Nothing is written to
# the cluster and no plaintext touches disk: values are piped straight into
# scripts/seal-secret.sh. Commit the changed files through a PR; Argo CD applies
# them.
#
#   platform/authelia/generate-secrets.sh core
#       New JWT/session/storage/OIDC keys and Argo CD client secret. Rewrites
#       platform/authelia/authelia-secrets.sealedsecret.yaml and
#       platform/argocd/argocd-oidc-authelia.sealedsecret.yaml (they must be
#       committed together). Everyone is logged out. The storage key encrypts
#       Authelia's database: rotating it makes stored 2FA/consent data
#       unreadable, so Authelia's DB must be reset at the same time.
#
#   AUTHELIA_EMAIL=you@example.com platform/authelia/generate-secrets.sh users
#       New users database with one admin and a random password, printed once
#       on this terminal. Rewrites platform/authelia/authelia-users.sealedsecret.yaml.
#       Optional: AUTHELIA_USER (default admin), AUTHELIA_DISPLAYNAME.
#
# Needs: kubectl (client only), openssl, docker (hashing with the authelia CLI).
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"
NS=authelia
IMAGE=ghcr.io/authelia/authelia:4.39.28
SEAL=scripts/seal-secret.sh

rand() { openssl rand -base64 96 | tr -d '\n=+/' | cut -c1-"${1:-64}"; }
digest() { docker run --rm "$IMAGE" authelia crypto hash generate "$@" | sed -n 's/^Digest: //p'; }

core() {
  local client_secret hmac jwks digest_out
  client_secret=$(rand 72)
  jwks=$(openssl genrsa 4096 2>/dev/null)
  digest_out=$(digest pbkdf2 --variant sha512 --password "$client_secret")
  [ -n "$digest_out" ] || { echo "hashing failed" >&2; exit 1; }
  kubectl create secret generic authelia-secrets -n "$NS" \
    --from-literal=jwt-secret="$(rand)" \
    --from-literal=session-secret="$(rand)" \
    --from-literal=storage-encryption-key="$(rand)" \
    --from-literal=oidc-hmac-secret="$(rand)" \
    --from-literal=oidc-jwks-key.pem="$jwks" \
    --from-literal=argocd-client-secret-digest="$digest_out" \
    --dry-run=client -o json | "$SEAL" - - platform/authelia/authelia-secrets.sealedsecret.yaml
  # Argo CD finds this Secret by its part-of label (argocd-cm: $argocd-oidc-authelia:clientSecret).
  kubectl create secret generic argocd-oidc-authelia -n argocd \
    --from-literal=clientSecret="$client_secret" --dry-run=client -o json \
    | kubectl label --local -f - app.kubernetes.io/part-of=argocd -o json \
    | SEAL_KEEP_LABELS=1 "$SEAL" - - platform/argocd/argocd-oidc-authelia.sealedsecret.yaml
  echo "Sealed new core secrets. Commit both files in one PR."
}

users() {
  local user="${AUTHELIA_USER:-admin}" email="${AUTHELIA_EMAIL:?set AUTHELIA_EMAIL}"
  local name="${AUTHELIA_DISPLAYNAME:-$user}" password hash
  password=$(rand 24)
  hash=$(digest argon2 --password "$password")
  [ -n "$hash" ] || { echo "hashing failed" >&2; exit 1; }
  kubectl create secret generic authelia-users -n "$NS" --from-literal=users_database.yml="users:
  ${user}:
    disabled: false
    displayname: \"${name}\"
    email: \"${email}\"
    password: \"${hash}\"
    groups:
      - admins
" --dry-run=client -o json | "$SEAL" - - platform/authelia/authelia-users.sealedsecret.yaml
  printf 'Sealed new users database. Initial password for %s (shown once):\n  %s\n' "$user" "$password" >/dev/tty
}

case "${1:-}" in
  core) core ;;
  users) users ;;
  *) sed -n '2,22p' "$0" | sed 's/^# \{0,1\}//'; exit 2 ;;
esac
