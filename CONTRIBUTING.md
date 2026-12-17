# Contributing

Thanks for helping. KoTube is one SwiftUI app for iPhone, iPad, Mac and Apple TV, so most changes touch more than one platform.

## Getting set up

Follow **Building** in the [README](README.md). Debug builds take launch arguments that fill the app with sample data, which is handy for screenshots: `--demo-seed`, `--demo-continue`, `--demo-downloads`, `--demo-recap-seed`.

## What a change needs

- **Zero warnings** on every platform. CI builds macOS, iOS and tvOS.
- **Looked at on every platform it touches**: iPhone, iPad, Mac with a narrow and a wide window, and Apple TV. Check wrapping, truncation, contrast and placement.
- **Checks pass:**
  - `scripts/check.sh`: the library, sync, taste, Recap and import checks, in a throwaway Mac copy. Every upload runs it first.
  - The same checks as tests: `xcodebuild test -scheme MeTube` on an iPhone simulator.
  - `swift test` in `Packages/KoTubeUnderstanding`.
  - `npm test` in `engine/` if the engine changed. It talks to live YouTube, so run it sparingly.
- **Finished end to end.** You can find the action, it asks before anything destructive, and it shows when it's done. Sibling actions get the same treatment.
- **A What's New entry** (`WelcomeView.swift`) for anything people will notice, under the version being built.
- **Light on the device.** Nothing new runs while idle, heavy work stays off the main thread, and syncing is never slowed.

## Style

- Follow Apple's Human Interface Guidelines, and use system controls before custom ones.
- Comments explain *why*, in plain sentences.
- Text in the app is short and plain, and says what the person gets.
- Keep test data neutral: sample or well-known public channels, never anyone's real history or library.

## Versions

- The version looks like `0.43.0`. The third number is for small changes, the middle one for a decent set of features, and a new tens step for big ones.
- Builds are numbered by date and time (`YYYYMMDDHHMM`).
- `scripts/testflight.sh` archives and uploads all three platforms.
