#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MODULES_ROOT="${SCRIPT_DIR}/.."
SHARED_DIR="${MODULES_ROOT}/shared"

source "${SHARED_DIR}/sudo-if-needed.sh"
source "${SHARED_DIR}/load-env-file.sh"

install_containerd() {
  sudo_if_needed rm -f /etc/apt/sources.list.d/docker.list
  sudo_if_needed apt-get update -y
  sudo_if_needed apt-get install -y ca-certificates curl gnupg

  local distro_id version_codename docker_host
  distro_id="$(. /etc/os-release && [[ "${ID}" == "linuxmint" ]] && echo "ubuntu" || echo "${ID}")"
  version_codename="$(. /etc/os-release && echo "${UBUNTU_CODENAME:-${VERSION_CODENAME}}")"
  docker_host="download.docker.com"

  sudo_if_needed install -m 0755 -d /etc/apt/keyrings
  curl -fsSL "https://${docker_host}/linux/${distro_id}/gpg" \
    | sudo gpg --batch --yes --dearmor -o /etc/apt/keyrings/docker.gpg
  sudo_if_needed chmod a+r /etc/apt/keyrings/docker.gpg

  echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://${docker_host}/linux/${distro_id} ${version_codename} stable" \
    | sudo tee /etc/apt/sources.list.d/docker.list >/dev/null

  sudo_if_needed apt-get update -y
  sudo_if_needed apt-get remove -y containerd docker.io docker-doc docker-compose podman-docker runc >/dev/null 2>&1 || true

  sudo_if_needed env DEBIAN_FRONTEND=noninteractive apt-get install -y \
    -o Dpkg::Options::="--force-confdef" \
    -o Dpkg::Options::="--force-confold" \
    containerd.io \
    docker-ce \
    docker-ce-cli \
    docker-buildx-plugin
}

configure_containerd() {
  sudo_if_needed mkdir -p /etc/containerd
  sudo_if_needed containerd config default | sudo tee /etc/containerd/config.toml >/dev/null
  sudo_if_needed sed -i 's/SystemdCgroup = false/SystemdCgroup = true/' /etc/containerd/config.toml

  sudo_if_needed systemctl restart containerd
  sudo_if_needed systemctl enable containerd
  sudo_if_needed systemctl reset-failed docker.service docker.socket >/dev/null 2>&1 || true
  sudo_if_needed systemctl enable docker
  sudo_if_needed systemctl restart docker
}

upgrade_containerd() {
  if dpkg -s containerd.io >/dev/null 2>&1; then
    sudo_if_needed apt-get update -qq
    local installed candidate
    installed="$(dpkg-query -W -f='${Version}' containerd.io 2>/dev/null || true)"
    candidate="$(apt-cache policy containerd.io | awk '/Candidate:/ {print $2}')"
    if [[ -n "${installed}" && "${installed}" == "${candidate}" ]]; then
      echo "   containerd.io already at latest version (${installed})."
      return 0
    fi
  fi

  echo "⬆️  Upgrading to upstream containerd.io & docker-ce..."
  install_containerd
  configure_containerd
  echo "✅ containerd.io & docker-ce upgraded."
}

setup_containerd() {
  install_containerd
  configure_containerd
}

main() {
  load_env_file
  setup_containerd
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
