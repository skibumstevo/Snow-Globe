#!/bin/bash
# Add a release to the list of updates that the app reads (appcast.xml at
# the top of the repository), with Sparkle's generate_appcast, and check the
# result the way the app will.
#
#   ./scripts/update-feed.sh "build/Snow Globe.dmg" [options for generate_appcast]
#
# It takes a finished release image, as scripts/release.sh makes it, and
# needs:
#   - release-notes/VERSION.md, a few lines of Markdown for the person who is
#     offered the update; VERSION is the app's version (1.2.0, not its build
#     number);
#   - Sparkle's tools, which come with the Sparkle package under
#     build/SourcePackages once scripts/build.sh has run;
#   - the private update key. generate_appcast reads it from the login
#     keychain, from the item "Private key for signing Sparkle updates" that
#     Sparkle's generate_keys made, and macOS may ask whether
#     generate_appcast may use it. Further options are passed on to
#     generate_appcast, so "--ed-key-file FILE" signs with a key kept in a
#     file instead.
#
# generate_appcast is run in build/update-feed/, which holds only this
# release. It mounts the image itself, out of the Finder's sight, keeps a
# copy of the app in ~/Library/Caches/Sparkle_generate_appcast, signs the
# image and the list with the update key, embeds the release notes in the
# new item and keeps every earlier item; it makes no delta updates.
#
# The result is then checked, one line each, "ok: ..." or "FAULT: ..."
# (update-feed.swift): the new item names this version, build, length and
# address; the list names the app's bundle identifier; the image's signature
# and the list's own hold under the public key inside the image's app
# (SUPublicEDKey); the build is higher than every earlier one; every earlier
# item is still there, unchanged. The image is then left at
# build/Snow-Globe-VERSION.dmg, and the same bytes at build/Snow-Globe.dmg;
# the last check is that the two are the same. Both are attached to the
# GitHub release VERSION: the list of updates downloads the first, whose
# address names the version, and the project's page links to the second,
# whose name never changes, at .../releases/latest/download/Snow-Globe.dmg.
# Only if nothing is wrong does the result replace appcast.xml, in the
# working tree, where it is not committed. On a fault the script exits 1 and
# appcast.xml stays as it was. It uploads nothing.
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_dir"

# Where this fork's releases are downloaded from, and its page. Whoever
# releases their own copy changes these two together with SUFeedURL in
# Examples/SnowGlobeDemo/Info.plist, the address of their appcast.xml.
download_prefix="https://github.com/skibumstevo/Snow-Globe/releases/download"
project_page="https://github.com/skibumstevo/Snow-Globe"

