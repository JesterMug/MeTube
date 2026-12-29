import SwiftUI

/// What KoTube says at the foot of the window, wherever you are: something finished, the library's work,
/// a video to carry on from the Apple TV, no connection. One above another with one gap between them,
/// clear of the tab bar and the mini player. Each used to place itself, and two at once overlapped.
struct BottomNotices: View {
    #if !os(tvOS)
    let onContinue: (TVHandover.Playing) -> Void
    #endif
    #if os(macOS)
    @Environment(AppState.self) private var appState
    #endif
    #if os(iOS)
    @Environment(\.horizontalSizeClass) private var sizeClass
    @AppStorage(FloatingVideo.cornerKey) private var videoCorner = FloatingVideo.Corner.bottomTrailing
    @State private var isWide = false
    /// iPhone Duo keeps the tab bar at the side, so there's none at the foot.
    @State private var tabsAtSide = false
    #endif

    var body: some View {
        // (Each brings the gap above itself, so one that isn't showing leaves none.)
        VStack(spacing: 0) {
            #if os(tvOS)
            DoneNotice()
            #else
            LibraryWorkPill()
            TVHandoverPill(onContinue: onContinue)
            #endif
            OfflinePill()
        }
        .padding(.bottom, clearance)
        #if os(macOS)
        // Over the page, not the sidebar beside it.
        .padding(.leading, appState.sidebarRoom)
        .animation(.soft, value: appState.sidebarRoom)
        #endif
        #if os(iOS)
        .frame(maxWidth: .infinity)
        .onGeometryChange(for: Bool.self) { $0.size.width >= 1120 } action: { isWide = $0 }
        .onGeometryChange(for: Bool.self) { max($0.safeAreaInsets.leading, $0.safeAreaInsets.trailing) > 40 } action: { tabsAtSide = $0 }
        .animation(.soft, value: videoLift)
        #endif
    }

    #if os(tvOS)
    private var clearance: CGFloat { 60 }
    #else
    /// (At the foot because the top is where every page's title and buttons are.)
    private var clearance: CGFloat {
        let playing = NowPlaying.shared.showsMiniPlayer
        // Above History's Select All and Remove, which take the place of the tab bar and the mini player.
        if NowPlaying.shared.isTuckedAway { return 72 }
        #if os(iOS)
        // iPhone's tab bar is at the foot. An iPad's is at the top, unless its window is narrow.
        return (sizeClass == .compact && !tabsAtSide ? 62 : 14) + (playing ? 64 : 0) + videoLift
        #else
        return 14 + (playing ? 88 : 0)
        #endif
    }
    #if os(iOS)
    /// Above the floating video while it's in a bottom corner, where the window has no room for both
    /// side by side.
    private var videoLift: CGFloat {
        let playing = NowPlaying.shared
        guard playing.showsMiniPlayer, playing.model?.floatsVideo == true, !videoCorner.isTop, !isWide else { return 0 }
        return FloatingVideo.size(compact: sizeClass == .compact).height + 6
    }
    #endif
    #endif
}

/// How a notice arrives: up from the foot, or a plain fade with Reduce Motion.
private struct NoticeArrival: ViewModifier {
    #if os(tvOS)
    static let gap: CGFloat = 20
    #else
    static let gap: CGFloat = 8
    #endif
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        content
            .padding(.top, Self.gap)
            .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
    }
}

extension View {
    func arrivesAsNotice() -> some View { modifier(NoticeArrival()) }
}

#if !os(tvOS)
/// What the library is busy with, wherever you are in the app: an import under way (with how far
/// along it is), then the titles being fetched for what came in. Small, and never in the way of a tap.
struct LibraryWorkPill: View {
    /// Over the video's page on iPhone, which covers the app's own: only what's said of something done there.
    var isOverVideo = false
    @Environment(AppState.self) private var appState

