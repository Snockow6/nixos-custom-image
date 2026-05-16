{ config, pkgs, lib, ... }:
let
  basic-installer = pkgs.writeShellScriptBin "nixos-install-basic" (builtins.readFile ./install.sh);
  nas-installer = pkgs.writeShellScriptBin "nixos-install-nas" (builtins.readFile ./install-nixnas.sh);


  menu-script = pkgs.writeShellScriptBin "nixos-installer" ''
    while true; do
      clear
      echo "=============================="
      echo "  NixOS Custom Installer"
      echo "=============================="
      echo ""
      echo "1) Install NixOS (basic)"
      echo "2) Install NixOS NAS (Cockpit + Btrfs + Samba)"
      echo "3) Reboot"
      echo "4) Shutdown"
      echo ""
      printf "Select option: "
      read -r opt
      case "$opt" in
        1) nixos-install-basic ;;
        2) nixos-install-nas ;;
        3) reboot ;;
        4) poweroff ;;
        *) continue ;;
      esac
      echo ""
      echo "Returning to menu in 5 seconds..."
      sleep 5
    done
  '';
in {
  image.baseName = lib.mkForce "nixos-custom";
  networking.hostName = "nixosusbiso";
  system.stateVersion = "25.11";

  boot.supportedFilesystems = [ "btrfs" ];
  boot.kernelParams = [ "copytoram" ];

  services.udisks2.enable = false;

  services.openssh.enable = true;
  services.openssh.settings.PasswordAuthentication = false;
  services.openssh.settings.KbdInteractiveAuthentication = false;

  users.users.root.openssh.authorizedKeys.keys = [
    "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIGn4D6yYQ0e48ZgIHtgfMzBcZGI/JMGBXjS6htTjY4OF nathan@nathan-pc"
  ];

  services.getty.autologinUser = lib.mkForce "root";

  programs.bash.loginShellInit = ''
    if [ "$(id -u)" = 0 ] && [ -t 0 ] && [ -z "$INSTALLER_DONE" ]; then
      export INSTALLER_DONE=1
      nixos-installer
    fi
  '';

  environment.systemPackages = with pkgs; [
    basic-installer
    nas-installer

    menu-script
    vim
    git
    htop
    btrfs-progs
  ];
}
