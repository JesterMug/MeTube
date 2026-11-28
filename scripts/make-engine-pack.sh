#!/bin/zsh
# Packages the engine built into the app (engine.js, youtubei.js, potoken.js, engine-info.json) as
# KoTube's Apple-hosted asset pack "engine". Upload the .aar it makes with Transporter (your App Store
# Connect account); devices then download it themselves, with no app update, and KoTube runs it once
# it's newer than the engine it was built with (see MeTube/Engine/EnginePack.swift).
#
#   scripts/make-engine-pack.sh            build the engine (npm run build), then the pack
#   scripts/make-engine-pack.sh --no-build package the engine files as they are
#
# The pack lands in build/asset-packs/engine-<revision>.aar.
set -euo pipefail
ROOT="${0:A:h:h}"
export PATH="$HOME/.local/node/bin:$PATH"

if [[ "${1:-}" != "--no-build" ]]; then
  (cd "$ROOT/engine" && npm run -s build)
fi

RES="$ROOT/MeTube/Resources"
REVISION=$(python3 -c "import json,sys; print(json.load(open(sys.argv[1]))['revision'])" "$RES/engine-info.json")
OUT="$ROOT/build/asset-packs"
STAGE=$(mktemp -d)
trap 'rm -rf "$STAGE"' EXIT
mkdir -p "$STAGE/KoTubeEngine" "$OUT"
for file in engine.js youtubei.js potoken.js engine-info.json; do
  cp "$RES/$file" "$STAGE/KoTubeEngine/$file"
done

# Downloaded with the app (and its updates) where it can be, and kept current by the system after.
cat > "$STAGE/manifest.json" <<JSON
{
  "assetPackID": "engine",
  "downloadPolicy": { "prefetch": { "installationEventTypes": ["firstInstallation", "subsequentUpdate"] } },
  "fileSelectors": [ { "directory": "KoTubeEngine" } ],
  "platforms": ["iOS", "macOS", "tvOS"]
}
JSON

(cd "$STAGE" && xcrun ba-package package manifest.json --output-path "$OUT/engine-$REVISION.aar")
echo "✓ build/asset-packs/engine-$REVISION.aar (engine revision $REVISION). Upload it with Transporter."
