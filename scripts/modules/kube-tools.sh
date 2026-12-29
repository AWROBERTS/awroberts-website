#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODULES_ROOT="${SCRIPT_DIR}/.."
SHARED_DIR="${MODULES_ROOT}/shared"

source "${SHARED_DIR}/sudo-if-needed.sh"
source "${SCRIPT_DIR}/containerd.sh"

TARGET_K8S_MINOR="1.38"

ensure_k8s_apt_repo() {
  local minor="${1:-${TARGET_K8S_MINOR}}"
  local k8s_host="pkgs.k8s.io"
  local k8s_repo_path="/core:/stable:/v${minor}/deb"

  sudo_if_needed mkdir -p /etc/apt/keyrings
  curl -fsSL "https://${k8s_host}${k8s_repo_path}/Release.key" \
    | sudo gpg --batch --yes --dearmor \
    | sudo tee /etc/apt/keyrings/kubernetes-apt-keyring.gpg >/dev/null

  echo "deb [signed-by=/etc/apt/keyrings/kubernetes-apt-keyring.gpg] https://${k8s_host}${k8s_repo_path}/ /" \
    | sudo tee /etc/apt/sources.list.d/kubernetes.list >/dev/null
}

install_kube_tools() {
  echo "=== Installing Kubernetes tools (v${TARGET_K8S_MINOR}) ==="
  sudo_if_needed apt-get update -y
  sudo_if_needed apt-get install -y apt-transport-https ca-certificates curl gnupg

  ensure_k8s_apt_repo "${TARGET_K8S_MINOR}"
  sudo_if_needed apt-get update -y
  sudo_if_needed apt-get install -y kubelet kubeadm kubectl

  sudo_if_needed systemctl disable kubelet || true
  sudo_if_needed systemctl stop kubelet || true
}

install_helm_cli() {
  local helm_ver="${HELM_VERSION:-4.3.3}"
  if command -v helm >/dev/null 2>&1 && [[ "$(helm version --short 2>/dev/null)" == *"v${helm_ver}"* ]]; then
    echo "   Helm CLI already at v${helm_ver}."
    return 0
  fi

  echo "=== Installing Helm CLI v${helm_ver} ==="
  local helm_host="get.helm.sh"
  local arch
  case "$(uname -m)" in
    x86_64) arch="amd64" ;;
    aarch64|arm64) arch="arm64" ;;
    *) echo "ERROR: Unsupported architecture $(uname -m)" >&2; exit 1 ;;
  esac

  local tmp_dir
  tmp_dir="$(mktemp -d)"
  curl -fsSL "https://${helm_host}/helm-v${helm_ver}-linux-${arch}.tar.gz" | tar -xz -C "${tmp_dir}"
  sudo_if_needed install -m 0755 "${tmp_dir}/linux-${arch}/helm" /usr/local/bin/helm
  rm -rf "${tmp_dir}"
  echo "✅ Helm CLI v${helm_ver} installed."
}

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

install_terraform_cli() {
  local tf_ver="${TERRAFORM_VERSION:-1.13.0}"
  if command -v terraform >/dev/null 2>&1 && [[ "$(terraform version 2>/dev/null | head -n 1)" == *"v${tf_ver}"* ]]; then
    echo "   Terraform CLI already at v${tf_ver}."
    return 0
  fi

  echo "=== Installing Terraform CLI v${tf_ver} ==="
  sudo_if_needed apt-get install -y -qq unzip
  local arch
  case "$(uname -m)" in
    x86_64) arch="amd64" ;;
    aarch64|arm64) arch="arm64" ;;
    *) echo "ERROR: Unsupported architecture $(uname -m)" >&2; exit 1 ;;
  esac

  local tmp_dir
  tmp_dir="$(mktemp -d)"
  curl -fsSL "https://releases.hashicorp.com/terraform/${tf_ver}/terraform_${tf_ver}_linux_${arch}.zip" -o "${tmp_dir}/terraform.zip"
  unzip -oq "${tmp_dir}/terraform.zip" -d "${tmp_dir}"
  sudo_if_needed install -m 0755 "${tmp_dir}/terraform" /usr/local/bin/terraform
  rm -rf "${tmp_dir}"
  echo "✅ Terraform CLI v${tf_ver} installed."
}

configure_kubelet() { :; }

validate_kubelet_runtime() {
  sudo_if_needed systemctl is-active --quiet kubelet || { echo "ERROR: kubelet is not running."; exit 1; }
}

