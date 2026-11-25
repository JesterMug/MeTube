import SwiftData
import SwiftUI

/// Feed filter: which group to show and whether to hide finished videos. Stored per device.
enum FeedFilter {
    static let groupKey = "feed.group"
    static let hideWatchedKey = "feed.hideWatched"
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
                    HStack(spacing: 10) {
                        if !groups.isEmpty {
                            // A stale group ID (group deleted on another device) reads as All.
                            chip("All", selected: !groups.contains { $0.groupId == groupId }) { groupId = "" }
                            ForEach(groups) { group in
                                chip(group.name, selected: groupId == group.groupId) { groupId = group.groupId }
                            }
                        }
                        if !compact {
                            chip("Unwatched", symbol: "eye.slash", selected: hideWatched) { hideWatched.toggle() }
                            Button(action: onEditGroups) {
                                ChipLabel(title: groups.isEmpty ? "New Group" : "Edit Groups", symbol: "folder.badge.plus", selected: false)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
            .scrollIndicators(.hidden)
            .scrollClipDisabled()
            #if os(tvOS)
            .focusSection()
            #endif
        }
    }

    private func chip(_ title: String, symbol: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ChipLabel(title: title, symbol: symbol, selected: selected)
        }
        .buttonStyle(.plain)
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
    private let height: CGFloat = 72, fontSize: CGFloat = 30, inset: CGFloat = 32
    #else
    private let height: CGFloat = 34, fontSize: CGFloat = 13.5, inset: CGFloat = 14
    #endif

    var body: some View {
        HStack(spacing: 6) {
            if let symbol { Image(systemName: symbol) }
            Text(title).lineLimit(1)
            if chevron { Image(systemName: "chevron.down").font(.system(size: fontSize * 0.7, weight: .bold)) }
        }
        .font(.system(size: fontSize, weight: .semibold))
        // Selected: a solid capsule in the text colour (white in dark mode, near-black in light).
        .foregroundStyle(selected ? AnyShapeStyle(.background) : AnyShapeStyle(.primary.opacity(0.85)))
        .padding(.horizontal, inset)
        .frame(height: height)
        // One interactive glass capsule whose tint flips when selected: it morphs (and squashes under
        // the finger) instead of swapping fills.
        .glassCapsule(tint: selected ? Color.primary.opacity(0.92) : nil)
        .contentShape(Capsule())
        .animation(.morph, value: selected)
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
    /// Open straight on a new group (the feed's New Group chip, when there are none yet).
    var startsNewGroup = false
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(filter: ChannelGroup.inProfile, sort: \ChannelGroup.name) private var groups: [ChannelGroup]
    @State private var creating = false

    var body: some View {
        NavigationStack {
            List {
                if groups.isEmpty {
                    ContentUnavailableView("No Groups Yet", systemImage: "folder",
                                           description: Text("Filter Home by groups of channels, like “Music” or “Tech”."))
                }
                ForEach(groups) { group in
                    NavigationLink {
                        GroupEditor(group: group)
                    } label: {
                        LabeledContent(group.name) { Text("\(group.channelIds.count)").monospacedDigit() }
                    }
                }
                .onDelete { offsets in
                    offsets.map { groups[$0] }.forEach(context.delete)
                    try? context.save()
                }
                Button("New Group", systemImage: "plus") { creating = true }
            }
            .navigationTitle("Groups")
            .navigationDestination(isPresented: $creating) {
                NewGroupForm { name, channels in
                    context.insert(ChannelGroup(name: name, channelIds: channels))
                    try? context.save()
                    creating = false
                    if startsNewGroup { dismiss() }
                }
            }
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .onAppear { if startsNewGroup, groups.isEmpty { creating = true } }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        #endif
    }
}

/// A new group: its name and channels first, and only saved on Create.
private struct NewGroupForm: View {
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
                        Label { Text(sub.name) } icon: { AvatarView(url: sub.avatarURL, size: 24) }
                    }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("New Group")
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Create") { onCreate(trimmed, subscriptions.map(\.channelId).filter(chosen.contains)) }
                    .disabled(trimmed.isEmpty)
            }
        }
        .onAppear { nameFocused = true }
    }
}

private struct GroupEditor: View {
    @Bindable var group: ChannelGroup
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(filter: Subscription.inProfile, sort: \Subscription.name) private var subscriptions: [Subscription]

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $group.name)
            }
            Section("Channels") {
                ForEach(subscriptions) { sub in
                    Toggle(isOn: Binding(
                        get: { group.channelIds.contains(sub.channelId) },
                        set: { on in
                            if on { group.channelIds.append(sub.channelId) } else { group.channelIds.removeAll { $0 == sub.channelId } }
                            try? context.save()
                        })) {
                        Label { Text(sub.name) } icon: { AvatarView(url: sub.avatarURL, size: 24) }
                    }
                }
            }
            Section {
                Button("Delete Group", role: .destructive) {
                    context.delete(group)
                    try? context.save()
                    dismiss()
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(group.name)
        .onDisappear { try? context.save() }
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
                        if on { group.channelIds.append(channelId) } else { group.channelIds.removeAll { $0 == channelId } }
                        try? context.save()
                    }))
            }
            if !groups.isEmpty { Divider() }
            Button("New Group…", systemImage: "plus") {
                let group = ChannelGroup(name: "New Group", channelIds: [channelId])
                context.insert(group)
                try? context.save()
                editing = true
            }
        } label: {
            Label("Groups", systemImage: "folder")
        }
        .sheet(isPresented: $editing) { GroupsEditor() }
    }
}
