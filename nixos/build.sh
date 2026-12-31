#!/usr/bin/env bash
# Build the RatOS NixOS images on an Apple Silicon Mac (or any aarch64 Docker
# host). Nix runs natively for aarch64 inside a Linux container, so nothing is
# installed on the Mac and nothing is emulated.
#
#   nixos/build.sh [pi5|pi4|all]        build images into nixos/out/   (default: all)
#   nixos/build.sh check                evaluate both machines, build nothing
#   nixos/build.sh package NAME         build one package of the flake (kalico,
#                                       ratos-configurator, mcu-firmware, ratos-flash) and print its store path
#   nixos/build.sh system pi5|pi4       build the system without the image and print its
#                                       store path, for updating a running printer
#
# Environment:
#   SSH_PUBKEY_FILE  public key(s) allowed to log in as `pi`
#                    (default: ~/.ssh/id_ed25519.pub). Read at build time and
#                    never copied into the repository.
#   NIX_IMAGE        container image with Nix   (default: nixos/nix:2.36.1)
#   NIX_VOLUME       Docker volume holding /nix (default: ratos-nixos-store)
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
target="${1:-all}"
key="${SSH_PUBKEY_FILE:-$HOME/.ssh/id_ed25519.pub}"
nix_image="${NIX_IMAGE:-nixos/nix:2.36.1}"
nix_volume="${NIX_VOLUME:-ratos-nixos-store}"
out="$here/out"

case "$target" in
  all) machines="pi5 pi4" ;;
  pi5 | pi4) machines="$target" ;;
  check) machines="" ;;
  package) machines=""; package="${2:?package name}" ;;
  system) machines=""; system="${2:?machine name}" ;;
  *) echo "usage: $0 [pi5|pi4|all|check|package NAME|system MACHINE]" >&2; exit 2 ;;
esac

if [ ! -f "$key" ]; then
  echo "No public key at $key. Set SSH_PUBKEY_FILE to a public key file." >&2
  exit 1
fi
if grep -q "PRIVATE KEY" "$key"; then
  echo "$key is a private key. SSH_PUBKEY_FILE must be the .pub file." >&2
  exit 1
fi
if [ "$(docker info --format '{{.Architecture}}')" != "aarch64" ]; then
  echo "Docker is not running an aarch64 Linux; the images would have to be emulated or cross-built." >&2
  exit 1
fi

mkdir -p "$out"

# The flake is built from a staging copy inside the container: tracked files
# plus the public key. That keeps the key out of the working tree and keeps
# out/ (gigabytes) out of the flake source.
docker run --rm -i \
  -v "$nix_volume":/nix \
  -v "$here":/src \
  -v "$here/../configuration":/run/ratos/configuration:ro \
  -v "$here/../src":/run/ratos/configurator-src:ro \
  -v "$out":/out \
  -v "$key":/run/ratos/authorized_keys:ro \
  -e MACHINES="$machines" -e PACKAGE="${package:-}" -e SYSTEM="${system:-}" \
  -e RATOS_VERSION="$(git -C "$here/.." describe --tags --always --dirty 2>/dev/null || true)" \
  -e HOST_UID="$(id -u)" -e HOST_GID="$(id -g)" \
  "$nix_image" bash -s <<'CONTAINER'
set -euo pipefail
export NIX_CONFIG="experimental-features = nix-command flakes
extra-substituters = https://nixos-raspberrypi.cachix.org
extra-trusted-public-keys = nixos-raspberrypi.cachix.org-1:4iMO9LXa8BqhU+Rpg6LQKiGa2lsNh/j2oiYLNOQ5sPI=
max-jobs = auto"

stage=/tmp/flake
mkdir -p "$stage"
cp -r /src/flake.nix /src/modules /src/pkgs "$stage"/
[ -f /src/flake.lock ] && cp /src/flake.lock "$stage"/
cp /run/ratos/authorized_keys "$stage"/authorized_keys
# RatOS's Klipper configuration and, from its klippy/ directory, the Klipper
# extensions: configuration/ of this repository.
cp -r /run/ratos/configuration "$stage"/ratos-configuration
cp -r /run/ratos/configuration/klippy "$stage"/ratos-klippy
# What `git describe` says in the repository. The system has no checkout to ask.
[ -n "$RATOS_VERSION" ] && printf '%s\n' "$RATOS_VERSION" > "$stage"/ratos-version
# The configurator app, src/ of this repository, without what a local
# `pnpm install` or build leaves behind.
mkdir "$stage"/ratos-configurator-src
shopt -s dotglob
for f in /run/ratos/configurator-src/*; do
  case "$(basename "$f")" in
    node_modules | build | .next | coverage | .env.local) ;;
    *) cp -r "$f" "$stage"/ratos-configurator-src/ ;;
  esac
done
shopt -u dotglob

save_lock() {
  # A first build writes flake.lock; keep it so later builds are identical.
  if ! cmp -s "$stage/flake.lock" /src/flake.lock 2>/dev/null; then
    cp "$stage/flake.lock" /src/flake.lock
    chown "$HOST_UID:$HOST_GID" /src/flake.lock 2>/dev/null || true
    echo "flake.lock updated"
  fi
}

if [ -n "$PACKAGE" ]; then
  echo "== building package $PACKAGE"
  nix build -L --keep-going "path:$stage#packages.aarch64-linux.$PACKAGE" --no-link --print-out-paths
  exit 0
fi

if [ -n "$SYSTEM" ]; then
  # The system without the image around it, for updating a running printer.
  # Kept from garbage collection until the next one is built.
  echo "== building system $SYSTEM"
  nix build -L "path:$stage#nixosConfigurations.$SYSTEM.config.system.build.toplevel" \
    --out-link "/nix/var/nix/gcroots/ratos-system-$SYSTEM" --print-out-paths
  exit 0
fi

for m in pi5 pi4; do
  echo "== evaluating $m"
  nix eval --raw "path:$stage#nixosConfigurations.$m.config.system.build.toplevel.drvPath"
  echo
done
save_lock

for m in $MACHINES; do
  echo "== building $m"
  start=$(date +%s)
  nix build -L "path:$stage#images.$m" --out-link "/tmp/result-$m"
  img=$(echo /tmp/result-$m/sd-image/*.img)
  rm -f "/out/$(basename "$img")"
  cp --sparse=never "$img" /out/
  end=$(date +%s)
  f="/out/$(basename "$img")"
  chown "$HOST_UID:$HOST_GID" "$f" 2>/dev/null || true
  {
    echo "image:    $(basename "$img")"
    echo "built:    $(date -u +%Y-%m-%dT%H:%M:%SZ)"
    echo "seconds:  $((end - start))"
    echo "bytes:    $(stat -c %s "$f")"
    echo "sha256:   $(sha256sum "$f" | cut -d' ' -f1)"
  } | tee "/out/$m.build-info.txt"
  chown "$HOST_UID:$HOST_GID" "/out/$m.build-info.txt" 2>/dev/null || true
  # The store keeps the image and its root filesystem (about 10 GB together). Drop it, or the
  # Docker VM's disk fills up after a few builds. Dependencies stay cached.
  store_img=$(readlink -f "/tmp/result-$m")
  rm -f "/tmp/result-$m"
  nix store delete "$store_img" /nix/store/*-ext4-fs.img >/dev/null 2>&1 || true
done
CONTAINER

if [ -n "$machines" ]; then
  echo
  ls -lh "$out"/*.img
fi
