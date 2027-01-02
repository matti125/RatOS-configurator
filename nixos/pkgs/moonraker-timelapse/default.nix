# moonraker-timelapse: the Moonraker component and the Klipper macros that
# go with it. On the Raspberry Pi OS image it is a git checkout whose
# component is linked into Moonraker. Not in nixpkgs.
{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
}:

stdenvNoCC.mkDerivation {
  pname = "moonraker-timelapse";
  version = "0-unstable-2026";

  src = fetchFromGitHub {
    owner = "mainsail-crew";
    repo = "moonraker-timelapse";
    rev = "c7fff11e542b95e0e15b8bb1443cea8159ac0274";
    hash = "sha256-ZYSeSn3OTManyTbNOnCfhormjFMgomNk3VXOVqBr9zg=";
  };

  installPhase = ''
    runHook preInstall
    install -D -m 0644 component/timelapse.py $out/share/moonraker-timelapse/timelapse.py
    install -D -m 0644 klipper_macro/timelapse.cfg $out/share/moonraker-timelapse/timelapse.cfg
    runHook postInstall
  '';

  meta = {
    description = "Timelapse component for Moonraker, with its Klipper macros";
    homepage = "https://github.com/mainsail-crew/moonraker-timelapse";
    license = lib.licenses.gpl3Only;
  };
}
