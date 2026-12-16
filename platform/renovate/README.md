# Renovate: dependency update PRs

A CronJob (every 2 hours) runs Renovate against every repo in the Gitea organization
`infrastructure`. It opens one PR per update; you review and merge. In this repo the
rules are in `/renovate.json`.

| What | Where |
|---|---|
| Identity | Gitea user `renovate-bot` (restricted, write on the `infrastructure` repos) |
| Token | `renovate-token.sealedsecret.yaml` (`RENOVATE_TOKEN`) |
| Dashboard | issue "Dependency Dashboard" in each repo (majors wait for approval there) |

## What gets updated in this repo
- Helm chart versions in Argo CD Applications (`argocd/**`)
- container images in manifests (`platform/**`, `apps/**`) and Helm values files
- Cluster API provider versions (`platform/cluster-api/providers`, `# renovate:` comments)

Not updated: our own images on `registry.example.com` (CI owns those tags).

**Components not yet in Argo CD** (installed by hand with Helm or `kubectl apply`):
merging their PR only changes Git. Each such PR says so; apply it as the
component's README describes.

## Run now / logs
```sh
kubectl -n renovate create job --from=cronjob/renovate renovate-manual-$(date +%s)
kubectl -n renovate logs -f job/<name>
```

## Rotate the token
As admin, reset `renovate-bot`'s password, create a token with scopes `read:user`,
`read:misc`, `read:organization`, `write:repository`, `write:issue`, then:
```sh
kubectl create secret generic renovate-token -n renovate --from-literal=RENOVATE_TOKEN='<token>' \
  --dry-run=client -o json | scripts/seal-secret.sh - - platform/renovate/renovate-token.sealedsecret.yaml
```

## GitHub token (recommended)
Go modules and GitHub-hosted dependencies hit GitHub's anonymous rate limit (60
requests/hour). Add a read-only GitHub token (fine-grained, public repos, no
permissions) as `GITHUB_COM_TOKEN` to the same Secret and re-seal both keys.
