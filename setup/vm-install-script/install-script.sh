#!/usr/bin/env bash
# Single-node KodeKloud lab bootstrap for a fresh Ubuntu 24.04 Azure VM.
# Usage: sudo bash install-script.sh --preflight
#        sudo bash install-script.sh --install
# Existing clusters are intentionally not reset. Review before running as root.
set -Eeuo pipefail
umask 022
trap 'printf "FAILED at line %s (exit %s). Inspect before rerunning.\n" "$LINENO" "$?" >&2' ERR
die() { printf 'ERROR: %s\n' "$*" >&2; exit 1; }
log() { printf '\n=== %s ===\n' "$*"; }

MODE="${1:-}"
[[ "$MODE" == --preflight || "$MODE" == --install ]] || die "Use --preflight or --install"
[[ $EUID -eq 0 ]] || die "Run with sudo as the lab user."
LAB_USER="${SUDO_USER:-}"
[[ -n "$LAB_USER" && "$LAB_USER" != root ]] || die "Invoke sudo from the non-root lab account."
id "$LAB_USER" >/dev/null
LAB_HOME="$(getent passwd "$LAB_USER" | cut -d: -f6)"
LAB_GROUP="$(id -gn "$LAB_USER")"
[[ -d "$LAB_HOME" ]] || die "Lab user's home directory missing."
. /etc/os-release
[[ "$ID" == ubuntu && "$VERSION_ID" == 24.04 ]] || die "Ubuntu 24.04 required."
[[ "$(nproc)" -ge 2 ]] || die "At least 2 CPUs required."
[[ "$(awk '/MemTotal:/ {print $2}' /proc/meminfo)" -ge 4194304 ]] || die "At least 4 GiB RAM recommended as a minimum for this combined lab."
[[ "$(df -Pk / | awk 'NR==2 {print $4}')" -ge 15728640 ]] || die "At least 15 GiB free on root required; consider configuring the data disk first."
[[ -z "$(swapon --noheadings --show=NAME)" ]] || die "Active swap detected. Review and disable it before kubeadm installation."
[[ ! -e /etc/kubernetes/admin.conf && ! -e /etc/kubernetes/kubelet.conf && ! -e /etc/kubernetes/manifests/kube-apiserver.yaml ]] || die "Existing or partial Kubernetes cluster found. Do not reset; inspect first."
[[ ! -e "$LAB_HOME/.kube/config" ]] || die "Existing user kubeconfig found. Preserve it and inspect first."
if command -v docker >/dev/null && systemctl is-active --quiet docker; then
    [[ -z "$(docker ps -aq)" ]] || die "Existing Docker containers found. Review before proceeding."
fi
if systemctl is-active --quiet jenkins; then
    die "Existing running Jenkins service found; review before changing its configuration."
fi
if [[ -e /etc/sudoers.d/jenkins ]]; then
    die "Existing Jenkins sudoers drop-in found; review privileges first."
fi
if grep -Eq '^[[:space:]]*jenkins[[:space:]]+.*NOPASSWD' /etc/sudoers; then
    die "Existing Jenkins passwordless sudo rule found; review with visudo first."
fi
log "Preflight passed (Ubuntu $VERSION_ID; user $LAB_USER)"
lsblk -o NAME,SIZE,FSTYPE,MOUNTPOINTS
df -h /
[[ "$MODE" == --install ]] || exit 0

export DEBIAN_FRONTEND=noninteractive
KUBE_MINOR=v1.36
CALICO_VERSION=v3.33.1
CRI_SOCKET=unix:///run/containerd/containerd.sock
POD_CIDR=192.168.0.0/16
BACKUP_DIR="$(mktemp -d /var/backups/devsecops-bootstrap.XXXXXX)"
WORK_DIR="$(mktemp -d)"
trap 'rm -rf -- "$WORK_DIR"' EXIT
backup() { if [[ -f "$1" ]]; then cp -a -- "$1" "$BACKUP_DIR/$(basename "$1")"; fi; }

