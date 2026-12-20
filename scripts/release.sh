#!/bin/bash
# Make a release: build the app signed with a Developer ID Application
# certificate, have Apple's notary service check the app and then the disk
# image, staple Apple's ticket to each, and check the image as another Mac
# would (check-release.sh). The result is build/Snow Globe.dmg.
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
