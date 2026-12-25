#if os(macOS)
import AppKit
import SwiftData
import SwiftUI

/// A Mac window's search: one field at the end of its toolbar, on every page. It finds what you have first, then
/// asks YouTube. On a page that can be searched itself (History, a playlist), it starts with that page's tag and
/// narrows the page as you type; without the tag it looks everywhere.
@MainActor @Observable
final class WindowSearch {
    /// The window in front's (see `WindowHistory.current`).
    static weak var current: WindowSearch?

    /// A page that can be searched by itself.
    struct Page {
        let id: UUID
        let name: String
        let search: (String) -> Void
    }

    let finder = FinderModel()
    private(set) var page: Page?
    /// Looking only through the page: its tag is in the field.
    private(set) var isNarrowed = false
    /// The panel of what's found is open.
    private(set) var isOpen = false
    /// The field has the keys.
    private(set) var isEditing = false
    /// Bumped to put the cursor in the field.
    private(set) var focusRequests = 0
    /// What the results on the page are for (a search page), put back in the field when it's left alone.
    @ObservationIgnored private var asked = ""
    /// Goes to what's chosen (set by the window).
    @ObservationIgnored var choose: (PaletteAction) -> Void = { _ in }

    /// What's in the field. (The finder looks only while its panel is open: narrowing a page asks nobody else.)
    var text = "" {
        didSet {
            guard text != oldValue else { return }
            if isNarrowed { page?.search(text) }
        }
    }

    /// Typed (or cleared) by hand. Only this opens the panel, never a page putting its own words in the field.
    func typed(_ words: String) {
        text = words
        if !isNarrowed { open() }
    }

    private func open() {
        finder.text = text
        if !isOpen { isOpen = true }
    }

    // MARK: Pages

    /// A page with a search of its own is showing.
    func entered(_ page: Page, searching text: String) {
        self.page = page
        isNarrowed = true
        isOpen = false
        self.text = text
    }

    func left(_ id: UUID) {
        guard page?.id == id else { return }
        page = nil
        isNarrowed = false
        text = asked
    }

    /// The window shows another page: a search page's own words are in the field, and any other starts empty.
    func showing(_ route: Route?) {
        if case .search(let words)? = route { asked = words } else { asked = "" }
        isOpen = false
        if page == nil { text = asked }
    }

    // MARK: The field

    /// `everywhere`: Go To (⌘K), which isn't only about the page.
    func focus(everywhere: Bool) {
        if everywhere, isNarrowed { widen() }
        isWanted = true
        focusRequests += 1
    }

    /// The cursor out of the field, and the panel away.
    func leave() {
        WindowControl.keyWindow?.makeFirstResponder(nil)
        close()
    }

    /// The cursor is asked for, until a field takes it (one just opening, too).
    @ObservationIgnored private(set) var isWanted = false
    func taken() { isWanted = false }

    /// Search asked for from outside the app: the window in front's, or the first to open.
    static func focusFront() {
        if let current { current.focus(everywhere: true) } else { isAwaited = true }
    }
    private static var isAwaited = false

    /// The window in front has this search.
    func isFront() {
        WindowSearch.current = self
        if Self.isAwaited { Self.isAwaited = false; focus(everywhere: true) }
    }

    func began() {
        isEditing = true
        // (Narrowing a page asks nobody else: what was last typed isn't looked for again.)
        if isNarrowed { finder.text = "" } else { open() }
    }

    func ended() {
        isEditing = false
        close()
    }

    /// The tag taken off: what's typed is looked for everywhere, and the page is whole again.
    func widen() {
        guard isNarrowed else { return }
        isNarrowed = false
        page?.search("")
        if isEditing { open() }
    }

    /// The panel put away. Nothing half typed is left behind, and the page's tag is back.
    func close() {
        isOpen = false
        finder.close()
        guard !isNarrowed else { return }
        text = page == nil ? asked : ""
        isNarrowed = page != nil
    }

    /// Escape: what's typed goes first, then the field is left (true).
    func escape() -> Bool {
        if isNarrowed, !text.isEmpty { text = ""; return false }
        close()
        return true
    }
}

