{
  description = "Custom NixOS live ISO and netboot image with interactive installers";

  inputs = {
    nixpkgs.url = "git+ssh://git@git.taile3c5e.ts.net/snockow6/nixpkgs?ref=nixos-25.11&shallow=1";
  };

  outputs = { self, nixpkgs }: let
    system = "x86_64-linux";
    lib = nixpkgs.lib;
    pkgs = nixpkgs.legacyPackages.${system};
  in {
    nixosConfigurations.iso = lib.nixosSystem {
      inherit system;
      modules = [
        "${nixpkgs}/nixos/modules/installer/cd-dvd/installation-cd-minimal.nix"
        ./configuration.nix
      ];
    };

    nixosConfigurations.netboot = lib.nixosSystem {
      inherit system;
      modules = [
        "${nixpkgs}/nixos/modules/installer/netboot/netboot.nix"
        ./configuration.nix
      ];
    };

    packages.${system} = {
      iso = self.nixosConfigurations.iso.config.system.build.isoImage;
      netboot = pkgs.runCommand "netboot" {} ''
        mkdir -p $out
        cp ${self.nixosConfigurations.netboot.config.system.build.kernel}/bzImage $out/bzImage
        cp ${self.nixosConfigurations.netboot.config.system.build.netbootRamdisk}/initrd $out/initrd
        cp ${self.nixosConfigurations.netboot.config.system.build.netbootIpxeScript}/netboot.ipxe $out/netboot.ipxe
      '';
    };
  };
}
