#!/bin/bash
# Build the isolated guest's EventKit test helper. Never launch it here.
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build
stage=$(mktemp -d .build/CalendarFixture.XXXXXX)
app="$stage/CalendarFixture.app"
mkdir -p "$app/Contents/MacOS"
cat > "$app/Contents/Info.plist" <<'PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
<key>CFBundleExecutable</key><string>CalendarFixture</string>
<key>CFBundleName</key><string>Calendar Fixture</string>
<key>CFBundleIdentifier</key><string>com.today-md.guest-calendar-fixture</string>
<key>CFBundlePackageType</key><string>APPL</string>
<key>CFBundleVersion</key><string>1</string>
<key>LSUIElement</key><true/>
<key>NSCalendarsFullAccessUsageDescription</key><string>Create and verify one temporary On My Mac calendar in the isolated guest.</string>
</dict></plist>
PLIST
xcrun swiftc -swift-version 6 -target arm64-apple-macos26.0 "$PWD/tests/calendar-fixture.swift" -o "$app/Contents/MacOS/CalendarFixture"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
printf '%s\n' "$PWD/$app"
