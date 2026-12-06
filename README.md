# MeTube: YouTube Player

A native YouTube player for iPhone, iPad, Mac and Apple TV, written in SwiftUI. You don't need a Google account. Your subscriptions, history and playlists stay in your own iCloud. On your devices the app is called **KoTube**.

<p align="center">
  <img src="docs/screenshots/iphone-downloads.png" width="260" alt="Downloads on iPhone, with Videos and Music sections">
  &nbsp;
  <img src="docs/screenshots/ipad-downloads.png" width="420" alt="Downloads on iPad">
</p>

## What it does

**Watching**
- Plays videos in the system player, with Picture in Picture, AirPlay, chapters, captions and a remembered speed for each channel.
- The quality you pick stays picked. Data Saver keeps it lower on mobile data.
- SponsorBlock skipping, DeArrow titles and dislike counts. Shorts can be hidden everywhere.
- Audio Only and a sleep timer. Songs can play as audio alone.
- Continue on another device: start on iPhone and pick up on the Mac or Apple TV.
- Watch together over SharePlay.

**Your library**
- Subscriptions without an account. Import them from YouTube (Google Takeout) or FreeTube.
- History by day, showing how long you watched. Watch Later, Liked, playlists you can arrange, and shared playlists.
- Profiles, each with its own library, picture and colour.
- Downloads for offline viewing, sorted into Videos and Music. Their top comments are kept to read without a connection.
- Everything syncs between your devices through your private iCloud database, with the library's fields encrypted.

**Made for you**
- Top Picks, Browse and Up Next built from what you watch, entirely on your devices.
- Pick for Me finds something by mood and length. Mixes of songs are made for the time of day.
- A weekly and yearly Recap of your watching.
- With Apple Intelligence on: better picks from what videos are about, searching your library in your own words, and Recap captions. It's all done on the device.
- Apple Music: songs from your library can join mixes, and videos can be found on Apple Music.

**Around the system**
- Widgets, Spotlight, Siri and Shortcuts, Apple TV Top Shelf, and new-video notifications (Time Sensitive for channels you choose).

## How it works

```
SwiftUI (iOS / iPadOS / macOS / tvOS)
   │
   ├── YouTubeEngine (Swift) ──► JavaScriptCore: engine.js (youtubei.js + polyfills)
   │        ▲                         │
   │        └──── URLSession ◄────────┘   Swift does all networking
   │
   ├── HLSSource: YouTube's MP4 streams → HLS playlists ──► AVPlayer
   ├── Feed: channel RSS feeds (fast, exact upload dates)
   └── SwiftData library ──► private iCloud (CloudKit)
```

- **Engine.** [youtubei.js](https://github.com/LuanRT/YouTube.js) runs inside JavaScriptCore on every platform, because tvOS has no WebKit. `engine/src/polyfills.js` supplies what a browser would. The bundle is rebuilt with `npm run build`, and an engine update can be downloaded without a new app version.
- **Playback.** Video and audio streams are turned into an HLS presentation served through `AVAssetResourceLoader`, so the system player handles seeking, quality, Picture in Picture and AirPlay.
- **Understanding.** `Packages/KoTubeUnderstanding` reads what a video is about (kind, field, subjects) from its title, description and captions. That feeds picks, mixes and Recap.

## Project layout

| Path | What's there |
|---|---|
| `MeTube/App` | App entry, intents and Siri, launch checks and debug demo data |
| `MeTube/Engine` | JavaScriptCore host, network bridge, models |
| `MeTube/Playback` | HLS generation, player, downloads |
| `MeTube/Library` | SwiftData models, iCloud sync, imports, backups |
| `MeTube/Intelligence` | Taste profile, picks, mixes, Recap, Apple Intelligence |
| `MeTube/Views` | Screens for every platform |
| `Packages/KoTubeUnderstanding` | Video understanding, with its own tests |
| `Widgets`, `TopShelf`, `EngineDownloader`, `Shared` | Extensions and code they share |
| `engine/` | Engine sources and the Node smoke test |
| `scripts/` | TestFlight upload, engine updates, cleanup |
| `tools/` | Hand-labelled cases for measuring video understanding |
| `PLAN.md`, `AUDIT.md` | Running design notes and the last code audit |

## Building

You need:
- Xcode 27, with the iOS, tvOS and macOS 27 SDKs.
- An Apple Developer account for iCloud sync, SharePlay and installing on devices. A free Apple ID can run it on a Mac and in the simulators.

Steps:
1. Open `MeTube.xcodeproj`, choose the **MeTube** scheme and set your own team under Signing.
2. Change the bundle ID (`dev.metube.app`) and the iCloud container to ones you own.
3. Build and run on any platform.

To rebuild the engine (needs Node.js):

```bash
cd engine && npm install && npm run build && npm test
```

### Checks and demo data (Debug builds)

Launch arguments fill the app with sample data for screenshots:
- `--demo-seed`: sample subscriptions.
- `--demo-continue`: Continue Watching.
- `--demo-downloads`: sample downloads.
- `--demo-tab <tab>`: open on a tab.

Built-in checks run and exit, so they can be scripted:
- `--library-check <folder>`: library, sync, taste and Recap logic.
- `--search-check`: library search.
- `--engine-check`: the engine against live YouTube.
- `--recap-write-check`: Recap writing.

The understanding package has its own tests:

```bash
cd Packages/KoTubeUnderstanding && swift test
```

## Privacy

- No account, no analytics, no tracking. The privacy manifest declares no tracking.
- Your library lives on your devices and in your own private iCloud database, with its fields encrypted. Nobody else, including the developer, can read it.
- Apple Intelligence features run on the device.
- Requests go to YouTube for videos and to SponsorBlock, DeArrow and Return YouTube Dislike for their features. Those services see the video IDs being looked up.

## Licence

GPL-3.0. See [LICENSE](LICENSE). The bundled youtubei.js is MIT-licensed.

This is an independent project. It isn't affiliated with, endorsed by or sponsored by YouTube or Google. YouTube is a trademark of Google LLC.