log "Repair known legacy apt source files"
# Preserve copies of the old course's source definitions before replacing.
for path in /etc/apt/sources.list.d/kubernetes.list /etc/apt/sources.list.d/jenkins.list; do
    if [[ -f "$path" ]]; then backup "$path"; rm -- "$path"; fi
done
# No untrusted repositories are automatically repaired outside these two paths.
apt-get update
apt-get install -y ca-certificates curl gnupg vim git build-essential jq jc dmidecode python3-pip python3-venv docker.io containerd fontconfig openjdk-21-jdk maven
if command -v dmidecode >/dev/null; then dmidecode -s system-uuid; fi

log "Prepare Kubernetes kernel networking"
backup /etc/modules-load.d/devsecops-k8s.conf
backup /etc/sysctl.d/99-devsecops-k8s.conf
cat > /etc/modules-load.d/devsecops-k8s.conf <<'MODULES'
overlay
br_netfilter
MODULES
modprobe overlay
modprobe br_netfilter
cat > /etc/sysctl.d/99-devsecops-k8s.conf <<'SYSCTL'
net.bridge.bridge-nf-call-iptables = 1
net.bridge.bridge-nf-call-ip6tables = 1
net.ipv4.ip_forward = 1
SYSCTL
sysctl --system

log "Configure containerd CRI with systemd cgroups"
install -d -m 0755 /etc/containerd
backup /etc/containerd/config.toml
containerd config default > "$WORK_DIR/containerd.toml"
sed -i -E 's/(SystemdCgroup[[:space:]]*=[[:space:]]*)false/\1true/' "$WORK_DIR/containerd.toml"
grep -Eq 'SystemdCgroup[[:space:]]*=[[:space:]]*true' "$WORK_DIR/containerd.toml" || die "Unable to set systemd cgroup driver."
# The generated default includes CRI. Refuse an unexpected disabled CRI entry.
if grep -E '^[[:space:]]*disabled_plugins[[:space:]]*=' "$WORK_DIR/containerd.toml" | grep -q 'cri'; then die "CRI disabled in generated config"; fi
install -m 0644 "$WORK_DIR/containerd.toml" /etc/containerd/config.toml
systemctl enable --now containerd
systemctl restart containerd
systemctl is-active --quiet containerd
systemctl enable --now docker
systemctl is-active --quiet docker
docker info >/dev/null

log "Install matching Kubernetes packages"
install -d -m 0755 /etc/apt/keyrings
curl -fsSL --retry 3 "https://pkgs.k8s.io/core:/stable:/${KUBE_MINOR}/deb/Release.key" -o "$WORK_DIR/kube.key"
gpg --batch --yes --dearmor -o "$WORK_DIR/kubernetes.gpg" "$WORK_DIR/kube.key"
install -m 0644 "$WORK_DIR/kubernetes.gpg" /etc/apt/keyrings/kubernetes-apt-keyring.gpg
printf 'deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://pkgs.k8s.io/core:/stable:/%s/deb/ /\n' "$KUBE_MINOR" > /etc/apt/sources.list.d/kubernetes.list
apt-get update
KUBE_PKG="$(apt-cache policy kubeadm | awk '/Candidate:/ && !found {print $2; found=1}')"
[[ "$KUBE_PKG" == 1.36.* ]] || die "No Kubernetes 1.36 candidate found: $KUBE_PKG"
apt-get install -y "kubeadm=$KUBE_PKG" "kubelet=$KUBE_PKG" "kubectl=$KUBE_PKG"
apt-mark hold kubeadm kubelet kubectl
KUBE_VERSION="v${KUBE_PKG%%-*}"
systemctl enable kubelet

log "Initialize a new single-node Kubernetes cluster"
kubeadm init --kubernetes-version="$KUBE_VERSION" --cri-socket="$CRI_SOCKET" --pod-network-cidr="$POD_CIDR" --skip-token-print
export KUBECONFIG=/etc/kubernetes/admin.conf
# Use the existing lab user's kubeconfig, not root's home or a shared file.
install -d -m 0700 -o "$LAB_USER" -g "$LAB_GROUP" "$LAB_HOME/.kube"
install -m 0600 -o "$LAB_USER" -g "$LAB_GROUP" /etc/kubernetes/admin.conf "$LAB_HOME/.kube/config"

