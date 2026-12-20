#!/bin/bash
# Check everything: build the Release app (build.sh), check the screen saver
# inside it, plain and inside a sandbox like the system's, where it must still
# reach the app (check-saver.sh), then run the whole Xcode test target in
# Debug, keeping its results under build/.
# The build and the tests sign alike (Config/Signing.xcconfig and, if
# present, Config/Local.xcconfig).
set -euo pipefail
project_dir="$(cd "$(dirname "$0")/.." && pwd)"
"$project_dir/scripts/build.sh"
"$project_dir/scripts/check-saver.sh"
"$project_dir/scripts/check-saver.sh" --sandbox
result="$project_dir/build/Tests-$(date +%Y%m%d-%H%M%S).xcresult"
xcodebuild -project "$project_dir/Snow Globe.xcodeproj" -scheme 'Snow Globe' \
  -configuration Debug -destination 'platform=macOS' \
  -derivedDataPath "$project_dir/build" -resultBundlePath "$result" \
  test
