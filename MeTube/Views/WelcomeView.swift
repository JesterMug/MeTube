import SwiftData
import SwiftUI

/// Shown once, on first launch: what MeTube is, in the style of Apple's own welcome screens
/// (icon, large title, a few features with symbols, one prominent Continue). After an update that
/// brings something new, the same screen says what's new instead (`kind: .whatsNew`).
struct WelcomeView: View {
    enum Kind: Identifiable { case welcome, whatsNew; var id: Self { self } }
    var kind: Kind = .welcome
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var appState
    @State private var appeared = false
    #if os(iOS)
    @State private var importing = false
    #endif

    private struct Feature: Identifiable {
        let symbol: String
        let color: Color
        let title: String
        let detail: String
        var id: String { title }
    }

    private var title: String { kind == .welcome ? "Welcome to KoTube" : "What's New in KoTube" }

    /// Since 0.2.0.
    private var whatsNew: [Feature] {
        var list = [
            Feature(symbol: "sparkles", color: Color(red: 0.95, green: 0.35, blue: 0.65), title: "Your Recap",
                    detail: "Your year and every month, told in cards: top channels, favourite videos, your viewing personality. Written with Apple Intelligence where it's available."),
            Feature(symbol: "person.2.crop.square.stack.fill", color: Color(red: 0.25, green: 0.55, blue: 1), title: "Profiles",
                    detail: "Everyone at home gets their own subscriptions, history, playlists and recommendations."),
            Feature(symbol: "square.grid.2x2.fill", color: .orange, title: "Browse and For You",
                    detail: "New uploads picked for you, and topics from what you watch, before you search."),
            Feature(symbol: "wand.and.sparkles", color: .purple, title: "A smarter library",
                    detail: "Find something you watched by describing it, and let Pick for Me choose from Watch Later."),
            Feature(symbol: "moon.zzz.fill", color: .indigo, title: "Audio Only and a sleep timer",
                    detail: "Listen without the picture, and let a video fade out when it's time to stop."),
        ]
        #if !os(tvOS)
        list.append(Feature(symbol: "arrow.triangle.2.circlepath", color: .green, title: "Stay in sync with YouTube",
                            detail: "Import from Google Takeout again to catch up, Music Library included, and back up your whole library."))
        list.append(Feature(symbol: "bell.badge.fill", color: .metubeRed, title: "New-video notifications",
                            detail: "Turn on the bell for a channel to hear when it posts."))
        #endif
        return list
    }

    private var features: [Feature] {
        if kind == .whatsNew { return whatsNew }
        var list = [
            Feature(symbol: "play.rectangle.fill", color: .metubeRed, title: "Just the videos",
                    detail: "No ads, no Shorts and no tracking. Sponsor segments are skipped for you."),
            Feature(symbol: "person.2.fill", color: Color(red: 0.25, green: 0.55, blue: 1), title: "Your subscriptions, privately",
                    detail: "Follow channels without a Google account. Your library syncs through iCloud."),
            Feature(symbol: "shareplay", color: .green, title: "Watch together",
                    detail: "Start SharePlay in FaceTime to watch in sync with friends."),
        ]
        #if !os(tvOS)
        list.append(Feature(symbol: "arrow.down.circle.fill", color: .orange, title: "Offline and on the go",
                            detail: "Download videos, keep watching in the mini player, and listen with the screen locked."))
        #endif
        return list
    }

    var body: some View {
        #if os(tvOS)
        tvBody
        #else
        standardBody
        #endif
    }

