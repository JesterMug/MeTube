import Combine
import Foundation
import Observation
import SwiftData

/// How far through each watched video you are, for progress bars everywhere. One for the whole app: every
/// window used to read it, and rewrite the widgets, for itself. Read when the first window opens, then kept
/// up to date as the library saves, only what changed being read.
@MainActor @Observable
final class WatchProgress {
    static let shared = WatchProgress()

    private(set) var byVideo: [String: Double] = [:]

    /// The profile it's of, and which time round (a profile emptied starts afresh).
    @ObservationIgnored private var owner: String?
    @ObservationIgnored private var change = NotificationCenter.HistoryChange.all
    /// The library changed in more than where a video was left: the widgets' lists are looked at again.
    @ObservationIgnored private var shapeChanged = true
    @ObservationIgnored private var refreshing: Task<Void, Never>?
    @ObservationIgnored private var listening: Set<AnyCancellable> = []

    /// A window is showing this profile.
    func open() async {
        let wanted = "\(ProfileState.shared.currentId)#\(ProfileState.shared.resets)"
        guard owner != wanted else { return }
        owner = wanted
        change = .all
        if !byVideo.isEmpty { byVideo = [:] }
        if listening.isEmpty {
            NotificationCenter.historyChanged.sink { [weak self] change in
                MainActor.assumeIsolated { self?.note(change) }
            }.store(in: &listening)
            NotificationCenter.libraryShapeChanged.sink { [weak self] in
                MainActor.assumeIsolated { self?.shapeChanged = true }
            }.store(in: &listening)
        }
        shapeChanged = false
        await refresh()
        SpeedLog.note("progress bars known (\(byVideo.count))")
        await WidgetShelfWriter.update()
    }

    /// Saves come in bursts (and every half minute while playing): taken as one.
    private func note(_ new: NotificationCenter.HistoryChange) {
        change = change.and(new)
        refreshing?.cancel()
        refreshing = Task {
            // Long enough to take a burst of saves as one, short enough that bars move at once.
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled else { return }
            let moved = await refresh()
            // The widgets' lists: only when a bar moved, or something was added or removed.
            if moved || shapeChanged || WidgetShelfWriter.isBehind {
                shapeChanged = false
                await WidgetShelfWriter.update()
            }
        }
    }

    @discardableResult
    private func refresh() async -> Bool {
        let change = change, profile = Profiles.currentId, owner = owner
        self.change = .none
        switch change {
        case .none:
            return false
        case .entries(let entries):
            let found = await LibraryMaintenance.home().progress(ofEntries: entries, profile: profile)
            guard owner == self.owner else { return false }
            let moved = found.filter { byVideo[$0.key] != $0.value }
            guard !moved.isEmpty else { return false }
            var progress = byVideo
            for (id, value) in moved { progress[id] = value }
            byVideo = progress
            return true
        case .all:
            let progress = await LibraryMaintenance.home().progressByVideo(profile: profile)
            guard owner == self.owner, progress != byVideo else { return false }
            byVideo = progress
            return true
        }
    }
}
