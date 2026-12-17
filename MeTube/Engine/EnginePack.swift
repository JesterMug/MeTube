import BackgroundAssets
import Foundation
#if os(macOS)
import Security
#endif
import System

/// The YouTube engine as an Apple-hosted asset pack ("engine"): newer engine files that reach every
/// device without an app update. `scripts/make-engine-pack.sh` builds the pack and it's uploaded with
/// Transporter; Apple hosts and signs it, and the system downloads it with the app and keeps it
/// current (the EngineDownloader extension).
///
/// KoTube runs the pack's engine only when it speaks this build's interface (`api`) and is newer than
/// the engine built in. One that fails to load is set aside for good and the built-in engine is used,
/// so a bad pack can never stop the app. A newer pack that arrives while the app runs is used from
/// the next launch, never in the middle of playing something.
enum EnginePack {
    static let id = "engine"
    /// The engine interface this build speaks (`API` in engine/scripts/make-info.mjs).
    static let api = 1
    private static let folder = "KoTubeEngine"

    struct Info: Decodable, Equatable {
        let revision: Int
        let api: Int
    }

    /// The pack's engine files, when they're the ones to run.
    struct Files: Sendable {
        let engine: URL
        let potoken: URL
        let library: EngineLibrary
        let revision: Int
    }

    /// Worked out once per launch (a few small file reads, the first time the engine starts).
    static let current: Files? = resolve()

    /// The engine built into this app.
    static let builtIn: Info? = {
        guard let url = Bundle.main.url(forResource: "engine-info", withExtension: "json"),
              let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Info.self, from: data)
    }()

    /// Asset packs live in the app's App Group container, and Apple's manager stops the app outright if
    /// it's used without one (a build that isn't signed with the group). So it's only used when the
    /// container is really there.
    static let isAvailable: Bool = {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "BAAppGroupID") as? String, !group.isEmpty else { return false }
        #if os(macOS)
        // The Mac hands any app a group folder, signed or not: what counts is the app being signed
        // into the group (an unsigned build isn't, and Background Assets stops it outright).
        guard let task = SecTaskCreateFromSelf(nil),
              let groups = SecTaskCopyValueForEntitlement(task, "com.apple.security.application-groups" as CFString, nil) as? [String],
              groups.contains(group) else { return false }
        #endif
        return FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil
    }()

    private static func resolve() -> Files? {
        guard isAvailable else { return nil }
        let manager = AssetPackManager.shared
        guard manager.assetPackIsAvailableLocally(withID: id) else { return nil }
        func file(_ name: String) -> URL? { try? manager.url(for: FilePath("\(folder)/\(name)")) }
        guard let infoURL = file("engine-info.json"), let data = try? Data(contentsOf: infoURL),
              let info = try? JSONDecoder().decode(Info.self, from: data) else { return nil }
        guard info.api == api, info.revision > (builtIn?.revision ?? 0), !isRejected(info.revision),
              let engine = file("engine.js"), let potoken = file("potoken.js"), let libraryURL = file("youtubei.js"),
              let version = EngineLibrary.version(ofScriptAt: libraryURL) else { return nil }
        return Files(engine: engine, potoken: potoken,
                     library: EngineLibrary(version: version, url: libraryURL, isBuiltIn: false, isPack: true),
                     revision: info.revision)
    }

    // MARK: A pack that didn't load

    private static let rejectedKey = "enginePack.rejected"

    private static func isRejected(_ revision: Int) -> Bool {
        (UserDefaults.standard.array(forKey: rejectedKey) as? [Int] ?? []).contains(revision)
    }

    /// The pack's engine failed to load: never tried again (a newer revision will be).
    static func reject(_ revision: Int, reason: String) {
        Log.engine.error("engine pack \(revision, privacy: .public) failed to load (\(Log.clean(reason), privacy: .public)); using the built-in engine")
        var rejected = UserDefaults.standard.array(forKey: rejectedKey) as? [Int] ?? []
        guard !rejected.contains(revision) else { return }
        rejected.append(revision)
        UserDefaults.standard.set(Array(rejected.suffix(20)), forKey: rejectedKey)  // a plain array: a slice can't be stored
    }

    // MARK: Staying current

    /// When to ask next. (Replaces `enginePack.checkedAt`, which was set before asking, so a launch
    /// before any pack was published held the next try off for twelve hours.)
    private static let nextCheckKey = "enginePack.nextCheck"

    /// Once the app has settled: asks for the latest pack, in the background and at low priority, so
    /// it's here (and used) from the next launch. Twice a day once a check has gone through; within the
    /// hour after one that didn't (nothing published yet, offline). The system also updates the pack by
    /// itself; this covers a device that hasn't been given the new one yet.
    static func refreshInBackground() {
        guard isAvailable else { return }
        let now = Date.now.timeIntervalSince1970
        guard now >= UserDefaults.standard.double(forKey: nextCheckKey) else { return }
        // Held off meanwhile, so launches in quick succession don't each ask.
        UserDefaults.standard.set(now + 3600, forKey: nextCheckKey)
        Task.detached(priority: .background) {
            try? await Task.sleep(for: .seconds(15))
            // (Not over mobile data or in Low Data Mode: the next launch on Wi-Fi, or the system, brings it.)
            guard await !Connection.shared.isMobile, await !Connection.shared.isLowData else { return }
            _ = await fetchLatest()
        }
    }

    /// Settings › Check for Update: asks now. Says so when a newer engine than the running one has
    /// arrived (it's used from the next launch); nil otherwise.
    static func checkNow() async -> String? {
        guard isAvailable else { return nil }
        guard let revision = await fetchLatest(), revision > (current?.revision ?? builtIn?.revision ?? 0) else { return nil }
        return "A newer engine from Apple has arrived. KoTube uses it from the next time it opens."
    }

    /// Makes sure the latest pack is on the device. Its revision when it is, nil when it couldn't be had.
    private static func fetchLatest() async -> Int? {
        let manager = AssetPackManager.shared
        do {
            // The system may already be fetching a newer version by itself: ask again within the hour.
            let (updating, _) = try await manager.checkForUpdates()
            guard !updating.contains(id) else { return nil }
            guard let pack = try await manager.manifest.assetPack(withID: id) else { return nil }
            try await manager.ensureLocalAvailability(of: pack, requireLatestVersion: true)
            UserDefaults.standard.set(Date.now.timeIntervalSince1970 + 12 * 3600, forKey: nextCheckKey)
            guard let url = try? manager.url(for: FilePath("\(folder)/engine-info.json")), let data = try? Data(contentsOf: url) else { return nil }
            return (try? JSONDecoder().decode(Info.self, from: data))?.revision
        } catch {
            // None published yet, offline, or a build that can't use Apple-hosted packs: the
            // built-in engine carries on.
            Log.engine.notice("engine pack not updated: \(error.logged, privacy: .public)")
            return nil
        }
    }
}
