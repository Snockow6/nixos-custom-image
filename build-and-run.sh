#!/usr/bin/env bash
set -euo pipefail

VM_NAME="${1:-nixos-custom-test}"
RAM="${2:-4096}"
CPUS="${3:-4}"
DISK_SIZE="${4:-20}"

CLEANUP=()
cleanup() {
  for path in "${CLEANUP[@]}"; do
    rm -f "$path"
  done
}
trap cleanup EXIT

nix build .#iso

ISO=$(echo result/iso/*.iso)
if [[ ! -f "$ISO" ]]; then
  echo "ISO not found at result/iso/" >&2
  exit 1
fi

DISK_PATH=$(mktemp /tmp/nixos-test-vm-XXXXXX.qcow2)
CLEANUP+=("$DISK_PATH")

qemu-img create -f qcow2 "$DISK_PATH" "${DISK_SIZE}G" >/dev/null

virt-install \
  --name "$VM_NAME" \
  --ram "$RAM" \
  --vcpus "$CPUS" \
  --disk path="$DISK_PATH",format=qcow2 \
  --cdrom "$ISO" \
  --network default \
  --graphics spice \
  --os-variant generic \
  --boot uefi \
  --transient

echo "VM '$VM_NAME' finished and cleaned up."
