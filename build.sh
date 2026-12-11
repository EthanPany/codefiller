#!/bin/bash
# Builds CodeFiller.app next to this script. Needs Xcode command line tools.
set -euo pipefail
cd "$(dirname "$0")"

APP=CodeFiller.app
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp icon/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"

# Universal binary: Apple silicon + Intel.
VERSION="${VERSION:-1.0.0}"
TMP=$(mktemp -d)
trap 'rm -rf "$TMP"' EXIT
for arch in arm64 x86_64; do
  swiftc -O -swift-version 5 -target "$arch-apple-macos14" main.swift -o "$TMP/CodeFiller-$arch"
done
lipo -create "$TMP"/CodeFiller-* -output "$APP/Contents/MacOS/CodeFiller"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleIdentifier</key><string>local.codefiller</string>
  <key>CFBundleName</key><string>CodeFiller</string>
  <key>CFBundleExecutable</key><string>CodeFiller</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>LSUIElement</key><true/>
</dict>
</plist>
PLIST

# Sign with a stable local certificate so macOS keeps the Screen Recording and
# Accessibility permissions across rebuilds. Falls back to ad hoc.
ID="CodeFiller Local Signing"
if security find-identity -p codesigning | grep -q "$ID"; then
  codesign --force --sign "$ID" --identifier local.codefiller \
    -r='designated => identifier "local.codefiller" and certificate leaf = H"'"$(security find-certificate -c "$ID" -Z | awk '/SHA-1/{print $3}')"'"' \
    "$APP"
else
  echo "warning: no '$ID' certificate, using ad hoc signing (permissions reset on every rebuild)"
  codesign --force --sign - --identifier local.codefiller "$APP"
fi
echo "Built $(pwd)/$APP"
