#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/.."

image=${IMAGE:-ghcr.io/crystal-china/fud}
version=${VERSION:-latest}
architectures=("$@")
if (( ${#architectures[@]} == 0 )); then
    architectures=(amd64 arm64)
fi

tags=()
for arch in "${architectures[@]}"; do
    case "$arch" in
        amd64|arm64) ;;
        *) printf 'Unsupported architecture: %s\n' "$arch" >&2; exit 2 ;;
    esac
    tag="$image:$version-$arch"
    printf '\n==> Building FUD for linux/%s\n' "$arch"
    podman build --platform "linux/$arch" --tag "$tag" -f Containerfile .
    tags+=("$tag")
done

manifest="$image:$version"
if podman manifest exists "$manifest"; then
    podman manifest rm "$manifest"
fi
podman manifest create "$manifest" "${tags[@]}"
printf '\nBuilt locally. Publish explicitly with:\n'
printf 'podman manifest push --all %q %q\n' "$manifest" "docker://$manifest"
