import SwiftUI

// Comments on the watch page, in three shapes:
// - `CommentLine`: Mac and iPad, the top comment on one line under the description.
// - `CommentsTab`: the list, beside the video or under it.
// - `TVCommentsShelf`: Apple TV, a shelf of focusable cards; selecting one opens it with its replies.
// All three read from a `CommentsFeed`, and replies expand in place from a `ReplyThread`.

// MARK: - Data

/// A video's comments, loaded page by page, plus one `ReplyThread` per comment that has replies
/// (kept here so expanded threads survive scrolling and reopening the sheet).
@MainActor @Observable
final class CommentsFeed {
    let videoId: String
    private(set) var comments: [Comment] = []
    /// The total, e.g. "1.2K", when YouTube gives one.
    private(set) var count: String?
    private(set) var next: String?
    private(set) var isLoading = false
    private(set) var loaded = false
    private(set) var failed = false
    /// A later page didn't arrive: what's here stays, with Try Again under it.
    private(set) var moreFailed = false
    /// The engine started afresh and no longer knows this list: only starting over gets the rest.
    private var listExpired = false
    /// The uploader turned comments off for this video: said so, with nothing to try again.
    private(set) var turnedOff = false
    private(set) var threads: [String: ReplyThread] = [:]
    /// Shown from what was saved with the download (YouTube's own couldn't be loaded): when it was saved.
    private(set) var savedAt: Date?

    init(videoId: String) {
        self.videoId = videoId
    }

    /// The one for this video while anything is showing it: its page and the player's panel (Apple TV)
    /// read the same comments, fetched once.
    static func shared(_ videoId: String) -> CommentsFeed {
        if let live = showing, live.videoId == videoId { return live }
        let made = CommentsFeed(videoId: videoId)
        showing = made
        return made
    }
    private static weak var showing: CommentsFeed?

    var canLoadMore: Bool { next != nil && !isLoading && !failed && !moreFailed }

    func loadFirst() async {
        guard !loaded, !isLoading else { return }
        await load()
        #if DEBUG
        // `--demo-comment-gifs`: a few pages, those with a GIF or picture first.
        if CommandLine.arguments.contains("--demo-comment-gifs") {
            for _ in 0..<4 where next != nil { await load() }
            comments = comments.filter { $0.image != nil } + comments.filter { $0.image == nil }
        }
        #endif
    }

    func loadMore() async {
        guard canLoadMore else { return }
        await load()
    }

    fileprivate func startOver() {
        comments = []
        threads = [:]
        next = nil
        loaded = false
        listExpired = false
    }

    private func load() async {
        isLoading = true
        defer { isLoading = false; loaded = true }
        let isFirst = comments.isEmpty
        #if !os(tvOS)
        // No connection: a downloaded video's saved comments at once, rather than a wait for a failure.
        if isFirst, !Connection.isUp, await showSaved() { return }
        #endif
        do {
            let page = try await YouTubeEngine.shared.comments(videoId, continuation: next)
            let known = Set(comments.map(\.id))
            let fresh = page.comments.filter { !known.contains($0.id) }
            for comment in fresh {
                if let token = comment.repliesToken { threads[comment.id] = ReplyThread(token: token, videoId: videoId, commentId: comment.id) }
            }
            comments += fresh
            if count == nil { count = page.count }
            if page.turnedOff == true { turnedOff = true }
            next = page.next
            failed = false
            moreFailed = false
            #if !os(tvOS)
            if isFirst { SavedComments.refresh(videoId, with: page) }
            #endif
        } catch {
            #if !os(tvOS)
            if isFirst, await showSaved() { return }
            #endif
            failed = comments.isEmpty
            moreFailed = !comments.isEmpty
            listExpired = error.localizedDescription.contains("expired")
        }
    }

    #if !os(tvOS)
    /// What was saved with the download, when there is any.
    private func showSaved() async -> Bool {
        guard DownloadManager.shared.isDownloaded(videoId), let saved = await SavedComments.load(videoId), !saved.comments.isEmpty,
              comments.isEmpty else { return false }
        for comment in saved.comments {
            if let replies = saved.replies[comment.id] {
                threads[comment.id] = ReplyThread(saved: replies.map(\.undated))
            }
            // (Replies that weren't saved can't be fetched: what would ask for them was only good while
            // the app was open then.)
        }
        comments = saved.comments.map(\.undated)
        count = saved.count
        next = nil
        failed = false
        savedAt = saved.savedAt
        return true
    }
    #endif
}

