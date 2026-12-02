import os

/// The app's logs, in the system log (Console, `log stream --predicate 'subsystem == "dev.metube.app"'`),
/// by area. Dynamic values stay private (redacted) unless marked public.
enum Log {
    private static let subsystem = "dev.metube.app"

    static let engine = Logger(subsystem: subsystem, category: "engine")
    static let feed = Logger(subsystem: subsystem, category: "feed")
    static let downloads = Logger(subsystem: subsystem, category: "downloads")
    static let library = Logger(subsystem: subsystem, category: "library")
    /// iCloud: what was sent and brought in, and any save that was refused.
    static let sync = Logger(subsystem: subsystem, category: "sync")
    static let playback = Logger(subsystem: subsystem, category: "playback")
    static let sharePlay = Logger(subsystem: subsystem, category: "shareplay")
    static let intelligence = Logger(subsystem: subsystem, category: "intelligence")
}
