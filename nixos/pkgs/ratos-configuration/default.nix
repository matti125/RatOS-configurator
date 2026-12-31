# The RatOS Klipper configuration (macros, board, printer and hardware
# definitions, scripts): `configuration/` of this repository, as a store path.
#
# On the Raspberry Pi OS image this directory is a git checkout that
# `~/printer_data/config/RatOS` links to. Here the link points into the store,
# so the configuration is read-only and changes with the system, not with a
# `git pull` on the printer.
{
  lib,
  stdenvNoCC,
  bash,
  src,
}:

stdenvNoCC.mkDerivation {
  pname = "ratos-configuration";
  version = "0";
  inherit src;

  buildInputs = [ bash ];
  dontConfigure = true;
  dontBuild = true;

  installPhase = ''
    runHook preInstall
    cp -r . $out
    # The Klipper extensions are built into the Kalico package instead.
    rm -rf $out/klippy
    chmod +x $out/scripts/*.sh
    runHook postInstall
  '';

  # Scripts start with `#!/bin/bash` or `#!/usr/bin/env bash`; NixOS has
  # neither bash in /bin. fixupPhase's patchShebangs rewrites them.

  meta = {
    description = "RatOS Klipper configuration";
    homepage = "https://os.ratrig.com/";
    license = lib.licenses.gpl3Only;
  };
}
