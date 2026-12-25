import CloudKit
import CoreData
import Foundation
import Observation
import SwiftData

/// What iCloud is doing for the library on this device, in words: for Settings › iCloud, and for a
/// sync report someone can send when their devices don't agree. What iCloud last did is kept on disk,
/// so it is still there after the app is quit or stops.
///
/// Nothing in it names what's in the library: only kinds of record, counts, times and error numbers.
@MainActor @Observable
final class CloudStatus {
    static let shared = CloudStatus()

    /// The iCloud account on this device, as iCloud reports it.
    enum Account: Equatable {
        case unknown, available, noAccount, restricted, temporarilyUnavailable, couldNotCheck
    }

    /// One setup, fetch or send, finished.
    struct Event: Codable, Equatable {
        var date: Date
        var kind: String
        var seconds: Double
        var worked: Bool
        /// The error's numbers ("CKErrorDomain 25, partly CKErrorDomain 12"), when it didn't work.
        var error: String?
        /// The same, in words.
        var words: String?
        /// Something that won't clear up by itself (signed out, storage full, a refused change). Nil in
        /// events kept before this was recorded: taken as lasting.
        var lasting: Bool?
    }

    private(set) var account: Account = .unknown
    /// iCloud's setup, fetch or send under way now.
    private(set) var busy = false
    private(set) var lastFetch: Date?
    private(set) var lastSend: Date?
    /// The latest failure, until something of the same kind works again.
    private(set) var problem: Event?
    private(set) var events: [Event] = []
    /// iCloud has delivered into this library at least once (see `CloudSync.importedOnce`).
    private(set) var filled = CloudSync.importedOnce

    /// A library iCloud is still to fill for the first time: what an empty page says instead of "nothing
    /// here", since it's likely everything is on its way.
    var isFilling: Bool { syncing && !filled }

    /// This launch's library syncs with iCloud.
    var syncing: Bool {
        #if DEBUG
        if Self.demo != nil { return true }
        #endif
        return LibraryStore.isSyncing
    }

    #if DEBUG
    /// `--demo-cloud looking|arriving|back|signed-out|refused`: iCloud as it would be on a new device, to look at
    /// the screens that show it (a simulator has no iCloud account to show them for real).
    static let demo = DemoLaunch.value("--demo-cloud")
    #endif

    private static let keep = 200
    private static var file: URL {
        #if os(tvOS)
        URL.cachesDirectory.appending(path: "MeTube/Sync Events.json")
        #else
        URL.applicationSupportDirectory.appending(path: "MeTube/Sync Events.json")
        #endif
    }
    private var running = Set<UUID>()
    private var saving: Task<Void, Never>?
    private var watchingAccount = false

    private init() {
        if let data = try? Data(contentsOf: Self.file), let saved = try? JSONDecoder().decode([Event].self, from: data) {
            events = saved
            lastFetch = saved.last { $0.kind == "fetch" && $0.worked }?.date
            lastSend = saved.last { $0.kind == "send" && $0.worked }?.date
            problem = Self.openProblem(in: saved)
        }
        #if DEBUG
        switch Self.demo {
        case "looking", "arriving": busy = true; filled = false
        case "back": busy = false; filled = true; lastFetch = .now
        case "signed-out": filled = false; account = .noAccount
        case "refused":
            filled = false
            problem = Event(date: .now, kind: "send", seconds: 1, worked: false, error: "CKErrorDomain 2, partly CKErrorDomain 15",
                            words: "iCloud refused part of the library (error 15). Send a sync report from Settings › iCloud.", lasting: true)
        default: break
        }
        #endif
    }

    /// The newest failure that nothing of its kind has worked after.
    private static func openProblem(in events: [Event]) -> Event? {
        guard let failed = events.last(where: { !$0.worked && ($0.lasting ?? true) }) else { return nil }
        let later = events.drop { $0 != failed }.dropFirst()
        return later.contains { $0.kind == failed.kind && $0.worked } ? nil : failed
    }

    /// From `CloudSync`, for every event iCloud's syncing reports.
    func note(_ event: CloudSync.Event) {
        #if DEBUG
        if Self.demo != nil { return }
        #endif
        if event.ended == nil {
            running.insert(event.id)
        } else {
            running.remove(event.id)
            let record = Event(date: event.ended ?? .now, kind: event.kind.rawValue, seconds: event.seconds, worked: event.succeeded,
                               error: event.failure?.numbers, words: event.failure?.words, lasting: event.failure?.lasting)
            events.append(record)
            if events.count > Self.keep { events.removeFirst(events.count - Self.keep) }
            if event.succeeded {
                if event.kind == .fetch { lastFetch = record.date; filled = true }
                if event.kind == .send { lastSend = record.date }
                if problem?.kind == record.kind || (problem?.kind == "setup" && event.kind == .fetch) { problem = nil }
            } else if event.failure?.lasting ?? true {
                // (One that clears up by itself, a request iCloud put off or no connection for a moment,
                // is kept for the report and not shown as a problem.)
                problem = record
            }
            save()
        }
        busy = !running.isEmpty
    }

