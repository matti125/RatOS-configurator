# The program that flashes MCU firmware, and the pieces of Kalico it uses:
# scripts/flash_usb.py and the helper it calls for RP2040 boards. See
# ./ratos-flash.sh.
{
  lib,
  stdenv,
  runCommand,
  makeWrapper,
  bash,
  pkg-config,
  libusb1,
  coreutils,
  gnugrep,
  usbutils,
  dfu-util,
  systemd,
  python3,
  # Kalico source tree and the firmware set from ../mcu-firmware.
  src,
  version,
  firmware,
}:

let
  # Kalico's flash_usb.py with lib/rp2040_flash built, laid out the way the
  # script expects to find it from the top of a Kalico checkout.
  tools = stdenv.mkDerivation {
    pname = "kalico-flash-tools";
    inherit version src;
    nativeBuildInputs = [ pkg-config ];
    buildInputs = [ libusb1 ];
    dontConfigure = true;
    buildPhase = ''
      runHook preBuild
      make -C lib/rp2040_flash CC=$CC rp2040_flash
      runHook postBuild
    '';
    installPhase = ''
      runHook preInstall
      install -D -m 0644 scripts/flash_usb.py $out/scripts/flash_usb.py
      install -D -m 0755 lib/rp2040_flash/rp2040_flash $out/lib/rp2040_flash/rp2040_flash
      runHook postInstall
    '';
  };
in
runCommand "ratos-flash-${version}"
  {
    nativeBuildInputs = [ makeWrapper ];
    passthru = { inherit tools; };
    meta = {
      description = "Flashes MCU firmware built with the system (RatOS on NixOS)";
      license = lib.licenses.gpl3Only;
      mainProgram = "ratos-flash";
    };
  }
  ''
    mkdir -p $out/bin $out/libexec
    substitute ${./ratos-flash.sh} $out/libexec/ratos-flash.sh \
      --subst-var-by firmware ${firmware} \
      --subst-var-by tools ${tools} \
      --subst-var-by python ${python3}/bin/python3
    ${bash}/bin/bash -n $out/libexec/ratos-flash.sh
    makeWrapper ${bash}/bin/bash $out/bin/ratos-flash \
      --add-flags $out/libexec/ratos-flash.sh \
      --set PATH ${
        lib.makeBinPath [
          coreutils
          gnugrep
          usbutils
          dfu-util
          systemd
        ]
      }
  ''
