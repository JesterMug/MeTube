# MeTube — native YouTube client for Mac, iPhone and Apple TV (personal use)

_Started 2026-11-24 (as NativeTube). Bundle ID `dev.metube.app`, minimum OS 27 everywhere._

## Architecture

```
SwiftUI (macOS / iOS / tvOS) ──► YouTubeEngine (Swift) ──__engineCall──► JavaScriptCore: engine.js
                                       ▲                                   (polyfills + youtubei.js + API layer)
                                       └──── __hostPost → URLSession ◄─────┘
WatchView ──► HLSSource: sidx index → byte-range HLS playlists (metube://) ──► AVPlayer (system player UI)
FeedModel ──► channel RSS feeds (Shorts removed)          SwiftData library (subscriptions, history)
```

- **Engine:** youtubei.js runs in JavaScriptCore on every platform (tvOS has no WebKit).
  `engine/src/polyfills.js` supplies URL, TextEncoder, timers, base64, randomness and fetch
  classes; Swift does the networking. The same bundle runs under Node for `npm test`.
- **Streams:** iOS client URLs need no deciphering. Fragmented-MP4 video and audio are turned
  into an HLS presentation (one variant per resolution + AAC group) served via
  AVAssetResourceLoader, so the system player handles seeking, quality, PiP, AirPlay.
- **Design:** Liquid Glass per Apple's HIG: glass only on navigation and controls, content stays
  content. One `TabView(.sidebarAdaptable)`: glass sidebar (Mac/iPad), floating tab bar
  (iPhone, minimizes on scroll), top navigation (Apple TV), semantic search tab.

## Layout
| Path | What |
|---|---|
| `MeTube.xcodeproj` | One multiplatform app target (synchronized folders), automatic signing |
| `MeTube/App/` | App entry, `EngineCheck` (`--engine-check`, `--feed-check`), debug `DemoLaunch` |
| `MeTube/Engine/` | JavaScriptCore host + network bridge, Codable models |
| `MeTube/Playback/HLSSource.swift` | sidx parser + HLS playlist generator |
| `MeTube/Library/` | SwiftData models, RSS feed, FreeTube importer (macOS) |
| `MeTube/Views/` | Root tabs, grids/cards, feed/history/channel, watch page (tvOS variant), platform adapters |
| `Config/` | Entitlements (SharePlay), Info.plist additions (background audio) |
| `engine/` | `src/engine.js`, `src/polyfills.js`, `test/smoke.mjs`; `npm run build` → `MeTube/Resources/engine.js` |

