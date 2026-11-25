#if canImport(PhotosUI) && !os(tvOS)
import PhotosUI
#endif
import SwiftData
import SwiftUI

/// A profile's photo, or its colour with its initial, like the avatars in Apple's own account pickers.
struct ProfileAvatar: View {
    let profile: Profile?
    var size: CGFloat = 28

    var body: some View {
        Circle()
            .fill((profile?.color ?? Profiles.palette[0]).gradient)
            .frame(width: size, height: size)
            .overlay {
                if let image = profile?.photo.flatMap(Self.image(from:)) {
                    image.resizable().scaledToFill()
                } else {
                    Text(profile?.initial ?? "?")
                        .font(.system(size: size * 0.46, weight: .semibold, design: .rounded))
                        .foregroundStyle(.white)
                }
            }
            .clipShape(Circle())
            .accessibilityHidden(true)
    }

    private static func image(from data: Data) -> Image? {
        #if canImport(UIKit)
        UIImage(data: data).map(Image.init(uiImage:))
        #else
        NSImage(data: data).map(Image.init(nsImage:))
        #endif
    }
}

#if !os(tvOS)
/// A chosen photo, centre-cropped to a square and shrunk to 256 px for the avatar.
enum ProfilePhoto {
    static func prepare(_ data: Data) -> Data? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                  kCGImageSourceCreateThumbnailFromImageAlways: true,
                  kCGImageSourceCreateThumbnailWithTransform: true,
                  kCGImageSourceThumbnailMaxPixelSize: 512,
              ] as CFDictionary) else { return nil }
        let side = min(image.width, image.height)
        let crop = CGRect(x: (image.width - side) / 2, y: (image.height - side) / 2, width: side, height: side)
        guard let square = image.cropping(to: crop),
              let context = CGContext(data: nil, width: 256, height: 256, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpaceCreateDeviceRGB(),
                                      bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(square, in: CGRect(x: 0, y: 0, width: 256, height: 256))
        guard let small = context.makeImage() else { return nil }
        let output = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(output, "public.jpeg" as CFString, 1, nil) else { return nil }
        CGImageDestinationAddImage(destination, small, [kCGImageDestinationLossyCompressionQuality: 0.82] as CFDictionary)
        return CGImageDestinationFinalize(destination) ? output as Data : nil
    }
}
#endif

/// Switching profile from the Home page (iPhone toolbar, Mac header). Only there once a second profile
/// exists; profiles are added and managed in Settings.
struct ProfileMenu: View {
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]
    private let state = ProfileState.shared
    var size: CGFloat = 30

    private var current: Profile? { profiles.first { $0.profileId == state.currentId } }

    var body: some View {
        if profiles.count > 1 {
            Menu {
                Picker("Profile", selection: Binding(get: { state.currentId }, set: { state.switchTo($0) })) {
                    ForEach(profiles) { profile in
                        Text(profile.name).tag(profile.profileId)
                    }
                }
                .pickerStyle(.inline)
            } label: {
                ProfileAvatar(profile: current, size: size)
            }
            .menuIndicator(.hidden)
            #if os(macOS)
            .menuStyle(.button)
            .buttonStyle(.plain)
            #endif
            .accessibilityLabel("Profile")
            .accessibilityValue(current?.name ?? "")
            .help("Switch profile")
        }
    }
}

