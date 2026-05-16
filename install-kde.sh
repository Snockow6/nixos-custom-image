#!/usr/bin/env bash
set -euo pipefail

LOG_FILE="/tmp/nixos-install-kde.log"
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

detect_nvidia() {
  if command -v lspci &>/dev/null && lspci | grep -qi nvidia; then
    HAS_NVIDIA=true
    info "NVIDIA GPU detected — will install proprietary driver"
  else
    HAS_NVIDIA=false
    info "No NVIDIA GPU detected"
  fi
}

generate_nixos_config() {
  info "Generating hardware config ..."
  nixos-generate-config --root /mnt --no-filesystems

  info "Writing flake.nix ..."
  cat > /mnt/etc/nixos/flake.nix <<FLAKE
{
  description = "NixOS KDE Plasma configuration";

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

  local root_disk="/dev/disk/by-uuid/$BTRFS_UUID"

  filesystems_cfg=$(cat <<FILESYSTEMS
  boot.supportedFilesystems = [ "btrfs" ];
  boot.initrd.supportedFilesystems = [ "btrfs" ];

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

  local nvidia_cfg=""
  if [[ "$HAS_NVIDIA" == "true" ]]; then
    nvidia_cfg=$(cat <<NVIDIA
  services.xserver.videoDrivers = [ "nvidia" ];

  hardware.opengl = {
    enable = true;
    driSupport = true;
    driSupport32Bit = true;
  };

  hardware.nvidia = {
    modesetting.enable = true;
    powerManagement.enable = false;
    powerManagement.finegrained = false;
    open = false;
    nvidiaSettings = true;
  };
NVIDIA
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

  services.xserver.enable = true;
  services.xserver.displayManager.sddm.enable = true;
  services.desktopManager.plasma6.enable = true;

  $nvidia_cfg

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
    firefox
    btrfs-progs
    kdePackages.konsole
    kdePackages.dolphin
    kdePackages.kate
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
}

cleanup() {
  warn "Installation failed or was interrupted. Cleaning up ..."
  unmount_cleanup
}
trap cleanup ERR

main() {
  echo ""
  echo "=============================="
  echo "  NixOS + KDE Plasma Installer"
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
  create_btrfs
  detect_timezone
  detect_nvidia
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
  info "NixOS + KDE Plasma has been installed to $DISK!"
  info "Hostname: $HOSTNAME"
  info "User: $USERNAME (password you provided)"
  warn "Password is stored in plaintext in /etc/nixos/flake/configuration.nix — change it after first login with passwd"
  if [[ "$HAS_NVIDIA" == "true" ]]; then
    info "NVIDIA proprietary driver installed"
  fi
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
  warn "Installation complete!"
  echo "  - Disk: $DISK"
  echo "  - Hostname: $HOSTNAME"
  echo "  - User: $USERNAME"
  if [[ "$HAS_NVIDIA" == "true" ]]; then
    info "  - NVIDIA proprietary driver installed"
  fi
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

  echo ""
  info "Disk removed. Reboot your system to boot."
}

main "$@"

# Script version: 1.0.0
