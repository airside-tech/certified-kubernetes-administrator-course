#!/usr/bin/env bash
set -Eeuo pipefail

if [[ "$EUID" -ne 0 ]]; then
    printf 'Kjør dette skriptet som root.\n' >&2
    exit 1
fi

NODE_IP="${1:?Bruk: node-setup.sh <node-ip>}"
KUBE_MINOR="${2:?Mangler stabil Kubernetes minor-versjon}"
[[ "$KUBE_MINOR" =~ ^v[0-9]+\.[0-9]+$ ]] || {
    printf 'Ugyldig Kubernetes minor-versjon: %s\n' "$KUBE_MINOR" >&2
    exit 1
}

export DEBIAN_FRONTEND=noninteractive
KUBE_REPO=/etc/apt/sources.list.d/kubernetes.list
if [[ -f "$KUBE_REPO" ]]; then
    sed -i -E 's#(https://pkgs\.k8s\.io/core:/stable:)v([0-9]+\.[0-9]+)/deb#\1/v\2/deb#' "$KUBE_REPO"
fi
apt-get update
apt-get install -y apt-transport-https ca-certificates curl gpg

cat > /etc/modules-load.d/k8s.conf <<'EOF'
overlay
br_netfilter
EOF
modprobe overlay
modprobe br_netfilter

cat > /etc/sysctl.d/k8s.conf <<'EOF'
net.bridge.bridge-nf-call-iptables  = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward                 = 1
EOF
sysctl --system

if swapon --noheadings --show | grep -q .; then
    swapoff -a
    sed -ri '/^[[:space:]]*[^#].*[[:space:]]swap[[:space:]]/s/^/#/' /etc/fstab
fi

apt-get install -y containerd
mkdir -p /etc/containerd
containerd config default | sed 's/SystemdCgroup = false/SystemdCgroup = true/' > /etc/containerd/config.toml
grep -q 'SystemdCgroup = true' /etc/containerd/config.toml
systemctl enable --now containerd
systemctl restart containerd
systemctl is-active --quiet containerd

mkdir -p /etc/apt/keyrings
curl -fsSL "https://pkgs.k8s.io/core:/stable:/${KUBE_MINOR}/deb/Release.key" |
    gpg --dearmor --yes -o /etc/apt/keyrings/kubernetes-apt-keyring.gpg
printf 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/%s/deb/ /\n' \
    "$KUBE_MINOR" > "$KUBE_REPO"

apt-get update
apt-get install -y kubelet kubeadm kubectl cri-tools
apt-mark hold kubelet kubeadm kubectl

crictl config \
    --set runtime-endpoint=unix:///run/containerd/containerd.sock \
    --set image-endpoint=unix:///run/containerd/containerd.sock

printf "KUBELET_EXTRA_ARGS='--node-ip %s'\n" "$NODE_IP" > /etc/default/kubelet
systemctl enable kubelet

printf '\nNode-oppsett fullført for %s (Kubernetes %s).\n' "$(hostname)" "$KUBE_MINOR"
