import Foundation
import os

/// `--speed-log` (developer builds): prints how long the work behind the screens takes, and how often it's
/// done. Nothing in a release build.
enum SpeedLog {
    #if DEBUG
    static let isOn = CommandLine.arguments.contains("--speed-log")
    private static let began = ContinuousClock.now
    private static let counts = OSAllocatedUnfairLock(initialState: [String: Int]())

    /// Called first thing, so what's printed is counted from the launch.
    static func start() {
        guard isOn else { return }
        _ = began
        // What's counted rather than timed: every ten seconds, what has moved.
        Task.detached(priority: .background) {
            var before: [String: Int] = [:]
            while true {
                try? await Task.sleep(for: .seconds(10))
                let now = counts.withLock { $0 }
                let moved = now.filter { before[$0.key] != $0.value }.sorted { $0.key < $1.key }
                before = now
                if !moved.isEmpty { note("counts: " + moved.map { "\($0.key) \($0.value)" }.joined(separator: ", ")) }
            }
        }
    }

    static func note(_ text: @autoclosure () -> String) {
        guard isOn else { return }
        print(String(format: "[speed] %7.2f s  ", began.duration(to: .now) / .seconds(1)) + text())
    }

    static func count(_ name: String) {
        guard isOn else { return }
        counts.withLock { $0[name, default: 0] += 1 }
    }

    static func timed<Value>(_ name: String, _ body: () throws -> Value) rethrows -> Value {
        guard isOn else { return try body() }
        let start = ContinuousClock.now
        defer { note(String(format: "%@ %.1f ms%@", name, start.duration(to: .now) / .milliseconds(1), Thread.isMainThread ? " (main)" : "")) }
        return try body()
    }
    #else
    @inline(__always) static func start() {}
    @inline(__always) static func note(_ text: @autoclosure () -> String) {}
    @inline(__always) static func count(_ name: String) {}
    @inline(__always) static func timed<Value>(_ name: String, _ body: () throws -> Value) rethrows -> Value { try body() }
    #endif
}
