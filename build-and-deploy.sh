#!/usr/bin/env bash
set -u
VM_NAME="${1:-nixos-custom-image}"
SUDO_PASS=$(cat ~/.password 2>/dev/null || true)

sudo() {
  if [ -n "$SUDO_PASS" ]; then
    printf '%s\n' "$SUDO_PASS" | command sudo -Sp '' "$@"
  else
    command sudo "$@"
  fi
}

nix build .#iso

ISO=$(echo result/iso/*.iso)
sudo cp "$ISO" /var/lib/libvirt/ISO/
echo "ISO deployed to /var/lib/libvirt/ISO/${ISO##*/}"

if sudo virsh dominfo "$VM_NAME" >/dev/null 2>&1; then
  sudo virsh destroy "$VM_NAME" 2>/dev/null || true
  sudo virt-xml "$VM_NAME" --remove-device --disk device=cdrom >/dev/null 2>&1 || true
  sudo virt-xml "$VM_NAME" --add-device --disk path="/var/lib/libvirt/ISO/${ISO##*/}",device=cdrom >/dev/null 2>&1 || true
  sudo virt-xml "$VM_NAME" --edit device=cdrom --disk boot.order=1 >/dev/null 2>&1 || true
  sudo virt-xml "$VM_NAME" --edit device=disk --disk boot.order=2 >/dev/null 2>&1 || true
else
  DISK_PATH=$(mktemp /tmp/nixos-vm-XXXXXX.qcow2)
  trap 'sudo rm -f "$DISK_PATH"' EXIT
  qemu-img create -f qcow2 "$DISK_PATH" 20G >/dev/null
  sudo virt-install \
    --name "$VM_NAME" \
    --ram 4096 \
    --vcpus 4 \
    --disk path="$DISK_PATH",format=qcow2 \
    --cdrom "/var/lib/libvirt/ISO/${ISO##*/}" \
    --network default \
    --graphics spice \
    --os-variant generic \
    --boot uefi,cdrom,hd \
    --noautoconsole
  sleep 5
fi

sudo virsh start "$VM_NAME" 2>/dev/null || {
  # Retry once
  sleep 3
  sudo virsh start "$VM_NAME" 2>/dev/null || true
}

echo "Waiting for VM to get an IP address..."
for i in $(seq 1 30); do
  IP=$(sudo virsh domifaddr "$VM_NAME" --source lease 2>/dev/null | awk 'NR>2 && $4 {print $4}' | cut -d/ -f1) || true
  if [ -n "$IP" ]; then
    echo "VM '$VM_NAME' is reachable at: $IP"
    exit 0
  fi
  sleep 2
done

echo "Warning: Could not determine VM IP address."
exit 1
