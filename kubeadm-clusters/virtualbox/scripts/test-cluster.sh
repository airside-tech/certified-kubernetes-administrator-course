#!/usr/bin/env bash
set -Eeuo pipefail

NODE01="${1:-node01}"
NODE02="${2:-node02}"

kubectl wait --for=condition=Ready nodes --all --timeout=600s
kubectl get nodes -o wide

kubectl create deployment nginx --image=nginx:alpine --dry-run=client -o yaml |
    kubectl apply -f -
kubectl expose deployment nginx --type=NodePort --port=80 --dry-run=client -o yaml |
    kubectl apply -f -
kubectl wait --for=condition=Available deployment/nginx --timeout=180s

PORT_NUMBER="$(kubectl get service nginx -o jsonpath='{.spec.ports[0].nodePort}')"
[[ "$PORT_NUMBER" =~ ^[0-9]+$ ]] || {
    printf 'Kunne ikke hente NodePort fra nginx-tjenesten.\n' >&2
    exit 1
}
printf '\nTester nginx på NodePort %s\n' "$PORT_NUMBER"

for node in "$NODE01" "$NODE02"; do
    printf 'Venter på http://%s:%s/ ...\n' "$node" "$PORT_NUMBER"
    curl --fail --silent --show-error --retry 20 --retry-delay 3 --retry-connrefused \
        "http://${node}:${PORT_NUMBER}/" >/dev/null
    printf '%s svarte OK.\n' "$node"
done

printf '\nCluster-test bestått.\n'
