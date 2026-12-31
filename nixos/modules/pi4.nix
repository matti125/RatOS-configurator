# Raspberry Pi 4 Model B (BCM2711).
{ nixos-raspberrypi, ... }:

{
  imports = with nixos-raspberrypi.nixosModules; [
    raspberry-pi-4.base # vendor kernel (linux_rpi4), firmware, config.txt, udev rules
  ];

  ratos.machine = "pi4";
  ratos.defaultHostName = "ratos-nix-pi4";

  hardware.raspberry-pi.config.all = {
    # What the Raspberry Pi OS image turns on for printer hardware.
    base-dt-params = {
      spi = {
        enable = true;
        value = "on";
      };
      i2c_arm = {
        enable = true;
        value = "on";
      };
    };
  };
}
