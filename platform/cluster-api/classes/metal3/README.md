# metal3-kubeadm

CAPM3 on BareMetalHosts: kubeadm, kube-vip VIP, Ironic via Redfish virtual media.

Files to add here: `<class-name>.yaml` (the ClusterClass and its templates, one file per class) (control plane,
infrastructure cluster, machine templates, bootstrap config), all in namespace
`capi-classes`, and a `kustomization.yaml` listing them. Then enable `- metal3` in
`../kustomization.yaml`.

Every TenantCluster with `provider: metal3` (see operator `render.Defaults()`;
`baremetal` maps to metal3) uses this class.
