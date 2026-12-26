#!/bin/zsh
# MeTube: refresh the youtubei.js copy built into the app.
#
# The app updates youtubei.js by itself (EngineUpdater: checks npm twice a day, tests a new release
# against YouTube, then switches). This script is the developer-side companion: it moves the
# built-in fallback copy forward so fresh installs start current.
#
#   scripts/update-engine.sh            update youtubei.js if a newer release exists, then verify
#   scripts/update-engine.sh --check    only verify the current engine against YouTube (no changes)
#   scripts/update-engine.sh --force    rebuild, verify and reinstall even if nothing is newer
#   scripts/update-engine.sh --version 18.4.0   try a specific youtubei.js release
#   add --no-install to skip reinstalling the apps, --no-push to keep the commit local
#
# Steps: install the new youtubei.js → rebuild engine.js → Node smoke tests against live YouTube →
# signed Mac build → in-app engine check on JavaScriptCore → install to /Applications and any reachable
# iPhone/Apple TV → commit and push. If any check fails, the engine files are restored to the last
# working version and a notification says what broke. Every run is logged to
# ~/Library/Logs/MeTube/update-engine.log.

set -u
setopt pipefail

ROOT="${0:A:h:h}"
ENGINE="$ROOT/engine"
LOG_DIR="$HOME/Library/Logs/MeTube"
LOG="$LOG_DIR/update-engine.log"
DERIVED="$ROOT/build/DerivedData"
export PATH="$HOME/.local/node/bin:$HOME/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"

MODE=update INSTALL=1 PUSH=1 TARGET_VERSION=""
while (( $# )); do
  case "$1" in
    --check) MODE=check ;;
    --force) MODE=force ;;
    --version) TARGET_VERSION="$2"; MODE=force; shift ;;
    --no-install) INSTALL=0 ;;
    --no-push) PUSH=0 ;;
    -h|--help) sed -n '2,16p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 2 ;;
  esac
  shift
done

mkdir -p "$LOG_DIR"
exec > >(tee -a "$LOG") 2>&1
echo
echo "=== $(date '+%Y-%m-%d %H:%M:%S') update-engine ($MODE) ==="

notify() {  # title, message
  osascript -e "display notification \"${2//\"/\\\"}\" with title \"${1//\"/\\\"}\"" >/dev/null 2>&1 || true
}
step() { echo "→ $*"; }

ENGINE_FILES=(engine/package.json engine/package-lock.json MeTube/Resources/engine.js MeTube/Resources/youtubei.js)
restore_engine() {
  step "Restoring the last working engine"
  git -C "$ROOT" checkout -- "${ENGINE_FILES[@]}"
  (cd "$ENGINE" && npm ci --ignore-scripts --silent >/dev/null 2>&1)
}
fail() {  # message
  echo "✗ $1"
  notify "MeTube engine check failed" "$1. Details: ~/Library/Logs/MeTube/update-engine.log"
  exit 1
}

cd "$ROOT" || exit 1

# Never mix this run's commit with someone's unfinished engine edits.
if [[ $MODE != check ]] && [[ -n "$(git status --porcelain -- "${ENGINE_FILES[@]}" engine/src engine/test)" ]]; then
  fail "Engine files have uncommitted changes; commit or stash them first"
fi

CURRENT=$(cd "$ENGINE" && node -p "require('./node_modules/youtubei.js/package.json').version" 2>/dev/null || echo none)
LATEST=$(cd "$ENGINE" && npm view youtubei.js version 2>/dev/null)
[[ -n $TARGET_VERSION ]] && LATEST=$TARGET_VERSION
echo "youtubei.js installed: $CURRENT, available: ${LATEST:-unknown}"

if [[ $MODE == update && ( -z $LATEST || $LATEST == $CURRENT ) ]]; then
  MODE=check
  echo "Already up to date; checking that the current engine still works."
fi

# ---------- check only: is YouTube still compatible with what we ship? ----------
if [[ $MODE == check ]]; then
  step "Smoke tests against live YouTube"
  (cd "$ENGINE" && npm test) || fail "YouTube changed something the current engine can't handle (youtubei.js $CURRENT). No newer youtubei.js is out yet"
  echo "✓ Engine healthy (youtubei.js $CURRENT)"
  exit 0
fi

# ---------- update ----------
step "Installing youtubei.js@$LATEST"
(cd "$ENGINE" && npm install --ignore-scripts --silent "youtubei.js@$LATEST") || { restore_engine; fail "Couldn't install youtubei.js $LATEST"; }

step "Building engine.js"
(cd "$ENGINE" && npm run -s build) || { restore_engine; fail "youtubei.js $LATEST didn't bundle"; }

step "Smoke tests against live YouTube"
(cd "$ENGINE" && npm test) || { restore_engine; fail "youtubei.js $LATEST failed the smoke tests; kept $CURRENT"; }

step "Building the signed Mac app"
xcodebuild -project MeTube.xcodeproj -scheme MeTube -configuration Release -destination "platform=macOS" \
  -derivedDataPath "$DERIVED" -allowProvisioningUpdates build -quiet \
  || { restore_engine; fail "The Mac app didn't build with youtubei.js $LATEST; kept $CURRENT"; }
APP="$DERIVED/Build/Products/Release/KoTube.app"

step "Engine check inside the app (JavaScriptCore)"
"$APP/Contents/MacOS/KoTube" --engine-check || { restore_engine; fail "youtubei.js $LATEST failed inside the app; kept $CURRENT"; }

if (( INSTALL )); then
  step "Installing to /Applications"
  osascript -e 'quit app "KoTube"'; osascript -e 'quit app "MeTube"' >/dev/null 2>&1; sleep 1
  rm -rf /Applications/MeTube.app /Applications/KoTube.app && cp -R "$APP" /Applications/ && codesign --verify --deep --strict /Applications/KoTube.app \
    && echo "  Mac: installed" || echo "  Mac: install failed"

  # iPhone and Apple TV, if they're reachable (cable, or the same network once paired).
  xcrun devicectl list devices 2>/dev/null | awk '/physical/ && /(connected|available)/' | while read -r line; do
    udid=$(echo "$line" | grep -oE '[0-9A-F]{8}-[0-9A-F]{16}' | head -1)
    [[ -z $udid ]] && continue
    if echo "$line" | grep -q AppleTV; then products=Release-appletvos; else products=Release-iphoneos; fi
    name=$(echo "$line" | awk -F'  +' '{print $1}')
    if xcodebuild -project MeTube.xcodeproj -scheme MeTube -configuration Release -destination "id=$udid" \
         -derivedDataPath "$DERIVED" -allowProvisioningUpdates -allowProvisioningDeviceRegistration build -quiet \
       && xcrun devicectl device install app --device "$udid" "$DERIVED/Build/Products/$products/KoTube.app" >/dev/null 2>&1; then
      echo "  $name: installed"
    else
      echo "  $name: skipped (not reachable or build failed)"
    fi
  done
fi

if [[ $CURRENT != $LATEST ]]; then
  step "Committing"
  git add -- "${ENGINE_FILES[@]}"
  git commit -q -m "Engine: youtubei.js $CURRENT → $LATEST

Smoke tests and the in-app engine check passed (scripts/update-engine.sh)." && echo "  committed"
  if (( PUSH )); then git push -q && echo "  pushed" || echo "  push failed (commit kept locally)"; fi
  notify "MeTube engine updated" "youtubei.js $CURRENT → $LATEST passed every check and is installed."
else
  echo "  version unchanged; nothing to commit"
fi
echo "✓ Done"
