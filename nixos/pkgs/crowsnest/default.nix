# crowsnest: reads crowsnest.conf and starts one streamer per [cam] section.
# The configurator writes that file (the VAOC camera) and restarts the service.
# Not in nixpkgs. It needs nothing beyond Python's standard library; the
# streamers it starts are found on PATH (modules/peripherals.nix).
{
  lib,
  stdenvNoCC,
  fetchFromGitHub,
  python3,
  makeWrapper,
}:

stdenvNoCC.mkDerivation {
  pname = "crowsnest";
  version = "5-unstable-2026-10-04";

  src = fetchFromGitHub {
    owner = "mainsail-crew";
    repo = "crowsnest";
    rev = "13d772b1ebd43bc872b5a676c2391d181634ae6d";
    hash = "sha256-4j3OsVDl1OAhiwRUHzsjwpe0Gmmr47mkpX3vrUS9OqY=";
  };

  nativeBuildInputs = [ makeWrapper ];

  # It asks git for its version, and there is no checkout here.
  postPatch = ''
    substituteInPlace crowsnest/logging_helper.py \
      --replace-fail 'command = "git describe --always --tags"' 'command = "echo 13d772b"'
  '';

  installPhase = ''
    runHook preInstall
    mkdir -p $out/lib $out/share/crowsnest/resources $out/bin
    cp -r crowsnest $out/lib/crowsnest
    # ustreamer is started with the page in "resources/ustreamer-www",
    # relative to the service's working directory, $out/share/crowsnest.
    cp resources/crowsnest.conf $out/share/crowsnest/resources/crowsnest.conf
    cp -r resources/ustreamer-www $out/share/crowsnest/resources/ustreamer-www
    makeWrapper ${python3}/bin/python3 $out/bin/crowsnest \
      --set PYTHONPATH $out/lib \
      --add-flags "-m crowsnest"
    runHook postInstall
  '';

  meta = {
    description = "Webcam service that runs the streamers named in crowsnest.conf";
    homepage = "https://github.com/mainsail-crew/crowsnest";
    license = lib.licenses.gpl3Only;
    mainProgram = "crowsnest";
  };
}
