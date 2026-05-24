#!/usr/bin/env bash
set -euo pipefail

LOG_FILE="/tmp/nixos-clone-disk.log"
exec > >(tee -a "$LOG_FILE") 2>&1
echo "[LOG] Logging to $LOG_FILE"

RED='\033[0;31m'
GREEN='\033[0;32m'
CYAN='\033[0;36m'
YELLOW='\033[1;33m'
NC='\033[0m'

info()  { echo -e "${GREEN}[INFO]${NC} $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $*"; }
error() { echo -e "${RED}[ERROR]${NC} $*"; }
prompt(){ echo -e "${CYAN}[INPUT]${NC} $*"; }

list_disks() {
  mapfile -t disk_names < <(lsblk -dn -o NAME -e 7,11,1,2)
  local i=0
  for name in "${disk_names[@]}"; do
    local model size
    model=$(lsblk -dn -o MODEL "/dev/$name" 2>/dev/null || echo "unknown")
    size=$(lsblk -dn -o SIZE "/dev/$name" 2>/dev/null || echo "?")
    echo "  [$i] /dev/$name  ($model, $size)"
    i=$((i + 1))
  done
  echo ""
}

pick_disk() {
  local prompt_msg="$1" result_var="$2"

  list_disks

  if [[ ${#disk_names[@]} -eq 0 ]]; then
    error "No disks found!"
    exit 1
  fi

  while true; do
    prompt "$prompt_msg"
    read -r idx </dev/tty || true
    idx="${idx// /}"
    if [[ -n "$idx" ]] && [[ "$idx" =~ ^[0-9]+$ ]] && [[ $idx -lt ${#disk_names[@]} ]]; then
      break
    fi
    error "Invalid selection. Try again."
  done

  printf -v "$result_var" "/dev/${disk_names[$idx]}"
}

get_size_bytes() {
  local dev="$1"
  lsblk -dn -o SIZE -b "$dev" 2>/dev/null || echo 0
}

format_size() {
  local bytes="$1"
  numfmt --to=iec "$bytes" 2>/dev/null || echo "${bytes}B"
}

confirm_destructive() {
  echo ""
  warn "=========================================="
  warn "  DESTRUCTIVE OPERATION"
  warn "=========================================="
  warn "  Source: $SRC_DISK ($(format_size "$SRC_SIZE"))"
  warn "  Target: $TGT_DISK ($(format_size "$TGT_SIZE"))"
  warn "=========================================="
  warn "  ALL DATA on $TGT_DISK will be DESTROYED!"
  echo ""
  warn "  Ensure the target disk ($TGT_DISK)"
  warn "  is at least as large as the source ($SRC_DISK)."
  echo ""
  prompt "Type YES (in uppercase) to continue:"
  read -r confirm </dev/tty || true
  if [[ "$confirm" != "YES" ]]; then
    info "Aborted."
    exit 1
  fi
}

clone_disk() {
  local src="$1" tgt="$2"

  info "Unmounting any mounted partitions on $tgt ..."
  umount -R "${tgt}"?* 2>/dev/null || true

  local src_bytes tgt_bytes
  src_bytes=$(get_size_bytes "$src")
  tgt_bytes=$(get_size_bytes "$tgt")

  info "Source: $src ($(format_size "$src_bytes"))"
  info "Target: $tgt ($(format_size "$tgt_bytes"))"

  if [[ $tgt_bytes -lt $src_bytes ]]; then
    warn "Target disk is smaller than source!"
    warn "  Source: $(format_size "$src_bytes")"
    warn "  Target: $(format_size "$tgt_bytes")"
    echo ""
    prompt "Type OVERRIDE to continue anyway:"
    read -r override </dev/tty || true
    if [[ "$override" != "OVERRIDE" ]]; then
      info "Aborted."
      exit 1
    fi
    info "Cloning with truncation risk ..."
  fi

  info "Cloning $src -> $tgt ..."

  local bs="4M"
  if command -v pv &>/dev/null; then
    dd if="$src" bs="$bs" conv=fsync status=none | pv -s "$src_bytes" | dd of="$tgt" bs="$bs" conv=fsync status=none
  else
    info "Using direct dd (install pv for progress bars)"
    dd if="$src" of="$tgt" bs="$bs" conv=fsync status=progress
  fi

  info "Syncing ..."
  sync

  info "Clone complete!"
}

cleanup() {
  warn "Operation failed or was interrupted."
}
trap cleanup ERR

main() {
  echo ""
  echo "=============================="
  echo "  NixOS Disk Clone Tool"
  echo "=============================="
  echo ""

  if [[ $EUID -ne 0 ]]; then
    error "This script must be run as root."
    exit 1
  fi

  echo "Select the SOURCE disk (the one to clone FROM):"
  echo ""
  pick_disk "Enter source disk number:" SRC_DISK
  info "Source: $SRC_DISK"

  echo ""
  echo "Select the TARGET disk (will be COMPLETELY OVERWRITTEN):"
  echo ""
  pick_disk "Enter target disk number:" TGT_DISK
  info "Target: $TGT_DISK"

  if [[ "$SRC_DISK" == "$TGT_DISK" ]]; then
    error "Source and target are the same disk!"
    exit 1
  fi

  SRC_SIZE=$(get_size_bytes "$SRC_DISK")
  TGT_SIZE=$(get_size_bytes "$TGT_DISK")

  confirm_destructive

  clone_disk "$SRC_DISK" "$TGT_DISK"

  echo ""
  info "Disk cloned successfully!"
  info "  Source: $SRC_DISK ($(format_size "$SRC_SIZE"))"
  info "  Target: $TGT_DISK ($(format_size "$TGT_SIZE"))"
  echo ""
  info "Partition table and all data have been copied."
  info "If the target is larger than the source, you may want"
  info "to resize partitions with tools like gparted or parted."
  echo ""
  prompt "Press ENTER to return to menu ..."
  read -r </dev/tty || true
}

main "$@"

# Script version: 1.0.0
