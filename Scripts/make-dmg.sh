#!/bin/bash
#
# Packs a built Pinion.app into a disk image, the way Mac apps are shared: a
# window with the app and a link to Applications, on brand/dmg's background.
# The window is arranged by the Finder (macOS asks once whether Terminal may
# control it); without that, the image is made with the Finder's own layout.
#
#     Scripts/make-dmg.sh [path/to/Pinion.app] [output folder]
#
# By default, the Release build, into the Desktop.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
APP="${1:-$ROOT/build/Build/Products/Release/Pinion.app}"
OUT="${2:-$HOME/Desktop}"
if [ ! -d "$APP" ]; then
	echo "No app at $APP: build the Release configuration first." >&2
	exit 1
fi

VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist")"
VOLUME="Pinion $VERSION"
DMG="$OUT/Pinion-$VERSION.dmg"
WORK="$(mktemp -d)"
DEVICE=""

detach() {
	# The Finder can hold on to the volume for a moment after its window closes.
	for attempt in 1 2 3 4 5; do
		hdiutil detach -quiet "$1" && return 0
		sleep 2
	done
	hdiutil detach -quiet -force "$1"
}

cleanup() {
	if [ -n "$DEVICE" ]; then detach "$DEVICE" || true; fi
	rm -rf "$WORK"
}
trap cleanup EXIT

# What the window holds.
mkdir -p "$WORK/stage/.background"
ditto "$APP" "$WORK/stage/Pinion.app"
ln -s /Applications "$WORK/stage/Applications"
tiffutil -cathidpicheck "$ROOT/brand/dmg/background.png" "$ROOT/brand/dmg/background@2x.png" \
	-out "$WORK/stage/.background/background.tiff" >/dev/null

# Another volume of the same name would be the one the Finder arranges.
if [ -d "/Volumes/$VOLUME" ]; then detach "/Volumes/$VOLUME"; fi

hdiutil create -quiet -volname "$VOLUME" -srcfolder "$WORK/stage" -fs HFS+ -format UDRW -ov "$WORK/rw.dmg"
DEVICE="$(hdiutil attach -readwrite -noverify -noautoopen "$WORK/rw.dmg" | awk '/^\/dev\// {print $1; exit}')"

# The window: 660 by 400 points under its title bar, the app at the left,
# Applications at the right, where the background's arrow points.
if ! osascript <<EOF
tell application "Finder"
	tell disk "$VOLUME"
		open
		set current view of container window to icon view
		set toolbar visible of container window to false
		set statusbar visible of container window to false
		set the bounds of container window to {200, 120, 860, 548}
		set viewOptions to the icon view options of container window
		set arrangement of viewOptions to not arranged
		set icon size of viewOptions to 112
		set text size of viewOptions to 13
		set background picture of viewOptions to file ".background:background.tiff"
		set position of item "Pinion.app" of container window to {170, 190}
		set position of item "Applications" of container window to {490, 190}
		update without registering applications
		delay 1
		close
	end tell
end tell
EOF
then
	echo "The Finder couldn't arrange the window: the image has the Finder's own layout." >&2
fi

rm -rf "/Volumes/$VOLUME/.fseventsd"
sync
detach "$DEVICE"
DEVICE=""

rm -f "$DMG"
hdiutil convert -quiet "$WORK/rw.dmg" -format UDZO -imagekey zlib-level=9 -o "$DMG"
echo "$DMG"
shasum -a 256 "$DMG"
