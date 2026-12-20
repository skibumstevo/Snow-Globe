#!/bin/bash
# Make the disk image from the built app: build/Snow Globe.dmg, holding the
# app and a link to /Applications, and, hidden, the window's background
# picture (.background/background.tiff) and the Finder's record of how the
# window looks (.DS_Store). Run after scripts/build.sh.
#
#   ./scripts/package.sh
#
# The picture and the record are kept in scripts/disk-image/; the picture is
# drawn by scripts/draw-disk-image-background.py and the record written by
# scripts/make-disk-image-window.py. The license is inside the
# app and inside its screen saver. An image already at build/Snow Globe.dmg is
# replaced. The image is made in a folder inside build/, which is removed
# afterwards.
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
app="$project_dir/build/Build/Products/Release/Snow Globe.app"
image="$project_dir/build/Snow Globe.dmg"
stage="$project_dir/build/dmg"

# A build that fails can leave an empty app behind; only a signed one is whole.
if ! codesign --verify --deep --strict "$app" 2>/dev/null; then
  echo "package: there is no finished, signed app at $app. Run scripts/build.sh first." >&2
  exit 1
fi

rm -rf "$stage" "$image"
trap 'rm -rf "$stage"' EXIT
mkdir "$stage"
ditto "$app" "$stage/Snow Globe.app"
ln -s /Applications "$stage/Applications"
mkdir "$stage/.background"
cp "$project_dir/scripts/disk-image/background.tiff" "$stage/.background/background.tiff"
cp "$project_dir/scripts/disk-image/DS_Store" "$stage/.DS_Store"
# hdiutil warns that this form is deprecated; it still makes the image.
hdiutil create -volname "Snow Globe" -srcfolder "$stage" -format UDZO -fs HFS+ "$image"
hdiutil verify "$image"
echo "Packaged: $image"
