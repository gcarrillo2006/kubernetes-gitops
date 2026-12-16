# CI: builds on gpu-02

A Gitea Actions runner (`runner.yaml`) pinned to `kube-agent-gpu-02` with a rootless
BuildKit sidecar. Jobs with `runs-on: gpu02` run there; when gpu-02 is off, Gitea keeps
them queued. The build cache lives in the registry (`:buildcache`), so it survives
reboots.

The runner is registered for the whole Gitea instance, so every repo's workflows can
use it. Workflows live in the app repos (e.g. `infrastructure/my-app`:
`.gitea/workflows/build-deploy.yaml`); they build there and commit only the new image
tag to this repo.

## One-time setup

1. **gpu-02 on and schedulable.** It is cordoned today:
   `kubectl uncordon kube-agent-gpu-02` once it is back.
2. **Runner registration token.** Sealed in `gitea-runner.sealedsecret.yaml`. To replace
   it: Gitea → Site Administration → Actions → Runners → *Create new runner*, then
   ```sh
   kubectl create secret generic gitea-runner -n ci --from-literal=token='<token>' \
     --dry-run=client -o json | scripts/seal-secret.sh - - platform/ci/gitea-runner.sealedsecret.yaml
   ```
   The token is only used at first registration; the registration itself is kept in
   `/data/.runner` on the runner's PVC.
3. **Registry credentials for workflows.** Done: organization `infrastructure` Actions
   secrets `REGISTRY_USERNAME` and `REGISTRY_PASSWORD` (push access to the registry).
4. **Write access to this repo for app CI.** Create a bot user (e.g. `gitops-bot`) with
   write access to `infrastructure/kubernetes` only, give it a token with
   `write:repository`, and store it as organization Actions secret `GITOPS_PUSH_TOKEN`.
   (A job's own token only covers the repo it runs in.)

## Replaces

The old flow (`scripts/build.sh` in the app repos, from a Mac, through the `gpu02`
buildx builder in namespace `buildkit`) still works for emergencies. Once CI is
proven, remove that builder: `docker buildx rm gpu02` (deletes `buildkit/gpu020`).
