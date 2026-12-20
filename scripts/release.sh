#!/bin/bash
# Make a release: build the app signed with a Developer ID Application
# certificate, sign the helpers inside Sparkle's framework with it too, have
# Apple's notary service check the app and then the disk image, staple
# Apple's ticket to each, check the image as another Mac would
# (check-release.sh), and add the release to the list of updates
# (update-feed.sh). Every program inside the app carries the Developer ID, a
# secure timestamp and the hardened runtime. The image is
# build/Snow Globe.dmg; update-feed.sh leaves two copies of it,
# build/Snow-Globe-VERSION.dmg and build/Snow-Globe.dmg, the files to attach
# to the GitHub release.
#
#   ./scripts/release.sh PROFILE MARKETING_VERSION=1.1.0 CURRENT_PROJECT_VERSION=N
#
# PROFILE is the name under which the notary sign-in is kept in the keychain,
# the name given to "xcrun notarytool store-credentials". The other arguments
# go to scripts/build.sh as build settings. The team is the one named in the
# Developer ID Application certificate; Config/Local.xcconfig gives the bundle
# identifier, as for every signed build.
#
# It uploads the app and the image to Apple's notary service and nothing
# else. The app is stapled as well as the image, so that a copy dragged out
# of the image opens on a Mac that is offline.
#
# The last step, scripts/update-feed.sh, adds the release to appcast.xml with
# Sparkle's generate_appcast; appcast.xml is changed in the working tree, not
# committed. It needs release-notes/VERSION.md and the private update key in
# the login keychain, and macOS may ask once whether generate_appcast may use
# that key. If this step stops (no notes yet, for example), the image is
# finished all the same, and
#   ./scripts/update-feed.sh "build/Snow Globe.dmg"
# does the step again by itself.
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_dir"

