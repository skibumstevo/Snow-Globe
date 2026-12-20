#!/bin/bash
# Build the Release app, with the screen saver inside it, into build/ and
# check its signature.
#
# Signing comes from Config/Signing.xcconfig: ad hoc, or your own identity
# when Config/Local.xcconfig exists (see Local.xcconfig.example). Xcode signs
# Sparkle's framework with it but leaves the helpers inside the framework as
# Sparkle ships them, signed ad hoc; scripts/release.sh signs those too.
# Arguments are passed to xcodebuild as build settings, for example
#   ./scripts/build.sh MARKETING_VERSION=1.1.0 CURRENT_PROJECT_VERSION=N
# The generic macOS destination builds a universal (arm64 + x86_64) app.
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
cd "$project_dir"
xcodebuild -project 'Snow Globe.xcodeproj' -scheme 'Snow Globe' \
  -configuration Release -destination 'generic/platform=macOS' -derivedDataPath "$project_dir/build" \
  -clonedSourcePackagesDirPath "$project_dir/build/SourcePackages" \
  build "$@"
app_path="$project_dir/build/Build/Products/Release/Snow Globe.app"
codesign --verify --deep --strict --verbose=2 "$app_path"
codesign -dvv "$app_path" 2>&1 | grep -E '^(Identifier|Authority|TeamIdentifier|Signature)=' || true
echo "Built: $app_path"
