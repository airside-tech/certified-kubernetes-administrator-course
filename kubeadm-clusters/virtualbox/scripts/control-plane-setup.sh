#!/usr/bin/env bash
set -Eeuo pipefail

if [[ "$EUID" -ne 0 ]]; then
    printf 'Kjør dette skriptet som root.\n' >&2
    exit 1
fi

PRIMARY_IP="${1:?Bruk: control-plane-setup.sh <node-ip> <pod-cidr> <service-cidr>}"
POD_CIDR="${2:?Mangler pod CIDR}"
SERVICE_CIDR="${3:?Mangler service CIDR}"

if [[ -f /etc/kubernetes/admin.conf ]]; then
    printf 'Control plane er allerede initialisert; hopper over kubeadm init.\n'
else
    kubeadm init \
        --pod-network-cidr "$POD_CIDR" \
        --service-cidr "$SERVICE_CIDR" \
        --apiserver-advertise-address "$PRIMARY_IP"
fi

KUBECONFIG_USER="${SUDO_USER:-}"
[[ -n "$KUBECONFIG_USER" ]] || {
    printf 'Fant ikke brukeren som startet sudo; kan ikke konfigurere kubeconfig.\n' >&2
    exit 1
}
KUBECONFIG_HOME="$(getent passwd "$KUBECONFIG_USER" | cut -d: -f6)"
[[ -n "$KUBECONFIG_HOME" ]] || {
    printf 'Fant ikke hjemmekatalogen til %s.\n' "$KUBECONFIG_USER" >&2
    exit 1
}

install -d -m 0755 -o "$KUBECONFIG_USER" -g "$(id -gn "$KUBECONFIG_USER")" "$KUBECONFIG_HOME/.kube"
install -m 0600 -o "$KUBECONFIG_USER" -g "$(id -gn "$KUBECONFIG_USER")" \
    /etc/kubernetes/admin.conf "$KUBECONFIG_HOME/.kube/config"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

kubectl --kubeconfig "$KUBECONFIG_HOME/.kube/config" apply --server-side --force-conflicts \
    -f https://raw.githubusercontent.com/projectcalico/calico/v3.33.1/manifests/operator-crds.yaml
kubectl --kubeconfig "$KUBECONFIG_HOME/.kube/config" apply \
    -f https://raw.githubusercontent.com/projectcalico/calico/v3.33.1/manifests/tigera-operator.yaml

curl -fsSLo "$WORK_DIR/custom-resources.yaml" \
    https://raw.githubusercontent.com/projectcalico/calico/v3.33.1/manifests/custom-resources.yaml
sed -i "s#192.168.0.0/16#${POD_CIDR}#" "$WORK_DIR/custom-resources.yaml"
grep -Fq "$POD_CIDR" "$WORK_DIR/custom-resources.yaml" || {
    printf 'Kunne ikke sette Calico IP-pool til %s.\n' "$POD_CIDR" >&2
    exit 1
}
kubectl --kubeconfig "$KUBECONFIG_HOME/.kube/config" apply -f "$WORK_DIR/custom-resources.yaml"

kubectl --kubeconfig "$KUBECONFIG_HOME/.kube/config" wait \
    --for=condition=Ready node/controlplane --timeout=600s
printf '\nControl plane og Calico er klare.\n'
