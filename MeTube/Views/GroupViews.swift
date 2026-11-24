import SwiftData
import SwiftUI

/// Feed filter: which group to show and whether to hide finished videos. Stored per device.
enum FeedFilter {
    static let groupKey = "feed.group"
    static let hideWatchedKey = "feed.hideWatched"
}

/// Menu items for the feed's filter control (toolbar on Mac/iPhone).
struct FeedFilterMenuItems: View {
    @Binding var groupId: String
    @Binding var hideWatched: Bool
    let onEditGroups: () -> Void
    @Query(sort: \ChannelGroup.name) private var groups: [ChannelGroup]

    var body: some View {
        Picker("Show", selection: $groupId) {
            Label("All Channels", systemImage: "person.2").tag("")
            ForEach(groups) { Label($0.name, systemImage: "folder").tag($0.groupId) }
        }
        .pickerStyle(.inline)
        Divider()
        Toggle("Hide Watched Videos", systemImage: "eye.slash", isOn: $hideWatched)
        Divider()
        Button("Edit Groups…", systemImage: "folder.badge.gearshape", action: onEditGroups)
    }
}

/// Apple TV: the same filters as a row of buttons above the feed.
struct FeedFilterBar: View {
    @Binding var groupId: String
    @Binding var hideWatched: Bool
    let onEditGroups: () -> Void
    @Query(sort: \ChannelGroup.name) private var groups: [ChannelGroup]

    var body: some View {
        ScrollView(.horizontal) {
            HStack(spacing: 20) {
                chip("All Channels", selected: groupId.isEmpty) { groupId = "" }
                ForEach(groups) { group in chip(group.name, selected: groupId == group.groupId) { groupId = group.groupId } }
                chip(hideWatched ? "Showing Unwatched" : "Showing All", selected: hideWatched, symbol: "eye.slash") { hideWatched.toggle() }
                Button("Edit Groups", systemImage: "folder.badge.gearshape", action: onEditGroups)
            }
            .padding(.vertical, 20)
        }
        .scrollClipDisabled()
    }

    private func chip(_ title: String, selected: Bool, symbol: String? = nil, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            if let symbol { Label(title, systemImage: symbol) } else { Text(title) }
        }
        .buttonStyle(selected ? AnyPrimitiveButtonStyle(.glassProminent) : AnyPrimitiveButtonStyle(.glass))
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
