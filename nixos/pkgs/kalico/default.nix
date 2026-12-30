# Kalico (the Klipper fork RatOS runs) as a package that fits
# `services.klipper.package`.
#
# Kalico cannot reuse the nixpkgs `klipper` derivation: that one installs the
# contents of klippy/ flat and compiles the C helper there, while Kalico's
# klippy.py imports `klippy` as a package from the parent directory. So the
# tree keeps its upstream shape here:
#
#   $out/lib/kalico/{klippy,docs,config,scripts}   what Moonraker calls klipper_path
#   $out/lib/scripts -> kalico/scripts             where nixpkgs' klipper-flash looks
#   $out/bin/klippy                                what the NixOS klipper service starts
{
  lib,
  stdenv,
  python3,
  # Kalico source tree (the flake input) and the string written to .version.
  src,
  version,
  # Files to add to klippy/extras and klippy/kinematics. The store is
  # read-only, so the extensions that the Raspberry Pi OS image symlinks into
  # the Kalico checkout at run time have to come in here instead; see
  # ./ratos-extensions.nix. They go into extras rather than Kalico's
  # klippy/plugins because they import their neighbours (`from . import probe`).
  extras ? [ ],
  kinematics ? [ ],
  extraPythonPackages ? ps: [ ],
}:

let
  # Versions come from nixpkgs, not from the pins in Kalico's pyproject.toml.
  pythonEnv = python3.withPackages (
    ps:
    with ps;
    [
      cffi
      greenlet
      jinja2
      markupsafe
      numpy
      pyserial
      python-can
      # Imported by resonance testing, load cell and INDX modules.
      matplotlib
      scipy
    ]
    ++ extraPythonPackages ps
  );
in
stdenv.mkDerivation {
  pname = "kalico";
  inherit version src;

  nativeBuildInputs = [ pythonEnv ];

  postPatch = ''
    # Kalico compiles its C helper on first start with `gcc -march=native`.
    # Here it is compiled once at build time, with the Nix compiler and
    # without host-specific flags: the build machine is not the Pi.
    substituteInPlace klippy/chelper/__init__.py \
      --replace-fail 'GCC_CMD = "gcc"' 'GCC_CMD = "${stdenv.cc.targetPrefix}cc"' \
      --replace-fail 'NATIVE_FLAGS = "-march=native -mtune=native"' 'NATIVE_FLAGS = ""'
  '';

  buildPhase = ''
    runHook preBuild

    # Added extensions. One that has the name of a module Kalico ships would
    # silently replace it, so that is an error.
    add_module() {
      local dest="klippy/$1/$(stripHash "$2")"
      if [ -e "$dest" ]; then
        echo "kalico: $dest already exists in the Kalico source" >&2
        exit 1
      fi
      cp --no-preserve=mode "$2" "$dest"
    }
    ${lib.concatMapStringsSep "\n" (p: "add_module extras ${p}") extras}
    ${lib.concatMapStringsSep "\n" (p: "add_module kinematics ${p}") kinematics}

    # There is no git checkout at run time; Kalico falls back to this file.
    echo "${version}" > klippy/.version

    python -c 'from klippy import chelper; chelper.get_ffi()'
    test -f klippy/chelper/c_helper.so

    # The store is read-only, so byte code has to be written now. Nix resets
    # file times afterwards, hence hash-based .pyc files that are not rechecked.
    python -m compileall -q --invalidation-mode unchecked-hash klippy

    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall

    mkdir -p $out/lib/kalico $out/bin
    cp -r klippy docs config scripts $out/lib/kalico/
    ln -s kalico/scripts $out/lib/scripts

    cat > $out/bin/klippy <<EOF
    #!${stdenv.shell}
    exec ${pythonEnv.interpreter} $out/lib/kalico/klippy/klippy.py "\$@"
    EOF
    cat > $out/bin/klipper-calibrate-shaper <<EOF
    #!${stdenv.shell}
    exec ${pythonEnv.interpreter} $out/lib/kalico/scripts/calibrate_shaper.py "\$@"
    EOF
    chmod +x $out/bin/klippy $out/bin/klipper-calibrate-shaper

    runHook postInstall
  '';

  # Fail the build if the installed copy would still try to compile at start-up.
  doInstallCheck = true;
  installCheckPhase = ''
    runHook preInstallCheck

    cd $out/lib/kalico
    python - <<'EOF'
    from klippy import chelper

    def no_build(cmd):
        raise SystemExit("installed Kalico wants to compile: " + cmd)

    chelper.do_build_code = no_build
    chelper.get_ffi()
    EOF
    $out/bin/klippy --help > /dev/null

    # Every added module must at least import, with Kalico's rewriting of
    # old-style imports (`import pins`) in place as it is at run time.
    python - <<'EOF'
    import importlib, pathlib
    from klippy import compat

    compat.install()
    added = {
        "extras": "${toString (map baseNameOf extras)}".split(),
        "kinematics": "${toString (map baseNameOf kinematics)}".split(),
    }
    for package, files in added.items():
        for name in files:
            path = pathlib.Path("klippy", package, name)
            assert path.exists(), path
            if path.suffix == ".py":  # data files are only checked for presence
                importlib.import_module(f"klippy.{package}.{path.stem}")
                print("imports:", path)
    EOF

    runHook postInstallCheck
  '';

  passthru = { inherit pythonEnv; };

  meta = {
    description = "Kalico 3D printer firmware host (Klipper fork)";
    homepage = "https://kalico.gg/";
    license = lib.licenses.gpl3Only;
    mainProgram = "klippy";
    platforms = lib.platforms.linux;
  };
}
