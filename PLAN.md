# NativeTube — native macOS YouTube client (personal use)

_Started 2026-11-24. Replaces the FreeTube-fork plan (`../FREETUBE-FORK-PLAN.md`); the fork in
`../freetube-fork` still works and can serve as the everyday app until this one catches up._

## Architecture

```
SwiftUI views ──► YouTubeEngine (Swift) ──callAsyncJavaScript──► hidden WKWebView running engine.js
                        ▲                                              (youtubei.js + small API layer)
                        └──────── fetch bridge (URLSession) ◄──────────┘
WatchView ──► HLSSource: sidx index → byte-range HLS playlists (ntube://) ──► AVPlayer / AVPlayerView
```

- **Data:** youtubei.js runs unmodified inside a hidden WKWebView. Its `fetch` is replaced with a
  bridge to URLSession, so there's no CORS and headers like User-Agent are sent as-is.
- **Streams:** the iOS client returns ready-to-use URLs, so the fragile signature-deciphering
  step FreeTube needs is skipped.
- **Playback:** YouTube's separate fMP4 video and audio streams are turned into an HLS presentation
  (one variant per resolution plus an AAC audio group), served from memory via
  `AVAssetResourceLoader`. AVPlayer then handles seeking, adaptive quality, PiP, AirPlay and full
  screen natively.
- **Codecs:** H.264 up to 1080p everywhere, and AV1 up to 4K on Macs with hardware AV1 decoding (M3 and later).

## Layout
| Path | What |
|---|---|
| `engine/src/engine.js` | JS API layer over youtubei.js (`search`, `video`, …) |
| `engine/package.json` | youtubei.js version; `npm run build` → `Sources/NativeTube/Resources/engine.js` |
| `Sources/NativeTube/Engine/` | WKWebView host, fetch bridge, Codable models |
| `Sources/NativeTube/Playback/HLSSource.swift` | sidx parser + HLS playlist generator |
| `Sources/NativeTube/Views/` | SwiftUI: search grid, watch page, AVPlayerView wrapper |
| `scripts/build-app.sh` | Builds `build/NativeTube.app` (`--install` copies to /Applications) |

## Everyday commands
```bash
swift run                                   # quick dev run
./scripts/build-app.sh --install            # build + install the app
cd engine && npm i youtubei.js@latest && npm run build   # pull YouTube fixes the day they ship
```

## Status
**Milestone 0 — feasibility spike ✅ (2026-11-24)**
- Verified: search with thumbnails, durations and channel names; opening a video; native
  playback; seeking into the middle of a 28-minute video.
- Not yet checked: audio by ear, AV1/4K selection, live streams, age-restricted videos.

## Roadmap
1. **M1 — Usable daily driver**
   - Channel pages, related videos, comments
   - Local subscriptions and a subscription feed (SwiftData)
   - Watch history and resume position
   - Import subscriptions and history from FreeTube (`~/Library/Application Support/FreeTube/*.db`)
2. **M2 — Player polish**
   - Quality picker and default quality
   - Per-channel speed
   - Chapters
   - SponsorBlock
   - Keyboard shortcuts
   - Remember volume
3. **M3 — Organisation**
   - Playlists and Watch Later
   - Subscription groups
   - Hide Shorts and hide watched videos
   - ⌘K command palette
   - Sidebar navigation
4. **M4 — Never wait for fixes**
   - `scripts/update-engine.sh` bumps youtubei.js, rebuilds and runs a smoke test (search + stream probe)
   - Optional daily scheduled run
5. **Later**
   - Downloads for offline viewing
   - Proper app icon
   - Xcode project (via XcodeGen) if SwiftPM gets limiting
   - A fallback client if the iOS client stops returning direct URLs (e.g. ANDROID with decipher via youtubei.js `Platform.shim.eval`)

## Risks
| Risk | Mitigation |
|---|---|
| YouTube changes the iOS client / requires PO tokens | Bump youtubei.js; fallback to other clients; FreeTube's BotGuard handling is a reference |
| Stream URLs expire (~6 h) | Re-fetch `video()` when a paused item fails to resume |
| HLS built from DASH has quirks on some videos | Fallback: AVMutableComposition of the video and audio assets |
