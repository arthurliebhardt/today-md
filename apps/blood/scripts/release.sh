#!/usr/bin/env bash
# Build, sign and notarize a release. Publishing is a separate step.
# TODAY_MD_REHEARSE=1 stops before anything that needs signing credentials.
set -euo pipefail
set +vx
umask 077
cd "$(dirname "${BASH_SOURCE[0]}")/.."
root=$(cd ../.. && pwd)
shared="$root/apps/macos/scripts"
output="$PWD/dist/release"
export TODAY_MD_EDITION=blood
rehearse=${TODAY_MD_REHEARSE:-}
version=$(python3 "$shared/release-metadata.py" project-version --short)
build=$(python3 "$shared/release-metadata.py" project-version --build)
if [[ -z "$rehearse" ]]; then
    python3 "$shared/release-metadata.py" check-inputs
    [[ "$(git rev-parse HEAD)" == "$(git rev-parse "refs/tags/$RELEASE_TAG^{commit}")" ]] || {
        echo 'Check out the exact release tag before packaging' >&2; exit 1; }
else
    RELEASE_TAG="blood-v$version"
    SPARKLE_PUBLIC_ED_KEY=${SPARKLE_PUBLIC_ED_KEY:-$(python3 -c 'import base64; print(base64.b64encode(bytes(32)).decode())')}
fi
[[ ! -e "$output" ]] || { echo "$output already exists. Move it aside before a new release build." >&2; exit 1; }

work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/today-md-blood.XXXXXX")
keychain="$work/signing.keychain-db"
cleanup() {
    local status=$?
    if [[ -f "$work/keychains.json" ]]; then
        python3 -c 'import json,subprocess,sys; subprocess.run(["security","list-keychains","-d","user","-s",*json.load(open(sys.argv[1]))],check=True)' "$work/keychains.json" || true
        security delete-keychain "$keychain" >/dev/null 2>&1 || true
    fi
    rm -rf "$work"
    exit "$status"
}
trap cleanup EXIT

# The same Sparkle release as the Swift app. The app isn't sandboxed, so it
# doesn't need the framework's XPC services.
sparkle_version=2.10.0
curl --fail --silent --show-error --location --retry 3 \
    "https://github.com/sparkle-project/Sparkle/releases/download/$sparkle_version/Sparkle-$sparkle_version.tar.xz" -o "$work/Sparkle.tar.xz"
printf '%s  %s\n' c2bf58aa8387266ac179357b1415d6f2635f044da8be41042af32425dae6da0c "$work/Sparkle.tar.xz" | shasum -a 256 -c -
mkdir "$work/Sparkle"
tar -xJf "$work/Sparkle.tar.xz" -C "$work/Sparkle"

bash scripts/build.sh --release
app="$work/Today MD.app"
ditto "dist/Today MD.app" "$app"
mkdir "$app/Contents/Frameworks"
ditto "$work/Sparkle/Sparkle.framework" "$app/Contents/Frameworks/Sparkle.framework"
framework="$app/Contents/Frameworks/Sparkle.framework"
rm -rf "$framework/XPCServices" "$framework/Versions/B/XPCServices"
python3 - "$app/Contents/Info.plist" "$SPARKLE_PUBLIC_ED_KEY" "$shared/release-metadata.py" <<'PY'
import importlib.util, plistlib, sys
spec = importlib.util.spec_from_file_location("metadata", sys.argv[3])
metadata = importlib.util.module_from_spec(spec)
spec.loader.exec_module(metadata)
with open(sys.argv[1], "rb") as stream:
    info = plistlib.load(stream)
info.update(SUFeedURL=metadata.FEED_URL, SUPublicEDKey=sys.argv[2], SURequireSignedFeed=True,
            SUVerifyUpdateBeforeExtraction=True, SUEnableSystemProfiling=False, SUAllowsAutomaticUpdates=False)
with open(sys.argv[1], "wb") as stream:
    plistlib.dump(info, stream)
PY

identity=-
sign_options=()
if [[ -z "$rehearse" ]]; then
    python3 - "$work" <<'PY'
