#if !os(tvOS)
import PhotosUI
import SwiftUI

/// Choosing a picture for a playlist's cover: Photos, then Move and Scale to pick the square, as a
/// profile's photo is chosen. The square comes back as a small JPEG (`ProfilePhoto.side` across).
struct PlaylistCoverPicking: ViewModifier {
    @Binding var isPicking: Bool
    let onChosen: (Data) -> Void
    @State private var item: PhotosPickerItem?
    @State private var cropping: Picked?

    private struct Picked: Identifiable {
        let id = UUID()
        let image: CGImage
    }

    func body(content: Content) -> some View {
        content
            .photosPicker(isPresented: $isPicking, selection: $item, matching: .images)
            .onChange(of: item) {
                guard let picked = item else { return }
                item = nil
                Task {
                    guard let data = try? await picked.loadTransferable(type: Data.self) else { return }
                    // Decoding a full-size photo is real work: kept off the main thread.
                    guard let image = await Task.detached(priority: .userInitiated, operation: { ProfilePhoto.load(data) }).value else { return }
                    cropping = Picked(image: image)
                }
            }
            .sheet(item: $cropping) { picked in
                ProfilePhotoCropper(image: picked.image, onDone: { cropped in
                    if let cropped { onChosen(cropped) }
                }, forCover: true)
            }
    }
}

extension View {
    func playlistCoverPicking(isPresented: Binding<Bool>, onChosen: @escaping (Data) -> Void) -> some View {
        modifier(PlaylistCoverPicking(isPicking: isPresented, onChosen: onChosen))
    }
}
#endif
