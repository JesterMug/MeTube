import SwiftData
import SwiftUI

/// Feed filter: which group to show and whether to hide finished videos. Stored per device.
enum FeedFilter {
    static let groupKey = "feed.group"
    static let hideWatchedKey = "feed.hideWatched"
}

/// Home's group and Unwatched filters, kept between launches (see `WatchedSetting`).
@MainActor
final class FeedFilters {
    static let shared = FeedFilters()
    private let group = WatchedSetting(FeedFilter.groupKey, default: "")
    private let unwatched = WatchedSetting(FeedFilter.hideWatchedKey, default: false)

    var groupId: String {
        get { group.value }
        set { group.value = newValue }
    }
    var hideWatched: Bool {
        get { unwatched.value }
        set { unwatched.value = newValue }
    }
}

/// Feed filters as a row of glass chips: All, each group, Unwatched, and Edit Groups.
/// "All" only means something next to groups, so it's left out until there's at least one; the
/// compact Mac header (group chips only) then shows nothing at all.
struct FeedFilterBar: View {
    @Binding var groupId: String
    @Binding var hideWatched: Bool
    /// The Mac header shows only group chips; its other controls sit beside them.
    var compact = false
    let onEditGroups: () -> Void
    @Query(filter: ChannelGroup.inProfile, sort: \ChannelGroup.name) private var groups: [ChannelGroup]

