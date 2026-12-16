# gcp-kubeadm

CAPG on GCE VMs: kubeadm control plane + workers, GCP load balancer for the API.

Files to add here: `<class-name>.yaml` (the ClusterClass and its templates, one file per class) (control plane,
infrastructure cluster, machine templates, bootstrap config), all in namespace
`capi-classes`, and a `kustomization.yaml` listing them. Then enable `- gcp` in
`../kustomization.yaml`.

Every TenantCluster with `provider: gcp` (see operator `render.Defaults()`;
`baremetal` maps to metal3) uses this class.