    private func save() {
        saving?.cancel()
        let events = events, file = Self.file
        saving = Task.detached(priority: .utility) {
            try? await Task.sleep(for: .seconds(2))
            guard !Task.isCancelled, let data = try? JSONEncoder().encode(events) else { return }
            try? FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? data.write(to: file, options: .atomic)
        }
    }

    /// Asks iCloud about the account now, and again whenever it changes.
    func watchAccount() {
        guard LibraryStore.hasCloudEntitlement else { return }
        Task { await checkAccount() }
        guard !watchingAccount else { return }
        watchingAccount = true
        NotificationCenter.default.addObserver(forName: .CKAccountChanged, object: nil, queue: .main) { _ in
            Task { @MainActor in await CloudStatus.shared.checkAccount() }
        }
    }

    func checkAccount() async {
        #if DEBUG
        if Self.demo != nil { return }
        #endif
        // (Asking without the entitlement ends the app.)
        guard LibraryStore.hasCloudEntitlement else { return }
        do {
            let status = try await CKContainer(identifier: LibraryStore.cloudContainer).accountStatus()
            account = switch status {
            case .available: .available
            case .noAccount: .noAccount
            case .restricted: .restricted
            case .temporarilyUnavailable: .temporarilyUnavailable
            case .couldNotDetermine: .couldNotCheck
            @unknown default: .couldNotCheck
            }
        } catch {
            account = .couldNotCheck
        }
        if account != .available { Log.sync.error("iCloud account: \(String(describing: self.account), privacy: .public)") }
    }

    // MARK: In words

    /// What's wrong with the account, or nil when it's fine (or not known yet).
    var accountProblem: String? {
        switch account {
        case .noAccount: "This device isn't signed in to iCloud, or iCloud is off for KoTube. Turn it on in Settings to sync your library."
        case .restricted: "iCloud isn't allowed on this device (Screen Time or a device profile), so your library stays here."
        case .temporarilyUnavailable: "iCloud isn't ready on this device yet. Open Settings and check that you're signed in. Syncing starts by itself once it is."
        case .unknown, .available, .couldNotCheck: nil
        }
    }

    /// The state in one sentence, for Settings.
    var summary: String {
        if case .localOnly(let reason) = LibraryStore.openProblem {
            return "iCloud sync is off until KoTube is opened again. It couldn't connect the library to iCloud (\(reason))."
        }
        if !syncing { return "This device's library isn't syncing with iCloud." }
        if let accountProblem { return accountProblem }
        if busy { return lastFetch == nil ? "Bringing in your library from iCloud…" : "Syncing…" }
        if let problem, let words = problem.words { return words }
        if let lastFetch { return "Up to date. Last synced \(lastFetch.formatted(.relative(presentation: .named)))." }
        return "Waiting for iCloud…"
    }

    /// Whether the state is something to fix (shown with a warning sign).
    var needsAttention: Bool {
        if case .localOnly = LibraryStore.openProblem { return true }
        return accountProblem != nil || (!busy && problem != nil)
    }

    /// A failure in words, and its numbers for a report.
    struct Failure: Sendable, Equatable {
        var words: String
        var numbers: String
        /// Won't clear up by itself, so it's worth saying. iCloud putting a request off, a moment with
        /// no connection, or being asked to wait, all pass, and syncing carries on.
        var lasting = true
    }

    nonisolated static func failure(_ error: Error?) -> Failure? {
        guard let error = error as NSError? else { return nil }
        let ck = Self.cloudKitError(in: error)
        let partials = (ck?.userInfo[CKPartialErrorsByItemIDKey] as? [AnyHashable: Error])?.values.map { $0 as NSError } ?? []
        var numbers = "\(error.domain) \(error.code)"
        if let ck, ck !== error { numbers += " (\(ck.domain) \(ck.code))" }
        let partCodes = Set(partials.map(\.code)).sorted()
        if !partCodes.isEmpty { numbers += ", partly " + partCodes.map { "CKErrorDomain \($0)" }.joined(separator: " ") }
        if let wait = ck?.userInfo[CKErrorRetryAfterKey] as? Double { numbers += ", retry after \(Int(wait))s" }
        let code = partials.first { ($0 as NSError).code != CKError.batchRequestFailed.rawValue }?.code ?? ck?.code
        return Failure(words: words(cloudKitCode: code, error: error), numbers: numbers, lasting: isLasting(cloudKitCode: code, error: error))
    }