extension CommentsFeed {
    /// "Try Again" after a page failed.
    func loadMore(retry: Bool) async {
        if comments.isEmpty {
            loaded = false
            failed = false
            await loadFirst()
        } else {
            moreFailed = false
            if listExpired {
                startOver()
                await loadFirst()
            } else {
                await loadMore()
            }
        }
    }
}

#if !os(tvOS)
private extension Comment {
    /// Without YouTube's "3 days ago", which was so when it was saved, not now.
    var undated: Comment {
        Comment(id: id, author: author, authorId: authorId, avatar: avatar, text: text, published: nil, likes: likes, replies: replies,
                isPinned: isPinned, isOwner: isOwner, repliesToken: repliesToken, image: image)
    }
}
#endif

/// The replies under one comment: collapsed until asked for, then paged with "Show more replies".
@MainActor @Observable
final class ReplyThread {
    private let token: String
    private(set) var replies: [Comment] = []
    private(set) var next: String?
    private(set) var isLoading = false
    private(set) var loaded = false
    private(set) var failed = false
    var isExpanded = false
    /// Whose replies, to keep a downloaded video's saved ones up to date.
    private var owner: (video: String, comment: String)?

    init(token: String, videoId: String? = nil, commentId: String? = nil) {
        self.token = token
        if let videoId, let commentId { owner = (videoId, commentId) }
    }

    /// Replies saved with a download.
    init(saved: [Comment]) {
        token = ""
        replies = saved
        loaded = true
    }

    /// First page, once. Safe to call again.
    func loadFirst() async {
        guard !loaded, !isLoading else { return }
        await load(token)
    }

    func loadMore() async {
        guard let next, !isLoading else { return }
        await load(next)
    }

    /// After a failure: the first page if it never arrived, else the next one.
    func retry() async {
        if loaded { await loadMore() } else { await loadFirst() }
    }

    private func load(_ continuation: String) async {
        isLoading = true
        failed = false
        defer { isLoading = false }
        do {
            let page = try await YouTubeEngine.shared.replies(continuation: continuation)
            let known = Set(replies.map(\.id))
            replies += page.comments.filter { !known.contains($0.id) }
            #if !os(tvOS)
            if continuation == token, let owner { SavedComments.refresh(owner.video, replies: page.comments, to: owner.comment) }
            #endif
            next = page.next
            loaded = true
        } catch {
            failed = true
        }
    }
}

extension Comment {
    /// "1 reply", "12 replies", "1.2K replies".
    var repliesLabel: String? {
        guard let replies, !replies.isEmpty else { return nil }
        return replies == "1" ? "1 reply" : "\(replies) replies"
    }
}

/// Keeps one `CommentsFeed` per video id for a view, starting the first page when the id changes.
private struct FeedLoader: ViewModifier {
    let videoId: String
    @Binding var feed: CommentsFeed?

    func body(content: Content) -> some View {
        content.task(id: videoId) {
            if feed?.videoId != videoId { feed = CommentsFeed.shared(videoId) }
            // Data Saver: comments wait until they're opened.
            guard !DataSaver.holdsComments else { return }
            await feed?.loadFirst()
        }
    }
}

// MARK: - Shared pieces

/// Author line: name (in a capsule when it's the channel owner), age, pin.
private struct CommentHeader: View {
    let comment: Comment
    var font: Font = .subheadline

    var body: some View {
        HStack(spacing: 6) {
            Text(comment.author)
                .font(font.weight(.semibold))
                .lineLimit(1)
                .padding(.horizontal, comment.isOwner ? 8 : 0)
                .padding(.vertical, comment.isOwner ? 2 : 0)
                .background(comment.isOwner ? AnyShapeStyle(.quaternary) : AnyShapeStyle(.clear), in: .capsule)
                .accessibilityLabel(comment.isOwner ? "\(comment.author), creator" : comment.author)
            if let published = comment.published {
                Text(published).font(.caption).foregroundStyle(.muted).lineLimit(1)
            }
            if comment.isPinned {
                Image(systemName: "pin.fill")
                    .font(.caption)
                    .foregroundStyle(.muted)
                    .accessibilityLabel("Pinned")
            }
        }
    }
}

