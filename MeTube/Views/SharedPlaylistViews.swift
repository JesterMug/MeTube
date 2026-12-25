import CloudKit
import SwiftData
import SwiftUI

// MARK: - Invitations

/// Someone opened an invitation to a shared playlist (the system hands it to the app's delegate):
/// join it and show it.
@MainActor
enum ShareInvitations {
    /// The invitation being joined: the system can hand the same one over twice at a cold launch.
    private static var joining: CKRecord.ID?

    static func accept(_ metadata: CKShare.Metadata) {
        guard joining != metadata.share.recordID else { return }
        joining = metadata.share.recordID
        Task {
            defer { joining = nil }
            guard let id = await SharedPlaylists.shared.accept(metadata) else {
                if let problem = SharedPlaylists.shared.problem { AppState.front?.alert = .init(title: "Shared Playlist", message: problem) }
                return
            }
            DeepLinkRouter.shared.open(.sharedPlaylist(id: id))
        }
    }
}

#if os(iOS)
/// Receives invitations on iPhone and iPad (the app's scenes are SwiftUI's; this only listens).
final class InvitationSceneDelegate: NSObject, UIWindowSceneDelegate {
    func scene(_ scene: UIScene, willConnectTo session: UISceneSession, options connectionOptions: UIScene.ConnectionOptions) {
        // Opened from the invitation while the app wasn't running.
        if let metadata = connectionOptions.cloudKitShareMetadata { ShareInvitations.accept(metadata) }
    }

    func windowScene(_ windowScene: UIWindowScene, userDidAcceptCloudKitShareWith cloudKitShareMetadata: CKShare.Metadata) {
        ShareInvitations.accept(cloudKitShareMetadata)
    }
}
#elseif os(macOS)
final class InvitationAppDelegate: NSObject, NSApplicationDelegate {
    func application(_ application: NSApplication, userDidAcceptCloudKitShareWith metadata: CKShare.Metadata) {
        ShareInvitations.accept(metadata)
    }

    /// iCloud saying a shared playlist changed: read again.
    func application(_ application: NSApplication, didReceiveRemoteNotification userInfo: [String: Any]) {
        if NowWatching.isAboutChanges(userInfo) {
            Task { @MainActor in await NowWatching.shared.refresh() }
            return
        }
        guard SharedPlaylists.isAboutChanges(userInfo) else { return }
        Task { @MainActor in await SharedPlaylists.shared.refresh(fresh: true) }
    }
}
#endif

// MARK: - The sharing sheet

/// The system's own sheet for a shared item: invite people, choose who can make changes, see who's
/// on it, stop sharing or leave. The same one Notes and Reminders show. It's presented the way
/// UIKit and AppKit expect (from the window, not wrapped in a SwiftUI sheet, which leaves an empty
/// sheet behind when the system closes its own).
@MainActor
enum CloudSharing {
    #if os(iOS)
    private final class Delegate: NSObject, UICloudSharingControllerDelegate {
        var title = ""
        func itemTitle(for csc: UICloudSharingController) -> String? { title }
        func cloudSharingController(_ csc: UICloudSharingController, failedToSaveShareWithError error: Error) {
            Log.library.error("shared playlists: the sharing sheet couldn't save: \(error.logged, privacy: .public)")
        }
        func cloudSharingControllerDidSaveShare(_ csc: UICloudSharingController) { Task { await SharedPlaylists.shared.refresh(fresh: true) } }
        func cloudSharingControllerDidStopSharing(_ csc: UICloudSharingController) { Task { await SharedPlaylists.shared.refresh(fresh: true) } }
    }
    private static let delegate = Delegate()

