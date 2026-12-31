#!/usr/bin/env bash
# Publish what nixos/build.sh made: the binary cache to S3-compatible storage
# (Cloudflare R2), the release images to GitHub Releases.
#
#   nixos/publish.sh cache              upload nixos/out/cache/ to the bucket
#   nixos/publish.sh images TAG         upload nixos/out/release/ as a draft
#                                       GitHub release named TAG (needs gh)
#
# Environment for `cache`:
#   R2_BUCKET              the bucket's name
#   R2_ACCOUNT_ID          the Cloudflare account id, or instead
#   R2_ENDPOINT            the S3 endpoint URL (any S3-compatible storage)
#   AWS_ACCESS_KEY_ID      an R2 API token with write access to the bucket,
#   AWS_SECRET_ACCESS_KEY  as its S3 credentials. Taken from the environment
#                          and handed to the upload container; never written
#                          anywhere and never on a command line.
#   RCLONE_IMAGE           container image with rclone (default: rclone/rclone:1)
#
# Environment for `images`:
#   RELEASE_REPO           owner/name of the repository (default: the one gh
#                          finds for this checkout)
#
# Printers read the cache over plain HTTPS from the bucket's public address
# (its custom domain or r2.dev address), which is what goes into
# nixos/binary-cache.json as "url". Nothing here makes a bucket public.
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
out="$here/out"

case "${1:-}" in
  cache)
    cache="$out/cache"
    [ -f "$cache/nix-cache-info" ] || { echo "No cache in $cache. Run: nixos/build.sh cache" >&2; exit 1; }
    : "${R2_BUCKET:?set R2_BUCKET to the bucket name}"
    : "${AWS_ACCESS_KEY_ID:?set AWS_ACCESS_KEY_ID to the access key id of the R2 API token}"
    : "${AWS_SECRET_ACCESS_KEY:?set AWS_SECRET_ACCESS_KEY to the secret of the R2 API token}"
    endpoint="${R2_ENDPOINT:-https://${R2_ACCOUNT_ID:?set R2_ACCOUNT_ID or R2_ENDPOINT}.r2.cloudflarestorage.com}"
    export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY

    upload() {
      # $1: what to say; the rest: rclone filter and comparison flags.
      echo "== uploading $1"
      shift
      docker run --rm \
        ${DOCKER_NETWORK:+--network "$DOCKER_NETWORK"} \
        -v "$cache":/cache:ro \
        -e AWS_ACCESS_KEY_ID -e AWS_SECRET_ACCESS_KEY \
        -e RCLONE_CONFIG_CACHE_TYPE=s3 \
        -e RCLONE_CONFIG_CACHE_PROVIDER="${R2_PROVIDER:-Cloudflare}" \
        -e RCLONE_CONFIG_CACHE_ENV_AUTH=true \
        -e RCLONE_CONFIG_CACHE_ENDPOINT="$endpoint" \
        -e RCLONE_CONFIG_CACHE_REGION=auto \
        "${RCLONE_IMAGE:-rclone/rclone:1}" \
        copy /cache "cache:$R2_BUCKET" --s3-no-check-bucket --transfers 16 --stats-one-line --stats 30s "$@"
    }

    # Nothing is ever deleted, and the order matters: a printer must never be
    # told about something that is not there yet. First the archives (named
    # by their hash, so same name means same content), then the descriptions
    # that point at them, last the files that name the current systems.
    upload "archives" --include "/nar/**" --size-only
    upload "descriptions" --include "/*.narinfo" --include "/nix-cache-info" --checksum
    upload "current systems" --include "/system-*" --checksum
    echo "Uploaded. Now offered:"
    for f in "$cache"/system-*; do echo "  $(basename "$f"): $(cat "$f")"; done
    ;;

  images)
    tag="${2:?usage: $0 images TAG}"
    command -v gh > /dev/null || { echo "gh (the GitHub command line tool) is needed" >&2; exit 1; }
    files=()
    for f in "$out"/release/*.img.zst; do
      [ -e "$f" ] || { echo "No images in $out/release. Run: nixos/build.sh release" >&2; exit 1; }
      # GitHub refuses release files of 2 GiB or more.
      size=$(wc -c < "$f")
      if [ "$size" -ge 2147483648 ]; then
        echo "$(basename "$f") is $size bytes; GitHub Releases takes files under 2147483648." >&2
        exit 1
      fi
      files+=("$f" "$f.sha256")
    done
    # A draft: nobody sees it until it is published on GitHub.
    gh release create "$tag" "${files[@]}" --draft --title "$tag" \
      --notes "RatOS on NixOS images. Check the download against the .sha256 file, then write it with: zstd -dc IMAGE.img.zst | sudo dd of=/dev/DISK bs=4M" \
      ${RELEASE_REPO:+--repo "$RELEASE_REPO"}
    ;;

  *)
    sed -n '2,7p' "$0" | sed 's/^# \{0,1\}//'
    exit 2
    ;;
esac
