#!/bin/zsh
# Runs KoTube's own checks (library, sync, taste, Recap, History, imports and backups) in an unsigned Mac
# copy with a bundle ID and a home folder of its own: your library, settings and /Applications/KoTube.app are
# never touched. Exits 1 if any fails. scripts/testflight.sh runs this before it uploads anything.
set -euo pipefail
cd "$(dirname "$0")/.."

work=$(mktemp -d "${TMPDIR:-/tmp}/kotube-check.XXXXXX")
lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
app="$work/build/Build/Products/Debug/KoTube.app"
trap '"$lsregister" -u "$app" >/dev/null 2>&1 || true; rm -rf "$work"' EXIT

echo "▶ Building the checks"
nice -n 19 xcodebuild build -project MeTube.xcodeproj -scheme MeTube -configuration Debug \
  -destination 'platform=macOS,arch=arm64' -derivedDataPath "$work/build" \
  PRODUCT_BUNDLE_IDENTIFIER=dev.metube.uitest CODE_SIGNING_ALLOWED=NO -quiet

mkdir -p "$work/home/Library/"{"Application Support",Preferences,Caches} "$work/scratch"
failed=0
for check in library data; do
  log="$work/$check.log"
  flags=(--demo-silent); [[ $check == library ]] && flags+=(--demo-sample --demo-slow 1)
  # (Stopped after five minutes: a check that hangs is a failure too.)
  HOME="$work/home" CFFIXED_USER_HOME="$work/home" perl -e 'alarm 300; exec @ARGV' \
    "$app/Contents/MacOS/KoTube" $flags "--$check-check" "$work/scratch" > "$log" 2>&1 || failed=1
  grep '^✗' "$log" || true
  echo "$check: $(grep -c '^✓' "$log" || true) passed, $(grep -c '^✗' "$log" || true) failed"
  grep -q "^All $check checks passed" "$log" || { echo "✗ $check checks didn't finish"; failed=1; }
done
exit $failed
