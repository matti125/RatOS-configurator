# Klipper micro-controller firmware for every board RatOS supports, built from
# the same Kalico source as the host software.
#
# On the Raspberry Pi OS image the configurator compiles firmware on the
# printer, in the Kalico checkout, when the user asks to flash a board. Here
# there is no checkout and no compiler on the printer: every firmware is built
# with the system and the configurator hands out (or flashes) the result.
#
# Output, one directory per USB serial number a board can have:
#
#   $out/<serial>/klipper.bin (or .uf2, .elf.hex)   the firmware
#   $out/<serial>/config                            the .config it was built from
#   $out/<serial>/flash.env                         what flashing needs to know
#
# <serial> is the board id, and for toolboards also <id>-t0 and <id>-t1: the
# configurator gives a toolboard the serial number of the toolhead it is on,
# and the serial number is compiled in.
{
  lib,
  stdenv,
  linkFarm,
  python3,
  gcc-arm-embedded,
  src,
  version,
  # The `boards` directory of the RatOS configuration.
  boards,
  # Boards whose firmware cannot be built at present: id -> reason. They are
  # left out (the configurator then says it has no firmware for them); any
  # other board that fails to build fails the whole build.
  unbuildable ? { },
}:

let
  boardDirs = lib.filterAttrs (
    name: type: type == "directory" && builtins.pathExists (boards + "/${name}/firmware.config")
  ) (builtins.readDir boards);

  describe =
    name:
    let
      definition = lib.importJSON (boards + "/${name}/board-definition.json");
      config = builtins.readFile (boards + "/${name}/firmware.config");
      has = option: lib.hasInfix "\n${option}=y" ("\n" + config);
    in
    {
      inherit name;
      id = definition.id or name;
      isToolboard = definition.isToolboard or false;
      # The Pi itself is the klipper-mcu package; AVR needs another compiler,
      # which is not set up.
      skip =
        if unbuildable ? ${definition.id or name} then
          unbuildable.${definition.id or name}
        else if definition.isHost or false || has "CONFIG_MACH_LINUX" then
          "host"
        else if has "CONFIG_MACH_AVR" then
          "avr"
        else
          null;
    };

  all = map describe (builtins.attrNames boardDirs);
  buildable = builtins.filter (b: b.skip == null) all;

  serials = b: [ b.id ] ++ lib.optionals b.isToolboard [ "${b.id}-t0" "${b.id}-t1" ];

  mkBoard =
    b:
    stdenv.mkDerivation {
      pname = "ratos-mcu-firmware-${b.id}";
      inherit version src;

      nativeBuildInputs = [
        python3
        gcc-arm-embedded
      ];

      postPatch = ''
        patchShebangs scripts
        # No git checkout here: report the same version as the host software.
        echo "${version}" > klippy/.version
      '';

      dontConfigure = true;

      buildPhase = ''
        runHook preBuild
        for serial in ${lib.escapeShellArgs (serials b)}; do
          cp ${boards + "/${b.name}/firmware.config"} .config
          chmod u+w .config
          # What the configurator does before compiling on Raspberry Pi OS.
          sed -i "s|^CONFIG_USB_SERIAL_NUMBER=\".*\"|CONFIG_USB_SERIAL_NUMBER=\"$serial\"|" .config
          make olddefconfig
          # A firmware.config from before a Kconfig change silently turns into
          # the default machine: every machine option it sets must survive.
          tr -d '\r' < ${boards + "/${b.name}/firmware.config"} | grep '^CONFIG_MACH_[A-Za-z0-9_]*=y$' > wanted
          if ! lost=$(grep -vxFf .config wanted); then lost=; fi
          if [ -n "$lost" ]; then
            echo "Kalico dropped these options of firmware.config:"
            echo "$lost"
            exit 1
          fi
          make clean
          make -j$NIX_BUILD_CORES

          dest=$out/$serial
          mkdir -p $dest
          cp .config $dest/config
          cp out/klipper.dict $dest/
          found=
          for file in klipper.uf2 klipper.bin klipper.elf.hex; do
            if [ -f out/$file ]; then
              cp out/$file $dest/
              found=''${found:-$file}
            fi
          done
          [ -n "$found" ] || { echo "no firmware file in out/"; ls out; exit 1; }

          value() { sed -n "s|^$1=\"\{0,1\}\([^\"]*\)\"\{0,1\}$|\1|p" .config; }
          {
            echo "MCU=$(value CONFIG_MCU)"
            echo "FLASH_START=$(value CONFIG_FLASH_APPLICATION_ADDRESS)"
            echo "FILE=$found"
          } > $dest/flash.env
        done
        runHook postBuild
      '';

      dontInstall = true;
      dontFixup = true; # the output is firmware for another processor
    };

  perBoard = map (b: {
    board = b;
    drv = mkBoard b;
  }) buildable;
in
(linkFarm "ratos-mcu-firmware-${version}" (
  lib.concatMap (
    { board, drv }:
    map (serial: {
      name = serial;
      path = "${drv}/${serial}";
    }) (serials board)
  ) perBoard
)).overrideAttrs
  (old: {
    passthru = (old.passthru or { }) // {
      # Boards that have no firmware here, and why.
      skipped = map (b: { inherit (b) id skip; }) (builtins.filter (b: b.skip != null) all);
      boards = lib.listToAttrs (map ({ board, drv }: lib.nameValuePair board.id drv) perBoard);
    };
  })
