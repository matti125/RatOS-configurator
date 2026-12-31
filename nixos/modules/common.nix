# Everything both boards share: image layout, user, SSH, network, mDNS.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  # Public key(s) for user `pi`. The file is not tracked: build.sh copies it
  # next to flake.nix in a staging copy of this directory, from a path outside
  # the repository.
  keyFile = ../authorized_keys;
  haveKeys = builtins.pathExists keyFile;
in
{
  options.ratos.defaultHostName = lib.mkOption {
    type = lib.types.strMatching "[a-zA-Z0-9-]+";
    description = "The host name a newly written image starts with.";
  };

  config = {
    assertions = [
      {
        assertion = haveKeys;
        message = ''
          nixos/authorized_keys is missing, so nobody could log in to the image.
          Build with nixos/build.sh (it supplies the key from SSH_PUBKEY_FILE),
          or put the public key(s) in nixos/authorized_keys (ignored by git) and
          build with a `path:` flake reference.
        '';
      }
    ];

    system.stateVersion = "26.05";

    # ---- Image -------------------------------------------------------------
    # One MBR image: a FAT partition the Raspberry Pi firmware reads (firmware,
    # config.txt, kernel, initrd, device trees), then the ext4 root. The same
    # image boots from SD card or USB mass storage: root is found by label.
    image.baseName = lib.mkForce "ratos-nixos-pi${config.boot.loader.raspberry-pi.variant}";
    sdImage = {
      compressImage = false;
      expandOnBoot = true; # grow the root partition and filesystem on first boot
    };

    # The firmware loads the kernel directly (no U-Boot), on both boards.
    # nixos-raspberrypi keeps each NixOS generation in its own directory on the
    # FAT partition and points config.txt's os_prefix at the default one.
    boot.loader.raspberry-pi.bootloader = lib.mkForce "kernel";

    # uas is needed for USB 3 drives that use UASP; usb_storage is already there.
    boot.initrd.availableKernelModules = [ "uas" ];

    # /dev/i2c-* for Klipper's host MCU and i2c-tools, as on the Raspberry Pi OS image.
    boot.kernelModules = [ "i2c-dev" ];

    # No display is attached; keep boot quiet enough to read on a serial console.
    boot.consoleLogLevel = 4;

    # ---- User and login ----------------------------------------------------
    users.users.pi = {
      isNormalUser = true;
      description = "RatOS";
      extraGroups = [
        "wheel"
        "networkmanager"
        "dialout" # MCU serial ports
        "gpio"
        "i2c"
        "spi"
        "video"
      ];
      openssh.authorizedKeys.keyFiles = lib.optional haveKeys keyFile;
    };
    # `pi` has no password, so sudo cannot ask for one.
    security.sudo.wheelNeedsPassword = false;

    services.openssh = {
      enable = true;
      settings = {
        PasswordAuthentication = false;
        KbdInteractiveAuthentication = false;
        PermitRootLogin = "no";
      };
    };

    # ---- Host name ---------------------------------------------------------
    # The host name is the user's to choose (the configurator's wizard asks for
    # it), so it is state in /etc/hostname rather than part of the system
    # definition. An empty networking.hostName is what leaves that file alone
    # and lets hostnamed change it.
    networking.hostName = "";
    # NixOS points hostnamed at the read-only copy of /etc; point it back at
    # the file it is meant to manage.
    systemd.services.systemd-hostnamed.environment.SYSTEMD_ETC_HOSTNAME = lib.mkForce "/etc/hostname";
    systemd.services.ratos-default-hostname = {
      description = "Give a new system its default host name";
      wantedBy = [ "sysinit.target" ];
      before = [
        "sysinit.target"
        "systemd-hostnamed.service"
        "avahi-daemon.service"
        "NetworkManager.service"
      ];
      after = [ "local-fs.target" ];
      unitConfig = {
        DefaultDependencies = false;
        ConditionPathExists = "!/etc/hostname";
      };
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        echo ${lib.escapeShellArg config.ratos.defaultHostName} > /etc/hostname
        ${pkgs.hostname}/bin/hostname -F /etc/hostname
      '';
    };

    # ---- Network -----------------------------------------------------------
    networking.networkmanager.enable = true;
    networking.networkmanager.wifi.powersave = false;
    # Wi-Fi/Bluetooth firmware for the onboard radios. The board modules already
    # turn this on; stated here because the image depends on it.
    hardware.enableRedistributableFirmware = true;

    # Headless Wi-Fi without secrets in the repository: put a NetworkManager
    # keyfile named `wifi.nmconnection` on the FAT partition (label FIRMWARE)
    # after flashing. It is moved into NetworkManager's store on boot.
    systemd.services.ratos-import-wifi = {
      description = "Import wifi.nmconnection from the firmware partition";
      wantedBy = [ "multi-user.target" ];
      before = [ "NetworkManager.service" ];
      unitConfig.RequiresMountsFor = "/boot/firmware";
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        src=/boot/firmware/wifi.nmconnection
        if [ -f "$src" ]; then
          ${pkgs.coreutils}/bin/install -D -m 0600 -o root -g root "$src" \
            /etc/NetworkManager/system-connections/wifi.nmconnection
          rm -f "$src"
        fi
      '';
    };

    # hostname.local
    services.avahi = {
      enable = true;
      nssmdns4 = true;
      openFirewall = true;
      publish = {
        enable = true;
        addresses = true;
        workstation = true;
      };
    };

    # ---- Housekeeping ------------------------------------------------------
    time.timeZone = lib.mkDefault "UTC";
    services.timesyncd.enable = true;
    nix.settings.experimental-features = [
      "nix-command"
      "flakes"
    ];
    documentation.nixos.enable = false;

    environment.systemPackages = with pkgs; [
      git
      htop
      usbutils
      i2c-tools
      libgpiod
    ];
  };
}