    static func present(_ share: CKShare, title: String) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        guard var top = scene?.keyWindow?.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        let controller = UICloudSharingController(share: share, container: SharedPlaylists.shared.cloudContainer)
        delegate.title = title
        controller.delegate = delegate
        controller.availablePermissions = [.allowPrivate, .allowPublic, .allowReadOnly, .allowReadWrite]
        // iPad: anchored to the middle of the window if the system shows it as a popover.
        controller.popoverPresentationController?.sourceView = top.view
        controller.popoverPresentationController?.sourceRect = CGRect(x: top.view.bounds.midX, y: top.view.bounds.midY, width: 1, height: 1)
        controller.popoverPresentationController?.permittedArrowDirections = []
        top.present(controller, animated: true)
    }
    #elseif os(macOS)
    private final class Delegate: NSObject, NSSharingServiceDelegate, NSCloudSharingServiceDelegate {
        func sharingService(_ sharingService: NSSharingService, sourceWindowForShareItems items: [Any],
                            sharingContentScope: UnsafeMutablePointer<NSSharingService.SharingContentScope>) -> NSWindow? {
            NSApp.keyWindow ?? NSApp.mainWindow
        }
        func sharingService(_ sharingService: NSSharingService, didSave share: CKShare) { Task { await SharedPlaylists.shared.refresh(fresh: true) } }
        func sharingService(_ sharingService: NSSharingService, didStopSharing share: CKShare) { Task { await SharedPlaylists.shared.refresh(fresh: true) } }
        func options(for cloudKitSharingService: NSSharingService, share provider: NSItemProvider) -> NSSharingService.CloudKitOptions {
            [.allowPrivate, .allowPublic, .allowReadOnly, .allowReadWrite]
        }
    }
    private static let delegate = Delegate()
    /// Kept while its sheet is up.
    private static var service: NSSharingService?

    static func present(_ share: CKShare, title: String) {
        let provider = NSItemProvider()
        provider.registerCloudKitShare(share, container: SharedPlaylists.shared.cloudContainer)
        guard let service = NSSharingService(named: .cloudSharing), service.canPerform(withItems: [provider]) else { return }
        service.delegate = delegate
        self.service = service
        service.perform(withItems: [provider])
    }
    #else
    static func present(_ share: CKShare, title: String) {}
    #endif
}

// MARK: - A shared playlist's page

struct SharedPlaylistView: View {
    let id: String
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    private let store = SharedPlaylists.shared
    @State private var query = ""
    @State private var sharingFailed = false
    @Environment(\.scenePhase) private var scenePhase
    @State private var renaming = false
    /// In front, not under another page.
    @State private var isShowing = false
    @State private var newName = ""
    @State private var confirmingDelete = false
    @State private var editingAbout = false
    @State private var pickingCover = false
    @State private var confirmingRemoveCover = false
    @Environment(AppState.self) private var appState
    @Query private var profiles: [Profile]

    private var list: SharedPlaylist? { store.list(id) }

