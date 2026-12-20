#!/bin/bash
# Check whether a disk image is fit to give to another Mac: that macOS there
# will open it, and the app and the screen saver inside it, without asking
# anyone to get around its checks on downloaded software.
#
#   ./scripts/check-release.sh "build/Snow Globe.dmg"
#
# It looks at any disk image. Each check prints one line, "ok: ..." or
# "FAULT: ...". Besides the app and the screen saver, every other program
# inside the app (Sparkle's framework and its helpers, found by walking the
# bundle) must be signed by a Developer ID Application certificate of the
# app's team, with a secure timestamp and the hardened runtime, and carry no
# entitlement that needs a provisioning profile. The app must not carry the
# exception to library validation that only a copy signed ad hoc gets, and
# Sparkle's license and the update settings inside it must be the
# repository's. The last check, scripts/check-saver.sh, loads the screen saver
# and so runs code from the image; it is run only on an image of the
# releaser's own: one in which nothing else was found wrong, and whose app and
# screen saver are signed with the Developer ID Application certificate of a
# team in this Mac's keychain. Otherwise one line, "not loaded: ...", says
# why, and nothing from the image is run.
#
# The script exits 0 only when every check, the last included, passed. It
# exits 1 if there was a fault, and also when nothing was found wrong but the
# screen saver was not loaded, so that the check is incomplete. The image is
# mounted read-only, out of the Finder's sight, and unmounted again at the end.
# It uploads nothing and changes nothing. spctl and stapler validate are
# macOS's own checks and may consult Apple.
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"

