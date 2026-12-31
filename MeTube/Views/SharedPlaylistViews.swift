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
        // (It can take a while: iCloud is asked for the playlist and all its videos.)
        AppState.front?.announce("Joining the Playlist…", symbol: "person.2.fill")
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

/// A shared playlist's cover as one small picture, for the system's sharing sheet and the invitation:
/// they show a document unless they're given something of the playlist's own.
enum SharingPicture {
    /// Sharp where the sheet draws it, and a small file: it's kept with the share, and sent to whoever's invited.
    private static let side = 320

    /// The chosen cover, else the one made from its videos' pictures (see `PlaylistCover`), as a JPEG. Pictures
    /// still on their way after two seconds are left out, so the sheet never waits long for them.
    static func data(for list: SharedPlaylist) async -> Data? {
        if let cover = list.cover, let picture = decoded(cover) { return jpeg([picture]) }
        let videos = list.videos.count >= 4 ? Array(list.videos.prefix(4)) : Array(list.videos.prefix(1))
        let pictures = await pictures(of: videos)
        if !videos.isEmpty, pictures.count == videos.count { return jpeg(pictures) }
        if let first = pictures.first { return jpeg([first]) }
        return CoverArt.wave(for: list.name).data.flatMap(decoded).flatMap { jpeg([$0]) }
    }

    private static func pictures(of videos: [VideoSummary]) async -> [CGImage] {
        guard !videos.isEmpty else { return [] }
        let (arrivals, arrive) = AsyncStream.makeStream(of: (place: Int, image: CGImage?).self)
        for (place, video) in videos.enumerated() {
            Task {
                guard let url = URL(string: thumbnailURL(for: video.id)) else { return _ = arrive.yield((place, nil)) }
                // (Read at the size the playlist's page shows them, so they're usually here already.)
                let image = await ImageCache.shared.image(for: url, maxPixels: 480)
                arrive.yield((place, image.map(ImageCache.shared.trimmed)))
            }
        }
        let limit = Task { try? await Task.sleep(for: .seconds(2)); arrive.finish() }
        defer { limit.cancel() }
        var found: [Int: CGImage] = [:], answers = 0
        for await arrival in arrivals {
            found[arrival.place] = arrival.image
            answers += 1
            if answers == videos.count { break }
        }
        return found.sorted { $0.key < $1.key }.map(\.value)
    }

    nonisolated private static func decoded(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                               kCGImageSourceThumbnailMaxPixelSize: side * 2] as CFDictionary)
    }

    /// One picture filling the square, or four in its quarters, in reading order.
    nonisolated static func jpeg(_ pictures: [CGImage]) -> Data? {
        guard pictures.count == 1 || pictures.count == 4,
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        let part = CGFloat(pictures.count == 1 ? side : side / 2)
        for (place, picture) in pictures.enumerated() where picture.width > 0 && picture.height > 0 {
            // (Drawn from the bottom up: the first row is the upper one.)
            let square = CGRect(x: CGFloat(place % 2) * part, y: pictures.count == 1 || place > 1 ? 0 : part, width: part, height: part)
            let width = CGFloat(picture.width), height = CGFloat(picture.height), scale = max(part / width, part / height)
            context.saveGState()
            context.clip(to: square)
            context.draw(picture, in: CGRect(x: square.midX - width * scale / 2, y: square.midY - height * scale / 2, width: width * scale, height: height * scale))
            context.restoreGState()
        }
        guard let made = context.makeImage() else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, made, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}

/// The system's own sheet for a shared item: invite people, choose who can make changes, see who's
/// on it, stop sharing or leave. The same one Notes and Reminders show. It's presented the way
/// UIKit and AppKit expect (from the window, not wrapped in a SwiftUI sheet, which leaves an empty
/// sheet behind when the system closes its own).
@MainActor
enum CloudSharing {
    /// The name and picture the playlist has now, on its share: the sheet saves them with whatever is changed
    /// in it, and an invitation shows them. (Only its owner can change a share.)
    private static func dress(_ share: CKShare, title: String, picture: Data?) {
        guard share.currentUserParticipant?.role == .owner else { return }
        share[CKShare.SystemFieldKey.title] = title
        if let picture { share[CKShare.SystemFieldKey.thumbnailImageData] = picture }
    }

