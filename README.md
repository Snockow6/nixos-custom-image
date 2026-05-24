# nixos-custom-image

Custom NixOS live ISO with ZFS support and interactive installers.

## Build

```bash
nix build .#iso
```

The ISO is written to `result/iso/`. Write it to a USB drive:

```bash
cp result/iso/*.iso /dev/sdX
```

A netboot variant can also be built for PXE/HTTP boot:

```bash
nix build .#netboot
```

The `result/` directory contains `bzImage`, `initrd`, and `netboot.ipxe` — serve these from a TFTP/web server and chainload from iPXE.

## Usage

Boot the ISO — it auto-logs in as root and presents a menu:

1. **Install NixOS (basic, UEFI)** — runs `install.sh` with Btrfs + systemd-boot on the target disk
2. **Install NixOS NAS** — runs `install-nixnas.sh`, Btrfs layout + deploys the [cockpit-nas](https://github.com/Snockow6/nixos-flake-cockpit-nas) flake (Cockpit, Samba, Netdata, Podman)
3. **Install NixOS KDE** — runs `install-kde.sh`, Btrfs layout + KDE Plasma 6 desktop, auto-detects NVIDIA GPUs and installs the proprietary driver
4. **Install NixOS (legacy BIOS/MBR)** — runs `install-legacy.sh`, same Btrfs layout but uses MBR partitioning and GRUB for BIOS-only machines
5. **Reboot**
6. **Shutdown**

All installers prompt for:
- Target disk (lists available devices)
- Hostname
- Username and password

The NAS installer also makes Cockpit available at `https://<hostname>:9090`.

Automated (non-interactive) testing variants of the basic and NAS installers are available on the `testing` branch.

## Files

| File | Purpose |
|------|---------|
| `flake.nix` | Flake that builds the ISO and netboot image |
| `configuration.nix` | ISO config — Btrfs, autologin, installer menu |
| `install.sh` | Basic NixOS installer (Btrfs + systemd-boot) |
| `install-nixnas.sh` | NAS installer (adds cockpit-nas flake to the installed system) |
| `install-kde.sh` | KDE Plasma 6 installer (auto-detects NVIDIA GPU) |
| `install-legacy.sh` | BIOS/MBR installer (parted + GRUB, no UEFI required) |
