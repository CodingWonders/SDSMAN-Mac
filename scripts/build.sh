#!/bin/bash
# Builds build/SDSMAN.app.   build.sh [debug|release]
# SIGN_IDENTITY names a certificate for codesign; without one the app is signed for this Mac only.
set -euo pipefail
cd "$(dirname "$0")/.."
. scripts/env.sh
configuration="${1:-release}"
swift build -c "$configuration" --product SDSMAN
binary="$(swift build -c "$configuration" --show-bin-path)/SDSMAN"

app=build/SDSMAN.app
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
cp "$binary" "$app/Contents/MacOS/"
cp Resources/Info.plist "$app/Contents/"
cp -R LICENSE Resources/language Resources/*.lproj "$app/Contents/Resources/"

icons="$(mktemp -d)/AppIcon.iconset"
mkdir "$icons"
for size in 16 32 128 256 512; do
    sips -z $size $size Resources/icon.png --out "$icons/icon_${size}x${size}.png" >/dev/null
    sips -z $((size * 2)) $((size * 2)) Resources/icon.png --out "$icons/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$icons" -o "$app/Contents/Resources/AppIcon.icns"
rm -rf "$(dirname "$icons")"

codesign --force --sign "${SIGN_IDENTITY:--}" ${SIGN_IDENTITY:+--options runtime --timestamp} "$app"
codesign --verify --strict "$app"
echo "$PWD/$app"
