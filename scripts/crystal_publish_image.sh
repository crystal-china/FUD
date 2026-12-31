#!/usr/bin/env bash
set -euo pipefail

root=$(dirname -- "$(realpath -e "$0")")/..
cd "$root"

if (( $# > 1 )); then
    printf 'Usage: %s [VERSION]\n' "$0" >&2
    exit 2
fi

export IMAGE=${IMAGE:-ghcr.io/crystal-china/fud}
export VERSION=${1:-${VERSION:-latest}}
registry=${IMAGE%%/*}

if ! podman login --get-login "$registry" >/dev/null 2>&1; then
    printf 'Log in first: podman login %s\n' "$registry" >&2
    exit 1
fi

bash scripts/build_images.sh

printf '\n==> Publish %s:%s\n\n' "$IMAGE" "$VERSION"
podman manifest push --all "$IMAGE:$VERSION" "docker://$IMAGE:$VERSION"
printf '\nPublished %s:%s (linux/amd64, linux/arm64).\n' "$IMAGE" "$VERSION"
