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
    /// Nobody asked, but it's for something on the screen (a card's length): before what nobody can see.
    @TaskLocal static var isShown = false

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

/// How far apart the questions nobody is waiting for are asked. Asked as fast as they were answered, a launch or a
/// long page sent the whole hour's worth in its first minute. A few may go together, and the rest follow at a
/// steady walk: what's on the screen a second apart, and what nobody can see ten.
final class EnginePace: Sendable {
    static let shared = EnginePace()

    struct Lane: Sendable {
        let together: Int
        let apart: TimeInterval
    }
    static let shown = Lane(together: 12, apart: 1), unseen = Lane(together: 6, apart: 10)

    /// When each lane would be free again, if everything had been asked at its walk.
    private let free = OSAllocatedUnfairLock(initialState: (shown: Date.distantPast, unseen: Date.distantPast))

    /// How long the next question waits. Its place is taken from here on.
    func wait(shown: Bool, now: Date = .now) -> TimeInterval {
        let lane = shown ? Self.shown : Self.unseen
        return free.withLock { free in
            // (A clock put back doesn't leave it waiting for hours.)
            let kept = shown ? free.shown : free.unseen, longest = Double(EngineRest.listAllowance) * lane.apart
            let due = kept.timeIntervalSince(now) > longest ? now : max(kept, now)
            if shown { free.shown = due + lane.apart } else { free.unseen = due + lane.apart }
            return max(0, due.timeIntervalSince(now) - Double(lane.together - 1) * lane.apart)
        }
    }
}

extension YouTubeEngine {
    /// What's asked for in `body` gives way to anything someone is waiting for (see `EngineTurns`), is spread out
    /// (see `EnginePace`), and isn't asked at all while YouTube is being left alone, or beyond the hour's allowance
    /// (see `EngineRest`).
    /// `onScreen`: for something being looked at.
    func quietly<Value>(onScreen: Bool = false, _ body: (YouTubeEngine) async throws -> Value) async throws -> Value {
        guard !EngineRest.shared.isRefused() else { throw URLError(.resourceUnavailable) }
        return try await EngineTurns.$isShown.withValue(onScreen) {
            try await EngineTurns.$current.withValue(.quiet) { try await body(self) }
        }
    }
}