    #if os(iOS)
    private final class Delegate: NSObject, UICloudSharingControllerDelegate {
        var title = ""
        var picture: Data?
        func itemTitle(for csc: UICloudSharingController) -> String? { title }
        func itemThumbnailData(for csc: UICloudSharingController) -> Data? { picture }
        func cloudSharingController(_ csc: UICloudSharingController, failedToSaveShareWithError error: Error) {
            Log.library.error("shared playlists: the sharing sheet couldn't save: \(error.logged, privacy: .public)")
        }
        func cloudSharingControllerDidSaveShare(_ csc: UICloudSharingController) { Task { await SharedPlaylists.shared.refresh(fresh: true) } }
        func cloudSharingControllerDidStopSharing(_ csc: UICloudSharingController) { Task { await SharedPlaylists.shared.refresh(fresh: true) } }
    }
    private static let delegate = Delegate()

    static func present(_ share: CKShare, title: String, picture: Data?) {
        let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first { $0.activationState == .foregroundActive }
        guard var top = scene?.keyWindow?.rootViewController else { return }
        while let presented = top.presentedViewController { top = presented }
        dress(share, title: title, picture: picture)
        let controller = UICloudSharingController(share: share, container: SharedPlaylists.shared.cloudContainer)
        delegate.title = title
        delegate.picture = picture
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

    static func present(_ share: CKShare, title: String, picture: Data?) {
        dress(share, title: title, picture: picture)
        let provider = NSItemProvider()
        provider.registerCloudKitShare(share, container: SharedPlaylists.shared.cloudContainer)
        guard let service = NSSharingService(named: .cloudSharing), service.canPerform(withItems: [provider]) else {
            AppState.front?.announce("Sharing Isn't Available", symbol: "exclamationmark.triangle.fill")
            return
        }
        service.delegate = delegate
        self.service = service
        service.perform(withItems: [provider])
    }
    #else
    static func present(_ share: CKShare, title: String, picture: Data?) {}
    #endif
}

// MARK: - A shared playlist's page

struct SharedPlaylistView: View {
    #if os(tvOS)
    @Environment(\.watchProgress) private var progress
    #endif
    let id: String
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    #endif
    private let store = SharedPlaylists.shared
    @State private var query = ""
    @State private var sharingFailed = false
    @State private var isOpeningSharing = false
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
        .alert("Couldn't Open Sharing", isPresented: $sharingFailed.clearOfVideo()) {
            Button("OK", role: .cancel) {}
        } message: {
            Text(store.problem ?? "iCloud couldn't be reached. Try again in a moment.")
        }
        .alert("Rename Playlist", isPresented: $renaming.clearOfVideo()) {
            TextField("Name", text: $newName)
            Button("Rename") { store.rename(id, to: newName) }
            Button("Cancel", role: .cancel) {}
        }
        .environment(\.sharedPlaylistContext, list?.canEdit == true ? id : nil)
        #if !os(tvOS)
        .sheet(isPresented: $editingAbout.clearOfVideo()) { PlaylistAboutEditor(shared: id) }
        .coverChoosing(isPresented: $pickingCover.clearOfVideo(), videos: list?.videos ?? [], current: list?.cover) { setCover($0) }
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
    #if os(tvOS)
    private func page(_ list: SharedPlaylist) -> some View {
        TVSidePage {
            TVSideArt(side: 420) { PlaylistCover(videos: Array(list.videos.prefix(4)), image: list.cover, corner: 51, seed: list.name).frame(width: $0, height: $0) }
                .shadow(color: .black.opacity(0.45), radius: 50, y: 28)
                .padding(.bottom, 20)
            TVSideTitle(title: list.name, detail: summary(list), about: list.about)
            sharingLine(list)
            if let problem = store.problem { Label(problem, systemImage: "exclamationmark.icloud").font(.caption).foregroundStyle(.muted) }
            if !list.items.isEmpty { TVButtonRow { playButtons(list) }.padding(.top, 14) }
        } list: {
            if list.items.isEmpty {
                EmptyPage("No Videos Yet", symbol: "list.and.film", list.canEdit ? "Add videos from their menu with Add to Playlist. Everyone on the playlist sees them." : "Nothing has been added yet.")
                    .frame(maxWidth: .infinity, minHeight: 700)
            }
            ForEach(list.items) { item in TVVideoRow(video: item.summary, progress: progress[item.videoId]) }
        }
    }
    #else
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
        .refreshable { await store.refresh() }
        .reloadsOnRequest { await store.refresh() }
    }

