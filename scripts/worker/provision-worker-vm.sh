#!/usr/bin/env bash
set -euo pipefail

# ============================================================================
# Worker VM Provisioner (Mint Side)
# ============================================================================
# This script runs on Linux Mint and performs:
#   1. Download Ubuntu ARM ISO (if missing/corrupt)
#   2. Extract ISO, inject autoinstall config, patch GRUB, rebuild ISO
#   3. Copy modified ISO to Mac mini
#   4. Copy macOS-side VM creation script to Mac mini
#   5. SSH into Mac mini to launch VM using Apple Virtualization
#   6. Wait for worker VM to come online
#   7. Refresh worker host keys in known_hosts
#
# Apple Virtualization.framework is EFI/UEFI only — ARM64 ISO required.
# ============================================================================

# === CONFIG ===
ISO_ORIG="ubuntu-24.04.4-live-server-arm64.iso"
ISO_CUSTOM="ubuntu-autoinstall.iso"
# Minimum expected ISO size: 1 GB
ISO_MIN_BYTES=1073741824

MAC_VM_SCRIPT="scripts/worker/provision-worker-vm-macos.sh"
MAC_VM_SCRIPT_REMOTE="/Users/${MAC_USER}/provision-worker-vm-macos.sh"

WORKER_IP="${WORKER_IP}"

# === 0. Skip if worker VM is already healthy ===
if ssh -o BatchMode=yes -o ConnectTimeout=5 -o StrictHostKeyChecking=no \
    "${VM_USER}@${WORKER_IP}" 'echo ok' 2>/dev/null; then
  echo "Worker VM is already reachable at ${WORKER_IP} — skipping provisioning."
  exit 0
fi

echo "Worker VM not reachable at ${WORKER_IP} — provisioning now."

# === 1. Ensure SSH key auth to Mac mini ===
if [ ! -f ~/.ssh/id_ed25519 ]; then
  echo "Generating SSH key..."
  ssh-keygen -t ed25519 -N "" -f ~/.ssh/id_ed25519
fi

if ! ssh -o BatchMode=yes -o ConnectTimeout=5 "${MAC_USER}@${MAC_HOST}" true 2>/dev/null; then
  echo "Installing SSH key on Mac mini (password required once)..."
  ssh-copy-id -i ~/.ssh/id_ed25519.pub "${MAC_USER}@${MAC_HOST}"
fi

# === 2. Ensure required tools are installed ===
for pkg in xorriso curl openssl libarchive-tools; do
  if ! dpkg -s "$pkg" &>/dev/null; then
    echo "Installing missing dependency: $pkg"
    sudo apt-get install -y "$pkg"
  fi
done

# === 3. Download Ubuntu ARM ISO ===
ISO_SIZE=0
if [ -f "$ISO_ORIG" ]; then
  ISO_SIZE=$(stat -c%s "$ISO_ORIG")
fi

if [ "$ISO_SIZE" -lt "$ISO_MIN_BYTES" ]; then
  echo "ISO missing or too small (${ISO_SIZE} bytes) — downloading Ubuntu 24.04.4 ARM ISO..."
  rm -f "$ISO_ORIG"
  curl -L --fail -o "$ISO_ORIG" \
    https://cdimage.ubuntu.com/releases/24.04/release/ubuntu-24.04.4-live-server-arm64.iso
  ISO_SIZE=$(stat -c%s "$ISO_ORIG")
  if [ "$ISO_SIZE" -lt "$ISO_MIN_BYTES" ]; then
    echo "ERROR: ISO download failed or incomplete (${ISO_SIZE} bytes)."
    rm -f "$ISO_ORIG"
    exit 1
  fi
fi

echo "Ubuntu ISO ready: $ISO_ORIG ($(( ISO_SIZE / 1024 / 1024 )) MB)"

# === 4. Generate hashed password ===
HASHED_PASS=$(openssl passwd -6 "$VM_PASS")

# === 4b. Read local SSH public key so autoinstall bakes in key trust ===
# Without this, every fresh install (or reinstall after a crash) only has
# password auth, and the non-interactive `tar | ssh ...` build steps in
# image-deploy.sh hang forever since there's no tty for a password prompt.
SSH_PUBKEY=$(cat ~/.ssh/id_ed25519.pub)

