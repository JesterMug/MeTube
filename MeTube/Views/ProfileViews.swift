#if canImport(PhotosUI) && !os(tvOS)
import PhotosUI
#endif
import SwiftData
import SwiftUI

/// A profile's photo, or its colour with its initial, like the avatars in Apple's own account pickers.
struct ProfileAvatar: View {
    let photo: Data?
    let color: Color
    let initial: String
    var size: CGFloat = 28

    init(profile: Profile?, size: CGFloat = 28) {
        self.init(photo: profile?.photo, color: profile?.color ?? Profiles.color(0), name: profile?.name ?? "", size: size)
    }

    init(photo: Data?, color: Color, name: String, size: CGFloat) {
        self.photo = photo
        self.color = color
        initial = name.first.map { String($0).uppercased() } ?? ""
        self.size = size
    }

    var body: some View {
        Circle()
            .fill(color.gradient)
            .frame(width: size, height: size)
            .overlay {
                if let image = photo.flatMap(Self.image(from:)) {
                    image.resizable().scaledToFill()
                } else if initial.isEmpty {
                    Image(systemName: "person.fill")
                        .font(.system(size: size * 0.46))
                        .foregroundStyle(.white)
                } else {
                    Text(initial)
                        .font(.system(size: size * 0.46, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                }
            }
            .clipShape(Circle())
            .accessibilityHidden(true)
    }

    /// Decoded photos, kept: the avatar is drawn in toolbars and menus that redraw often, and
    /// decoding the JPEG each time is wasted work.
    #if canImport(UIKit)
    private typealias Picture = UIImage
    #else
    private typealias Picture = NSImage
    #endif

    private static let decoded: NSCache<NSData, Picture> = {
        let cache = NSCache<NSData, Picture>()
        // (A page of playlists with covers of their own, and the sidebar's: fewer, and each redraw decoded them again.)
        cache.countLimit = 40
        return cache
    }()

    /// No larger than it's drawn anywhere, whatever the file says it is: a cover can come from someone else.
    private static func picture(from data: Data) -> Picture? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let facts = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = facts[kCGImagePropertyPixelWidth] as? Int, let height = facts[kCGImagePropertyPixelHeight] as? Int,
              max(width, height) <= 8_192,
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceCreateThumbnailWithTransform: true,
                                                                          kCGImageSourceThumbnailMaxPixelSize: 1_280] as CFDictionary) else { return nil }
        #if canImport(UIKit)
        return UIImage(cgImage: image)
        #else
        return NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
        #endif
    }

    /// A saved photo or cover drawn, decoded once and kept.
    static func image(from data: Data) -> Image? {
        let key = data as NSData
        let image: Picture? = decoded.object(forKey: key) ?? {
            guard let made = picture(from: data) else { return nil }
            decoded.setObject(made, forKey: key)
            return made
        }()
        #if canImport(UIKit)
        return image.map(Image.init(uiImage:))
        #else
        return image.map(Image.init(nsImage:))
        #endif
    }
}

