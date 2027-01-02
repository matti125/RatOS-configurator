# What a printer has besides the printer stack, as on the Raspberry Pi OS
# image: cameras (crowsnest with its streamers), the touchscreen
# (KlipperScreen) and timelapse recording.
{
  config,
  lib,
  pkgs,
  ...
}:

let
  user = "pi";
  group = "pi";
  dataDir = config.services.moonraker.stateDir;

  cameraStreamer = pkgs.callPackage ../pkgs/camera-streamer { };
  crowsnest = pkgs.callPackage ../pkgs/crowsnest { };
  timelapse = pkgs.callPackage ../pkgs/moonraker-timelapse { };

  # crowsnest.conf as crowsnest ships it, with the log where this system
  # keeps logs. Written once; after that it belongs to the user and to the
  # configurator, which replaces [cam 1] for a VAOC camera.
  crowsnestConf = pkgs.runCommand "crowsnest.conf" { } ''
    sed -e 's|^log_path:.*|log_path: ${dataDir}/logs/crowsnest.log|' \
      ${crowsnest}/share/crowsnest/resources/crowsnest.conf > $out
  '';

  webcamLocation = port: {
    proxyPass = "http://127.0.0.1:${toString port}/";
    extraConfig = ''
      postpone_output 0;
      proxy_buffering off;
      proxy_ignore_headers X-Accel-Buffering;
      access_log off;
    '';
  };

  # Whether a display is connected, DSI or HDMI. Without one the compositor
  # cannot start, and the service would only fail over and over.
  displayConnected = pkgs.writeShellScript "display-connected" ''
    for status in /sys/class/drm/card*-*/status; do
      [ -e "$status" ] || continue
      if [ "$(${pkgs.coreutils}/bin/cat "$status")" = connected ]; then
        exit 0
      fi
    done
    echo "No display is connected; KlipperScreen is not started."
    exit 1
  '';
  klipperScreen = pkgs.writeShellScript "klipperscreen" ''
    exec ${lib.getExe pkgs.klipperscreen} \
      -c ${dataDir}/config/KlipperScreen.conf \
      -l ${dataDir}/logs/KlipperScreen.log
  '';
in
{
  # ---- Cameras -------------------------------------------------------------
  systemd.services.crowsnest = {
    description = "crowsnest - webcam streamers from crowsnest.conf";
    documentation = [ "https://github.com/mainsail-crew/crowsnest" ];
    wantedBy = [ "multi-user.target" ];
    after = [
      "systemd-udev-settle.service"
      "network.target"
    ];
    path = [
      cameraStreamer
      pkgs.ustreamer
      pkgs.v4l-utils
      pkgs.bash
      pkgs.coreutils
    ];
    serviceConfig = {
      User = user;
      Group = group;
      SupplementaryGroups = [ "video" ];
      WorkingDirectory = "${crowsnest}/share/crowsnest";
      ExecStart = "${lib.getExe crowsnest} -c ${dataDir}/config/crowsnest.conf -l ${dataDir}/logs/crowsnest.log -s 5";
      Restart = "on-failure";
      RestartSec = 30;
    };
    startLimitBurst = 3;
    startLimitIntervalSec = 180;
  };

  # /webcam/ to /webcam4/ are the streamers on ports 8080 to 8083, as in
  # crowsnest.conf and on the Raspberry Pi OS image.
  services.nginx.virtualHosts.${config.services.mainsail.hostName}.locations = {
    "/webcam/" = webcamLocation 8080;
    "/webcam2/" = webcamLocation 8081;
    "/webcam3/" = webcamLocation 8082;
    "/webcam4/" = webcamLocation 8083;
  };

  # ---- Timelapse -----------------------------------------------------------
  # The component is part of Moonraker here and switched on; it records only
  # once printer.cfg includes timelapse.cfg and the slicer calls its macro.
  services.moonraker.package = lib.mkForce (
    pkgs.moonraker.overrideAttrs (old: {
      postPatch = (old.postPatch or "") + ''
        cp ${../pkgs/moonraker/ratos_system.py} moonraker/components/ratos_system.py
        cp ${timelapse}/share/moonraker-timelapse/timelapse.py moonraker/components/timelapse.py
      '';
    })
  );
  services.moonraker.settings.timelapse = {
    ffmpeg_binary_path = "${pkgs.ffmpeg-headless}/bin/ffmpeg";
    output_path = "${dataDir}/timelapse/";
    frame_path = "/tmp/timelapse/";
  };
  systemd.services.moonraker.path = [ pkgs.wget ]; # fetches the snapshots

  # ---- Touchscreen ---------------------------------------------------------
  # KlipperScreen alone on the display, in a kiosk compositor (cage) in place
  # of the X server the Raspberry Pi OS image starts it in.
  # nixpkgs' cage service is used for its login session setup only; the unit
  # itself is defined here under the name Moonraker, Mainsail and the
  # configurator know it by.
  services.cage = {
    enable = true;
    inherit user;
  };
  systemd.services."cage-tty1".enable = lib.mkForce false;
  systemd.services.KlipperScreen = {
    description = "KlipperScreen on the attached display";
    wantedBy = [ "multi-user.target" ];
    after = [
      "systemd-user-sessions.service"
      "systemd-logind.service"
      "getty@tty1.service"
      "moonraker.service"
    ];
    wants = [
      "dbus.socket"
      "systemd-logind.service"
    ];
    conflicts = [ "getty@tty1.service" ];
    unitConfig.ConditionPathExists = "/dev/tty1";
    # Start without a mouse or keyboard; the touch panel may come up later.
    environment.WLR_LIBINPUT_NO_DEVICES = "1";
    serviceConfig = {
      ExecCondition = displayConnected;
      ExecStart = "${lib.getExe pkgs.cage} -- ${klipperScreen}";
      User = user;
      IgnoreSIGPIPE = "no";
      UtmpIdentifier = "%n";
      UtmpMode = "user";
      # The compositor needs a virtual terminal and a login session.
      TTYPath = "/dev/tty1";
      TTYReset = "yes";
      TTYVHangup = "yes";
      TTYVTDisallocate = "yes";
      StandardInput = "tty-fail";
      StandardOutput = "journal";
      StandardError = "journal";
      PAMName = "cage";
      Restart = "on-failure";
      RestartSec = 5;
    };
    startLimitBurst = 4;
    startLimitIntervalSec = 100;
  };
  hardware.graphics.enable = true;

  systemd.tmpfiles.rules = [
    "C ${dataDir}/config/crowsnest.conf 0644 ${user} ${group} - ${crowsnestConf}"
    "d ${dataDir}/timelapse 0775 ${user} ${group} -"
    # The timelapse macros, read-only, where printer.cfg includes them from.
    "L+ ${dataDir}/config/timelapse.cfg - - - - ${timelapse}/share/moonraker-timelapse/timelapse.cfg"
  ];

  environment.systemPackages = [
    cameraStreamer
    pkgs.ustreamer
    pkgs.v4l-utils
    pkgs.ffmpeg-headless
  ];
}
