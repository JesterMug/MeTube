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
**M0 — feasibility spike ✅ (2026-11-24)**
- Search, native playback and seeking verified.

**M1 — usable daily driver ✅ (2026-11-24)**
- Sidebar: Subscriptions feed, History, search results, subscribed channels.
- Subscription feed from channel RSS feeds (8 in parallel, exact upload dates); dozens of channels load in a few seconds.
- History grouped by day, with progress bars; resume where you left off (saved every 5 s).
- Watch page: channel row + Subscribe, expandable description, paged comments, "Up next" related column.
- Channel pages: banner, avatar, stats, Subscribe, infinite-scroll videos.
- File ▸ Import from FreeTube: imported subscriptions and history, resume positions included.
- `engine/test/smoke.mjs` (`npm test`): checks search, streams, related, comments, channel against live YouTube.
- Not yet checked: audio by ear, 4K/AV1, live streams, age-restricted videos.
  Feed has no durations (RSS doesn't include them) and includes Shorts.

## Roadmap
1. **M2 — Multi-platform project (macOS, iOS, tvOS)**
   - Move to an Xcode project (one multiplatform app target + shared code) generated from a
     checked-in spec, so it can be rebuilt reproducibly.
   - **Engine on JavaScriptCore instead of WKWebView**: tvOS has no WebKit. JSC exists on all
     three platforms; Swift supplies the few web APIs youtubei.js needs (fetch is already bridged;
     add URL/TextEncoder/atob/timers polyfills or bundle them via esbuild).
   - Platform UI: macOS sidebar (current); iOS tab bar + compact layouts; tvOS focus-driven grid
     and full-screen player (AVPlayerViewController).
   - Library sync between your devices: SwiftData + CloudKit (needs a paid developer account).
2. **M3 — SharePlay watch parties**
   - GroupActivities `WatchTogether` activity carrying the video ID.
   - `AVPlayerPlaybackCoordinator` keeps play/pause/seek in sync; each device streams on its own.
   - Start from FaceTime or Messages on Mac, iPhone and Apple TV.
   - Everyone in the call needs the app installed: friends get it via Ad Hoc builds (no review).
3. **M4 — Player polish**
   - Quality picker and default quality
   - Per-channel speed
   - Chapters
   - SponsorBlock
   - Keyboard shortcuts
4. **M5 — Organisation**
   - Playlists and Watch Later (+ FreeTube playlist import)
   - Subscription groups
   - Hide Shorts and hide watched videos
   - Durations in the feed
   - ⌘K command palette
5. **M6 — Never wait for fixes**
   - `scripts/update-engine.sh` bumps youtubei.js, rebuilds, runs `npm test`; optional daily run.
6. **Later**
   - Downloads for offline viewing
   - App icon
   - A fallback client if the iOS client stops returning direct URLs

## Apple account requirements
| Goal | Free Apple ID | Apple Developer Program ($99/yr) |
|---|---|---|
| Mac app for yourself | ✅ | ✅ |
| iPhone / Apple TV on your own devices | ✅ but re-install every 7 days | ✅ 1-year profiles |
| SharePlay (Group Activities entitlement) | Unconfirmed; test early in M2 | ✅ |
| Friends install the app | ❌ | ✅ **Ad Hoc**: register friends' device IDs (up to 100 per device type/year), no review. TestFlight external testers also work but need Beta App Review, which may reject a third-party YouTube client |
| iCloud sync between your devices | ❌ | ✅ |

## Risks
| Risk | Mitigation |
|---|---|
| YouTube changes the iOS client / requires PO tokens | Bump youtubei.js; fallback to other clients; FreeTube's BotGuard handling is a reference |
| Stream URLs expire (~6 h) | Re-fetch `video()` when a paused item fails to resume |
| HLS built from DASH has quirks on some videos | Fallback: AVMutableComposition of the video and audio assets |
| tvOS has no WKWebView | Move the engine to JavaScriptCore in M2 (works on all platforms) |
| SharePlay requires everyone to have the app | Ad Hoc builds for friends' registered devices; avoids App Review entirely |