/// The field, as one of the toolbar's items: the page's tag, what's typed, and a way to clear it.
struct WindowSearchField: View {
    let search: WindowSearch
    /// On the page that's showing (the pages under it have toolbars of their own, out of sight).
    let isInFront: Bool
    let width: CGFloat
    @Environment(\.modelContext) private var context
    @Environment(FeedModel.self) private var feed

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
            if search.isNarrowed, let page = search.page {
                Button { search.widen(); search.focus(everywhere: true) } label: {
                    Text(page.name)
                        .lineLimit(1)
                        .font(.subheadline.weight(.semibold))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 3)
                        .background(.primary.opacity(0.12), in: .capsule)
                        .contentShape(.capsule)
                }
                .buttonStyle(.plain)
                .frame(maxWidth: width * 0.5, alignment: .leading)
                .fixedSize(horizontal: true, vertical: false)
                .help("Searching \(page.name). Click to search everywhere")
                .accessibilityLabel("Searching \(page.name)")
                .accessibilityHint("Searches everywhere instead")
                .id(page.id)  // (Kept from page to page, it went on announcing the one before.)
                .transition(.scale(scale: 0.8, anchor: .leading).combined(with: .opacity))
            }
            SearchTextField(search: search, isInFront: isInFront) {
                search.finder.feed = { feed.videos }
                search.began()
                search.finder.open(context)
            }
            if !search.text.isEmpty {
                Button { search.typed(""); search.focus(everywhere: false) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .help("Clear")
                    .accessibilityLabel("Clear")
                    .transition(.opacity)
            }
        }
        .padding(.horizontal, 10)
        .frame(width: width, height: 28)
        .contentShape(Rectangle())
        .onTapGesture { search.focus(everywhere: false) }
        .animation(.pop, value: search.isNarrowed)
        .animation(.easeOut(duration: 0.12), value: search.text.isEmpty)
    }
}

/// Where it's typed: the Mac's own text field, whose keys (the arrows, Return, Escape, Delete on nothing) are the
/// search's while it has them.
private struct SearchTextField: NSViewRepresentable {
    let search: WindowSearch
    let isInFront: Bool
    let onBegin: () -> Void

    final class Field: NSTextField {
        var began: () -> Void = {}
        var placed: () -> Void = {}
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            if window != nil { placed() }
        }
        override func becomeFirstResponder() -> Bool {
            let took = super.becomeFirstResponder()
            if took { began() }
            return took
        }
    }

    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize: NSFont.systemFontSize)
        field.placeholderString = "Search"
        field.cell?.isScrollable = true
        field.cell?.wraps = false
        field.cell?.usesSingleLineMode = true
        field.delegate = context.coordinator
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: Field, context: Context) {
        let coordinator = context.coordinator
        coordinator.search = search
        field.began = {
            coordinator.isEditing = true
            onBegin()
        }
        if field.stringValue != search.text { field.stringValue = search.text }
        field.setAccessibilityLabel(search.isNarrowed ? "Search \(search.page?.name ?? "")" : "Search")
        // Asked for (Find, Go To, a click beside the words): once, on the page that's showing, as soon as it's
        // in the window.
        _ = search.focusRequests
        let take = { [weak field, search, isInFront] in
            guard isInFront, search.isWanted else { return }
            Task { @MainActor in
                guard let field, let window = field.window, search.isWanted else { return }
                search.taken()
                // (Settings may be in front: typing goes to the window whose field it is.)
                if !window.isKeyWindow { window.makeKeyAndOrderFront(nil) }
                if field.currentEditor() == nil { window.makeFirstResponder(field) }
            }
        }
        field.placed = take
        take()
        // Another page came over this one with the cursor still in it.
        if !isInFront, field.currentEditor() != nil { Task { @MainActor in field.window?.makeFirstResponder(nil) } }
    }

    static func dismantleNSView(_ field: Field, coordinator: Coordinator) {
        if coordinator.isEditing { coordinator.search.ended() }
    }

    func makeCoordinator() -> Coordinator { Coordinator(search: search) }

    @MainActor final class Coordinator: NSObject, NSTextFieldDelegate {
        var search: WindowSearch
        /// This field has the keys (a page can go, and its field with it, while it does).
        var isEditing = false
        init(search: WindowSearch) { self.search = search }

        func controlTextDidChange(_ note: Notification) {
            if let field = note.object as? NSTextField { search.typed(field.stringValue) }
        }

        func controlTextDidEndEditing(_ note: Notification) {
            isEditing = false
            search.ended()
        }

        func control(_ control: NSControl, textView: NSTextView, doCommandBy command: Selector) -> Bool {
            switch command {
            case #selector(NSResponder.moveDown(_:)) where search.isOpen: search.finder.move(by: 1)
            case #selector(NSResponder.moveUp(_:)) where search.isOpen: search.finder.move(by: -1)
            case #selector(NSResponder.insertNewline(_:)):
                // (Narrowed to the page, Return is done with typing: the page keeps what was found.)
                let picked = search.isOpen && !search.isNarrowed ? search.finder.picked : nil
                control.window?.makeFirstResponder(nil)
                if let picked { search.choose(picked.action) }
            case #selector(NSResponder.cancelOperation(_:)):
                if search.escape() { control.window?.makeFirstResponder(nil) }
            case #selector(NSResponder.deleteBackward(_:)) where search.isNarrowed && textView.string.isEmpty: search.widen()
            default: return false
            }
            return true
        }
    }
}

