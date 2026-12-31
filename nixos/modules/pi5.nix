# Raspberry Pi 5 (BCM2712 + RP1).
{ nixos-raspberrypi, ... }:

{
  imports = with nixos-raspberrypi.nixosModules; [
    raspberry-pi-5.base # vendor kernel (linux_rpi5), firmware, config.txt, udev rules
  ];

  ratos.machine = "pi5";
  ratos.defaultHostName = "ratos-nix-pi5";

  hardware.raspberry-pi.config.all = {
    options = {
      # Ask for the full 1.6 A USB budget on a power supply that did not
      # negotiate 5 A. Same line as in the Raspberry Pi OS image. On the test
      # Pi 5 this alone was not enough to boot from a USB drive; the EEPROM
      # setting PSU_MAX_CURRENT=5000 is what makes that work (see README).
      usb_max_current_enable = {
        enable = true;
        value = true;
      };
    };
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
