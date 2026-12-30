# First taste of the printer stack: Kalico from ../pkgs/kalico, run by the
# nixpkgs Klipper service, with Moonraker and Mainsail from nixpkgs. No MCU is
# attached, so the printer config is a placeholder that only lets the
# services start.
{
  config,
  lib,
  pkgs,
  mkKalico,
  ...
}:

{
  services.klipper = {
    enable = true;
    # Kalico with the RatOS extensions and Beacon built in (see flake.nix,
    # mkKalico), instead of the stock Klipper in nixpkgs.
    package = mkKalico pkgs;

    # Klipper and Moonraker share one user and one config directory, so
    # Mainsail can show and edit printer.cfg.
    user = "moonraker";
    group = "moonraker";
    configDir = "/var/lib/moonraker/config";
    # Written once from `settings` below, then left to the user and SAVE_CONFIG.
    mutableConfig = true;
    logFile = "/var/lib/moonraker/logs/klippy.log";

    settings = {
      # Placeholder: Klipper starts, reports that it cannot reach the MCU and
      # keeps retrying. Moonraker and Mainsail work against that state.
      mcu.serial = "/dev/serial/by-id/usb-Klipper_placeholder";
      printer = {
        kinematics = "none";
        max_velocity = 300;
        max_accel = 3000;
      };
      virtual_sdcard.path = "/var/lib/moonraker/gcodes";
      display_status = { };
      pause_resume = { };
      # Loads RatOS's own extension, to show the extensions are in the package.
      ratos = { };
    };
  };

  services.moonraker = {
    enable = true;
    address = "127.0.0.1"; # reached through nginx only
    allowSystemControl = true; # reboot/shutdown/service restart from the UI
    settings = {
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
      octoprint_compat = { };
      history = { };
    };
  };
  security.polkit.enable = true; # required by allowSystemControl

  services.mainsail = {
    enable = true;
    nginx.default = true; # answer for any host name, e.g. <hostname>.local
  };
  services.nginx.clientMaxBodySize = "1G"; # gcode uploads

  networking.firewall.allowedTCPPorts = [ 80 ];

  systemd.tmpfiles.rules = [
    "d /var/lib/moonraker/logs 0775 moonraker moonraker -"
    "d /var/lib/moonraker/gcodes 0775 moonraker moonraker -"
  ];
}
