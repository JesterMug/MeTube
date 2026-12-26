import SwiftUI

/// A page with nothing in it yet: what goes there, and a way to it where there is one. On the page's own light, with its
/// symbol in a quiet circle.
struct EmptyPage<Actions: View>: View {
    let title: String
    let symbol: String
    let message: String
    @ViewBuilder let actions: Actions

    init(_ title: String, symbol: String, _ message: String, @ViewBuilder actions: () -> Actions = { EmptyView() }) {
        self.title = title
        self.symbol = symbol
        self.message = message
        self.actions = actions()
    }

    var body: some View {
        #if os(tvOS)
        VStack(spacing: 18) {
            Image(systemName: symbol)
                .font(.system(size: 62, weight: .medium))
                .frame(width: 156, height: 156)
                .background(.white.opacity(0.12), in: .circle)
                .padding(.bottom, 16)
                .accessibilityHidden(true)
            Text(title).tvFont(60, weight: .bold, like: .title2, most: 1.3).tracking(-1.4).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
            Text(message).font(.callout).foregroundStyle(.muted).multilineTextAlignment(.center).frame(maxWidth: 960)
            HStack(spacing: 24) { actions }.padding(.top, 26)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #else
        VStack(spacing: 9) {
            Image(systemName: symbol)
                .font(.system(size: 28, weight: .medium))
                .frame(width: 74, height: 74)
                .background(.primary.opacity(0.1), in: .circle)
                .padding(.bottom, 8)
                .accessibilityHidden(true)
            Text(title).font(.title3.weight(.bold)).tracking(-0.3).multilineTextAlignment(.center).accessibilityAddTraits(.isHeader)
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.muted)
                .multilineTextAlignment(.center)
                .frame(maxWidth: 320)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) { actions }.padding(.top, 10)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        #endif
    }
}

/// To Search, with the field ready.
struct FindSomethingButton: View {
    var title = "Find Something"
    var body: some View {
        Button { DeepLinkRouter.shared.open(.search("")) } label: { Text(title).lineLimit(1).minimumScaleFactor(0.7) }.actionButtonStyle(prominent: .metubeRed)
    }
}