    nonisolated private static func isLasting(cloudKitCode code: Int?, error: NSError) -> Bool {
        if let code, let known = CKError.Code(rawValue: code) {
            switch known {
            case .networkUnavailable, .networkFailure, .serviceUnavailable, .requestRateLimited, .zoneBusy,
                 .operationCancelled, .serverResponseLost, .accountTemporarilyUnavailable, .changeTokenExpired,
                 .batchRequestFailed, .serverRecordChanged:
                return false
            default:
                return true
            }
        }
        // Core Data's own iCloud codes (1344xx): its work put off, cancelled or to be done again, which it
        // does by itself. Only "no account" (134400) lasts.
        if error.domain == NSCocoaErrorDomain, (134_400...134_499).contains(error.code) { return error.code == 134_400 }
        return true
    }

    nonisolated private static func cloudKitError(in error: NSError) -> NSError? {
        if error.domain == CKErrorDomain { return error }
        if let under = error.userInfo[NSUnderlyingErrorKey] as? NSError { return cloudKitError(in: under) }
        return nil
    }

    nonisolated private static func words(cloudKitCode code: Int?, error: NSError) -> String {
        guard let code, let known = CKError.Code(rawValue: code) else {
            // Core Data's own: 134400 is "no iCloud account".
            if error.domain == NSCocoaErrorDomain, error.code == 134400 {
                return "This device isn't signed in to iCloud, or iCloud is turned off for KoTube."
            }
            if error.domain == NSCocoaErrorDomain, (134_401...134_499).contains(error.code) {
                return "iCloud put off a sync for a moment. It carries on by itself."
            }
            return "iCloud couldn't sync (\(error.domain) \(error.code)). KoTube tries again by itself."
        }
        switch known {
        case .notAuthenticated:
            return "This device isn't signed in to iCloud, or iCloud is turned off for KoTube."
        case .quotaExceeded:
            return "Your iCloud storage is full, so changes on this device can't be sent. Free up space in iCloud and they're sent by themselves."
        case .networkUnavailable, .networkFailure, .serviceUnavailable:
            return "Couldn't reach iCloud. KoTube syncs once it's connected again."
        case .requestRateLimited, .zoneBusy:
            return "iCloud asked KoTube to wait a little. It syncs again by itself."
        case .managedAccountRestricted, .permissionFailure:
            return "iCloud isn't allowed for KoTube on this device."
        case .userDeletedZone:
            return "KoTube's data was deleted from iCloud. It's sent again from this device."
        case .serverRejectedRequest, .invalidArguments, .constraintViolation:
            return "iCloud refused part of the library (error \(code)). Send a sync report from Settings › iCloud."
        case .accountTemporarilyUnavailable:
            return "iCloud isn't ready on this device yet. Check that you're signed in in Settings."
        default:
            return "iCloud couldn't sync (error \(code)). KoTube tries again by itself."
        }
    }

    // MARK: Report

    /// Everything about syncing on this device, as text to send: no titles, names or IDs.
    func report() async -> String {
        let info = Bundle.main.infoDictionary
        var lines = ["KoTube sync report", "Version: \(info?["CFBundleShortVersionString"] as? String ?? "?") (\(info?["CFBundleVersion"] as? String ?? "?"))",
                     "System: \(ProcessInfo.processInfo.operatingSystemVersionString)",
                     "Made: \(Date.now.formatted(.iso8601))"]
        await checkAccount()
        lines.append("Account: \(String(describing: account))")
        lines.append("Syncing this launch: \(LibraryStore.isSyncing)")
        if let problem = LibraryStore.openProblem { lines.append("Library open problem: \(problem.title)") }
        lines.append("Imported on this install: \(CloudSync.importedOnce)")
        lines.append("Last fetch: \(lastFetch?.formatted(.iso8601) ?? "never"), last send: \(lastSend?.formatted(.iso8601) ?? "never")")
        lines.append("Now: \(summary)")
        lines.append("")
        lines.append("Library on this device:")
        let context = LibraryStore.shared.mainContext
        func count<T: PersistentModel>(_ type: T.Type) -> Int { (try? context.fetchCount(FetchDescriptor<T>())) ?? -1 }
        lines.append("  channels \(count(Subscription.self)), playlists \(count(Playlist.self)), playlist videos \(count(PlaylistItem.self)), History \(count(WatchRecord.self))")
        lines.append("  watch log \(count(WatchSession.self)), groups \(count(ChannelGroup.self)), group channels \(count(GroupMember.self)), profiles \(count(Profile.self)), notes \(count(RecapNote.self))")
        lines.append("")
        lines.append("Latest iCloud events (newest last):")
        for event in events.suffix(80) {
            let time = event.date.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: false))
            lines.append("  \(time) \(event.kind) \(event.worked ? "ok" : "FAILED") \(String(format: "%.1f", event.seconds))s\(event.error.map { " " + $0 } ?? "")")
        }
        return lines.joined(separator: "\n")
    }
}
