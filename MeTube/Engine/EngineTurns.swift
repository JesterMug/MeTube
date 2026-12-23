import Foundation
import os

/// Who goes first. Everything asked of YouTube is worked out on one queue, where one long answer takes a
/// tenth of a second or more: a video you've just opened waited behind lengths, kinds and mixes nobody was
/// looking at. Those are asked `quietly`: two at a time, and none begun while something you asked for is on
/// its way. One already under way is finished.
final class EngineTurns: Sendable {
    enum Turn: Sendable {
        /// Asked for by someone waiting to see it.
        case front
        /// Nobody is waiting: begun when there's nothing else to do.
        case quiet
        /// Quiet, and its turn has come (what it asks in turn doesn't wait again).
        case quietUnderWay
    }

    @TaskLocal static var current = Turn.front

    private struct State {
        var front = 0, quiet = 0
        var waiting: [CheckedContinuation<Void, Never>] = []
    }
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    static let mostQuiet = 2

    /// Runs `body` in its turn.
    func take<Value>(_ body: () async throws -> Value) async throws -> Value {
        switch Self.current {
        case .quietUnderWay:
            return try await body()
        case .front:
            state.withLockUnchecked { $0.front += 1 }
            defer { leave(quiet: false) }
            return try await body()
        case .quiet:
            await withCheckedContinuation { continuation in
                let now = state.withLockUnchecked { state in
                    guard state.front > 0 || state.quiet >= Self.mostQuiet || !state.waiting.isEmpty else { state.quiet += 1; return true }
                    state.waiting.append(continuation)
                    return false
                }
                if now { continuation.resume() }
            }
            defer { leave(quiet: true) }
            // (Not wanted any more by the time its turn came.)
            try Task.checkCancellation()
            return try await Self.$current.withValue(.quietUnderWay) { try await body() }
        }
    }

    private func leave(quiet: Bool) {
        let next = state.withLockUnchecked { state -> [CheckedContinuation<Void, Never>] in
            if quiet { state.quiet -= 1 } else { state.front -= 1 }
            guard state.front == 0 else { return [] }
            let room = min(Self.mostQuiet - state.quiet, state.waiting.count)
            guard room > 0 else { return [] }
            state.quiet += room
            defer { state.waiting.removeFirst(room) }
            return Array(state.waiting.prefix(room))
        }
        for continuation in next { continuation.resume() }
    }
}

extension YouTubeEngine {
    /// What's asked for in `body` gives way to anything someone is waiting for (see `EngineTurns`), and isn't
    /// asked at all while YouTube is being left alone, or beyond the hour's allowance (see `EngineRest`).
    func quietly<Value>(_ body: (YouTubeEngine) async throws -> Value) async throws -> Value {
        guard EngineRest.shared.mayAsk() else { throw URLError(.resourceUnavailable) }
        return try await EngineTurns.$current.withValue(.quiet) { try await body(self) }
    }

    /// The lengths of a channel's newest videos (Shorts and past streams too), dozens for one question.
    /// Asking after each video took one apiece, and those are the questions YouTube counts.
    func lengths(ofChannel id: String) async throws -> [String: Int] {
        guard id.hasPrefix("UC"), !EngineRest.lists.isRefused() else { throw URLError(.resourceUnavailable) }
        // (Every channel's uploads are a playlist, under the channel's ID with another beginning.)
        let list = try await EngineTurns.$current.withValue(.quiet) { try await playlist("UU" + id.dropFirst(2), limit: 1) }
        return list.videos.prefix(40).reduce(into: [:]) { lengths, video in
            if let seconds = video.duration.flatMap(parseDuration), seconds > 0 { lengths[video.id] = seconds }
        }
    }
}