log "Install pinned Calico networking (supports NetworkPolicy)"
CALICO_BASE="https://raw.githubusercontent.com/projectcalico/calico/${CALICO_VERSION}/manifests"
curl -fsSL --retry 3 "$CALICO_BASE/v3_projectcalico_org.yaml" -o "$WORK_DIR/calico-crds.yaml"
curl -fsSL --retry 3 "$CALICO_BASE/tigera-operator.yaml" -o "$WORK_DIR/tigera-operator.yaml"
kubectl create -f "$WORK_DIR/calico-crds.yaml"
kubectl create -f "$WORK_DIR/tigera-operator.yaml"
kubectl wait --for=condition=Established crd/installations.operator.tigera.io --timeout=180s
cat > "$WORK_DIR/calico-installation.yaml" <<'CALICO'
apiVersion: operator.tigera.io/v1
kind: Installation
metadata:
  name: default
spec:
  calicoNetwork:
    ipPools:
      - cidr: 192.168.0.0/16
        encapsulation: VXLAN
        natOutgoing: Enabled
        nodeSelector: all()
CALICO
kubectl create -f "$WORK_DIR/calico-installation.yaml"
NODE="$(kubectl get nodes -o jsonpath='{.items[0].metadata.name}')"
[[ -n "$NODE" ]] || die "No node found."
# Allow workloads on the one control-plane node; retain readiness-related taints.
kubectl taint node "$NODE" node-role.kubernetes.io/control-plane:NoSchedule-
kubectl wait --for=condition=Ready "node/$NODE" --timeout=900s
kubectl -n kube-system rollout status deployment/coredns --timeout=300s
kubectl get nodes -o wide
kubectl get pods -A

log "Install Jenkins LTS and Java/Maven build tools"
java -version
mvn -version
curl -fsSL --retry 3 https://pkg.jenkins.io/debian-stable/jenkins.io-2026.key -o "$WORK_DIR/jenkins.asc"
# Verify published Jenkins signing-key fingerprint.
gpg --batch --show-keys --with-colons "$WORK_DIR/jenkins.asc" | awk -F: '$1=="fpr" {print $10}' | grep -Fx '5E386EADB55F01504CAE8BCF7198F4B714ABFC68' || die "Unexpected Jenkins signing key."
install -m 0644 "$WORK_DIR/jenkins.asc" /etc/apt/keyrings/jenkins-keyring.asc
printf '%s\n' 'deb [signed-by=/etc/apt/keyrings/jenkins-keyring.asc] https://pkg.jenkins.io/debian-stable binary/' > /etc/apt/sources.list.d/jenkins.list
# Jenkins stays on localhost; access via SSH forwarding. Do not overwrite existing settings.
install -d -m 0755 /etc/systemd/system/jenkins.service.d
JENKINS_OVERRIDE=/etc/systemd/system/jenkins.service.d/10-devsecops-local.conf
backup "$JENKINS_OVERRIDE"
cat > "$JENKINS_OVERRIDE" <<'JENKINS'
[Service]
Environment="JENKINS_OPTS=--httpListenAddress=127.0.0.1"
JENKINS
systemctl daemon-reload
apt-get update
apt-get install -y jenkins
systemctl daemon-reload
systemctl enable --now jenkins
systemctl restart jenkins
systemctl is-active --quiet jenkins
# No sudoers modification, Docker-root group membership, or cluster-admin
# credentials for Jenkins. Configure explicit, separate CI permissions later.

log "Verification"
docker --version
containerd --version
kubectl version --client
kubeadm version
systemctl is-active containerd docker kubelet jenkins
kubectl get nodes
kubectl get pods -A
printf '\nInstall completed. Backups: %s\n' "$BACKUP_DIR"
printf 'Access Jenkins using an SSH tunnel to 127.0.0.1:8080.\n'
printf 'Run kubectl as %s (admin kubeconfig is sensitive).\n' "$LAB_USER"