/// Settings › Profiles: who's watching, adding someone, renaming, and deleting (with their library).
struct ProfilesSection: View {
    @Environment(\.modelContext) private var context
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]
    private let state = ProfileState.shared
    @State private var adding = false
    @State private var name = ""
    @State private var renaming: Profile?
    @State private var deleting: Profile?
    #if !os(tvOS)
    /// Whose photo is being chosen (kept until the picked photo has loaded).
    @State private var photoTarget: Profile?
    @State private var choosingPhoto = false
    @State private var photoItem: PhotosPickerItem?
    #endif

    var body: some View {
        Section {
            ForEach(profiles) { profile in
                row(profile)
            }
            Button("Add Profile…", systemImage: "person.badge.plus") {
                name = ""
                adding = true
            }
            .onAppear { context.mainProfile() }
            #if !os(tvOS)
            .photosPicker(isPresented: $choosingPhoto, selection: $photoItem, matching: .images)
            .onChange(of: photoItem) {
                guard let item = photoItem, let profile = photoTarget else { return }
                photoItem = nil
                photoTarget = nil
                Task {
                    guard let data = try? await item.loadTransferable(type: Data.self),
                          let photo = ProfilePhoto.prepare(data) else { return }
                    withAnimation(.smooth) { profile.photo = photo }
                    try? context.save()
                }
            }
            #endif
            .alert("New Profile", isPresented: $adding) {
                TextField("Name", text: $name)
                    #if os(iOS)
                    .textInputAutocapitalization(.words)
                    #endif
                Button("Cancel", role: .cancel) {}
                Button("Add") {
                    let trimmed = name.trimmingCharacters(in: .whitespaces)
                    if !trimmed.isEmpty { context.addProfile(named: trimmed) }
                }
            }
            .alert("Rename Profile", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
                TextField("Name", text: $name)
                Button("Cancel", role: .cancel) { renaming = nil }
                Button("Rename") {
                    let trimmed = name.trimmingCharacters(in: .whitespaces)
                    if let renaming, !trimmed.isEmpty { renaming.name = trimmed; try? context.save() }
                    renaming = nil
                }
            }
            .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                                titleVisibility: .visible) {
                Button("Delete Profile and Its Library", role: .destructive) {
                    guard let profile = deleting else { return }
                    if profile.profileId == state.currentId { state.switchTo(Profiles.mainId) }
                    withAnimation(.smooth) { context.deleteProfile(profile) }
                    deleting = nil
                }
            } message: {
                Text("Its subscriptions, history, Watch Later, likes and playlists are deleted on all your devices.")
            }
        } header: {
            Text("Profiles")
        } footer: {
            Text("Each profile has its own subscriptions, history, Watch Later, likes and playlists, synced through iCloud.")
        }
    }

    #if !os(tvOS)
    private func choosePhoto(for profile: Profile) {
        photoTarget = profile
        choosingPhoto = true
    }
    #endif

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
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(isCurrent ? .isSelected : [])
        .contextMenu {
            Button("Rename…", systemImage: "pencil") { name = profile.name; renaming = profile }
            #if !os(tvOS)
            Button("Choose Photo…", systemImage: "photo") { choosePhoto(for: profile) }
            if profile.photo != nil {
                Button("Remove Photo", systemImage: "person.crop.circle") {
                    withAnimation(.smooth) { profile.photo = nil }
                    try? context.save()
                }
            }
            #endif
            if profile.profileId != Profiles.mainId {
                Button("Delete…", systemImage: "trash", role: .destructive) { deleting = profile }
            }
        }
        #if !os(tvOS)
        .swipeActions {
            if profile.profileId != Profiles.mainId {
                Button("Delete", systemImage: "trash", role: .destructive) { deleting = profile }
            }
            Button("Rename", systemImage: "pencil") { name = profile.name; renaming = profile }
                .tint(.gray)
            Button("Photo", systemImage: "photo") { choosePhoto(for: profile) }
                .tint(.blue)
        }
        #endif
    }
}

#if os(tvOS)
/// Apple TV: "Who's watching?" when the app opens and there's more than one profile, as on the TV
/// apps people share a living room with.
struct WhoIsWatching: View {
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Profile.createdAt) private var profiles: [Profile]

    var body: some View {
        VStack(spacing: 70) {
            Text("Who's watching?").font(.system(size: 64, weight: .bold))
            HStack(spacing: 60) {
                ForEach(profiles) { profile in
                    Button {
                        ProfileState.shared.switchTo(profile.profileId)
                        dismiss()
                    } label: {
                        VStack(spacing: 24) {
                            ProfileAvatar(profile: profile, size: 220)
                            Text(profile.name).font(.title3.weight(.semibold))
                        }
                        .padding(20)
                    }
                    .buttonStyle(.borderless)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.black.ignoresSafeArea())
    }
}
#endif
