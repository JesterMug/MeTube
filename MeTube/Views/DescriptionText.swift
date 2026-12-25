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
    #if os(tvOS)
    @State private var readingAll = false
    #endif
    /// More than the few lines hold.
    private var isCut: Bool { fullHeight > shortHeight + 1 }

    private var textAlignment: TextAlignment { alignment == .center ? .center : .leading }

    private func paragraph(_ limit: Int?) -> some View {
        Text(text)
            #if os(tvOS)
            .font(.body)
            #else
            .font(.subheadline)
            #endif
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
            #if os(tvOS)
            if isCut {
                Button("More") { readingAll = true }
                    .font(.subheadline.weight(.semibold))
                    .accessibilityHidden(true)
                    .fullScreenCover(isPresented: $readingAll) { TVReadingPage(text: text) }
            }
            #else
            if isCut {
                Button(expanded ? "Less" : "More") {
                    withAnimation(.press) { expanded.toggle() }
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

#if os(tvOS)
/// A long text over the whole screen. Each paragraph takes focus, so the remote scrolls through it.
struct TVReadingPage: View {
    let text: String

    private var paragraphs: [String] {
        text.components(separatedBy: .newlines).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                ForEach(Array(paragraphs.enumerated()), id: \.offset) { _, paragraph in Paragraph(text: paragraph) }
            }
            .frame(maxWidth: 1200)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 80)
        }
        .background(.ultraThickMaterial)
    }

    private struct Paragraph: View {
        let text: String
        @FocusState private var focused: Bool

        var body: some View {
            Text(text)
                .font(.body)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(20)
                .background(.quaternary.opacity(focused ? 0.8 : 0), in: .rect(cornerRadius: Corner.card, style: .continuous))
                .focusable()
                .focused($focused)
        }
    }
}
#endif
