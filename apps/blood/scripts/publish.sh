#!/usr/bin/env bash
# Publish a verified release or resume its feed update from the public assets.
set -euo pipefail
cd "$(dirname "${BASH_SOURCE[0]}")/.."
shared="$PWD/../macos/scripts"
export TODAY_MD_EDITION=blood
: "${RELEASE_TAG:?Set RELEASE_TAG}"
repo=arthurliebhardt/today-md
commit=$(git rev-parse HEAD)
version=$(python3 "$shared/release-metadata.py" project-version --short)
build=$(python3 "$shared/release-metadata.py" project-version --build)
[[ "$RELEASE_TAG" == "blood-v$version" && "$commit" == "$(git rev-parse "refs/tags/$RELEASE_TAG^{commit}")" ]] || {
    echo 'Check out the exact Blood release tag before publishing' >&2
    exit 1
}
zip="today-md-$RELEASE_TAG-macos.zip"
work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/today-md-publish.XXXXXX")
trap 'rm -rf "$work"' EXIT
state=new
if draft=$(gh release view "$RELEASE_TAG" --repo "$repo" --json isDraft --jq .isDraft 2> "$work/tag-error"); then
    [[ "$draft" == false ]] || { echo 'Inspect the existing draft before retrying' >&2; exit 1; }
    state=published
elif ! grep -q 'release not found' "$work/tag-error"; then
    cat "$work/tag-error" >&2
    exit 1
fi
if [[ "${1:-}" == --status ]]; then
    echo "$state"
    exit 0
fi

verify_release() (
    cd "$1"
    python3 - "$RELEASE_TAG" "$commit" "$build" <<'PY'
import json, sys
with open("release.json") as stream:
    release = json.load(stream)
if [release["tag"], release["commit"], str(release["build"])] != sys.argv[1:]:
    sys.exit("These files come from another tag, commit or build")
PY
    shasum -a 256 "$zip" appcast.xml release.json | cmp - SHA256SUMS
    bash "$shared/verify-sparkle-release.sh" appcast.xml "$zip" "$RELEASE_TAG" "$build"
)

if [[ "$state" == new ]]; then
    cd dist/release
    verify_release .
    gh release create "$RELEASE_TAG" --repo "$repo" --verify-tag --draft --latest=false --title "Today MD (Blood) ${RELEASE_TAG#blood-v}" \
        --notes "Unzip the download and move Today MD.app to Applications. It installs next to the Swift app and updates separately." \
        --generate-notes "$zip" release.json SHA256SUMS appcast.xml
fi
mkdir "$work/downloaded"
gh release download "$RELEASE_TAG" --repo "$repo" --dir "$work/downloaded"
verify_release "$work/downloaded"
if [[ "$state" == new ]]; then
    cmp SHA256SUMS "$work/downloaded/SHA256SUMS"
    gh release edit "$RELEASE_TAG" --repo "$repo" --draft=false --latest=false
fi

# On a retry, use the signed bytes already offered to users. A rebuild may
# have a different signature. Never replace a newer or divergent same-build feed.
cd "$work/downloaded"
if gh api "repos/$repo/releases/tags/blood-feed" > "$work/feed.json" 2> "$work/feed-error"; then
    has_feed=$(python3 -c 'import json,sys; print(any(a["name"]=="appcast.xml" for a in json.load(open(sys.argv[1]))["assets"]))' "$work/feed.json")
    if [[ "$has_feed" == True ]]; then
        gh release download blood-feed --repo "$repo" --pattern appcast.xml --dir "$work"
        if ! cmp -s appcast.xml "$work/appcast.xml"; then
            python3 "$shared/release-metadata.py" check-previous-build "$work/appcast.xml" "$build"
        fi
    fi
elif grep -q 'HTTP 404' "$work/feed-error"; then
    gh release create blood-feed --repo "$repo" --target "$commit" --prerelease --latest=false --title "Blood update feed" \
        --notes "The signed update feed for the Blood edition. Download the app from a blood-v release."
else
    cat "$work/feed-error" >&2
    exit 1
fi
if ! cmp -s appcast.xml "$work/appcast.xml"; then
    gh release upload blood-feed appcast.xml --repo "$repo" --clobber
fi
# Confirm the Blood feed URL serves the exact verified bytes.
feed_matches=0
for attempt in 1 2 3 4 5 6 7 8; do
    if curl --fail --silent --show-error --location \
        "https://github.com/$repo/releases/download/blood-feed/appcast.xml" \
        -o "$work/published-appcast.xml" && \
        cmp -s appcast.xml "$work/published-appcast.xml"; then
        feed_matches=1
        break
    fi
    echo "Waiting for the verified Blood feed (attempt $attempt of 8)"
    sleep 5
done
[[ "$feed_matches" == 1 ]] || { echo 'The Blood feed URL has not served the verified release yet' >&2; exit 1; }
echo "Published https://github.com/$repo/releases/tag/$RELEASE_TAG"
