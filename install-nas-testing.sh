#!/usr/bin/env bash
set -euo pipefail

LOG_FILE="/tmp/nixos-install-nas-testing.log"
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

select_disk() {
  info "Available disks:"
  mapfile -t disk_names < <(lsblk -dn -o NAME -e 7,11,1,2)

  if [[ ${#disk_names[@]} -eq 0 ]]; then
    error "No disks found!"
    exit 1
  fi

  DISK="/dev/${disk_names[0]}"
  info "Auto-selected disk: $DISK"
}

partition_disk() {
  info "Partitioning $DISK ..."

  umount -R "${DISK}"?* 2>/dev/null || true
  wipefs -a "$DISK" >/dev/null 2>&1 || true

  sgdisk --zap-all "$DISK" >/dev/null 2>&1 || true
  sgdisk --clear "$DISK" >/dev/null 2>&1 || true

  blkdiscard -f "$DISK" 2>/dev/null || true

  sgdisk --new=1:0:+1G --typecode=1:ef00 --change-name=1:ESP "$DISK" >/dev/null 2>&1 || true
  sgdisk --new=2:0:0   --typecode=2:8300 --change-name=2:NIXOS_ROOT  "$DISK" >/dev/null 2>&1 || true

  sgdisk --print "$DISK"

  PART_BOOT="${DISK}1"
  PART_ROOT="${DISK}2"

  sleep 2
  partprobe "$DISK" 2>/dev/null || true
  sleep 1

  info "Formatting ESP as FAT32 ..."
  mkfs.fat -F 32 -n ESP "$PART_BOOT"
}

create_btrfs() {
  local btrfs_part="$PART_ROOT"

  info "Formatting $btrfs_part as Btrfs ..."
  mkfs.btrfs -f -L NIXOS_ROOT "$btrfs_part"

  BTRFS_UUID=$(blkid -s UUID -o value "$btrfs_part")
  info "Filesystem UUID: $BTRFS_UUID"

  info "Creating Btrfs subvolumes ..."
  mount "$btrfs_part" /mnt
  btrfs subvolume create /mnt/@
  btrfs subvolume create /mnt/@nix
  btrfs subvolume create /mnt/@home
  btrfs subvolume create /mnt/@var
  btrfs subvolume create /mnt/@tmp
  umount /mnt

  info "Mounting subvolumes ..."
  local btrfs_opts="compress=zstd,noatime"
  mount -o "subvol=@,$btrfs_opts" "$btrfs_part" /mnt
  mkdir -p /mnt/{boot,nix,home,var,tmp}
  mount -o "subvol=@nix,$btrfs_opts"  "$btrfs_part" /mnt/nix
  mount -o "subvol=@home,$btrfs_opts" "$btrfs_part" /mnt/home
  mount -o "subvol=@var,$btrfs_opts"  "$btrfs_part" /mnt/var
  mount -o "subvol=@tmp,$btrfs_opts"  "$btrfs_part" /mnt/tmp
  chmod 1777 /mnt/tmp

  mkdir -p /mnt/boot
  mount "$PART_BOOT" /mnt/boot
}

detect_timezone() {
  if command -v timedatectl &>/dev/null; then
    TIMEZONE=$(timedatectl show -p Timezone --value 2>/dev/null || true)
  fi
  if [[ -z "$TIMEZONE" ]] && [[ -L /etc/localtime ]]; then
    TIMEZONE=$(readlink -f /etc/localtime 2>/dev/null | sed 's|^/usr/share/zoneinfo/||' || true)
  fi
  TIMEZONE="${TIMEZONE:-UTC}"
  info "Detected timezone: $TIMEZONE"
}

generate_nixos_config() {
  info "Generating hardware config ..."
  nixos-generate-config --root /mnt --no-filesystems

  HOSTNAME="nixnas"
  HOST_ID=$(openssl rand -hex 4 2>/dev/null || echo "deadbeef")
  USERNAME="nixos"
  PASSWORD="nixos"
  NET_USE_DHCP=true

  info "Writing flake.nix ..."
  cat > /mnt/etc/nixos/flake.nix <<FLAKE
{
  description = "NixOS NAS configuration";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.11";
    cockpit-nas.url = "github:Snockow6/nixos-flake-cockpit-nas";
  };

  outputs = { self, nixpkgs, cockpit-nas }: {
    nixosConfigurations."$HOSTNAME" = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        cockpit-nas.nixosModules.cockpit-nas
        ./configuration.nix
      ];
    };
  };
}
FLAKE

  info "Generating flake.lock to pin exact nixpkgs revision ..."
  nix --experimental-features 'nix-command flakes' flake lock /mnt/etc/nixos 2>/dev/null || \
    warn "flake.lock generation failed (non-fatal)"

  local root_disk="/dev/disk/by-uuid/$BTRFS_UUID"

  info "Writing configuration.nix ..."
  cat > /mnt/etc/nixos/configuration.nix <<CONFIG
{ config, pkgs, lib, ... }: {
  imports = [ ./hardware-configuration.nix ];

  networking.hostName = "$HOSTNAME";
  networking.hostId = "$HOST_ID";
  networking.useDHCP = true;
  nix.settings.experimental-features = [ "nix-command" "flakes" ];

  boot.supportedFilesystems = [ "btrfs" "zfs" ];
  boot.initrd.supportedFilesystems = [ "btrfs" "zfs" ];
  boot.zfs.forceImportAll = false;

  fileSystems."/" = {
    device = "$root_disk";
    fsType = "btrfs";
    options = [ "subvol=@" "compress=zstd" "noatime" ];
  };

  fileSystems."/nix" = {
    device = "$root_disk";
    fsType = "btrfs";
    options = [ "subvol=@nix" "compress=zstd" "noatime" ];
  };

  fileSystems."/home" = {
    device = "$root_disk";
    fsType = "btrfs";
    options = [ "subvol=@home" "compress=zstd" "noatime" ];
  };

  fileSystems."/var" = {
    device = "$root_disk";
    fsType = "btrfs";
    options = [ "subvol=@var" "compress=zstd" "noatime" ];
  };

  fileSystems."/tmp" = {
    device = "$root_disk";
    fsType = "btrfs";
    options = [ "subvol=@tmp" "compress=zstd" "noatime" ];
  };

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  time.timeZone = "$TIMEZONE";

  services.openssh.enable = true;

  services.cockpit = {
    enableMachines = true;
    enableZfs = true;
    origins = [
      "https://$HOSTNAME:9090"
      "https://localhost:9090"
      "http://$HOSTNAME:9090"
    ];
  };
  users.users.root = {
    openssh.authorizedKeys.keys = [];
  };

  users.users."$USERNAME" = {
    isNormalUser = true;
    extraGroups = [ "wheel" ];
    initialPassword = "$PASSWORD";
  };

  environment.systemPackages = with pkgs; [
    vim
    git
    htop
    btrfs-progs
  ];

  system.stateVersion = "25.11";
}
CONFIG
}