    private func header(_ list: SharedPlaylist) -> some View {
        heading(list).padding(.bottom, 6)
    }

    private var isCompact: Bool {
        #if os(iOS)
        sizeClass == .compact
        #else
        false
        #endif
    }

    private func heading(_ list: SharedPlaylist) -> some View {
        ListHeading(title: list.name, summary: "Shared playlist · \(summary(list))", about: list.about, isCentred: isCompact) {
            CoverButton(videos: Array(list.videos.prefix(4)), image: list.cover, size: isCompact ? PlaylistView.phoneCover : 240, name: list.name, change: list.canEdit ? { pickingCover = true } : nil)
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
    @ViewBuilder private func playButtons(_ list: SharedPlaylist) -> some View {
        NavigationLink(value: Route.playAll(playlistId: id, shuffled: false)) {
            Label("Play All", systemImage: "play.fill").lineLimit(1).fixedSize()
        }
        .actionButtonStyle(prominent: .metubeRed)
        .startsHere()
        NavigationLink(value: Route.playAll(playlistId: id, shuffled: true)) {
            Label("Shuffle", systemImage: "shuffle").lineLimit(1).fixedSize()
        }
        .actionButtonStyle()
    }
    #endif

    #if !os(tvOS)
    @ViewBuilder private func videos(_ shown: [SharedPlaylist.Item]) -> some View {
        #if os(iOS)
        if sizeClass == .compact {
            LazyVStack(alignment: .leading, spacing: 14) {
                ForEach(shown) { item in WatchedRow(video: item.summary, pictureWidth: 168) }
            }
        } else {
            VideoGrid(videos: shown.map(\.summary))
        }
        #else
        VideoGrid(videos: shown.map(\.summary))
        #endif
    }
    #endif

    private func summary(_ list: SharedPlaylist) -> String {
        let lengths = list.items.compactMap(\.lengthSeconds)
        let count = videoCount(list.items.count)
        guard lengths.totalLength > 0 else { return count }
        return count + " · " + playlistLength(lengths.totalLength, more: lengths.count < list.items.count)
    }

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
            .menuIndicator(.hidden)
            .confirmationDialog("Remove the cover image?", isPresented: $confirmingRemoveCover.clearOfVideo(), titleVisibility: .visible) {
                Button("Remove Cover Image", role: .destructive) { setCover(nil) }
            } message: {
                Text("The cover goes back to the playlist's videos, for everyone on it.")
            }
            .confirmationDialog(list.isOwner ? "Delete “\(list.name)” for everyone?" : "Leave “\(list.name)”?",
                                isPresented: $confirmingDelete.clearOfVideo(), titleVisibility: .visible) {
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
        guard let list, !isOpeningSharing else { return }
        isOpeningSharing = true
        appState.announce("Opening Sharing…", symbol: "person.2.fill")
        Task {
            defer { isOpeningSharing = false }
            do {
                async let picture = SharingPicture.data(for: list)
                #if DEBUG
                // (The sample playlist isn't in iCloud: a share made on the spot, to see the sheet.)
                let share = list.zoneName == "demo" ? CKShare(recordZoneID: CKRecordZone.ID(zoneName: "demo")) : try await store.share(for: id)
                #else
                let share = try await store.share(for: id)
                #endif
                CloudSharing.present(share, title: list.name, picture: await picture)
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
                TVCoverRows(items: store.shown) { list in
                    TVCoverTile(name: list.name, videos: Array(list.videos.prefix(4)), cover: list.cover, route: .sharedPlaylist(list.id),
                                detail: videoCount(list.items.count) + " · " + list.sharingLine)
                    .onScreenItem(playlist: list.id)
                } last: {
                    EmptyView()
                }
                .padding(.top, 22)
                #else
                // As your own playlists are listed above.
                PlaylistWall(lists: store.shown, id: \.id, route: { .sharedPlaylist($0.id) }, tile: tile)
                #endif
            }
        }
    }

    #if !os(tvOS)
    /// The same tile as one of your own playlists, saying who it's shared with.
    private func tile(_ list: SharedPlaylist) -> PlaylistTile {
        PlaylistTile(name: list.name, videos: Array(list.videos.prefix(4)), cover: list.cover, detail: videoCount(list.items.count), sharing: list.sharingLine)
    }
    #endif
}
