import CoreData
import Foundation

/// Whether iCloud has finished bringing in what other devices saved, since this launch. For
/// questions that depend on it: a profile that looks blank at launch may have been set up on another
/// device, and asking before iCloud has delivered it asks for nothing.
///
/// iCloud delivers in several imports, not one (channels can be in while the profile is still on
/// its way), so "finished" here means the imports have stopped coming, not that one has ended.
@MainActor
final class CloudSync {
    static let shared = CloudSync()

    private var watching: Task<Void, Never>?
    /// Imports under way, by the event's identifier.
    private var running = Set<UUID>()
    private var finishedAny = false
    private var lastActivity = ContinuousClock.now
    private let started = ContinuousClock.now

    /// Starts listening (once). Without iCloud there is nothing to wait for.
    func start() {
        guard watching == nil, LibraryStore.isSyncing else { return }
        watching = Task { [weak self] in
            let events = NotificationCenter.default
                .notifications(named: NSPersistentCloudKitContainer.eventChangedNotification)
                .compactMap { note -> (id: UUID, ended: Bool)? in
                    guard let event = note.userInfo?[NSPersistentCloudKitContainer.eventNotificationUserInfoKey] as? NSPersistentCloudKitContainer.Event,
                          event.type == .import else { return nil }
                    return (event.identifier, event.endDate != nil)
                }
            for await event in events {
                guard let self else { return }
                self.lastActivity = .now
                if event.ended {
                    self.running.remove(event.id)
                    self.finishedAny = true
                } else {
                    self.running.insert(event.id)
                }
            }
        }
    }

    /// Returns once iCloud's imports have gone quiet: at least one has finished, none is running and
    /// none has started for a couple of seconds. Gives up waiting when nothing at all has happened
    /// for `idle` seconds (offline, or not signed in to iCloud), and in any case after `limit`.
    func waitUntilQuiet(idle: Double = 6, limit: Double = 45) async {
        guard LibraryStore.isSyncing else { return }
        start()
        let began = ContinuousClock.now
        while !Task.isCancelled {
            let now = ContinuousClock.now
            let quietFor = (now - lastActivity) / .seconds(1)
            if finishedAny, running.isEmpty, quietFor >= 2 { return }
            if !finishedAny, running.isEmpty, (now - max(began, started)) / .seconds(1) >= idle { return }
            if (now - began) / .seconds(1) >= limit { return }
            try? await Task.sleep(for: .milliseconds(250))
        }
    }
}
