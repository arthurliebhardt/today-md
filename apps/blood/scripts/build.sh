#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# The app runs on Apple silicon and Intel Macs. Building it needs the pinned
# Apple silicon compiler and an SDK that knows about Liquid Glass.
if [[ "$(uname -sm)" != 'Darwin arm64' ]] || (( $(xcrun --sdk macosx --show-sdk-version | cut -d. -f1) < 26 )); then
    echo "Building Today MD needs an Apple silicon Mac with the macOS 26 SDK or newer." >&2
    exit 1
fi

app="dist/Today MD.app"
mkdir -p .build dist
stage=$(mktemp -d .build/bundle.XXXXXX)
trap 'rm -rf "$stage"' EXIT
contents="$stage/Today MD.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp assets/Info.plist "$contents/"
export MACOSX_DEPLOYMENT_TARGET
MACOSX_DEPLOYMENT_TARGET=$(plutil -extract LSMinimumSystemVersion raw assets/Info.plist)
bash scripts/blood.sh --print-path >/dev/null
# Separate stores let both slices compile at the same time.
slices=() jobs=()
for arch in ${TODAY_MD_ARCHS:-arm64 x64}; do
    bash scripts/blood.sh --db "$PWD/.build/store-$arch" build today.main --target "macos-$arch" -o "$stage/TodayMD-$arch" "$@" &
    jobs+=($!)
    slices+=("$stage/TodayMD-$arch")
done
for job in "${jobs[@]}"; do wait "$job"; done
/usr/bin/lipo -create "${slices[@]}" -output "$contents/MacOS/TodayMD"
cp assets/Daybreak.png assets/BlueHour.png "$contents/Resources/"
if [[ ! -f .build/AppIcon.icns || assets/AppIcon.svg -nt .build/AppIcon.icns ]]; then
    icons="$stage/TodayMD.iconset"
    mkdir "$icons"
    sips -s format png assets/AppIcon.svg --out "$stage/icon.png" >/dev/null
    for px in 16 32 128 256 512; do
        sips -Z "$px" "$stage/icon.png" --out "$icons/icon_${px}x${px}.png" >/dev/null
        sips -Z "$((px * 2))" "$stage/icon.png" --out "$icons/icon_${px}x${px}@2x.png" >/dev/null
    done
    iconutil -c icns "$icons" -o .build/AppIcon.icns
fi
cp .build/AppIcon.icns "$contents/Resources/"
codesign --force --sign - "$stage/Today MD.app"
codesign --verify --strict "$stage/Today MD.app"
ditto -c -k --keepParent "$stage/Today MD.app" "$stage/Today-MD-Blood.zip"
if [[ -e "$app" ]]; then mv "$app" "$stage/previous.app"; fi
mv "$stage/Today MD.app" "$app"
mv "$stage/Today-MD-Blood.zip" dist/Today-MD-Blood.zip
printf '%s\n' "$PWD/$app" "$PWD/dist/Today-MD-Blood.zip"
