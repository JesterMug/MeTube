#if !os(tvOS)
import SwiftUI

/// YouTube-style keys for the player (Mac and iPad keyboards). One table drives the handler and the
/// help sheet, so they can't drift apart.
enum PlayerShortcut: CaseIterable {
    case playPause, back10, forward10, back5, forward5, slower, faster, previousChapter, nextChapter
    case volumeUp, volumeDown, mute, captions, loop, theatre, fullScreen, pictureInPicture, help

    var keys: String {
        switch self {
        case .playPause: "Space or K"
        case .back10: "J"
        case .forward10: "L"
        case .back5: "←"
        case .forward5: "→"
        case .slower: "<"
        case .faster: ">"
        case .previousChapter: "["
        case .nextChapter: "]"
        case .volumeUp: "↑"
        case .volumeDown: "↓"
        case .mute: "M"
        case .loop: "R"
        case .captions: "C"
        case .theatre: "T"
        case .fullScreen: "F"
        case .pictureInPicture: "I"
        case .help: "?"
        }
    }

    /// Arrow keys go on while they're held.
    var canBeHeld: Bool { [.back5, .forward5, .volumeUp, .volumeDown].contains(self) }
    var isVolume: Bool { self == .volumeUp || self == .volumeDown }

    #if os(macOS)
    var keyCode: CGKeyCode? {
        switch self {
        case .back5: 123
        case .forward5: 124
        case .volumeDown: 125
        case .volumeUp: 126
        default: nil
        }
    }
    #endif

    var title: String {
        switch self {
        case .playPause: "Play or pause"
        case .back10: "Back 10 seconds"
        case .forward10: "Forward 10 seconds"
        case .back5: "Back 5 seconds, or hold to scrub"
        case .forward5: "Forward 5 seconds, or hold to scrub"
        case .slower: "Slower"
        case .faster: "Faster"
        case .previousChapter: "Previous chapter"
        case .nextChapter: "Next chapter"
        case .volumeUp: "Volume up"
        case .volumeDown: "Volume down"
        case .mute: "Mute"
        case .loop: "Loop this video"
        case .captions: "Captions on or off"
        case .theatre: "Theatre mode"
        case .fullScreen: "Full screen"
        case .pictureInPicture: "Picture in Picture"
        case .help: "Show these shortcuts"
        }
    }

    init?(_ press: KeyPress) {
        guard press.modifiers.isDisjoint(with: [.command, .control, .option]) else { return nil }
        switch press.key {
        case .space: self = .playPause
        case .leftArrow: self = .back5
        case .rightArrow: self = .forward5
        case .upArrow: self = .volumeUp
        case .downArrow: self = .volumeDown
        default:
            switch press.characters.lowercased() {
            case "k": self = .playPause
            case "j": self = .back10
            case "l": self = .forward10
            case "<", ",": self = .slower
            case ">", ".": self = .faster
            case "[": self = .previousChapter
            case "]": self = .nextChapter
            case "m": self = .mute
            case "r": self = .loop
            case "c": self = .captions
            case "t": self = .theatre
            case "f": self = .fullScreen
            case "i": self = .pictureInPicture
            case "?", "/": self = .help
            default: return nil
            }
        }
    }
}

/// What the on-screen player registers so keys and menu commands can reach it.
@MainActor
struct PlayerCommands {
    var toggleTheatre: () -> Void = {}
    var toggleFullScreen: () -> Void = {}
    var togglePictureInPicture: () -> Void = {}
    var showShortcuts: () -> Void = {}
}

extension PlaybackSession {
    func perform(_ shortcut: PlayerShortcut) {
        switch shortcut {
        case .playPause: togglePlayPause()
        case .back10: skip(by: -10)
        case .forward10: skip(by: 10)
        case .back5: skip(by: -5)
        case .forward5: skip(by: 5)
        case .slower: changeSpeed(by: -1)
        case .faster: changeSpeed(by: 1)
        case .previousChapter: previousChapter()
        case .nextChapter: nextChapter()
        case .volumeUp: changeVolume(by: 0.1)
        case .volumeDown: changeVolume(by: -0.1)
        case .mute: toggleMute()
        case .loop: loops.toggle()
        case .captions: toggleCaptions()
        case .theatre: commands.toggleTheatre()
        case .fullScreen: commands.toggleFullScreen()
        case .pictureInPicture: commands.togglePictureInPicture()
        case .help: commands.showShortcuts()
        }
    }

    func handle(_ press: KeyPress) -> KeyPress.Result {
        guard let shortcut = PlayerShortcut(press) else { return .ignored }
        switch press.phase {
        case .up: keyUp(shortcut)
        case .repeat: break
        default:
            perform(shortcut)
            keyDown(shortcut)
        }
        return .handled
    }
}

extension EmbeddedPlayback {
    static let speeds = [0.5, 0.75, 1, 1.25, 1.5, 1.75, 2]
    func changeSpeed(by steps: Int) {
        let at = Self.speeds.firstIndex { $0 >= speed - 0.01 } ?? 2
        setSpeed(Self.speeds[min(max(at + steps, 0), Self.speeds.count - 1)])
    }

    /// The keys YouTube's player has something for. The rest are left alone.
    func handle(_ press: KeyPress, fullScreen: (() -> Void)? = nil) -> KeyPress.Result {
        guard let shortcut = PlayerShortcut(press) else { return .ignored }
        let goes = press.phase == .down || (press.phase == .repeat && shortcut.canBeHeld)
        switch shortcut {
        case .playPause: if goes { togglePlayPause() }
        case .back10: if goes { skip(by: -10) }
        case .forward10: if goes { skip(by: 10) }
        case .back5: if goes { skip(by: -5) }
        case .forward5: if goes { skip(by: 5) }
        case .volumeUp: if goes { changeVolume(by: 0.1) }
        case .volumeDown: if goes { changeVolume(by: -0.1) }
        case .slower: if goes { changeSpeed(by: -1) }
        case .faster: if goes { changeSpeed(by: 1) }
        case .captions:
            guard !captions.isEmpty else { return .ignored }
            if goes { toggleCaptions() }
        case .mute: if goes { toggleMute() }
        case .pictureInPicture: if goes { togglePictureInPicture() }
        case .fullScreen:
            if goes { if let fullScreen { fullScreen() } else { commands.toggleFullScreen() } }
        #if os(macOS)
        case .theatre: if goes { commands.toggleTheatre() }
        #endif
        default: return .ignored
        }
        return .handled
    }
}

/// YouTube's player takes the page's keys from the start, as KoTube's does.
struct TakesPlayerKeys: ViewModifier {
    /// Under full screen, which has them meanwhile.
    var isCovered = false
    @FocusState private var focused: Bool

    func body(content: Content) -> some View {
        content
            .focusable()
            .focusEffectDisabled()
            .focused($focused)
            .onAppear {
                #if os(macOS)
                guard !WindowControl.isTyping else { return }
                #endif
                focused = true
            }
            #if os(macOS)
            .keysAfterSearch { if !isCovered { focused = true } }
            .onChange(of: isCovered) { _, covered in if !covered, !WindowControl.isTyping { focused = true } }
            #endif
    }
}

struct ShortcutsSheet: View {
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            List(PlayerShortcut.allCases, id: \.self) { shortcut in
                LabeledContent(shortcut.title) {
                    Text(shortcut.keys).monospaced().foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Keyboard Shortcuts")
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
        #if os(macOS)
        .frame(minWidth: 380, minHeight: 460)
        #endif
    }
}
#endif