    var body: some View {
        if !compact || !groups.isEmpty {
            ScrollView(.horizontal) {
                GlassEffectContainer(spacing: 2) {
                    HStack(spacing: ChipLabel.spacing) {
                        if !groups.isEmpty {
                            // A stale group ID (group deleted on another device) reads as All.
                            chip("All", selected: !groups.contains { $0.groupId == groupId }) { withAnimation(.smooth) { groupId = "" } }
                            ForEach(groups) { group in
                                chip(group.name, selected: groupId == group.groupId) { withAnimation(.smooth) { groupId = group.groupId } }
                            }
                        }
                        if !compact {
                            chip("Unwatched", symbol: "eye.slash", selected: hideWatched) { withAnimation(.smooth) { hideWatched.toggle() } }
                            Button(action: onEditGroups) {
                                ChipLabel(title: groups.isEmpty ? "New Group" : "Edit Groups", symbol: "folder.badge.plus", selected: false)
                            }
                            .chipButton()
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .scrollIndicators(.hidden)
            .shelfScrolling()
            #if os(tvOS)
            .focusSection()
            #endif
        }
    }

    private func chip(_ title: String, symbol: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ChipLabel(title: title, symbol: symbol, selected: selected)
        }
        .chipButton()
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// The concept's filter chip: a 34 pt capsule. Unselected is glass with a faint white wash and
/// 85% white text; selected is solid white with dark text. Used by the feed and search chips.
struct ChipLabel: View {
    let title: String
    var symbol: String? = nil
    var selected = false
    var chevron = false

    #if os(tvOS)
    /// Between chips: room for a focused chip to grow without touching its neighbours.
    static let spacing: CGFloat = 28
    #else
    /// (Larger with the text size chosen in Settings, to a point: chips sit in one row.)
    @ScaledMetric(relativeTo: .footnote) private var textScale: CGFloat = 1
    private var scale: CGFloat { min(textScale, 1.4) }
    private var height: CGFloat { 34 * scale }
    private var fontSize: CGFloat { 13.5 * scale }
    private let inset: CGFloat = 14
    static let spacing: CGFloat = 10
    #endif

    var body: some View {
        #if os(tvOS)
        // Apple TV: just the label; the button style draws the chip, its focus and its press (see
        // `chipButton()`).
        HStack(spacing: 12) {
            // A chosen chip without a symbol of its own (All, a group) shows a tick.
            if let symbol = symbol ?? (selected ? "checkmark" : nil) {
                Image(systemName: symbol)
                    .symbolVariant(selected ? .fill : .none)
                    .contentTransition(.symbolEffect(.replace))
            }
            Text(title).lineLimit(1)
            if chevron { Image(systemName: "chevron.down").font(.caption.weight(.bold)) }
        }
        #else
        HStack(spacing: 6) {
            if let symbol {
                Image(systemName: symbol)
                    .symbolVariant(selected ? .fill : .none)
                    .contentTransition(.symbolEffect(.replace))
                    .bounceWhenSelected(selected)
            }
            Text(title).lineLimit(1)
            if chevron { Image(systemName: "chevron.down").font(.system(size: fontSize * 0.7, weight: .bold)) }
        }
        .font(.system(size: fontSize, weight: .semibold))
        // Selected: full-strength text on a soft wash of the text colour, rather than a solid (glaring)
        // white capsule.
        .foregroundStyle(selected ? AnyShapeStyle(.primary) : AnyShapeStyle(.primary.opacity(0.85)))
        // (The same weight chosen or not: heavier words made the chip wider, and every chip after it jumped.
        // The firmer wash and full-strength text say it's chosen.)
        .padding(.horizontal, inset)
        .frame(height: height)
        // One interactive glass capsule whose tint changes when selected: it morphs (and squashes under
        // the finger) instead of swapping fills.
        .glassCapsule(tint: selected ? Color.primary.opacity(0.36) : nil)
        // (Drawn at 34, pressed anywhere in 44.)
        .contentShape(Rectangle().inset(by: -5))
        .animation(.morph, value: selected)
        #endif
    }
}

/// Buttons whose label is a `ChipLabel` draw nothing around it except their pressed state.
struct ChipButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.8 : 1)
    }
}

extension View {
    /// The button style for a `ChipLabel`: the glass chip draws itself on iPhone, iPad and Mac; on Apple
    /// TV a capsule that turns white with dark words when focused (the system's bordered one took the
    /// app's white tint for its words, and its focused plate is white too).
    @ViewBuilder func chipButton() -> some View {
        #if os(tvOS)
        buttonStyle(TVActionButtonStyle(compact: true))
        #else
        buttonStyle(ChipButtonStyle())
        #endif
    }
}

/// Type-erased wrapper so a ternary can pick between two glass styles.
struct AnyPrimitiveButtonStyle: PrimitiveButtonStyle {
    private let make: (Configuration) -> AnyView
    init<S: PrimitiveButtonStyle>(_ style: S) { make = { AnyView(style.makeBody(configuration: $0)) } }
    func makeBody(configuration: Configuration) -> some View { make(configuration) }
}

/// Create, rename, delete groups and pick their channels.
struct GroupsEditor: View {
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(filter: ChannelGroup.inProfile, sort: \ChannelGroup.name) private var groups: [ChannelGroup]
    @State private var creating = false
    /// The one being asked about, and what's asked, in words of its own: it can be deleted elsewhere
    /// while the question is up.
    @State private var doomed: ChannelGroup?
    @State private var question = ""
    /// Opened from the feed's New Group chip (no groups yet): the sheet *is* the new-group form, rather
    /// than a list that pushes one while it's still presenting (which sent UIKit into a layout loop).
    /// Fixed at presentation, so creating the first group doesn't swap the screen out from under it.
    @State private var onlyNewGroup: Bool

    init(startsNewGroup: Bool = false) {
        _onlyNewGroup = State(initialValue: startsNewGroup)
    }

    var body: some View {
        NavigationStack {
            #if os(tvOS)
            // Across the room: the whole screen, channels as large tiles to tick.
            if onlyNewGroup {
                TVGroupForm(onCancel: { dismiss() }) { name, channels in
                    insertGroup(name, channels)
                    dismiss()
                }
            } else {
                tvList
            }
            #else
            if onlyNewGroup {
                NewGroupForm(onCancel: { dismiss() }) { name, channels in
                    insertGroup(name, channels)
                    dismiss()
                }
            } else {
                list
            }
            #endif
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        #elseif os(tvOS)
        // A full-screen cover on Apple TV is see-through by default; this one has its own backdrop.
        .background {
            LinearGradient(colors: [Color(white: 0.13), Color(white: 0.05)], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
        #endif
    }

    #if os(tvOS)
    private var tvList: some View {
        List {
            Section {
                ForEach(groups) { group in
                    NavigationLink {
                        TVGroupForm(editing: group, onCancel: { creating = false }) { name, channels in
                            group.name = name
                            context.setChannels(channels, in: group, before: group.channelIds)
                            context.saveOrLog()
                        }
                    } label: {
                        LabeledContent(group.name) { Text(RecapFormat.count(group.channelIds.count, "channel")) }
                    }
                }
                Button("New Group", systemImage: "plus") { creating = true }
            }
        }
        .navigationTitle("Groups")
        .navigationDestination(isPresented: $creating) {
            TVGroupForm(onCancel: { creating = false }) { name, channels in
                insertGroup(name, channels)
                creating = false
            }
        }
    }
    #endif

    private var list: some View {
        List {
            if groups.isEmpty {
                LibraryEmptyState {
                    ContentUnavailableView("No Groups Yet", systemImage: "folder",
                                           description: Text("Filter Home by groups of channels, like “Music” or “Tech”."))
                }
            }
            ForEach(groups) { group in
                NavigationLink {
                    GroupEditor(group: group)
                } label: {
                    LabeledContent(group.name) { Text("\(group.channelIds.count)").monospacedDigit() }
                }
                // (No destructive role, nor `onDelete`: either takes the row away before it's been asked
                // about, and the question, and this sheet, go with it.)
                #if !os(tvOS)
                .swipeActions {
                    Button("Delete", systemImage: "trash") { ask(about: group) }.tint(.red)
                }
                #endif
                .contextMenu {
                    Button("Delete Group…", systemImage: "trash", role: .destructive) { ask(about: group) }
                }
                // (On the row: the question points at it.)
                .confirmationDialog(question, isPresented: Binding(get: { doomed == group }, set: { if !$0 { doomed = nil } }), titleVisibility: .visible) {
                    Button("Delete Group", role: .destructive) {
                        doomed = nil
                        guard !group.isDeleted, group.modelContext != nil else { return }
                        context.deleteGroup(group)
                        context.saveOrLog()
                    }
                } message: {
                    Text("Its channels stay subscribed. It's deleted on all your devices.")
                }
            }
            Button("New Group", systemImage: "plus") { creating = true }
        }
        .navigationTitle("Groups")
        .navigationDestination(isPresented: $creating) {
            NewGroupForm { name, channels in
                insertGroup(name, channels)
                creating = false
            }
        }
        .toolbar {
            ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
        }
    }

    private func ask(about group: ChannelGroup) {
        question = "Delete “\(group.name)”?"
        doomed = group
    }

    private func insertGroup(_ name: String, _ channelIds: [String]) {
        context.makeGroup(name: name, channelIds: channelIds)
        context.saveOrLog()
    }
}

/// Channel pictures in the group forms: list-row size, larger across the room on Apple TV.
private let groupAvatarSize: CGFloat = {
    #if os(tvOS)
    48
    #else
    24
    #endif
}()

/// A new group: its name and channels first, and only saved on Create.
private struct NewGroupForm: View {
    static var avatarSize: CGFloat { groupAvatarSize }
    /// Set when the form is the sheet's first screen (there's no back button to leave by).
    var onCancel: (() -> Void)? = nil
    let onCreate: (_ name: String, _ channelIds: [String]) -> Void
    @Query(filter: Subscription.inProfile, sort: \Subscription.name) private var subscriptions: [Subscription]
    @State private var name = ""
    @State private var chosen: Set<String> = []
    @FocusState private var nameFocused: Bool

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        Form {
            Section {
                TextField("Group Name", text: $name)
                    .focused($nameFocused)
                    .submitLabel(.done)
            }
            Section("Channels") {
                ForEach(subscriptions) { sub in
                    Toggle(isOn: Binding(get: { chosen.contains(sub.channelId) },
                                         set: { on in if on { chosen.insert(sub.channelId) } else { chosen.remove(sub.channelId) } })) {
                        Label { Text(sub.name) } icon: { AvatarView(url: sub.avatarURL, name: sub.name, size: Self.avatarSize) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("New Group")
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .toolbar {
            if let onCancel {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel", action: onCancel) }
            }
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") { onCreate(trimmed, subscriptions.map(\.channelId).filter(chosen.contains)) }
                    .disabled(trimmed.isEmpty)
            }
        }
        // The keyboard once the sheet or push has settled, not in the middle of its animation.
        .task {
            try? await Task.sleep(for: .milliseconds(450))
            nameFocused = true
        }
    }
}

private struct GroupEditor: View {
    static var avatarSize: CGFloat { groupAvatarSize }
    @Bindable var group: ChannelGroup
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(filter: Subscription.inProfile, sort: \Subscription.name) private var subscriptions: [Subscription]
    @State private var confirmDelete = false
    @State private var nameBefore: String?

    var body: some View {
        // Deleted on another device (or folded into its copy from there) while open here: a deleted
        // group can't be read.
        if group.isDeleted || group.modelContext == nil {
            ContentUnavailableView("Group Deleted", systemImage: "folder.badge.minus",
                                   description: Text("This group was deleted on another device."))
        } else {
            editor
        }
    }

    private var editor: some View {
        Form {
            Section {
                TextField("Name", text: $group.name)
            }
            Section("Channels") {
                ForEach(subscriptions) { sub in
                    Toggle(isOn: Binding(
                        get: { group.channelIds.contains(sub.channelId) },
                        set: { on in
                            context.setChannel(sub.channelId, in: group, to: on)
                            context.saveOrLog()
                        })) {
                        Label { Text(sub.name) } icon: { AvatarView(url: sub.avatarURL, name: sub.name, size: Self.avatarSize) }
                    }
                }
            }
            Section {
                Button("Delete Group…", role: .destructive) { confirmDelete = true }
                    .confirmationDialog("Delete “\(group.name)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
                        Button("Delete Group", role: .destructive) {
                            // Closed first: the page mustn't be drawn again from a group that's gone.
                            let doomed = group
                            dismiss()
                            Task {
                                try? await Task.sleep(for: .milliseconds(500))
                                guard !doomed.isDeleted, doomed.modelContext != nil else { return }
                                context.deleteGroup(doomed)
                                context.saveOrLog()
                            }
                        }
                    } message: {
                        Text("Its channels stay subscribed. It's deleted on all your devices.")
                    }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(group.name)
        .onAppear { if nameBefore == nil { nameBefore = group.name } }
        .onDisappear {
            guard !group.isDeleted, group.modelContext != nil else { return }
            // (Left without a name: it keeps the one it had.)
            if group.name.trimmingCharacters(in: .whitespaces).isEmpty, let nameBefore { group.name = nameBefore }
            context.saveOrLog()
        }
    }
}

/// On a channel page: put the channel into groups.
struct ChannelGroupsMenu: View {
    let channelId: String
    @Environment(\.modelContext) private var context
    @Query(filter: ChannelGroup.inProfile, sort: \ChannelGroup.name) private var groups: [ChannelGroup]
    @State private var editing = false

    var body: some View {
        Menu {
            ForEach(groups) { group in
                Toggle(group.name, isOn: Binding(
                    get: { group.channelIds.contains(channelId) },
                    set: { on in
                        context.setChannel(channelId, in: group, to: on)
                        context.saveOrLog()
                    }))
            }
            if !groups.isEmpty { Divider() }
            Button("New Group…", systemImage: "plus") {
                context.makeGroup(name: "New Group", channelIds: [channelId])
                context.saveOrLog()
                editing = true
            }
        } label: {
            Label("Groups", systemImage: "folder")
        }
        #if os(tvOS)
        .fullScreenCover(isPresented: $editing) { GroupsEditor() }
        #else
        .sheet(isPresented: $editing) { GroupsEditor() }
        #endif
    }
}


#if os(tvOS)
/// A group on Apple TV, new or existing: its name, Save and Cancel on the left; every channel on the
/// right as a large tile, ticked when it's in the group.
private struct TVGroupForm: View {
    var editing: ChannelGroup?
    let onCancel: () -> Void
    let onSave: (_ name: String, _ channelIds: [String]) -> Void
    @ScaledMetric(relativeTo: .caption) private var nameWidth: CGFloat = 210
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(filter: Subscription.inProfile, sort: \Subscription.name) private var subscriptions: [Subscription]
    @State private var name: String
    @State private var chosen: Set<String>

    @State private var confirmDelete = false

    init(editing: ChannelGroup? = nil, onCancel: @escaping () -> Void,
         onSave: @escaping (_ name: String, _ channelIds: [String]) -> Void) {
        self.editing = editing
        self.onCancel = onCancel
        self.onSave = onSave
        _name = State(initialValue: editing?.name ?? "")
        _chosen = State(initialValue: Set(editing?.channelIds ?? []))
    }

    private var trimmed: String { name.trimmingCharacters(in: .whitespaces) }

    var body: some View {
        // Deleted on another device while open here: a deleted group can't be read.
        if let editing, editing.isDeleted || editing.modelContext == nil {
            ContentUnavailableView("Group Deleted", systemImage: "folder.badge.minus",
                                   description: Text("This group was deleted on another device."))
        } else {
            form
        }
    }

    private var form: some View {
        HStack(alignment: .top, spacing: 80) {
            VStack(alignment: .leading, spacing: 32) {
                Text(editing == nil ? "New Group" : "Edit Group").font(.largeTitle.weight(.bold))
                TextField("Group Name", text: $name)
                Text(chosen.isEmpty ? "Choose its channels" : RecapFormat.count(chosen.count, "channel"))
                    .foregroundStyle(.secondary)
                    .contentTransition(.numericText())
                    .animation(.smooth, value: chosen.count)
                Button(editing == nil ? "Create" : "Save") {
                    onSave(trimmed, subscriptions.map(\.channelId).filter(chosen.contains))
                    if editing != nil { dismiss() }
                }
                .disabled(trimmed.isEmpty)
                .actionButtonStyle(prominent: .metubeRed)
                Button("Cancel", role: .cancel) { editing == nil ? onCancel() : dismiss() }
                    .actionButtonStyle()
                if let editing {
                    Button("Delete Group…", role: .destructive) { confirmDelete = true }
                        .actionButtonStyle()
                        .confirmationDialog("Delete “\(editing.name)”?", isPresented: $confirmDelete, titleVisibility: .visible) {
                            Button("Delete Group", role: .destructive) {
                                let doomed = editing
                                dismiss()
                                Task {
                                    try? await Task.sleep(for: .milliseconds(500))
                                    guard !doomed.isDeleted, doomed.modelContext != nil else { return }
                                    context.deleteGroup(doomed)
                                    context.saveOrLog()
                                }
                            }
                        } message: {
                            Text("Its channels stay subscribed. It's deleted on all your devices.")
                        }
                }
            }
            .frame(width: 520, alignment: .leading)
            .focusSection()

            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: nameWidth), spacing: 40)], spacing: 48) {
                    ForEach(subscriptions) { sub in
                        let on = chosen.contains(sub.channelId)
                        Button {
                            if on { chosen.remove(sub.channelId) } else { chosen.insert(sub.channelId) }
                        } label: {
                            VStack(spacing: 14) {
                                AvatarView(url: sub.avatarURL, name: sub.name, size: 130)
                                    .overlay(alignment: .bottomTrailing) {
                                        Image(systemName: on ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 40, weight: .semibold))
                                            .symbolRenderingMode(.palette)
                                            .foregroundStyle(on ? Color.white : Color.white.opacity(0.7),
                                                             on ? Color.metubeRed : Color.black.opacity(0.4))
                                            .contentTransition(.symbolEffect(.replace))
                                            .symbolEffect(.bounce, value: on)
                                    }
                                Text(sub.name).tvFont(26, weight: .medium, like: .caption).lineLimit(1)
                            }
                            .frame(width: nameWidth)
                        }
                        .buttonStyle(.tvAvatar)
                        .accessibilityAddTraits(on ? .isSelected : [])
                    }
                }
                .padding(.vertical, 40)
                .padding(.horizontal, 20)
            }
            .shelfScrolling()
            .focusSection()
        }
        .padding(.horizontal, 80)
        .padding(.top, 70)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .toolbar(.hidden, for: .navigationBar)
    }
}
#endif
