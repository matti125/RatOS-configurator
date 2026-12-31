# Klipper's micro-controller code built as a Linux process ("Linux host MCU",
# `klipper_mcu`), from the same Kalico source as the host software so the two
# always speak the same protocol version. It gives Klipper the Pi's own GPIO,
# SPI and I2C, and RatOS's initial configuration uses it as its only MCU.
{
  lib,
  stdenv,
  python3,
  src,
  version,
}:

stdenv.mkDerivation {
  pname = "klipper-mcu";
  inherit version src;

  nativeBuildInputs = [ python3 ];

  postPatch = ''
    patchShebangs scripts
    # No git checkout here: report the same version as the host software.
    echo "${version}" > klippy/.version
  '';

  configurePhase = ''
    runHook preConfigure
    cat > .config <<CFG
    CONFIG_MACH_LINUX=y
    CFG
    make olddefconfig
    grep -q '^CONFIG_MACH_LINUX=y' .config
    runHook postConfigure
  '';

  enableParallelBuilding = true;
  makeFlags = [ "V=1" ];

  installPhase = ''
    runHook preInstall
    install -D -m 0755 out/klipper.elf $out/bin/klipper_mcu
    install -D -m 0644 out/klipper.dict $out/share/klipper-mcu/klipper.dict
    install -D -m 0644 .config $out/share/klipper-mcu/config
    runHook postInstall
  '';

  meta = {
    description = "Klipper micro-controller code as a Linux process";
    license = lib.licenses.gpl3Only;
    mainProgram = "klipper_mcu";
    platforms = lib.platforms.linux;
  };
}
