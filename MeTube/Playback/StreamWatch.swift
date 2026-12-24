import AVFoundation
import Foundation

/// Watches a stream for the ways it can go wrong part-way: refused by the server (its links run out,
/// or stop being honoured), cut off, or simply not arriving. The player by itself only says so when it
/// has given up, and sometimes never does: it waits, loading, for good.
@MainActor
final class StreamWatch {
    enum Trouble: String {
        case failed, cutOff, refused, stuck
        /// Too much was asked of the server from this connection: asking again at once only makes it worse.
        case busy

        static func of(_ error: Error?) -> Trouble {
            var next = error as NSError?
            while let error = next {
                if error.code == -16845 || error.localizedDescription.contains("429") { return .busy }
                if StreamWatch.isRefusal(error.code, error.localizedDescription) { return .refused }
                next = error.userInfo[NSUnderlyingErrorKey] as? NSError
            }
            return .failed
        }
    }

    /// The stream needs fetching again.
    var onTrouble: ((Trouble) -> Void)?
    /// Waiting for more, for longer than a moment (or not any longer).
    var onWaiting: ((Bool) -> Void)?

    private let player: AVPlayer
    private var controlObservation: NSKeyValueObservation?
    private var observers: [NSObjectProtocol] = []
    private var waiting: Task<Void, Never>?
    /// It plays from a download: however long it waits (for a TV, say), nothing is wrong with it. Only the
    /// player giving up on the file is trouble.
    var isFile = false
    private var isRefused = false
    private var isBusy = false
    /// When the server refused this item's requests, lately. The player asks again by itself, and can
    /// play the few seconds it has over and over meanwhile, never waiting long enough to be noticed.
    private var refusals: [Date] = []

    /// Not arriving at all for this long, with a connection: fetched again.
    nonisolated static let patience: TimeInterval = 9
    /// Refused as well as stopped: no need to wait.
    nonisolated static let refusedPatience: TimeInterval = 2
    /// Its requests keep going wrong as well (dropped, never answered): it won't come by waiting.
    nonisolated static let faultyPatience: TimeInterval = 3
    private var faults: [Date] = []

    /// How long nothing may arrive, by what has gone wrong lately.
    nonisolated static func patience(refused: Bool, faults: Int) -> TimeInterval {
        refused ? refusedPatience : faults >= 2 ? faultyPatience : patience
    }

    init(player: AVPlayer) {
        self.player = player
        controlObservation = player.observe(\.timeControlStatus, options: [.new]) { [weak self] _, _ in
            Task { @MainActor in self?.controlChanged() }
        }
    }

