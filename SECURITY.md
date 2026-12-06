# Security

## Reporting a problem

Please don't open a public issue. Use [a private security report](https://github.com/JesterMug/MeTube/security/advisories/new) instead. Include what's affected, how to reproduce it, and which version (shown in Settings).

You'll get a reply within a week. A fix goes out in the next TestFlight build.

## What's protected

- **Your library** (subscriptions, history, playlists, profiles) is stored with SwiftData and synced through your private iCloud database. Titles, channels and names are kept in encrypted fields, so not even the developer can read them.
- **No accounts and no tracking.** KoTube never asks for a Google sign-in, and the privacy manifest declares no tracking.
- **The engine** (youtubei.js in JavaScriptCore) runs without file system or network access of its own. Every request goes through Swift's `URLSession`. Engine updates come from npm over HTTPS and are refused unless they match npm's checksum.
- **Shared playlists** use CloudKit sharing. Only the people you invite can see them.

Only the newest TestFlight build is supported.
