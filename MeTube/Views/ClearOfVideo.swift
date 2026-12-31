import SwiftUI

/// A page's own sheets and questions wait until no video page is over it (iPhone).
///
/// The video page is shown over the whole app. Anything a page under it wants to show meanwhile (a link's Pick for Me,
/// sharing that failed, a question asked just as the video shrinks away) made the system put the video page away to make
/// room. At best the video you were watching closed. At worst the thumbnail or small player it shrinks back into wasn't on
/// the screen at that moment, and the app stopped: "Cannot morph from a view that is not in the hierarchy."
extension Binding where Value == Bool {
    @MainActor func clearOfVideo() -> Binding<Bool> {
        #if os(iOS)
        Binding(get: { wrappedValue && !NowPlaying.shared.playerCoverShown }, set: { wrappedValue = $0 })
        #else
        self
        #endif
    }
}

extension Binding {
    @MainActor func clearOfVideo<Item>() -> Binding<Item?> where Value == Item? {
        #if os(iOS)
        // (What's asked for is looked at first: only a page with something to show follows the video page.)
        Binding(get: { wrappedValue.flatMap { NowPlaying.shared.playerCoverShown ? nil : $0 } }, set: { wrappedValue = $0 })
        #else
        self
        #endif
    }
}
