#if DEBUG && os(iOS)
import Foundation
import SwiftData
import SwiftUI
import UIKit

/// `--demo-history-stress <seconds>` (with `--demo-tab history --demo-sample`): History worked by hand and by iCloud at
/// once, to find what stops it. Days and weeks are picked, rows are removed, picked and searched for, videos opened and
/// closed, the list is thrown about, and meanwhile other videos arrive, change and go in the library, on its own worker too.
/// Every step is printed before it's made, so the last one printed is the one that stopped it. `--demo-stress-seed <n>`
/// makes the same run again.
@MainActor
enum HistoryStress {
    static let seconds = DemoLaunch.value("--demo-history-stress").flatMap(Double.init)
    /// Only these steps, by name (to narrow one down).
    static let only = DemoLaunch.value("--demo-stress-only").map { Set($0.split(separator: ",").map(String.init)) }

    struct Dice: RandomNumberGenerator {
        var state: UInt64
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }

    /// 1,500 videos over half a year, some of them watched on several days, some days with a great many.
    static func fill(_ context: ModelContext) {
        guard ((try? context.fetchCount(FetchDescriptor<WatchRecord>())) ?? 0) < 1_000 else { return }
        var dice = Dice(state: 7)
        for index in 0..<1_500 {
            let id = name(index), length = Int.random(in: 40...5_400, using: &dice)
            let day = index < 60 ? 0 : index < 260 ? Int.random(in: 1...6, using: &dice) : Int.random(in: 7...180, using: &dice)
            let at = Date.now.addingTimeInterval(-Double(day) * 86_400 - Double.random(in: 0...20_000, using: &dice))
            context.insert(WatchRecord(videoId: id, title: "Sample Video \(index)", author: "Channel \(index % 40)", channelId: "UCstress\(index % 40)",
                                       lengthSeconds: length, position: Double(length) * Double.random(in: 0...1, using: &dice), lastWatched: at))
            for sitting in 0..<(index % 4) {
                context.insert(WatchSession(videoId: id, title: "Sample Video \(index)", channelId: "UCstress\(index % 40)", channelName: "Channel \(index % 40)",
                                            startedAt: at.addingTimeInterval(-Double(sitting) * 86_400 * 1.4), seconds: Double.random(in: 10...2_000, using: &dice), lengthSeconds: length))
            }
        }
        context.saveOrLog()
    }

    /// The open video's page goes back to the list.
    static let closeVideo = Notification.Name("HistoryStress.closeVideo")

    static func name(_ index: Int) -> String { "smpl" + String(format: "%07d", index) }

    /// How wide and tall the app is just now.
    static var screen: String {
        let size = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.effectiveGeometry.coordinateSpace.bounds.size }.first ?? .zero
        return "\(Int(size.width)) x \(Int(size.height))"
    }

    /// The list under the page, thrown to somewhere in it.
    static func fling(_ dice: inout Dice) {
        func lists(in view: UIView) -> [UICollectionView] { (view as? UICollectionView).map { [$0] } ?? view.subviews.flatMap(lists) }
        let windows = UIApplication.shared.connectedScenes.compactMap { ($0 as? UIWindowScene)?.windows }.joined()
        guard let list = windows.flatMap(lists).filter({ $0.window != nil && $0.contentSize.height > 1_000 }).max(by: { $0.contentSize.height < $1.contentSize.height }) else { return }
        let most = min(list.contentSize.height - list.bounds.height, 6_000)
        guard most > 0 else { return }
        list.setContentOffset(CGPoint(x: 0, y: CGFloat.random(in: -100...most, using: &dice)), animated: Bool.random(using: &dice))
    }
}

extension LibraryMaintenance {
    /// As iCloud brings things: a video's record changed, one with two copies, or one gone, saved off the main thread.
    func stir(_ index: Int) {
        let id = "smpl" + String(format: "%07d", index)
        let found = (try? modelContext.fetch(FetchDescriptor<WatchRecord>(predicate: #Predicate { $0.videoId == id }))) ?? []
        guard let first = found.first else { return }
        switch index % 3 {
        case 0: first.lastWatched = .now.addingTimeInterval(-Double(index % 600) * 700); first.position += 60
        case 1:
            let copy = WatchRecord(videoId: id, title: first.title, author: first.author, channelId: first.channelId, lengthSeconds: first.lengthSeconds, lastWatched: .now)
            copy.profileId = first.profileId
            modelContext.insert(copy)
        default: found.forEach(modelContext.delete)
        }
        keepChanges()
    }
}

extension HistoryModel {
    /// Read again from the start, as after an import from iCloud.
    func reread() { NotificationCenter.default.post(name: CloudSync.didImport, object: nil) }
}
#endif
