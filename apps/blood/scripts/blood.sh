#!/bin/bash
# Keep the compiler local to this checkout. Only unpack the pinned archive.
set -euo pipefail
cd "$(dirname "$0")/.."
version=0.0.25
sha=d480f13c805a11a829297fd5dcc9cb0cef71fbcbbacae87725dd3edaabdbe566
cache="$PWD/../../.build/toolchains"
tool="$cache/blood-$version"

fetch_compiler() {
    if [[ "$(uname -sm)" != 'Darwin arm64' ]]; then
        echo "Install Blood $version for your platform. Building the app requires an Apple silicon Mac." >&2
        exit 1
    fi
    mkdir -p "$cache"
    scratch=$(mktemp -d "$cache/.download.XXXXXX")
    trap 'rm -rf "$scratch"' EXIT
    local base="https://github.com/anomalyco/blood/releases/download/v$version"
    curl --fail --show-error --location --proto '=https' --retry 2 \
        "$base/blood-$version-macos-arm64.tar.gz" -o "$scratch/compiler.tar.gz"
    echo "$sha  $scratch/compiler.tar.gz" | shasum -a 256 -c - >&2
    mkdir "$scratch/blood-$version"
    tar xzf "$scratch/compiler.tar.gz" -C "$scratch/blood-$version"
    "$scratch/blood-$version/blood" --version >&2
    # Another build may have already published the same directory.
    mv -n "$scratch/blood-$version" "$cache/"
    rm -rf "$scratch"
    trap - EXIT
}

if [[ -x "$tool/blood" && -s "$tool/std-store/sysroot.k2" ]]; then
    compiler="$tool/blood"
elif command -v blood >/dev/null && [[ "$(BLOOD_TOOLCHAIN=local blood --version)" == "blood $version "* ]]; then
    compiler=$(command -v blood)
else
    fetch_compiler
    compiler="$tool/blood"
fi

if [[ "${1:-}" == --print-path ]]; then
    printf '%s\n' "$compiler"
else
    exec "$compiler" "$@"
fi
