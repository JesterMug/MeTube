#if !os(tvOS)
import SwiftUI

/// The head of a channel's page: its banner fading into the page, and over the foot of it who it is, with Subscribe.
struct ChannelHead: View {
    let page: ChannelPage
    let isCompact: Bool

    private var bannerHeight: CGFloat { isCompact ? 340 : 390 }
    private var avatarSize: CGFloat { isCompact ? 88 : 112 }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            if isCompact {
                HStack(alignment: .bottom) {
                    avatar
                    Spacer(minLength: 12)
                    subscribe
                }
                VStack(alignment: .leading, spacing: 4) {
                    name
                    if let handle = page.handle { Text(handle) }
                    let counts = facts(of: [page.subscriberCount, page.videoCount])
                    if !counts.isEmpty { Text(counts) }
                }
                .font(.subheadline)
                .foregroundStyle(.muted)
            } else {
                HStack(alignment: .bottom, spacing: 22) {
                    avatar
                    VStack(alignment: .leading, spacing: 6) {
                        name
                        Text(facts(of: [page.handle, page.subscriberCount, page.videoCount])).font(.subheadline.weight(.medium)).foregroundStyle(.muted).lineLimit(2).fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.bottom, 6)
                    Spacer(minLength: 12)
                    subscribe.padding(.bottom, 8)
                }
            }
            if let description = page.description, !description.isEmpty {
                ExpandableText(text: RichText.tidied(description), lineLimit: isCompact ? 3 : 2)
                    .foregroundStyle(.muted)
                    .frame(maxWidth: Layout.readableWidth, alignment: .leading)
                    #if os(macOS)
                    .selectableText()
                    #endif
            }
        }
        .padding(.horizontal, Layout.sidePadding)
        // (No banner: no room kept for one, only the bar's.)
        .padding(.top, page.banner == nil ? (isCompact ? 70 : 90) : bannerHeight - avatarSize - (isCompact ? 62 : 74))
        .background(alignment: .top) { ChannelBanner(address: page.banner, height: bannerHeight) }
    }

    private var avatar: some View {
        AvatarView(url: page.avatar, name: page.name, size: avatarSize)
            .overlay { Circle().stroke(.white.opacity(0.2), lineWidth: 4).padding(-2) }
            .shadow(color: .black.opacity(0.4), radius: 20, y: 12)
    }

    private var name: some View {
        Text(page.name)
            #if os(macOS)
            .font(.system(size: 44, weight: .bold)).tracking(-1.2)
            #else
            .font(.largeTitle.weight(.bold)).tracking(-0.8)
            #endif
            .foregroundStyle(Color.primary)  // (Not the first shade of the grey round it.)
            .lineLimit(2)
            .minimumScaleFactor(0.6)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }

    private var subscribe: some View { SubscribeButton(channelId: page.id, name: page.name, avatarURL: page.avatar, isPlain: true) }

    private func facts(of parts: [String?]) -> String { parts.compactMap { $0 }.joined(separator: " · ") }
}

/// Edge to edge, under the sidebar and the bar, and gone by the time the page's words begin. (A fixed frame with the picture over it,
/// so filling it can't widen the page.)
private struct ChannelBanner: View {
    let address: String?
    let height: CGFloat
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        if let url = address.flatMap(URL.init(string:)) {
            Color.clear
                .frame(maxWidth: .infinity)
                .frame(height: height)
                .overlay { RemoteImage(url: url, maxPixels: 2560) { Color.clear }.scaledToFill() }
                // Enough shade at the top for the bar's buttons, and at the foot for the name in the page's own ink.
                .overlay {
                    let shade: Color = scheme == .dark ? .black : .white
                    LinearGradient(stops: [.init(color: shade.opacity(0.5), location: 0), .init(color: .clear, location: 0.3),
                                           .init(color: .clear, location: 0.4), .init(color: shade.opacity(0.55), location: 0.64),
                                           .init(color: shade.opacity(0.8), location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                .clipped()
                #if os(macOS)
                .backgroundExtensionEffect()
                #endif
                .mask { LinearGradient(stops: [.init(color: .black, location: 0.4), .init(color: .black.opacity(0.5), location: 0.7), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom) }
                .accessibilityHidden(true)
        }
    }
}
#endif
