# KoTube audit and plan

27 November 2026, at commit 38db86b (0.3.2 on TestFlight, 0.3.3 in progress).

## What this covers, and what it doesn't

**Read:** every area of the code (22,400 lines of Swift in 74 files), searched for crash-prone
constructs, error handling, threading, data access on the main thread, networking and security. A
strict data-race build of the whole app was run.

**Tested on screen:** iPhone and Apple TV simulators (earlier today: Home, Library, Recap, the player,
full screen, groups, import, backup, History, Search, Settings on TV) and the iPad simulator (Home,
Library, Channels, a channel, the watch page, Search, the sidebar).

**Not tested:**
- **The Mac app on screen.** Every Mac change this week (native titles, toolbar, sidebar) is only
  known to compile. This is the largest gap.
- **A real Apple TV, iPhone or iPad.** Simulators have no real TV, camera cut-out or remote.
- **Performance with instruments.** The performance findings below come from reading the code, not
  from measurements.
- Downloads, Picture in Picture, SharePlay, notifications, widgets, Shortcuts, comments, Pick for Me,
  light mode, large text sizes, VoiceOver, iPad split view and landscape.
- **The 5 crashes TestFlight reports on 0.3.1.** Xcode has not downloaded them and I can't open the
  Organizer with the access I have.

## Findings

### A. Bugs and crash risks

| # | Finding | Where | Confidence |
|---|---|---|---|
| A1 | **iPad: no way out of a video.** The watch page hides both bars, and the close button is only given to narrow (iPhone-width) layouts. In the iPad simulator neither edge swipe left the page; I had to relaunch. | `WatchView.swift:388`, `:653` | Seen in the simulator; a real iPad's swipe may differ |
| A2 | **The 5 TestFlight crashes on 0.3.1 are unread.** Cause unknown. | App Store Connect › Crashes | Unknown |
| A3 | A stream address from YouTube is force-unwrapped. A malformed one crashes the app mid-playback. | `HLSSource.swift:405` | Certain it would crash; unlikely input |
| A4 | If the library can't be opened even without iCloud (damaged file, full disk), the app stops at launch every time, with no way to recover. | `LibraryModels.swift:136` | Certain; rare |
| A5 | Three more force-unwraps on built URLs, and one on the speed list. Safe today, fragile if the inputs change. | `Downloads.swift:29`, `SponsorBlock.swift:33`, `WidgetShelf.swift:130`, `PlaybackSession.swift:531` | Low risk |
| A6 | The engine-update unpacker indexes into the downloaded archive without bounds checks. A malformed archive would crash. The download's checksum is verified first, which limits this. | `EngineLibrary.swift:144-180` | Low risk |

### B. Silent failures

| # | Finding | Where |
|---|---|---|
| B1 | **249 errors are discarded with `try?`, 38 of them when saving the library.** A failed save loses data without telling anyone or logging anything. | Across the app |
| B2 | Logging is mixed: the app's logger, `NSLog` and `print`. Five `print` calls ship in release builds, and `NSLog` writes video IDs to the system log. | `RecapWriter.swift:201`, `Taste.swift:175`, `LibrarySearch.swift:111`, `WatchView.swift:85,109,126`, `HLSSource.swift:469` |
| B3 | 20 places make network requests through the shared session, each with its own (or no) timeout and retry behaviour. | e.g. `HLSSource.swift:97-407` |

### C. Performance (from the code; not measured)

| # | Finding | Where |
|---|---|---|
| C1 | **History loads every history entry on the main thread and regroups them by day on each redraw.** A Takeout import can add thousands of entries. | `LibraryViews.swift:23`, `:130-139` |
| C2 | The command palette also loads the whole history when it opens. | `CommandPalette.swift:21` |
| C3 | While a video plays, a timer runs four times a second on the main thread and updates captions, chapters and several observed values. Each 15-second save then refreshes the progress map and rewrites the widget data. | `PlaybackSession.swift:149`, `:326-364`; `RootView.swift:350` |
| C4 | The Mac sidebar counts each playlist with its own database query on the main thread. | `MacSidebar.swift:110-118` |
| C5 | There are no performance measurements or budgets, so regressions go unnoticed. | — |

### D. Threading

The project builds in Swift 5 mode with minimal checking. A strict build gives 159 warnings: 122 are
noise from SwiftData's own macros, and about 14 are real. The real ones:

- `LibraryStore.isSyncing` is unprotected shared state (`LibraryModels.swift:141`).
- The feed parser shares one date formatter across concurrent tasks (`FeedService.swift:172`).
- Closures that cross threads capture non-thread-safe values in the engine, the HLS loader, the
  widget and the token provider (`YouTubeEngine.swift:147,202`, `HLSSource.swift:440`,
  `KoTubeWidgets.swift:102,107`, `PoTokenProvider.swift:111,126`).
- 19 callbacks assert they are on the main thread (`MainActor.assumeIsolated`). Each one crashes if
  the system ever calls it elsewhere. The download and player ones were checked and are delivered on
  the main queue; the WebKit and remote-command ones were not checked.

### E. No automated tests