configure_kubeconfig() {
  if [[ -f /etc/kubernetes/admin.conf ]]; then
    mkdir -p "$HOME/.kube"
    sudo_if_needed cp /etc/kubernetes/admin.conf "$HOME/.kube/config"
    sudo_if_needed chown "$(id -u):$(id -g)" "$HOME/.kube/config"
  fi
}

setup_kube_tools() {
  install_kube_tools
  install_helm_cli
  install_flux_cli
  install_terraform_cli
  configure_kubelet
}

upgrade_kube_tools() {
  upgrade_containerd
  local role="${1:-worker}"
  if [[ "${role}" == "control-plane" ]]; then
    install_helm_cli
    install_flux_cli
    install_terraform_cli
  fi

  sudo_if_needed rm -f /usr/local/bin/kubeadm /usr/local/bin/kubelet /usr/local/bin/kubectl
  if grep -rnq "/usr/local/bin/kubelet" /etc/systemd/system/kubelet* 2>/dev/null; then
    sudo_if_needed rm -rf /etc/systemd/system/kubelet.service /etc/systemd/system/kubelet.service.d
    sudo_if_needed systemctl daemon-reload
  fi
  hash -r

  local current_ver current_minor
  current_ver="$(/usr/bin/kubeadm version -o short 2>/dev/null | sed 's/^v//' || true)"
  [[ -z "${current_ver}" ]] && return 0
  current_minor="$(echo "${current_ver}" | cut -d. -f1,2)"

  local minors_to_apply=("${TARGET_K8S_MINOR}")
  [[ "${current_minor}" == "1.36" ]] && minors_to_apply=("1.37" "1.38")
  [[ "${current_minor}" == "1.37" ]] && minors_to_apply=("1.38")

  for minor in "${minors_to_apply[@]}"; do
    ensure_k8s_apt_repo "${minor}"
    sudo_if_needed apt-get update -qq

    local candidate_pkg candidate_ver cluster_ver=""
    current_ver="$(/usr/bin/kubeadm version -o short 2>/dev/null | sed 's/^v//')"
    candidate_pkg="$(apt-cache madison kubeadm | awk '{print $3}' | grep "^${minor//./\\.}\." | head -n 1 || true)"
    candidate_ver="${candidate_pkg%%-*}"
    [[ -z "${candidate_pkg}" ]] && continue

    if [[ "${role}" == "control-plane" ]]; then
      cluster_ver="$(sudo_if_needed kubectl --kubeconfig=/etc/kubernetes/admin.conf version -o json 2>/dev/null \
        | sed -n 's/.*"gitVersion": *"v\([^"]*\)".*/\1/p' | tail -n 1 || true)"
    fi

    if [[ "${current_ver}" == "${candidate_ver}" && ( "${role}" != "control-plane" || "${cluster_ver}" == "${candidate_ver}" ) ]]; then
      echo "   Kubernetes already at latest ${minor} patch (v${current_ver})."
      continue
    fi

    echo "⬆️  Upgrading Kubernetes (${role}) from v${current_ver} to v${candidate_ver}..."
    sudo_if_needed apt-mark unhold kubeadm kubelet kubectl >/dev/null 2>&1 || true
    sudo_if_needed env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --allow-change-held-packages "kubeadm=${candidate_pkg}"

    if [[ "${role}" == "control-plane" ]]; then
      sudo_if_needed /usr/bin/kubeadm upgrade apply "v${candidate_ver}" -y
    else
      sudo_if_needed /usr/bin/kubeadm upgrade node
    fi

    sudo_if_needed env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --allow-change-held-packages \
      "kubelet=${candidate_pkg}" "kubectl=${candidate_pkg}"
    sudo_if_needed apt-mark hold kubeadm kubelet kubectl >/dev/null 2>&1 || true

    sudo_if_needed systemctl daemon-reload
    sudo_if_needed systemctl restart kubelet
    echo "✅ Kubernetes (${role}) upgraded to v${candidate_ver}."
  done

  if [[ "${role}" == "control-plane" ]]; then
    local coredns_reg="registry.k8s.io/coredns/coredns"
    sudo_if_needed kubectl --kubeconfig=/etc/kubernetes/admin.conf -n kube-system \
      set image deployment/coredns "coredns=${coredns_reg}:v1.15.0" >/dev/null 2>&1 || true
  fi
}

main() { setup_kube_tools; }
if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