/// What's found, on glass under the field.
struct WindowSearchPanel: View {
    let search: WindowSearch
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        GeometryReader { space in
            ZStack(alignment: .topTrailing) {
                if search.isOpen {
                    // The page dims a little behind it. A click beside it puts it away.
                    Color.black.opacity(scheme == .dark ? 0.22 : 0.08)
                        .ignoresSafeArea()
                        .contentShape(Rectangle())
                        .onTapGesture { search.leave() }
                        .accessibilityHidden(true)
                        .transition(.opacity)
                    FinderList(model: search.finder) { action in
                        search.leave()
                        search.choose(action)
                    }
                    .frame(width: min(Self.width, space.size.width - Self.trailing - 12))
                    .frame(maxHeight: min(560, space.size.height - 24))
                    .fixedSize(horizontal: false, vertical: true)
                    // (Tinted with the window's own colour: words over a busy page need a quiet glass.)
                    .glassEffect(.regular.tint(Color(nsColor: .windowBackgroundColor).opacity(0.72)), in: .rect(cornerRadius: Corner.panel, style: .continuous))
                    .shadow(color: .black.opacity(0.3), radius: 30, y: 14)
                    .padding(.trailing, Self.trailing)
                    .padding(.top, 6)
                    .transition(reduceMotion ? .opacity : .scale(scale: 0.94, anchor: .topTrailing).combined(with: .opacity))
                    .accessibilityElement(children: .contain)
                    .accessibilityLabel("Search results")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
        }
        .animation(.soft, value: search.isOpen)
        .allowsHitTesting(search.isOpen)
    }

    private static let width: CGFloat = 520
    /// Its edge is the field's: past it there's only the profile.
    private static let trailing: CGFloat = 44
}

extension EnvironmentValues {
    @Entry var windowSearch: WindowSearch?
}

/// Done with the search field: the keys go back to the player, if its page is still the one in front.
private struct KeysAfterSearch: ViewModifier {
    let take: () -> Void
    @Environment(\.windowSearch) private var given
    @Environment(\.windowHistory) private var history
    @Environment(\.pageRoute) private var route

    func body(content: Content) -> some View {
        content.onChange(of: (given ?? WindowSearch.current)?.isEditing) { _, editing in
            guard editing == false else { return }
            Task { @MainActor in
                // (Something chosen there may be opening its own page.)
                try? await Task.sleep(for: .milliseconds(60))
                // (Full screen is over the pages, with no route of its own.)
                guard !WindowControl.isTyping, route == nil || route == (history ?? WindowHistory.current)?.front else { return }
                take()
            }
        }
    }
}

extension View {
    func keysAfterSearch(_ take: @escaping () -> Void) -> some View { modifier(KeysAfterSearch(take: take)) }
}

/// The page's own search, in the window's field while it's showing.
private struct PageSearch: ViewModifier {
    let name: String
    @Binding var text: String
    @State private var id = UUID()
    @Environment(\.windowSearch) private var given
    private var search: WindowSearch? { given ?? WindowSearch.current }

    func body(content: Content) -> some View {
        content
            .onPageShowing { showing in
                if showing { search?.entered(.init(id: id, name: name) { text = $0 }, searching: text) } else { search?.left(id) }
            }
            // (Renamed while it's showing.)
            .onChange(of: name) { if search?.page?.id == id { search?.entered(.init(id: id, name: name) { text = $0 }, searching: text) } }
    }
}

extension View {
    func pageSearch(_ name: String, text: Binding<String>) -> some View { modifier(PageSearch(name: name, text: text)) }
}
#endif