    var body: some View {
        Group {
            if let list {
                page(list)
            } else {
                EmptyPage("Playlist Not Available", symbol: "person.2.slash", store.problem ?? "It may have been deleted, or it isn't shared with you any more.")
            }
        }
        .navigationTitle(tvUntitled(list?.name ?? "Shared Playlist"))
        .houseLights(.list(cover: list?.cover, first: list?.items.first?.videoId))
        .listSearch($query, in: list?.name ?? "Playlist")
        #if !os(tvOS)
        .toolbar { if let list { toolbar(list) } }
        #if os(macOS)
        .namesItself(list != nil)
        #endif
        #endif
        .alert("Couldn't Open Sharing", isPresented: $sharingFailed) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.problem ?? "iCloud couldn't be reached. Try again in a moment.")
        }
        .alert("Rename Playlist", isPresented: $renaming) {
            TextField("Name", text: $newName)
            Button("Rename") { store.rename(id, to: newName) }
            Button("Cancel", role: .cancel) {}
        }
        .environment(\.sharedPlaylistContext, list?.canEdit == true ? id : nil)
        #if !os(tvOS)
        .sheet(isPresented: $editingAbout) { PlaylistAboutEditor(shared: id) }
        .coverChoosing(isPresented: $pickingCover, videos: list?.videos ?? [], current: list?.cover) { setCover($0) }
        #endif
        // Up to date on arrival, and kept so while the page is open: other people's changes show
        // within a few seconds, without anyone refreshing.
        // Only while the page is in front (not under another, or a video) and less often when iCloud isn't answering.
        .task(id: scenePhase == .active && isShowing) {
            guard scenePhase == .active, isShowing else { return }
            var wait = 15.0
            while !Task.isCancelled {
                // (Each look asks only what changed: a small question, so it goes on beside a video, less often.
                // iCloud's own notices usually bring a change sooner.)
                await store.refresh()
                let playing = PlaybackSession.anythingPlaying
                wait = store.problem == nil ? (playing ? 30 : 15) : min(wait * 2, 120)
                try? await Task.sleep(for: .seconds(wait))
            }
        }
        // A video opened from this page plays the playlist from there. Just made by sharing one of
        // your playlists: straight to inviting people.
        .onPageShowing { showing in
            isShowing = showing
            guard showing else { return PlayQueue.shared.stopBrowsing(id) }
            browse()
            if store.inviteOnOpen == id {
                store.inviteOnOpen = nil
                showSharing()
            }
        }
        .onChange(of: list?.items.map(\.videoId)) { old, _ in
            // Arrived after the page did: this is the page appearing, as far as playing from it goes.
            if old == nil { browse() }
            if let list { PlayQueue.shared.browsedPlaylistChanged(playlistId: id, name: list.name, videos: list.videos) }
        }
    }

    private func browse() {
        if let list { PlayQueue.shared.browse(playlistId: id, name: list.name, videos: list.videos) }
    }

    /// The same page as one of your own playlists: its cover, name, description, Play, Shuffle and
    /// Download, then its videos. Above the videos, who it's shared with.
    private func page(_ list: SharedPlaylist) -> some View {
        let shown = list.items.filter { ListSearch.matches(query, title: $0.title, author: $0.author) }
        return ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                header(list)
                if let problem = store.problem {
                    Label(problem, systemImage: "exclamationmark.icloud").font(.footnote).foregroundStyle(.muted)
                }
                if list.items.isEmpty {
                    EmptyPage("No Videos Yet", symbol: "list.and.film", list.canEdit ? "Add videos from their menu with Add to Playlist. Everyone on the playlist sees them."
                                                                          : "Nothing has been added yet.")
                        .frame(maxWidth: .infinity, minHeight: 240)
                } else if shown.isEmpty {
                    ContentUnavailableView.search(text: query).frame(maxWidth: .infinity, minHeight: 240)
                } else {
                    videos(shown)
                }
            }
            .padding(.horizontal, Layout.sidePadding).padding(.vertical, Layout.pagePadding)
        }
        #if !os(tvOS)
        .refreshable { await store.refresh() }
        .reloadsOnRequest { await store.refresh() }
        #endif
    }

    private func header(_ list: SharedPlaylist) -> some View {
        #if os(tvOS)
        wideHeader(list)
        #else
        VStack(alignment: .leading, spacing: 22) {
            heading(list)
            if strip(list).count > 1 {
                LengthStrip(items: strip(list)) { DeepLinkRouter.shared.open(.video(id: $0.id, title: $0.title)) }
            }
        }
        .padding(.bottom, 6)
        #endif
    }

    #if !os(tvOS)
    private var isCompact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    private func strip(_ list: SharedPlaylist) -> [LengthStrip.Item] {
        list.items.compactMap { item in item.lengthSeconds.flatMap { $0 > 0 ? .init(id: item.videoId, title: item.title, seconds: $0) : nil } }
    }

    private func heading(_ list: SharedPlaylist) -> some View {
        ListHeading(title: list.name, summary: "Shared playlist · \(summary(list))", about: list.about, isCentred: isCompact) {
            CoverButton(videos: Array(list.videos.prefix(4)), image: list.cover, size: isCompact ? 200 : 196, change: list.canEdit ? { pickingCover = true } : nil)
        } line: {
            sharingLine(list).multilineTextAlignment(isCompact ? .center : .leading)
        } buttons: {
            if !list.items.isEmpty {
                ListButtons {
                    NavigationLink(value: Route.playAll(playlistId: id, shuffled: false)) {
                        Label("Play All", systemImage: "play.fill").lineLimit(1).frame(maxWidth: isCompact ? .infinity : nil)
                    }
                } more: {
                    NavigationLink(value: Route.playAll(playlistId: id, shuffled: true)) { Label("Shuffle", systemImage: "shuffle") }
                    PlaylistDownloadButton(playlistId: id, videos: list.videos)
                }
            }
        }
    }
    #endif

    /// Who it's with, and whether this person may change it.
    private func sharingLine(_ list: SharedPlaylist) -> some View {
        Label(list.sharingLine + (list.canEdit ? "" : " · You can watch, not change"), systemImage: "person.2.fill")
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.muted)
    }

    #if os(tvOS)
    private func wideHeader(_ list: SharedPlaylist) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(list.name).font(.title2.weight(.bold)).lineLimit(2)
                .accessibilityAddTraits(.isHeader)
            sharingLine(list)
            if let about = list.about {
                DescriptionText(text: about).frame(maxWidth: 720, alignment: .leading)
            }
            Text(summary(list)).foregroundStyle(.muted)
            if !list.items.isEmpty { HStack(spacing: 28) { playButtons(list) }.padding(.vertical, 12).reachableRow() }
        }
    }

    @ViewBuilder private func playButtons(_ list: SharedPlaylist) -> some View {
        NavigationLink(value: Route.playAll(playlistId: id, shuffled: false)) {
            Label("Play All", systemImage: "play.fill").lineLimit(1).fixedSize()
        }
        .actionButtonStyle(prominent: .metubeRed)
        NavigationLink(value: Route.playAll(playlistId: id, shuffled: true)) {
            Label("Shuffle", systemImage: "shuffle").lineLimit(1).fixedSize()
        }
        .actionButtonStyle()
    }
    #endif

    @ViewBuilder private func videos(_ shown: [SharedPlaylist.Item]) -> some View {
        #if os(iOS)
        if sizeClass == .compact {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(shown) { item in RelatedRow(video: item.summary, pictureWidth: 168) }
            }
        } else {
            VideoGrid(videos: shown.map(\.summary))
        }
        #else
        VideoGrid(videos: shown.map(\.summary))
        #endif
    }

    private func summary(_ list: SharedPlaylist) -> String {
        let total = list.items.compactMap(\.lengthSeconds).reduce(0, +)
        let count = videoCount(list.items.count)
        guard total > 0 else { return count }
        return count + " · " + Self.length(total)
    }

    static func length(_ seconds: Int) -> String { playlistLength(seconds, more: false) }

    #if !os(tvOS)
    @ToolbarContentBuilder private func toolbar(_ list: SharedPlaylist) -> some ToolbarContent {
        ToolbarItem(placement: .primaryAction) {
            Menu {
                // The owner invites and manages; someone it's shared with sees who's on it and can leave from there.
                Button(list.isOwner ? "Manage Sharing…" : "Sharing Details…", systemImage: "person.crop.circle.badge.checkmark") { showSharing() }
                if list.canEdit {
                    Button("Rename…", systemImage: "pencil") { newName = list.name; renaming = true }
                    Button(list.about == nil ? "Add Description…" : "Edit Description…", systemImage: "text.alignleft") { editingAbout = true }
                    Button(list.cover == nil ? "Choose Cover Image…" : "Change Cover Image…", systemImage: "photo") { pickingCover = true }
                    if list.cover != nil {
                        Button("Remove Cover Image…", systemImage: "trash", role: .destructive) { confirmingRemoveCover = true }
                    }
                }
                if profiles.count > 1 {
                    Toggle("Show in All Profiles", systemImage: "person.2", isOn: Binding(get: { store.isForEveryone(id) }, set: { everyone in
                        store.keep(id, to: everyone ? nil : Profiles.currentId)
                        appState.announce(everyone ? "Shown in All Profiles" : "Shown in This Profile Only")
                    }))
                }
                Divider()
                Button(list.isOwner ? "Delete for Everyone…" : "Leave Playlist…", systemImage: list.isOwner ? "trash" : "rectangle.portrait.and.arrow.right",
                       role: .destructive) { confirmingDelete = true }
            } label: {
                Label("More", systemImage: "ellipsis")
            }
            .confirmationDialog("Remove the cover image?", isPresented: $confirmingRemoveCover, titleVisibility: .visible) {
                Button("Remove Cover Image", role: .destructive) { setCover(nil) }
            } message: {
                Text("The cover goes back to the playlist's videos, for everyone on it.")
            }
            .confirmationDialog(list.isOwner ? "Delete “\(list.name)” for everyone?" : "Leave “\(list.name)”?",
                                isPresented: $confirmingDelete, titleVisibility: .visible) {
                Button(list.isOwner ? "Delete for Everyone" : "Leave Playlist", role: .destructive) {
                    store.deleteOrLeave(id)
                    #if os(macOS)
                    // The sidebar's selection is this playlist: on to Home (dismissing would close the window).
                    DeepLinkRouter.shared.open(.home)
                    #else
                    dismiss()
                    #endif
                }
            } message: {
                Text(list.isOwner ? "It's removed for you and for everyone it's shared with. This can't be undone."
                                  : "It stays for the others. You'd need a new invitation to come back.")
            }
        }
    }
    #endif

    /// A picture for everyone's cover, or (nil) back to the one made from its videos.
    private func setCover(_ data: Data?) {
        let before = list?.cover, id = id
        withAnimation(.soft) { store.setCover(id, to: data) }
        appState.announce(data == nil ? "Cover Image Removed" : before == nil ? "Cover Image Added" : "Cover Image Changed") {
            withAnimation(.soft) { SharedPlaylists.shared.setCover(id, to: before) }
        }
    }

    private func showSharing() {
        guard let list else { return }
        Task {
            do {
                CloudSharing.present(try await store.share(for: id), title: list.name)
            } catch {
                sharingFailed = true
            }
        }
    }
}

