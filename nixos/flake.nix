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

      # RatOS's Klipper configuration, also outside nixos/: staged by build.sh
      # as ./ratos-configuration.
      ratosConfigurationSrc =
        if builtins.pathExists ./ratos-configuration then ./ratos-configuration else ../configuration;

      # The configurator app, src/ of this repository: staged by build.sh as
      # ./ratos-configurator-src, without node_modules and build output.
      ratosConfiguratorSrc =
        if builtins.pathExists ./ratos-configurator-src then ./ratos-configurator-src else ../src;

      # The RatOS version shown by the configurator and in /etc/ratos-release:
      # what `git describe` said when build.sh staged the sources.
      # Seconds since 1970 of the source this was built from; 0 if unknown.
      ratosSourceDate =
        if builtins.pathExists ./ratos-source-date then
          nixpkgs.lib.toInt (nixpkgs.lib.fileContents ./ratos-source-date)
        else
          0;
      ratosVersion =
        if builtins.pathExists ./ratos-version then
          nixpkgs.lib.fileContents ./ratos-version
        else
          "v${(nixpkgs.lib.importJSON (ratosConfiguratorSrc + "/package.json")).version}-unknown";

      mkKalico =
        pkgs:
        pkgs.callPackage ./pkgs/kalico (
          {
            src = kalico;
            version = kalicoVersion;
          }
          // import ./pkgs/kalico/ratos-extensions.nix {
            inherit ratosKlippy beacon;
            pygam = ./pkgs/pygam;
          }
        );

      kalicoVersion = "${builtins.substring 0 8 kalico.lastModifiedDate}-g${kalico.shortRev}-NixOS";

      # MCU firmware for every supported board, and the program that flashes it.
      mkMcuFirmware =
        pkgs:
        pkgs.callPackage ./pkgs/mcu-firmware {
          src = kalico;
          version = kalicoVersion;
          boards = ratosConfigurationSrc + "/boards";
          # The oldest ARM compiler in nixpkgs, to stay close to GCC 12 of the
          # Raspberry Pi OS image, which is what RatOS's firmware is used with.
          gcc-arm-embedded = pkgs.gcc-arm-embedded-13;
          unbuildable = {
            ay-caramba = "does not fit in the STM32F042's 32 KB with this Kalico (769 bytes over)";
            ldo-orbitool-o2 = "does not fit in the STM32F042's 32 KB with this Kalico (1405 bytes over)";
            mellow-fly-sht-36-v3 = "its firmware.config predates Kalico's RP2040/RP2350 option and no longer selects the RP2040";
          };
        };
      mkFlash =
        pkgs:
        pkgs.callPackage ./pkgs/ratos-flash {
          src = kalico;
          version = kalicoVersion;
          firmware = mkMcuFirmware pkgs;
        };

      mkConfigurator =
        pkgs:
        pkgs.callPackage ./pkgs/ratos-configurator {
          src = ratosConfiguratorSrc;
          nodejs = pkgs.nodejs_22;
          # pnpm 9, as on the Raspberry Pi OS image: pnpm 11 no longer reads the
          # `pnpm.overrides` in src/package.json that the lock file was made
          # with. nixpkgs marks pnpm 9 and 10 as insecure (end of life); it is
          # used here to build only and is not installed on the printer.
          pnpm = pkgs.pnpm_9.overrideAttrs (old: {
            meta = old.meta // {
              knownVulnerabilities = [ ];
            };
          });
          pnpmDepsHash = nixpkgs.lib.fileContents ./pkgs/ratos-configurator/pnpm-deps.hash;
        };

      mkMachine =
        boardModule:
        nixos-raspberrypi.lib.nixosSystem {
          specialArgs = {
            beaconSrc = beacon;
            inherit
              nixos-raspberrypi
              mkKalico
              mkConfigurator
              mkMcuFirmware
              mkFlash
              ratosConfigurationSrc
              ratosConfiguratorSrc
              ratosVersion
              ratosSourceDate
              ;
          };
          modules = [
            # nixos/binary-cache.json: { "url": ..., "publicKey": ... } of the
            # cache printers fetch updates from. Absent until there is one.
            (nixpkgs.lib.optionalAttrs (builtins.pathExists ./binary-cache.json) {
              ratos.binaryCache = nixpkgs.lib.importJSON ./binary-cache.json;
            })
            nixos-raspberrypi.nixosModules.sd-image
            ./modules/common.nix
            ./modules/printer.nix
            ./modules/configurator.nix
            ./modules/peripherals.nix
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
      packages.aarch64-linux.ratos-configurator = mkConfigurator nixpkgs.legacyPackages.aarch64-linux;
      packages.aarch64-linux.mcu-firmware = mkMcuFirmware nixpkgs.legacyPackages.aarch64-linux;
      packages.aarch64-linux.ratos-flash = mkFlash nixpkgs.legacyPackages.aarch64-linux;
      packages.aarch64-linux.camera-streamer =
        nixpkgs.legacyPackages.aarch64-linux.callPackage ./pkgs/camera-streamer
          { };
      packages.aarch64-linux.crowsnest = nixpkgs.legacyPackages.aarch64-linux.callPackage ./pkgs/crowsnest { };
      packages.aarch64-linux.moonraker-timelapse =
        nixpkgs.legacyPackages.aarch64-linux.callPackage ./pkgs/moonraker-timelapse
          { };

      # nix build .#images.pi5
      images = builtins.mapAttrs (_: machine: machine.config.system.build.sdImage) self.nixosConfigurations;
    };
}
