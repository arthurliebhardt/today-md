#!/usr/bin/env bash
# Exercise publication offline. No credentials, real GitHub calls or signing.
set -euo pipefail
cd "$(dirname "$0")/.."
fixture=$(mktemp -d)
trap 'rm -rf "$fixture"' EXIT
export fixture
mkdir -p "$fixture"/{bin,public,apps/blood/{scripts,assets,dist/release},apps/macos/scripts}
cp scripts/publish.sh "$fixture/apps/blood/scripts/"
cp ../macos/scripts/release-metadata.py "$fixture/apps/macos/scripts/"
cp package.blood "$fixture/apps/blood/"
cp assets/Info.plist "$fixture/apps/blood/assets/"
cd "$fixture/apps/blood"
metadata=../macos/scripts/release-metadata.py
export TODAY_MD_EDITION=blood
RELEASE_TAG="blood-v$(python3 "$metadata" project-version --short)"
export RELEASE_TAG
build=$(python3 "$metadata" project-version --build)
zip="today-md-$RELEASE_TAG-macos.zip"
cat > ../macos/scripts/verify-sparkle-release.sh <<'EOF'
set -eu
[[ "$(cat "$1")" == signed && "$(cat "$2")" == archive && "$3" == "$RELEASE_TAG" ]]
EOF
cat > "$fixture/bin/gh" <<'EOF'
#!/bin/bash
set -eu
echo "$*" >> "$fixture/calls"
case "$1 $2" in
    'release view')
        if [[ -e "$fixture/live" ]]; then echo false
        else echo 'release not found' >&2; exit 1; fi ;;
    'release create') cp ./* "$fixture/public/" ;;
    'release download')
        if [[ "$3" == blood-feed ]]; then cp "$fixture/feed" "${!#}/appcast.xml"
        else cp "$fixture/public/"* "${!#}/"; fi ;;
    'release edit') touch "$fixture/live" ;;
    'api '*)
        if [[ -e "$fixture/outage" ]]; then echo 'HTTP 503' >&2; exit 1; fi
        if [[ -e "$fixture/feed" ]]; then echo '{"assets":[{"name":"appcast.xml"}]}'
        else echo '{"assets":[]}'; fi ;;
    'release upload') cp appcast.xml "$fixture/feed" ;;
    *) exit 99 ;;
esac
EOF
cat > "$fixture/bin/curl" <<'EOF'
#!/bin/bash
cp "$fixture/feed" "${!#}"
EOF
printf '%s\n' '#!/bin/bash' 'echo abc123' > "$fixture/bin/git"
chmod +x "$fixture/bin/"*
export PATH="$fixture/bin:$PATH"
(
    cd dist/release
    printf '{"tag":"%s","commit":"abc123","build":"%s"}\n' "$RELEASE_TAG" "$build" > release.json
    echo signed > appcast.xml
    echo archive > "$zip"
    shasum -a 256 "$zip" appcast.xml release.json > SHA256SUMS
)

[[ $(bash scripts/publish.sh --status) == new ]]
touch "$fixture/outage"
if bash scripts/publish.sh; then exit 1; fi
[[ -e "$fixture/live" && ! -e "$fixture/feed" ]]
rm "$fixture/outage"
mv dist/release dist/previous
[[ $(bash scripts/publish.sh --status) == published ]]
# A fresh runner has no local build. Reuse the public assets.
bash scripts/publish.sh
cmp "$fixture/feed" dist/previous/appcast.xml
bash scripts/publish.sh
[[ $(grep -c '^release create ' "$fixture/calls") == 1 ]]
[[ $(grep -c '^release edit ' "$fixture/calls") == 1 ]]
[[ $(grep -c '^release upload ' "$fixture/calls") == 1 ]]

# Never roll the feed back, even on a retry of an older workflow run.
python3 - "$fixture/feed" "$build" <<'PY'
import base64, pathlib, sys
xml = (f'<rss xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">'
       f'<channel><item><sparkle:version>{int(sys.argv[2])+1}</sparkle:version></item></channel></rss>')
signature = base64.b64encode(bytes(64)).decode()
pathlib.Path(sys.argv[1]).write_text(f'{xml}<!-- sparkle-signatures:\nedSignature: {signature}\nlength: {len(xml)}\n-->\n')
PY
if bash scripts/publish.sh; then exit 1; fi
rm "$fixture/feed"
echo broken > "$fixture/public/$zip"
if bash scripts/publish.sh; then exit 1; fi
[[ $(grep -c '^release upload ' "$fixture/calls") == 1 ]]
echo 'Publication recovery checks passed'
