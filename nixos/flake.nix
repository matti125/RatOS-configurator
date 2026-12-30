{
  description = "RatOS on NixOS (spike): images for Raspberry Pi 5 and Raspberry Pi 4";

  # The vendor kernel, firmware and Raspberry Pi tools come prebuilt from this
  # cache. Without it the kernel is compiled locally (about an hour).
  nixConfig = {
    extra-substituters = [ "https://nixos-raspberrypi.cachix.org" ];
    extra-trusted-public-keys = [
      "nixos-raspberrypi.cachix.org-1:4iMO9LXa8BqhU+Rpg6LQKiGa2lsNh/j2oiYLNOQ5sPI="
    ];
  };

  inputs = {
    nixos-raspberrypi.url = "github:nvmd/nixos-raspberrypi/main";
    # Use the nixpkgs revision nixos-raspberrypi is locked to. Its binary cache
    # is built against that revision, so any other one means local rebuilds.
    nixpkgs.follows = "nixos-raspberrypi/nixpkgs";

    # Kalico source. flake.lock pins the commit; move it with
    # `nix flake update kalico` (build.sh does not update it by itself).
    kalico = {
      type = "github";
      owner = "matti125";
      repo = "kalico";
      ref = "ratos/kalico";
      flake = false;
    };

    # Beacon probe module, which RatOS installs next to its own extensions.
    beacon = {
      url = "github:beacon3d/beacon_klipper";
      flake = false;
    };
  };

  outputs =
    {
      self,
      nixos-raspberrypi,
      nixpkgs,
      kalico,
      beacon,
      ...
    }:
    let
      # RatOS's Klipper extensions live in this repository, outside nixos/.
      # build.sh stages a copy as ./ratos-klippy; a flake taken from the git
      # repository (`nix build ./nixos#...`) sees the directory itself.
      ratosKlippy =
        if builtins.pathExists ./ratos-klippy then ./ratos-klippy else ../configuration/klippy;

      mkKalico =
        pkgs:
        pkgs.callPackage ./pkgs/kalico (
          {
            src = kalico;
            version = "${builtins.substring 0 8 kalico.lastModifiedDate}-g${kalico.shortRev}-NixOS";
          }
          // import ./pkgs/kalico/ratos-extensions.nix {
            inherit ratosKlippy beacon;
            pygam = ./pkgs/pygam;
          }
        );

      mkMachine =
        boardModule:
        nixos-raspberrypi.lib.nixosSystem {
          specialArgs = { inherit nixos-raspberrypi mkKalico; };
          modules = [
            nixos-raspberrypi.nixosModules.sd-image
            ./modules/common.nix
            ./modules/printer.nix
            boardModule
          ];
        };
    in
    {
      nixosConfigurations = {
        pi5 = mkMachine ./modules/pi5.nix;
        pi4 = mkMachine ./modules/pi4.nix;
      };

      # nix build .#packages.aarch64-linux.kalico
      packages.aarch64-linux.kalico = mkKalico nixpkgs.legacyPackages.aarch64-linux;

      # nix build .#images.pi5
      images = builtins.mapAttrs (_: machine: machine.config.system.build.sdImage) self.nixosConfigurations;
    };
}
