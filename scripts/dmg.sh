#!/bin/bash
# Puts build/SDSMAN.app into a disk image with the usual window for dragging it to Applications.   dmg.sh [file.dmg]
set -euo pipefail
cd "$(dirname "$0")/.."
app=build/SDSMAN.app name="SDS Manager"
[ -d "$app" ] || { echo "error: run scripts/build.sh first"; exit 1; }
version="$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")"
volume="$(plutil -extract CFBundleName raw "$app/Contents/Info.plist") $version" # the title of the window; Finder remembers the layout by this name
target="${1:-build/$name $version.dmg}"

work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# This way needs no writable disk image. hdiutil refuses some copies with "Operation not permitted", depending on the
# file numbers they were given, and then always refuses them. So each try has a new copy, and the old ones stay until
# the end to keep their numbers taken.
for try in 1 2 3 4 5 6 7 8 9 10; do
    files="$work/files$try"
    mkdir -p "$files/.background"
    ditto "$app" "$files/$name.app"
    ln -s /Applications "$files/Applications"
    cp scripts/dmg/background.tiff "$files/.background/"
    cp "$app/Contents/Resources/AppIcon.icns" "$files/.VolumeIcon.icns"
    /usr/bin/python3 -I scripts/dmg/layout.py reserve "$files/.DS_Store"
    rm -f "$work/raw.dmg"
    # The open folder asks Finder to show the window when the image is opened.
    hdiutil makehybrid -quiet -hfs -hfs-volume-name "$volume" -hfs-openfolder "$files" -o "$work/raw.dmg" "$files" && break
    [ $try -lt 10 ] || { echo "error: hdiutil could not make the image"; exit 1; }
done
/usr/bin/python3 -I scripts/dmg/layout.py write "$work/raw.dmg" "$volume" "$name.app"

hdiutil convert -quiet "$work/raw.dmg" -format UDZO -o "$work/done.dmg"
hdiutil verify -quiet "$work/done.dmg"
mv -f "$work/done.dmg" "$target"
echo "$target"