if [ $# -ne 1 ]; then
  echo "usage: $0 IMAGE   (for example \"build/Snow Globe.dmg\")" >&2
  exit 2
fi
image="$1"
if [ ! -f "$image" ]; then
  echo "check-release: there is no file at $image" >&2
  exit 2
fi

faults=0
ok() { echo "ok: $*"; }
fault() { echo "FAULT: $*"; faults=$((faults + 1)); }
# "1 fault", "2 faults".
count_faults() { if [ "$faults" -eq 1 ]; then echo "1 fault"; else echo "$faults faults"; fi; }

work="$(mktemp -d "${TMPDIR:-/tmp}/check-release.XXXXXX")"
mnt="$work/mount"
log="$work/log.txt"
mkdir "$mnt"
mounted=no
finish() {
  if [ "$mounted" = yes ]; then
    hdiutil detach "$mnt" -quiet 2>/dev/null || hdiutil detach "$mnt" -force -quiet 2>/dev/null \
      || echo "check-release: could not unmount $mnt; unmount it with: hdiutil detach -force \"$mnt\"" >&2
  fi
  # Removed one by one, so that nothing is deleted inside a mount left behind.
  rm -f "$log"
  rmdir "$mnt" "$work" 2>/dev/null || true
}
trap finish EXIT

# The last lines a failed command printed, indented under its FAULT line.
show_log() { tail -n 8 "$log" | sed 's/^/    /'; }

# What codesign says about a signature, one "Key=value" per line.
signature() { codesign -dvv "$1" 2>&1 || true; }
# The first Authority line names the certificate that signed.
signer() { sed -n 's/^Authority=//p' <<<"$1" | head -n 1; }
team() { sed -n 's/^TeamIdentifier=//p' <<<"$1"; }

# Developer ID, with a secure timestamp: what Apple's notary service asks of
# every signature it checks.
check_developer_id() { # what, signature
  local who
  who="$(signer "$2")"
  if [[ "$who" == "Developer ID Application:"* ]]; then
    ok "$1 is signed by $who"
  elif grep -q '^Signature=adhoc' <<<"$2"; then
    fault "$1 is signed ad hoc, not by a Developer ID Application certificate"
  else
    fault "$1 is signed by ${who:-an unknown certificate}, not by a Developer ID Application certificate"
  fi
}
check_timestamp() { # what, signature
  if grep -q '^Timestamp=' <<<"$2"; then
    ok "$1 has a secure timestamp ($(sed -n 's/^Timestamp=//p' <<<"$2"))"
  else
    fault "$1 has no secure timestamp"
  fi
}
check_ticket() { # what, path
  if xcrun stapler validate -q "$2" >/dev/null 2>&1; then
    ok "$1 has Apple's ticket stapled to it"
  else
    fault "$1 has no ticket from Apple stapled to it"
  fi
}

# The image itself.
if hdiutil verify "$image" >"$log" 2>&1; then
  ok "the image verifies (hdiutil verify)"
else
  fault "the image does not verify (hdiutil verify):"; show_log
fi

if hdiutil attach -readonly -nobrowse -noautoopen -mountpoint "$mnt" "$image" >"$log" 2>&1; then
  mounted=yes
  # In the C locale's order, so that the list does not depend on the language.
  contents="$(LC_ALL=C ls -A "$mnt" | tr '\n' ' ')"
  if [ "$contents" = ".DS_Store .background Applications Snow Globe.app " ] && [ -d "$mnt/Snow Globe.app" ] \
    && [ -L "$mnt/Applications" ] && [ "$(readlink "$mnt/Applications")" = /Applications ] \
    && [ -d "$mnt/.background" ] && [ -f "$mnt/.DS_Store" ]; then
    ok "the image holds the app, a link to /Applications, .background and .DS_Store, and nothing else"
  else
    fault "the image should hold Snow Globe.app, a link to /Applications, the folder .background and .DS_Store, and nothing else; it holds: $contents"
  fi
  pictures="$(LC_ALL=C ls -A "$mnt/.background" 2>/dev/null | tr '\n' ' ' || true)"
  if [ "$pictures" = "background.tiff " ]; then
    ok ".background holds the window's background picture and nothing else"
  else
    fault ".background should hold background.tiff and nothing else; it holds: ${pictures:-nothing}"
  fi
  if cmp -s "$mnt/.background/background.tiff" "$project_dir/scripts/disk-image/background.tiff"; then
    ok "the window's background picture is the repository's (scripts/disk-image/background.tiff)"
  else
    fault "the window's background picture is missing or is not the repository's (scripts/disk-image/background.tiff)"
  fi
  if cmp -s "$mnt/.DS_Store" "$project_dir/scripts/disk-image/DS_Store"; then
    ok "the Finder's record of the window is the repository's (scripts/disk-image/DS_Store)"
  else
    fault "the Finder's record of the window is missing or is not the repository's (scripts/disk-image/DS_Store), so the window may not look as it should"
  fi
  for what in "the app" "the screen saver"; do
    if [ "$what" = "the app" ]; then license="$mnt/Snow Globe.app/Contents/Resources/LICENSE"
    else license="$mnt/Snow Globe.app/Contents/PlugIns/Snow Globe.saver/Contents/Resources/LICENSE"; fi
    if cmp -s "$license" "$project_dir/LICENSE"; then
      ok "the license inside $what is the repository's"
    else
      fault "the license inside $what is missing or is not the repository's"
    fi
  done
else
  fault "the image could not be mounted, so nothing inside it was checked:"; show_log
fi

image_signature="$(signature "$image")"
if grep -q 'not signed at all' <<<"$image_signature"; then
  fault "the image is not signed"
else
  if codesign --verify --strict "$image" >"$log" 2>&1; then
    ok "the image's signature is valid"
  else
    fault "the image's signature is not valid:"; show_log
  fi
  check_developer_id "the image" "$image_signature"
  check_timestamp "the image" "$image_signature"
fi
check_ticket "the image" "$image"
if spctl --assess --type open --context context:primary-signature -v "$image" >"$log" 2>&1; then
  ok "macOS accepts the image ($(sed -n 's/^source=//p' "$log"))"
else
  fault "macOS does not accept the image:"; show_log
fi

# The app and the screen saver inside it.
app="$mnt/Snow Globe.app"
saver="$app/Contents/PlugIns/Snow Globe.saver"
if [ "$mounted" = no ] || [ ! -d "$app" ] || [ ! -d "$saver" ]; then
  fault "the image holds no app with its screen saver, so neither was checked"
  echo "$(count_faults): this image is not fit to give to another Mac."
  exit 1
fi

app_signature="$(signature "$app")"
saver_signature="$(signature "$saver")"
for what in "the app" "the screen saver"; do
  if [ "$what" = "the app" ]; then path="$app"; sig="$app_signature"
  else path="$saver"; sig="$saver_signature"; fi
  if codesign --verify --deep --strict "$path" >"$log" 2>&1; then
    ok "$what's signature is valid (codesign --verify --deep --strict)"
  else
    fault "$what's signature is not valid:"; show_log
  fi
  check_developer_id "$what" "$sig"
  if grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime' <<<"$sig"; then
    ok "$what has the hardened runtime"
  else
    fault "$what does not have the hardened runtime"
  fi
  check_timestamp "$what" "$sig"
  # Xcode adds get-task-allow, which lets a debugger attach, unless told not
  # to; Apple's notary service refuses a program that has it.
  if codesign -d --entitlements - --xml "$path" 2>/dev/null | grep -Eq 'get-task-allow</key>[[:space:]]*<true/>'; then
    fault "$what carries the get-task-allow entitlement"
  else
    ok "$what does not carry the get-task-allow entitlement"
  fi
  program="$path/Contents/MacOS/$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$path/Contents/Info.plist" 2>/dev/null || true)"
  archs="$(lipo -archs "$program" 2>/dev/null || true)"
  if [[ " $archs " == *" arm64 "* && " $archs " == *" x86_64 "* ]]; then
    ok "$what is built for Apple silicon and Intel ($archs)"
  else
    fault "$what is not built for both Apple silicon and Intel (${archs:-no program found})"
  fi