There is no test target and no CI. The only checks are two debug harnesses run by hand
(`--library-check`, `--engine-check`). Every regression this week was found by eye: the New Group
freeze, white-on-white buttons, both chips animating, the Recap black edges, and A1 above.

### F. Design and consistency

| # | Finding |
|---|---|
| F1 | **iPad is the least finished.** Pages have no title at all now; the sidebar lists only the four tabs (the Mac's has playlists and channels), with every icon red. |
| F2 | 311 platform conditionals (`#if os`) are spread through the views. `WatchView` (955 lines) holds separate Apple TV and iPhone/Mac pages in one file; `RootView` (705 lines) holds navigation for all platforms. Changes for one platform routinely affect another. |
| F3 | Shared global objects (`NowPlaying.shared`, `PlaybackSession.current`, `DownloadManager.shared`, `ProfileState.shared` and others) make the logic hard to test in isolation. |
| F4 | 68 text sizes are fixed and don't follow the system text-size setting. No VoiceOver pass has been done. |
| F5 | The app is English only, with no string catalogue. |

### G. Release readiness

| # | Finding |
|---|---|
| G1 | No privacy manifest (`PrivacyInfo.xcprivacy`). Apple requires one for the App Store. |
| G2 | The app downloads and runs new versions of its YouTube library from npm. It verifies the checksum npm publishes and tests the new version before switching, but a compromised npm release would still run inside the app. This is a decision for you: keep auto-update, or only take versions shipped in app updates. |
| G3 | The release steps are manual. This week that produced a half-uploaded build and three attempts at 0.3.2. |
| G4 | Only OS version 27 is supported. |

## Plan

Each phase ends in a build you can try. Nothing later depends on skipping an earlier one.

### Phase 0: stop the bleeding (0.3.3)

1. Read the 5 crash reports and fix what they show. Needs you to open Xcode › Window › Organizer ›
   Crashes, or to allow me full control of Xcode.
2. A1: a close button on the iPad watch page, and confirm the swipe back works.
3. A3, A5: replace force-unwraps on outside data with errors the player already handles.
4. A4: if the library can't open, move the damaged file aside, start empty (iCloud refills it) and
   say so, instead of stopping.
5. Test the Mac app on screen: every sidebar item, the toolbar, a video, Recap, Settings.

**Done when:** no known way to crash or get stuck; Mac checked on screen; 0.3.3 uploaded.

### Phase 1: tests that run before every upload

1. A unit-test target for the logic that has no UI: Takeout import, Recap figures, backup and restore,
   the feed parser, the HLS playlist rewriting, the engine unpacker, For You ranking. The two harnesses
   move into it.
2. UI smoke tests on iPhone, iPad, Apple TV and Mac, using the demo data the app already has: open
   each tab, open a video, go back, open Recap, create a group. These would have caught A1 and the
   New Group freeze.
3. One script, `scripts/check.sh`, that builds all platforms with warnings as errors and runs both.
   The upload script refuses to run unless it passed.

**Done when:** one command proves the app builds, the logic is right and no screen traps or crashes.

### Phase 2: measured performance

1. Add signposts for launch, opening a video (tap to first frame), and tab switches. Record a
   baseline on a library with 5,000 history entries.
2. C1, C2: History and the palette load a page at a time, grouped off the main thread.
3. C3: measure the playback timer and the save refresh; trim what the numbers show.
4. C4: one grouped count instead of one per playlist.
5. Set budgets (for example: launch to feed under 1 s, tap to first frame under 1.5 s on Wi-Fi, no
   hitches over 50 ms while scrolling) and add them to the checks.

**Done when:** the budgets are written down, met, and checked by the script.

### Phase 3: robustness

1. B1: one save helper that logs every failure, and tells you when something you did wasn't saved.
2. B2: one logger everywhere; nothing identifying in the system log.
3. B3: one network client with shared timeouts and retry rules.
4. D: fix the 14 real threading warnings, then turn on strict checking so new ones can't be added.

**Done when:** no error is dropped silently and the strict build is clean.

### Phase 4: consistency on every device

1. F1: iPad gets page titles and the Mac's sidebar (playlists and channels).
2. F2: split `WatchView` and `RootView` per platform, sharing the model, so a TV change can't break
   the iPhone.
3. Apple TV: the screens not yet checked (search results, Settings pages, who's watching, comments).
4. F4: text follows the system size outside the player and Recap; a VoiceOver pass on each platform.
5. Light mode on every screen.

**Done when:** every screen on every device has been looked at and is in the smoke tests.

### Phase 5: release readiness

1. G1: privacy manifest.
2. G2: your decision on engine auto-update.
3. G3: one release script that bumps the version, runs the checks, archives, uploads all three and
   verifies each upload succeeded before reporting.
4. F5: move strings to a catalogue so the app can be translated later.

## Decisions needed from you

1. **Crash reports:** open the Organizer, or allow me full control of Xcode?
2. **Engine auto-update (G2):** keep, or ship engine versions only with app updates?
3. **Order:** I recommend Phase 0 then Phase 1 before any new features, because every round of
   fixes this week introduced something that only you caught.
