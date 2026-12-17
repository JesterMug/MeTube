#!/bin/zsh
# Archives MeTube for iPhone/iPad, Apple TV and Mac and uploads each to TestFlight (internal testing).
# Uses the Apple account signed into Xcode; build numbers come from the time, so each upload is newer.
#
#   scripts/testflight.sh            # all platforms
#   scripts/testflight.sh iOS macOS  # just these
set -euo pipefail
cd "$(dirname "$0")/.."

if (( $# )); then platforms=("$@"); else platforms=(iOS tvOS macOS); fi

# An App Store Connect API key, when one is set up (~/.appstoreconnect/kotube.env and the key file
# beside it): used instead of Xcode's signed-in account, which a locked Mac can make unreadable.
auth=()
settings="$HOME/.appstoreconnect/kotube.env"
if [[ -r "$settings" ]]; then
  ASC_KEY_ID=$(grep -E '^ASC_KEY_ID=' "$settings" | cut -d= -f2- | tr -d '[:space:]"')
  ASC_ISSUER_ID=$(grep -E '^ASC_ISSUER_ID=' "$settings" | cut -d= -f2- | tr -d '[:space:]"')
  key="$HOME/.appstoreconnect/private_keys/AuthKey_${ASC_KEY_ID}.p8"
  if [[ -n "$ASC_KEY_ID" && -n "$ASC_ISSUER_ID" && -r "$key" ]]; then
    auth=(-authenticationKeyPath "$key" -authenticationKeyID "$ASC_KEY_ID" -authenticationKeyIssuerID "$ASC_ISSUER_ID")
    echo "Using the App Store Connect API key"
  elif [[ -n "$ASC_KEY_ID$ASC_ISSUER_ID" ]]; then
    echo "API key not complete (both IDs, and the key file in private_keys): using Xcode's account"
  fi
fi
# Nothing is uploaded unless KoTube's own checks pass.
scripts/check.sh || { echo "The checks failed: nothing was uploaded."; exit 1; }

build=$(date +%Y%m%d%H%M)
out="build/testflight/$build"
mkdir -p "$out"

for platform in $platforms; do
  echo "▶ $platform (build $build)"
  xcodebuild archive -project MeTube.xcodeproj -scheme MeTube -configuration Release \
    -destination "generic/platform=$platform" -archivePath "$out/MeTube-$platform.xcarchive" \
    CURRENT_PROJECT_VERSION="$build" -allowProvisioningUpdates "${auth[@]}" -quiet
  if ! xcodebuild -exportArchive -archivePath "$out/MeTube-$platform.xcarchive" \
    -exportOptionsPlist scripts/ExportOptions-TestFlight.plist -exportPath "$out/export-$platform" \
    -allowProvisioningUpdates "${auth[@]}" -quiet; then
    # The key can't sign (it needs the Admin role for cloud signing): Xcode's account, once.
    (( ${#auth} )) || exit 70
    echo "The API key couldn't sign this upload (an Admin key is needed for cloud signing): using Xcode's account"
    auth=()
    xcodebuild -exportArchive -archivePath "$out/MeTube-$platform.xcarchive" \
      -exportOptionsPlist scripts/ExportOptions-TestFlight.plist -exportPath "$out/export-$platform" \
      -allowProvisioningUpdates -quiet
  fi
  echo "✓ $platform uploaded"
done
echo "Done. Builds appear in App Store Connect › TestFlight after Apple finishes processing them (usually 5–30 minutes)."

# Everything is uploaded: clear the archives and debug builds away (the newest symbols are kept).
scripts/clean-builds.sh
