#!/bin/zsh
# Uploads archives that scripts/testflight.sh already built (for when the upload step failed, for
# example because Xcode's Apple Account sign-in had lapsed). Sign in under Xcode › Settings › Accounts
# first.
#
#   scripts/testflight-upload.sh build/testflight/202611260849
set -euo pipefail
cd "$(dirname "$0")/.."

folder="${1:?Pass the folder holding the .xcarchive files, e.g. build/testflight/<build>}"
for archive in "$folder"/MeTube-*.xcarchive(N); do
  platform="${${archive:t:r}#MeTube-}"
  echo "▶ $platform"
  xcodebuild -exportArchive -archivePath "$archive" \
    -exportOptionsPlist scripts/ExportOptions-TestFlight.plist -exportPath "$folder/export-$platform" \
    -allowProvisioningUpdates -quiet
  echo "✓ $platform uploaded"
done
echo "Done. Builds appear in App Store Connect › TestFlight after Apple finishes processing them (usually 5–30 minutes)."

# Everything is uploaded: clear the archives and debug builds away (the newest symbols are kept).
scripts/clean-builds.sh