if [ $# -lt 1 ] || [ -z "$1" ] || [[ "$1" == *=* ]]; then
  echo "usage: $0 PROFILE MARKETING_VERSION=1.1.0 CURRENT_PROJECT_VERSION=N" >&2
  echo "PROFILE is the name the notary sign-in was given in \"xcrun notarytool store-credentials\"." >&2
  exit 2
fi
profile="$1"
shift

if ! security find-identity -v -p codesigning | grep -q '"Developer ID Application: '; then
  echo "release: there is no Developer ID Application certificate in the keychain." >&2
  echo "Make one in Xcode: Settings, Accounts, your team, Manage Certificates, + and" >&2
  echo "Developer ID Application. Then run this again." >&2
  exit 1
fi
# The team identifier is the part in brackets at the end of the certificate's name.
team="$(security find-identity -v -p codesigning \
  | sed -n 's/.*"Developer ID Application: .*(\([A-Z0-9]*\))".*/\1/p' | head -n 1)"
if [ -z "$team" ]; then
  echo "release: the Developer ID Application certificate's name carries no team identifier." >&2
  exit 1
fi

app="$project_dir/build/Build/Products/Release/Snow Globe.app"
image="$project_dir/build/Snow Globe.dmg"

# Xcode adds the get-task-allow entitlement, which lets a debugger attach,
# unless told not to; Apple's notary service refuses a program that has it.
# A secure timestamp is the other thing it asks of every signature.
# Settings given on the command line reach every target, also the package's
# resource bundle, which takes nothing from Config/; a certificate without a
# team is refused there, so the team and the manual signing style go too.
"$project_dir/scripts/build.sh" "$@" \
  "CODE_SIGN_IDENTITY=Developer ID Application" \
  CODE_SIGN_STYLE=Manual \
  "DEVELOPMENT_TEAM=$team" \
  CODE_SIGN_INJECT_BASE_ENTITLEMENTS=NO \
  OTHER_CODE_SIGN_FLAGS=--timestamp

# Sparkle's helpers come signed ad hoc, and Xcode signs the framework when it
# copies it into the app but not the helpers inside it. They are signed here,
# inside out, each on its own, as Sparkle's documentation does it
# (https://sparkle-project.org/documentation/sandboxing/, "Code Signing"),
# with a secure timestamp added. Autoupdate is signed without the
# com.apple.application-identifier entitlement it is shipped with: that
# entitlement needs a provisioning profile, and without one macOS may refuse
# to start the program that installs each update. --deep is not used: it
# would sign every helper alike. The app's seal records the framework's
# signature, so the app is signed again last, keeping its identifier, its
# entitlements and the hardened runtime.
sign() { codesign --force --sign "Developer ID Application" --timestamp --options runtime "$@"; }
sparkle="$app/Contents/Frameworks/Sparkle.framework"
sign "$sparkle/Versions/B/XPCServices/Installer.xpc"
sign --preserve-metadata=entitlements "$sparkle/Versions/B/XPCServices/Downloader.xpc"
sign "$sparkle/Versions/B/Autoupdate"
sign "$sparkle/Versions/B/Updater.app"
sign "$sparkle"
sign --preserve-metadata=identifier,entitlements "$app"

# Every program inside the app must now carry this team's Developer ID
# Application signature; one that does not would be refused by the notary
# service, or by macOS on another Mac. A newer Sparkle could bring a helper
# that the lines above do not name. The requirement names Apple's root, the
# Developer ID intermediate certificate, a Developer ID Application leaf
# certificate and the team in it.
requirement="=anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
requirement+=" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
requirement+=" and certificate leaf[subject.OU] = \"$team\""
unsigned=""
while IFS= read -r -d '' file; do
  if [[ "$(file -b "$file")" == Mach-O* ]] && ! codesign --verify --strict -R "$requirement" "$file" 2>/dev/null; then
    unsigned+="  ${file#"$app/"}"$'\n'
  fi
done < <(find "$app" -type f -print0)
if [ -n "$unsigned" ]; then
  echo "release: these programs inside the app are not signed with the Developer ID of team $team:" >&2
  printf '%s' "$unsigned" >&2
  exit 1
fi
codesign --verify --deep --strict "$app"

# Send a file to Apple's notary service, wait for its answer and staple the
# ticket to the original. Stops unless the answer is Accepted.
notarize() { # file to send, file to staple
  local answer="$project_dir/build/notary-answer.plist" id status
  echo "Sending $(basename "$1") to Apple's notary service and waiting for its answer; this usually takes a few minutes."
  if ! xcrun notarytool submit "$1" --keychain-profile "$profile" --wait --output-format plist >"$answer"; then
    echo "release: the notary service gave no answer for $(basename "$1")." >&2
  fi
  id="$(plutil -extract id raw -o - "$answer" 2>/dev/null || true)"
  status="$(plutil -extract status raw -o - "$answer" 2>/dev/null || true)"
  rm -f "$answer"
  echo "Apple's answer for $(basename "$1"): ${status:-none} (submission ${id:-unknown})"
  if [ "$status" != Accepted ]; then
    if [ -n "$id" ]; then
      echo "Apple's log for the submission:" >&2
      xcrun notarytool log "$id" --keychain-profile "$profile" >&2 || true
    else
      echo "Check the sign-in with: xcrun notarytool history --keychain-profile \"$profile\"" >&2
    fi
    exit 1
  fi
  xcrun stapler staple "$2"
}

zip="$project_dir/build/Snow Globe.zip"
rm -f "$zip"
ditto -c -k --keepParent "$app" "$zip"
notarize "$zip" "$app"
rm -f "$zip"

"$project_dir/scripts/package.sh"

codesign --sign "Developer ID Application" --timestamp "$image"
notarize "$image" "$image"

"$project_dir/scripts/check-release.sh" "$image"
echo "Released: $image, $(stat -f %z "$image") bytes, SHA-256 $(shasum -a 256 "$image" | cut -d ' ' -f 1)"

if ! "$project_dir/scripts/update-feed.sh" "$image"; then
  echo "release: the image is finished, but appcast.xml was not updated. Put right what is said above," >&2
  echo "then run: ./scripts/update-feed.sh \"build/Snow Globe.dmg\"" >&2
  exit 1
fi
