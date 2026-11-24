#if DEBUG
import Foundation
import SwiftData

/// Debug-only launch arguments for driving the app from the command line (simulators, screenshots):
///   --demo-seed            add a few sample subscriptions if the library is empty
///   --demo-tab <name>      feed | history | channels | search
///   --demo-search <query>  open Search and run the query
///   --demo-video <id>      open the watch page for a video
enum DemoLaunch {
    static func value(_ key: String) -> String? {
        let args = CommandLine.arguments
        guard let i = args.firstIndex(of: key), i + 1 < args.count else { return nil }
        return args[i + 1]
    }

    static var wantsSeed: Bool { CommandLine.arguments.contains("--demo-seed") }

    @MainActor
    static func seedIfNeeded(_ context: ModelContext) {
        guard wantsSeed, ((try? context.fetchCount(FetchDescriptor<Subscription>())) ?? 0) == 0 else { return }
        let samples = [
            ("UC6nSFpj9HTCZ5t-N3Rm3-HA", "Vsauce"),
            ("UCdemoCircuitLab000000000", "Circuit Lab"),
            ("UCdemoChessCorner00000000", "ChessCorner"),
            ("UC2C_jShtL725hvbm1arSV9w", "CGP Grey"),
            ("UCHnyfMqiRRG1u-2MsSQLbXA", "Veritasium"),
            ("UCsXVk37bltHxD1rDPwtNM8Q", "Kurzgesagt – In a Nutshell"),
        ]
        for (id, name) in samples { context.insert(Subscription(channelId: id, name: name)) }
        try? context.save()
    }
}
#endif
