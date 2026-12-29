#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCRIPTS_ROOT="${SCRIPT_DIR}/.."
MODULES_DIR="${SCRIPTS_ROOT}/modules"
SHARED_DIR="${SCRIPTS_ROOT}/shared"

source "${SHARED_DIR}/sudo-if-needed.sh"
source "${SHARED_DIR}/load-env-file.sh"
source "${MODULES_DIR}/image-deploy.sh"

main() {
  echo "=== [1] Loading environment ==="
  load_env_file

  echo "=== [7] Image deployment ==="
  deploy_images

  echo "=== Control-plane image deployment complete ==="
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