done

# An unsigned image is a fault above; then only the app and the screen saver
# are compared.
app_team="$(team "$app_signature")"
saver_team="$(team "$saver_signature")"
image_team="$(team "$image_signature")"
if [ -z "$app_team" ] || [ "$app_team" = "not set" ] || [ -z "$saver_team" ] || [ "$saver_team" = "not set" ]; then
  fault "the app and the screen saver do not both carry a team identifier (app: ${app_team:-none}, screen saver: ${saver_team:-none})"
elif [ "$app_team" != "$saver_team" ]; then
  fault "the app and the screen saver carry different team identifiers ($app_team, $saver_team)"
elif [ -n "$image_team" ] && [ "$image_team" != "$app_team" ]; then
  fault "the image carries the team identifier $image_team, the app and the screen saver $app_team"
elif [ -n "$image_team" ]; then
  ok "the app, the screen saver and the image carry the same team identifier ($app_team)"
else
  ok "the app and the screen saver carry the same team identifier ($app_team); the image has none to compare"
fi

# Every other program inside the app, found by walking the bundle: Sparkle's
# framework and its helpers, and anything a newer Sparkle brings. Each must be
# signed as the app is, or the notary service refuses the app, or macOS
# refuses the helper on another Mac and no update can be installed. An
# entitlement that only a provisioning profile can grant, such as the
# com.apple.application-identifier that Sparkle's Autoupdate is shipped with,
# may get the program killed when it starts, as a release has no profile.
app_program="$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$app/Contents/Info.plist" 2>/dev/null || true)"
saver_program="$(/usr/libexec/PlistBuddy -c 'Print CFBundleExecutable' "$saver/Contents/Info.plist" 2>/dev/null || true)"
while IFS= read -r -d '' file; do
  [[ "$(file -b "$file")" == Mach-O* ]] || continue
  if [ "$file" = "$app/Contents/MacOS/$app_program" ] || [ "$file" = "$saver/Contents/MacOS/$saver_program" ]; then
    continue
  fi
  # A bundle's program stands for the bundle, whose signature it carries.
  what="${file#"$app/"}"
  what="${what%/Contents/MacOS/*}"
  sig="$(signature "$file")"
  who="$(signer "$sig")"
  wrong=()
  if [[ "$who" != "Developer ID Application:"* ]]; then
    if grep -q '^Signature=adhoc' <<<"$sig"; then wrong+=("is signed ad hoc"); else wrong+=("is signed by ${who:-an unknown certificate}"); fi
  fi
  if [ "$(team "$sig")" != "$app_team" ]; then wrong+=("carries the team identifier $(team "$sig"), the app $app_team"); fi
  if ! grep -q '^Timestamp=' <<<"$sig"; then wrong+=("has no secure timestamp"); fi
  if ! grep -Eq '^CodeDirectory .*flags=0x[0-9a-f]+\([^)]*runtime' <<<"$sig"; then wrong+=("does not have the hardened runtime"); fi
  restricted="$(codesign -d --entitlements - --xml "$file" 2>/dev/null \
    | grep -Eo '<key>(com\.apple\.application-identifier|com\.apple\.developer\.[^<]*|keychain-access-groups)</key>' \
    | sed -e 's/<key>//' -e 's#</key>##' | tr '\n' ' ' || true)"
  if [ -n "$restricted" ]; then wrong+=("carries entitlements that need a provisioning profile: ${restricted% }"); fi
  if [ "${#wrong[@]}" -eq 0 ]; then
    ok "$what is signed by $who, team $app_team, with a secure timestamp and the hardened runtime"
  else
    fault "$what $(printf '%s; ' "${wrong[@]}" | sed 's/; $//')"
  fi