    /// A new item: what the last one did says nothing of it.
    func follow(_ item: AVPlayerItem) {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        isRefused = false
        isBusy = false
        refusals = []
        faults = []
        stopWaiting()
        observers = [
            NotificationCenter.default.addObserver(forName: AVPlayerItem.failedToPlayToEndTimeNotification, object: item, queue: .main) { [weak self] note in
                let trouble = Trouble.of(note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? Error)
                let error = note.userInfo?[AVPlayerItemFailedToPlayToEndTimeErrorKey] as? NSError
                Log.playback.notice("stream failed to play to its end: \(error?.domain ?? "-", privacy: .public) \(error?.code ?? 0)")
                MainActor.assumeIsolated { self?.report(trouble == .failed ? .cutOff : trouble) }
            },
            // The rest of it missing: said to have ended, part-way.
            NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] note in
                MainActor.assumeIsolated {
                    guard let self, let item = self.player.currentItem, self.endedEarly(item) else { return }
                    Log.playback.notice("stream ended at \(item.currentTime().seconds, format: .fixed(precision: 0)) of \(Int(self.length ?? 0))")
                    self.report(.cutOff)
                }
            },
            NotificationCenter.default.addObserver(forName: AVPlayerItem.newErrorLogEntryNotification, object: item, queue: .main) { [weak self] note in
                guard let watch = self else { return }
                (note.object as? AVPlayerItem)?.fetchErrorLog { [weak watch] log in
                    let entry = log?.events.last
                    let code = entry?.errorStatusCode ?? 0, comment = entry?.errorComment ?? ""
                    Task { @MainActor in watch?.logged(code, comment) }
                }
            },
        ]
        controlChanged()
    }

    func stop() {
        for observer in observers { NotificationCenter.default.removeObserver(observer) }
        observers = []
        controlObservation?.invalidate()
        controlObservation = nil
        stopWaiting()
        onTrouble = nil
        onWaiting = nil
    }

    func report(_ trouble: Trouble) {
        stopWaiting()
        onTrouble?(trouble)
    }

    /// How long the video really is, where that's known: a stream with its end missing says it's shorter.
    var length: Double?

    /// Over well before its length (live, which has none, aside).
    func endedEarly(_ item: AVPlayerItem) -> Bool {
        let at = item.currentTime().seconds
        guard let length, length > 30, at.isFinite else { return false }
        return length - at > 12
    }

    /// The server's answers to the stream's requests, as the player's log has them.
    nonisolated static func isRefusal(_ code: Int, _ comment: String) -> Bool {
        [403, 404, 410, -12660, -12937, -12938].contains(code) || comment.contains("403") || comment.contains("410") || comment.localizedCaseInsensitiveContains("forbidden")
    }

    /// A request that was dropped, never answered, or met a server in trouble.
    nonisolated static func isFault(_ code: Int) -> Bool {
        [-1001, -1004, -1005, -12889, -15628].contains(code) || (500..<600).contains(code)
    }

    private func logged(_ code: Int, _ comment: String) {
        Log.playback.notice("stream log \(code, privacy: .public) \(Log.clean(comment), privacy: .public)")
        if code == -16845 || comment.contains("429") { isBusy = true }
        if Self.isRefusal(code, comment) {
            isRefused = true
            refusals = refusals.filter { $0.timeIntervalSinceNow > -20 } + [.now]
            // Refused again and again: its links are no good, whatever the player is doing.
            if refusals.count >= 3 {
                refusals = []
                return report(isBusy ? .busy : .refused)
            }
        }
        if Self.isFault(code) { faults = faults.filter { $0.timeIntervalSinceNow > -20 } + [.now] }
        if isRefused, player.timeControlStatus == .waitingToPlayAtSpecifiedRate { startWaiting() }
    }

    private func controlChanged() {
        // (Waiting for others, watching together, isn't waiting for the stream.)
        if player.timeControlStatus == .waitingToPlayAtSpecifiedRate, player.reasonForWaitingToPlay != .waitingForCoordinatedPlayback, player.currentItem != nil {
            if waiting == nil { startWaiting() }
        } else {
            stopWaiting()
        }
    }

    private func stopWaiting() {
        waiting?.cancel()
        waiting = nil
        onWaiting?(false)
    }

    /// Bytes of the stream so far.
    private func arrived() async -> Int64 {
        guard let item = player.currentItem else { return 0 }
        return await withCheckedContinuation { done in
            item.fetchAccessLog { log in done.resume(returning: log?.events.reduce(0) { $0 + max(0, $1.numberOfBytesTransferred) } ?? 0) }
        }
    }

    private func startWaiting() {
        waiting?.cancel()
        waiting = Task { [weak self] in
            var last = await self?.arrived() ?? 0, quiet = 0.0, waited = 0.0
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                waited += 1
                if waited >= 4, !self.isFile { self.onWaiting?(true) }
                // No connection at all: nothing to ask for until there is.
                guard Connection.isUp, !self.isFile else { quiet = 0; continue }
                let now = await self.arrived()
                guard !Task.isCancelled else { return }
                        // Slow, but coming.
                if now > last + 30_000 { quiet = 0 } else { quiet += 1 }
                last = now
                if quiet >= Self.patience(refused: self.isRefused, faults: self.faults.count { $0.timeIntervalSinceNow > -20 }) {
                    self.waiting = nil
                    self.onTrouble?(self.isBusy ? .busy : self.isRefused ? .refused : .stuck)
                    return
                }
            }
        }
    }
}
