#!/usr/bin/env bash
set -euo pipefail

root=$(dirname -- "$(realpath -e "$0")")/..
cd "$root"

image=${IMAGE:-ghcr.io/crystal-china/fud}
version=${VERSION:-latest}
architectures=("$@")

if (( ${#architectures[@]} == 0 )); then
    architectures=(amd64 arm64)
fi

for arch in "${architectures[@]}"; do
    case "$arch" in
        amd64|arm64) ;;
        *) printf 'Unsupported architecture: %s\n' "$arch" >&2; exit 2 ;;
    esac
done

command -v podman >/dev/null
command -v readelf >/dev/null

if [[ ! -f build_scripts/bin/crystal_build_amd64_binary ]]; then
    git submodule update --init build_scripts
fi

mkdir -p bin
tags=()

for arch in "${architectures[@]}"; do
    binary="bin/fud-$arch"
    tag="$image:$version-$arch"

    printf '\n==> %s: compile FUD with build_scripts\n\n' "$arch"
    bash "build_scripts/bin/crystal_build_${arch}_binary" \
        src/server.cr --release -Dwithout_openssl -o "$binary"

    printf '\n==> %s: package image with build_scripts\n\n' "$arch"
    bash build_scripts/bin/crystal_package_image "$binary" "$tag" \
        --label org.opencontainers.image.source=https://github.com/crystal-china/FUD \
        --label "org.opencontainers.image.version=$version"

    actual_arch=$(podman image inspect "$tag" --format '{{.Architecture}}')

    if [[ "$actual_arch" != "$arch" ]]; then
        printf 'Unexpected architecture for %s: %s\n' "$tag" "$actual_arch" >&2
        exit 1
    fi

    tags+=("$tag")
done

manifest="$image:$version"

printf '\n==> Assemble multi-architecture manifest: %s\n\n' "$manifest"

if podman manifest exists "$manifest"; then
    podman manifest rm "$manifest"
fi

podman manifest create "$manifest"

for tag in "${tags[@]}"; do
    podman manifest add "$manifest" "containers-storage:$tag"
done

printf '\nBuilt locally: %s. Nothing was pushed.\n' "$manifest"
