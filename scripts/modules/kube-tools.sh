#!/usr/bin/env bash
set -euo pipefail

# ============================================================================
# Kubernetes Tools Module
# ============================================================================
# Installs and configures Kubernetes components:
#   - kubeadm
#   - kubelet
#   - kubectl
#
# Also:
#   - configures kubelet to use systemd cgroups
#   - validates kubelet runtime
#   - configures kubeconfig for control-plane nodes
#
# Replaces:
#   - ensure-k8s-and-containerd-installed.sh
#   - verify-kubelet-cgroup.sh
#   - configure-kubeconfig.sh
# ============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODULES_ROOT="${SCRIPT_DIR}/.."
SHARED_DIR="${MODULES_ROOT}/shared"

source "${SHARED_DIR}/sudo-if-needed.sh"

# ----------------------------------------------------------------------------
# Install Kubernetes packages
# ----------------------------------------------------------------------------
install_kube_tools() {
  echo "=== Installing Kubernetes tools ==="

  # Single apt update
  sudo_if_needed apt-get update -y

  # Install all required base packages in one go
  sudo_if_needed apt-get install -y \
    apt-transport-https \
    ca-certificates \
    curl \
    gnupg

  # Ensure keyring directory exists
  sudo_if_needed mkdir -p /etc/apt/keyrings

  local k8s_host="pkgs.k8s.io"
  local k8s_repo_path="/core:/stable:/v1.36/deb"

  # Import Kubernetes repo key (non-interactive, SSH-safe)
  curl -fsSL "https://${k8s_host}${k8s_repo_path}/Release.key" \
    | sudo gpg --batch --yes --dearmor \
    | sudo tee /etc/apt/keyrings/kubernetes-apt-keyring.gpg >/dev/null

  # Add Kubernetes apt repository
  echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://${k8s_host}${k8s_repo_path}/ /" \
    | sudo tee /etc/apt/sources.list.d/kubernetes.list

  # Update once more only because we added a new repo
  sudo_if_needed apt-get update -y

  # Install Kubernetes tools
  sudo_if_needed apt-get install -y \
    kubelet \
    kubeadm \
    kubectl

  # IMPORTANT: do NOT enable/start kubelet yet; kubeadm init comes first
  echo "Delaying kubelet enable/start until after kubeadm init"
  sudo_if_needed systemctl disable kubelet || true
  sudo_if_needed systemctl stop kubelet || true
}

# ----------------------------------------------------------------------------
# Install Flux CLI (idempotent)
# ----------------------------------------------------------------------------
install_flux_cli() {
  local flux_ver="${FLUX_VERSION:-2.10.2}"
  if command -v flux >/dev/null 2>&1 && [[ "$(flux --version 2>/dev/null)" == *"${flux_ver}"* ]]; then
    echo "   Flux CLI already at v${flux_ver}."
    return 0
  fi

  echo "=== Installing Flux CLI v${flux_ver} ==="
  local gh_host="github.com"
  local arch
  case "$(uname -m)" in
    x86_64) arch="amd64" ;;
    aarch64|arm64) arch="arm64" ;;
    *) echo "ERROR: Unsupported architecture $(uname -m)" >&2; exit 1 ;;
  esac

  curl -fsSL "https://${gh_host}/fluxcd/flux2/releases/download/v${flux_ver}/flux_${flux_ver}_linux_${arch}.tar.gz" \
    | sudo_if_needed tar -xz -C /usr/local/bin flux
  sudo_if_needed chmod +x /usr/local/bin/flux
  echo "✅ Flux CLI v${flux_ver} installed."
}

# ----------------------------------------------------------------------------
# Configure kubelet (systemd cgroups)
# ----------------------------------------------------------------------------
configure_kubelet() {
  echo "=== Configuring kubelet (systemd cgroups) ==="

  # NOTE: Do NOT write /etc/systemd/system/kubelet.service.d/10-kubeadm.conf here.
  # That path shadows the package-provided drop-in (which sets KUBELET_KUBECONFIG_ARGS,
  # KUBELET_CONFIG_ARGS, and the ExecStart= override that actually wires them in).
  # Overwriting it leaves kubelet running with zero flags on its next restart, which
  # also has no effect on an already-running kubelet until it happens to restart.
  # cgroup driver is already set via config.yaml's cgroupDriver: systemd and is also
  # auto-detected from the CRI runtime, so no override is needed here.
  :
}

# ----------------------------------------------------------------------------
# Validate kubelet runtime
# ----------------------------------------------------------------------------
validate_kubelet_runtime() {
  echo "=== Validating kubelet runtime ==="

  if ! sudo_if_needed systemctl is-active --quiet kubelet; then
    echo "ERROR: kubelet is not running."
    exit 1
  fi

  echo "kubelet is active."
}

