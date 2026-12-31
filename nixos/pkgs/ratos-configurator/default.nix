# The RatOS configurator (the Next.js app in src/ of this repository): the
# web UI at /configure and the server that generates the Klipper
# configuration from the printer description.
#
# Built as on the Raspberry Pi OS image (`pnpm install`, `pnpm run build`,
# then `next start`), but once, at build time, into the store. The printer
# gets no node_modules to repair and no build step on update.
{
  lib,
  stdenv,
  nodejs,
  pnpm,
  fetchPnpmDeps,
  pnpmConfigHook,
  cacert,
  src,
  # Hash of the dependencies named by src/pnpm-lock.yaml. Changes whenever the
  # lock file does; a build with the wrong value prints the right one.
  pnpmDepsHash,
}:

stdenv.mkDerivation (finalAttrs: {
  pname = "ratos-configurator";
  version = (lib.importJSON (src + "/package.json")).version;
  inherit src;

  nativeBuildInputs = [
    nodejs
    pnpm
    pnpmConfigHook
  ];

  pnpmDeps = fetchPnpmDeps {
    inherit (finalAttrs) pname version src;
    inherit pnpm;
    fetcherVersion = 5;
    hash = pnpmDepsHash;
  };

  env = {
    NEXT_TELEMETRY_DISABLED = "1";
    # `next build` downloads the Inter font (next/font/google), so this build
    # needs the network and is not sandbox-clean. See the README.
    NODE_EXTRA_CA_CERTS = "${cacert}/etc/ssl/certs/ca-bundle.crt";
  };

  buildPhase = ''
    runHook preBuild
    pnpm run build
    # The `ratos` command line tool, bundled into bin/ratos.mjs. Klipper
    # runs `ratos postprocess` on every print file.
    pnpm run build:cli
    runHook postBuild
  '';

  installPhase = ''
    runHook preInstall

    app=$out/lib/ratos-configurator
    mkdir -p $app $out/bin
    # Next's build cache is only useful for the next build.
    rm -rf build/cache
    cp -r . $app/

    cat > $out/bin/ratos-configurator <<EOF
    #!${stdenv.shell}
    cd $app
    exec ${lib.getExe nodejs} $app/node_modules/next/dist/bin/next start "\$@"
    EOF
    chmod +x $out/bin/ratos-configurator

    # The environment comes from whoever calls this (the NixOS module wraps
    # it); bin/ratos of the source tree goes through npm and expects an .env
    # file next to the app.
    cat > $out/bin/ratos-cli <<EOF
    #!${stdenv.shell}
    export RATOS_BIN_CWD="\''${RATOS_BIN_CWD:-\$PWD}"
    cd $app
    exec ${lib.getExe nodejs} $app/bin/ratos.mjs "\$@"
    EOF
    chmod +x $out/bin/ratos-cli

    runHook postInstall
  '';

  # node_modules is full of prebuilt binaries for other platforms and of
  # scripts with shebangs nobody runs; leave them alone.
  dontStrip = true;
  dontPatchELF = true;
  dontPatchShebangs = true;

  meta = {
    description = "RatOS configurator";
    homepage = "https://os.ratrig.com/";
    license = lib.licenses.gpl3Only;
    mainProgram = "ratos-configurator";
    platforms = lib.platforms.linux;
  };
})