    #if os(tvOS)
    /// Apple TV: a full-screen, two-column layout read from across the room — icon and title on the
    /// left, the features and Continue on the right — on its own solid background.
    private var tvBody: some View {
        HStack(alignment: .center, spacing: 120) {
            VStack(spacing: 40) {
                AppMark().frame(width: 280, height: 280).shadow(color: .black.opacity(0.5), radius: 30, y: 14)
                Text(title).font(.system(size: 68, weight: .bold)).multilineTextAlignment(.center)
            }
            .frame(maxWidth: 640)
            VStack(alignment: .leading, spacing: 44) {
                ForEach(Array(features.enumerated()), id: \.element.id) { index, feature in
                    HStack(alignment: .top, spacing: 28) {
                        Image(systemName: feature.symbol)
                            .font(.system(size: 52, weight: .medium))
                            .foregroundStyle(feature.color)
                            .frame(width: 84)
                        VStack(alignment: .leading, spacing: 6) {
                            Text(feature.title).font(.system(size: 40, weight: .semibold))
                            Text(feature.detail).font(.system(size: 31)).foregroundStyle(.white.opacity(0.82))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .opacity(appeared ? 1 : 0)
                    .offset(y: appeared ? 0 : 16)
                    .animation(.smooth(duration: 0.5).delay(0.15 + Double(index) * 0.08), value: appeared)
                }
                Button { finish() } label: {
                    Text("Continue").font(.system(size: 36, weight: .semibold)).frame(minWidth: 360).padding(.vertical, 6)
                }
                .buttonStyle(.glassProminent)
                .tint(.metubeRed)
                .padding(.top, 12)
            }
        }
        .padding(.horizontal, 100)
        .padding(.vertical, 60)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Solid, edge to edge: nothing of the page underneath shows through.
        .background {
            LinearGradient(colors: [Color(red: 0.11, green: 0.12, blue: 0.27), Color(red: 0.04, green: 0.04, blue: 0.1)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
        .preferredColorScheme(.dark)
        .onAppear { appeared = true }
    }
    #endif

    #if !os(tvOS)
    private var standardBody: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 30) {
                    VStack(spacing: 18) {
                        AppMark()
                            .frame(width: iconSize, height: iconSize)
                            .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
                        Text(title)
                            .font(.system(size: titleSize, weight: .bold))
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, topPadding)

                    VStack(alignment: .leading, spacing: rowSpacing) {
                        ForEach(Array(features.enumerated()), id: \.element.id) { index, feature in
                            HStack(alignment: .top, spacing: 18) {
                                Image(systemName: feature.symbol)
                                    .font(.system(size: symbolSize, weight: .medium))
                                    .foregroundStyle(feature.color)
                                    .frame(width: symbolSize * 1.6)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(feature.title).font(.headline)
                                    Text(feature.detail).font(.subheadline).foregroundStyle(.muted)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .opacity(appeared ? 1 : 0)
                            .offset(y: appeared ? 0 : 14)
                            .animation(.smooth(duration: 0.5).delay(0.15 + Double(index) * 0.08), value: appeared)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .frame(maxWidth: 480, alignment: .leading)
                }
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)

            VStack(spacing: 14) {
                if kind == .welcome {
                    Button("Import Subscriptions from YouTube") { importFromYouTube() }
                        .buttonStyle(.borderless)
                        .font(.callout.weight(.semibold))
                }
                Button { finish() } label: {
                    Text("Continue")
                        .font(.headline)
                        .foregroundStyle(.white)
                        .frame(maxWidth: 420)
                        .frame(height: buttonHeight)
                }
                .buttonStyle(.glassProminent)
                .tint(.metubeRed)
                #if !os(tvOS)
                .keyboardShortcut(.defaultAction)
                #endif
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 28)
            .padding(.top, 12)
        }
        .onAppear { appeared = true }
        #if os(macOS)
        .frame(width: 560, height: 640)
        #endif
        #if os(iOS)
        .fileImporter(isPresented: $importing, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result else { return }
            appState.importFromTakeout(at: url, into: context)
            dismiss()
        }
        #endif
    }
    #endif

    /// Done with this screen: neither it nor (after a welcome) this version's What's New shows again.
    private func finish() {
        UserDefaults.standard.set(true, forKey: "welcome.seen")
        UserDefaults.standard.set(WhatsNew.current, forKey: WhatsNew.seenKey)
        dismiss()
    }

    #if !os(tvOS)
    private func importFromYouTube() {
        #if os(macOS)
        dismiss()
        appState.chooseTakeout(into: context)
        #else
        importing = true
        #endif
    }
    #endif

    #if os(tvOS)
    private let iconSize: CGFloat = 180, titleSize: CGFloat = 64, symbolSize: CGFloat = 44
    private let rowSpacing: CGFloat = 36, topPadding: CGFloat = 60, buttonHeight: CGFloat = 70
    #elseif os(macOS)
    private let iconSize: CGFloat = 88, titleSize: CGFloat = 30, symbolSize: CGFloat = 26
    private let rowSpacing: CGFloat = 22, topPadding: CGFloat = 40, buttonHeight: CGFloat = 32
    #else
    private let iconSize: CGFloat = 84, titleSize: CGFloat = 32, symbolSize: CGFloat = 26
    private let rowSpacing: CGFloat = 22, topPadding: CGFloat = 40, buttonHeight: CGFloat = 50
    #endif
}

/// The app icon drawn in SwiftUI (two glass screens and a red play on indigo), for in-app use.
struct AppMark: View {
    var body: some View {
        GeometryReader { geo in
            let s = geo.size.width / 1024
            ZStack {
                RoundedRectangle(cornerRadius: 230 * s, style: .continuous)
                    .fill(LinearGradient(colors: [Color(red: 0.17, green: 0.18, blue: 0.43), Color(red: 0.08, green: 0.086, blue: 0.2)],
                                         startPoint: .top, endPoint: .bottom))
                RoundedRectangle(cornerRadius: 96 * s, style: .continuous)
                    .fill(.white.opacity(0.4))
                    .frame(width: 500 * s, height: 360 * s)
                    .position(x: 550 * s, y: 420 * s)
                RoundedRectangle(cornerRadius: 110 * s, style: .continuous)
                    .fill(Color(white: 0.97))
                    .frame(width: 560 * s, height: 400 * s)
                    .position(x: 504 * s, y: 550 * s)
                    .shadow(color: .black.opacity(0.3), radius: 20 * s, y: 18 * s)
                Image(systemName: "play.fill")
                    .font(.system(size: 170 * s, weight: .black))
                    .foregroundStyle(Color.metubeRed)
                    .position(x: 516 * s, y: 550 * s)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Presents `WelcomeView` once, the first time the app runs.
    func firstLaunchWelcome() -> some View { modifier(FirstLaunchWelcome()) }
}

/// Which version's What's New has been seen, so it shows once after an update that brings something.
enum WhatsNew {
    static let seenKey = "whatsNew.seenVersion"
    /// The last version with something to tell; bumped when the screen's list changes.
    static let introducedIn = "0.3.0"
    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? introducedIn }

    /// Not seen yet: an earlier version's (or no) record of it.
    static func isDue(seen: String?) -> Bool {
        guard let seen else { return true }
        return seen.compare(introducedIn, options: .numeric) == .orderedAscending
    }
}

private struct FirstLaunchWelcome: ViewModifier {
    @AppStorage("welcome.seen") private var seen = false
    @State private var showing: WelcomeView.Kind?

    func body(content: Content) -> some View {
        content
            .onAppear {
                #if DEBUG
                if CommandLine.arguments.contains("--demo-welcome") { showing = .welcome; return }
                if CommandLine.arguments.contains("--demo-whats-new") { showing = .whatsNew; return }
                #endif
                if !seen {
                    showing = .welcome
                } else if WhatsNew.isDue(seen: UserDefaults.standard.string(forKey: WhatsNew.seenKey)) {
                    showing = .whatsNew
                }
            }
            #if os(tvOS)
            .fullScreenCover(item: $showing, onDismiss: markSeen) { WelcomeView(kind: $0) }
            #else
            .sheet(item: $showing, onDismiss: markSeen) { kind in
                WelcomeView(kind: kind)
                    .interactiveDismissDisabled()
                    #if os(iOS)
                    .presentationDetents([.large])
                    #endif
            }
            #endif
    }

    private func markSeen() {
        seen = true
        UserDefaults.standard.set(WhatsNew.current, forKey: WhatsNew.seenKey)
    }
}
