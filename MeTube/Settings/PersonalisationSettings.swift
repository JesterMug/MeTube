import SwiftData
import SwiftUI

#if !os(tvOS)
/// Settings › Apple Intelligence: Personalisation, what's known, and getting to know you now.
struct PersonalisationSection: View {
    @AppStorage(TasteProfile.enabledKey) private var enabled = true
    @AppStorage(PrivateCloud.enabledKey) private var cloud = true
    @Environment(\.modelContext) private var context
    @AppStorage(AppleMusicLibrary.enabledKey) private var appleMusic = false
    #if os(macOS)
    @State private var showing = false
    #endif
    @State private var refused = false
    private let know = GetToKnow.shared

    var body: some View {
        Section {
            Toggle("Personalisation", isOn: $enabled)
                .tint(.metubeRed)
                .onChange(of: enabled) { _, on in
                    if !on { know.stop() }
                    TasteChanges.shared.changed()
                }
            if enabled {
                #if os(iOS)
                NavigationLink("What KoTube Knows") { TasteProfilePage() }
                #else
                Button { showing = true } label: {
                    LabeledContent("What KoTube Knows") { Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary) }
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .sheet(isPresented: $showing) { TasteProfilePage() }
                #endif
                if let progress = know.progress {
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text(know.isResting ? "Waiting…" : progress.total == 0 ? "Getting ready…" : "\(progress.done) of \(progress.total)")
                                .monospacedDigit()
                                .contentTransition(.numericText())
                            Spacer()
                            Button("Stop", role: .cancel) { know.stop() }
                                .buttonStyle(.borderless)
                        }
                        ProgressView(value: progress.fraction).tint(.metubeRed)
                    }
                    .animation(.smooth, value: progress)
                } else if AppleIntelligence.isReady {
                    Button("Get to Know Me Now") { know.start(in: context) }
                }
            }
            if enabled {
                Toggle("Use Apple Music Library", isOn: Binding(get: { appleMusic }, set: setAppleMusic))
                    .tint(.metubeRed)
                    .alert("Apple Music Access Is Off", isPresented: $refused) {
                        Button("OK", role: .cancel) {}
                    } message: {
                        Text("Allow KoTube to use Media & Apple Music in the Settings app.")
                    }
            }
            if PrivateCloud.isGranted {
                Toggle("Private Cloud Compute", isOn: $cloud)
                    .tint(.metubeRed)
                    .disabled(!enabled)
            }
        } header: {
            Text("Personalisation")
        } footer: {
            Text("Learned on your devices from what you watch, and end-to-end encrypted in iCloud.")
        }
    }

    private func setAppleMusic(_ on: Bool) {
        let profile = Profiles.currentId
        guard on else {
            appleMusic = false
            AppleMusicLibrary.forget(profile)
            Task { await know.rebuild(profile) }
            return
        }
        Task {
            guard await AppleMusicLibrary.requestAccess() else { refused = true; return }
            appleMusic = true
            await AppleMusicLibrary.refresh(profile)
            await know.rebuild(profile)
        }
    }
}

/// Everything the record holds, in its own parts, each thing removable.
struct TasteProfilePage: View {
    #if os(macOS)
    @Environment(\.dismiss) private var dismiss
    #endif
    @State private var record = TasteProfile()
    @State private var confirmErase = false
    private let know = GetToKnow.shared

