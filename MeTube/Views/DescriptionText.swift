import SwiftUI

/// A playlist's or a mix's description under its name: a few lines, with More to read the rest when
/// there's more than fits. On Apple TV it stays a few lines, so focus goes to the page's buttons.
struct DescriptionText: View {
    let text: String
    var alignment: HorizontalAlignment = .leading
    var lines = 3
    @State private var expanded = false
    @State private var fullHeight: CGFloat = 0
    @State private var shortHeight: CGFloat = 0
    /// More than the few lines hold.
    private var isCut: Bool { fullHeight > shortHeight + 1 }

    private var textAlignment: TextAlignment { alignment == .center ? .center : .leading }

    private func paragraph(_ limit: Int?) -> some View {
        Text(text)
            .font(.subheadline)
            .multilineTextAlignment(textAlignment)
            .lineLimit(limit)
            .fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        VStack(alignment: alignment, spacing: 4) {
            paragraph(expanded ? nil : lines)
                .foregroundStyle(.muted)
                .frame(maxWidth: .infinity, alignment: alignment == .center ? .center : .leading)
                // Measured at the same width: the whole text and the few lines.
                .background(alignment: .top) {
                    ZStack(alignment: .top) {
                        paragraph(nil).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { fullHeight = $0 }
                        paragraph(lines).onGeometryChange(for: CGFloat.self) { $0.size.height } action: { shortHeight = $0 }
                    }
                    .hidden()
                    .accessibilityHidden(true)
                }
            #if !os(tvOS)
            if isCut {
                Button(expanded ? "Less" : "More") {
                    withAnimation(.smooth(duration: 0.25)) { expanded.toggle() }
                }
                .font(.subheadline.weight(.semibold))
                .buttonStyle(.borderless)
                .tint(.primary)
                // VoiceOver reads the whole text already.
                .accessibilityHidden(true)
            }
            #endif
        }
    }
}