# === 5. Prepare autoinstall files in a temp directory ===
# We inject files directly into the original ISO rather than extracting and
# rebuilding from scratch — this preserves the El Torito EFI boot catalog
# and hybrid GPT structure that Apple Virtualization.framework requires.
TMPWORK=$(mktemp -d)
trap 'rm -rf "$TMPWORK"' EXIT

bsdtar -xf "$ISO_ORIG" -C "$TMPWORK/" boot/grub/grub.cfg
GRUB_CFG="$TMPWORK/boot/grub/grub.cfg"
chmod u+w "$GRUB_CFG"

echo "Patching GRUB config..."

# Force autoinstall + console=hvc0
sed -i 's/set timeout=[0-9]*/set timeout=0/' "$GRUB_CFG"
sed -i 's|^\(\s*linux\s.*\)---|  \1autoinstall efi=novariables console=hvc0 ---|' "$GRUB_CFG"
sed -i '/autoinstall/! s|^\(\s*linux\s.*\)$|\1 autoinstall efi=novariables console=hvc0|' "$GRUB_CFG"

echo "=== Patched grub.cfg ==="
cat "$GRUB_CFG"
echo "=== End grub.cfg ==="

# === 7. Create CIDATA seed ISO ===
# cloud-init automatically scans all attached disks for a filesystem labeled
# "CIDATA" and reads user-data / meta-data from it — no kernel cmdline args
# required. Ubuntu 24.04+ starts autoinstall automatically when cloud-init
# user-data contains an `autoinstall:` section.
mkdir -p "$TMPWORK/cidata"

cat > "$TMPWORK/cidata/user-data" <<EOF
#cloud-config
autoinstall:
  version: 1
  network:
    version: 2
    ethernets:
      enp0s1:
        dhcp4: false
        addresses:
          - $WORKER_IP/24
        routes:
          - to: default
            via: $WORKER_GATEWAY
        nameservers:
          addresses: [$WORKER_GATEWAY, 1.1.1.1]

  identity:
    hostname: awr-ffmpeg
    username: $VM_USER
    password: "$HASHED_PASS"

  ssh:
    install-server: true
    authorized-keys:
      - "$SSH_PUBKEY"

  storage:
    layout:
      name: direct

  packages:
    - curl
    - vim
    - ethtool

  late-commands:
    - curtin in-target --target=/target -- sed -i 's/^GRUB_CMDLINE_LINUX_DEFAULT=.*/GRUB_CMDLINE_LINUX_DEFAULT="efi=novariables console=hvc0"/' /etc/default/grub
    - curtin in-target --target=/target -- update-grub
    - |
      cat <<'RULE' > /target/etc/udev/rules.d/10-disable-virtio-offload.rules
      ACTION=="add", SUBSYSTEM=="net", KERNEL=="enp0s1", RUN+="/usr/sbin/ethtool -K enp0s1 tx off rx off tso off gso off gro off"
      RULE
    - |
      cat <<'UNIT' > /target/etc/systemd/system/disable-virtio-offload.service
      [Unit]
      Description=Disable virtio_net offloads to prevent macOS VZNAT kernel panic
      After=sys-subsystem-net-devices-enp0s1.device
      Wants=network-pre.target
      Before=network-pre.target

      [Service]
      Type=oneshot
      RemainAfterExit=yes
      ExecStart=/usr/sbin/ethtool -K enp0s1 tx off rx off tso off gso off gro off

      [Install]
      WantedBy=network-pre.target
      UNIT
    - curtin in-target --target=/target -- systemctl enable disable-virtio-offload.service
    - mkdir -p /target/var/www/html/awroberts/awroberts-media
    - "echo 'LABEL=hls /var/www/html/awroberts/awroberts-media ext4 defaults,nofail 0 2' >> /target/etc/fstab"
    - |
      cat <<'UNIT' > /target/etc/systemd/system/seed-awroberts-media.service
      [Unit]
      Description=Seed /dev/shm/awroberts-media from persistent HLS disk
      RequiresMountsFor=/var/www/html/awroberts/awroberts-media
      After=local-fs.target
      Before=kubelet.service

      [Service]
      Type=oneshot
      ExecStart=/bin/sh -c 'mkdir -p /dev/shm/awroberts-media && cp -a /var/www/html/awroberts/awroberts-media/. /dev/shm/awroberts-media/ && chown -R awr:awr /dev/shm/awroberts-media'

      [Install]
      WantedBy=multi-user.target
      UNIT
    - curtin in-target --target=/target -- systemctl enable seed-awroberts-media.service
    - curtin in-target --target=/target -- bash -c 'groupadd -f docker && usermod -aG docker $VM_USER'
    - mkdir -p /target/home/$VM_USER/.ssh
    - "echo '$SSH_PUBKEY' > /target/home/$VM_USER/.ssh/authorized_keys"
    - chmod 700 /target/home/$VM_USER/.ssh
    - chmod 600 /target/home/$VM_USER/.ssh/authorized_keys
    - curtin in-target --target=/target -- chown -R $VM_USER:$VM_USER /home/$VM_USER/.ssh
    - "echo '$VM_USER ALL=(ALL) NOPASSWD:ALL' > /target/etc/sudoers.d/$VM_USER"
    - chmod 440 /target/etc/sudoers.d/$VM_USER
    - shutdown -h now