#if !os(tvOS)
/// A profile photo on its way in: read upright at a workable size, then the chosen square of it
/// shrunk for the avatar.
enum ProfilePhoto {
    /// The photo upright (cameras store rotation separately), no larger than 2048 px a side.
    nonisolated static func load(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 2048,
        ] as CFDictionary)
    }

    /// The side the photo is saved at: sharp where it's drawn largest (300 pt on Apple TV, at two
    /// pixels a point), and still a small file (about 80 KB).
    static let side = 640

    /// The given square of a photo (kept inside it), as a JPEG `side` pixels across (smaller if the
    /// chosen square is: nothing is gained by enlarging it).
    nonisolated static func crop(_ image: CGImage, to rect: CGRect) -> Data? {
        let bounds = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        let side = min(rect.width, CGFloat(min(image.width, image.height)))
        let origin = CGPoint(x: min(max(rect.minX, 0), bounds.width - side), y: min(max(rect.minY, 0), bounds.height - side))
        let pixels = min(Self.side, Int(side))
        guard pixels >= 1, let square = image.cropping(to: CGRect(origin: origin, size: CGSize(width: side, height: side)).integral),
              let context = CGContext(data: nil, width: pixels, height: pixels, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(square, in: CGRect(x: 0, y: 0, width: pixels, height: pixels))
        guard let small = context.makeImage() else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, small, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}
#endif

/// The profile button on the Home page (iPhone toolbar, Mac toolbar): the other profiles, each with
/// its picture, to switch to with one tap; and View All, for the page where profiles are added and
/// edited. The one showing is the button itself, so it isn't listed.
struct ProfileMenu: View {
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var appState
    @Environment(\.displayScale) private var displayScale
    #if os(macOS)
    @Environment(\.openSettings) private var openSettings
    #endif
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]
    private let state = ProfileState.shared
    var size: CGFloat = 30
    @State private var showingAll = false

    private var current: Profile? { profiles.profile(state.currentId) }
    private var others: [Profile] { profiles.distinct.filter { $0.profileId != state.currentId } }

    var body: some View {
        Menu {
            ForEach(others) { profile in
                Button { state.switchTo(profile.profileId) } label: {
                    Label { Text(profile.name) } icon: { picture(of: profile) }
                }
                .accessibilityHint("Switches to this profile")
            }
            Section {
                Button("Profiles", systemImage: "person.2") { showingAll = true }
                #if os(iOS)
                // Settings as a page on Home's stack, as Library's gear opens it.
                Button("Settings", systemImage: "gearshape") { appState.open(.settings) }
                #elseif os(macOS)
                Button("Settings…", systemImage: "gearshape") { openSettings() }
                #endif
            }
        } label: {
            ProfileAvatar(profile: current, size: size)
        }
        .menuIndicator(.hidden)
        #if os(iOS)
        .menuStyle(.button)
        .buttonStyle(.plain)
        .contentShape(.circle)
        #endif
        #if os(macOS)
        .menuStyle(.button)
        .buttonStyle(.plain)
        #endif
        .accessibilityLabel("Profile")
        .accessibilityValue(current?.name ?? Profiles.mainDefaultName)
        .help("Switch profile")
        .sheet(isPresented: $showingAll.clearOfVideo()) { ProfilesPage() }
        .onAppear { if profiles.isEmpty { context.mainProfile() } }
    }

    /// A menu draws images, not views: the avatar (photo, or colour and initial) drawn into one.
    private func picture(of profile: Profile) -> Image {
        let renderer = ImageRenderer(content: ProfileAvatar(profile: profile, size: 28))
        renderer.scale = displayScale
        #if os(macOS)
        if let image = renderer.nsImage { return Image(nsImage: image) }
        #else
        if let image = renderer.uiImage { return Image(uiImage: image).renderingMode(.original) }
        #endif
        return Image(systemName: "person.crop.circle.fill")
    }
}

/// Every profile, in a page of its own: tap one to switch to it, edit it, or add another.
struct ProfilesPage: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            Form {
                ProfilesSection(showsEditButtons: true)
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle("Profiles")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 360)
        #endif
    }
}

