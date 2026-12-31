# The RatOS configurator as a service, behind nginx at /configure as on the
# Raspberry Pi OS image.
#
# What works here is what does not need to change the system: the wizard,
# generating the Klipper configuration from the printer description, and
# reading the printer's state. What the app does through sudo scripts on the
# Raspberry Pi OS image (Wi-Fi, host name, compiling and flashing MCU
# firmware, registering Klipper extensions) does not work on NixOS yet.
{
  config,
  lib,
  pkgs,
  mkConfigurator,
  mkMcuFirmware,
  mkFlash,
  beaconSrc,
  ratosVersion,
  ...
}:

let
  user = config.services.klipper.user;
  group = config.services.klipper.group;
  dataDir = config.services.moonraker.stateDir;
  kalico = config.services.klipper.package;
  port = 3000;

  configurator = mkConfigurator pkgs;
  mcuFirmware = mkMcuFirmware pkgs;

  # The values the Raspberry Pi OS image has in the app's .env, pointing at
  # where things are on this system. For the service and for `ratos`.
  appEnvironment = {
    NODE_ENV = "production";
    NEXT_TELEMETRY_DISABLED = "1";
    HOSTNAME = "127.0.0.1";
    PORT = toString port;
    HOME = config.users.users.${user}.home;
    USER = user;
    RATOS_CONFIGURATION_PATH = "${config.services.klipper.configDir}/RatOS";
    RATOS_SCRIPT_DIR = "${app}/scripts";
    KLIPPER_CONFIG_PATH = config.services.klipper.configDir;
    KLIPPER_DIR = "${kalico}/lib/kalico";
    KLIPPER_ENV = "${kalico.pythonEnv}";
    MOONRAKER_DIR = "${config.services.moonraker.package}";
    LOG_FILE = "${dataDir}/logs/ratos-configurator.log";
    RATOS_DATA_DIR = "${dataDir}/ratos";
    # Use the system's services instead of sudo scripts (src/server/platform).
    RATOS_PLATFORM = "nixos";
    # MCU firmware is built with the system instead of on the printer.
    RATOS_FIRMWARE_DIR = "${mcuFirmware}";
    # There are no git checkouts to ask for versions.
    RATOS_VERSION = ratosVersion;
    KLIPPER_VERSION = kalico.version;
  };

  # The `ratos` command line tool with the service's environment. Klipper
  # runs `ratos postprocess` on every print file.
  ratosCli = pkgs.writeShellScriptBin "ratos" ''
    ${lib.concatStrings (
      lib.mapAttrsToList (name: value: "export ${name}=${lib.escapeShellArg value}\n") (
        removeAttrs appEnvironment [
          "HOME"
          "USER"
          "HOSTNAME"
          "PORT"
        ]
      )
    )}
    exec ${configurator}/bin/ratos-cli "$@"
  '';
  flash = mkFlash pkgs;
  app = "${configurator}/lib/ratos-configurator";
in
{
  systemd.services.ratos-configurator = {
    description = "RatOS configurator";
    wantedBy = [ "multi-user.target" ];
    after = [
      "network.target"
      "moonraker.service"
    ];
    environment = appEnvironment;
    path = with pkgs; [
      bash
      coreutils
      git # the wizard shows file changes with `git diff --no-index`
      iw # finds the Wi-Fi interface
      networkmanager # nmcli: Wi-Fi scan and saving a network
      python3 # scripts/initojson.py reads board definitions
      gnugrep
      gnused
      gawk
      iproute2
      usbutils # lsusb, to find boards in DFU mode
      config.systemd.package
    ];
    serviceConfig = {
      User = user;
      Group = group;
      WorkingDirectory = app;
      ExecStart = lib.getExe configurator;
      Restart = "always";
      RestartSec = 10;
    };
  };

  systemd.tmpfiles.rules = [
    "d ${dataDir}/ratos 0775 ${user} ${group} -"
  ];

  services.nginx.virtualHosts.${config.services.mainsail.hostName}.locations."/configure" = {
    proxyPass = "http://127.0.0.1:${toString port}";
    proxyWebsockets = true;
    extraConfig = ''
      proxy_read_timeout 300;
      proxy_connect_timeout 300;
      proxy_send_timeout 300;
    '';
  };

  # What the configurator may ask of the system without sudo. Saving Wi-Fi
  # networks is allowed by NetworkManager's rule for the `networkmanager`
  # group and rebooting by Moonraker's rule for the same user; the host name
  # is the one thing left.
  security.polkit.extraConfig = ''
    polkit.addRule(function(action, subject) {
      if ((action.id == "org.freedesktop.hostname1.set-static-hostname" ||
           action.id == "org.freedesktop.hostname1.set-hostname") &&
          subject.user == "${user}") {
        return polkit.Result.YES;
      }
    });
  '';

  # Flashing an MCU needs root. The configurator starts this unit with the
  # request as the instance name (see pkgs/ratos-flash/ratos-flash.sh) and
  # reads the result from the journal. Its user may start units through
  # Moonraker's polkit rule.
  systemd.services."ratos-flash@" = {
    description = "Flash MCU firmware (%I)";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${flash}/bin/ratos-flash %I";
      TimeoutStartSec = 300;
    };
  };
  users.users.${user}.extraGroups = [ "systemd-journal" ];

  # Read by the configurator as the version of the operating system image.
  environment.etc."ratos-release".text = ''
    RatOS ${ratosVersion} (NixOS ${config.system.nixos.release})
  '';

  systemd.services.klipper.path = [ ratosCli ];

  # Beacon's own firmware updater, which needs root for the USB device. The
  # configurator starts it in place of scripts/beacon-update.sh.
  systemd.services.ratos-beacon-update = {
    description = "Update Beacon firmware";
    path = [ pkgs.dfu-util ];
    serviceConfig = {
      Type = "oneshot";
      ExecStart = "${kalico.pythonEnv}/bin/python ${beaconSrc}/update_firmware.py update all --no-sudo";
      TimeoutStartSec = 300;
    };
  };

  environment.systemPackages = [
    configurator
    ratosCli
    flash
  ];
}