#if !os(tvOS)

/// Text that stops at `lineLimit` lines and offers "Read more" only when it actually overflows.
struct ExpandableText: View {
    let text: String
    var lineLimit = 5
    var font: Font = .body
    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var shownHeight: CGFloat = 0
    @Environment(\.seekInVideo) private var seek

    private var isTruncated: Bool { fullHeight > shownHeight + 1 }

    var body: some View {
        // Links, @channels, #hashtags and times all work (see `RichText`).
        let rich = RichText.attributed(text, timestamps: seek != nil)
        VStack(alignment: .leading, spacing: 4) {
            Text(rich)
                .font(font)
                .lineLimit(expanded ? nil : lineLimit)
                .selectableText()
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shownHeight = $0 }
                // The same text unlimited, measured but never shown, tells whether anything was cut.
                .background(alignment: .topLeading) {
                    Text(rich)
                        .font(font)
                        .fixedSize(horizontal: false, vertical: true)
                        .hidden()
                        .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                }
            if expanded || isTruncated {
                Button { withAnimation(.soft) { expanded.toggle() } } label: {
                    Text(expanded ? "Show less" : "Read more").contentShape(Rectangle().inset(by: -12))
                }
                .buttonStyle(.borderless)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.muted)
            }
        }
        .richTextLinks()
        .collapsesInPlace(isOpen: expanded)
    }
}

/// One comment: avatar, author line, text, likes.
private struct CommentRow: View {
    let comment: Comment
    var avatarSize: CGFloat = 34

    private var isReply: Bool { avatarSize < 30 }

    var body: some View {
        HStack(alignment: .top, spacing: isReply ? 10 : 12) {
            AvatarView(url: comment.avatar, name: comment.author, size: avatarSize)
            VStack(alignment: .leading, spacing: 5) {
                CommentHeader(comment: comment, font: isReply ? .footnote : .subheadline)
                if !comment.text.isEmpty { ExpandableText(text: comment.text, font: isReply ? .subheadline : .body) }
                if let image = comment.image { CommentImageView(image: image, maxWidth: isReply ? 220 : 260, maxHeight: isReply ? 180 : 220) }
                if let likes = comment.likes {
                    Label(likes, systemImage: "hand.thumbsup")
                        .font(.caption)
                        .foregroundStyle(.muted)
                        .accessibilityLabel("\(likes) likes")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .contain)
    }
}

/// A comment and, below it, its "▸ 12 replies" toggle and the replies themselves, indented.
private struct CommentThreadView: View {
    let comment: Comment
    let thread: ReplyThread?

    private static let avatarSize: CGFloat = 34
    private static let indent: CGFloat = avatarSize + 12

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            CommentRow(comment: comment, avatarSize: Self.avatarSize)
            if let thread {
                VStack(alignment: .leading, spacing: 12) {
                    toggle(thread)
                    if thread.isExpanded {
                        // Faded in where they'll be, as the room for them opens: never slid over the comment above.
                        replies(thread)
                            .transition(.opacity)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                // (And closing, they're cut off by the space as it shuts, not left over what follows.)
                .clipped()
                .padding(.leading, Self.indent)
            }
        }
    }

    private func toggle(_ thread: ReplyThread) -> some View {
        Button {
            withAnimation(.soft) { thread.isExpanded.toggle() }
            if thread.isExpanded { Task { await thread.loadFirst() } }
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.forward")
                    .font(.caption.weight(.bold))
                    .rotationEffect(.degrees(thread.isExpanded ? 90 : 0))
                Text(thread.isExpanded ? "Hide replies" : (comment.repliesLabel ?? "Replies"))
                    .font(.subheadline.weight(.semibold))
                    .contentTransition(.interpolate)
            }
            .foregroundStyle(.tint)
            .padding(.vertical, 6)
            .padding(.horizontal, 12)
            #if os(iOS)
            .frame(minHeight: 44)
            #endif
            .contentShape(.rect)
        }
        .buttonStyle(.borderless)
        .hoverLift()
        .padding(.leading, -12)
        .accessibilityHint(thread.isExpanded ? "Collapses the replies" : "Shows the replies")
    }

    @ViewBuilder
    private func replies(_ thread: ReplyThread) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(thread.replies) { reply in
                CommentRow(comment: reply, avatarSize: 24)
                    .transition(.opacity)
            }
            if thread.isLoading {
                ProgressView().controlSize(.small).frame(maxWidth: .infinity, alignment: .leading)
            } else if thread.failed {
                Button("Replies couldn't be loaded. Try Again") { Task { await thread.retry() } }
                    .buttonStyle(.borderless)
                    .font(.subheadline)
                    .foregroundStyle(.muted)
            } else if thread.next != nil {
                Button {
                    Task {
                        await thread.loadMore()
                    }
                } label: {
                    Label("Show more replies", systemImage: "arrow.turn.down.right")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.tint)
                        .contentShape(Rectangle().inset(by: -12))
                }
                .buttonStyle(.borderless)
            }
        }
        .animation(.soft, value: thread.replies.count)
    }
}

