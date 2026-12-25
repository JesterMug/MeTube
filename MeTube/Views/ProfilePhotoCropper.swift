#if !os(tvOS)
import SwiftUI

/// Move and Scale for a profile photo: drag it and pinch (or use the slider) until the part you want
/// is in the circle, as when setting a contact's photo. The photo always covers the circle.
struct ProfilePhotoCropper: View {
    /// The chosen photo, upright, at a size comfortable to move around.
    let image: CGImage
    /// The cropped square as a small JPEG, or nil when cancelled.
    let onDone: (Data?) -> Void
    /// A playlist's cover: the square seen as the cover is, with rounded corners, not a profile's circle.
    var forCover = false

    private var frameShape: AnyShape { forCover ? AnyShape(RoundedRectangle(cornerRadius: Corner.panel, style: .continuous)) : AnyShape(Circle()) }

    @Environment(\.dismiss) private var dismiss
    @State private var zoom: CGFloat = 1
    @State private var offset: CGSize = .zero
    /// Where the photo was when the gesture in progress began.
    @State private var zoomAtStart: CGFloat?
    @State private var offsetAtStart: CGSize?

    private static let side: CGFloat = 280
    private static let maxZoom: CGFloat = 5

    /// Points per pixel with the photo just covering the circle.
    private var fit: CGFloat { Self.side / CGFloat(min(image.width, image.height)) }

    var body: some View {
        NavigationStack {
            VStack(spacing: 28) {
                Spacer(minLength: 0)
                Image(decorative: image, scale: 1)
                    .resizable()
                    .frame(width: CGFloat(image.width) * fit * zoom, height: CGFloat(image.height) * fit * zoom)
                    .offset(offset)
                    .frame(width: Self.side, height: Self.side)
                    .clipShape(frameShape)
                    .overlay { frameShape.stroke(.white.opacity(0.7), lineWidth: 2) }
                    .shadow(color: .black.opacity(0.35), radius: 20, y: 10)
                    .contentShape(Rectangle())
                    .gesture(drag.simultaneously(with: pinch))
                    .accessibilityElement()
                    .accessibilityAddTraits(.isImage)
                    .accessibilityLabel("Photo")
                    .accessibilityValue(placeDescription)
                    .accessibilityHint("Use the actions to move it, and the slider to zoom")
                    .accessibilityAction(named: "Move Left") { nudge(-1, 0) }
                    .accessibilityAction(named: "Move Right") { nudge(1, 0) }
                    .accessibilityAction(named: "Move Up") { nudge(0, -1) }
                    .accessibilityAction(named: "Move Down") { nudge(0, 1) }
                HStack(spacing: 12) {
                    Image(systemName: "minus.magnifyingglass")
                    Slider(value: Binding(get: { zoom }, set: { setZoom($0) }), in: 1...Self.maxZoom)
                        .accessibilityLabel("Zoom")
                    Image(systemName: "plus.magnifyingglass")
                }
                .foregroundStyle(.secondary)
                .frame(maxWidth: 320)
                Text("Drag to move the photo. Pinch or use the slider to zoom.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Spacer(minLength: 0)
            }
            .padding(24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .navigationTitle("Move and Scale")
            #if os(iOS)
            .navigationBarTitleDisplayMode(.inline)
            #endif
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", role: .cancel) { onDone(nil); dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Choose") { onDone(ProfilePhoto.crop(image, to: cropRect)); dismiss() }
                }
            }
        }
        #if os(macOS)
        .frame(minWidth: 420, minHeight: 520)
        #endif
        .interactiveDismissDisabled()
    }

    private var drag: some Gesture {
        DragGesture()
            .onChanged { value in
                let start = offsetAtStart ?? offset
                offsetAtStart = start
                offset = clamped(CGSize(width: start.width + value.translation.width, height: start.height + value.translation.height), zoom: zoom)
            }
            .onEnded { _ in offsetAtStart = nil }
    }

    private var pinch: some Gesture {
        MagnifyGesture()
            .onChanged { value in
                let start = zoomAtStart ?? zoom
                zoomAtStart = start
                setZoom(start * value.magnification)
            }
            .onEnded { _ in zoomAtStart = nil }
    }

    private func setZoom(_ new: CGFloat) {
        zoom = min(max(new, 1), Self.maxZoom)
        offset = clamped(offset, zoom: zoom)
    }

    /// A step for VoiceOver and Switch Control, which can't drag: a tenth of the circle.
    private func nudge(_ x: CGFloat, _ y: CGFloat) {
        let step = Self.side / 10
        let moved = clamped(CGSize(width: offset.width + x * step, height: offset.height + y * step), zoom: zoom)
        let stuck = moved == offset
        offset = moved
        AccessibilityNotification.Announcement(stuck ? "At the edge. Zoom in to move it further." : placeDescription).post()
    }

    /// Where the photo is, as a share of how far it goes each way.
    private var placeDescription: String {
        let limit = clamped(CGSize(width: CGFloat.greatestFiniteMagnitude, height: CGFloat.greatestFiniteMagnitude), zoom: zoom)
        func part(_ value: CGFloat, _ most: CGFloat, _ less: String, _ more: String) -> String? {
            guard most > 0.5, abs(value) > 0.5 else { return nil }
            return "\(Int((abs(value) / most * 100).rounded())) percent \(value < 0 ? less : more)"
        }
        let parts = [part(offset.width, limit.width, "left", "right"), part(offset.height, limit.height, "up", "down")].compactMap(\.self)
        return parts.isEmpty ? "Centred" : parts.joined(separator: ", ")
    }

    /// As far as the photo can move without uncovering any of the circle.
    private func clamped(_ offset: CGSize, zoom: CGFloat) -> CGSize {
        let limitX = max(0, (CGFloat(image.width) * fit * zoom - Self.side) / 2)
        let limitY = max(0, (CGFloat(image.height) * fit * zoom - Self.side) / 2)
        return CGSize(width: min(max(offset.width, -limitX), limitX), height: min(max(offset.height, -limitY), limitY))
    }

    /// The part of the photo inside the frame, in the photo's own pixels.
    private var cropRect: CGRect {
        let pixelsPerPoint = 1 / (fit * zoom)
        let side = Self.side * pixelsPerPoint
        let centreX = CGFloat(image.width) / 2 - offset.width * pixelsPerPoint
        let centreY = CGFloat(image.height) / 2 - offset.height * pixelsPerPoint
        return CGRect(x: centreX - side / 2, y: centreY - side / 2, width: side, height: side)
    }
}
#endif