done < <(find "$app" -type f -print0 | LC_ALL=C sort -z)

# Signed with a team, the app needs no exception to library validation: the
# framework it loads carries the same team. Only a copy signed ad hoc gets one
# (Config/AdHoc.entitlements).
if codesign -d --entitlements - --xml "$app" 2>/dev/null | grep -q 'com.apple.security.cs.disable-library-validation'; then
  fault "the app carries com.apple.security.cs.disable-library-validation, which is meant only for a copy signed ad hoc"
else
  ok "the app does not carry com.apple.security.cs.disable-library-validation"
fi

if cmp -s "$app/Contents/Resources/LICENSE-Sparkle" "$project_dir/LICENSE-Sparkle"; then
  ok "Sparkle's license inside the app is the repository's (LICENSE-Sparkle)"
else
  fault "Sparkle's license inside the app is missing or is not the repository's (LICENSE-Sparkle)"
fi

# The update settings: each key of the repository's settings file, with its
# value, must be in the app's Info.plist.
settings="$project_dir/Examples/SnowGlobeDemo/Info.plist"
settings_wrong=()
for key in $(plutil -convert xml1 -o - "$settings" | sed -n 's#^[[:space:]]*<key>\(.*\)</key>$#\1#p'); do
  want="$(plutil -extract "$key" xml1 -o - "$settings" 2>/dev/null || true)"
  have="$(plutil -extract "$key" xml1 -o - "$app/Contents/Info.plist" 2>/dev/null || true)"
  if [ -z "$have" ]; then settings_wrong+=("$key is missing")
  elif [ "$have" != "$want" ]; then settings_wrong+=("$key is $(plutil -extract "$key" raw -o - "$app/Contents/Info.plist" 2>/dev/null || echo 'of another type')"); fi
done
if [ "${#settings_wrong[@]}" -eq 0 ]; then
  ok "the update settings in the app's Info.plist are the repository's (Examples/SnowGlobeDemo/Info.plist)"
else
  fault "the update settings in the app's Info.plist are not the repository's (Examples/SnowGlobeDemo/Info.plist): $(printf '%s; ' "${settings_wrong[@]}" | sed 's/; $//')"
fi

check_ticket "the app" "$app"
if spctl --assess --type execute -v "$app" >"$log" 2>&1; then
  verdict="$(sed -n 's/^source=//p' "$log")"
  if [ "$verdict" = "Notarized Developer ID" ]; then
    ok "macOS accepts the app as Notarized Developer ID"
  else
    fault "macOS accepts the app, but as ${verdict:-unknown}, not as Notarized Developer ID"
  fi
else
  fault "macOS does not accept the app:"; show_log
fi

