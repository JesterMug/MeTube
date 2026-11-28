#!/bin/zsh
# Packages the engine built into the app (engine.js, youtubei.js, potoken.js, engine-info.json) as
# KoTube's Apple-hosted asset pack "engine". Upload the .aar it makes with `xcrun altool
# --upload-asset-pack` (your App Store Connect account; the command is printed at the end); devices
# then download it themselves, with no app update, and KoTube runs it once
# it's newer than the engine it was built with (see MeTube/Engine/EnginePack.swift).
#
#   scripts/make-engine-pack.sh            build the engine (npm run build), then the pack
#   scripts/make-engine-pack.sh --no-build package the engine files as they are
#   scripts/make-engine-pack.sh --test     the engine as it is, under a newer revision (the pack's
#                                          copy only; the app's own is untouched): checks that
#                                          installed builds pick up an Apple-hosted pack
#
# The pack lands in build/asset-packs/engine-<revision>.aar.
set -euo pipefail
ROOT="${0:A:h:h}"
export PATH="$HOME/.local/node/bin:$PATH"

if [[ "${1:-}" != "--no-build" && "${1:-}" != "--test" ]]; then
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
if [[ "${1:-}" == "--test" ]]; then
  REVISION=$(date -u +%Y%m%d%H%M)
  python3 -c "import json,sys; info=json.load(open(sys.argv[1])); info['revision']=int(sys.argv[2]); open(sys.argv[1],'w').write(json.dumps(info, separators=(',', ':'))+'\n')" \
    "$STAGE/KoTubeEngine/engine-info.json" "$REVISION"
fi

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
echo "✓ build/asset-packs/engine-$REVISION.aar (engine revision $REVISION). Upload it (Transporter 1.4.5 freezes on asset packs):"
echo "  xcrun altool --upload-asset-pack build/asset-packs/engine-$REVISION.aar --apple-id <KoTube's Apple ID> -u <Apple Account email> --wait"
