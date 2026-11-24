import SwiftData
import SwiftUI

/// Feed filter: which group to show and whether to hide finished videos. Stored per device.
enum FeedFilter {
    static let groupKey = "feed.group"
    static let hideWatchedKey = "feed.hideWatched"
}

/// Feed filters as a row of glass chips: All, each group, Unwatched, and Edit Groups.
struct FeedFilterBar: View {
    @Binding var groupId: String
    @Binding var hideWatched: Bool
    /// The Mac header shows only group chips; its other controls sit beside them.
    var compact = false
    let onEditGroups: () -> Void
    @Query(sort: \ChannelGroup.name) private var groups: [ChannelGroup]

    var body: some View {
        ScrollView(.horizontal) {
            GlassEffectContainer {
                HStack(spacing: 10) {
                    chip("All", selected: groupId.isEmpty) { groupId = "" }
                    ForEach(groups) { group in
                        chip(group.name, selected: groupId == group.groupId) { groupId = group.groupId }
                    }
                    if !compact {
                        chip("Unwatched", symbol: "eye.slash", selected: hideWatched) { hideWatched.toggle() }
                        Button(action: onEditGroups) {
                            Label(groups.isEmpty ? "New Group" : "Edit Groups", systemImage: "folder.badge.plus")
                                .foregroundStyle(Color.primary)
                        }
                        .buttonStyle(.glass)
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

    private func chip(_ title: String, symbol: String? = nil, selected: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Group {
                if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
            }
            .foregroundStyle(selected ? Color.black : Color.primary)
        }
        .buttonStyle(selected ? AnyPrimitiveButtonStyle(.glassProminent) : AnyPrimitiveButtonStyle(.glass))
        .tint(selected ? .white : nil)
        .accessibilityAddTraits(selected ? .isSelected : [])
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
    @Query(sort: \ChannelGroup.name) private var groups: [ChannelGroup]

    var body: some View {
        NavigationStack {
            List {
                if groups.isEmpty {
                    ContentUnavailableView("No Groups Yet", systemImage: "folder",
                                           description: Text("Groups let you filter the subscription feed, like “Music” or “Tech”."))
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
                Button("New Group", systemImage: "plus") {
                    let group = ChannelGroup(name: "New Group")
                    context.insert(group)
                    try? context.save()
                }
            }
            .navigationTitle("Groups")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 480)
        #endif
    }
}

private struct GroupEditor: View {
    @Bindable var group: ChannelGroup
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Subscription.name) private var subscriptions: [Subscription]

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
    @Query(sort: \ChannelGroup.name) private var groups: [ChannelGroup]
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