version() { /usr/libexec/PlistBuddy -c "Print $2" "$1/Contents/Info.plist" 2>/dev/null || true; }
app_version="$(version "$app" CFBundleShortVersionString) ($(version "$app" CFBundleVersion))"
saver_version="$(version "$saver" CFBundleShortVersionString) ($(version "$saver" CFBundleVersion))"
if [ -z "$(version "$app" CFBundleShortVersionString)" ] || [ -z "$(version "$app" CFBundleVersion)" ] \
  || [ -z "$(version "$saver" CFBundleShortVersionString)" ] || [ -z "$(version "$saver" CFBundleVersion)" ]; then
  fault "a version or build number is empty (app: $app_version, screen saver: $saver_version); build with MARKETING_VERSION and CURRENT_PROJECT_VERSION"
elif [ "$app_version" != "$saver_version" ]; then
  fault "the app is version $app_version, the screen saver $saver_version"
else
  ok "the app and the screen saver are both version $app_version"
fi

# The last check loads the screen saver and so runs its code on this Mac. It
# is run only on an image of the releaser's own: one in which nothing above
# found a fault, and whose app and screen saver are both signed with a
# Developer ID Application certificate of a team that has such a certificate
# in this Mac's keychain. The signer is established by a code requirement that
# codesign checks against Apple's chain of certificates, not by the names a
# signature carries, which anyone can put in a certificate of their own.
own_teams="$(security find-identity -v -p codesigning 2>/dev/null \
  | sed -n 's/.*"Developer ID Application: .*(\([A-Z0-9]*\))".*/\1/p' | sort -u || true)"
own_team=""
for candidate in $own_teams; do
  # Apple's root, Apple's Developer ID intermediate certificate, a Developer
  # ID Application leaf certificate, and the team in that leaf.
  requirement="=anchor apple generic and certificate 1[field.1.2.840.113635.100.6.2.6] exists"
  requirement+=" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists"
  requirement+=" and certificate leaf[subject.OU] = \"$candidate\""
  if codesign --verify --deep --strict -R "$requirement" "$app" >/dev/null 2>&1 \
    && codesign --verify --deep --strict -R "$requirement" "$saver" >/dev/null 2>&1; then
    own_team="$candidate"
    break
  fi
done
reasons=()
if [ "$faults" -gt 0 ]; then reasons+=("a check above found a fault"); fi
if [ -z "$own_teams" ]; then
  reasons+=("this Mac's keychain holds no Developer ID Application certificate to recognize the releaser's signature by")
elif [ -z "$own_team" ]; then
  reasons+=("the app and the screen saver are not both signed with the Developer ID Application certificate of a team in this Mac's keychain (${own_teams//$'\n'/, })")
fi

if [ "${#reasons[@]}" -eq 0 ]; then
  ok "the app and the screen saver are signed with this Mac's own Developer ID Application certificate (team $own_team)"
  # The screen saver as it is in the image, loaded the way macOS loads it.
  if "$project_dir/scripts/check-saver.sh" "$saver" >"$log" 2>&1; then
    ok "the screen saver passes scripts/check-saver.sh"
  else
    fault "the screen saver fails scripts/check-saver.sh:"; show_log
  fi
  if "$project_dir/scripts/check-saver.sh" --sandbox "$saver" >"$log" 2>&1; then
    ok "the screen saver passes scripts/check-saver.sh --sandbox"
  else
    fault "the screen saver fails scripts/check-saver.sh --sandbox:"; show_log
  fi
else
  because="${reasons[0]}"
  if [ "${#reasons[@]}" -gt 1 ]; then because+=", and ${reasons[1]}"; fi
  echo "not loaded: the screen saver was not loaded with scripts/check-saver.sh, which would run its code, because $because"
fi

if [ "$faults" -gt 0 ]; then
  echo "$(count_faults): this image is not fit to give to another Mac. scripts/release.sh makes one that is."
  exit 1
fi
if [ -z "$own_team" ]; then
  echo "No faults so far, but the check is incomplete: the screen saver was not loaded, which is done only for an image signed with this Mac's own Developer ID Application certificate."
  exit 1
fi
echo "No faults: this image is fit to give to another Mac."