/// The comment threads with a footer for loading, errors and more. Used inline and in the iPhone sheet.
private struct CommentsList: View {
    let feed: CommentsFeed
    /// In the sheet the list pages itself as it scrolls; inline it asks first.
    var loadsMoreOnScroll = false

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 22) {
            ForEach(feed.comments) { comment in
                CommentThreadView(comment: comment, thread: feed.threads[comment.id])
            }
            footer
        }
    }

    @ViewBuilder
    private var footer: some View {
        if feed.isLoading || !feed.loaded {
            ProgressView().frame(maxWidth: .infinity).padding(.vertical, 8)
        } else if feed.turnedOff {
            Text("Comments are turned off for this video.").foregroundStyle(.muted)
        } else if feed.failed {
            ContentUnavailableView {
                Label("Comments Couldn't Be Loaded", systemImage: "bubble.left.and.exclamationmark.bubble.right")
            } actions: {
                Button("Try Again") { Task { await feed.loadMore(retry: true) } }
                    .buttonStyle(.bordered)
            }
        } else if feed.comments.isEmpty {
            Text("No comments yet.").foregroundStyle(.muted)
        } else if let savedAt = feed.savedAt {
            Label("Saved with the download on \(savedAt.formatted(.dateTime.day().month(.wide)))", systemImage: "arrow.down.circle")
                .font(.footnote)
                .foregroundStyle(.muted)
        } else if feed.moreFailed {
            VStack(spacing: 10) {
                Text("More comments couldn't be loaded.").font(.subheadline).foregroundStyle(.muted)
                Button("Try Again") { Task { await feed.loadMore(retry: true) } }
                    .buttonStyle(.bordered)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        } else if feed.next != nil {
            if loadsMoreOnScroll {
                ProgressView()
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .onAppear { Task { await feed.loadMore() } }
            } else {
                Button("Show More Comments") { Task { await feed.loadMore() } }
                    .buttonStyle(.bordered)
            }
        }
    }
}


// MARK: - Mac and iPad

/// The comments in the panel beside the video.
struct CommentsTab: View {
    let videoId: String
    /// The page's, kept while another list is showing.
    @Binding var feed: CommentsFeed?
    /// More come as it's scrolled. (In a page that scrolls as one, they're asked for.)
    var loadsMoreOnScroll = true

    /// Data Saver is holding the comments until they're asked for.
    private var waiting: Bool { DataSaver.holdsComments && feed?.loaded != true && feed?.isLoading != true }

    var body: some View {
        Group {
            if let feed, waiting {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Data Saver is on, so comments load when you ask for them.")
                        .font(.subheadline).foregroundStyle(.muted)
                    Button("Load Comments") { Task { await feed.loadFirst() } }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                }
            } else if let feed {
                CommentsList(feed: feed, loadsMoreOnScroll: loadsMoreOnScroll)
            } else {
                ProgressView().frame(maxWidth: .infinity)
            }
        }
        .modifier(FeedLoader(videoId: videoId, feed: $feed))
    }
}

/// iPhone: how many comments there are and the top one, in a card. Pressed, the rest open in a sheet, with the video still
/// playing over it.
struct CommentsCard: View {
    let videoId: String
    @Binding var feed: CommentsFeed?
    @State private var showsAll = false

