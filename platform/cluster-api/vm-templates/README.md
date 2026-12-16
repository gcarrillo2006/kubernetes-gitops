# Proxmox VM templates

The Proxmox ClusterClasses clone a VM template that they find by tags
(`matchPolicy: uniqueSubset`, so exactly one template may match). The Jobs here
create those templates. They are not synced by Argo CD: run them by hand, once
per OS release, in namespace `image-builder` with the `image-builder@pve` token.

| Job | For class | Template | Tags | Takes |
|---|---|---|---|---|
| `talos-template.yaml` | `proxmox-talos` | `talos-v1-14-8` | `capi;talos;talos-v1.14.8` | ~1 min (download + import, no build) |
| `ubuntu-build.yaml` | `proxmox-kubeadm` | `ubuntu-2604-kube-v1.35.12` | `capi;v1.35.12;ubuntu-2604` | 20-40 min (Packer build) |

Both create the VM in pool `templates`; one Talos template serves every
Kubernetes version that Talos release supports, an Ubuntu template is per
Kubernetes version.

## Once: Proxmox user `image-builder@pve`

It may only touch VMs in pool `templates`, VLANs 50 (Ubuntu build) and 60
(Talos template NIC), and the two storages; it cannot see any other VM.
```sh
pveum role add ImageBuilder -privs "VM.Allocate VM.Audit VM.Config.CDROM VM.Config.Cloudinit VM.Config.CPU VM.Config.Disk VM.Config.HWType VM.Config.Memory VM.Config.Network VM.Config.Options VM.Console VM.GuestAgent.Audit VM.PowerMgmt Pool.Allocate"
pveum role add ImageBuilder-ISO -privs "Datastore.AllocateTemplate Datastore.AllocateSpace Datastore.Audit"
pveum user add image-builder@pve
pveum acl modify /pool/templates -user image-builder@pve -role ImageBuilder
pveum acl modify /nodes/pve -user image-builder@pve -role CAPMOX-Audit -propagate 0
pveum acl modify /sdn/zones/localnetwork/vmbr0/50 -user image-builder@pve -role PVESDNUser -propagate 0
pveum acl modify /sdn/zones/localnetwork/vmbr0/60 -user image-builder@pve -role PVESDNUser -propagate 0
pveum acl modify /storage/local-lvm -user image-builder@pve -role PVEDatastoreUser -propagate 0
pveum acl modify /storage/local -user image-builder@pve -role ImageBuilder-ISO -propagate 0
pveum user token add image-builder@pve build -privsep 0
```
`CAPMOX-Audit` is created in [../README.md](../README.md). The `local` storage needs
the `import` content type (also there). Seal the token (the value never touches
disk in plain text) and commit it; Argo CD (app `vm-templates`) applies it:
```sh
kubectl create secret generic image-builder-proxmox -n image-builder \
  --from-literal=username='image-builder@pve!build' --from-literal=token='<token secret>' \
  --dry-run=client -o json | scripts/seal-secret.sh - - platform/cluster-api/vm-templates/image-builder-proxmox.sealedsecret.yaml
```

## Talos template

1. For a new Talos release, edit `TALOS_VERSION` in `talos-template.yaml`
   (and `TALOS_SCHEMATIC` if the extensions change; get one from
   https://factory.talos.dev with `siderolabs/qemu-guest-agent`).
2. Merge the change, then start a run from the suspended CronJob: Argo CD UI,
   app `vm-templates` → CronJob `talos-template` → **Create Job**, or
   ```sh
   argocd app actions run vm-templates create-job --kind CronJob --resource-name talos-template
   ```
   Follow it in the Argo CD UI (the Job's pod logs).
   It does nothing if a template with `capi` + `talos-<version>` exists.
3. Bump the `talos` variable default in `../classes/proxmox/proxmox-talos.yaml`.

The template's NIC is on VLAN 60: Proxmox checks `SDN.Use` on the source NIC
when CAPMOX clones, and capmox may only use VLAN 60. The uploaded image stays in
`local:import` (image-builder may not delete storage content); the next run reuses it.

## Ubuntu template

Needs **DHCP, DNS and internet** on the build VLAN (`PROXMOX_VLAN`, 50) and SSH
from the cluster nodes to the build VM. VLAN 50 has no DHCP today, so the
installer stalls at the language selection.

1. Edit `K8S_SEMVER`, `K8S_SERIES`, `K8S_DEB`, `OS_TAG` in `ubuntu-build.yaml`.
2. Merge the change, then start a run: Argo CD UI, app `vm-templates` →
   CronJob `ubuntu-build` → **Create Job**, or
   ```sh
   argocd app actions run vm-templates create-job --kind CronJob --resource-name ubuntu-build
   ```
   Logs: the Job's `build` and `tag` containers in the Argo CD UI.
3. Use that `kubernetesVersion` in TenantClusters with `bootstrap: kubeadm`.

Rebuilding the same version: remove the `capi` tag from the old template first.
The Job patches image-builder v0.1.55 to create the VM inside pool `templates`
(upstream added a `pool` setting after that release).
