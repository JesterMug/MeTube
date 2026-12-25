#if !os(tvOS)
import SwiftData
import SwiftUI

/// Go To (⌘K) as a sheet: iPad's, and the Mac's while a video fills the screen, where there's no toolbar to
/// hold the search field. Arrow keys move the selection, Return opens it, Escape closes.
struct CommandPalette: View {
    let perform: (PaletteAction) -> Void
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(FeedModel.self) private var feed
    @State private var model = FinderModel()
    @FocusState private var fieldFocused: Bool

    var body: some View {
        @Bindable var model = model
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.muted)
                TextField("Search", text: $model.text)
                    .textFieldStyle(.plain)
                    .font(.title3)
                    .focused($fieldFocused)
                    .onSubmit { if let picked = model.picked { finish(picked.action) } }
            }
            .padding(16)
            Divider()
            FinderList(model: model, choose: finish)
        }
        #if os(macOS)
        .frame(minWidth: 560, idealWidth: 620, minHeight: 400, idealHeight: 480)
        #endif
        .onAppear {
            model.feed = { feed.videos }
            model.open(context)
            fieldFocused = true
            #if DEBUG
            if let demo = DemoLaunch.value("--demo-palette") { model.text = demo }
            #endif
        }
        .onDisappear { model.close() }
        .onKeyPress(.downArrow) { model.move(by: 1); return .handled }
        .onKeyPress(.upArrow) { model.move(by: -1); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
    }

    private func finish(_ action: PaletteAction) {
        dismiss()
        perform(action)
    }
}
#endif