EOF

cat > "$TMPWORK/cidata/meta-data" <<EOF
instance-id: awr-ffmpeg-$(date +%s)
local-hostname: awr-ffmpeg
EOF

CIDATA_ISO="$TMPWORK/cidata.iso"

echo "Creating CIDATA seed ISO..."
xorriso -as mkisofs \
  -V "CIDATA" \
  -J -r \
  -o "$CIDATA_ISO" \
  "$TMPWORK/cidata/"

# === 8. Inject patched grub.cfg into Ubuntu ISO (preserving EFI boot) ===
# Only the grub.cfg is modified — user-data/meta-data come from CIDATA ISO.
rm -f "$ISO_CUSTOM"
echo "Creating boot ISO (patching grub.cfg into original)..."
xorriso \
  -indev "$ISO_ORIG" \
  -outdev "$ISO_CUSTOM" \
  -boot_image any replay \
  -map "$TMPWORK/boot/grub/grub.cfg" /boot/grub/grub.cfg \
  -commit_eject none

echo "Boot ISO created: $ISO_CUSTOM"

# === 8. Copy ISOs to Mac mini ===
echo "Copying boot ISO to Mac mini..."
scp "$ISO_CUSTOM" "${MAC_USER}@${MAC_HOST}:/Users/${MAC_USER}/worker-autoinstall.iso"

echo "Copying CIDATA seed ISO to Mac mini..."
scp "$CIDATA_ISO" "${MAC_USER}@${MAC_HOST}:/Users/${MAC_USER}/worker-cidata.iso"

# === 9. Copy macOS VM creation script ===
echo "Copying macOS VM creation script..."
scp "$MAC_VM_SCRIPT" "${MAC_USER}@${MAC_HOST}:${MAC_VM_SCRIPT_REMOTE}"
ssh "${MAC_USER}@${MAC_HOST}" "chmod +x ${MAC_VM_SCRIPT_REMOTE}"

echo "Copying Swift VM runner..."
ssh "${MAC_USER}@${MAC_HOST}" "mkdir -p /Users/${MAC_USER}/scripts/worker"
scp "./scripts/worker/run-vm.swift" "${MAC_USER}@${MAC_HOST}:/Users/${MAC_USER}/scripts/worker/run-vm.swift"

# === 10. Trigger VM creation ===
echo "Triggering VM creation on Mac mini..."
ssh "${MAC_USER}@${MAC_HOST}" "${MAC_VM_SCRIPT_REMOTE} ${WORKER_MAC}"

# === 11. Wait for worker VM ===
echo "Waiting for worker VM to become reachable..."

until ssh -o BatchMode=yes -o ConnectTimeout=2 -o StrictHostKeyChecking=no "${VM_USER}@${WORKER_IP}" 'echo ok' 2>/dev/null; do
  sleep 5
done

echo "=== Worker VM is online ==="

# === 12. Refresh worker host keys ===
# A fresh install generates new host keys; drop the stale entries and trust
# the new ones so later ssh calls (image build, sync, bootstrap) don't fail
# strict host key checking. Worker bootstrap itself runs from
# deploy-kubernetes.sh over ssh.
echo "Refreshing known_hosts for ${WORKER_HOST} / ${WORKER_IP}..."
for h in "${WORKER_HOST}" "${WORKER_IP}"; do
  ssh-keygen -R "$h" >/dev/null 2>&1 || true
done
ssh-keyscan -H "${WORKER_HOST}" "${WORKER_IP}" >> ~/.ssh/known_hosts 2>/dev/null

echo "=== Worker VM provision complete ==="