    var body: some View {
        #if os(iOS)
        page.navigationBarTitleDisplayMode(.inline)
        #else
        NavigationStack {
            page.toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .frame(minWidth: 480, minHeight: 560)
        #endif
    }

    private var page: some View {
        Group {
            if record.isEmpty {
                ContentUnavailableView("Nothing Yet", systemImage: "person.crop.circle.badge.questionmark",
                                       description: Text("This fills in as you watch."))
            } else {
                Form {
                    if !record.themes.isEmpty {
                        Section("Interests") {
                            ForEach(record.themes) { theme in
                                LabeledContent(theme.name, value: theme.topics.prefix(3).joined(separator: ", "))
                            }
                        }
                    }
                    part("Lately", record.current)
                    part("Topics", record.topics)
                    part("Kinds of Video", record.formats, named: Self.kindName)
                    part("Moods", record.moods)
                    part("Artists", record.music.artists, named: { $0 })
                    part("Genres", record.music.genres)
                    part("Decades", record.music.eras)
                    part("Channels", record.channels, named: { $0 })
                    part("People", record.people, named: { $0 })
                    if !record.lengths.isEmpty {
                        Section("Lengths") {
                            ForEach([("short", "Under 8 minutes"), ("medium", "8 to 30 minutes"), ("long", "Over 30 minutes")], id: \.0) { key, label in
                                LabeledContent(label, value: (record.lengths[key] ?? 0).formatted(.percent.precision(.fractionLength(0))))
                            }
                        }
                    }
                    if !record.rhythms.isEmpty {
                        Section("Time of Day") {
                            ForEach(record.rhythms, id: \.part) { rhythm in
                                LabeledContent(rhythm.part.prefix(1).uppercased() + rhythm.part.dropFirst(),
                                               value: rhythm.kinds.prefix(2).map { Self.kindName($0.name) }.joined(separator: ", "))
                            }
                        }
                    }
                    if !record.places.isEmpty {
                        Section("Where") {
                            ForEach(record.places, id: \.part) { place in
                                LabeledContent(ListeningPlace.name(place.part), value: place.kinds.prefix(2).map { Self.kindName($0.name) }.joined(separator: ", "))
                            }
                        }
                    }
                    part("Languages", record.languages, named: Self.languageName)
                    if !record.milestones.isEmpty {
                        Section("Milestones") {
                            ForEach(record.milestones) { milestone in
                                LabeledContent(milestone.text, value: milestone.date.formatted(.dateTime.day().month(.abbreviated).year()))
                            }
                        }
                    }
                    part("Less Of", record.avoid)
                    Section {
                        LabeledContent("Built From", value: "\(record.viewings.formatted()) viewings")
                        LabeledContent("Updated", value: relativeDate(record.built))
                        Button("Erase…", role: .destructive) { confirmErase = true }
                            .confirmationDialog("Erase what KoTube knows?", isPresented: $confirmErase, titleVisibility: .visible) {
                                Button("Erase", role: .destructive) {
                                    VideoNotes.forgetAll()
                                    Task { await GetToKnow.shared.erase(Profiles.currentId) }
                                    TasteChanges.shared.changed()
                                    withAnimation(.smooth) { record = TasteProfile() }
                                }
                            } message: {
                                Text("Your history and library stay.")
                            }
                    }
                }
                .formStyle(.grouped)
            }
        }
        .navigationTitle("What KoTube Knows")
        .task(id: know.rebuilt) { withAnimation(.smooth) { record = TasteProfile.saved() } }
    }

    @ViewBuilder private func part(_ title: String, _ entries: [TasteProfile.Entry], named: @escaping (String) -> String = { $0.prefix(1).uppercased() + $0.dropFirst() }) -> some View {
        if !entries.isEmpty {
            Section(title) {
                ForEach(entries.prefix(8)) { entry in
                    HStack(spacing: 12) {
                        Text(named(entry.name)).lineLimit(1)
                        if entry.trend > 0.3 {
                            Image(systemName: "arrow.up.right").font(.caption.weight(.bold)).foregroundStyle(Color.metubeRed).accessibilityLabel("Rising")
                        }
                        Spacer(minLength: 8)
                        ProgressView(value: entry.weight)
                            .tint(.metubeRed)
                            .frame(width: 80)
                            .accessibilityLabel("Strength")
                    }
                    .swipeActions { Button("Remove", role: .destructive) { remove(entry) } }
                    .contextMenu { Button("Remove", systemImage: "trash", role: .destructive) { remove(entry) } }
                }
            }
        }
    }

    private func remove(_ entry: TasteProfile.Entry) {
        TasteSignals.remove(entry.name)
        Task { await know.rebuild(Profiles.currentId) }
    }

    private static func languageName(_ code: String) -> String { Locale.current.localizedString(forIdentifier: code) ?? code }

    /// "trueCrime" as "True Crime".
    private static func kindName(_ kind: String) -> String {
        var name = ""
        for letter in kind {
            if letter.isUppercase { name.append(" ") }
            name.append(letter)
        }
        return name.prefix(1).uppercased() + name.dropFirst()
    }
}
#endif

/// Private Cloud Compute: Apple's larger model, for the profile. Used only once Apple has granted
/// KoTube its entitlement, and only while it's switched on.
enum PrivateCloud {
    static let enabledKey = "intelligence.privateCloud"
    /// Apple's answer is awaited: nothing is sent until it's granted.
    static let isGranted = false
    static var isOn: Bool { isGranted && (UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true) }
}