    private var first: Comment? { feed?.comments.first }
    /// Data Saver is holding the comments until they're asked for.
    private var waiting: Bool { DataSaver.holdsComments && feed?.loaded != true && feed?.isLoading != true }
    private var isEmpty: Bool { feed?.loaded == true && feed?.isLoading == false && first == nil }

    var body: some View {
        // (Not disabled with nothing to open: that would grey out Try Again inside it too.)
        Button {
            if first != nil {
                showsAll = true
            } else if waiting {
                // Loaded now, and opened once there's something to show.
                Task {
                    await feed?.loadFirst()
                    if feed?.comments.first != nil { showsAll = true }
                }
            }
        } label: { card }
            .buttonStyle(.pressable)
            .accessibilityHint(waiting ? "Loads the comments" : first == nil ? "" : "Opens all the comments")
            .feels(.tap, trigger: showsAll)
            .sheet(isPresented: $showsAll) { if let feed { CommentsSheet(feed: feed) } }
            .modifier(FeedLoader(videoId: videoId, feed: $feed))
    }

    private var card: some View {
        VStack(alignment: .leading, spacing: 11) {
            HStack(alignment: .firstTextBaseline, spacing: 7) {
                Text("Comments").font(.subheadline.weight(.semibold))
                if let count = feed?.count { Text(count).font(.subheadline.monospacedDigit()).foregroundStyle(.muted).contentTransition(.numericText()) }
                Spacer(minLength: 0)
                if first != nil {
                    Image(systemName: "chevron.up.chevron.down").font(.caption.weight(.semibold)).foregroundStyle(.muted).accessibilityHidden(true)
                }
            }
            if let first {
                HStack(alignment: .top, spacing: 10) {
                    AvatarView(url: first.avatar, name: first.author, size: 26)
                    Text(first.text.isEmpty ? (first.image?.animated == true ? "GIF" : "Picture") : first.text)
                        .font(.subheadline)
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                        .frame(maxWidth: .infinity, minHeight: 26, alignment: .leading)
                }
                .transition(.opacity)
            } else if waiting {
                quiet("Data Saver is on. Tap to load the comments.")
            } else if feed?.turnedOff == true {
                quiet("Comments are turned off for this video.")
            } else if feed?.failed == true {
                let again = Button("Try Again") { Task { await feed?.loadMore(retry: true) } }.font(.subheadline.weight(.semibold)).buttonStyle(.borderless).fixedSize()
                ViewThatFits(in: .horizontal) {
                    HStack { quiet("Comments couldn't be loaded.").fixedSize(); Spacer(minLength: 8); again }
                    VStack(alignment: .leading, spacing: 10) { quiet("Comments couldn't be loaded."); again }
                }
            } else if isEmpty {
                quiet("No comments yet.")
            } else {
                // (As tall as it will be, so nothing under it moves.)
                HStack(alignment: .top, spacing: 10) {
                    Circle().fill(.quaternary).frame(width: 26, height: 26)
                    Text("The top comment on this video, on its way, and two lines of it").font(.subheadline).lineLimit(2, reservesSpace: true).redacted(reason: .placeholder)
                }
                .accessibilityHidden(true)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .quietCard(cornerRadius: Corner.card)
        .contentShape(.rect(cornerRadius: Corner.card, style: .continuous))
        .animation(.soft, value: first?.id)
    }

    private func quiet(_ words: String) -> some View { Text(words).font(.subheadline).foregroundStyle(.muted) }
}

/// All the comments with their replies, in a sheet that can be pulled up.
private struct CommentsSheet: View {
    let feed: CommentsFeed
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView {
                CommentsList(feed: feed, loadsMoreOnScroll: true)
                    .padding(.horizontal, Layout.pagePadding)
                    .padding(.vertical, 12)
            }
            .returnsOnCollapse()
            .navigationTitle("Comments")
            .navigationSubtitle(feed.count ?? "")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button(role: .close) { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationContentInteraction(.scrolls)
    }
}

/// The top comment on one line, with how many there are: opens the comments beside the video.
struct CommentLine: View {
    let videoId: String
    @Binding var feed: CommentsFeed?
    let onOpen: () -> Void

    private var first: Comment? { feed?.comments.first }
    /// Data Saver is holding the comments until they're asked for.
    private var waiting: Bool { DataSaver.holdsComments && feed?.loaded != true && feed?.isLoading != true }

    private var words: String {
        if let first { return first.text.isEmpty ? (first.image?.animated == true ? "GIF" : "Picture") : first.text.replacingOccurrences(of: "\n", with: " ") }
        if waiting { return "Data Saver is on. Open to load the comments." }
        if feed?.turnedOff == true { return "Comments are turned off for this video." }
        if feed?.failed == true { return "Comments couldn't be loaded." }
        return feed?.loaded == true && feed?.isLoading == false ? "No comments yet." : "Loading comments"
    }

    var body: some View {
        Button(action: onOpen) {
            HStack(spacing: 12) {
                if let first {
                    AvatarView(url: first.avatar, name: first.author, size: 30)
                } else {
                    Image(systemName: "bubble.left").foregroundStyle(.muted).frame(width: 30, height: 30)
                }
                Text(words).lineLimit(1).foregroundStyle(first == nil ? AnyShapeStyle(.muted) : AnyShapeStyle(.primary))
                Spacer(minLength: 8)
                if let count = feed?.count { Text("\(count) comments").foregroundStyle(.muted).lineLimit(1).fixedSize().contentTransition(.numericText()) }
            }
            .font(.callout)
            .padding(.horizontal, 14)
            .frame(height: 56)
            .quietCard()
            .contentShape(.rect(cornerRadius: Corner.card, style: .continuous))
        }
        .buttonStyle(.pressable)
        .accessibilityHint("Shows the comments")
        .animation(.soft, value: first?.id)
        .modifier(FeedLoader(videoId: videoId, feed: $feed))
    }
}

#endif

// MARK: - Apple TV

#if os(tvOS)

/// A shelf of focusable comment cards. Selecting one opens it in full with its replies.
struct TVCommentsShelf: View {
    let videoId: String
    /// In the player's info panel, whose tab already says Comments.
    var showsHeader = true
    /// Over the playing video: the cards are shorter, to keep the panel low on the screen.
    var inPlayer = false
    /// The height the player's Comments tab asks for: a card and the room it grows into when focused.
    static let playerPanelHeight: CGFloat = 370
    @State private var feed: CommentsFeed?
    @State private var selected: Comment?

    var body: some View {
        VStack(alignment: .leading, spacing: 24) {
            if showsHeader {
                HStack(alignment: .firstTextBaseline, spacing: 14) {
                    Text("Comments").subsectionTitle()
                    if let count = feed?.count { Text(count).font(.title3).foregroundStyle(.muted) }
                }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(.isHeader)
            }

            if let feed, !feed.comments.isEmpty {
                ScrollView(.horizontal) {
                    LazyHStack(alignment: .top, spacing: 40) {
                        ForEach(feed.comments) { comment in
                            Button { selected = comment } label: { TVCommentCard(comment: comment, height: inPlayer ? 290 : 300) }
                                .buttonStyle(.card)
                                .onAppear {
                                    if comment.id == feed.comments.last?.id { Task { await feed.loadMore() } }
                                }
                        }
                        if feed.isLoading {
                            ProgressView().frame(width: 200, height: 260)
                        } else if feed.moreFailed {
                            Button("Couldn't load more. Try Again") { Task { await feed.loadMore(retry: true) } }
                                .actionButtonStyle()
                                .frame(height: 260)
                        }
                    }
                    .padding(.vertical, inPlayer ? 34 : 30)
                }
                .shelfScrolling()
            } else if feed?.turnedOff == true {
                Text("Comments are turned off for this video.").foregroundStyle(.muted)
            } else if feed?.failed == true {
                Button("Comments couldn't be loaded. Try Again") { Task { await feed?.loadMore(retry: true) } }
                    .actionButtonStyle()
            } else if feed?.loaded == true && feed?.isLoading == false {
                Text("No comments yet.").foregroundStyle(.muted)
            } else {
                ProgressView().frame(maxWidth: .infinity, minHeight: 260)
            }
        }
        .modifier(FeedLoader(videoId: videoId, feed: $feed))
        .sheet(item: $selected) { comment in
            TVCommentDetail(comment: comment, thread: feed?.threads[comment.id])
        }
    }
}

private struct TVCommentCard: View {
    let comment: Comment
    var height: CGFloat = 300
    /// The card grows with its words (in the player there's only the panel's height for it).
    @ScaledMetric(relativeTo: .callout) private var textScale: CGFloat = 1
    private var isInPlayer: Bool { height < 300 }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 16) {
                AvatarView(url: comment.avatar, name: comment.author, size: 48)
                CommentHeader(comment: comment, font: .callout)
            }
            if !comment.text.isEmpty {
                Text(comment.text)
                    .font(.callout)
                    .lineLimit(comment.image == nil ? (isInPlayer ? 3 : 4) : 1)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            if let image = comment.image { CommentImageView(image: image, maxWidth: 300, maxHeight: comment.text.isEmpty ? 110 : 70, plays: false) }
            Spacer(minLength: 0)
            HStack(spacing: 28) {
                if let likes = comment.likes {
                    Label(likes, systemImage: "hand.thumbsup").accessibilityLabel("\(likes) likes")
                }
                if let replies = comment.repliesLabel {
                    Label(replies, systemImage: "bubble.left.and.bubble.right")
                }
            }
            .font(.caption)
            .foregroundStyle(.muted)
        }
        .padding(28)
        .frame(width: isInPlayer ? 560 : 560 * min(textScale, 1.8), height: isInPlayer ? height : height * textScale, alignment: .topLeading)
        // A dark frosted backing, so the text reads over a bright, moving video as well as on a page.
        .background(.black.opacity(0.45))
        .background(.ultraThinMaterial)
        .environment(\.colorScheme, .dark)
        .dynamicTypeSize(...(isInPlayer ? DynamicTypeSize.large : .accessibility5))
    }
}