    var body: some View {
        ZStack {
            if let notice = appState.notice {
                done(notice)
            } else if isOverVideo {
                EmptyView()
            } else if let work = appState.libraryWork {
                pill(work, fraction: appState.libraryProgress)
            } else if let titles = appState.titlesWork {
                pill("Fetching titles: \(titles.done.formatted()) of \(titles.total.formatted())",
                     fraction: Double(titles.done) / Double(max(titles.total, 1)))
            }
        }
        .animation(.soft, value: appState.libraryWork == nil && appState.titlesWork == nil)
        .animation(.soft, value: appState.notice)
        // (Once, however many places say it. Nothing to celebrate in something that couldn't be done.)
        .feels(.done, trigger: appState.notice) { _, now in now != nil && !isOverVideo && appState.noticeSymbol == "checkmark.circle.fill" }
        // (In the way of nothing, except while there's something to undo.)
        .allowsHitTesting(appState.notice != nil && appState.noticeUndo != nil)
    }

    /// Something finished: a tick and what it was.
    private func done(_ label: String) -> some View {
        HStack(spacing: 12) {
            Label(label, systemImage: appState.noticeSymbol).lineLimit(1)
            if appState.noticeUndo != nil {
                Button { withAnimation(.soft) { appState.undoNotice() } } label: {
                    Text("Undo").fontWeight(.bold).frame(minWidth: 44, minHeight: 44).contentShape(.rect)
                }
                .buttonStyle(.plain)
            }
        }
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, appState.noticeUndo == nil ? 4 : 0)
            .frame(minHeight: 36)
            .glassCapsule(interactive: false)
            .arrivesAsNotice()
    }

    private func pill(_ label: String, fraction: Double?) -> some View {
        HStack(spacing: 10) {
            if let fraction {
                ProgressView(value: min(max(fraction, 0), 1)).progressViewStyle(.circular).controlSize(.small)
            } else {
                ProgressView().controlSize(.small)
            }
            Text(label).font(.footnote.weight(.semibold)).monospacedDigit().lineLimit(1)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 4)
        .frame(minHeight: 36)
        .glassCapsule(interactive: false)
        .arrivesAsNotice()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(label)
        .accessibilityValue(fraction.map { "\(Int($0 * 100)) percent" } ?? "")
    }
}
#endif

/// "No Connection", at the foot of the main tabs while there's none (not over a video's page).
struct OfflinePill: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var shows: Bool {
        let playing = NowPlaying.shared
        return !Connection.shared.isConnected && playing.visiblePages == 0 && !playing.playerCoverShown
    }

    var body: some View {
        GlassEffectContainer {
            if shows {
                Label("No Connection", systemImage: "wifi.slash")
                    #if os(tvOS)
                    .font(.headline)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 8)
                    .frame(minHeight: 64)
                    #else
                    .font(.subheadline.weight(.semibold))
                    .padding(.horizontal, 16)
                    .padding(.vertical, 4)
                    .frame(minHeight: 40)
                    #endif
                    .glassEffect(.regular, in: .capsule)
                    .glassEffectTransition(.materialize)
                    .padding(.top, NoticeArrival.gap)
                    .accessibilityAddTraits(.isStaticText)
            }
        }
        .animation(reduceMotion ? nil : .soft, value: shows)
        .allowsHitTesting(false)
    }
}

#if os(tvOS)
/// Something just finished ("Profile Reset"), said at the bottom of the screen for a few seconds.
struct DoneNotice: View {
    @Environment(AppState.self) private var appState

    var body: some View {
        ZStack {
            if let notice = appState.notice {
                Label(notice, systemImage: appState.noticeSymbol)
                    .font(.headline)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 12)
                    .frame(minHeight: 72)
                    .glassEffect(.regular, in: .capsule)
                    .arrivesAsNotice()
            }
        }
        .animation(.soft, value: appState.notice)
        .allowsHitTesting(false)
    }
}
#endif
