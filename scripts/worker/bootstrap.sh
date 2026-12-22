#!/usr/bin/env bash
set -euo pipefail

# ============================================================================
# Worker Bootstrap Wrapper
# ============================================================================
# This wrapper orchestrates the entire worker node setup using the new
# module-based architecture:
#
#   1. Load shared environment + helpers
#   2. Run node preflight
#   3. Install + configure containerd
#   4. Install + configure kubeadm/kubelet/kubectl
#   5. Validate cluster access
#   6. Join worker to cluster
#   7. Enable kubelet on boot
#
# This replaces ALL old worker scripts under functions/.
# ============================================================================

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODULES_DIR="${SCRIPT_DIR}/../modules"
SHARED_DIR="${SCRIPT_DIR}/../shared"

# Shared helpers
source "${SHARED_DIR}/sudo-if-needed.sh"
source "${SHARED_DIR}/load-env-file.sh"

# Modules
source "${MODULES_DIR}/node-preflight.sh"
source "${MODULES_DIR}/containerd.sh"
source "${MODULES_DIR}/kube-tools.sh"
source "${MODULES_DIR}/cluster-access.sh"
source "${MODULES_DIR}/join.sh"

# ----------------------------------------------------------------------------
# Clamp primary NIC MTU to 1400 to prevent PMTUD blackholes across VM NAT bridge
# ----------------------------------------------------------------------------
ensure_worker_mtu() {
  local default_iface
  default_iface="$(ip -4 route show default | awk '{print $5; exit}')"
  if [[ -n "${default_iface}" ]]; then
    local cur_mtu
    cur_mtu="$(cat "/sys/class/net/${default_iface}/mtu" 2>/dev/null || echo 1500)"
    if [[ "${cur_mtu}" -gt 1400 ]]; then
      echo "=== Clamping ${default_iface} MTU (${cur_mtu} -> 1400) for VM bridge ==="
      sudo_if_needed ip link set dev "${default_iface}" mtu 1400
    fi
    sudo_if_needed mkdir -p /etc/systemd/resolved.conf.d
    printf "[Resolve]\nDNS=1.1.1.1 8.8.8.8\nFallbackDNS=9.9.9.9\n" | sudo_if_needed tee /etc/systemd/resolved.conf.d/99-homelab.conf >/dev/null
    sudo_if_needed systemctl restart systemd-resolved || true
  fi
}

# ----------------------------------------------------------------------------
# Clamp primary NIC MTU to 1400 to prevent PMTUD blackholes across VM NAT bridge
# ----------------------------------------------------------------------------
ensure_worker_mtu() {
  local default_iface
  default_iface="$(ip -4 route show default | awk '{print $5; exit}')"
  if [[ -n "${default_iface}" ]]; then
    local cur_mtu
    cur_mtu="$(cat "/sys/class/net/${default_iface}/mtu" 2>/dev/null || echo 1500)"
    if [[ "${cur_mtu}" -gt 1400 ]]; then
      echo "=== Clamping ${default_iface} MTU (${cur_mtu} -> 1400) for VM bridge ==="
      sudo_if_needed ip link set dev "${default_iface}" mtu 1400
    fi
  fi
}

# ----------------------------------------------------------------------------
# Worker orchestration
# ----------------------------------------------------------------------------
bootstrap_worker() {
  echo "=== [1] Loading environment ==="
  load_env_file

  echo "=== [2] Node preflight ==="
  ensure_worker_mtu
  prepare_node

  echo "=== [3] Containerd setup ==="
  setup_containerd

  echo "=== [4] Kubernetes tools setup ==="
  setup_kube_tools

  echo "=== [5] Validating cluster access ==="
  ensure_cluster_access

  echo "=== [6] Joining worker to cluster ==="
  join_worker

  echo "=== [7] Enabling kubelet on boot ==="
  sudo_if_needed systemctl enable --now kubelet

  echo "=== Worker bootstrap complete ==="
}

# ----------------------------------------------------------------------------
# Main entrypoint
# ----------------------------------------------------------------------------
main() {
  # Hard guard: if worker is already joined, ensure runtime services are enabled/active and skip bootstrap
  if [[ -f /etc/kubernetes/kubelet.conf ]]; then
    echo "Worker already joined. Ensuring containerd and kubelet are enabled and running..."
    load_env_file
    ensure_worker_mtu
    upgrade_kube_tools worker
    sudo_if_needed systemctl enable --now containerd kubelet
    return 0
  fi

  bootstrap_worker
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
