import SwiftData
import SwiftUI

#if !os(tvOS)
/// Settings › Apple Intelligence: Personalisation, what's known, and getting to know you now.
struct PersonalisationSection: View {
    @AppStorage(TasteProfile.enabledKey) private var enabled = true
    @AppStorage(PrivateCloud.enabledKey) private var cloud = true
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
                    VStack(alignment: .leading, spacing: 10) {
                        LabeledContent {
                            Button("Stop", role: .cancel) { know.stop() }
                                .settingsButton()
                        } label: {
                            Text("Getting to Know You")
                            Text(Self.where(progress, resting: know.isResting))
                                .monospacedDigit()
                                .contentTransition(.numericText())
                        }
                        .modifier(CopiesReadingDetails())
                        ProgressView(value: progress.fraction).tint(.metubeRed).accessibilityHidden(true)
                    }
                    .animation(.smooth, value: progress)
                } else if AppleIntelligence.isReady, let status = know.status {
                    if status.waiting == 0 {
                        LabeledContent("Up to Date") {
                            HStack(spacing: 6) {
                                Text(counted(status.read, "video"))
                                Image(systemName: "checkmark").fontWeight(.semibold).accessibilityHidden(true)
                            }
                        }
                    } else {
                        LabeledContent {
                            Button(status.read == 0 ? "Start" : "Continue") { know.start() }
                                .settingsButton(prominent: true)
                                .accessibilityLabel(status.read == 0 ? "Get to Know Me" : "Continue Getting to Know Me")
                        } label: {
                            Text("Get to Know Me")
                            Text("\(counted(status.waiting, "video")) to read")
                            if let why = know.stoppedEarly ? .busy : know.paused { Text(why.text) }
                        }
                        .modifier(CopiesReadingDetails())
                    }
                }
            }
            if enabled {
                Toggle("Use Apple Music Library", isOn: Binding(get: { appleMusic }, set: { setAppleMusic($0) }))
                    .tint(.metubeRed)
                    .alert("Apple Music Access Is Off", isPresented: $refused) {
                        Button("OK", role: .cancel) {}
                    } message: {
                        Text("Allow KoTube to use Media & Apple Music in the Settings app.")
                    }
            }
            if PrivateCloud.isGranted {
                Toggle(isOn: $cloud) {
                    Text("Private Cloud Compute")
                    Text("Apple's larger model checks what KoTube learns. The titles and channels of the videos you watch most, what was learned of them, and your subjects are sent to it. Apple doesn't keep them or tie them to you. When it's off, everything stays on your devices.")
                }
                .tint(.metubeRed)
                .disabled(!enabled)
            }
        } header: {
            Text("Personalisation")
                .task(id: know.rebuilt) { await know.refreshStatus() }
                // As another device reads, and iCloud brings what it read.
                .onReceive(NotificationCenter.libraryShapeChanged.debounce(for: .seconds(3), scheduler: RunLoop.main)) { Task { await know.refreshStatus() } }
        } footer: {
            Text("Learned on your devices from what you watch, and end-to-end encrypted in iCloud.")
        }
    }

    /// "12 of 340 · About 14 min left"
    private static func `where`(_ progress: GetToKnow.Progress, resting: Bool) -> String {
        guard progress.total > 0 else { return "Getting ready…" }
        let place = "\(progress.done) of \(progress.total)"
        if resting { return "\(place) · Waiting…" }
        guard let minutes = progress.minutesLeft else { return place }
        return "\(place) · About " + (minutes < 60 ? "\(minutes) min left" : "\(minutes / 60) hr \(minutes % 60) min left")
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

/// Everything the record holds: what stands out, the fields and what's under each, what's being learned,
/// then the rest in its own parts. Each thing opens to what it rests on, and can be taken out.
struct TasteProfilePage: View {
    #if os(macOS)
    @Environment(\.dismiss) private var dismiss
    #endif
    @State private var record = TasteProfile()
    @State private var confirmErase = false
    @State private var isBuilding = false
    /// Names taken out of the record, and how many videos were told not to count.
    @State private var takenOut: [String] = []
    @State private var notCounted: [String] = []
    /// Videos more or less like which were asked for, the latest first.
    @State private var said: [TasteSignals.Said] = []
    private let know = GetToKnow.shared

    var body: some View {
        #if os(iOS)
        page.navigationBarTitleDisplayMode(.inline)
        #else
        NavigationStack {
            page.toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        .frame(minWidth: 520, minHeight: 600)
        #endif
    }

    private var page: some View {
        Group {
            if record.isEmpty, isBuilding {
                ProgressView("Working Out What You Watch…")
            } else if record.isEmpty {
                ContentUnavailableView("Nothing Yet", systemImage: "person.crop.circle.badge.questionmark",
                                       description: Text("This fills in as you watch."))
            } else {
                Form {
                    if !record.insights.isEmpty {
                        Section("What Stands Out") {
                            ForEach(record.insights) { insight in
                                Label {
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(insight.title)
                                        Text(insight.detail).font(.footnote).foregroundStyle(.secondary)
                                    }
                                } icon: {
                                    Image(systemName: insight.symbol).foregroundStyle(Color.metubeRed)
                                }
                                .accessibilityElement(children: .combine)
                            }
                        }
                    }
                    part("Lately", .topics, record.current.filter { $0.parent == nil })
                    part("What You Watch", .areas, record.areas, limit: 10)
                    if !record.habits.levels.isEmpty {
                        Section("Learning") {
                            ForEach(record.habits.levels.prefix(8)) { skill in
                                NavigationLink {
                                    TasteSkillPage(skill: skill)
                                } label: {
                                    LabeledContent(Topic.display(skill.topic), value: TasteHabits.Level.name(skill.recent ?? skill.level))
                                }
                            }
                        }
                    }
                    part("Topics", .topics, record.topics.filter { $0.parent == nil })
                    if !record.themes.isEmpty {
                        Section("Interests") {
                            ForEach(record.themes) { theme in
                                LabeledContent(theme.name, value: theme.topics.prefix(3).joined(separator: ", "))
                            }
                        }
                    }
                    part("Kinds of Video", .formats, record.formats)
                    part("Moods", .moods, record.moods)
                    part("Channels", .channels, record.channels)
                    part("People", .people, record.people)
                    part("Artists", .artists, record.music.artists)
                    part("Genres", .genres, record.music.genres)
                    part("Decades", .eras, record.music.eras)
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
                                               value: rhythm.kinds.prefix(2).map { TasteProfile.kindName($0.name) }.joined(separator: ", "))
                            }
                        }
                    }
                    if !record.places.isEmpty {
                        Section("Where") {
                            ForEach(record.places, id: \.part) { place in
                                LabeledContent(ListeningPlace.name(place.part), value: place.kinds.prefix(2).map { TasteProfile.kindName($0.name) }.joined(separator: ", "))
                            }
                        }
                    }
                    part("Languages", .languages, record.languages)
                    TasteHabitsSections(habits: record.habits, kindName: TasteProfile.kindName)
                    if !record.milestones.isEmpty {
                        Section("Milestones") {
                            ForEach(record.milestones) { milestone in
                                LabeledContent(milestone.text, value: milestone.date.formatted(.dateTime.day().month(.abbreviated).year()))
                            }
                        }
                    }
                    part("Less Of", .avoid, record.avoid)
                    if !said.isEmpty {
                        Section("You Asked For") {
                            saidLink("More Like This", more: true)
                            saidLink("Less Like This", more: false)
                        }
                    }
                    if !takenOut.isEmpty || !notCounted.isEmpty {
                        Section("Taken Out") {
                            ForEach(takenOut, id: \.self) { name in
                                LabeledContent(Topic.display(name)) {
                                    Button("Put Back") { putBack([name]) }.settingsButton()
                                }
                            }
                            if !notCounted.isEmpty {
                                LabeledContent(counted(notCounted.count, "Video") + " Not Counted") {
                                    Button("Count Again") { putBack(notCounted) }.settingsButton()
                                }
                            }
                        }
                    }
                    Section {
                        LabeledContent("Built From", value: "\(record.viewings.formatted()) viewings")
                        LabeledContent("Updated", value: relativeDate(record.built))
                        Button("Erase…", role: .destructive) { confirmErase = true }
                            .confirmationDialog("Erase what KoTube knows?", isPresented: $confirmErase, titleVisibility: .visible) {
                                Button("Erase", role: .destructive) {
                                    VideoNotes.forgetAll()
                                    CloudChecks.forgetAll()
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
        .task(id: know.rebuilt) {
            withAnimation(.smooth) { record = TasteProfile.saved() }
            let signals = TasteSignals.load(Profiles.currentId)
            takenOut = signals.removed.sorted()
            notCounted = signals.ignored.sorted()
            said = signals.said.sorted { $0.at > $1.at }
            // None yet, or one an earlier version made: made now (counting only, a moment).
            if record.isEmpty, know.rebuilt == 0 {
                isBuilding = true
                await know.rebuild(Profiles.currentId)
                isBuilding = false
            }
        }
    }

    @ViewBuilder private func saidLink(_ title: String, more: Bool) -> some View {
        let videos = said.filter { $0.more == more }
        if !videos.isEmpty {
            NavigationLink {
                TasteSaidPage(title: title, said: videos) { id in
                    TasteFeedback.takeBack(id)
                    withAnimation(.smooth) { said.removeAll { $0.videoId == id } }
                }
            } label: {
                LabeledContent(title, value: counted(videos.count, "video"))
            }
        }
    }

    private func putBack(_ keys: [String]) {
        keys.forEach { TasteSignals.restore($0) }
        withAnimation(.smooth) {
            takenOut.removeAll(where: keys.contains)
            notCounted.removeAll(where: keys.contains)
        }
        Task { await know.rebuild(Profiles.currentId) }
    }

    @ViewBuilder private func part(_ title: String, _ part: TasteProfile.Part, _ entries: [TasteProfile.Entry], limit: Int = 8) -> some View {
        if !entries.isEmpty {
            Section(title) {
                ForEach(entries.prefix(limit)) { entry in TasteEntryRow(part: part, entry: entry, record: record) }
                if entries.count > limit {
                    NavigationLink("All \(entries.count)") {
                        Form { ForEach(entries) { entry in TasteEntryRow(part: part, entry: entry, record: record) } }
                            .formStyle(.grouped)
                            .navigationTitle(title)
                            #if os(iOS)
                            .navigationBarTitleDisplayMode(.inline)
                            #endif
                    }
                    .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// One thing in the record: its name, whether it's rising, how strong it is. Opens to what it rests on.
/// The videos more (or less) like which were asked for, each of which can be taken back.
private struct TasteSaidPage: View {
    let title: String
    @State var said: [TasteSignals.Said]
    let remove: (String) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        Form {
            Section {
                ForEach(said, id: \.videoId) { word in
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(word.title.isEmpty ? "Video" : word.title).lineLimit(2)
                            Text([word.author, word.at.formatted(.dateTime.day().month(.abbreviated).year())].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                        Spacer(minLength: 8)
                        Button("Remove") { take(word.videoId) }
                            .settingsButton()
                            .accessibilityLabel("Remove \(word.title)")
                    }
                    #if os(iOS)
                    .swipeActions { Button("Remove", role: .destructive) { take(word.videoId) } }
                    #endif
                }
            } footer: {
                Text("Removing one takes back what you asked. The video stays in your history.")
            }
        }
        .formStyle(.grouped)
        .navigationTitle(title)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func take(_ id: String) {
        remove(id)
        withAnimation(.smooth) { said.removeAll { $0.videoId == id } }
        if said.isEmpty { dismiss() }
    }
}

private struct TasteEntryRow: View {
    let part: TasteProfile.Part
    let entry: TasteProfile.Entry
    let record: TasteProfile
    /// Narrower than the row above it.
    var isNested = false

    var body: some View {
        NavigationLink {
            TasteEntryPage(part: part, entry: entry, name: Self.name(of: entry, in: part), record: record)
        } label: {
            Group {
                if typeSize.isAccessibilitySize {
                    // Large text: one under another, the name in full.
                    VStack(alignment: .leading, spacing: 6) {
                        names(lines: nil)
                        ProgressView(value: entry.weight).tint(.metubeRed)
                    }
                } else {
                    HStack(spacing: 12) {
                        names(lines: 2)
                        Spacer(minLength: 8)
                        ProgressView(value: entry.weight).tint(.metubeRed).frame(width: 80)
                    }
                }
            }
            .padding(.leading, isNested ? 16 : 0)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel([Self.name(of: entry, in: part), detail, entry.trend > 0.3 ? "rising" : nil].compactMap { $0 }.joined(separator: ", "))
            .accessibilityValue("Strength \(entry.weight.formatted(.percent.precision(.fractionLength(0))))")
        }
        // (Not by a full swipe: it's gone from the record at once.)
        .swipeActions(allowsFullSwipe: false) { Button("Remove", role: .destructive) { Self.remove(entry) } }
        .contextMenu { Button("Remove", systemImage: "trash", role: .destructive) { Self.remove(entry) } }
    }

    @Environment(\.dynamicTypeSize) private var typeSize

    private func names(lines: Int?) -> some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 2) {
                Text(Self.name(of: entry, in: part)).lineLimit(lines)
                if let under = detail { Text(under).font(.footnote).foregroundStyle(.secondary).lineLimit(lines.map { _ in 1 }) }
            }
            if entry.trend > 0.3 {
                Image(systemName: "arrow.up.right").font(.caption.weight(.bold)).foregroundStyle(Color.metubeRed)
            }
        }
    }

    /// Under a field, what it mostly is; under a subject, what's narrower.
    private var detail: String? {
        let within: [TasteProfile.Entry] = switch part {
        case .areas: record.topics(in: entry.name)
        case .topics: record.topics(under: entry.name)
        default: []
        }
        return within.isEmpty ? nil : within.prefix(3).map { Topic.display($0.name) }.joined(separator: ", ")
    }

    static func name(of entry: TasteProfile.Entry, in part: TasteProfile.Part) -> String {
        switch part {
        case .artists, .channels, .people: entry.name
        case .languages: Locale.current.localizedString(forIdentifier: entry.name) ?? entry.name
        case .formats: TasteProfile.kindName(entry.name)
        case .areas: TasteProfile.areaName(entry.name)
        default: Topic.display(entry.name)
        }
    }

    static func remove(_ entry: TasteProfile.Entry) {
        TasteSignals.remove(entry.name)
        Task { await GetToKnow.shared.rebuild(Profiles.currentId) }
    }
}

/// How it's watched, in the record's page.
private struct TasteHabitsSections: View {
    let habits: TasteHabits
    let kindName: (String) -> String

    private var finished: [TasteHabits.Finish] { habits.finishes.filter { $0.part == .kind || $0.part == .channel } .sorted { $0.share > $1.share } }

    var body: some View {
        rows("Finish Most", finished.filter { $0.share >= 0.6 }.prefix(5).map { (name($0), percent($0.share)) })
        rows("Leave Early", finished.reversed().filter { $0.share <= 0.35 }.prefix(5).map { (name($0), percent($0.share)) })
        rows("After Watching", habits.follows.prefix(5).map { (kindName($0.first), $0.then.map { kindName($0.name) }.joined(separator: ", ")) })
        rows("How You Find Videos", habits.found.compactMap { entry in FoundWay(rawValue: entry.name).map { ($0.name, percent(entry.weight)) } })
        rows("Presented As", habits.styles.prefix(4).map { (kindName($0.name), counted($0.evidence, "video")) })
        rows("Every Year", habits.seasons.prefix(6).map { ($0.name, months($0.months)) })
    }

    @ViewBuilder private func rows(_ title: String, _ rows: [(String, String)]) -> some View {
        if !rows.isEmpty {
            Section(title) {
                ForEach(rows, id: \.0) { row in LabeledContent(row.0, value: row.1) }
            }
        }
    }

    private func name(_ finish: TasteHabits.Finish) -> String { finish.part == .kind ? kindName(finish.name) : finish.name }
    private func percent(_ share: Double) -> String { share.formatted(.percent.precision(.fractionLength(0))) }
    private func months(_ months: [Int]) -> String {
        let names = Calendar.current.shortMonthSymbols
        guard let first = months.first, let last = months.last, names.indices.contains(first - 1), names.indices.contains(last - 1) else { return "" }
        return "\(names[first - 1]) to \(names[last - 1])"
    }
}

/// Why something is in the record: how it stands, what's under it, the videos it comes from, and taking it out.
private struct TasteEntryPage: View {
    let part: TasteProfile.Part
    let entry: TasteProfile.Entry
    let name: String
    let record: TasteProfile
    @Environment(\.dismiss) private var dismiss
    @State private var evidence: [TasteProfile.Evidence]?
    @State private var words: [String] = []

    private var within: [TasteProfile.Entry] {
        switch part {
        case .areas: record.topics(in: entry.name)
        case .topics: record.topics(under: entry.name)
        default: []
        }
    }

    private var skill: TasteHabits.Level? {
        part == .topics ? record.habits.levels.first { Topic.key($0.topic) == Topic.key(entry.name) } : nil
    }

    /// Of those begun, how many are seen through.
    private var finished: Double? {
        let key: (TasteHabits.Finish.Part, String)? = switch part {
        case .topics: (.topic, Topic.key(entry.name))
        case .formats: (.kind, entry.name)
        default: nil
        }
        return key.flatMap { key in record.habits.finishes.first { $0.part == key.0 && $0.key == key.1 }?.share }
    }

    var body: some View {
        Form {
            Section {
                if part == .topics, let area = entry.area { LabeledContent("Field", value: TasteProfile.areaName(area)) }
                if part == .topics, let also = entry.alsoIn, !also.isEmpty {
                    LabeledContent("Also In", value: also.map(TasteProfile.areaName).formatted(.list(type: .and)))
                }
                if let parent = entry.parent { LabeledContent("Part Of", value: Topic.display(parent)) }
                if entry.evidence > 0 { LabeledContent("Videos", value: entry.evidence.formatted()) }
                LabeledContent("Lately", value: entry.trend > 0.3 ? "More" : entry.trend < -0.3 ? "Less" : "About the Same")
                if let finished { LabeledContent("Seen Through", value: finished.formatted(.percent.precision(.fractionLength(0)))) }
                LabeledContent("First Seen", value: entry.first.formatted(.dateTime.day().month(.abbreviated).year()))
                LabeledContent("Last Seen", value: relativeDate(entry.last))
            }
            if let skill {
                Section("Learning") {
                    NavigationLink { TasteSkillPage(skill: skill) } label: {
                        LabeledContent("Level", value: TasteHabits.Level.name(skill.recent ?? skill.level))
                    }
                }
            }
            if !within.isEmpty {
                Section(part == .areas ? "Subjects" : "Within \(name)") {
                    ForEach(within.prefix(30)) { child in TasteEntryRow(part: .topics, entry: child, record: record) }
                }
            }
            if !words.isEmpty {
                Section { ForEach(words, id: \.self) { Text($0) } }
            }
            if evidence == nil {
                Section { ProgressView().frame(maxWidth: .infinity) }
            }
            if let evidence {
                if evidence.isEmpty, words.isEmpty {
                    Section { Text(part == .artists ? "From your Apple Music library." : "From another of your devices, whose history hasn't reached this one yet.").foregroundStyle(.muted) }
                } else if !evidence.isEmpty {
                    TasteEvidenceSection(title: "From \(counted(evidence.count, "Video"))", evidence: evidence) { video in
                        withAnimation(.smooth) { self.evidence?.removeAll { $0.id == video } }
                    }
                }
            }
            Section {
                Button("Remove", role: .destructive) {
                    TasteEntryRow.remove(entry)
                    dismiss()
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(name)
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            let library = await LibraryMaintenance.background()
            let profile = Profiles.currentId
            words = await library.tasteWords(for: part, name: entry.name, profile: profile)
            let found = await library.tasteEvidence(for: part, name: entry.name, profile: profile)
            withAnimation(.smooth) { evidence = found }
        }
    }
}

/// The videos something rests on. Each plays, and can be told not to count.
private struct TasteEvidenceSection: View {
    let title: String
    let evidence: [TasteProfile.Evidence]
    /// The level of each, for what's being learned.
    var showsLevel = false
    let onIgnore: (String) -> Void

    var body: some View {
        Section {
            ForEach(evidence.prefix(50)) { item in
                Button { DeepLinkRouter.shared.open(.video(id: item.id, title: item.video.title)) } label: { row(item) }
                    .buttonStyle(.plain)
                    .accessibilityHint("Plays the video")
                    .swipeActions(allowsFullSwipe: false) { Button("Don't Count", systemImage: "minus.circle", role: .destructive) { ignore(item) } }
                    .contextMenu { Button("Don't Count This Video", systemImage: "minus.circle", role: .destructive) { ignore(item) } }
            }
        } header: {
            Text(title)
        }
    }

    private func ignore(_ item: TasteProfile.Evidence) {
        onIgnore(item.id)
        let profile = Profiles.currentId
        Task {
            await TasteSignals.ignore(item.id, profile: profile)
            await GetToKnow.shared.rebuild(profile)
        }
    }

    private func row(_ item: TasteProfile.Evidence) -> some View {
        HStack(spacing: 12) {
            VideoThumbnail(video: item.video, cornerRadius: 8).frame(width: 96)
            VStack(alignment: .leading, spacing: 3) {
                Text(item.video.displayTitle).font(.subheadline.weight(.semibold)).lineLimit(2).multilineTextAlignment(.leading)
                if let author = item.video.author { Text(author).font(.caption).foregroundStyle(.muted).lineLimit(1) }
                Text(detail(item)).font(.caption).foregroundStyle(.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
    }

    private func detail(_ item: TasteProfile.Evidence) -> String {
        var parts: [String] = []
        if showsLevel, let level = VideoNotes.of(item.id)?.level { parts.append(TasteHabits.Level.name(Double(level))) }
        if item.times > 1 { parts.append("Watched \(item.times) times") }
        parts.append(item.liked && item.times == 0 ? "Liked" : relativeDate(item.last))
        return parts.joined(separator: " · ")
    }
}

/// Something being learned: how advanced its lessons are, the parts of it they cover, and the lessons.
private struct TasteSkillPage: View {
    let skill: TasteHabits.Level
    @State private var evidence: [TasteProfile.Evidence]?

    private var level: Double { skill.recent ?? skill.level }

    var body: some View {
        Form {
            Section {
                VStack(alignment: .leading, spacing: 10) {
                    Text(TasteHabits.Level.name(level)).font(.title2.weight(.semibold))
                    ProgressView(value: min(1, max(0.08, level / 2)))
                        .tint(.metubeRed)
                        .accessibilityHidden(true)
                    HStack {
                        Text("Beginner")
                        Spacer()
                        Text("Advanced")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                }
                .padding(.vertical, 4)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Level")
                .accessibilityValue("\(TasteHabits.Level.name(level)), between Beginner and Advanced")
                if let recent = skill.recent, abs(recent - skill.level) >= 0.3 {
                    LabeledContent("Lately", value: recent > skill.level ? "More Advanced" : "More Basic")
                }
                if let area = skill.area { LabeledContent("Field", value: TasteProfile.areaName(area)) }
                LabeledContent("Lessons", value: skill.videos.formatted())
                if let first = skill.first { LabeledContent("Since", value: first.formatted(.dateTime.month(.abbreviated).year())) }
            } footer: {
                Text("From the level of the lessons you watch most of the way through.")
            }
            if let parts = skill.parts, !parts.isEmpty {
                Section("Parts of It") {
                    ForEach(parts) { part in
                        LabeledContent {
                            Text(TasteHabits.Level.name(part.level))
                        } label: {
                            Text(Topic.display(part.name))
                            Text(counted(part.videos, "lesson"))
                        }
                    }
                }
            }
            if evidence == nil {
                Section { ProgressView().frame(maxWidth: .infinity) }
            }
            if let evidence, !evidence.isEmpty {
                TasteEvidenceSection(title: "Lessons", evidence: evidence, showsLevel: true) { video in
                    withAnimation(.smooth) { self.evidence?.removeAll { $0.id == video } }
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle(Topic.display(skill.topic))
        #if os(iOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
        .task {
            let found = await LibraryMaintenance.background().tasteEvidence(for: .skills, name: skill.topic, profile: Profiles.currentId)
            withAnimation(.smooth) { evidence = found }
        }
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

extension View {
    /// A button in a settings row that plainly is one (on iPhone and iPad a row's plain button is only its words).
    @ViewBuilder func settingsButton(prominent: Bool = false) -> some View {
        #if os(iOS)
        if prominent {
            buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(.metubeRed)
        } else {
            buttonStyle(.bordered).buttonBorderShape(.capsule)
        }
        #elseif os(macOS)
        if prominent { buttonStyle(.borderedProminent).tint(.metubeRed) } else { self }
        #else
        self
        #endif
    }
}

/// Press and hold: what happened to the run, to send on when it keeps stopping.
private struct CopiesReadingDetails: ViewModifier {
    func body(content: Content) -> some View {
        #if os(iOS)
        content.contextMenu {
            Button("Copy Details", systemImage: "doc.on.doc") { UIPasteboard.general.string = ReadingTrail.text }
        }
        #else
        content
        #endif
    }
}