## Everyday commands
```bash
# Mac app → /Applications
xcodebuild -project MeTube.xcodeproj -scheme MeTube -configuration Release -destination platform=macOS -derivedDataPath build/DerivedData -allowProvisioningUpdates build && cp -R build/DerivedData/Build/Products/Release/MeTube.app /Applications/
# Engine health (also: --feed-check)
/Applications/MeTube.app/Contents/MacOS/MeTube --engine-check
# Pull YouTube fixes the day they ship
cd engine && npm i youtubei.js@latest && npm run build && npm test
# Simulator demo launch args (Debug): --demo-seed, --demo-tab history, --demo-search "query", --demo-video <id>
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

**M2 — Multi-platform + Liquid Glass ✅ (2026-11-24)**
- Engine moved to JavaScriptCore; passes all checks on Mac, runs in iPhone and Apple TV simulators.
- Xcode project, signed on your team; SharePlay entitlement granted in the Mac profile.
- Verified in the running apps: Mac (feed, channel hero, watch page), iPhone (feed, watch page,
  playback), Apple TV (focus grid, full-screen playback).
- Shorts removed from feed, search, related and channel pages.
- Not yet: iCloud sync (tvOS library is local and can be purged), real-device installs, app icon.

## Roadmap
1. ~~**M2 — Multi-platform project (macOS, iOS, tvOS)**~~ done; remaining items move to M2.5:
   - Move to an Xcode project (one multiplatform app target + shared code) generated from a
     checked-in spec, so it can be rebuilt reproducibly.
   - **Engine on JavaScriptCore instead of WKWebView**: tvOS has no WebKit. JSC exists on all
     three platforms; Swift supplies the few web APIs youtubei.js needs (fetch is already bridged;
     add URL/TextEncoder/atob/timers polyfills or bundle them via esbuild).
   - Platform UI: macOS sidebar (current); iOS tab bar + compact layouts; tvOS focus-driven grid
     and full-screen player (AVPlayerViewController).
   - ~~**M2.5:** library sync, app icon~~ done (2026-11-24):
     - Subscriptions and history sync through the private iCloud database (`iCloud.dev.metube.app`,
       SwiftData `cloudKitDatabase: .private`). Models have defaults and no unique constraints;
       `LibraryStore.mergeDuplicates` folds copies at launch and on every remote change.
       Verified on the Mac: setup, import and export succeeded, all 448 records uploaded.
       Unsigned or `--no-cloud` runs stay local. A pre-sync backup of the Mac library is in
       `~/Library/Application Support/MeTube-backup-2026-11-24`.
     - Apple TV keeps its store in caches; if tvOS purges it, iCloud restores it.
     - App icon: Liquid Glass `MeTube/Resources/AppIcon.icon` (Mac, iPhone) and a layered
       `AppIcon-TV.brandassets` stack plus Top Shelf images (Apple TV).
     - Installed on an iPhone and an Apple TV (Release, development-signed; profiles last a year):
       `xcodebuild … -configuration Release -destination "id=<UDID>" -allowProvisioningUpdates
       -allowProvisioningDeviceRegistration build`, then `xcrun devicectl device install app --device <UDID> <app>`.
2. ~~**M3 — SharePlay watch parties**~~ built (2026-11-24), needs a real call to confirm:
   - `MeTube/SharePlay/SharePlay.swift`: `WatchTogether` activity (video ID, title, channel), with a
     YouTube fallback URL for friends without MeTube and hand-off to Apple TV from an iPhone call.
   - `SharePlayModel` joins sessions, opens the group's video on every device, and attaches the
     watch page's player to `AVPlayerPlaybackCoordinator` (items identified by video ID), so play,
     pause and seek stay in step while each device streams on its own.
   - SharePlay is a button in the player. In a FaceTime call it starts at once; otherwise the system's
     people sheet (`GroupActivitySharingController`) starts the call. During a session it shows who's
     watching, "Watch This Together" for a different video, and "Leave SharePlay". Apple TV has it in the
     player's bar during a call.
   - Every Share sheet carries the video for SharePlay too (`SharedVideo`). The system offers SharePlay
     there by itself, and with only a link it says "Choose Content to Use SharePlay".
   - Whatever video anyone goes to, everyone goes to, until SharePlay ends: Next, a playlist moving on, one
     opened by hand (`SharePlayModel.opened`). When a video ends, only the device whose videos these are
     moves the group on (`GroupTurns`), and it tells the others what it has next, so Next goes there for them too.
   - YouTube's player is kept in step as well (`EmbeddedTogether`, on `AVDelegatingPlaybackCoordinator`): it
     carries out the group's orders, is moved when it drifts (`GroupPace`), and catches up after an advert.
   - Joining follows the group's position instead of your saved resume point; leaving the page detaches
     your player so it doesn't pause everyone.
   - Verified: builds on all three platforms; on the Mac the share sheet offers SharePlay.
     Not yet verified: an actual session (needs a FaceTime call with a second Apple ID).
   - Friends need the app: Ad Hoc builds once their devices are registered (UDIDs).
3. ~~**M4 — Player polish**~~ done (2026-11-24):
   - **Quality:** maximum-quality setting plus a per-video menu (watch page toolbar; Apple TV transport bar).
     The player starts on the best variant at or under the limit and adapts below it.
   - **Speed:** system speed menus on every platform plus our menu; the last speed you choose for a channel
     is remembered (`ChannelSettings`, synced through iCloud). Default speed is in Settings.
   - **Chapters:** creator, auto or description-timestamp chapters (`watchExtras.chapters`). A scrolling row
     on Mac/iPhone follows the playing chapter; Apple TV has a Chapters menu in the transport bar.
   - **SponsorBlock:** hash-prefix lookups; sponsor, self-promo and interaction reminders skip by default
     (other categories are in Settings). A glass "Skipped … · Undo" notice appears over the player, or
     "Undo Skip" as a contextual action on Apple TV.
   - **Keyboard (Mac/iPad):** Space/K, J/L, ←/→, < >, [ ] on the watch page; ⌥⌘ versions in the
     Playback menu.
   - **Settings:** a Settings window on the Mac (⌘,) and a Settings tab on iPhone and Apple TV.
   - Verified: the SponsorBlock skip (1:05→1:18) on Mac, iPhone and Apple TV simulators, chapter row and
     Next Chapter, per-channel speed saved and reset. Debug: `--demo-video <id> --demo-at <seconds>`.
4. ~~**M5 — Organisation**~~ done (2026-11-24):
   - **Watch Later and playlists** (`Playlist`, `PlaylistItem`, synced; flat items keyed by playlist ID).
     Save from any video's context menu or the watch page's Save menu (Apple TV: long-press, or the
     Watch Later button on the detail page). Playlist pages: rename, delete, and Remove Watched Videos.
     Mac sidebar lists Watch Later and every playlist; iPhone and Apple TV get a Library tab (with History).
   - **FreeTube import** now brings playlists too, with Watch Later mapped to Watch Later. It's safe to run
     again because IDs come from FreeTube's.
   - **Channel groups** (`ChannelGroup`): filter the feed by group from the feed's Filter menu (chips on
     Apple TV); manage them in Edit Groups or from a channel page's Groups menu.
   - **Hide Watched** filter (finished = 90%+). Shorts were already removed in M1.
   - **Durations in the feed:** fetched per card as it appears (four at a time), cached in Caches.
   - **⌘K Go To palette** (Mac and iPad): tabs, playlists, groups, channels, recent videos, or a
     YouTube search. Debug: `--demo-palette <query>`.
   - Not exercised by hand: the Filter and Groups menus and the Groups editor (toolbar menus can't be
     driven in the background); everything else above was checked in the running app.
5. ~~**M6 — Never wait for fixes**~~ done (2026-11-24), inside the app:
   - youtubei.js is no longer compiled into engine.js. `engine.js` holds MeTube's glue and polyfills, and
     youtubei.js is a separate script made from its published browser bundle
     (`engine/scripts/make-lib.mjs` → `MeTube/Resources/youtubei.js`).
   - `EngineUpdater` (every device, no rebuild): at launch and every 12 hours it asks npm for the latest
     youtubei.js. A newer one is downloaded and checked against npm's SHA-512. Then it's converted the same way and
     tested in a separate engine against live YouTube (search, a stream segment at 90%, watch page,
     channel). Only then does the app switch, live, without a restart. A release that fails is kept out for a
     day; a downloaded library that won't load falls back to the built-in copy. Files are in
     Application Support/MeTube/Engine (Caches on Apple TV).
   - Settings › YouTube Engine shows the running version, last check, Check for Update, and Use Built-In
     Version. Debug: `MeTube --engine-update [version]`.
   - Verified: 18.2.0 downloaded, verified, tested and switched live; 16.0.1 loaded but failed playback and
     channel checks and was rejected; 1.4.5 (no browser bundle) rejected; latest reported up to date.
     Added an EventTarget polyfill that older and possibly future releases need.
   - `scripts/update-engine.sh` remains as a developer tool to move the built-in copy forward. The daily
     launch agent was removed: updating is the app's job.
6. ~~**Redesign (Liquid Glass, roomy)**~~ done (2026-11-24), from the approved concept
   (https://claude.ai/artifact/FM36GEqmUr5PaBN9L4CW8Q):
   - **MeTube's own player on Mac and iPhone** (`Views/Player/`): AVPlayerLayer + glass controls that auto-hide;
     scrubber with chapter segments, buffered range, green SponsorBlock spans and hover preview; a
     quality menu like YouTube's (real resolutions from the manifest, "Auto · now 1080p60", HD badge),
     speed, audio track, captions, sponsor toggle (popover on Mac, sheet on iPhone); Picture in Picture;
     full screen (own window on Mac, landscape cover on iPhone). Keys: Space/K, J/L, ←/→, < >, [ ], M, C,
     F, I, ? (one table in `PlayerShortcuts.swift`), plus a Playback menu.
   - **Captions**: YouTube json3 → cues drawn by MeTube on Mac/iPhone; on Apple TV the tracks are added to
     the HLS master as a subtitle group (WebVTT anchored with X-TIMESTAMP-MAP to the TS start PTS).
   - **Look**: dark, roomier layout, channel avatars on every card and in the Mac sidebar, Continue
     Watching row, glass filter chips, ambient glow behind the player. iPhone: custom floating glass tab
     bar (Home, Library, Channels) with Search detached, channel avatar strip, Library tiles; the bar
     hides on the watch page. Apple TV: top tab bar, Continue Watching hero, avatar strip, roomy tiles.
   - Zero warnings in clean builds on all three platforms.
7. ~~**YouTube import (Google Takeout)**~~ done (2026-11-25): `Library/TakeoutImporter.swift` reads an
   unzipped Takeout folder (a .zip too on the Mac): subscriptions.csv, playlist CSVs (Watch later → Watch
   Later, Liked videos and others as playlists), watch-history.json (ads and YouTube Music skipped).
   Merges without duplicates, then fills in video titles (YouTube oEmbed) and channel avatars in the
   background. Mac: Library › Import from YouTube (Google Takeout)…; Mac and iPhone: Settings › Import.
   Test without touching the library: `MeTube --takeout-check <folder>`.
8. **Later**
   - Downloads for offline viewing
   - PO-token generation (BotGuard in a hidden WKWebView) if the visionOS HLS route closes; Apple TV
     would need another route because tvOS has no web view
   - "Play All" / autoplay next for playlists
   - Ad Hoc builds for friends (needs their device UDIDs)
**0.3.5** (2026-11-27, the user's call): what has been built since 0.3.4 includes new features (playlists that play, Continue Listening, Found on Apple Music, Siri, Replay), so it ships as 0.3.5 with its own What's New, not as a build of 0.3.4.

**Versions** (decided 2026-11-27): small fixes keep the version and go out as a new build (the
build number is the upload's date and time); the version changes only when there is something worth
listing in What's New, which is shown per version. Items 9–12 and 14 below are fixes (13, Siri, 15, playlists, and 17, Apple Music, are features and get their own versions; 16 is small enough to ride along): they ship as new
builds of 0.3.4 unless one of them earns a line in What's New.

**Shared playlists (built 2026-11-27, not uploaded).** `Library/SharedPlaylists.swift` and
`Views/SharedPlaylistViews.swift`: one CloudKit zone per shared playlist in the owner's private
database (`shared-<uuid>`), a zone-wide `CKShare`, one record per video; participants read it from
their shared database. Account-wide (every profile sees them). Proven against iCloud's development
environment by `KoTube --shared-playlist-check` (development-signed Mac build): create, read back,
add, remove, rename, share, re-share after Stop Sharing, delete. **Not proven, needs two Apple
Accounts:** inviting, accepting an invitation (iPhone/iPad scene delegate, Mac app delegate),
read-only versus can-edit, leaving, and the system sharing sheet on each platform. **Before
uploading:** deploy the schema again (new record types `SharedPlaylist`, `SharedPlaylistItem`).
Known gaps: changes arrive by re-reading every 15 s while a shared playlist's page is open (no push
subscription yet); an install updated over an older one may need the app quit and reopened once
before invitations open it; Apple TV shows and plays shared playlists but can't share or join;
SharePlay moves on through a playlist, but the list itself isn't shown to the others.

**Where the list stands (2026-11-27, end of day):** built and pushed, not uploaded: the profile
setup fixes and sharper photos (9), sharper widget artwork (part of 10), the fixes in 14, playlists
playing as playlists (first part of 15), everything in 16, Siri's extra actions and entities (part
of 13: no on-screen awareness or assistant schemas yet, Apple's docs for 27.2/27.3 still unread),
and Found on Apple Music by name (17: no Shazam route yet). Not started: the rest of the image audit
(10), syncing for updaters (11), saving the Recap's pictures and sound (12), shared playlists and
SharePlay for lists (15). Still unseen on screen: Replay, the mini player stepping aside, the Recap
tap and skip fixes, list search, and all of it on Mac, iPad and Apple TV.

9. **Next up: profiles across devices** (asked 2026-11-27, not started)
   - **The setup sheet shows for a moment on a device whose profile was already set up elsewhere.**
     It waits up to 8 s for iCloud's first import, then asks, and closes itself when the profile
     arrives. On a fresh install the whole library is being imported and the profile isn't first.
     Get the profile ahead of everything else (ask CloudKit for the profile record directly at
     launch, or keep a small "set up" marker in iCloud's key-value store, which arrives in seconds
     and needs no schema change), and don't show the sheet at all while iCloud is still importing.
     Two causes found by reading the code (2026-11-27), seen as "channels had synced and it still
     asked": (a) `CloudSync.waitForImport` returns after the *first* finished import, and iCloud
     delivers in several, so channels can be in while the profile isn't; (b) a new device makes its
     own blank main profile at launch, so once the real one arrives there are two with the same ID
     until `mergeDuplicates` runs (5 s later), and both the check and the auto-close in
     `FirstLaunchWelcome` look at whichever comes first, which can be the blank one. Fix: decide
     from any copy that is set up, merge before asking, and wait for imports to go quiet.
   - **Reported 2026-11-27: the profile picture doesn't sync** (the user sees it on the device that
     set it and not on the others). Treat as a bug to find, not a check: is the photo saved on the
     record at all, does the asset upload, does the merge of duplicate main profiles keep the copy
     without it, and do the menu and Recap redraw when it arrives.
   - **Check that profile pictures reach the other devices**, and how long they take (the photo is
     an iCloud asset, which arrives after the name and colour). Find out whether pictures set
     before 0.3.4 were lost to the duplicate-profile merge, which could keep the blank copy.
   - **Check that edits made after a profile is created (name, colour, photo) reach the other
     devices**, including the profile menu and Recap, which draw the picture themselves.
   - Test all three on two real devices signed in to the same iCloud account, not simulators.
10. **Next up: saved and cached images sharp and no bigger than needed** (asked 2026-11-27, not started)
   - Go through every image the app saves or caches (profile photos, channel avatars, video
     thumbnails, widget thumbnails, download artwork, Top Picks, Recap) and check each is stored at
     a size that is sharp where it is shown largest, in an efficient format, and not larger than that.
   - Known to be too small: the profile photo is saved as a 256 px JPEG, but Apple TV draws it at
     300 pt and Retina screens need two to three times the point size, so it will look soft there.
   - Check which thumbnail size is asked of YouTube for each place (a small one stretched in a
     large card is the usual cause of blur), and what the widgets keep in the shared folder.
11. **Next up: syncing for people who update, not just fresh installs** (asked 2026-11-27, not started)
   Everything above has to hold for a device that already has a library from an older version,
   alongside devices on other versions. To cover:
   - **Devices on different versions at once** (phone on 0.3.4, TV still on 0.3.3): a newer build
     writes values an older one doesn't know (`WatchSession.kind` now holds "podcast" and
     "yt:<category>"); confirm older builds ignore them and never overwrite them with nil.
   - **Records each device made for itself before they met**: the blank main profile, the same
     channel, video, playlist or history entry added on two devices. Go through `mergeDuplicates`
     model by model: which copy wins, is anything only the loser has carried over (photo, progress,
     watch time, notes), and is the choice the same on every device so they don't undo each other.
   - **Per-device settings that newer code reads differently**: the old `profile.setUp` flag, the
     What's New version last seen, the one-time backfills (`watchLog.backfilled.*`), the cached
     interests and Top Picks. An updater must not be asked again, nor skip something they need.
   - **Two devices doing the same one-time job**: both backfilling the watch log or asking YouTube
     for video kinds; IDs must be built so the results fold into one, not double the Recap.
   - **Edits made on two devices before either synced** (rename on one, new photo on the other;
     history cleared on one while the other was watching): decide what should win and check it does.
   - **Store upgrades**: opening a library written by each earlier TestFlight version (0.3.0 on)
     with the new build, with and without iCloud, and restoring a backup made by an older version.
   - **iCloud schema**: nothing new is synced unless the production schema has been deployed first;
     list every synced field against what production has.
   - **How to test**: keep a library from each earlier version to upgrade from; add `--library-check`
     cases for each merge above; then two real devices on the same iCloud account, one updated and
     one freshly installed, since simulators don't sync.
12. **Next up: keep the Recap's pictures and sound on the device** (asked 2026-11-27, not started)
   So playing a Recap doesn't go back to YouTube every time (slower, and many requests in a row is
   what gets a network asked to "confirm you're not a bot").
   - **Pictures**: the thumbnails and channel avatars each period's story shows, saved once at the
     size they're drawn largest (see item 10), reused by the story, the hub and the Recap widget.
   - **Sound**: the soundtrack streams each card's audio from YouTube on every play
     (`RecapSoundtrack`, up to one stream per card). Save a short excerpt per pick instead (the
     part that plays: from the start point, well under a minute), as audio only in an efficient
     format at the quality it's heard at under the cards, so it doesn't sound worse than now.
   - **When**: fetched once per period and pick, unhurried and one at a time, while the Recap page
     is open or the app is idle; never again unless the pick changes. Played from disk; streaming
     only as a fallback when nothing is saved yet.
   - **Expiry** (asked 2026-11-27): saved sound and pictures are removed after a while to save
     space: anything not played for a set time (say 30 days), and a past period's once its story
     hasn't been opened for that long; fetched again if the story is played later. The system may
     also clear them when the device is short of space, so keep them in the caches folder.
   - **Housekeeping**: a size limit and removal of excerpts for picks no longer in any recap; kept
     per device (not synced, not in backups); cleared with Clear History and when a profile is
     deleted; nothing fetched on mobile data if the user has limited that.
   - **Also count**: the requests the Recap makes today (stream lookups, video kinds, thumbnails)
     so there's a before and after, and the kinds catch-up stays inside the same budget.
13. **Next up: Siri that understands the whole app** (asked 2026-11-27, not started)
   The user wants to tell Siri to do things in KoTube, with Siri understanding everything the app
   holds and can do. They believe iOS 27.2 or 27.3 brings the Siri that can do this.
   - **First, read Apple's current documentation** for what that release actually offers apps (App
     Intents, app entities and their Spotlight indexing, on-screen awareness, any assistant schemas
     or newer API). Don't design from memory: this area changed after what Claude knows, and which
     release has it isn't confirmed.
   - **Today** (`App/Shortcuts.swift`): seven actions (continue watching, play Watch Later, play
     liked, search, play a video, open a YouTube link, sleep timer) and one entity (videos).
   - **To cover**: everything the app holds as entities Siri can name and search (channels,
     playlists, groups, history, downloads, profiles, Recap periods), and everything it can do as
     actions (subscribe/unsubscribe, add to Watch Later or a playlist, like, download, play a
     channel's latest, playback controls and speed, switch profile, open any tab, play Recap, Pick
     for Me, questions such as "what did I watch yesterday" or "how long did I watch this week").
   - **What's on screen**: tell the system which video, channel or playlist is showing, so "add
     this to Watch Later" and "who made this" work.
   - **Care**: actions that delete or change a lot ask first; answers come from the library, never
     invented; it works per profile; Apple TV and Mac get whatever their Siri supports.
   - **Test** by speaking and typing to Siri on a real device on that release, plus Shortcuts.
14. **Next up: playback, history and Recap fixes** (asked 2026-11-27, not started; ship as builds of 0.3.4)
   - **Mini player covers the buttons when deleting in History** (screenshot: the minimised video
     sits over the selection bar's Remove button). The selection bar and the mini player must not
     overlap: lift the bar above the mini player, or tuck the mini player away while selecting.
     Check every other bottom bar the same way (playlists, downloads, Watch Later), on iPhone and iPad.
   - **Recap: rows of videos are tapped by accident**, which leaves the story for the video. Only the
     thumbnail (with a clear play mark) opens the video; the rest of the row advances the story
     like anywhere else on the card.
   - **Recap: skipping near the end of a card skips two.** The tap advances, and the card's own
     timer then advances again. A manual skip must cancel or restart the timer for the new card;
     check holds, back-taps and the last card the same way.
   - **DeArrow ("better titles and thumbnails") off by default.** Now on unless turned off
     (`PlaybackPreferences`). People who chose it explicitly keep their choice; decide what happens
     for those who never touched the switch (the default changes under them: say so in What's New
     or leave them on).
   - **Replay when a video ends** with nothing queued and no autoplay: a Replay button in place of
     play/pause, on every platform including the mini player, Now Playing and the TV remote.
   - **What counts as watched, one rule everywhere.** Today three places disagree: History says
     "Watched" from 90%, Continue Watching drops a video at 92%, a finished download is removed at
     95%. Replace with one function of length and position: finished when what's left is short
     both as a share and in time (roughly: 95% for short videos, and for long ones "within the last
     few minutes", so an hour-long video isn't unfinished because the credits were skipped, and a
     30-second clip isn't finished at 28 s by accident). Sponsor segments skipped at the end count
     as watched. Use it for History, Continue Watching, downloads, widgets, Recap and Top Picks.
   - **Rewatches counted properly.** Today the Recap's "already seen" share is sittings minus
     distinct videos, so coming back to finish a video counts as a repeat: wrong. A rewatch is a
     sitting that starts after the video was already finished (by the rule above); resuming isn't
     one. Each replay from the Replay button is a new sitting and a rewatch. Feed this to the
     Rewatcher personality, "on repeat", play counts and anything else that counts plays.
   - **History says when a video wasn't finished**, not just the time: e.g. "Watched 16:38" for
     finished, and for the rest how far it got ("Stopped at 12:04 · 16:38" or "38% · 16:38"),
     with the progress bar agreeing with the same rule.
15. **Next up: playlists as playlists, shared and watched together** (asked 2026-11-27, not started;
    a feature: its own version and What's New line)
   - **Playing any video from a playlist plays the playlist**, as on YouTube: the videos after it
     follow, with a panel showing the playlist, where you are in it (7 of 32), next and previous,
     shuffle and repeat, and tapping any entry jumps there. Not only from Play and Shuffle. It is
     the playlist, not a copy in the queue: edits to the playlist show up while it plays. Covers
     the user's own playlists, Watch Later, Liked, and YouTube playlists opened in the app.
     Decide how it sits with the existing queue ("Play Next" items go in front, then back to the
     playlist) and with autoplay, the mini player, Now Playing, widgets, Siri and Apple TV.
   - **Shared playlists people edit together**, like collaboration in Notes: invite by link,
     view-only or can-edit, see who added what, changes arrive live, stop sharing or leave. This
     is CloudKit sharing (a shared zone and `CKShare`), which the current private-database sync
     doesn't do: it needs its own design, a production schema deployment, and a decision on what a
     collaborator without KoTube sees. Conflicts (two people reordering at once) need a rule.
   - **SharePlay for queues and playlists**, not only the one video: everyone sees the same list
     and position, anyone can add, reorder or skip, and it moves on together when a video ends.
     Builds on `SharePlay/SharePlay.swift`; late joiners get the whole list; people on an older
     build still get the single video.
   - **Quality bar** (the user's words): thought through end to end, no hitches or glitches,
     seamless, fast, and not bloated. Design the playing-list model once so playlists, the queue,
     SharePlay and Siri all use it, rather than one mechanism each.
16. **Next up: search in every list, and Recaps grouped by year** (asked 2026-11-27, not started)
   - **Search in Liked Videos, Watch Later, Downloads and every playlist**, the same as History has
     (same field, same matching on title and channel, same empty state), on every platform. One
     shared piece, not five copies.
   - **Recap page grouped**: a "Years" section first, holding each year's full recap; then one
     heading per year ("2027", "2026", newest first) with that year's monthly recaps under it.
   - **Plays and rewatches are different numbers** (the user, 2026-11-27): a play is every sitting;
     a rewatch is a sitting begun after the video was finished (item 14). Use plays for music and
     "on repeat", rewatches for the Rewatcher personality, and say which is which wherever shown.
   - **When any of this list is built, show the user pictures of the finished screens** (their
     standing request): screenshots of each feature on the devices it's on, sent to them.
   - **Home layout** (asked 2026-11-27, phrased as "maybe": show the user a picture before settling):
     - **Continue Listening** under Continue Watching, only when there is music to continue:
       small square thumbnails with rounded corners, as Apple Music shows albums, with the song
       and artist beneath. Music by the same rule as Recap (`WatchKind`); a song counts as
       unfinished by the one rule in item 14, and songs then stay out of Continue Watching.
     - **Top Picks smaller**, to give the page room: try a shorter card (or the same square size
       as Continue Listening's row) and compare.
     - **Subscriptions (the channel row) above Top Picks.**
     Check the order and sizes on iPhone, iPad, Mac and Apple TV, and with each section empty.
17. **Next up: "Found on Apple Music" under music videos** (asked 2026-11-27, not started; a feature)
   Under the player, for a video known to be music (item on `WatchKind`), a quiet row: artwork,
   song and artist, "Found on Apple Music", opening the song in Apple Music. Nothing shown unless
   the match is sure.
   - **Finding it, in order**: (1) by name: the song title and artist the app already works out
     (`WatchKind.songTitle`, `artistName`), searched in the Apple Music catalogue, accepted only if
     the artist agrees and the length is within a few seconds; one small request, no audio needed.
     (2) by sound, for covers, fan uploads and titles that don't say: ShazamKit matches a few
     seconds of the audio against Shazam's catalogue and returns the Apple Music link. It needs
     the audio itself, which a streamed video doesn't hand over easily, so it would run on the
     saved excerpt from item 12. A cover matches the cover only if that recording is in the catalogue.
   - **Check before designing** (Apple's current docs, not memory): which catalogue search needs
     no sign-in or permission prompt, what ShazamKit and MusicKit need switched on for the app ID
     (the user does that in the developer account), and what's allowed on Apple TV.
   - **Rules**: looked up once per video and remembered; never blocks playback; no row for a wrong
     or doubtful match; works without an Apple Music subscription (the link just opens the song).

## Apple account requirements
| Goal | Free Apple ID | Apple Developer Program ($99/yr) |
|---|---|---|
| Mac app for yourself | ✅ | ✅ |
| iPhone / Apple TV on your own devices | ✅ but re-install every 7 days | ✅ 1-year profiles |
| SharePlay (Group Activities entitlement) | — | ✅ confirmed: granted in the Mac development profile |
| Friends install the app | ❌ | ✅ **Ad Hoc**: register friends' device IDs (up to 100 per device type/year), no review. TestFlight external testers also work but need Beta App Review, which may reject a third-party YouTube client |
| iCloud sync between your devices | ❌ | ✅ |

## Playback source (changed 2026-11-24)
googlevideo now rejects stream byte ranges past roughly the first minute unless the request carries a
proof-of-origin (PO) token. That affected every innertube client and made seeking freeze. The visionOS
client still returns YouTube's own HLS manifest (H.264 up to 1080p, VP9 up to 4K, all audio tracks),
whose segments play end to end, so `engine.video` asks it first and AVPlayer plays that manifest. The master playlist is adjusted so the original
audio is the default, not an auto-dub. The iOS-client byte-range path remains as a fallback. If the visionOS
route closes too, the next step is generating PO tokens with BotGuard (bgutils-js), as FreeTube does.
That's straightforward in a hidden WKWebView on Mac/iPhone, but tvOS has no web view.
Checks: `npm test` and `--engine-check` both fetch a segment at 90% of a video. Debug builds take
`--demo-video <id> --demo-seek 0.8` to seek and log the playhead.

## Risks
| Risk | Mitigation |
|---|---|
| YouTube changes the iOS client / requires PO tokens | Bump youtubei.js; fallback to other clients; FreeTube's BotGuard handling is a reference |
| Stream URLs expire (~6 h) | Re-fetch `video()` when a paused item fails to resume |
| HLS built from DASH has quirks on some videos | Fallback: AVMutableComposition of the video and audio assets |
| tvOS has no WKWebView | Done: engine runs on JavaScriptCore everywhere |
| SharePlay requires everyone to have the app | Ad Hoc builds for friends' registered devices; avoids App Review entirely |

## Siri and App Intents: where it stands (27 Nov 2026)

Built and shippable with the 27.2 SDK: spoken shortcuts ("in"/"on KoTube"), entities for videos,
playlists, channels and profiles, the system open intents (video, channel, playlist), the system
"search in app" intent, what's on screen named to the system (watch page, channel, playlist), and
the library in Spotlight's index (playlists, channels, the newest 400 watched and saved videos of
the showing profile).

Waiting on Xcode with the iOS 27.3 SDK (not installed; checked in the 27.2 SDK's interface):

- Apple's Video domain: `@AppIntent(schema: .video.playContent)` with a `@UnionValue` content type,
  `@AppEntity(schema: .video.freeformVideo)`, `.video.contentCreator`, `@AppEnum(schema:
  .video.videoContentType)`, plus an `IntentValueQuery`. Xcode warns unless playContent and the
  query are both adopted. This is what lets Siri play something in KoTube without a set phrase.
- Siri AI custom actions (the developer preview): `@AppIntent` with `AppIntentTraits`, `ToolIntent`,
  app skills, `CardSnippet`, the SiriEvaluations framework. Apple's page says it isn't available
  to external TestFlight testers or App Store builds yet.

Sources: developer.apple.com/documentation/appintents (app-schema-domains, app-schema-domain-video,
siri-ai-developer-preview, making-app-entities-available-in-spotlight,
providing-contextual-cues-to-apple-intelligence-and-siri).

## Next phases (decided 28 Nov 2026)

**Phase 2: engine updates as Apple-hosted asset packs (built 28 Nov 2026).** Engine fixes ship as
a pack version you upload with Transporter, without an app build. Internal TestFlight needs no App
Review; packs only go through review for the App Store or external testers (confirm with a small
test pack first).
- The pack "engine" holds engine.js, youtubei.js, potoken.js and engine-info.json (revision, and the
  interface `api`). `scripts/make-engine-pack.sh` builds it into build/asset-packs/.
- The app (EnginePack.swift) runs the pack's engine when it speaks the app's interface and is newer
  than the built-in one; one that fails to load is rejected for good and the built-in engine runs.
  The system downloads the pack with the app and keeps it current (EngineDownloader extension); the
  app also asks at most twice a day. A new pack is used from the next launch.
- To ship an engine fix: change the engine, `scripts/make-engine-pack.sh`, upload the .aar with
  Transporter. Bump `API` in engine/scripts/make-info.mjs (and `EnginePack.api`) only when engine.js
  changes in a way older apps can't follow; such packs reach only new app builds.
- Tested in the simulator against Apple's ba-serve mock server: a newer pack is downloaded and run;
  a broken one is rejected and the app carries on with the built-in engine.
- Uploading: Transporter 1.4.5 deadlocks as soon as an .aar is added (it fetches the account's
  settings to show the pack's platform, on two threads that wait on each other), so packs go up with
  `xcrun altool --upload-asset-pack build/asset-packs/engine-<rev>.aar --apple-id <KoTube's numeric
  Apple ID> -u <Apple Account email> --wait` and an app-specific password typed at the prompt.
- First pack uploaded 29 Nov 2026 (test pack, revision 202611281310, `make-engine-pack.sh --test`):
  READY_FOR_TESTING on iOS, macOS and tvOS straight after processing, no review for internal
  TestFlight. Confirmed on a device the same night: Settings › YouTube Engine says "from Apple".
  Phase 2 is done. (A check that finds nothing now retries within the hour, and Check for Update
  asks for the pack too.)

**Phase 3: other Apple features.**
- On-device generated subtitles, for videos that have none (no translated subtitles).
- Apple TV Top Shelf: Continue Watching and Watch Later on the Home Screen.
- Handoff of the playing video between devices.
- Control Center controls: Play Watch Later, Pick for Me.
- Downloads Live Activity.
- Apple Intelligence reading thumbnails (images) for topics, Pick for Me and Recap.
- Siri on-screen awareness.
- Dropped: CarPlay, Private Cloud Compute, translated subtitles.

**When iOS 27.3 is released (reminder):** the Siri video domain and Siri AI features above only
compile with the 27.3 SDK and only run on 27.3. Once Xcode 27.3 is out of beta and builds are made
with it, update What's New (WelcomeView `newest`) with what then works with Siri, and check each
item on a 27.3 device first.

## Videos made for children (28 Nov 2026)

YouTube's visionOS client says they're "not available", so there's no HLS stream; only the iOS
client answers, with direct streams that YouTube refuses past the first minute without a
proof-of-origin token. Tokens minted in the app's hidden web view are rejected (the token itself,
checked in Node). BotGuard accepts jsdom's environment but not the web view's; passing it by
faking a browser environment is not something we build. The app plays what it can, then says why
it stopped and offers Open in YouTube.

Some videos that looked like this (stopping about a minute in) were the locked streams below,
not a token problem. Those play now.

## Streams that lock part way (7 Dec 2026)

YouTube's HLS master now also lists FairPlay streams: video itags 281 to 288 and audio groups 293
to 295. Their segments are clear at first and turn SAMPLE-AES from about segment 11 (0:55).
AVPlayer then fails with CoreMedia 'fmt?' (1718449215) for audio or AVError -11833 for video.
The clear streams' URLs carry `/sgovp/` (video) or `/sgoap/` (audio). The locked ones don't.
`HLSSource.withoutLockedStreams` keeps only the marked ones. It changes nothing when no stream is
marked (live streams) or when nothing would be left. Downloads use the same filter.
On Apple TV a stream that still stops part way gets one more try on the hls route before the app
gives up. `npm test` fails if the marker disappears, so a change on YouTube's side shows early.
