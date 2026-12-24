import Foundation
import os

/// How fast this connection is just now, from what's being fetched anyway (the requests made to open a
/// video, pictures, and the video streams themselves): what the next video can start with. Nothing is
/// fetched to find out, and only the last moments count.
final class SpeedMeter: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    static let shared = SpeedMeter()

    private struct Sample { let bits: Double, at: Date }
    private struct State {
        var requests: [Sample] = []
        /// From a video stream: a long download, so the truest there is.
        var stream: Sample?
    }
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// Bits a second, or nil when nothing recent says.
    var estimate: Double? {
        state.withLock { state in
            if let stream = state.stream, Date.now.timeIntervalSince(stream.at) < 180 { return stream.bits }
            // Several at once share the connection, so the fastest of them is the nearest to it.
            return state.requests.filter { Date.now.timeIntervalSince($0.at) < 60 }.map(\.bits).max()
        }
    }

    /// What the last video managed on this network, for half an hour: a slow one is remembered longer than
    /// `estimate` holds, so the next video doesn't ask for more than it had.
    var lastVideo: Double? {
        state.withLock { state in state.stream.flatMap { Date.now.timeIntervalSince($0.at) < 1800 ? $0.bits : nil } }
    }

    func noteStream(bits: Double) {
        guard bits.isFinite, bits > 10_000 else { return }
        state.withLock { $0.stream = Sample(bits: bits, at: .now) }
    }

    /// Another network: what the last one managed says nothing about this one.
    func forget() { state.withLock { $0 = State() } }

    func urlSession(_ session: URLSession, task: URLSessionTask, didFinishCollecting metrics: URLSessionTaskMetrics) {
        guard let last = metrics.transactionMetrics.last, last.resourceFetchType == .networkLoad,
              let start = last.responseStartDate, let end = last.responseEndDate else { return }
        let bytes = Double(last.countOfResponseBodyBytesReceived), seconds = end.timeIntervalSince(start)
        #if DEBUG
        if CommandLine.arguments.contains("--slow-check") { print(String(format: "  [meter] %@ %.0f bytes, first byte after %.2f s, body %.3f s", task.originalRequest?.url?.host ?? "?", bytes, start.timeIntervalSince(last.requestEndDate ?? start), seconds)) }
        #endif
        // Too little to tell: the first packets of anything arrive at once.
        guard bytes >= 24_000 else { return }
        let bits = bytes * 8 / max(seconds, 0.01)
        state.withLock { state in
            state.requests.append(Sample(bits: bits, at: .now))
            if state.requests.count > 20 { state.requests.removeFirst() }
        }
    }
}
