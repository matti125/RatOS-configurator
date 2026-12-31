# The printer stack: Kalico from ../pkgs/kalico (run by the nixpkgs Klipper
# service), the Linux host MCU, the RatOS configuration, Moonraker and
# Mainsail.
#
# Printer data lives where the Raspberry Pi OS image keeps it,
# /home/pi/printer_data, and the services run as `pi`. RatOS's configuration,
# its scripts, the configurator and the documentation all name those paths,
# so keeping them means the configuration is used as it is in the repository.
{
  config,
  lib,
  pkgs,
  mkKalico,
  ratosConfigurationSrc,
  ...
}:

let
  user = "pi";
  group = "pi";
  home = "/home/pi";
  dataDir = "${home}/printer_data";
  hostMcuSerial = "/tmp/klipper_host_mcu";

  kalico = mkKalico pkgs;

  klipperMcu = pkgs.callPackage ../pkgs/klipper-mcu {
    inherit (kalico) src version;
  };

  ratosConfiguration = pkgs.callPackage ../pkgs/ratos-configuration {
    src = ratosConfigurationSrc;
  };

  # What a printer starts with before the configurator has run, as on the
  # Raspberry Pi OS image. Written once; after that printer.cfg belongs to the
  # user and to SAVE_CONFIG.
  initialPrinterCfg = pkgs.writeText "printer.cfg" ''
    [include RatOS/printers/initial-setup.cfg]
  '';

  # Where RatOS's scripts (configuration/scripts/environment.sh) look up the
  # installation. On the Raspberry Pi OS image these are git checkouts and a
  # virtualenv in the home directory; here they are store paths.
  ratosEnv = pkgs.writeText "ratos.env" ''
    RATOS_USERNAME=${user}
    RATOS_USERGROUP=${group}
    RATOS_PRINTER_DATA_DIR=${dataDir}
    KLIPPER_DIR=${kalico}/lib/kalico
    KLIPPER_ENV=${kalico.pythonEnv}
  '';
in
{
  users.groups.${group} = { };
  users.users.${user}.group = group;

  services.klipper = {
    enable = true;
    package = kalico;
    inherit user group;
    configDir = "${dataDir}/config";
    logFile = "${dataDir}/logs/klippy.log";
    apiSocket = "${dataDir}/comms/klippy.sock";
    mutableConfig = true;
    configFile = initialPrinterCfg;
  };
  systemd.services.klipper = {
    after = [ "klipper-mcu.service" ];
    wants = [ "klipper-mcu.service" ];
    # RatOS's shell macros run scripts that expect ordinary tools on PATH.
    path = with pkgs; [
      bash
      coreutils
      findutils
      gnugrep
      gnused
      gawk
    ];
    environment.HOME = home;
  };

  # The Pi itself as an MCU: GPIO, SPI and I2C for Klipper, and the MCU of
  # RatOS's initial configuration.
  systemd.services.klipper-mcu = {
    description = "Klipper Linux host MCU";
    documentation = [ "https://www.klipper3d.org/RPi_microcontroller.html" ];
    wantedBy = [ "multi-user.target" ];
    before = [ "klipper.service" ];
    serviceConfig = {
      # Root, as on the Raspberry Pi OS image: it sets real-time scheduling and
      # opens GPIO, SPI and I2C devices directly.
      ExecStart = "${lib.getExe klipperMcu} -r -I ${hostMcuSerial}";
      ExecStop = [
        "${pkgs.runtimeShell} -c 'echo FORCE_SHUTDOWN > ${hostMcuSerial}'"
        "${pkgs.coreutils}/bin/sleep 1"
      ];
      TimeoutStopSec = 2;
      Restart = "always";
      RestartSec = 5;
    };
  };

  services.moonraker = {
    enable = true;
    inherit user group;
    stateDir = dataDir;
    klipperSocket = "${dataDir}/comms/klippy.sock";
    address = "127.0.0.1"; # reached through nginx only
    allowSystemControl = true; # reboot/shutdown/service restart from the UI
    settings = {
      server.max_upload_size = 16384;
      authorization = {
        trusted_clients = [
          "127.0.0.0/8"
          "10.0.0.0/8"
          "172.16.0.0/12"
          "192.168.0.0/16"
          "169.254.0.0/16"
          "FE80::/10"
          "::1/128"
        ];
        cors_domains = [
          "*.local"
          "*.lan"
        ];
      };
      # As in RatOS's moonraker.conf. Its update_manager sections are left
      # out: software changes with the system here, not through Moonraker.
      file_manager.enable_object_processing = false;
      announcements.subscriptions = [
        "RatOS"
        "mainsail"
      ];
      octoprint_compat = { };
      history = { };
    };
  };
  security.polkit.enable = true; # required by allowSystemControl

  services.mainsail = {
    enable = true;
    nginx.default = true; # answer for any host name, e.g. <hostname>.local
  };
  services.nginx.clientMaxBodySize = "16G"; # gcode uploads, as Moonraker's limit
  # Moonraker answers some requests (a bed mesh, a long macro) only when they
  # finish; nginx's default of 60 s cuts those off.
  services.nginx.virtualHosts.${config.services.mainsail.hostName}.locations = {
    "/websocket".extraConfig = ''
      proxy_read_timeout 86400s;
      proxy_send_timeout 86400s;
    '';
    "~ ^/(printer|api|access|machine|server)/".extraConfig = ''
      proxy_read_timeout 86400s;
      proxy_send_timeout 86400s;
    '';
  };

  networking.firewall.allowedTCPPorts = [ 80 ];

  systemd.tmpfiles.rules = [
    "d ${dataDir} 0775 ${user} ${group} -"
    "d ${dataDir}/config 0775 ${user} ${group} -"
    "d ${dataDir}/logs 0775 ${user} ${group} -"
    "d ${dataDir}/gcodes 0775 ${user} ${group} -"
    "d ${dataDir}/comms 0775 ${user} ${group} -"
    # RatOS's configuration, read-only, where printer.cfg includes it from.
    "L+ ${dataDir}/config/RatOS - - - - ${ratosConfiguration}"
    "L+ ${home}/.ratos.env.system - - - - ${ratosEnv}"
  ];

  environment.systemPackages = [
    kalico
    klipperMcu
  ];
}