# ----------------------------------------------------------------------------
# Configure kubeconfig (control-plane only)
# ----------------------------------------------------------------------------
configure_kubeconfig() {
  echo "=== Configuring kubeconfig (control-plane only) ==="

  if [[ -f /etc/kubernetes/admin.conf ]]; then
    mkdir -p "$HOME/.kube"
    sudo_if_needed cp /etc/kubernetes/admin.conf "$HOME/.kube/config"
    sudo_if_needed chown "$(id -u):$(id -g)" "$HOME/.kube/config"
  fi
}

# ----------------------------------------------------------------------------
# Wrapper: install + configure (no runtime validation yet)
# ----------------------------------------------------------------------------
setup_kube_tools() {
  install_kube_tools
  install_flux_cli
  configure_kubelet
  # NOTE: validate_kubelet_runtime and configure_kubeconfig
  # should be called AFTER kubeadm init in cluster-bootstrap.sh
}

# ----------------------------------------------------------------------------
# Upgrade Kubernetes patch version (idempotent, v1.36.x)
# Usage: upgrade_kube_tools control-plane | worker
# ----------------------------------------------------------------------------
upgrade_kube_tools() {
  local role="${1:-worker}"
  if [[ "${role}" == "control-plane" ]]; then
    install_flux_cli
  fi
  echo "=== Checking for Kubernetes patch updates (${role}) ==="

  # Remove any stale manual binaries in /usr/local/bin that shadow /usr/bin/kube*
  sudo_if_needed rm -f /usr/local/bin/kubeadm /usr/local/bin/kubelet /usr/local/bin/kubectl

  # Remove any stale /etc/systemd/system/kubelet* overrides pointing to /usr/local/bin/kubelet
  if grep -rnq "/usr/local/bin/kubelet" /etc/systemd/system/kubelet* 2>/dev/null; then
    sudo_if_needed rm -rf /etc/systemd/system/kubelet.service /etc/systemd/system/kubelet.service.d
    sudo_if_needed systemctl daemon-reload
  fi

  hash -r

  sudo_if_needed apt-get update -qq

  local current_ver candidate_pkg candidate_ver
  current_ver="$(/usr/bin/kubeadm version -o short 2>/dev/null | sed 's/^v//' || true)"
  candidate_pkg="$(apt-cache madison kubeadm | awk '{print $3}' | grep '^1\.36\.' | head -n 1 || true)"
  candidate_ver="${candidate_pkg%%-*}"

  if [[ -z "${candidate_pkg}" || -z "${current_ver}" ]]; then
    echo "   Unable to determine kubeadm version; skipping upgrade check."
    return 0
  fi

  local cluster_ver=""
  if [[ "${role}" == "control-plane" ]]; then
    cluster_ver="$(sudo_if_needed kubectl --kubeconfig=/etc/kubernetes/admin.conf version -o json 2>/dev/null \
      | sed -n 's/.*"gitVersion": *"v\([^"]*\)".*/\1/p' | tail -n 1 || true)"
  fi

  if [[ "${current_ver}" == "${candidate_ver}" && ( "${role}" != "control-plane" || "${cluster_ver}" == "${candidate_ver}" ) ]]; then
    echo "   Kubernetes already at latest 1.36 patch (v${current_ver})."
    return 0
  fi

  echo "⬆️  Upgrading Kubernetes (${role}) from v${current_ver} (cluster: v${cluster_ver:-n/a}) to v${candidate_ver} (${candidate_pkg})..."
  sudo_if_needed apt-mark unhold kubeadm kubelet kubectl >/dev/null 2>&1 || true
  sudo_if_needed env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --allow-change-held-packages "kubeadm=${candidate_pkg}"

  if [[ "${role}" == "control-plane" ]]; then
    sudo_if_needed /usr/bin/kubeadm upgrade apply "v${candidate_ver}" -y
  else
    sudo_if_needed /usr/bin/kubeadm upgrade node
  fi

  sudo_if_needed env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --allow-change-held-packages \
    "kubelet=${candidate_pkg}" \
    "kubectl=${candidate_pkg}"
  sudo_if_needed apt-mark hold kubeadm kubelet kubectl >/dev/null 2>&1 || true

  sudo_if_needed systemctl daemon-reload
  sudo_if_needed systemctl restart kubelet
  echo "✅ Kubernetes (${role}) upgraded to v${candidate_ver}."
}

# ----------------------------------------------------------------------------
# Main entrypoint
# ----------------------------------------------------------------------------
main() {
  setup_kube_tools
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
