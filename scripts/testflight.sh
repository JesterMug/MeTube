#!/bin/zsh
# Archives MeTube for iPhone/iPad, Apple TV and Mac and uploads each to TestFlight (internal testing).
# Uses the Apple account signed into Xcode; build numbers come from the time, so each upload is newer.
#
#   scripts/testflight.sh            # all platforms
#   scripts/testflight.sh iOS macOS  # just these
set -euo pipefail
cd "$(dirname "$0")/.."

if (( $# )); then platforms=("$@"); else platforms=(iOS tvOS macOS); fi
build=$(date +%Y%m%d%H%M)
out="build/testflight/$build"
mkdir -p "$out"

for platform in $platforms; do
  echo "▶ $platform (build $build)"
  xcodebuild archive -project MeTube.xcodeproj -scheme MeTube -configuration Release \
    -destination "generic/platform=$platform" -archivePath "$out/MeTube-$platform.xcarchive" \
    CURRENT_PROJECT_VERSION="$build" -allowProvisioningUpdates -quiet
  xcodebuild -exportArchive -archivePath "$out/MeTube-$platform.xcarchive" \
    -exportOptionsPlist scripts/ExportOptions-TestFlight.plist -exportPath "$out/export-$platform" \
    -allowProvisioningUpdates -quiet
  echo "✓ $platform uploaded"
done
echo "Done. Builds appear in App Store Connect › TestFlight after Apple finishes processing them (usually 5–30 minutes)."

# Everything is uploaded: clear the archives and debug builds away (the newest symbols are kept).
scripts/clean-builds.sh