run_install() {
  info "Running nixos-install (flake-based) ..."
  nixos-install --no-root-passwd --root /mnt --flake "/mnt/etc/nixos#$HOSTNAME" <<<""
  info "Installation complete!"
}

unmount_cleanup() {
  info "Unmounting ..."
  umount -R /mnt 2>/dev/null || true
}

cleanup() {
  warn "Installation failed or was interrupted. Cleaning up ..."
  unmount_cleanup
}
trap cleanup ERR

main() {
  echo ""
  echo "=============================="
  echo "  NixOS NAS Testing Installer"
  echo "  (automated, first disk)"
  echo "=============================="
  echo ""

  if [[ $EUID -ne 0 ]]; then
    error "This script must be run as root."
    exit 1
  fi

  info "Auto-confirmed for testing."

  select_disk
  partition_disk
  create_btrfs
  detect_timezone
  generate_nixos_config
  run_install
  info "Creating /etc/nixos/flake/ and copying flake files ..."
  mkdir -p /mnt/etc/nixos/flake
  cp /mnt/etc/nixos/flake.nix /mnt/etc/nixos/flake/
  cp /mnt/etc/nixos/flake.lock /mnt/etc/nixos/flake/ 2>/dev/null || true
  cat > /mnt/etc/nixos/flake/deploy << DEPLOY
#!/usr/bin/env bash
set -euo pipefail
cd "\$(dirname "\$0")"
nixos-rebuild switch --flake .#$HOSTNAME
DEPLOY
  chmod +x /mnt/etc/nixos/flake/deploy
  unmount_cleanup

  echo ""
  info "NixOS NAS has been installed to $DISK!"
  info "Hostname: nixnas"
  info "User: nixos (password: nixos)"
  warn "Password is stored in plaintext in /etc/nixos/flake/configuration.nix — change it after first login with passwd"
  echo ""
  info "Installation complete! You may now reboot."
}

main "$@"

# Script version: 1.0.0
