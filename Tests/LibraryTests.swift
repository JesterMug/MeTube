import Foundation
import Testing
@testable import KoTube

/// The library's own checks (`MeTube/App/LibraryCheck.swift` and `DataCheck.swift`), each failure an issue of
/// its own. They use made-up libraries in memory, never the app's.
///
/// Run on a simulator: opened on a Mac, the app would open the library of whoever is running them.
@MainActor
@Suite(.serialized)
struct LibraryTests {
    private let folder = FileManager.default.temporaryDirectory.appending(path: "KoTubeTests-\(UUID().uuidString)", directoryHint: .isDirectory)

    @Test("Library, sync, taste, Recap, History and the engine's rules")
    func library() async throws {
        try await run { await EngineCheck.libraryCheck(in: $0) }
    }

    @Test("Everything that moves in and out of the library")
    func data() async throws {
        try await run { await EngineCheck.dataCheck(in: $0) }
    }

    private func run(_ checks: (URL) async -> [String]) async throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        for failure in await checks(folder) { Issue.record("\(failure)") }
    }
}
