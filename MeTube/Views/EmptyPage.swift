import SwiftUI

/// A page with nothing in it yet: what goes there, and a way to it where there is one. On the page's own light, with its
/// symbol in a quiet circle (Apple TV has the system's).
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
        ContentUnavailableView { Label(title, systemImage: symbol) } description: { Text(message) } actions: { actions }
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
        Button(title) { DeepLinkRouter.shared.open(.search("")) }.actionButtonStyle(prominent: .metubeRed)
    }
}