extension EnvironmentValues {
    /// Set inside a shared playlist's page (when this person may change it), so video menus can offer "Remove from Playlist".
    @Entry var sharedPlaylistContext: String? = nil
}

/// The shared playlists in "Add to Playlist", and "Remove from Playlist" inside one.
struct SharedPlaylistMenuItems: View {
    let video: VideoSummary
    @Environment(\.modelContext) private var context
    @Environment(\.sharedPlaylistContext) private var sharedContext
    @Environment(AppState.self) private var appState
    private let store = SharedPlaylists.shared

    var body: some View {
        let editable = store.isAvailable ? store.shown.filter(\.canEdit) : []
        if !editable.isEmpty {
            Menu("Add to Shared Playlist", systemImage: "person.2.badge.plus") {
                ForEach(editable) { list in
                    Button(list.name) {
                        let length = context.watchRecord(for: video.id)?.lengthSeconds
                        store.add(video, length: length, to: list.id)
                        appState.announce("Added to \(list.name)")
                    }
                    .disabled(list.items.contains { $0.videoId == video.id })
                }
            }
        }
        if let sharedContext {
            Button("Remove from Playlist", systemImage: "minus.circle", role: .destructive) { store.remove(video.id, from: sharedContext) }
        }
    }
}

/// The rows for shared playlists on the Library page.
struct SharedPlaylistRows: View {
    private let store = SharedPlaylists.shared

