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

## Usage

Boot the ISO — it auto-logs in as root and presents a menu:

1. **Install NixOS (basic)** — runs `install.sh` with Btrfs on the target disk
2. **Install NixOS NAS** — runs `install-nixnas.sh`, same ZFS layout + deploys the [cockpit-nas](https://github.com/Snockow6/nixos-flake-cockpit-nas) flake (Cockpit, Samba, Netdata, Podman)
3. **Reboot**
4. **Shutdown**

Both installers prompt for:
- Target disk (lists available devices)
- Hostname
- Username and password

The NAS installer also makes Cockpit available at `https://<hostname>:9090`.

Automated (non-interactive) testing variants of both installers are available on the `testing` branch.

## After Installation

Once the installed system boots, the generated flake configuration is available at `/etc/nixos/flake/`. It contains:

- `flake.nix` — the flake definition
- `flake.lock` — pinned nixpkgs revision
- `deploy` — executable script to rebuild the system:

```bash
sudo /etc/nixos/flake/deploy
```

This runs `nixos-rebuild switch --flake /etc/nixos/flake#<hostname>` to apply configuration changes.

## Files

| File | Purpose |
|------|---------|
| `flake.nix` | Flake that builds the ISO |
| `configuration.nix` | ISO config — Btrfs, autologin, installer menu |
| `install.sh` | Basic NixOS installer (Btrfs + systemd-boot) |
| `install-nixnas.sh` | NAS installer (adds cockpit-nas flake to the installed system) |
