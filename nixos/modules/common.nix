# Everything both boards share: image layout, user, SSH, network, mDNS.
{
  config,
  lib,
  pkgs,
  ratosVersion,
  ratosSourceDate,
  ...
}:

let
  # Public key(s) for user `pi`. The file is not tracked: build.sh copies it
  # next to flake.nix in a staging copy of this directory, from a path outside
  # the repository.
  ratosUpdate = pkgs.callPackage ../pkgs/ratos-update {
    inherit (config.ratos) machine;
    cache = config.ratos.binaryCache.url;
  };
  keyFile = ../authorized_keys;
  haveKeys = builtins.pathExists keyFile;
in
{
  options.ratos.defaultHostName = lib.mkOption {
    type = lib.types.strMatching "[a-zA-Z0-9-]+";
    description = "The host name a newly written image starts with.";
  };

  options.ratos.machine = lib.mkOption {
    type = lib.types.str;
    description = "Which of the systems in the binary cache this one is (pi5, pi4).";
  };

  options.ratos.binaryCache = {
    url = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "https://cache.example.org";
      description = ''
        Where printers fetch prebuilt RatOS systems from. Made with
        `nixos/build.sh cache` and served as static files. Null until there
        is one.
      '';
    };
    publicKey = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      example = "ratos-1:AAAA...=";
      description = "The public half of the key the cache is signed with.";
    };
  };

  config = {
    assertions = [
      {
        assertion = (config.ratos.binaryCache.url == null) == (config.ratos.binaryCache.publicKey == null);
        message = "ratos.binaryCache needs both url and publicKey, or neither.";
      }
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
      # The same well-known login as the Raspberry Pi OS image, kept as it
      # has been; it is insecure and is to be replaced. It is given only
      # when the user is first created, so a password changed with `passwd`
      # stays.
      initialPassword = "raspberry";
    };
    # As on the Raspberry Pi OS image, sudo does not ask `pi` for a password.
    security.sudo.wheelNeedsPassword = false;

    services.openssh = {
      enable = true;
      settings = {
        PasswordAuthentication = true;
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

    # The setup hotspot, as on the Raspberry Pi OS image: when the printer is
    # not on a Wi-Fi network shortly after boot it opens the network "RatOS"
    # (password "raspberry") and is reachable there at 192.168.50.1, so that
    # the configurator's wizard can be given a Wi-Fi network. The name,
    # password and address are the same well-known ones as before; this is
    # insecure and is to be replaced.
    networking.networkmanager.ensureProfiles.profiles.ratos-hotspot = {
      connection = {
        id = "ratos-hotspot";
        type = "wifi";
        # Started by ratos-hotspot.service, never by NetworkManager itself: it
        # would not wait for a known network to show up first.
        autoconnect = false;
      };
      wifi = {
        mode = "ap";
        ssid = "RatOS";
        band = "bg";
        channel = 6;
      };
      wifi-security = {
        key-mgmt = "wpa-psk";
        psk = "raspberry";
        # WPA2 with AES only, and no WPA3. Left to itself NetworkManager
        # also offers WPA3 (SAE), which the Pi's Wi-Fi chip cannot serve as
        # an access point: a device that picks it, as Apple's do, fails to
        # join. Turning off protected management frames (1) is what keeps
        # WPA3 out.
        proto = "rsn";
        pairwise = "ccmp";
        group = "ccmp";
        pmf = 1;
      };
      ipv4 = {
        # A fixed address and nothing more. NetworkManager's "shared" method
        # would also route and translate the hotspot's devices onto the
        # printer's other networks; the hotspot is for reaching the printer
        # only.
        method = "manual";
        address1 = "192.168.50.1/24";
        never-default = true;
      };
      ipv6.method = "disabled";
    };
    # The printer is not a router: nothing passes between the hotspot and the
    # wired network, in either direction.
    boot.kernel.sysctl = {
      "net.ipv4.ip_forward" = 0;
      "net.ipv6.conf.all.forwarding" = 0;
    };
    # Address assignment for devices on the hotspot.
    networking.firewall.interfaces."wl+".allowedUDPPorts = [ 67 ];
    # Hands out addresses on the hotspot, and only while it is open: started
    # by ratos-hotspot.service for the hotspot's device. Devices are given no
    # router and no name server, so they keep using their other connection
    # for everything but the printer.
    systemd.services."ratos-hotspot-dhcp@" = {
      description = "Address assignment on the RatOS setup hotspot (%i)";
      bindsTo = [ "sys-subsystem-net-devices-%i.device" ];
      after = [ "sys-subsystem-net-devices-%i.device" ];
      serviceConfig = {
        ExecStart = lib.concatStringsSep " " [
          "${pkgs.dnsmasq}/bin/dnsmasq"
          "--keep-in-foreground"
          "--conf-file=/dev/null"
          "--port=0"
          "--interface=%i"
          "--bind-interfaces"
          "--dhcp-range=192.168.50.150,192.168.50.200,255.255.255.0,12h"
          "--dhcp-option=3"
          "--dhcp-option=6"
          "--dhcp-leasefile=/run/ratos-hotspot-dhcp-%i.leases"
          "--pid-file="
        ];
        Restart = "on-failure";
      };
    };
    systemd.services.ratos-hotspot = {
      description = "Open the RatOS setup hotspot when no Wi-Fi network is joined";
      wantedBy = [ "multi-user.target" ];
      after = [
        "NetworkManager.service"
        "NetworkManager-ensure-profiles.service"
      ];
      wants = [ "NetworkManager.service" ];
      path = [
        pkgs.networkmanager
        pkgs.gawk
      ];
      serviceConfig = {
        Type = "oneshot";
        RemainAfterExit = true;
      };
      script = ''
        device=""
        for try in $(seq 1 15); do
          device=$(nmcli -t -f DEVICE,TYPE device status | awk -F: '$2 == "wifi" { print $1; exit }')
          [ -n "$device" ] && break
          sleep 2
        done
        if [ -z "$device" ]; then
          echo "No Wi-Fi device; no hotspot."
          exit 0
        fi
        # Give a saved network time to be found and joined.
        for try in $(seq 1 20); do
          state=$(nmcli -t -f DEVICE,STATE device status | awk -F: -v d="$device" '$1 == d { print $2 }')
          if [ "$state" = "connected" ]; then
            echo "$device is on a Wi-Fi network; no hotspot."
            exit 0
          fi
          sleep 2
        done
        echo "$device joined no network; opening the hotspot."
        nmcli connection up ratos-hotspot ifname "$device"
        systemctl start "ratos-hotspot-dhcp@$device.service"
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

    # RatOS expects the performance governor (it warns at every start
    # otherwise); the Raspberry Pi OS image sets it too.
    powerManagement.cpuFreqGovernor = "performance";

    # ---- Housekeeping ------------------------------------------------------
    time.timeZone = lib.mkDefault "UTC";
    services.timesyncd.enable = true;
    nix.settings.experimental-features = [
      "nix-command"
      "flakes"
    ];
    # Where a printer fetches store paths from instead of building them:
    # RatOS's own cache once there is one, next to nixos-raspberrypi's cache
    # for the kernel, which that project's modules already add. A path is only
    # accepted with a signature from one of the trusted keys.
    nix.settings.substituters = lib.optional (config.ratos.binaryCache.url != null) config.ratos.binaryCache.url;
    nix.settings.trusted-public-keys = lib.optional (
      config.ratos.binaryCache.publicKey != null
    ) config.ratos.binaryCache.publicKey;

    # ---- Updates -----------------------------------------------------------
    # `ratos-update` fetches the system the cache offers for this board and
    # makes it the next one to boot; `ratos-update rollback` goes back. The
    # units let the configurator's user start either without sudo (it may
    # start units through Moonraker's polkit rule).
    # The configurator reads the status itself and starts the units below.
    systemd.services.ratos-configurator.path = [ ratosUpdate ];
    # Moonraker's update manager is left out: it has nothing to update here.
    # A component (pkgs/moonraker/ratos_system.py) tells clients when the
    # cache offers another system, with a link to the configurator's System
    # page, where updating and going back happen.
    services.moonraker.package = pkgs.moonraker.overrideAttrs (old: {
      postPatch = (old.postPatch or "") + ''
        cp ${../pkgs/moonraker/ratos_system.py} moonraker/components/ratos_system.py
      '';
    });
    services.moonraker.settings.ratos_system = { };
    systemd.services.moonraker.path = [
      ratosUpdate
      pkgs.bash # commands are run through a shell
    ];
    systemd.services."ratos-update@" = {
      description = "RatOS system update (%i)";
      serviceConfig = {
        Type = "oneshot";
        ExecStart = "${ratosUpdate}/bin/ratos-update %i";
      };
    };
    # What `ratos-update` shows as the version of a system.
    system.systemBuilderCommands = ''
      echo ${lib.escapeShellArg ratosVersion} > $out/ratos-version
      echo ${toString ratosSourceDate} > $out/ratos-source-date
    '';
    documentation.nixos.enable = false;

    environment.systemPackages = with pkgs; [
      ratosUpdate
      git
      htop
      usbutils
      i2c-tools
      libgpiod
    ];
  };
}
