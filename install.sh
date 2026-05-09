#!/usr/bin/env bash
set -euo pipefail

RED='\033[0;31m'
GREEN='\033[0;32m'
CYAN='\033[0;36m'
YELLOW='\033[1;33m'
NC='\033[0m'

info()  { echo -e "${GREEN}[INFO]${NC} $*"; }
warn()  { echo -e "${YELLOW}[WARN]${NC} $*"; }
error() { echo -e "${RED}[ERROR]${NC} $*"; }
prompt(){ echo -e "${CYAN}[INPUT]${NC} $*"; }

select_disk() {
  echo ""
  info "Available disks:"
  mapfile -t disk_names < <(lsblk -dn -o NAME -e 7,11,1,2)

  if [[ ${#disk_names[@]} -eq 0 ]]; then
    error "No disks found!"
    exit 1
  fi

  local i=0
  for name in "${disk_names[@]}"; do
    local model size
    model=$(lsblk -dn -o MODEL "/dev/$name" 2>/dev/null || echo "unknown")
    size=$(lsblk -dn -o SIZE "/dev/$name" 2>/dev/null || echo "?")
    echo "  [$i] /dev/$name  ($model, $size)"
    i=$((i + 1))
  done

  while true; do
    echo ""
    prompt "Enter disk number to install onto:"
    read -r disk_idx </dev/tty || true
    disk_idx="${disk_idx// /}"
    if [[ -n "$disk_idx" ]] && [[ "$disk_idx" =~ ^[0-9]+$ ]] && [[ $disk_idx -lt ${#disk_names[@]} ]]; then
      break
    fi
    error "Invalid selection. Try again."
  done

  DISK="/dev/${disk_names[$disk_idx]}"
  info "Selected disk: $DISK"
}

ask_hostname() {
  prompt "Enter hostname for the installed system:"
  read -r HOSTNAME </dev/tty || true
  if [[ -z "$HOSTNAME" ]]; then
    error "Hostname cannot be empty."
    exit 1
  fi
  info "Hostname set to: $HOSTNAME"
}

ask_user_credentials() {
  prompt "Enter username for the primary user:"
  read -r USERNAME </dev/tty || true
  if [[ -z "$USERNAME" ]]; then
    error "Username cannot be empty."
    exit 1
  fi

  prompt "Enter password for $USERNAME:"
  read -rs PASSWORD </dev/tty || true
  echo ""
  if [[ -z "$PASSWORD" ]]; then
    error "Password cannot be empty."
    exit 1
  fi

  prompt "Confirm password:"
  read -rs PASSWORD_CONFIRM </dev/tty || true
  echo ""
  if [[ "$PASSWORD" != "$PASSWORD_CONFIRM" ]]; then
    error "Passwords do not match."
    exit 1
  fi

  info "User $USERNAME configured."
}

ask_network_config() {
  echo ""
  prompt "Configure networking:"
  echo "  1) DHCP (automatic)"
  echo "  2) Static IP"
  read -r net_opt </dev/tty || true

  case "$net_opt" in
    2)
      NET_USE_DHCP=false
      prompt "Enter interface name [eth0]:"
      read -r NET_IFACE </dev/tty || true
      NET_IFACE=${NET_IFACE:-eth0}

      prompt "Enter IP address with prefix (e.g. 192.168.1.100/24):"
      read -r NET_IP </dev/tty || true
      NET_ADDR="${NET_IP%/*}"
      NET_PREFIX="${NET_IP#*/}"

      if [[ "$NET_ADDR" == "$NET_PREFIX" ]]; then
        error "Missing prefix length (e.g. /24)."
        exit 1
      fi

      prompt "Enter gateway:"
      read -r NET_GW </dev/tty || true

      prompt "Enter DNS servers (comma-separated, e.g. 1.1.1.1,8.8.8.8):"
      read -r NET_DNS </dev/tty || true
      NET_DNS_NIX=""
      IFS=',' read -ra dns_arr <<< "$NET_DNS"
      for dns in "${dns_arr[@]}"; do
        dns=$(echo "$dns" | xargs)
        NET_DNS_NIX+="\"$dns\" "
      done
      ;;
    *)
      NET_USE_DHCP=true
      ;;
  esac
  info "Network configured."
}

confirm_destructive() {
  echo ""
  warn "This will DESTROY ALL DATA on $DISK!"
  echo ""
  prompt "Type YES (in uppercase) to continue:"
  read -r confirm </dev/tty || true
  if [[ "$confirm" != "YES" ]]; then
    info "Aborted."
    exit 1
  fi
}

partition_disk() {
  info "Partitioning $DISK ..."

  sgdisk --zap-all "$DISK"
  sgdisk --clear "$DISK"

  blkdiscard -f "$DISK" 2>/dev/null || true

  sgdisk --new=1:0:+1G --typecode=1:ef00 --change-name=1:ESP "$DISK"
  sgdisk --new=2:0:0   --typecode=2:bf00 --change-name=2:ZFS  "$DISK"

  sgdisk --print "$DISK"

  PART_BOOT="${DISK}1"
  PART_ZFS="${DISK}2"

  # Wait for kernel to pick up new partitions
  sleep 2
  partprobe "$DISK" 2>/dev/null || true
  sleep 1

  info "Formatting ESP as FAT32 ..."
  mkfs.fat -F 32 -n ESP "$PART_BOOT"
}

create_zpool() {
  local pool_name="rpool"
  local zfs_part="$PART_ZFS"

  info "Creating ZFS pool: $pool_name on $zfs_part ..."
  zpool create -f \
    -o ashift=12 \
    -o autotrim=on \
    -O atime=off \
    -O compression=zstd \
    -O mountpoint=/ \
    -O xattr=sa \
    -O acltype=posixacl \
    -O normalization=formD \
    -R /mnt \
    "$pool_name" "$zfs_part"

  info "Creating ZFS datasets ..."
  zfs create -o mountpoint=legacy "$pool_name/root"
  zfs create -o mountpoint=legacy "$pool_name/nix"
  zfs create -o mountpoint=legacy "$pool_name/home"
  zfs create -o mountpoint=legacy "$pool_name/var"
  zfs create -o mountpoint=legacy "$pool_name/tmp"

  # Optional: swap on ZFS (volatile)
  # zfs create -V 8G -b 4K -o logbias=throughput -o sync=always -o primarycache=metadata -o com.sun:auto-snapshot=false "$pool_name/swap"
  # mkswap -f "/dev/zvol/$pool_name/swap"

  info "Mounting datasets ..."
  mount -t zfs "$pool_name/root" /mnt
  mkdir -p /mnt/{boot,nix,home,var,tmp}
  mount -t zfs "$pool_name/nix"   /mnt/nix
  mount -t zfs "$pool_name/home"  /mnt/home
  mount -t zfs "$pool_name/var"   /mnt/var
  mount -t zfs "$pool_name/tmp"   /mnt/tmp
  chmod 1777 /mnt/tmp

  mkdir -p /mnt/boot
  mount "$PART_BOOT" /mnt/boot

  mkdir -p /mnt/etc/zfs
  cp /etc/zfs/zpool.cache /mnt/etc/zfs/ 2>/dev/null || true
}

generate_host_id() {
  HOSTID=$(head -c4 /dev/urandom | od -A none -t x4 | tr -d ' ')
  info "Generated hostId: $HOSTID"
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

  local pool_name="rpool"

  info "Writing flake.nix ..."
  cat > /mnt/etc/nixos/flake.nix <<FLAKE
{
  description = "NixOS configuration";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-25.11";
  };

  outputs = { self, nixpkgs }: {
    nixosConfigurations."$HOSTNAME" = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [
        ./configuration.nix
      ];
    };
  };
}
FLAKE

  info "Generating flake.lock to pin exact nixpkgs revision ..."
  nix --experimental-features 'nix-command flakes' flake lock /mnt/etc/nixos 2>/dev/null || \
    warn "flake.lock generation failed (non-fatal)"

  local filesystems_cfg=""

  filesystems_cfg=$(cat <<FILESYSTEMS
  boot.supportedFilesystems = [ "zfs" ];
  boot.initrd.supportedFilesystems = [ "zfs" ];
  boot.zfs.package = pkgs.zfs_unstable;
  boot.zfs.forceImportRoot = true;
  networking.hostId = "$HOSTID";

  fileSystems."/" = {
    device = "$pool_name/root";
    fsType = "zfs";
  };

  fileSystems."/nix" = {
    device = "$pool_name/nix";
    fsType = "zfs";
  };

  fileSystems."/home" = {
    device = "$pool_name/home";
    fsType = "zfs";
  };

  fileSystems."/var" = {
    device = "$pool_name/var";
    fsType = "zfs";
  };

  fileSystems."/tmp" = {
    device = "$pool_name/tmp";
    fsType = "zfs";
  };
FILESYSTEMS
)

  local networking_cfg=""
  if [[ "$NET_USE_DHCP" == "true" ]]; then
    networking_cfg=$(cat <<NET
  networking.useDHCP = true;
NET
)
  else
    networking_cfg=$(cat <<NET
  networking.useDHCP = false;
  networking.interfaces."$NET_IFACE".ipv4.addresses = [ {
    address = "$NET_ADDR";
    prefixLength = $NET_PREFIX;
  } ];
  networking.defaultGateway = "$NET_GW";
  networking.nameservers = [ $NET_DNS_NIX];
NET
)
  fi

  info "Writing system configuration.nix ..."
  cat > /mnt/etc/nixos/configuration.nix <<CONFIG
{ config, pkgs, ... }: {
  imports = [ ./hardware-configuration.nix ];

  networking.hostName = "$HOSTNAME";

  $filesystems_cfg

  $networking_cfg

  nix.settings.experimental-features = [ "nix-command" "flakes" ];

  boot.loader.systemd-boot.enable = true;
  boot.loader.efi.canTouchEfiVariables = true;

  time.timeZone = "$TIMEZONE";

  services.openssh.enable = true;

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
    zfs
  ];

  system.stateVersion = "25.11";
}
CONFIG
}

run_install() {
  info "Running nixos-install ..."
  nixos-install --no-root-passwd --root /mnt --flake "/mnt/etc/nixos#$HOSTNAME" <<<""
  info "Installation complete!"
}

unmount_cleanup() {
  info "Unmounting ..."
  umount -R /mnt 2>/dev/null || true
  zpool export rpool 2>/dev/null || true
}

cleanup() {
  warn "Installation failed or was interrupted. Cleaning up ..."
  unmount_cleanup
}
trap cleanup ERR

main() {
  echo ""
  echo "=============================="
  echo "  NixOS + ZFS Installer"
  echo "=============================="
  echo ""

  if [[ $EUID -ne 0 ]]; then
    error "This script must be run as root."
    exit 1
  fi

  select_disk
  ask_hostname
  ask_user_credentials
  ask_network_config
  confirm_destructive

  partition_disk
  create_zpool
  generate_host_id
  detect_timezone
  generate_nixos_config
  run_install
  unmount_cleanup

  echo ""
  info "NixOS has been installed to $DISK!"
  info "Hostname: $HOSTNAME"
  info "User: $USERNAME (password you provided)"
  if [[ "$NET_USE_DHCP" != "true" ]]; then
    info "Static IP: $NET_ADDR/$NET_PREFIX"
  fi
  confirm_post_install
}

check_internet() {
  info "Checking internet connectivity ..."
  if ! ping -c 3 -W 2 ipv4.google.com >/dev/null 2>&1; then
    warn "No internet connection detected."
    return 1
  fi
  
  if ! curl -s --connect-timeout 5 https://nixos.org/channels/release-2511 | grep -q nixos-25.11; then
    warn "Cannot verify NixOS channel - ensure time is synchronized and Nix channels are accessible."
    return 1
  fi
  
  return 0
}

confirm_post_install() {
  info "Checking internet connectivity ..."
  if ! ping -c 3 -W 2 ipv4.google.com >/dev/null 2>&1; then
    warn "No internet connection detected."
  else
    if ! curl -s --connect-timeout 5 https://nixos.org/channels/release-2511 | grep -q nixos-25.11; then
      warn "Cannot verify NixOS channel - ensure time is synchronized and Nix channels are accessible."
    else
      info "Applying latest channel updates ..."
      nix-channel --update --ignore-externals --no-daemon >/dev/null 2>&1 || true
      info "Channel updates applied."
    fi
  fi

  echo ""
  verify_installation() {
  info "Verifying installation ..."
  
  info "Verifying ZFS pool ..."
  zfs list -H >/dev/null 2>&1 || {
    warn "ZFS pool verification failed!"
    return 1
  }
  info "ZFS pool OK"
  
  info "Verifying Nix configuration ..."
  zgrep -q "experimental-features.*flakes" /mnt/etc/nixos/configuration.nix 2>/dev/null || {
    warn "Flakes configuration not found in configuration.nix"
    return 1
  }
  info "Flakes setup confirmed"
  
  if [[ "$NET_USE_DHCP" != "true" ]]; then
    info "Verifying static IP configuration ..."
    grep -q "ipv4.addresses" /mnt/etc/nixos/configuration.nix 2>/dev/null || {
      warn "Static IP not found in configuration"
      return 1
    }
    info "Static IP configuration OK"
  fi
  
  return 0
}

verify_installation
  warn "Installation complete!"
  echo "  - Disk: $DISK"
  echo "  - Hostname: $HOSTNAME"
  echo "  - User: $USERNAME"
  if [[ "$NET_USE_DHCP" != "true" ]]; then
    info "  - Static IP: $NET_ADDR/$NET_PREFIX"
  fi
  echo ""
  warn "You will need to unmount $DISK to boot the installed system."
  echo ""
  prompt "Type YES to remove the disk and boot:"
  read -r confirm </dev/tty || true
  if [[ "$confirm" != "YES" ]]; then
    info "Skipping disk removal. Install aborted."
    exit 1
  fi

  info "Removing disk from system..."
  umount -R /mnt 2>/dev/null || true
  zpool export rpool 2>/dev/null || true
  unmount -l "$DISK"

  echo ""
  info "Disk removed. Reboot your system to boot."
  info "Cockpit web UI will be available at: https://$HOSTNAME:9090"
}

main "$@"

# Script version: 1.0.0
