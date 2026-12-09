#!/bin/zsh
# Clears away every build of KoTube on this Mac except the one you use: the app in /Applications
# (from TestFlight) and whatever is installed on your own devices are never touched.
#
# Removed: the archives scripts/testflight.sh made, Xcode's own archives of the app (moved to the
# Trash, since those were made by hand), Xcode's build folder for the project, the build caches in
# build/, and the test copies installed in simulators. The newest upload's crash symbols are kept,
# zipped, in build/symbols: without them a crash report from that build can't be read.
#
#   scripts/clean-builds.sh                    # run by scripts/testflight.sh after a full upload
#   scripts/clean-builds.sh <build folder>…    # also removes these (xcodebuild -derivedDataPath folders)
set -uo pipefail
cd "$(dirname "$0")/.."

bundle="dev.metube.app"
lsregister="/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister"
freed_before=$(df -k . | awk 'NR==2 { print $4 }')

# Launch Services remembers every copy it has seen (and can open the wrong one for a link or a
# widget): forget all of them but the one in /Applications, while the copies are still on disk.
"$lsregister" -dump 2>/dev/null | sed -nE 's/^path: *(.*(KoTube|MeTube)\.app) \(0x[0-9a-f]+\)$/\1/p' | sort -u | while read -r app; do
  [[ "$app" == /Applications/* ]] || "$lsregister" -u "$app" >/dev/null 2>&1
done

# Archives from scripts/testflight.sh: keep the symbols of every upload folder still here (a platform
# uploaded again on its own makes a folder of its own, and the first one's symbols matter as much),
# then remove the archives. Older zips go: they were kept by the uploads before.
cleared=false
for folder in $(ls -d build/testflight/*(N/) 2>/dev/null | sort); do
  archives=("$folder"/MeTube-*.xcarchive(N))
  # (Nothing to keep in a folder whose archive failed.)
  (( ${#archives} )) && [[ -d "${archives[1]}/dSYMs" ]] || continue
  version=$(/usr/libexec/PlistBuddy -c "Print :ApplicationProperties:CFBundleShortVersionString" "${archives[1]}/Info.plist" 2>/dev/null || echo unknown)
  mkdir -p build/symbols
  if ! $cleared; then rm -f build/symbols/*.zip(N); cleared=true; fi
  (cd "$folder" && zip -qry "../../symbols/KoTube-$version-${folder:t}.zip" MeTube-*.xcarchive/dSYMs)
  echo "✓ kept crash symbols for $version (${folder:t}) in build/symbols"
done
rm -rf build/testflight

# Archives made in Xcode itself (Product › Archive): to the Trash, not deleted outright.
for archive in "$HOME"/Library/Developer/Xcode/Archives/*/(MeTube|KoTube)*.xcarchive(N); do
  mv "$archive" "$HOME/.Trash/${archive:t:r} $(date +%H%M%S).xcarchive" && echo "✓ moved to the Trash: ${archive:t}"
done
rmdir "$HOME"/Library/Developer/Xcode/Archives/*(N/^F) 2>/dev/null

# Debug builds: Xcode's build folders for the project, and the caches xcodebuild leaves in build/.
rm -rf "$HOME"/Library/Developer/Xcode/DerivedData/(MeTube|KoTube|RecapProbe)-*(N)
rm -rf build/*.noindex(N) build/SDKExplicitPrecompiledModules build/Logs build/info.plist

# Build folders named on the command line, only if that's what they are.
for folder in "$@"; do
  if [[ -d "$folder/Build" || -d "$folder/ModuleCache.noindex" || -d "$folder/SourcePackages" || -d "$folder/Logs" ]]; then
    rm -rf "$folder"
  else
    echo "– left alone (not a build folder): $folder"
  fi
done

# Test copies in simulators that are running. One that's off is never started for this: every start and
# stop makes the simulator's own system services crash, each with a "quit unexpectedly" report on the
# Mac, and another session may be keeping it off on purpose. Its copy goes the next time it's running.
for app in "$HOME"/Library/Developer/CoreSimulator/Devices/*/data/Containers/Bundle/Application/*/(KoTube|MeTube).app(N); do
  device=${${app#*/CoreSimulator/Devices/}%%/*}
  state=$(xcrun simctl list devices | grep "$device" | grep -oE "\((Booted|Shutdown)\)" | head -1)
  if [[ "$state" != "(Booted)" ]]; then
    echo "– left in simulator $device (it's off, and isn't started just for this)"
    continue
  fi
  xcrun simctl terminate "$device" "$bundle" >/dev/null 2>&1
  xcrun simctl uninstall "$device" "$bundle" && echo "✓ removed the test copy from simulator $device"
done

freed_after=$(df -k . | awk 'NR==2 { print $4 }')
echo "Done. About $(( (freed_after - freed_before) / 1024 )) MB freed. /Applications/KoTube.app and your devices were not touched."
