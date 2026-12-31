#if DEBUG && os(macOS)
import AppKit
import SwiftData

/// `--demo-history-menus <n>` (with `--demo-tab history`): n videos watched today and a few on the days before, then every
/// picture on the page is right-clicked, and the third is removed from its menu. Each has to be about the one clicked: a list
/// opens the first one's for all of them.
@MainActor
enum HistoryMenuCheck {
    private static var began = false

    static func run(in context: ModelContext) {
        guard let count = DemoLaunch.value("--demo-history-menus").flatMap(Int.init), !began else { return }
        began = true
        // (On its own: the page's task ends as the page is made again.)
        Task { await check(count, in: context) }
    }

    private static func check(_ count: Int, in context: ModelContext) async {
        for index in 0..<count + 6 {
            let at = index < count ? Date.now.addingTimeInterval(-Double(index) * 60) : Date.now.addingTimeInterval(-86_400 * Double(1 + index % 2) - Double(index) * 60)
            let record = WatchRecord(videoId: "menu" + String(format: "%07d", index), title: "Sample Video \(index)", author: "Channel \(index)", channelId: "UCmenu\(index)",
                                     lengthSeconds: 700, position: index % 3 == 0 ? 200 : 700, lastWatched: at)
            context.insert(record)
        }
        context.saveOrLog()
        func pictured() -> NSWindow? { NSApp.windows.first { $0.contentView.map { !areas(in: $0).isEmpty } ?? false } }
        for _ in 0..<50 where pictured() == nil { try? await Task.sleep(for: .milliseconds(200)) }
        try? await Task.sleep(for: .seconds(1))
        guard let window = pictured(), let page = window.contentView else {
            return say("no pictures found in \(NSApp.windows.map { "\(type(of: $0)) \($0.contentView.map { views(in: $0) } ?? 0)" })")
        }
        let before = titles()
        await eachMenu(in: window, page)
        guard let area = areas(in: page).first(where: { $0.id == "menu0000002" }) else { return say("too few") }
        let clicked = area.id
        _ = await menu(of: area, in: window, choosing: "Remove from History")
        try? await Task.sleep(for: .seconds(2))
        let gone = before.subtracting(titles())
        // Then the ones further down, beside "Left Unfinished".
        var outer = areas(in: page).first?.enclosingScrollView
        while let further = outer?.enclosingScrollView { outer = further }
        if let list = outer?.documentView { list.scroll(NSPoint(x: 0, y: list.bounds.height)) }
        try? await Task.sleep(for: .seconds(1))
        await eachMenu(in: window, page)
        say(gone == [clicked] ? "✓ removed the one clicked (\(clicked))" : "✗ clicked \(clicked), removed \(gone.sorted())")
    }

    private static func eachMenu(in window: NSWindow, _ page: NSView) async {
        for area in areas(in: page) {
            let menu = await menu(of: area, in: window)
            say("menu of \(area.id): \(menu?.items.map { $0.isSeparatorItem ? "-" : $0.isEnabled ? $0.title : $0.title + " (off)" } ?? ["none"])")
        }
    }

    private static func titles() -> Set<String> { Set(HistoryModel.shared.list.days.flatMap { $0.entries.map(\.videoId) }) }
    private static func say(_ text: String) { print("[history menus] \(text)") }
    private static func page(_ window: NSWindow, shows point: NSPoint) -> Bool { window.contentView?.bounds.contains(point) == true }
    private static func views(in view: NSView) -> Int { view.subviews.reduce(1) { $0 + views(in: $1) } }
    private static func areas(in view: NSView) -> [CardMenuView] { (view as? CardMenuView).map { [$0] } ?? view.subviews.flatMap(areas) }

    /// Right-clicks the middle of it, and closes what opened (having chosen something in it).
    private static func menu(of area: CardMenuView, in window: NSWindow, choosing title: String? = nil) async -> NSMenu? {
        final class Opened { var menu: NSMenu? }
        nonisolated(unsafe) let opened = Opened()
        let watching = NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { note in
            nonisolated(unsafe) let menu = note.object as? NSMenu
            MainActor.assumeIsolated {
                opened.menu = menu
                if let title, let place = menu?.indexOfItem(withTitle: title), place >= 0 { menu?.performActionForItem(at: place) }
                RunLoop.main.perform(inModes: [.eventTracking, .default]) { MainActor.assumeIsolated { menu?.cancelTrackingWithoutAnimation() } }
            }
        }
        defer { NotificationCenter.default.removeObserver(watching) }
        let middle = area.convert(NSPoint(x: area.bounds.midX, y: area.bounds.midY), to: nil)
        // (Laid out, and out of sight.)
        guard page(window, shows: middle) else { return nil }
        for type in [NSEvent.EventType.rightMouseDown, .rightMouseUp] {
            guard let event = NSEvent.mouseEvent(with: type, location: middle, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                 context: nil, eventNumber: 0, clickCount: 1, pressure: 1), let raw = event.cgEvent else { return nil }
            raw.setIntegerValueField(.mouseEventButtonNumber, value: 1)
            if let right = NSEvent(cgEvent: raw) { NSApp.postEvent(right, atStart: false) }
        }
        try? await Task.sleep(for: .milliseconds(500))
        return opened.menu
    }
}
#endif
