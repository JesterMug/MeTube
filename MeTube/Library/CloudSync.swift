import CoreData
import Foundation

/// Whether iCloud has brought in what other devices saved, since this launch. For questions that
/// depend on it: a profile that looks blank at launch may have been set up on another device a minute
/// ago, and asking before iCloud has answered asks for nothing.
@MainActor
final class CloudSync {
    static let shared = CloudSync()

    private(set) var hasImported = false
    private var watching: Task<Void, Never>?

    /// Starts listening (once). Without iCloud there is nothing to wait for.
    func start() {
        guard watching == nil else { return }
        guard LibraryStore.isSyncing else { hasImported = true; return }
        watching = Task { [weak self] in
            let finishedImports = NotificationCenter.default
                .notifications(named: NSPersistentCloudKitContainer.eventChangedNotification)
                .compactMap { note -> Bool? in
                    guard let event = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey] as? NSPersistentCloudKitContainer.Event
                    else { return nil }
                    return event.type == .import && event.endDate != nil && event.succeeded ? true : nil
                }
            for await _ in finishedImports {
                self?.hasImported = true
                return
            }
        }
    }

    /// Returns once an import has finished, or after `seconds` (offline, or not signed in to iCloud).
    func waitForImport(upTo seconds: Double) async {
        start()
        let deadline = ContinuousClock.now + .seconds(seconds)
        while !hasImported, ContinuousClock.now < deadline {
            try? await Task.sleep(for: .milliseconds(250))
            if Task.isCancelled { return }
        }
    }
}
