#if os(iOS)
import SwiftUI
import UIKit

/// One quick choice in a held button's menu.
struct HoldChoice {
    let title: String
    let chosen: Bool
    let pick: () -> Void
}

/// A tap does the button's action; held, a menu of choices. Built on UIKit's button so the player knows
/// exactly when the menu opens and closes (SwiftUI's Menu doesn't say). The controls stay up while it's
/// open: hidden under an open menu, the button couldn't be held again.
struct HoldMenuButton<Label: View>: View {
    let title: String
    let choices: () -> [HoldChoice]
    let action: () -> Void
    /// The menu opened (true) or closed (false).
    let onMenu: (Bool) -> Void
    let accessibilityLabel: String
    let accessibilityHint: String
    let label: Label

    init(title: String, choices: @escaping () -> [HoldChoice], action: @escaping () -> Void,
         onMenu: @escaping (Bool) -> Void, accessibilityLabel: String, accessibilityHint: String,
         @ViewBuilder label: () -> Label) {
        self.title = title
        self.choices = choices
        self.action = action
        self.onMenu = onMenu
        self.accessibilityLabel = accessibilityLabel
        self.accessibilityHint = accessibilityHint
        self.label = label()
    }

    @State private var pressed = false

    var body: some View {
        label
            .scaleEffect(pressed ? 0.88 : 1)
            .animation(.spring(duration: 0.25, bounce: 0.4), value: pressed)
            .accessibilityHidden(true)
            .overlay {
                HoldMenuTarget(title: title, choices: choices, action: action, onMenu: onMenu,
                               onPress: { pressed = $0 },
                               accessibilityLabel: accessibilityLabel, accessibilityHint: accessibilityHint)
            }
    }
}

private struct HoldMenuTarget: UIViewRepresentable {
    let title: String
    let choices: () -> [HoldChoice]
    let action: () -> Void
    let onMenu: (Bool) -> Void
    let onPress: (Bool) -> Void
    let accessibilityLabel: String
    let accessibilityHint: String

    func makeUIView(context: Context) -> HoldMenuUIButton {
        let button = HoldMenuUIButton(type: .custom)
        button.preferredMenuElementOrder = .fixed  // Auto first, opening up or down
        button.addAction(UIAction { [weak button] _ in button?.handlers.action() }, for: .primaryActionTriggered)
        // Built when it opens, so the tick is always on what's playing now.
        button.menu = UIMenu(children: [UIDeferredMenuElement.uncached { [weak button] completion in
            guard let button else { return completion([]) }
            let handlers = button.handlers
            completion([UIMenu(title: handlers.title, options: .displayInline, children: handlers.choices().map { choice in
                UIAction(title: choice.title, state: choice.chosen ? .on : .off) { _ in choice.pick() }
            })])
        }])
        update(button)
        return button
    }

    func updateUIView(_ button: HoldMenuUIButton, context: Context) { update(button) }

    private func update(_ button: HoldMenuUIButton) {
        button.handlers = .init(title: title, choices: choices, action: action, onMenu: onMenu, onPress: onPress)
        button.accessibilityLabel = accessibilityLabel
        button.accessibilityHint = accessibilityHint
    }
}

final class HoldMenuUIButton: UIButton {
    struct Handlers {
        var title = ""
        var choices: () -> [HoldChoice] = { [] }
        var action: () -> Void = {}
        var onMenu: (Bool) -> Void = { _ in }
        var onPress: (Bool) -> Void = { _ in }
    }
    var handlers = Handlers()

    override var isHighlighted: Bool {
        didSet { if isHighlighted != oldValue { handlers.onPress(isHighlighted) } }
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         willDisplayMenuFor configuration: UIContextMenuConfiguration,
                                         animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willDisplayMenuFor: configuration, animator: animator)
        handlers.onMenu(true)
        #if DEBUG
        NSLog("[choices] open")
        #endif
    }

    override func contextMenuInteraction(_ interaction: UIContextMenuInteraction,
                                         willEndFor configuration: UIContextMenuConfiguration,
                                         animator: (any UIContextMenuInteractionAnimating)?) {
        super.contextMenuInteraction(interaction, willEndFor: configuration, animator: animator)
        handlers.onMenu(false)
        #if DEBUG
        NSLog("[choices] closed")
        #endif
    }
}
#endif