if [ $# -lt 1 ] || [[ "$1" == -* ]]; then
  echo "usage: $0 IMAGE [options for generate_appcast]   (for example \"build/Snow Globe.dmg\")" >&2
  exit 2
fi
image="$1"
shift
if [ ! -f "$image" ]; then
  echo "update-feed: there is no file at $image" >&2
  exit 2
fi

generate_appcast="$project_dir/build/SourcePackages/artifacts/sparkle/Sparkle/bin/generate_appcast"
if [ ! -x "$generate_appcast" ]; then
  echo "update-feed: Sparkle's generate_appcast is not at $generate_appcast." >&2
  echo "It comes with the Sparkle package, which scripts/build.sh fetches; run that first." >&2
  exit 1
fi

# What the app inside the image says about itself. The image is mounted
# read-only, out of the Finder's sight, and unmounted again.
work="$(mktemp -d "${TMPDIR:-/tmp}/update-feed.XXXXXX")"
mnt="$work/mount"
mkdir "$mnt"
mounted=no
finish() {
  if [ "$mounted" = yes ]; then
    hdiutil detach "$mnt" -quiet 2>/dev/null || hdiutil detach "$mnt" -force -quiet 2>/dev/null \
      || echo "update-feed: could not unmount $mnt; unmount it with: hdiutil detach -force \"$mnt\"" >&2
  fi
  rm -f "$work/log.txt"
  rmdir "$mnt" "$work" 2>/dev/null || true
}
trap finish EXIT

if ! hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mnt" "$image" >"$work/log.txt" 2>&1; then
  echo "update-feed: the image $image could not be mounted:" >&2
  tail -n 8 "$work/log.txt" | sed 's/^/    /' >&2
  exit 1
fi
mounted=yes
info="$mnt/Snow Globe.app/Contents/Info.plist"
if [ ! -f "$info" ]; then
  echo "update-feed: the image $image holds no Snow Globe.app." >&2
  exit 1
fi
read_info() { /usr/libexec/PlistBuddy -c "Print $1" "$info" 2>/dev/null || true; }
version="$(read_info CFBundleShortVersionString)"
build="$(read_info CFBundleVersion)"
bundle_id="$(read_info CFBundleIdentifier)"
public_key="$(read_info SUPublicEDKey)"
hdiutil detach "$mnt" -quiet
mounted=no

if [ -z "$version" ] || [ -z "$build" ]; then
  echo "update-feed: the app in $image has no version or no build number; a release is built with MARKETING_VERSION and CURRENT_PROJECT_VERSION." >&2
  exit 1
fi
if [ -z "$public_key" ]; then
  echo "update-feed: the app in $image has no public update key (SUPublicEDKey in Examples/SnowGlobeDemo/Info.plist)," >&2
  echo "so it could check no update it is offered, and generate_appcast would not sign the image." >&2
  exit 1
fi

notes="$project_dir/release-notes/$version.md"
if [ ! -f "$notes" ]; then
  echo "update-feed: there are no release notes for $version. Write release-notes/$version.md," >&2
  echo "a few lines of Markdown for the person who is offered the update, and run this again." >&2
  exit 1
fi

feed="$project_dir/appcast.xml"

# generate_appcast reads every archive in its folder, so the folder holds
# only this release: the image and its notes under one name, and the list.
name="Snow-Globe-$version"
folder="$project_dir/build/update-feed"
rm -rf "$folder"
mkdir -p "$folder"
cp "$image" "$folder/$name.dmg"
cp "$notes" "$folder/$name.md"
if [ -f "$feed" ]; then cp "$feed" "$folder/appcast.xml"; fi

# --maximum-versions 0 keeps every earlier item; without it generate_appcast
# keeps three. --maximum-deltas 0 makes no delta updates, which would be
# further files to attach to each release. --embed-release-notes puts the
# Markdown into the item, where the list's signature covers it; otherwise the
# item would point to a notes file beside the image that nobody uploads.
if ! "$generate_appcast" \
  --download-url-prefix "$download_prefix/$version/" \
  --embed-release-notes \
  --link "$project_page" \
  --maximum-deltas 0 \
  --maximum-versions 0 \
  "$@" "$folder"; then
  echo "update-feed: generate_appcast failed; appcast.xml is unchanged." >&2
  exit 1
fi

# The check, compiled rather than interpreted, as scripts/check-saver.sh does.
swiftc -O -o "$project_dir/build/update-feed-check" "$project_dir/scripts/update-feed.swift"
earlier=""
if [ -f "$feed" ]; then earlier="$feed"; fi
if ! "$project_dir/build/update-feed-check" "$folder/appcast.xml" "$earlier" "$folder/$name.dmg" \
  "$version" "$build" "$bundle_id" "$public_key" "$download_prefix/$version/$name.dmg"; then
  echo "update-feed: the new list is not fit to publish; appcast.xml is unchanged. What generate_appcast wrote is in build/update-feed/." >&2
  exit 1
fi

mv -f "$folder/$name.dmg" "$project_dir/build/$name.dmg"
# The same image under the name that never changes, which the newest
# release's permanent address downloads.
cp "$project_dir/build/$name.dmg" "$project_dir/build/Snow-Globe.dmg"
if cmp -s "$project_dir/build/$name.dmg" "$project_dir/build/Snow-Globe.dmg"; then
  echo "ok: build/Snow-Globe.dmg is the same bytes as build/$name.dmg"
else
  echo "FAULT: build/Snow-Globe.dmg is not the same bytes as build/$name.dmg"
  echo "update-feed: the two images differ; appcast.xml is unchanged." >&2
  exit 1
fi
cp "$folder/appcast.xml" "$feed"
echo "Updated appcast.xml with $version ($build); it is changed in the working tree, not committed."
echo "Attach build/$name.dmg and build/Snow-Globe.dmg, the same image, to the GitHub release $version"
echo "before the commit with appcast.xml is pushed: the list of updates downloads the first, and the"
echo "project's page links to the second, whose name stays the same from release to release."
