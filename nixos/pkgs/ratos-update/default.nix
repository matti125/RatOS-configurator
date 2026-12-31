# The program that updates a printer from the binary cache and rolls back.
# See ./ratos-update.sh.
{
  lib,
  runCommand,
  makeWrapper,
  bash,
  coreutils,
  gnused,
  curl,
  nix,
  systemd,
  # pi5 or pi4: which system of the cache this printer runs.
  machine,
  # URL of the binary cache, or null.
  cache ? null,
}:

runCommand "ratos-update"
  {
    nativeBuildInputs = [ makeWrapper ];
    meta = {
      description = "Updates RatOS on NixOS from a binary cache, with rollback";
      mainProgram = "ratos-update";
    };
  }
  ''
    mkdir -p $out/bin $out/libexec
    substitute ${./ratos-update.sh} $out/libexec/ratos-update.sh \
      --subst-var-by machine ${lib.escapeShellArg machine} \
      --subst-var-by cache ${lib.escapeShellArg (if cache == null then "" else lib.removeSuffix "/" cache)}
    ${bash}/bin/bash -n $out/libexec/ratos-update.sh
    makeWrapper ${bash}/bin/bash $out/bin/ratos-update \
      --add-flags $out/libexec/ratos-update.sh \
      --prefix PATH : ${
        lib.makeBinPath [
          coreutils
          gnused
          curl
          nix
          systemd
        ]
      }
  ''
