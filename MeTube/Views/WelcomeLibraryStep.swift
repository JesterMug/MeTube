import SwiftData
import SwiftUI
import UniformTypeIdentifiers

/// The welcome's second step, on a first launch: your library. When iCloud has one, it's shown coming
/// back as it arrives. When there's none (or iCloud can't sync), the ways to bring one in: YouTube,
/// FreeTube on a Mac, or a KoTube backup. Starting fresh is always there too.
struct WelcomeLibraryStep: View {
    var finish: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var appState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var found = WelcomeLibraryCard.LibraryCount()
    @State private var appeared = false
    #if !os(tvOS)
    @State private var picking = false
    @State private var pickingBackup = false
    #endif
    #if os(tvOS)
    @FocusState private var startFocused: Bool
    #endif
    private var cloud: CloudStatus { .shared }

    /// Everything iCloud had has come in, as far as can be told.
    private var done: Bool { cloud.filled && !cloud.busy }
    /// iCloud is bringing a library back, or still looking for one.
    /// (Once anything has arrived it's coming back, whatever else iCloud says: a problem then shows
    /// under the counts, not as the ways to start somewhere new.)
    private var returning: Bool { cloud.syncing && (!found.isEmpty || (!done && !cloud.needsAttention)) }

    var body: some View {
        Group {
            #if os(tvOS)
            tvBody
            #else
            standardBody
            #endif
        }
        .task {
            // Counted every second: a count is a quick question, and the numbers rise as iCloud delivers.
            while !Task.isCancelled {
                let counted = WelcomeLibraryCard.count(in: context)
                if counted != found {
                    if reduceMotion { found = counted } else { withAnimation(.smooth) { found = counted } }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .onAppear { appeared = true }
        #if os(iOS)
        .sensoryFeedback(.success, trigger: done && !found.isEmpty)
        #endif
    }

    // MARK: Parts

    private var headline: String {
        if returning { return found.isEmpty ? "Looking for Your Library" : done ? "Your Library Is Back" : "Bringing Back Your Library" }
        return "Bring In Your Library"
    }

    private var subheadline: String {
        if returning {
            if found.isEmpty { return "Checking iCloud for what you saved on your other devices." }
            return done ? "Everything from your other devices is here." : "It keeps coming in while you watch, so you can start now."
        }
        #if os(tvOS)
        return "Subscribe from any channel page, or bring your library over on your iPhone, iPad or Mac. It comes here through iCloud."
        #else
        return "Bring over what you follow and save elsewhere, or start fresh. You can import any time in Settings."
        #endif
    }

    private var badge: some View {
        ZStack {
            Circle().fill(LinearGradient(colors: [.blue, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing))
            Image(systemName: returning ? (done && !found.isEmpty ? "checkmark.icloud.fill" : "icloud.and.arrow.down.fill") : "books.vertical.fill")
                .font(.system(size: badgeSize * 0.42, weight: .semibold))
                .foregroundStyle(.white)
                .symbolEffect(.pulse, options: .repeating, isActive: returning && !done)
                .contentTransition(.symbolEffect(.replace))
        }
        .frame(width: badgeSize, height: badgeSize)
        .shadow(color: .indigo.opacity(0.35), radius: 16, y: 8)
        .accessibilityHidden(true)
    }

    /// Channels, playlists and History, counting up as they arrive.
    private var tiles: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 12) { tileRow(compact: false) }
            VStack(spacing: 8) { tileRow(compact: true) }
        }
    }

    @ViewBuilder private func tileRow(compact: Bool) -> some View {
        tile(found.channels, "Channels", "person.2.fill", .metubeRed, compact: compact)
        tile(found.playlists, "Playlists", "music.note.list", .orange, compact: compact)
        tile(found.history, "In History", "clock.arrow.circlepath", .cyan, compact: compact)
    }

    /// `compact`: one line, for large text where three side by side don't fit.
    @ViewBuilder private func tile(_ value: Int, _ label: String, _ symbol: String, _ color: Color, compact: Bool) -> some View {
        if compact {
            HStack(spacing: 12) {
                Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(color)
                Text(label).font(.body.weight(.medium))
                Spacer(minLength: 8)
                Text(value.formatted())
                    .font(.title3.weight(.bold).monospacedDigit())
                    .foregroundStyle(value == 0 ? .secondary : .primary)
                    .contentTransition(.numericText(value: Double(value)))
            }
            .padding(.vertical, 12)
            .padding(.horizontal, 16)
            .background(.fill.quaternary, in: .rect(cornerRadius: 16, style: .continuous))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(value.formatted()) \(label)")
        } else {
            wideTile(value, label, symbol, color)
        }
    }

    private func wideTile(_ value: Int, _ label: String, _ symbol: String, _ color: Color) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol).font(.body.weight(.semibold)).foregroundStyle(color)
            Text(value.formatted())
                .font(.title.weight(.bold).monospacedDigit())
                .foregroundStyle(value == 0 ? .secondary : .primary)
                .contentTransition(.numericText(value: Double(value)))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            Text(label).font(.footnote.weight(.medium)).foregroundStyle(.secondary).lineLimit(1)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 16)
        .padding(.horizontal, 8)
        .background(.fill.quaternary, in: .rect(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(value.formatted()) \(label)")
    }

    /// While iCloud is still bringing the library in.
    @ViewBuilder private var status: some View {
        if returning, cloud.needsAttention {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.icloud.fill").foregroundStyle(.orange)
                Text(cloud.summary).font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .padding(12)
            .background(Color.orange.opacity(0.1), in: .rect(cornerRadius: 14, style: .continuous))
            .accessibilityElement(children: .combine)
        } else if returning, !done {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text(found.isEmpty ? "Waiting for iCloud to answer. A new device can take a minute to start."
                                   : "Still coming in. The first time on a new device can take a few minutes.")
                    .font(.footnote).foregroundStyle(.secondary)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
            }
            .accessibilityElement(children: .combine)
        }
    }

    /// iCloud as one of the ways in: why it has nothing to bring back, or what's stopping it.
    private var cloudCard: some View {
        let attention = cloud.needsAttention
        let detail = attention ? cloud.summary
            : cloud.syncing ? "Nothing in iCloud yet. What you add here syncs to your other devices by itself."
            : "iCloud sync isn't on for this copy of KoTube."
        return HStack(alignment: .top, spacing: 14) {
            Image(systemName: attention ? "exclamationmark.icloud.fill" : "icloud.fill")
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 44, height: 44)
                .background((attention ? Color.orange : Color.blue).gradient, in: .rect(cornerRadius: 12, style: .continuous))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text("From iCloud").font(.headline)
                Text(detail).font(.subheadline).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if attention {
                    Button("Check Again") { Task { await cloud.checkAccount() } }
                        .font(.subheadline.weight(.semibold))
                        .buttonStyle(.borderless)
                        .tint(.metubeRed)
                        .padding(.top, 2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(14)
        .background(.fill.quaternary, in: .rect(cornerRadius: 18, style: .continuous))
        .accessibilityElement(children: .contain)
    }

    #if !os(tvOS)
    /// The ways in, when there's no library to bring back.
    @ViewBuilder private var options: some View {
        VStack(spacing: 10) {
            cloudCard
            option("Import from YouTube", detail: "Your subscriptions, playlists and history, from a Google Takeout export.",
                   symbol: "play.rectangle.fill", color: .metubeRed) { importTakeout() }
            #if os(macOS)
            option("Import from FreeTube", detail: "Subscriptions, playlists and history from FreeTube on this Mac.",
                   symbol: "tray.and.arrow.down.fill", color: .purple) {
                finish()
                appState.importFromFreeTube(into: context)
            }
            #endif
            option("Restore a KoTube Backup", detail: "A backup file made in Settings, on this device or another.",
                   symbol: "clock.arrow.circlepath", color: .blue) { pickingBackup = true }
        }
    }

    private func option(_ title: String, detail: String, symbol: String, color: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.white)
                    .frame(width: 44, height: 44)
                    .background(color.gradient, in: .rect(cornerRadius: 12, style: .continuous))
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.headline).foregroundStyle(.primary)
                    Text(detail).font(.subheadline).foregroundStyle(.secondary)
                        .multilineTextAlignment(.leading)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(14)
            .background(.fill.quaternary, in: .rect(cornerRadius: 18, style: .continuous))
            .contentShape(.rect(cornerRadius: 18))
        }
        .buttonStyle(.plain)
    }

    private func importTakeout() {
        #if os(macOS)
        finish()
        appState.chooseTakeout(into: context)
        #else
        picking = true
        #endif
    }

    private var standardBody: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 26) {
                    VStack(spacing: 14) {
                        badge
                        Text(headline)
                            .font(.system(size: titleSize, weight: .bold))
                            .multilineTextAlignment(.center)
                            .contentTransition(.opacity)
                        Text(subheadline)
                            .font(.body)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.top, 36)
                    if returning || !found.isEmpty { tiles }
                    status
                    if !returning { options }
                }
                .frame(maxWidth: 480)
                .padding(.horizontal, 28)
                .frame(maxWidth: .infinity)
                .opacity(appeared ? 1 : 0)
                .offset(y: appeared || reduceMotion ? 0 : 12)
                .animation(.smooth(duration: 0.45), value: appeared)
                .animation(.smooth, value: returning)
            }
            .scrollBounceBehavior(.basedOnSize)
            .contentMargins(.bottom, 24, for: .scrollContent)

            Button { finish() } label: {
                Text(returning || !found.isEmpty ? "Start Watching" : "Start Fresh")
                    .font(.headline)
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.7)
                    .frame(maxWidth: 420)
                    .frame(minHeight: buttonHeight)
                    .contentTransition(.opacity)
            }
            .buttonStyle(.glassProminent)
            .tint(.metubeRed)
            .keyboardShortcut(.defaultAction)
            .padding(.horizontal, 32)
            .padding(.bottom, 28)
            .padding(.top, 12)
        }
        // (Large text grows as far as the page can hold it with its counts and choices still in view.)
        .dynamicTypeSize(...DynamicTypeSize.accessibility2)
        #if os(macOS)
        .frame(width: 560, height: 640)
        #endif
        #if os(iOS)
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder]) { result in
            guard case .success(let url) = result else { return }
            appState.importFromTakeout(at: url, into: context)
            finish()
        }
        #endif
        .fileImporter(isPresented: $pickingBackup, allowedContentTypes: [.json]) { result in
            guard case .success(let url) = result else { return }
            appState.restoreBackup(from: url)
            finish()
        }
    }
    #endif

    #if os(tvOS)
    private var tvBody: some View {
        HStack(alignment: .center, spacing: 120) {
            VStack(spacing: 36) {
                badge
                Text(headline).font(.system(size: 64, weight: .bold)).multilineTextAlignment(.center)
            }
            .frame(maxWidth: 640)
            VStack(alignment: .leading, spacing: 36) {
                Text(subheadline).font(.title3).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if returning || !found.isEmpty { tiles }
                status
                if !returning { cloudCard }
                Button { finish() } label: {
                    Text("Start Watching").font(.system(size: 36, weight: .semibold)).frame(minWidth: 360).padding(.vertical, 6)
                }
                .actionButtonStyle(prominent: .metubeRed)
                .focused($startFocused)
            }
            .frame(maxWidth: 820, alignment: .leading)
            .defaultFocus($startFocused, true)
        }
        .padding(.horizontal, 100)
        .padding(.vertical, 60)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background {
            LinearGradient(colors: [Color(red: 0.11, green: 0.12, blue: 0.27), Color(red: 0.04, green: 0.04, blue: 0.1)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
        .preferredColorScheme(.dark)
    }
    #endif

    #if os(tvOS)
    private let badgeSize: CGFloat = 220
    #elseif os(macOS)
    private let badgeSize: CGFloat = 80, titleSize: CGFloat = 28, buttonHeight: CGFloat = 32
    #else
    private let badgeSize: CGFloat = 84, titleSize: CGFloat = 30, buttonHeight: CGFloat = 50
    #endif
}
