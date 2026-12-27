# Installing Kubernetes the kubeadm way on  VirtualBox

Updated December 2026

[Click here](./docs/01-prerequisites.md) to begin.

## Automated kubeadm setup

After creating and provisioning `controlplane`, `node01` and `node02` with
Vagrant, run this from the VirtualBox directory on the host:

```bash
./setup-cluster.sh
```

The script uses `vagrant ssh` to configure the three running VMs, initializes
the control plane, installs Calico, joins both workers, and checks the cluster
with an nginx NodePort service. It pauses at checkpoints before changing the
cluster, after preparing all nodes, and before joining the workers. You do not
need to copy the scripts into the VMs.

The default pod and service networks are `10.244.0.0/16` and `10.96.0.0/16`.
Override them from the host if those ranges overlap networks already in use:

```bash
POD_CIDR=10.244.0.0/16 SERVICE_CIDR=10.96.0.0/16 ./setup-cluster.sh
```

**Systemd cgroup driver:** containerd is configured with
`SystemdCgroup = true`. This makes containerd use systemd to account for and
manage container resources, matching kubelet's cgroup driver. Keeping the two
drivers consistent is important for stable pod startup and resource management.

The first setup expects fresh Kubernetes nodes. If it stops after initializing
the control plane, run it again to resume the Calico and worker-join steps. It
deliberately does not run `kubeadm reset` or change an unrelated existing
cluster.
