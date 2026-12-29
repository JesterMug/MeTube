import Foundation
import os

/// The same thing asked for twice is fetched once: two asking at the same moment share the answer, and
/// one asking a few minutes later is given it (reopening a video, a description read for Personalisation
/// and then opened). Kept in memory only, and forgotten when the connection changes: stream links
/// belong to the address they were given to.
final class RequestCache: Sendable {
    static let shared = RequestCache()

    private struct State {
        var kept: [String: (value: any Sendable, until: Date)] = [:]
        var running: [String: (id: UUID, task: Task<any Sendable, Error>)] = [:]
        /// Bumped by `forget`, so an answer already on its way isn't kept after it.
        var generation = 0
    }
    private let state = OSAllocatedUnfairLock(uncheckedState: State())
    private static let limit = 40

    func value<Value: Sendable>(_ key: String, lasting seconds: TimeInterval, keepIf: @escaping @Sendable (Value) -> Bool = { _ in true },
                                fetch: @escaping @Sendable () async throws -> Value) async throws -> Value {
        let task: Task<any Sendable, Error> = state.withLockUnchecked { state in
            if let kept = state.kept[key], kept.until > .now { let value = kept.value; return Task { value } }
            if let running = state.running[key] { return running.task }
            let id = UUID(), generation = state.generation
            let task = Task<any Sendable, Error> {
                do {
                    let value = try await fetch()
                    self.finish(key, id, seconds > 0 && keepIf(value) ? (value, Date.now.addingTimeInterval(seconds)) : nil, generation)
                    return value
                } catch {
                    self.finish(key, id, nil, generation)
                    throw error
                }
            }
            state.running[key] = (id, task)
            return task
        }
        guard let value = try await task.value as? Value else { return try await fetch() }
        try Task.checkCancellation()
        return value
    }

    private func finish(_ key: String, _ id: UUID, _ entry: (value: any Sendable, until: Date)?, _ generation: Int) {
        state.withLockUnchecked { state in
            if state.running[key]?.id == id { state.running[key] = nil }
            guard let entry, state.generation == generation else { return }
            if state.kept.count >= Self.limit {
                let now = Date.now
                state.kept = state.kept.filter { $0.value.until > now }
                if state.kept.count >= Self.limit, let oldest = state.kept.min(by: { $0.value.until < $1.value.until })?.key { state.kept[oldest] = nil }
            }
            state.kept[key] = entry
        }
    }

    /// Whether asking for this now would cost nothing: it's here, or on its way.
    func has(_ key: String) -> Bool {
        state.withLockUnchecked { $0.running[key] != nil || $0.kept[key].map { $0.until > .now } ?? false }
    }

    /// A refused stream, say: asked for afresh next time.
    func forget(_ key: String) {
        state.withLockUnchecked { state in
            state.kept[key] = nil
            state.running[key] = nil
            state.generation += 1
        }
    }

    func forgetAll() {
        state.withLockUnchecked { state in
            state.kept = [:]
            state.running = [:]
            state.generation += 1
        }
    }
}
