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
#   nixos/build.sh release              build both images and compress them into
#                                       nixos/out/release/ with checksums (needs zstd)
#   nixos/build.sh cache [pi5|pi4]      put the systems' store paths into nixos/out/cache/
#                                       as a signed binary cache (static files to upload)
#
# Environment:
#   SSH_PUBKEY_FILE  public key(s) allowed to log in as `pi`
#                    (default: ~/.ssh/id_ed25519.pub). Read at build time and
#                    never copied into the repository.
#   NIX_CACHE_KEY_FILE  for `cache`: the secret key the cache is signed with. Mounted
#                    read-only into the build container, never copied.
#   ALLOW_DIRTY      set to 1 to let `release` and `cache` build from a working tree
#                    with uncommitted changes (test builds only)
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
  release) machines="pi5 pi4"; release=1 ;;
  cache)
    machines=""
    cache="${2:-pi5 pi4}"
    cache_key="${NIX_CACHE_KEY_FILE:?set NIX_CACHE_KEY_FILE to the secret key file the cache is signed with (make one with: nix key generate-secret --key-name NAME)}"
    [ -f "$cache_key" ] || { echo "No key file at $cache_key" >&2; exit 1; }
    ;;
  *) echo "usage: $0 [pi5|pi4|all|release|check|package NAME|system MACHINE|cache [MACHINES]]" >&2; exit 2 ;;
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

# When the source is from: the time of the commit, or now if there are changes
# on top of it. A printer refuses an update older than what it has.
changes=$(git -C "$here/.." status --porcelain 2>/dev/null || true)
if [ -n "$changes" ]; then
  # What gets published must be traceable to a commit, and two builds of one
  # changed tree would carry the same version.
  if [ -n "${release:-}${cache:-}" ] && [ -z "${ALLOW_DIRTY:-}" ]; then
    echo "The working tree has changes that are not committed:" >&2
    printf '%s\n' "$changes" | head -20 >&2
    echo "A release or cache is built from a commit. Commit the changes, or set ALLOW_DIRTY=1 for a test build." >&2
    exit 1
  fi
  source_date=$(date +%s)
else
  source_date=$(git -C "$here/.." log -1 --format=%ct 2>/dev/null || true)
fi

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
  ${cache_key:+-v "$cache_key":/run/ratos/cache-key:ro} \
  -e CACHE="${cache:-}" \
  -e MACHINES="$machines" -e PACKAGE="${package:-}" -e SYSTEM="${system:-}" \
  -e RATOS_VERSION="$(git -C "$here/.." describe --tags --always --dirty 2>/dev/null || true)" \
  -e RATOS_SOURCE_DATE="$source_date" \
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
[ -f /src/binary-cache.json ] && cp /src/binary-cache.json "$stage"/
[ -f /src/flake.lock ] && cp /src/flake.lock "$stage"/
cp /run/ratos/authorized_keys "$stage"/authorized_keys
# RatOS's Klipper configuration and, from its klippy/ directory, the Klipper
# extensions: configuration/ of this repository.
cp -r /run/ratos/configuration "$stage"/ratos-configuration
cp -r /run/ratos/configuration/klippy "$stage"/ratos-klippy
# What `git describe` says in the repository. The system has no checkout to ask.
[ -n "$RATOS_VERSION" ] && printf '%s\n' "$RATOS_VERSION" > "$stage"/ratos-version
[ -n "$RATOS_SOURCE_DATE" ] && printf '%s\n' "$RATOS_SOURCE_DATE" > "$stage"/ratos-source-date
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

if [ -n "$CACHE" ]; then
  # A binary cache as static files: every store path of the systems, signed.
  # A printer that trusts the key's public half downloads these instead of
  # building. The key is read where it is mounted and goes nowhere else.
  mkdir -p /out/cache
  for m in $CACHE; do
    echo "== building system $m"
    path=$(nix build "path:$stage#nixosConfigurations.$m.config.system.build.toplevel" --no-link --print-out-paths)
    echo "== copying $path to the cache"
    nix copy --to "file:///out/cache?compression=zstd&secret-key=/run/ratos/cache-key" "$path"
    # What `ratos-update` on a printer reads to learn the current system.
    echo "$path" > "/out/cache/system-$m"
  done
  chown -R "$HOST_UID:$HOST_GID" /out/cache 2>/dev/null || true
  echo "public key: $(nix key convert-secret-to-public < /run/ratos/cache-key)"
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

if [ -n "${release:-}" ]; then
  # What gets published: each image compressed, named after the RatOS version,
  # with its checksum next to it.
  version=$(git -C "$here/.." describe --tags --always --dirty 2>/dev/null | tr '/' '-')
  mkdir -p "$out/release"
  for m in $machines; do
    name="ratos-nixos-$m-$version.img.zst"
    echo "== compressing $name"
    # Level 19 with a long window: GitHub Releases takes files under 2 GiB,
    # and level 12 leaves these just over it. Any zstd unpacks it as usual.
    zstd -q -T0 -19 --long=27 -f "$out/ratos-nixos-$m.img" -o "$out/release/$name"
    (cd "$out/release" && shasum -a 256 "$name" > "$name.sha256")
  done
  ls -lh "$out/release"
elif [ -n "$machines" ]; then
  echo
  ls -lh "$out"/*.img
fi
