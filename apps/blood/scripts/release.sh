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
    [[ "${GITHUB_REPOSITORY:-arthurliebhardt/today-md}" == arthurliebhardt/today-md ]] || {
        echo 'The Blood feed is configured for arthurliebhardt/today-md' >&2; exit 1; }
    [[ "$(git rev-parse HEAD)" == "$(git rev-parse "refs/tags/$RELEASE_TAG^{commit}")" ]] || {
        echo 'Check out the exact release tag before packaging' >&2; exit 1; }
else
    RELEASE_TAG="blood-v$version"
    SPARKLE_PUBLIC_ED_KEY=${SPARKLE_PUBLIC_ED_KEY:-$(python3 -c 'import base64; print(base64.b64encode(bytes(32)).decode())')}
fi
[[ ! -e "$output" ]] || { echo "$output already exists. Move it aside before a new release build." >&2; exit 1; }

work=$(mktemp -d "${RUNNER_TEMP:-${TMPDIR:-/tmp}}/today-md-blood.XXXXXX")
keychain="$work/signing.keychain-db"
stapler_with_retry() {
    local attempt status=1
    # CloudKit connection failures return 68. Other failures remain immediate.
    for attempt in 1 2 3; do
        if xcrun stapler "$@"; then
            return 0
        else
            status=$?
        fi
        [[ "$status" == 68 ]] || return "$status"
        if [[ "$attempt" -lt 3 ]]; then
            echo "Stapler $1 failed with status $status; retrying ($attempt/3)" >&2
            sleep "$((attempt * 5))"
        fi
    done
    return "$status"
}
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
trap 'exit 130' INT
trap 'exit 143' TERM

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
    # Fail before building if the imported private key cannot sign.
    cp /usr/bin/true "$work/signing-canary"
    codesign --force --sign "$identity" "${sign_options[@]}" --options runtime "$work/signing-canary"
fi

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

# Sign from the innermost helpers out, preserving Sparkle's own bundle identifiers.
for item in "$framework/Versions/B/Autoupdate" "$framework/Versions/B/Updater.app" "$framework"; do
    codesign --force --sign "$identity" ${sign_options[@]+"${sign_options[@]}"} \
        --options runtime --preserve-metadata=identifier,entitlements "$item"
done
codesign --force --sign "$identity" ${sign_options[@]+"${sign_options[@]}"} --options runtime \
    --entitlements assets/Release.entitlements "$app"
codesign --verify --deep --strict --verbose=2 "$app"
while IFS= read -r -d '' bundle; do
    codesign -dv --verbose=4 "$bundle" 2>&1 | python3 -c '
import os, sys
details = sys.stdin.read()
if "runtime" not in details:
    sys.exit("All executable bundles must enable the hardened runtime")
if not os.environ.get("TODAY_MD_REHEARSE"):
    if "TeamIdentifier=" + os.environ["MACOS_TEAM_ID"] not in details:
        sys.exit("All executable bundles must use the configured Developer ID team")'
done < <(find "$app" -depth \( -name '*.app' -o -name '*.framework' -o -name Autoupdate \) -print0)
codesign -d --entitlements :- "$app" 2>/dev/null | python3 -c '
import plistlib, sys
raw = sys.stdin.buffer.read()
if raw and plistlib.loads(raw).get("com.apple.security.get-task-allow", False):
    sys.exit("A release cannot carry the debugger entitlement")'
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
notary_status=0
xcrun notarytool submit "$work/notarization.zip" --key "$work/AuthKey.p8" --key-id "$ASC_KEY_ID" \
    --issuer "$ASC_ISSUER_ID" --wait --timeout 20m --output-format json > "$output/notarization.json" || notary_status=$?
notary_accepted=0
python3 - "$output/notarization.json" <<'PY' && notary_accepted=1
import json, sys
try:
    result = json.load(open(sys.argv[1]))
except (ValueError, OSError):
    sys.exit("Apple notarization did not return submission JSON; inspect the command error above")
if result.get("status") != "Accepted":
    sys.exit("Apple notarization was not Accepted: " + str(result))
print("Apple notarization accepted: " + result["id"])
PY
if [[ "$notary_status" != 0 || "$notary_accepted" != 1 ]]; then
    submission_id=$(python3 - "$output/notarization.json" <<'PY'
import json, sys
try:
    print(json.load(open(sys.argv[1])).get("id", ""))
except (ValueError, OSError):
    pass
PY
    )
    if [[ -n "$submission_id" ]]; then
        xcrun notarytool log "$submission_id" "$output/notarization-log.json" \
            --key "$work/AuthKey.p8" --key-id "$ASC_KEY_ID" --issuer "$ASC_ISSUER_ID" || true
    fi
    exit 1
fi
stapler_with_retry staple "$app"
stapler_with_retry validate "$app"
spctl --assess --type execute --verbose=2 "$app"

updates="$work/updates"
mkdir "$updates"
ditto -c -k --sequesterRsrc --keepParent "$app" "$updates/$zip"
# Keep earlier entries. Only HTTP 404 means the first Blood release has no feed yet.
if gh api repos/arthurliebhardt/today-md/releases/tags/blood-feed > "$work/feed.json" 2> "$work/feed-error"; then
    if python3 -c 'import json,sys; sys.exit(0 if any(a["name"]=="appcast.xml" for a in json.load(open(sys.argv[1])).get("assets",[])) else 1)' "$work/feed.json"; then
        gh release download blood-feed --repo arthurliebhardt/today-md --pattern appcast.xml --dir "$updates"
        printf '%s\n' "$sparkle_key" | "$work/Sparkle/bin/sign_update" --ed-key-file - --verify "$updates/appcast.xml"
        python3 "$shared/release-metadata.py" check-previous-build "$updates/appcast.xml" "$build"
    fi
elif ! grep -q 'HTTP 404' "$work/feed-error"; then
    cat "$work/feed-error" >&2
    exit 1
fi
gh api repos/arthurliebhardt/today-md/releases/generate-notes \
    -f tag_name="$RELEASE_TAG" -f target_commitish="$(git rev-parse HEAD)" \
    --jq .body > "$updates/${zip%.zip}.txt"
printf '%s\n' "$sparkle_key" | "$work/Sparkle/bin/generate_appcast" --ed-key-file - --maximum-deltas 0 --embed-release-notes \
    --download-url-prefix "https://github.com/arthurliebhardt/today-md/releases/download/$RELEASE_TAG/" \
    --link https://todaymd.app "$updates"
unset sparkle_key
cp "$updates/$zip" "$updates/appcast.xml" "$output/"
bash "$shared/verify-sparkle-release.sh" "$output/appcast.xml" "$output/$zip" "$RELEASE_TAG" "$build"
# Verify the actual packaged bytes, including framework symlinks and the stapled ticket.
mkdir "$work/unpacked"
ditto -x -k "$output/$zip" "$work/unpacked"
codesign --verify --deep --strict --verbose=2 "$work/unpacked/Today MD.app"
stapler_with_retry validate "$work/unpacked/Today MD.app"
spctl --assess --type execute --verbose=2 "$work/unpacked/Today MD.app"
python3 - "$output/release.json" "$RELEASE_TAG" "$build" "$(git rev-parse HEAD)" <<'PY'
import json, sys
with open(sys.argv[1], "w") as stream:
    json.dump({"tag": sys.argv[2], "build": sys.argv[3], "commit": sys.argv[4]}, stream, indent=2)
    stream.write("\n")
PY
(cd "$output" && shasum -a 256 "$zip" appcast.xml release.json > SHA256SUMS)
echo "Verified release files are ready in $output"