    var body: some View {
        if !store.shown.isEmpty {
            VStack(alignment: .leading, spacing: 14) {
                Text("Shared Playlists").sectionTitle()
                #if os(tvOS)
                ForEach(store.shown) { list in
                    NavigationLink(value: Route.sharedPlaylist(list.id)) { tvRow(list).onScreenItem(playlist: list.id) }
                        .buttonStyle(.tvRow)
                }
                #else
                // As your own playlists are listed above.
                LazyVGrid(columns: PlaylistTile.columns, alignment: .leading, spacing: 20) {
                    ForEach(store.shown) { list in
                        NavigationLink(value: Route.sharedPlaylist(list.id)) { tile(list).onScreenItem(playlist: list.id) }
                            .buttonStyle(.pressable)
                    }
                }
                #endif
            }
        }
    }

    #if !os(tvOS)
    /// The same tile as one of your own playlists, saying who it's shared with.
    private func tile(_ list: SharedPlaylist) -> some View {
        PlaylistTile(name: list.name, videos: Array(list.videos.prefix(4)), cover: list.cover, detail: videoCount(list.items.count), sharing: list.sharingLine)
    }
    #else
    private func tvRow(_ list: SharedPlaylist) -> some View {
        HStack(spacing: 14) {
            Group {
                if let newest = list.items.first {
                    VideoThumbnail(video: newest.summary, cornerRadius: Corner.picture, showsDuration: false, namesVideo: false)
                } else {
                    RoundedRectangle(cornerRadius: Corner.picture, style: .continuous).fill(.quaternary)
                        .aspectRatio(16 / 9, contentMode: .fit)
                        .overlay { Image(systemName: "person.2.fill").foregroundStyle(.muted) }
                }
            }
            .frame(width: 128)
            VStack(alignment: .leading, spacing: 3) {
                Text(list.name).font(.headline).lineLimit(2)
                Text(videoCount(list.items.count) + " · " + list.sharingLine).font(.subheadline).foregroundStyle(.muted).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
    }
    #endif
}
