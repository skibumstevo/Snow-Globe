#!/bin/bash
# Check the screen saver inside the built app (see check-saver.swift): load it
# the way macOS does, outside the system's host, with nothing put on screen.
# Run after scripts/build.sh.
#
#   ./scripts/check-saver.sh              the plain check
#   ./scripts/check-saver.sh --sandbox    the same inside an App Sandbox with
#                                         the entitlements of the system's host
#   ./scripts/check-saver.sh [--sandbox] /path/to/Some.saver
#
# Loading a screen saver runs its code, the plain check outside any sandbox,
# with everything the user may do. So it is for a screen saver you built or
# trust; scripts/check-release.sh runs it only on a disk image signed with
# this Mac's own Developer ID Application certificate.
#
# The sandboxed run is the nearest thing to the real host that can be had
# without installing the screen saver: the same kind of sandbox, with the same
# exceptions (read the whole disk, write nowhere but its own container). It
# shows whether the renderer starts there and whether a file outside the
# container can be read, which the screen saver's look depends on. The first
# such run makes macOS create an empty container folder for the checker,
# ~/Library/Containers/local.snowglobe.check-saver; it can be deleted.
#
# Either way the checker is started a second time, outside any sandbox, to
# play the app, which the screen saver asks what its globe shows. The two use
# a channel of this run's own, so a running copy of the real app receives
# nothing and is not asked.
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
sandbox=no
if [ "${1:-}" = "--sandbox" ]; then sandbox=yes; shift; fi
saver="${1:-$project_dir/build/Build/Products/Release/Snow Globe.app/Contents/PlugIns/Snow Globe.saver}"
work="$project_dir/build/check-saver-work"
mkdir -p "$work"

# Compiled, not interpreted: the swift interpreter is a hardened program and
# may not load a bundle signed by someone else, which is the point here.
swiftc -O -o "$work/check-saver" "$project_dir/scripts/check-saver.swift"

# The stand-in for the app, listening on this run's own channel. The file in
# which it counts the screen saver's questions appears once it listens.
channel="check-$$"
asked="$work/asked-$$.txt"
rm -f "$asked"
"$work/check-saver" --play-the-app "$channel" "$asked" &
peer=$!
trap 'kill "$peer" 2>/dev/null || true; wait "$peer" 2>/dev/null || true; rm -f "$asked"' EXIT
for _ in $(seq 1 100); do
  [ -f "$asked" ] && break
  sleep 0.1
done
[ -f "$asked" ] || { echo "check-saver: FAILED: the stand-in for the app did not start" >&2; exit 1; }
export SNOWGLOBE_MIRROR_CHANNEL="$channel" CHECK_SAVER_ASKED_FILE="$asked"

if [ "$sandbox" = no ]; then
  "$work/check-saver" "$saver"
  exit 0
fi

# A sandboxed program needs an identity (for its container) and entitlements.
cat > "$work/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleIdentifier</key><string>local.snowglobe.check-saver</string>
  <key>CFBundleName</key><string>check-saver</string>
  <key>CFBundleVersion</key><string>1</string>
</dict></plist>
EOF
# What the system's host has (codesign -d --entitlements - on
# legacyScreenSaver.appex, macOS 27.2), without its network access, which the
# screen saver does not use, and without Apple's private entitlement.
cat > "$work/sandbox.entitlements" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>com.apple.security.app-sandbox</key><true/>
  <key>com.apple.security.cs.disable-library-validation</key><true/>
  <key>com.apple.security.temporary-exception.files.absolute-path.read-only</key><array><string>/</string></array>
  <key>com.apple.security.temporary-exception.mach-lookup.global-name</key><array>
    <string>com.apple.CARenderServer</string>
    <string>com.apple.CoreDisplay.master</string>
    <string>com.apple.nsurlstorage-cache</string>
    <string>com.apple.ViewBridgeAuxiliary</string>
  </array>
</dict></plist>
EOF
swiftc -O -o "$work/check-saver-sandboxed" "$project_dir/scripts/check-saver.swift" \
  -Xlinker -sectcreate -Xlinker __TEXT -Xlinker __info_plist -Xlinker "$work/Info.plist"
codesign --force --sign - --entitlements "$work/sandbox.entitlements" "$work/check-saver-sandboxed" 2>/dev/null
echo "check-saver probe" > "$work/probe.txt"
"$work/check-saver-sandboxed" "$saver" "$work/probe.txt"
