#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
if [[ "$(uname -sm)" != 'Darwin arm64' ]] || (( $(sw_vers -productVersion | cut -d. -f1) < 26 )); then
    echo "Today MD needs macOS 26 or newer on Apple silicon." >&2
    exit 1
fi

app="dist/Today MD.app"
mkdir -p .build dist
stage=$(mktemp -d .build/bundle.XXXXXX)
trap 'rm -rf "$stage"' EXIT
contents="$stage/Today MD.app/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
bash scripts/blood.sh build today.main -o "$contents/MacOS/TodayMD" "$@"
cp assets/Info.plist "$contents/"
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
