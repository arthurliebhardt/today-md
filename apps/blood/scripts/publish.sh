#!/usr/bin/env bash
# Publish the files from release.sh, then move the Blood update feed to them.
# This never becomes GitHub's "latest" release. Swift apps update from that.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
shared="$PWD/../macos/scripts"
export TODAY_MD_EDITION=blood
: "${RELEASE_TAG:?Set RELEASE_TAG}"
repo=arthurliebhardt/today-md
commit=$(git rev-parse HEAD)
cd dist/release
python3 -c 'import json,sys; r=json.load(open("release.json")); sys.exit(None if [r["tag"],r["commit"]]==sys.argv[1:] else "These files come from another tag or commit")' "$RELEASE_TAG" "$commit"
shasum -a 256 -c SHA256SUMS
build=$(python3 -c 'import json; print(json.load(open("release.json"))["build"])')
zip="today-md-$RELEASE_TAG-macos.zip"
bash "$shared/verify-sparkle-release.sh" appcast.xml "$zip" "$RELEASE_TAG" "$build"
if gh release view "$RELEASE_TAG" --repo "$repo" >/dev/null 2>&1; then
    echo 'This release already exists. Published files are never replaced.' >&2
    exit 1
fi
work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/today-md-publish.XXXXXX")
trap 'rm -rf "$work"' EXIT
gh release create "$RELEASE_TAG" --repo "$repo" --verify-tag --draft --latest=false --title "Today MD (Blood) ${RELEASE_TAG#blood-v}" \
    --notes "Unzip the download and move Today MD.app to Applications. It installs next to the Swift app and updates separately." \
    "$zip" release.json SHA256SUMS appcast.xml
gh release download "$RELEASE_TAG" --repo "$repo" --dir "$work"
(cd "$work" && shasum -a 256 -c SHA256SUMS)
cmp SHA256SUMS "$work/SHA256SUMS"
gh release edit "$RELEASE_TAG" --repo "$repo" --draft=false --latest=false
# Installed apps see the new version only after its download is public.
if ! gh release view blood-feed --repo "$repo" >/dev/null 2>&1; then
    gh release create blood-feed --repo "$repo" --target "$commit" --prerelease --latest=false --title "Blood update feed" \
        --notes "The signed update feed for the Blood edition. Download the app from a blood-v release."
fi
gh release upload blood-feed appcast.xml --repo "$repo" --clobber
echo "Published https://github.com/$repo/releases/tag/$RELEASE_TAG"