import base64, os, pathlib, sys
directory = pathlib.Path(sys.argv[1])
(directory / "certificate.p12").write_bytes(base64.b64decode(os.environ["MACOS_SIGNING_P12"].strip(), validate=True))
(directory / "AuthKey.p8").write_text(os.environ["ASC_PRIVATE_KEY_P8"])
PY
    security list-keychains -d user | python3 -c 'import json,shlex,sys; json.dump(shlex.split(sys.stdin.read()),sys.stdout)' > "$work/keychains.json"
    password=$(python3 -c 'import secrets; print(secrets.token_urlsafe(32))')
    security create-keychain -p "$password" "$keychain"
    security set-keychain-settings -lut 21600 "$keychain"
    security unlock-keychain -p "$password" "$keychain"
    security import "$work/certificate.p12" -k "$keychain" -P "$MACOS_SIGNING_P12_PASSWORD" -T /usr/bin/codesign -T /usr/bin/security
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
    python3 -c 'import json,subprocess,sys; subprocess.run(["security","list-keychains","-d","user","-s",sys.argv[2],*json.load(open(sys.argv[1]))],check=True)' "$work/keychains.json" "$keychain"
    sparkle_key=$SPARKLE_PRIVATE_KEY
    unset MACOS_SIGNING_P12 MACOS_SIGNING_P12_PASSWORD ASC_PRIVATE_KEY_P8 SPARKLE_PRIVATE_KEY
    identity=$(security find-identity -v -p codesigning "$keychain" | python3 -c '
import os,re,sys
found = re.findall(r"([A-F0-9]{40}) \"Developer ID Application: [^\"]+ \(" + re.escape(os.environ["MACOS_TEAM_ID"]) + r"\)\"", sys.stdin.read())
if len(found) != 1:
    sys.exit("Import exactly one Developer ID Application certificate for MACOS_TEAM_ID")
print(found[0])')
    sign_options=(--keychain "$keychain" --timestamp)
fi
# Sign from the innermost helpers out.
for item in "$framework/Versions/B/Autoupdate" "$framework/Versions/B/Updater.app" "$framework"; do
    codesign --force --sign "$identity" ${sign_options[@]+"${sign_options[@]}"} --options runtime "$item"
done
codesign --force --sign "$identity" ${sign_options[@]+"${sign_options[@]}"} --options runtime \
    --entitlements assets/Release.entitlements "$app"
codesign --verify --deep --strict "$app"
# Newer versions of lipo accept one architecture at a time.
for arch in arm64 x86_64; do /usr/bin/lipo "$app/Contents/MacOS/TodayMD" -verify_arch "$arch"; done
[[ "$(SPARKLE_PUBLIC_ED_KEY="$SPARKLE_PUBLIC_ED_KEY" python3 "$shared/release-metadata.py" check-app "$app" "$RELEASE_TAG")" == "$build" ]]
zip="today-md-$RELEASE_TAG-macos.zip"
mkdir -p "$output"
if [[ -n "$rehearse" ]]; then
    ditto -c -k --sequesterRsrc --keepParent "$app" "$output/$zip"
    echo "Rehearsal complete, without a Developer ID signature or notarization: $output/$zip"
    exit 0
fi

ditto -c -k --sequesterRsrc --keepParent "$app" "$work/notarization.zip"
xcrun notarytool submit "$work/notarization.zip" --key "$work/AuthKey.p8" --key-id "$ASC_KEY_ID" \
    --issuer "$ASC_ISSUER_ID" --wait --timeout 20m --output-format json > "$output/notarization.json" || true
python3 -c 'import json,sys; r=json.load(open(sys.argv[1])); sys.exit(None if r.get("status")=="Accepted" else "Notarization was not accepted: " + str(r))' "$output/notarization.json"
xcrun stapler staple "$app"
xcrun stapler validate "$app"
spctl --assess --type execute --verbose=2 "$app"

updates="$work/updates"
mkdir "$updates"
ditto -c -k --sequesterRsrc --keepParent "$app" "$updates/$zip"
# Keep earlier entries. The first release has no feed yet.
if gh release view blood-feed --repo arthurliebhardt/today-md >/dev/null 2>&1; then
    gh release download blood-feed --repo arthurliebhardt/today-md --pattern appcast.xml --dir "$updates"
    printf '%s\n' "$sparkle_key" | "$work/Sparkle/bin/sign_update" --ed-key-file - --verify "$updates/appcast.xml"
    python3 "$shared/release-metadata.py" check-previous-build "$updates/appcast.xml" "$build"
fi
git log -1 --format='%B' "$RELEASE_TAG" > "$updates/${zip%.zip}.txt"
printf '%s\n' "$sparkle_key" | "$work/Sparkle/bin/generate_appcast" --ed-key-file - --maximum-deltas 0 --embed-release-notes \
    --download-url-prefix "https://github.com/arthurliebhardt/today-md/releases/download/$RELEASE_TAG/" \
    --link https://todaymd.app "$updates"
unset sparkle_key
cp "$updates/$zip" "$updates/appcast.xml" "$output/"
bash "$shared/verify-sparkle-release.sh" "$output/appcast.xml" "$output/$zip" "$RELEASE_TAG" "$build"
python3 - "$output/release.json" "$RELEASE_TAG" "$build" "$(git rev-parse HEAD)" <<'PY'
import json, sys
with open(sys.argv[1], "w") as stream:
    json.dump({"tag": sys.argv[2], "build": sys.argv[3], "commit": sys.argv[4]}, stream, indent=2)
PY
(cd "$output" && shasum -a 256 "$zip" appcast.xml release.json > SHA256SUMS)
echo "Verified release files are ready in $output"
