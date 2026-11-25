import SwiftUI

/// Press feedback for controls that don't draw their own glass: a quick spring squash on touch-down
/// and a bouncy release, so every tap has a physical response.
struct BouncyPressStyle: ButtonStyle {
    var squash: CGFloat = 0.88

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? squash : 1)
            .brightness(configuration.isPressed ? 0.08 : 0)
            .animation(.spring(response: 0.26, dampingFraction: 0.5), value: configuration.isPressed)
    }
}

extension ButtonStyle where Self == BouncyPressStyle {
    /// Spring press feedback (see `BouncyPressStyle`).
    static var bouncy: BouncyPressStyle { BouncyPressStyle() }
}

extension Animation {
    /// The spring used when a control changes state (subscribe, download, captions on…): it overshoots a
    /// little and settles, which is what makes glass look like it's flowing into its new shape.
    static var morph: Animation { .bouncy(duration: 0.5, extraBounce: 0.12) }
}

extension View {
    /// A capsule of interactive Liquid Glass (it squashes and shimmers under your finger), optionally
    /// tinted. Because it is one glass shape whose tint and width change with state, a state change
    /// morphs instead of swapping.
    /// A button label at its natural width on one line: rows of buttons never squeeze a label into
    /// "Shu / ffle". When a row runs out of room, its layout should change instead (see `ViewThatFits`).
    func noSquish() -> some View {
        lineLimit(1).fixedSize(horizontal: true, vertical: false)
    }

    func glassCapsule(tint: Color? = nil, interactive: Bool = true) -> some View {
        glassEffect(glassStyle(tint: tint, interactive: interactive), in: .capsule)
    }

    private func glassStyle(tint: Color?, interactive: Bool) -> Glass {
        var glass = Glass.regular
        if let tint { glass = glass.tint(tint) }
        return interactive ? glass.interactive() : glass
    }
}
