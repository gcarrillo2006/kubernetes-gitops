# Proxmox ClusterClasses (CAPMOX)

One file per ClusterClass, named after it. A TenantCluster with
`provider: proxmox` picks one with `spec.proxmox.bootstrap`:

| Class | `bootstrap` | Nodes | API VIP | VM template |
|---|---|---|---|---|
| `proxmox-talos` | `talos` (default) | Talos Linux, CABPT + CACPPT | Talos built-in VIP | tags `capi` + `talos-<talos version>`, from `../../vm-templates/talos-template-job.yaml` |
| `proxmox-kubeadm` | `kubeadm` | Ubuntu, kubeadm | kube-vip (ARP) | tags `capi` + `<kubernetes version>`, from `../../vm-templates/ubuntu-build-job.yaml` |

Both use the same infrastructure side: CAPMOX clones the template (full clone,
`uniqueSubset` tag match) into pool `capi`, VM IDs 2000-2999, NIC on `vmbr0`
VLAN 60, node IPs from a per-cluster pool that CAPMOX creates from `nodeAddresses`.

## Variables

| Variable | Set by | Notes |
|---|---|---|
| `controlPlaneEndpoint` | cluster-provisioner, from `spec.proxmox` | API VIP, `10.10.0.10`-`.49`, outside `nodeAddresses` |
| `nodeAddresses` | cluster-provisioner, from `spec.proxmox` | addresses, ranges or CIDRs in `10.10.0.50`-`.249`; control plane + workers + 1 spare |
| `site` | class default | node `pve`, storage `local-lvm`, `vmbr0` VLAN 60, gateway/DNS `10.10.0.1` + `1.1.1.1`, `/24`, tags `[capi]`, VM IDs 2000-2999, pool `capi` |
| `talos` (talos only) | class default | `version` v1.14.8, Image Factory `schematic` (adds qemu-guest-agent) |
| `controlPlaneMachine`, `workerMachine` | optional | `cores` / `memoryMiB` / `diskGiB`, default 2 / 4096 / 40 |
| `sshAuthorizedKeys` (kubeadm only) | optional | break-glass keys for `root` |

## proxmox-talos details

- **Node to Machine link.** CAPMOX writes `provider-id: proxmox://<VM UUID>` into
  the VM's cloud-init meta-data (`metadataSettings.providerIDInjection`), Talos'
  nocloud platform reads it, and the Talos Cloud Controller Manager (installed by
  Talos from `cluster.externalCloudProvider`) sets it on the Node.
- **Kubelet flags** go into the `KubeletConfig` document. Talos 1.14 generates that
  document; also setting `machine.kubelet` makes the config invalid and Talos never
  starts its API.
- **CAPMOX checks:** `skipCloudInitStatus: true` (Talos has no cloud-init); the
  guest-agent check stays on.
- **Templates are immutable** (`TalosControlPlaneTemplate`, `TalosConfigTemplate`):
  change one by adding a `-vN` copy and pointing the class at it. Current: `-v2`.
- **Upgrades.** Kubernetes: bump `kubernetesVersion` (within what the Talos release
  supports). Talos: create the new template, then bump the `talos` default; the
  patch also sets the installer image `factory.talos.dev/nocloud-installer/<schematic>:<version>`.
- **CNI:** flannel, Talos' default.

## Tested

2026-12-15, Cluster `talos-test` (1 control plane, 1 worker, Kubernetes v1.35.12,
VIP `10.10.0.10`, nodes `.50`/`.51`): bootstrapped, both nodes Ready with
`proxmox://<uuid>` provider IDs matching their Machines; Talos CCM, flannel and
CoreDNS running. `proxmox-kubeadm` was tested up to the Proxmox API only (no
Ubuntu template yet).

## Test a change by hand

```sh
kubectl create namespace tenant-test
kubectl apply -f - <<'EOF'
apiVersion: cluster.x-k8s.io/v1beta2
kind: Cluster
metadata: { name: talos-test, namespace: tenant-test }
spec:
  topology:
    classRef: { name: proxmox-talos, namespace: capi-classes }
    version: v1.35.12
    controlPlane: { replicas: 1 }
    workers:
      machineDeployments: [{ class: default-worker, name: md-0, replicas: 1 }]
    variables:
      - { name: controlPlaneEndpoint, value: 10.10.0.10 }
      - { name: nodeAddresses, value: ["10.10.0.50-10.10.0.54"] }
EOF
```
Delete it with `kubectl -n tenant-test delete cluster talos-test`; CAPMOX deletes
its VMs.
