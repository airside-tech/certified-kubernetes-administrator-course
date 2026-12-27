#!/usr/bin/env bash
set -Eeuo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

POD_CIDR="${POD_CIDR:-10.244.0.0/16}"
SERVICE_CIDR="${SERVICE_CIDR:-10.96.0.0/16}"
NODES=(controlplane node01 node02)
RESUME_CLUSTER=0

fail() {
    printf 'FEIL: %s\n' "$*" >&2
    exit 1
}

pause_at_checkpoint() {
    printf '\n%s\n' "$1"
    read -r -p "Trykk Enter for å fortsette, eller Ctrl-C for å avbryte. "
}

require_command() {
    command -v "$1" >/dev/null 2>&1 || fail "Fant ikke '$1'. Kjør skriptet på vertsmaskinen med Vagrant installert."
}

run_guest_script() {
    local vm="$1"
    local script="$2"
    shift 2
    vagrant ssh "$vm" -- sudo bash -s -- "$@" < "$SCRIPT_DIR/scripts/$script"
}

get_primary_ip() {
    local vm="$1"
    local ip
    ip="$(vagrant ssh "$vm" -- grep '^PRIMARY_IP=' /etc/environment)" ||
        fail "Kunne ikke hente PRIMARY_IP fra $vm. Sjekk Vagrant-provisioneringen."
    ip="${ip#PRIMARY_IP=}"
    [[ "$ip" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]] ||
        fail "Ugyldig eller manglende PRIMARY_IP på $vm: '$ip'"
    printf '%s' "$ip"
}

require_command vagrant
[[ -f "$SCRIPT_DIR/Vagrantfile" ]] || fail "Kjør dette fra VirtualBox-labben med Vagrantfile."
[[ "$POD_CIDR" != "$SERVICE_CIDR" ]] || fail "POD_CIDR og SERVICE_CIDR må være forskjellige."

for vm in "${NODES[@]}"; do
    status="$(vagrant status --machine-readable "$vm")" ||
        fail "Kunne ikke hente Vagrant-status for $vm."
    grep -Fq ",$vm,state,running" <<< "$status" ||
        fail "$vm kjører ikke. Start maskinene med: vagrant up"
done

if vagrant ssh controlplane -- sudo test -e /etc/kubernetes/admin.conf; then
    RESUME_CLUSTER=1
    printf 'Fant et initialisert control plane; fortsetter fra Calico/join-fasen.\n'
else
    for vm in "${NODES[@]}"; do
        if vagrant ssh "$vm" -- sudo test -e /etc/kubernetes/kubelet.conf; then
            fail "$vm har allerede kubelet.conf, men controlplane er ikke initialisert. Sjekk tilstanden manuelt; kubeadm reset kjøres ikke."
        fi
    done
fi

declare -A NODE_IPS
for vm in "${NODES[@]}"; do
    NODE_IPS["$vm"]="$(get_primary_ip "$vm")"
    printf '%-12s %s\n' "$vm" "${NODE_IPS[$vm]}"
done

KUBE_VERSION="$(vagrant ssh controlplane -- curl -fsSL https://dl.k8s.io/release/stable.txt)" ||
    fail "Kunne ikke hente stabil Kubernetes-versjon."
[[ "$KUBE_VERSION" =~ ^v[0-9]+\.[0-9]+\.[0-9]+$ ]] ||
    fail "Uventet stabil Kubernetes-versjon: '$KUBE_VERSION'"
KUBE_MINOR="${KUBE_VERSION%.*}"

printf '\nKubernetes-oppsett for %s, %s og %s\n' "${NODES[@]}"
printf 'Pod CIDR:     %s\nService CIDR: %s\n' "$POD_CIDR" "$SERVICE_CIDR"
printf 'Kubernetes:   %s (samme minor-versjon på alle noder)\n' "$KUBE_VERSION"
printf 'Skriptet endrer VM-ene ved å installere Kubernetes og initialisere en ny cluster.\n'
pause_at_checkpoint "Kontrollpunkt 1/4: Bekreft IP-adressene og CIDR-områdene ovenfor."

if (( RESUME_CLUSTER )); then
    printf 'Hopper over nodeforberedelsen; control plane er allerede initialisert.\n'
else
    for vm in "${NODES[@]}"; do
        printf '\n=== Installerer kubeadm, kubelet, kubectl og containerd på %s ===\n' "$vm"
        run_guest_script "$vm" node-setup.sh "${NODE_IPS[$vm]}" "$KUBE_MINOR"
    done
fi

pause_at_checkpoint "Kontrollpunkt 2/4: Grunnoppsettet er ferdig på alle tre noder."

printf '\n=== Initialiserer control plane og installerer Calico ===\n'
run_guest_script controlplane control-plane-setup.sh \
    "${NODE_IPS[controlplane]}" "$POD_CIDR" "$SERVICE_CIDR"

JOIN_COMMAND="$(vagrant ssh controlplane -- sudo kubeadm token create --print-join-command)" ||
    fail "Kunne ikke hente kubeadm join-kommando fra controlplane."
read -r -a JOIN_ARGS <<< "$JOIN_COMMAND"
[[ "${JOIN_ARGS[0]:-}" == kubeadm && "${JOIN_ARGS[1]:-}" == join ]] ||
    fail "Control plane returnerte en uventet kubeadm join-kommando."
printf '\nWorker-kommandoen som brukes:\n%s\n' "$JOIN_COMMAND"
pause_at_checkpoint "Kontrollpunkt 3/4: Control plane og Calico er satt opp. Fortsett for å koble til worker-nodene."

for vm in node01 node02; do
    printf '\n=== Kobler %s til clusteret ===\n' "$vm"
    if vagrant ssh controlplane -- kubectl get node "$vm" >/dev/null 2>&1; then
        printf '%s er allerede registrert i clusteret; hopper over join.\n' "$vm"
    elif vagrant ssh "$vm" -- sudo test -e /etc/kubernetes/kubelet.conf; then
        fail "$vm har kubelet.conf, men er ikke registrert i clusteret. Undersøk noden før du forsøker join på nytt."
    else
        vagrant ssh "$vm" -- sudo "${JOIN_ARGS[@]}"
    fi
done

printf '\n=== Verifiserer noder og tester nginx-tjenesten ===\n'
vagrant ssh controlplane -- bash -s -- node01 node02 < "$SCRIPT_DIR/scripts/test-cluster.sh"

printf '\nFerdig. Clusteret er satt opp og testet.\n'