/// The selected comment in full, then its replies. Every row takes focus so the list scrolls with the remote.
private struct TVCommentDetail: View {
    let comment: Comment
    let thread: ReplyThread?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 30) {
                TVFocusRow { TVCommentBody(comment: comment, avatarSize: 72, font: .body) }
                if let thread {
                    Text(comment.repliesLabel ?? "Replies")
                        .font(.headline)
                        .foregroundStyle(.muted)
                        .padding(.top, 10)
                    ForEach(thread.replies) { reply in
                        TVFocusRow { TVCommentBody(comment: reply, avatarSize: 48, font: .callout) }
                            .padding(.leading, 96)
                    }
                    if thread.isLoading {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if thread.failed {
                        Button("Try Again") { Task { await thread.retry() } }
                            .actionButtonStyle()
                            .padding(.leading, 96)
                    } else if thread.next != nil {
                        Button("Show More Replies") { Task { await thread.loadMore() } }
                            .actionButtonStyle()
                            .padding(.leading, 96)
                    }
                }
            }
            .padding(.horizontal, 120)
            .padding(.vertical, 80)
            .frame(maxWidth: 1400, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .task { await thread?.loadFirst() }
    }
}

private struct TVCommentBody: View {
    let comment: Comment
    let avatarSize: CGFloat
    let font: Font

    var body: some View {
        HStack(alignment: .top, spacing: 24) {
            AvatarView(url: comment.avatar, name: comment.author, size: avatarSize)
            VStack(alignment: .leading, spacing: 10) {
                CommentHeader(comment: comment, font: font)
                if !comment.text.isEmpty {
                    Text(comment.text).font(font)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                if let image = comment.image { CommentImageView(image: image, maxWidth: 520, maxHeight: 360) }
                if let likes = comment.likes {
                    Label(likes, systemImage: "hand.thumbsup")
                        .font(.caption)
                        .foregroundStyle(.muted)
                        .accessibilityLabel("\(likes) likes")
                }
            }
        }
    }
}

/// A read-only row that can hold focus, lifting onto a quiet fill when focused.
private struct TVFocusRow<Content: View>: View {
    @ViewBuilder let content: Content
    @FocusState private var focused: Bool

    var body: some View {
        content
            .padding(24)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(focused ? 0.9 : 0), in: .rect(cornerRadius: Corner.panel, style: .continuous))
            .scaleEffect(focused ? 1.02 : 1)
            .focusable()
            .focused($focused)
            .animation(.press, value: focused)
            .accessibilityElement(children: .combine)
    }
}

#endif