/// Settings › Profiles: who's watching (tap to switch), and adding or editing one in a single sheet.
struct ProfilesSection: View {
    /// A visible Edit button on each row (the Profiles page); Settings keeps the swipe and the menu.
    var showsEditButtons = false
    /// Among other sections, rather than a page of its own.
    var isTitled = false
    @Environment(\.modelContext) private var context
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]
    private let state = ProfileState.shared
    @State private var editing: ProfileEditor.Target?

    var body: some View {
        Section {
            ForEach(profiles.distinct, id: \.profileId) { profile in
                row(profile)
            }
            Button("Add Profile…", systemImage: "person.badge.plus") { editing = .new(color: context.unusedProfileColor()) }
                .onAppear { context.mainProfile() }
                #if os(tvOS)
                .fullScreenCover(item: $editing.clearOfVideo()) { target in ProfileEditor(target: target) }
                #else
                .sheet(item: $editing.clearOfVideo()) { target in ProfileEditor(target: target) }
                #endif
            if let current = profiles.profile(state.currentId) {
                ResetProfileButton(profile: current, title: "Reset This Profile…", systemImage: "trash")
            }
        } header: {
            // The Profiles page already has the word as its title.
            if !showsEditButtons || isTitled { Text("Profiles") }
        }
    }

    private func row(_ profile: Profile) -> some View {
        let isCurrent = profile.profileId == state.currentId
        return Button {
            state.switchTo(profile.profileId)
        } label: {
            HStack(spacing: 12) {
                ProfileAvatar(profile: profile, size: 30)
                Text(profile.name).foregroundStyle(.primary)
                Spacer()
                if isCurrent {
                    // (Apple TV: the row turns white when focused, so not the white tint.)
                    #if os(tvOS)
                    Image(systemName: "checkmark").fontWeight(.semibold)
                    #else
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                    #endif
                }
                if showsEditButtons {
                    Button("Edit \(profile.name)", systemImage: "pencil") { editing = .existing(profile) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .padding(.leading, 6)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .feels(.tick, trigger: isCurrent) { _, now in now }
        .accessibilityAction(named: "Edit Profile") { editing = .existing(profile) }
        .contextMenu {
            Button("Edit Profile…", systemImage: "pencil") { editing = .existing(profile) }
        }
        #if !os(tvOS)
        .swipeActions {
            Button("Edit", systemImage: "pencil") { editing = .existing(profile) }
                .tint(.gray)
        }
        #endif
    }
}

#if !os(tvOS)
/// A photo picked for a profile, on its way through the cropper.
struct PickedPhoto: Identifiable {
    let id = UUID()
    let image: CGImage
}
#endif

/// Adding or editing a profile: photo, name and colour together, and (editing) deleting it.
struct ProfileEditor: View {
    /// What's edited, as it was when the editor opened. (Never the profile itself: another device can delete it, or
    /// iCloud fold it into a copy, while it's being edited.)
    struct Target: Identifiable {
        /// Nil: a new one.
        var profileId: String?
        var name = ""
        var photo: Data?
        var colorIndex: Int
        /// Setting up the profile at first launch: the same editor, with a name asked for.
        var isSetup = false

        var id: String { (isSetup ? "setup-" : "") + (profileId ?? "new") }

        /// A new profile, starting with a colour no other profile uses.
        static func new(color: Int) -> Target { Target(colorIndex: color) }
        @MainActor static func existing(_ profile: Profile) -> Target {
            Target(profileId: profile.profileId, name: profile.name, photo: profile.photo, colorIndex: profile.colorIndex)
        }
        @MainActor static func setup(_ profile: Profile) -> Target {
            var target = existing(profile)
            // "Me" is only the placeholder every library starts with: the name is theirs to give.
            if target.name == Profiles.mainDefaultName { target.name = "" }
            target.isSetup = true
            return target
        }
    }

    let target: Target
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var appState
    @State private var name: String
    @State private var photo: Data?
    @State private var colorIndex: Int
    @State private var confirmingDelete = false
    @State private var saved = false
    #if !os(tvOS)
    @State private var photoItem: PhotosPickerItem?
    @State private var photoFailed = false
    /// A photo just picked, being moved and scaled before it's used.
    @State private var cropping: PickedPhoto?
    #endif
    @FocusState private var nameFocused: Bool
    #if os(tvOS)
    /// The swatch the remote is on: moving down from the name lands on the colour already chosen.
    @FocusState private var focusedSwatch: Int?
    #endif

    init(target: Target) {
        self.target = target
        _name = State(initialValue: target.name)
        _photo = State(initialValue: target.photo)
        _colorIndex = State(initialValue: target.colorIndex)
    }

    /// The profile being edited, looked up afresh: while the sheet is open iCloud can deliver another
    /// copy of it and the clean-up can fold the one the sheet was opened with into that (a deleted
    /// model mustn't be read or written).
    private var existing: Profile? {
        target.profileId.flatMap { context.profiles().profile($0) }
    }

    private var isSetup: Bool { target.isSetup }

    /// Something has been typed, picked or chosen: the setup sheet is no longer closed from under the
    /// person if iCloud turns out to have the profile already.
    private func touched() { if isSetup { Profiles.editingSetup = true } }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        Group {
            #if os(tvOS)
            tvBody
            #else
            standardBody
            #endif
        }
        .onChange(of: name) { touched() }
        .onChange(of: colorIndex) { touched() }
        .onChange(of: photo) { touched() }
    }

    #if os(tvOS)
    /// Apple TV: a screen of its own, read from across the room. The picture and what it's for on the
    /// left; the name, the colours and the buttons on the right, each big enough to land on with the
    /// remote. (A form of small rows, as on iPhone, is lost on a television.)
    private var tvBody: some View {
        VStack(spacing: 56) {
            Text(isSetup ? "Set Up Your Profile" : existing == nil ? "New Profile" : "Edit Profile")
                .tvFont(64, weight: .bold, like: .title2, most: 1.3)
            HStack(alignment: .top, spacing: 110) {
                VStack(spacing: 32) {
                    ProfileAvatar(photo: photo, color: Profiles.color(colorIndex), name: trimmedName, size: 300)
                        .shadow(color: .black.opacity(0.45), radius: 30, y: 16)
                        .animation(.soft, value: colorIndex)
                    Text(isSetup ? "Your name and picture show on Home and in your Recap. Add a photo from KoTube on iPhone, iPad or Mac."
                                 : "Add or change the photo from KoTube on iPhone, iPad or Mac.")
                        .tvFont(26, like: .caption, most: 1.6)
                        .foregroundStyle(.white.opacity(0.7))
                        .multilineTextAlignment(.center)
                        .frame(width: 460)
                }
                VStack(alignment: .leading, spacing: 40) {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Name").tvFont(28, weight: .semibold).foregroundStyle(.white.opacity(0.7))
                        TextField(isSetup ? "Your name" : "Name", text: $name)
                            .focused($nameFocused)
                            .frame(width: 760)
                    }
                    VStack(alignment: .leading, spacing: 18) {
                        Text("Colour").tvFont(28, weight: .semibold).foregroundStyle(.white.opacity(0.7))
                        HStack(spacing: 26) {
                            ForEach(Profiles.palette.indices, id: \.self) { index in
                                Button { colorIndex = index } label: {
                                    Circle()
                                        .fill(Profiles.palette[index].gradient)
                                        .frame(width: 70, height: 70)
                                        .overlay {
                                            if index == colorIndex {
                                                Image(systemName: "checkmark").font(.system(size: 30, weight: .bold)).foregroundStyle(.white)
                                            }
                                        }
                                }
                                .buttonStyle(.tvAvatar)
                                .focused($focusedSwatch, equals: index)
                                .accessibilityLabel(Profiles.colorNames[index])
                                .accessibilityAddTraits(index == colorIndex ? .isSelected : [])
                            }
                        }
                        .focusSection()
                        // Coming into the row (from the name above, or the buttons below) lands on
                        // the chosen colour, not on whichever swatch happens to be nearest.
                        .onChange(of: focusedSwatch) { old, new in
                            if old == nil, let new, new != colorIndex { focusedSwatch = colorIndex }
                        }
                    }
                    HStack(spacing: 28) {
                        Button(isSetup ? "Continue" : existing == nil ? "Add Profile" : "Done") { save() }
                            .disabled(trimmedName.isEmpty)
                        if isSetup { Button("Not Now", role: .cancel) { notNow() } }
                        if !isSetup {
                            Button("Cancel", role: .cancel) { dismiss() }
                            if let existing { resetButton(existing) }
                            if let existing, existing.profileId != Profiles.mainId {
                                Button("Delete Profile…", role: .destructive) { confirmingDelete = true }
                                    .confirmationDialog("Delete “\(existing.name)”?", isPresented: $confirmingDelete.clearOfVideo(), titleVisibility: .visible) {
                                        Button("Delete Profile and Its Library", role: .destructive) { delete() }
                                    } message: {
                                        Text("Its subscriptions, history, Watch Later, likes and playlists are deleted on all your devices. This can't be undone.")
                                    }
                            }
                        }
                    }
                    .actionButtonStyle()
                    .focusSection()
                    .padding(.top, 8)
                }
            }
        }
        .padding(.horizontal, 100)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Solid, edge to edge: a cover on Apple TV is see-through otherwise.
        .background {
            LinearGradient(colors: [Color(red: 0.11, green: 0.12, blue: 0.27), Color(red: 0.04, green: 0.04, blue: 0.1)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
        .foregroundStyle(.white)
        .environment(\.colorScheme, .dark)
        // Setting up can't be backed out of; anything else closes with the remote's Back.
        .onExitCommand { if !isSetup { dismiss() } }
        .onAppear { if trimmedName.isEmpty { nameFocused = true } }
    }
    #else
    private var standardBody: some View {
        NavigationStack {
            Form {
                Section {
                    avatarEditor
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                } footer: {
                    if isSetup {
                        Text("Your name and picture show on Home and in your Recap. More profiles, each with its own subscriptions and history, can be added later.")
                            .frame(maxWidth: .infinity)
                            .multilineTextAlignment(.center)
                    }
                }
                Section("Name") {
                    TextField(isSetup ? "Your name" : "Name", text: $name)
                        .focused($nameFocused)
                        #if os(iOS)
                        .textInputAutocapitalization(.words)
                        #endif
                        .submitLabel(.done)
                        // Return finishes an edit; in setup it only puts the keyboard away, so a
                        // colour can still be picked before Continue.
                        .onSubmit {
                            if isSetup { nameFocused = false } else if !trimmedName.isEmpty { save() }
                        }
                }
                Section("Colour") {
                    colorPicker
                }
                if !isSetup, let existing {
                    Section {
                        resetButton(existing)
                    }
                }
                if !isSetup, let existing, existing.profileId != Profiles.mainId {
                    Section {
                        Button("Delete Profile…", role: .destructive) { confirmingDelete = true }
                            .confirmationDialog("Delete “\(existing.name)”?", isPresented: $confirmingDelete.clearOfVideo(), titleVisibility: .visible) {
                                Button("Delete Profile and Its Library", role: .destructive) { delete() }
                            } message: {
                                Text("Its subscriptions, history, Watch Later, likes and playlists are deleted on all your devices. This can't be undone.")
                            }
                    }
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
            .navigationTitle(isSetup ? "Your Profile" : existing == nil ? "New Profile" : "Edit Profile")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    // Setting up is never forced: a profile made on another device may simply not
                    // have arrived yet, and typing a name here would only make a second one.
                    if isSetup {
                        Button("Not Now", role: .cancel) { notNow() }
                    } else {
                        Button("Cancel", role: .cancel) { dismiss() }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(isSetup ? "Continue" : existing == nil ? "Add" : "Done") { save() }
                        .disabled(trimmedName.isEmpty)
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 460)
        #endif
        .interactiveDismissDisabled(isSetup)
        .onAppear {
            if existing == nil || (isSetup && trimmedName.isEmpty) { nameFocused = true }
        }
        .onChange(of: photoItem) {
            guard let item = photoItem else { return }
            photoItem = nil
            Task {
                guard let data = try? await item.loadTransferable(type: Data.self) else { photoFailed = true; return }
                // Decoding a full-size photo is real work: keep it off the main thread.
                guard let image = await Task.detached(priority: .userInitiated, operation: { ProfilePhoto.load(data) }).value else { photoFailed = true; return }
                cropping = PickedPhoto(image: image)
            }
        }
        .photoFailedAlert(isPresented: $photoFailed)
        .sheet(item: $cropping.clearOfVideo()) { picked in
            ProfilePhotoCropper(image: picked.image) { cropped in
                if let cropped { withAnimation(.soft) { photo = cropped } }
            }
        }
    }
    #endif

    private static let avatarSize: CGFloat = 96
    private static let swatchSize: CGFloat = 28

    /// The avatar as it will look, with the photo choices under it.
    private var avatarEditor: some View {
        VStack(spacing: 12) {
            ProfileAvatar(photo: photo, color: Profiles.color(colorIndex), name: trimmedName, size: Self.avatarSize)
                .padding(7)
                .overlay { Circle().strokeBorder(Profiles.color(colorIndex), lineWidth: 4) }
                .animation(.soft, value: colorIndex)
            #if !os(tvOS)
            HStack(spacing: 16) {
                PhotosPicker(photo == nil ? "Add Photo" : "Change Photo", selection: $photoItem, matching: .images)
                if photo != nil {
                    Button("Remove", role: .destructive) { withAnimation(.soft) { photo = nil } }
                }
            }
            .buttonStyle(.borderless)
            .font(.callout.weight(.semibold))
            ScrollView(.horizontal) {
                HStack(spacing: 10) {
                    ForEach(CoverArt.allCases) { art in
                        Button {
                            guard let file = art.file, let picture = try? Data(contentsOf: file) else { return }
                            withAnimation(.soft) { photo = picture }
                        } label: {
                            RemoteImage(url: art.file, maxPixels: 160) { Rectangle().fill(.quaternary) }
                                .scaledToFill()
                                .frame(width: 48, height: 48)
                                .clipShape(.circle)
                                .contentShape(.circle)
                        }
                        .buttonStyle(.pressable)
                        .accessibilityLabel(art.name)
                    }
                }
                .padding(.horizontal, 4)
            }
            .scrollIndicators(.hidden)
            #endif
        }
        .padding(.vertical, 4)
    }

    /// The colour behind the initial (when there's no photo).
    private var colorPicker: some View {
        HStack(spacing: 10) {
            ForEach(Profiles.palette.indices, id: \.self) { index in
                Button {
                    colorIndex = index
                } label: {
                    Circle()
                        .fill(Profiles.palette[index].gradient)
                        .frame(width: Self.swatchSize, height: Self.swatchSize)
                        .overlay {
                            if index == colorIndex {
                                Circle().strokeBorder(.primary, lineWidth: 2.5).padding(-4)
                            }
                        }
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Profiles.colorNames[index])
                .accessibilityAddTraits(index == colorIndex ? .isSelected : [])
            }
        }
        .padding(.vertical, 6)
        .feels(.tick, trigger: colorIndex)
    }

    private func save() {
        // Once: a second tap while the sheet is closing would add the profile again.
        guard !trimmedName.isEmpty, !saved else { return }
        saved = true
        // (Deleted on another device while it was edited here: it's gone, and nothing is written to any other.)
        if target.profileId != nil, existing == nil, !isSetup {
            appState.announce("That Profile Was Deleted", symbol: "person.crop.circle.badge.xmark")
            return dismiss()
        }
        let profile = existing ?? (isSetup ? context.mainProfile() : context.addProfile(named: trimmedName, colorIndex: colorIndex))
        // Only what changed: an unchanged photo written again would be uploaded to iCloud again.
        if profile.name != trimmedName { profile.name = trimmedName }
        if profile.colorIndex != colorIndex { profile.colorIndex = colorIndex }
        if profile.photo != photo { profile.photo = photo }
        if context.hasChanges { context.saveOrLog() }
        if isSetup { Profiles.markSetUp() }
        Profiles.editingSetup = false
        dismiss()
    }

    /// Setup put off: this device doesn't ask again (the profile can be edited from its menu any time).
    private func notNow() {
        Profiles.markSetUp()
        Profiles.editingSetup = false
        dismiss()
    }

    private func resetButton(_ existing: Profile) -> some View {
        ResetProfileButton(profile: existing, title: "Reset Profile…")
    }

    private func delete() {
        guard let existing else { return }
        let state = ProfileState.shared
        if existing.profileId == state.currentId { state.switchTo(Profiles.mainId) }
        if context.deleteProfile(existing) {
            appState.announce("Profile Deleted")
        } else {
            appState.announce("Couldn't Delete the Profile", symbol: "exclamationmark.triangle.fill")
        }
        dismiss()
    }
}

#if os(tvOS)
/// The top of the Apple TV sidebar: who's watching, and a press to switch.
struct TVSidebarProfile: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]
    let onSwitch: () -> Void

    private var current: Profile? { profiles.profile(ProfileState.shared.currentId) }

    var body: some View {
        Button(action: onSwitch) {
            HStack(spacing: 20) {
                ProfileAvatar(profile: current, size: 64)
                VStack(alignment: .leading, spacing: 2) {
                    Text(current?.name ?? Profiles.mainDefaultName).font(.headline).lineLimit(1).foregroundStyle(.primary)
                    // In the profile's colour, as the rest of the app is.
                    Text("Switch Profile").font(.caption).foregroundStyle(.accentWords)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Profile, \(current?.name ?? Profiles.mainDefaultName)")
        .accessibilityHint("Shows who's watching, to switch")
        // A new library has no profile saved yet: make the main one, so its picture and name show.
        .onAppear { if profiles.isEmpty { context.mainProfile() } }
    }
}

/// Apple TV: "Who's watching?" when the app opens and there's more than one profile, as on the TV
/// apps people share a living room with.
struct WhoIsWatching: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]

    var body: some View {
        VStack(spacing: 70) {
            Text("Who's Watching?").tvFont(78, weight: .bold, like: .title2, most: 1.3).tracking(-2).accessibilityAddTraits(.isHeader)
            // (More than fit across: they scroll.)
            ViewThatFits(in: .horizontal) {
                people
                ScrollView(.horizontal) { people.padding(.horizontal, 80) }
                    .scrollIndicators(.hidden)
                    .scrollClipDisabled()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .houseLights()
        // Never an empty screen: the main profile is there even before one is saved.
        .onAppear { if profiles.isEmpty { context.mainProfile() } }
    }

    private var people: some View {
            HStack(spacing: 60) {
                ForEach(profiles.distinct, id: \.profileId) { profile in
                    Button {
                        ProfileState.shared.switchTo(profile.profileId)
                        dismiss()
                    } label: {
                        VStack(spacing: 24) {
                            ProfileAvatar(profile: profile, size: 250)
                            Text(profile.name).font(.title3.weight(.semibold))
                        }
                        .padding(20)
                    }
                    .buttonStyle(.tvAvatar)
                    .lightsRoom(.profile(profile.photo, tint: profile.colorIndex))
                }
            }
    }
}
#endif

/// "Reset Profile…": asks first, erases, then says it's done (the row reads "Profile Reset" for a few
/// seconds), the same wherever a profile can be reset.
struct ResetProfileButton: View {
    let profile: Profile
    let title: LocalizedStringKey
    var systemImage: String?
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var appState
    @State private var confirming = false
    @State private var wasReset = false

    var body: some View {
        Button(role: wasReset ? nil : ButtonRole.destructiveRow) { confirming = true } label: {
            if wasReset {
                Label("Profile Reset", systemImage: "checkmark.circle.fill")
            } else if let systemImage {
                #if os(iOS)
                // (A list gives a red row's symbol the app's own tint.)
                Label { Text(title) } icon: { Image(systemName: systemImage).foregroundStyle(.red) }
                #else
                Label(title, systemImage: systemImage)
                #endif
            } else {
                Text(title)
            }
        }
        .contentTransition(.symbolEffect(.replace))
        .disabled(wasReset)
        .confirmationDialog("Reset “\(profile.name)”?", isPresented: $confirming.clearOfVideo(), titleVisibility: .visible) {
            Button("Erase Everything in This Profile", role: .destructive) { reset() }
        } message: {
            Text("Its subscriptions, history, watch time, Watch Later, likes, playlists and Recap are deleted on all your devices. Its name and picture stay. This can't be undone.")
        }
        .accessibilityLabel(wasReset ? Text("Profile Reset") : Text(title))
    }

    private func reset() {
        guard context.resetProfileAndWhatFollows(profile) else {
            return appState.announce("Couldn't Reset the Profile", symbol: "exclamationmark.triangle.fill")
        }
        // Said twice on purpose: here on the button, and across the bottom of the window, because
        // emptying the library can close the page this button is on.
        appState.announce("Profile Reset")
        withAnimation(.soft) { wasReset = true }
        Task {
            try? await Task.sleep(for: .seconds(4))
            withAnimation(.soft) { wasReset = false }
        }
    }
}

extension ModelContext {
    /// Empties a profile, and with it what the app was doing with its library. Whether it could.
    @MainActor
    func resetProfileAndWhatFollows(_ profile: Profile) -> Bool {
        let isCurrent = profile.profileId == Profiles.currentId
        if isCurrent {
            // Nothing of the old library carries on: what's playing, what's queued, what was searched.
            NowPlaying.shared.stop()
            PlayQueue.shared.reset()
        }
        guard resetProfile(profile) else { return false }
        // What KoTube made of the watching goes from iCloud too, and the other devices are told to forget
        // theirs: without that, one of them sent it all back.
        let id = profile.profileId
        Task {
            await GetToKnow.shared.erase(id)
            TasteChanges.shared.changed()
        }
        if isCurrent {
            // Everything built from the library that's gone, on this device, goes with it; and every
            // page is rebuilt (they hold rows that no longer exist).
            RecapWriter.shared.forgetInFlight()
            AutoplayMemory.shared.forget()
            TopPicksModel.shared.forget()
            MusicMixModel.shared.forget()
            BrowseModel.shared.forget()
            #if !os(tvOS)
            WidgetShelfWriter.clearFeedShelves()
            #endif
            ProfileState.shared.libraryWasErased()
            RecentSearches.shared.profileChanged()
            #if !os(tvOS)
            LibraryIndex.rebuild()
            #endif
        }
        return true
    }
}

#if os(iOS)
/// Settings' row of profiles: tap one to switch to it (the one in use has a ring), hold one to edit
/// it, and Add for another.
struct ProfileStrip: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]
    private let state = ProfileState.shared
    @State private var editing: ProfileEditor.Target?

    var body: some View {
        // Centred while they fit; a row to scroll once there are too many.
        ViewThatFits(in: .horizontal) {
            strip.frame(maxWidth: .infinity)
            // (The ring round the profile showing, and a press's growth, aren't cut off at the ends.)
            ScrollView(.horizontal) { strip }.scrollIndicators(.hidden).scrollClipDisabled()
        }
        .feels(.tick, trigger: state.currentId)
        .sheet(item: $editing.clearOfVideo()) { target in ProfileEditor(target: target) }
        .onAppear { context.mainProfile() }
    }

    private var strip: some View {
            HStack(alignment: .top, spacing: 18) {
                ForEach(profiles.distinct, id: \.profileId) { profile in
                    let isCurrent = profile.profileId == state.currentId
                    // (A button's own menu: Settings is a list, which shows the context menu of the first in a row for all of them.)
                    Menu {
                        Button("Edit \(profile.name)", systemImage: "pencil") { editing = .existing(profile) }
                    } label: {
                        tile(name: profile.name, isCurrent: isCurrent) {
                            ProfileAvatar(profile: profile, size: Self.size)
                        }
                    } primaryAction: {
                        state.switchTo(profile.profileId)
                    }
                    .menuStyle(.button)
                    .buttonStyle(.plain)
                    .accessibilityLabel(profile.name)
                    .accessibilityAddTraits(isCurrent ? .isSelected : [])
                    .accessibilityHint(isCurrent ? "" : "Switches to this profile")
                }
                Button { editing = .new(color: context.unusedProfileColor()) } label: {
                    tile(name: "Add", isCurrent: false) {
                        Image(systemName: "plus")
                            .font(.title2.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .frame(width: Self.size, height: Self.size)
                            .background(.quaternary, in: .circle)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Add Profile")
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 6)
    }

    private static let size: CGFloat = 60

    private func tile(name: String, isCurrent: Bool, @ViewBuilder picture: () -> some View) -> some View {
        VStack(spacing: 7) {
            picture()
                .padding(3)
                .overlay { Circle().strokeBorder(isCurrent ? Color.metubeRed : .clear, lineWidth: 2.5) }
            Text(name)
                .font(.footnote.weight(isCurrent ? .semibold : .regular))
                .foregroundStyle(isCurrent ? .primary : .secondary)
                .lineLimit(1)
        }
        .frame(width: Self.size + 16)
        .contentShape(Rectangle())
    }
}
#endif
