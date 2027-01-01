import SwiftData
import SwiftUI

/// Shown once, on first launch: what KoTube is (icon, large title, a few features with symbols, one
/// prominent Continue). After an update that
/// brings something new, the same screen says what's new instead (`kind: .whatsNew`).
struct WelcomeView: View {
    enum Kind: Identifiable { case welcome, whatsNew; var id: Self { self } }
    var kind: Kind = .welcome
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Environment(AppState.self) private var appState
    @State private var appeared = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    /// When What's New opened (or was last asked to be read), and whether it's being asked now.
    @State private var openedAt = Date.now
    @State private var tooFast = false
    /// What iCloud has brought back so far, on a new device (see `LibraryCount`).
    @State private var found = LibraryCount()
    /// The welcome's second step: your library (see `WelcomeLibraryStep`).
    @State private var onLibrary = false
    #if os(tvOS)
    @FocusState private var continueFocused: Bool
    #endif

    private struct Feature: Identifiable {
        let symbol: String
        let color: Color
        let title: String
        let detail: String
        /// The version that brought it (What's New only): someone who has seen that version's list
        /// isn't told again.
        var since = ""
        var id: String { title }
    }

    private var title: String {
        guard kind == .welcome else { return "What's New in KoTube" }
        return found.isEmpty ? "Welcome to KoTube" : "Welcome Back to KoTube"
    }


    /// Everything added since 0.2.0, each with the version that brought it, newest first. The screen
    /// shows only what's newer than the last list this person saw.
    private static var everythingNew: [Feature] {
        var list = [
            Feature(symbol: "forward.end.fill", color: .metubeRed, title: "Autoplay that moves on",
                    detail: "What plays next is chosen by what you watch, like and have saved, and never the same song again from another channel.",
                    since: "0.30.7"),
            Feature(symbol: "paintpalette.fill", color: .blue, title: "Your colour, your app",
                    detail: "The colour you pick for your profile is the app's colour too.",
                    since: "0.30.7"),
            Feature(symbol: "sparkles.rectangle.stack.fill", color: .orange, title: "Top Picks tuned to you",
                    detail: "Your likes count now, and clickbait from outside your channels stays out.",
                    since: "0.30.6"),
            Feature(symbol: "play.rectangle.on.rectangle.fill", color: Color(red: 0.2, green: 0.8, blue: 0.5), title: "A Recap you can watch",
                    detail: "Videos play in a small picture as their cards go by, and each card keeps its own time.",
                    since: "0.30.6"),
            Feature(symbol: "link", color: .blue, title: "Descriptions you can tap",
                    detail: "Links, @channels, hashtags and timestamps in a description all work.",
                    since: "0.30.6"),
            Feature(symbol: "clock.fill", color: .indigo, title: "Playlists show how long they run",
                    detail: "Every playlist has its total, imported ones too.",
                    since: "0.30.6"),
            Feature(symbol: "person.crop.circle.badge.questionmark.fill", color: Color(red: 0.95, green: 0.35, blue: 0.65), title: "A Recap personality that's really you",
                    detail: "Thirty personalities, from what you watch as well as how. Tap yours to see exactly why.",
                    since: "0.30.6"),
            Feature(symbol: "magnifyingglass.circle.fill", color: .blue, title: "KoTube in Spotlight and Siri",
                    detail: "Your playlists, channels and videos turn up in Spotlight, and Siri knows which video, channel or playlist is on screen.",
                    since: "0.30.6"),
            Feature(symbol: "wand.and.stars", color: .purple, title: "Pick for Me that listens",
                    detail: "Say what you're in the mood for and it looks through everything you've saved, and tells you when nothing fits.",
                    since: "0.30.6"),
            Feature(symbol: "leaf.fill", color: .green, title: "Cooler and smoother",
                    detail: "Lighter on the battery while a video plays, and steadier scrolling through History and Home.",
                    since: "0.30.6"),
            Feature(symbol: "square.and.arrow.down.fill", color: .orange, title: "Imports you can follow",
                    detail: "Importing from YouTube shows how far along it is, and the app stays usable throughout.",
                    since: "0.30.6"),
            Feature(symbol: "line.3.horizontal.decrease.circle.fill", color: .teal, title: "A tidier Search",
                    detail: "Filters float over the results and step aside as you scroll, and topics no longer mix unrelated channels in.",
                    since: "0.30.6"),
            Feature(symbol: "list.and.film", color: .metubeRed, title: "Playlists that play like playlists",
                    detail: "Start from any video and the rest follow, with the list and your place in it on the watch page. Shuffle and repeat too.",
                    since: "0.3.5"),
            Feature(symbol: "person.2.fill", color: .green, title: "Shared playlists",
                    detail: "Share a playlist and keep it together: invite people with a link, and everyone sees videos as they're added.",
                    since: "0.3.5"),
            Feature(symbol: "music.note.list", color: Color(red: 0.98, green: 0.3, blue: 0.4), title: "Continue Listening, and Found on Apple Music",
                    detail: "The music you played lately has its own row on Home, and a song's page links to the same song in Apple Music.",
                    since: "0.3.5"),
            Feature(symbol: "arrow.counterclockwise.circle.fill", color: .blue, title: "Replay, and a clearer History",
                    detail: "A finished video offers Replay, History says which videos you left unfinished, and every list can be searched.",
                    since: "0.3.5"),
            Feature(symbol: "mic.fill", color: .purple, title: "More to ask Siri",
                    detail: "Play a playlist, open a channel, save or like what's playing, or ask how much you've watched this week.",
                    since: "0.3.5"),
            Feature(symbol: "rectangle.3.group.fill", color: .teal, title: "New widgets",
                    detail: "Top Picks, New from Your Channels and your Recap join Continue Watching and Watch Later, all redesigned around the artwork.",
                    since: "0.3.4"),
            Feature(symbol: "music.note", color: Color(red: 0.2, green: 0.8, blue: 0.5), title: "A Recap that knows its music",
                    detail: "Music and podcasts have their own cards, each card plays the sound of what it's about, and there are fifteen personalities to land on.",
                    since: "0.3.4"),
            Feature(symbol: "person.crop.circle.badge.checkmark", color: Color(red: 0.25, green: 0.55, blue: 1), title: "Your profile, your picture",
                    detail: "Give your profile a name, and move and scale its photo. It follows you to every device.",
                    since: "0.3.4"),
            Feature(symbol: "sparkles.rectangle.stack.fill", color: .orange, title: "Top Picks for You",
                    detail: "A row of picks on Home, from your channels and beyond them.",
                    since: "0.3.3"),
            Feature(symbol: "sparkles", color: Color(red: 0.95, green: 0.35, blue: 0.65), title: "Your Recap",
                    detail: "Your year and every month, told in cards: top channels, favourite videos and your viewing personality.",
                    since: "0.3.0"),
            Feature(symbol: "person.2.crop.square.stack.fill", color: Color(red: 0.25, green: 0.55, blue: 1), title: "Profiles",
                    detail: "Everyone at home gets their own subscriptions, history, playlists and recommendations.",
                    since: "0.3.0"),
            Feature(symbol: "square.grid.2x2.fill", color: .orange, title: "Browse",
                    detail: "Topics from what you watch, on the Search page before you search.",
                    since: "0.3.0"),
            Feature(symbol: "wand.and.sparkles", color: .purple, title: "A smarter library",
                    detail: "Find something you watched by describing it, and let Pick for Me choose from Watch Later.",
                    since: "0.3.0"),
            Feature(symbol: "moon.zzz.fill", color: .indigo, title: "Audio Only and a sleep timer",
                    detail: "Listen without the picture, and let a video fade out when it's time to stop.",
                    since: "0.3.0"),
        ]
        #if !os(tvOS)
        list.insert(Feature(symbol: "forward.end.circle.fill", color: .orange, title: "Next, in the player",
                            detail: "Skip to what's coming up, whether it's queued, in a playlist or Autoplay's pick.",
                            since: "0.30.7"), at: 1)
        #endif
        #if os(iOS)
        list.insert(Feature(symbol: "hand.tap.fill", color: .teal, title: "Hold a video to see it in full",
                            detail: "The whole title, the channel, and why it was picked for you.",
                            since: "0.30.6"), at: 1)
        #endif
        #if !os(tvOS)
        list.insert(Feature(symbol: "music.note", color: Color(red: 0.98, green: 0.3, blue: 0.4), title: "Music as audio",
                            detail: "Download a song as sound alone at its best quality, and Audio Only now plays the best audio too.",
                            since: "0.30.6"), at: 4)
        list.insert(Feature(symbol: "arrow.counterclockwise.circle.fill", color: .purple, title: "Start afresh",
                            detail: "Settings can write your Recap again, or empty a profile and keep its name and picture.",
                            since: "0.30.6"), at: 5)
        list.append(Feature(symbol: "arrow.triangle.2.circlepath", color: .green, title: "Stay in sync with YouTube",
                            detail: "Import from Google Takeout again to catch up, Music Library included, and back up your whole library.",
                            since: "0.3.0"))
        list.append(Feature(symbol: "bell.badge.fill", color: .metubeRed, title: "New-video notifications",
                            detail: "Turn on the bell for a channel to hear when it posts.",
                            since: "0.3.0"))
        #else
        // Widgets, photo editing, Continue Listening and the Apple Music link aren't on Apple TV.
        list.removeAll { $0.title == "New widgets" || $0.title.hasPrefix("Continue Listening") || $0.title.hasPrefix("Replay") }
        // Nor are Spotlight, describing a mood, or importing.
        list.removeAll { $0.title.hasPrefix("KoTube in Spotlight") || $0.title.hasPrefix("Pick for Me that") || $0.title.hasPrefix("Imports you") }
        if let index = list.firstIndex(where: { $0.title == "Shared playlists" }) {
            list[index] = Feature(symbol: "person.2.fill", color: .green, title: "Shared playlists",
                                  detail: "Playlists you share from iPhone, iPad or Mac, and ones shared with you, play here too.", since: "0.3.5")
        }
        if let index = list.firstIndex(where: { $0.title.hasPrefix("Playlists that play") }) {
            list[index] = Feature(symbol: "list.and.film", color: .metubeRed, title: list[index].title,
                                  detail: "Start from any video in a playlist and the rest follow, in order.", since: "0.3.5")
        }
        #endif
        list.insert(contentsOf: newest, at: 0)
        return list
    }

    /// 0.40.0, at most six on each device (the screen shows no more).
    private static var newest: [Feature] {
        var list: [Feature] = []
        #if os(iOS)
        list.append(Feature(symbol: "list.bullet.rectangle.portrait.fill", color: .metubeRed, title: "Playlists you can arrange",
                            detail: "Swipe a video to remove it, move it to the top or play it next, or tap Edit to drag videos into order.",
                            since: "0.40.0"))
        list.append(Feature(symbol: "chart.bar.fill", color: .cyan, title: "Your week in History",
                            detail: "See how long you've watched this week, day by day, and swipe away anything you'd rather forget.",
                            since: "0.40.0"))
        list.append(Feature(symbol: "sparkles", color: .orange, title: "Your year at a glance",
                            detail: "Recap shows your year, then each month and the channel you watched most. What you watched on YouTube before KoTube counts too.",
                            since: "0.40.0"))
        #endif
        #if os(macOS)
        list.append(Feature(symbol: "play.rectangle.fill", color: .metubeRed, title: "Pick up where you left off",
                            detail: "The video you started last is at the top of Home, with new uploads from your channels just below.",
                            since: "0.40.0"))
        list.append(Feature(symbol: "list.bullet.rectangle.portrait.fill", color: .orange, title: "Playlists as a list",
                            detail: "Drag videos into the order you want, or sort them by title, channel, length or date added.",
                            since: "0.40.0"))
        list.append(Feature(symbol: "sparkles", color: .purple, title: "Your week and your year",
                            detail: "History shows this week's watching and what you left unfinished. Recap shows a year at a time, month by month.",
                            since: "0.40.0"))
        #endif
        #if os(tvOS)
        list.append(Feature(symbol: "sidebar.left", color: .metubeRed, title: "A new look on Apple TV",
                            detail: "Press left to open the sidebar: who's watching is at the top, and each part of your library is a click away.",
                            since: "0.40.0"))
        list.append(Feature(symbol: "sparkles", color: .orange, title: "A fuller Recap",
                            detail: "What you watched on YouTube before KoTube now counts, timed from each video's length.",
                            since: "0.40.0"))
        #endif
        list.append(Feature(symbol: "magnifyingglass", color: .indigo, title: "Search for channels and playlists",
                            detail: "Choose Videos, Channels or Playlists for your results, and add a playlist you find to your library.",
                            since: "0.40.0"))
        #if os(iOS)
        let quality = "Choose a quality in the player and the video plays at it. Auto says when it's holding back, as in Low Power Mode."
        #else
        let quality = "Choose a quality in the player and the video plays at it all the way through."
        #endif
        list.append(Feature(symbol: "4k.tv.fill", color: .blue, title: "The quality you pick stays", detail: quality, since: "0.40.0"))
        list.append(Feature(symbol: "lock.icloud.fill", color: .green, title: "Private in iCloud",
                            detail: "Your library's titles, channels and names are end-to-end encrypted in iCloud. Encrypted DNS is in Settings too.",
                            since: "0.40.0"))
        #if os(tvOS)
        let music = "After a song, Up Next is that song's radio: no live takes, covers or repeats."
        #else
        let music = "After a song comes its radio, and Audio Only carries on."
        #endif
        #if os(tvOS)
        let mixes = "A second mix in another mood, beside the first in Top Picks."
        #else
        let mixes = "Your mixes are in Continue Listening, with a second in another mood. Remove any song you don't want."
        #endif
        var newest = [
            Feature(symbol: "checkmark.circle.fill", color: .green, title: "Mark as Watched",
                    detail: "Hold a video in Continue Watching to mark it watched.", since: "0.42.0"),
            Feature(symbol: "square.stack.fill", color: .pink, title: "Two mixes for the moment", detail: mixes, since: "0.42.0"),
            Feature(symbol: "leaf.fill", color: .mint, title: "Steadier and lighter",
                    detail: "Many fixes for playback, syncing and Apple TV.", since: "0.42.0"),
            Feature(symbol: "clock.arrow.circlepath", color: .teal, title: "History, day by day",
                    detail: "A video watched on several days is under each, with the time you spent.", since: "0.42.0"),
            Feature(symbol: "photo.on.rectangle.angled", color: .mint, title: "GIFs in comments",
                    detail: "GIFs and pictures posted in comments now show.", since: "0.42.0"),
            Feature(symbol: "music.quarternote.3", color: Color(red: 0.98, green: 0.3, blue: 0.4), title: "Up Next knows music", detail: music, since: "0.41.0"),
            Feature(symbol: "square.stack.fill", color: .pink, title: "A mix for the moment",
                    detail: "Songs for the time of day and your mood.", since: "0.41.0"),
        ]
        newest.insert(Feature(symbol: "slider.horizontal.3", color: .orange, title: "Your quality stays",
                              detail: "Pick a quality once and the next videos play at it too. Pick Auto to go back.", since: "0.43.1"), at: 0)
        #if !os(tvOS)
        newest.insert(Feature(symbol: "antenna.radiowaves.left.and.right", color: .green, title: "Data Saver your way",
                              detail: "Choose the highest quality it plays, and whether comments wait until you open them.",
                              since: "0.43.2"), at: 0)
        newest.insert(Feature(symbol: "wifi.slash", color: .indigo, title: "Ready offline",
                              detail: "With no connection, Home shows what you've downloaded. Videos and music each open to a page with Play and Shuffle.",
                              since: "0.43.2"), at: 1)
        #endif
        #if os(macOS)
        newest.insert(Feature(symbol: "sidebar.left", color: .blue, title: "A sidebar that floats",
                              detail: "Open it over theatre without leaving it. Click the tab you're on to go back to its start.",
                              since: "0.43.1"), at: 1)
        #endif
        #if !os(tvOS)
        newest.insert(Feature(symbol: "music.note.house.fill", color: .pink, title: "Your Apple Music in mixes",
                              detail: "With your Apple Music library on, mixes bring in songs you love there, and what you play most counts.",
                              since: "0.43.0"), at: 0)
        newest.insert(Feature(symbol: "arrow.down.circle.fill", color: .blue, title: "Downloads, sorted",
                              detail: "Videos and music each have their own section. Swipe left on one to delete it.",
                              since: "0.43.0"), at: 1)
        newest.insert(Feature(symbol: "text.bubble.fill", color: .orange, title: "Comments offline",
                              detail: "Downloads keep the top comments and replies, to read without a connection.", since: "0.42.1"), at: 0)
        newest.insert(Feature(symbol: "plus.forwardslash.minus", color: .purple, title: "More or less, your call",
                              detail: "See what you asked more or less of in What KoTube Knows, and remove any.", since: "0.42.0"), at: 3)
        if AppleIntelligence.isReady {
            newest.append(Feature(symbol: "person.crop.circle.badge.checkmark", color: .purple, title: "Made for you",
                                  detail: "KoTube learns what you like. See what it knows, and ask for more or less.", since: "0.41.0"))
            newest.append(Feature(symbol: "wand.and.stars", color: .indigo, title: "Pick for Me understands you",
                                  detail: "Ask for a mood or a subject: picks go by what a video is.", since: "0.41.0"))
            newest.append(Feature(symbol: "sparkles", color: .orange, title: "What you were into",
                                  detail: "Recap shows the subjects of your year.", since: "0.41.0"))
        }
        #endif
        #if !os(tvOS)
        newest += [
            Feature(symbol: "appletv.fill", color: .blue, title: "Continue from Apple TV",
                    detail: "Carry on with what's playing on your Apple TV, from the same moment.", since: "0.41.0"),
            Feature(symbol: "arrow.down.circle.fill", color: .green, title: "Smaller downloads, Data Saver",
                    detail: "Downloads take less space at the same quality, and Data Saver cuts data away from Wi-Fi.", since: "0.41.0"),
            Feature(symbol: "clock.badge.exclamationmark.fill", color: .orange, title: "Time Sensitive alerts",
                    detail: "Choose the channels whose new videos can break through a Focus.", since: "0.41.0"),
        ]
        #else
        newest.append(Feature(symbol: "iphone", color: .blue, title: "Continue on iPhone",
                              detail: "What's playing here can carry on on your iPhone, iPad or Mac.", since: "0.41.0"))
        #endif
        newest.insert(contentsOf: inThisUpdate, at: 0)
        list.insert(contentsOf: newest, at: 0)
        return list
    }

    private static var inThisUpdate: [Feature] {
        var brought = [
            Feature(symbol: "bolt.fill", color: .green, title: "Quick with a big library",
                    detail: "Home and History open sooner, however much you've watched.", since: "0.44.0"),
        ]
        #if os(tvOS)
        brought.append(Feature(symbol: "text.alignleft", color: .blue, title: "The whole description",
                               detail: "Open a long description to read all of it, on videos, playlists and mixes.", since: "0.44.0"))
        #else
        brought.insert(Feature(symbol: "list.bullet", color: .orange, title: "Everything that's up next",
                               detail: "Scroll through your whole queue or playlist while it plays.", since: "0.44.0"), at: 0)
        brought.append(Feature(symbol: "bell.badge.fill", color: .metubeRed, title: "Alerts on the devices you choose",
                               detail: "Turn new video alerts off on the ones that should stay quiet.", since: "0.44.0"))
        #endif
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad {
            brought.insert(Feature(symbol: "sidebar.left", color: .blue, title: "Your library in the sidebar",
                                   detail: "Playlists and channels are a tap away, from any page.", since: "0.44.0"), at: 0)
        }
        #endif
        return finding + steadier + withCloud + forFocus + withSiri + brought
    }

    private static var finding: [Feature] {
        #if !os(tvOS)
        var new = [
            Feature(symbol: "wand.and.sparkles", color: .metubeRed, title: "A whole new design",
                    detail: "Every page is redrawn, and takes its colours from what's on it. Flick through what you've started on Home, turn the dial in Watch Later to play what fits your time, and see your week in History.", since: "0.46.4"),
            Feature(symbol: "photo.stack.fill", color: .pink, title: "Covers ready to use",
                    detail: "Pick one of KoTube's pictures for a playlist, or a picture from its videos.", since: "0.46.4"),
        ]
        #else
        var new = [
            Feature(symbol: "wand.and.sparkles", color: .metubeRed, title: "A whole new design",
                    detail: "Home fills the screen with the video you're on, and every page takes its colours from what you move to. Turn the dial in Watch Later to play what fits your time.", since: "0.46.4"),
            Feature(symbol: "hand.thumbsup.fill", color: .blue, title: "Like it while you watch",
                    detail: "Like, Watch Later and Subscribe are in the player. Swipe down for Up Next, chapters and comments.", since: "0.46.4"),
            Feature(symbol: "photo.stack.fill", color: .orange, title: "Covers ready to use",
                    detail: "Pick one of KoTube's pictures for a playlist.", since: "0.46.4"),
        ]
        #endif
        #if os(iOS)
        new.insert(Feature(symbol: "list.bullet.rectangle.fill", color: .orange, title: "Playlists, close at hand",
                           detail: "Library shows the ones you added to last. Press Playlists to see them all, or to search them.", since: "0.46.5"), at: 0)
        #elseif os(macOS)
        new.append(Feature(symbol: "magnifyingglass", color: .blue, title: "Search from any page",
                           detail: "Go to a page, find something in your library or search YouTube. Press ⌘F, or ⌘K to look everywhere.", since: "0.46.4"))
        #endif
        return new
    }

    private static var steadier: [Feature] {
        var new = [Feature(symbol: "play.circle.fill", color: .blue, title: "Videos keep going",
                           detail: "When a stream drops, KoTube picks it up where you were.", since: "0.46.3")]
        #if os(tvOS)
        new.append(Feature(symbol: "textformat.size", color: .teal, title: "Easier to read and reach",
                           detail: "Clearer buttons and headings. Subscribe and Playlist Options are easy to get to.", since: "0.46.3"))
        new.append(Feature(symbol: "accessibility.fill", color: .blue, title: "Text as large as you like",
                           detail: "KoTube follows Text Size in your Apple TV's Accessibility settings, and makes room for the words.", since: "0.46.3"))
        #else
        new.append(Feature(symbol: "textformat.size", color: .teal, title: "Easier to read",
                           detail: "Clearer buttons and headings, in every profile colour.", since: "0.46.3"))
        #endif
        #if os(iOS)
        if UIDevice.current.userInterfaceIdiom == .pad {
            new.append(Feature(symbol: "menubar.rectangle", color: .indigo, title: "A menu bar on iPad",
                               detail: "Swipe down from the top to go anywhere or control what's playing. The keyboard shortcuts are there too.", since: "0.46.3"))
        }
        #endif
        return new
    }

    private static var withCloud: [Feature] {
        var new = [Feature(symbol: "icloud.and.arrow.down.fill", color: .blue, title: "Your library, back from iCloud",
                           detail: "On a new device, watch your channels, playlists and history come back. Settings › iCloud shows how syncing is going.", since: "0.46.2")]
        #if !os(tvOS)
        new.append(Feature(symbol: "photo.on.rectangle.angled", color: .orange, title: "Covers of your own",
                           detail: "Choose a picture for any playlist's cover. Shared playlists have descriptions and covers too.", since: "0.46.2"))
        #endif
        new.append(Feature(symbol: "leaf.fill", color: .green, title: "Easy on your battery",
                           detail: "KoTube rests when you're not using it, so your device stays cool. A paused video uses next to nothing.", since: "0.46.2"))
        return new
    }

    private static var forFocus: [Feature] {
        var new: [Feature] = []
        #if os(iOS) || os(macOS)
        new.append(Feature(symbol: "moon.fill", color: .indigo, title: "A KoTube for each Focus",
                           detail: "In a Focus’s settings, add a KoTube filter. Choose a profile, and turn Shorts or Autoplay off.", since: "0.46.1"))
        #endif
        #if os(iOS)
        new.append(Feature(symbol: "moon.zzz.fill", color: .metubeRed, title: "Sleep timer at a glance",
                           detail: "The countdown shows on the Lock Screen, with more time a tap away.", since: "0.46.1"))
        #endif
        return new
    }

    /// What Siri can do with KoTube, by what each device's Siri has.
    private static var withSiri: [Feature] {
        var siri: [Feature] = []
        #if os(iOS) || os(tvOS)
        if #available(iOS 27.3, tvOS 27.3, *) {
            siri.append(Feature(symbol: "waveform", color: .purple, title: "Ask Siri to play",
                                detail: "Ask for a video, the latest from a channel, or just something to watch.", since: "0.46.0"))
        }
        #endif
        #if os(iOS) || os(macOS)
        siri.append(Feature(symbol: "music.note", color: .pink, title: "Music by asking",
                            detail: "Ask Siri for a song or a playlist. Songs play as sound alone.", since: "0.46.0"))
        if #available(iOS 27.3, macOS 27.3, *) {
            siri += [
                Feature(symbol: "sparkles", color: .indigo, title: "Siri does more here",
                        detail: "Queue a video, jump to a chapter, save, like or download a whole playlist, just by asking.", since: "0.46.0"),
                Feature(symbol: "hand.point.up.left.fill", color: .orange, title: "The one on screen",
                        detail: "Say “add the second one to Watch Later” about the videos you can see.", since: "0.46.0"),
                Feature(symbol: "rectangle.on.rectangle.angled", color: .teal, title: "Answers you can tap",
                        detail: "Siri shows what’s playing, what’s next and your sleep timer, with buttons. Ask it to undo a change.", since: "0.46.0"),
            ]
        }
        #endif
        #if os(iOS)
        // Visual Intelligence is on the devices Apple Intelligence is on.
        if AppleIntelligence.isReady {
            siri.append(Feature(symbol: "camera.viewfinder", color: .green, title: "Look it up with the camera",
                                detail: "Visual Intelligence finds videos of yours that fit what it sees.", since: "0.46.0"))
        }
        #endif
        return siri
    }

    /// What's new to someone whose last list was for version `seen` (nil: never saw one).
    fileprivate static func news(since seen: String?) -> [String] {
        everythingNew.filter { feature in seen.map { $0.compare(feature.since, options: .numeric) == .orderedAscending } ?? true }.map(\.title)
    }

    /// Captured when the screen opens (dismissing it records the version, and the list mustn't empty
    /// out from under the reader).
    @State private var seenBefore = UserDefaults.standard.string(forKey: WhatsNew.seenKey)

    private var whatsNew: [Feature] {
        let titles = Set(Self.news(since: seenBefore))
        let unseen = Self.everythingNew.filter { titles.contains($0.title) }
        // All of the newest update's news (0.42.0 and 0.42.1 alike); older things only if there's room (six).
        let series = WhatsNew.introducedIn.split(separator: ".").prefix(2)
        let newest = unseen.filter { $0.since.split(separator: ".").prefix(2) == series }.count
        return Array(unseen.prefix(max(6, newest)))
    }

    private static var together: String {
        #if os(tvOS)
        "Press SharePlay during a FaceTime call to watch in sync with friends."
        #else
        "Press SharePlay on a video to watch in sync with friends over FaceTime."
        #endif
    }

    private var features: [Feature] {
        if kind == .whatsNew { return whatsNew }
        var list = [
            Feature(symbol: "play.rectangle.fill", color: .metubeRed, title: "Just the videos",
                    detail: "No ads and no Shorts. Sponsor segments are skipped for you."),
            Feature(symbol: "person.2.fill", color: Color(red: 0.25, green: 0.55, blue: 1), title: "Your subscriptions, no account needed",
                    detail: "Follow channels without a Google account. Your library syncs through iCloud."),
            Feature(symbol: "shareplay", color: .green, title: "Watch together",
                    detail: Self.together),
        ]
        #if !os(tvOS)
        list.append(Feature(symbol: "arrow.down.circle.fill", color: .orange, title: "Offline and on the go",
                            detail: "Download videos, keep watching in the mini player, and listen with the screen locked."))
        #endif
        return list
    }

    var body: some View {
        Group {
            if onLibrary {
                WelcomeLibraryStep(finish: complete)
                    .transition(reduceMotion ? .opacity : .move(edge: .trailing).combined(with: .opacity))
            } else {
                #if os(tvOS)
                tvBody
                #else
                standardBody
                    .transition(reduceMotion ? .opacity : .move(edge: .leading).combined(with: .opacity))
                #endif
            }
        }
        #if !os(tvOS)
        // (Behind both steps, so they stay where they are from one to the other.)
        .background { if kind == .welcome { WelcomePictures(arrived: appeared) } }
        .houseLights(kind == .welcome ? .picture(CoverArt.alps.file?.absoluteString) : Light())
        #endif
        .task {
            // On a first launch: "Welcome Back" once iCloud has brought something back.
            guard kind == .welcome else { return }
            while !Task.isCancelled, !onLibrary {
                let counted = LibraryCount(in: context)
                if counted != found { found = counted }
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .alert("Are you stupid?", isPresented: $tooFast) {
            Button("I will read", role: .destructive) { openedAt = .now }
        } message: {
            Text("Read properly before continuing to see the changes.")
        }
    }

    /// Long enough to read what's listed: about thirty words a second, from 2 to 8 seconds.
    private var readingTime: TimeInterval {
        let words = features.reduce(0) { $0 + "\($1.title) \($1.detail)".split(separator: " ").count }
        return min(max(Double(words) / 30, 2), 8)
    }

    #if os(tvOS)
    /// Apple TV: a full-screen, two-column layout read from across the room — icon and title on the
    /// left, the features and Continue on the right — on its own solid background.
    private struct TVFeatureRow: View {
        let feature: Feature
        @Environment(\.isFocused) private var focused

        var body: some View {
            HStack(alignment: .top, spacing: 28) {
                Image(systemName: feature.symbol)
                    .tvFont(52, weight: .medium, like: .headline, most: 1.4)
                    .foregroundStyle(feature.color)
                    .frame(width: 84)
                VStack(alignment: .leading, spacing: 6) {
                    Text(feature.title).tvFont(40, weight: .semibold, like: .headline)
                    Text(feature.detail).tvFont(31, like: .callout).foregroundStyle(.white.opacity(0.82))
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
            }
            .padding(.vertical, 16)
            .padding(.horizontal, 24)
            .background(.white.opacity(focused ? 0.12 : 0), in: .rect(cornerRadius: 28, style: .continuous))
            .scaleEffect(focused ? 1.02 : 1)
            .animation(.press, value: focused)
        }
    }

    private var tvBody: some View {
        HStack(alignment: .center, spacing: 120) {
            VStack(spacing: 40) {
                AppMark().frame(width: 280, height: 280).shadow(color: .black.opacity(0.5), radius: 30, y: 14)
                Text(title).tvFont(68, weight: .bold, like: .title2, most: 1.3).multilineTextAlignment(.center)
            }
            .frame(maxWidth: 640)
            VStack(alignment: .leading, spacing: 36) {
                // However many there are: they scroll (each one is a stop for the remote, so moving up
                // from Continue reads down the list), and Continue stays on screen below them.
                ScrollView {
                    VStack(alignment: .leading, spacing: 12) {
                        ForEach(Array(features.enumerated()), id: \.element.id) { index, feature in
                            TVFeatureRow(feature: feature)
                                .focusable()
                                .opacity(appeared ? 1 : 0)
                                .offset(y: appeared ? 0 : 16)
                                .animation(.soft.delay(0.15 + Double(min(index, 6)) * 0.08), value: appeared)
                        }
                    }
                    .padding(.vertical, 24)
                }
                .scrollIndicators(.hidden)
                // Rows fade at the edges rather than being cut off (which also says there's more).
                .mask {
                    LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.05),
                                           .init(color: .black, location: 0.9), .init(color: .clear, location: 1)],
                                   startPoint: .top, endPoint: .bottom)
                }
                Button { finish() } label: {
                    Text("Continue").tvFont(36, weight: .semibold, like: .headline).frame(minWidth: 360).padding(.vertical, 6)
                }
                .actionButtonStyle(prominent: .metubeRed)
                .focused($continueFocused)
                .padding(.leading, 112)
            }
            .defaultFocus($continueFocused, true)
        }
        .padding(.horizontal, 100)
        .padding(.vertical, 60)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        // Solid, edge to edge: nothing of the page underneath shows through.
        .background {
            LinearGradient(colors: [Color(red: 0.11, green: 0.12, blue: 0.27), Color(red: 0.04, green: 0.04, blue: 0.1)],
                           startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        }
        .preferredColorScheme(.dark)
        .onAppear { appeared = true }
    }
    #endif

    #if !os(tvOS)
    private var standardBody: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(spacing: 30) {
                    VStack(spacing: 18) {
                        AppMark()
                            .frame(width: iconSize, height: iconSize)
                            .shadow(color: .black.opacity(0.35), radius: 16, y: 8)
                        Text(title)
                            .font(.system(size: titleSize, weight: .bold))
                            .multilineTextAlignment(.center)
                            .contentTransition(.opacity)
                            .animation(.soft, value: found.isEmpty)
                    }
                    .padding(.top, kind == .welcome && Self.isWide ? 116 : topPadding)

                    // (Two columns where there's room for the pictures round them.)
                    let columns = kind == .welcome && Self.isWide ? AnyLayout(FeatureColumns(spacing: 26)) : AnyLayout(VStackLayout(alignment: .leading, spacing: rowSpacing))
                    columns {
                        ForEach(Array(features.enumerated()), id: \.element.id) { index, feature in
                            HStack(alignment: .top, spacing: 18) {
                                Image(systemName: feature.symbol)
                                    .font(.system(size: symbolSize, weight: .medium))
                                    .foregroundStyle(feature.color)
                                    .frame(width: symbolSize * 1.6)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(feature.title).font(.headline)
                                    Text(feature.detail).font(.subheadline).foregroundStyle(.muted)
                                        .fixedSize(horizontal: false, vertical: true)
                                }
                            }
                            .opacity(appeared ? 1 : 0)
                            .offset(y: appeared ? 0 : 14)
                            .animation(.soft.delay(0.15 + Double(index) * 0.08), value: appeared)
                            .accessibilityElement(children: .combine)
                        }
                    }
                    .frame(maxWidth: kind == .welcome && Self.isWide ? 640 : 480, alignment: .leading)
                }
                .padding(.horizontal, 32)
                .frame(maxWidth: .infinity)
            }
            .scrollBounceBehavior(.basedOnSize)
            // The last rows fade into the buttons rather than being cut off, which also says there's
            // more below; and the last one can scroll clear of the fade.
            .contentMargins(.bottom, 28, for: .scrollContent)
            .mask {
                VStack(spacing: 0) {
                    Color.black
                    LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 28)
                }
            }

            VStack(spacing: 14) {
                Button { finish() } label: {
                    Text("Continue")
                        .lineLimit(1)
                        .minimumScaleFactor(0.7)
                        .frame(maxWidth: 360)
                }
                .controlSize(.large)
                .buttonStyle(InkButtonStyle())
                #if !os(tvOS)
                .keyboardShortcut(.defaultAction)
                #endif
            }
            .padding(.horizontal, 32)
            .padding(.bottom, 28)
            .padding(.top, 12)
        }
        .onAppear { appeared = true }
        #if os(macOS)
        .frame(width: kind == .welcome ? 860 : 560, height: 640)
        #endif
    }

    /// The Mac's and iPad's first page has room at the sides.
    private static var isWide: Bool {
        #if os(macOS)
        true
        #else
        UIDevice.current.userInterfaceIdiom == .pad
        #endif
    }
    #endif

    /// Done with this screen: neither it nor (after a welcome) this version's What's New shows again.
    private func finish() {
        // What's New closed before it could have been read: asked to read it first.
        if kind == .whatsNew, Date.now.timeIntervalSince(openedAt) < readingTime {
            tooFast = true
            return
        }
        // A first launch goes on to your library (see `WelcomeLibraryStep`).
        if kind == .welcome, !onLibrary {
            withAnimation(.soft) { onLibrary = true }
            return
        }
        complete()
    }

    private func complete() {
        UserDefaults.standard.set(true, forKey: "welcome.seen")
        UserDefaults.standard.set(WhatsNew.current, forKey: WhatsNew.seenKey)
        dismiss()
    }

    #if os(tvOS)
    private let iconSize: CGFloat = 180, titleSize: CGFloat = 64, symbolSize: CGFloat = 44
    private let rowSpacing: CGFloat = 36, topPadding: CGFloat = 60
    #elseif os(macOS)
    /// (With the text size: the lines under it grow too.)
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 30
    private let iconSize: CGFloat = 88, symbolSize: CGFloat = 26
    private let rowSpacing: CGFloat = 22, topPadding: CGFloat = 40
    #else
    @ScaledMetric(relativeTo: .title) private var titleSize: CGFloat = 32
    private let iconSize: CGFloat = 84, symbolSize: CGFloat = 26
    private let rowSpacing: CGFloat = 22, topPadding: CGFloat = 40
    #endif
}

#if !os(tvOS)
/// Pictures drifting in round the first page's icon: a fan along the top where there's room for one.
struct WelcomePictures: View {
    let arrived: Bool

    private struct Place { let art: CoverArt, x: CGFloat, y: CGFloat, turn: Double }
    /// Across (from the middle, in halves of the width) and down (in points): most of each off the edge on iPhone.
    private static let narrow = [Place(art: .alps, x: -0.98, y: 34, turn: -10), Place(art: .planet, x: 0.96, y: 20, turn: 9),
                                 Place(art: .concert, x: -1.52, y: 136, turn: 7), Place(art: .aurora, x: 1.48, y: 128, turn: -8)]
    private static let fan = [Place(art: .alps, x: -0.92, y: 76, turn: -9), Place(art: .planet, x: -0.5, y: 26, turn: -4),
                              Place(art: .concert, x: 0.5, y: 26, turn: 4), Place(art: .aurora, x: 0.92, y: 76, turn: 9)]
    /// (Only beside the words, never under them.)
    private static let sides = [Place(art: .dunes, x: -1.24, y: 408, turn: 6), Place(art: .chess, x: 1.24, y: 408, turn: -6)]

    var body: some View {
        GeometryReader { space in
            let isWide = space.size.width >= 500
            let places = isWide ? Self.fan + (space.size.width >= 800 ? Self.sides : []) : Self.narrow
            let width = isWide ? min(156, space.size.width * 0.2) : min(210, space.size.width * 0.42)
            ForEach(places.enumerated(), id: \.element.art) { index, place in
                RemoteImage(url: place.art.file, maxPixels: 640) { Color.clear }
                    .scaledToFill()
                    .frame(width: width, height: width * 9 / 16)
                    .clipShape(.rect(cornerRadius: Corner.card, style: .continuous))
                    .shadow(color: .black.opacity(0.35), radius: 20, y: 14)
                    .rotationEffect(.degrees(arrived ? place.turn : 0))
                    .position(x: space.size.width / 2 + place.x * (space.size.width / 2 - width * 0.36), y: place.y + width * 0.28 + (arrived ? 0 : 90))
                    .opacity(arrived ? 1 : 0)
                    .animation(.soft.delay(0.1 + Double(index) * 0.06), value: arrived)
            }
        }
        .accessibilityHidden(true)
    }
}

/// Two columns, each row as tall as the taller of its pair.
private struct FeatureColumns: SwiftUI.Layout {
    let spacing: CGFloat

    private func heights(_ subviews: Subviews, column: CGFloat) -> [CGFloat] {
        stride(from: 0, to: subviews.count, by: 2).map { first in
            subviews[first..<min(first + 2, subviews.count)].map { $0.sizeThatFits(ProposedViewSize(width: column, height: nil)).height }.max() ?? 0
        }
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.replacingUnspecifiedDimensions().width, rows = heights(subviews, column: (width - spacing) / 2)
        return CGSize(width: width, height: rows.reduce(0, +) + spacing * CGFloat(max(0, rows.count - 1)))
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let column = (bounds.width - spacing) / 2, rows = heights(subviews, column: column)
        var y = bounds.minY
        for (row, height) in rows.enumerated() {
            for side in 0..<2 where row * 2 + side < subviews.count {
                subviews[row * 2 + side].place(at: CGPoint(x: bounds.minX + CGFloat(side) * (column + spacing), y: y), proposal: ProposedViewSize(width: column, height: height))
            }
            y += height + spacing
        }
    }
}
#endif

/// The app icon drawn in SwiftUI (two glass screens and a red play on lavender, deeper in dark
/// appearance as the icon is), for in-app use.
struct AppMark: View {
    #if !os(tvOS)
    @Environment(\.colorScheme) private var scheme
    #endif

    private var colors: [Color] {
        #if !os(tvOS)
        if scheme == .dark { return [Color(red: 0.294, green: 0.208, blue: 0.561), Color(red: 0.122, green: 0.082, blue: 0.271)] }
        #endif
        return [Color(red: 0.765, green: 0.651, blue: 1), Color(red: 0.494, green: 0.341, blue: 0.949)]
    }

    var body: some View {
        GeometryReader { geo in
            let s = geo.size.width / 1024
            ZStack {
                RoundedRectangle(cornerRadius: 230 * s, style: .continuous)
                    .fill(LinearGradient(colors: colors, startPoint: .top, endPoint: .bottom))
                RoundedRectangle(cornerRadius: 96 * s, style: .continuous)
                    .fill(.white.opacity(0.4))
                    .frame(width: 500 * s, height: 360 * s)
                    .position(x: 550 * s, y: 420 * s)
                RoundedRectangle(cornerRadius: 110 * s, style: .continuous)
                    .fill(Color(white: 0.97))
                    .frame(width: 560 * s, height: 400 * s)
                    .position(x: 504 * s, y: 550 * s)
                    .shadow(color: .black.opacity(0.3), radius: 20 * s, y: 18 * s)
                Image(systemName: "play.fill")
                    .font(.system(size: 170 * s, weight: .black))
                    .foregroundStyle(Color.metubeRed)
                    .position(x: 516 * s, y: 550 * s)
            }
        }
        .aspectRatio(1, contentMode: .fit)
        .accessibilityHidden(true)
    }
}

extension View {
    /// Presents `WelcomeView` once, the first time the app runs.
    func firstLaunchWelcome() -> some View { modifier(FirstLaunchWelcome()) }
}

/// Which version's What's New has been seen, so it shows once after an update that brings something.
enum WhatsNew {
    static let seenKey = "whatsNew.seenVersion"
    /// The last version with something to tell (the newest `since` in the list).
    static let introducedIn = "0.46.5"
    static var current: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? introducedIn }

    /// Not seen yet: an earlier version's (or no) record of it.
    /// There is something this person hasn't been told.
    static func isDue(seen: String?) -> Bool { !WelcomeView.news(since: seen).isEmpty }
}

private struct FirstLaunchWelcome: ViewModifier {
    @AppStorage("welcome.seen") private var seen = false
    @Environment(\.modelContext) private var context
    @Query private var profiles: [Profile]
    @State private var showing: WelcomeView.Kind?
    /// Setting up the profile: after the welcome on a first launch, and once for anyone whose profile
    /// nobody has set up on any device.
    @State private var settingUp: ProfileEditor.Target?

    func body(content: Content) -> some View {
        content
            .onAppear {
                // Listening from the start, so by the time the question is due iCloud has answered.
                CloudSync.shared.start()
                #if DEBUG
                if CommandLine.arguments.contains("--demo-welcome") { showing = .welcome; return }
                if CommandLine.arguments.contains("--demo-whats-new") { showing = .whatsNew; return }
                #endif
                if !seen {
                    showing = .welcome
                } else if WhatsNew.isDue(seen: UserDefaults.standard.string(forKey: WhatsNew.seenKey)) {
                    showing = .whatsNew
                } else {
                    setUpProfileIfNeeded()
                }
            }
            // The profile turned out to be set up while the question was on screen (iCloud delivered
            // it from another device): the question goes away.
            .onChange(of: currentIsSetUp, initial: true) { _, isSetUp in
                guard isSetUp else { return }
                // Seen set up on this device, whenever that is: it never asks from now on, whatever
                // the library looks like for a moment later (two copies of the profile after a sync,
                // a picture still on its way).
                Profiles.markSetUp()
                // Not from under someone who has started filling it in: what they typed would be lost.
                guard settingUp != nil, !Profiles.editingSetup else { return }
                settingUp = nil
            }
            #if os(tvOS)
            .fullScreenCover(item: $showing.clearOfVideo(), onDismiss: welcomed) { WelcomeView(kind: $0) }
            .fullScreenCover(item: $settingUp.clearOfVideo(), onDismiss: Profiles.markSetUp) { ProfileEditor(target: $0) }
            #else
            .sheet(item: $showing.clearOfVideo(), onDismiss: welcomed) { kind in
                WelcomeView(kind: kind)
                    .interactiveDismissDisabled()
                    #if os(iOS)
                    .presentationDetents([.large])
                    #endif
            }
            // Asked once on a device, however it's answered: closing it without filling it in is an
            // answer too (the profile can be edited any time), not a reason to ask at every launch.
            .sheet(item: $settingUp.clearOfVideo(), onDismiss: Profiles.markSetUp) { target in
                ProfileEditor(target: target)
                    #if os(iOS)
                    .presentationDetents([.large])
                    #endif
            }
            #endif
    }

    private var currentIsSetUp: Bool {
        let id = Profiles.currentId
        return profiles.profile(id)?.isSetUp ?? false
    }

    /// The welcome has gone: remember it, then set up the profile (one sheet after the other, never
    /// two at once).
    private func welcomed() {
        seen = true
        UserDefaults.standard.set(WhatsNew.current, forKey: WhatsNew.seenKey)
        setUpProfileIfNeeded()
    }

    private func setUpProfileIfNeeded() {
        #if DEBUG
        // The demo launches used for checking screens start on the screen asked for.
        let demo = CommandLine.arguments.contains { $0.hasPrefix("--demo-") }
        if CommandLine.arguments.contains("--demo-profile-setup") { settingUp = .setup(currentProfile()); return }
        if demo { return }
        #endif
        guard Profiles.needsSetUp(currentProfile()) else { return }
        Task {
            // It may have been set up on another device moments ago: give iCloud the chance to say so
            // before asking (it usually has by the time the welcome is read).
            // A library with nothing in it yet is a new install whose library is still coming: iCloud
            // can take a minute to start on a new device, so it gets a minute and a half, not seconds.
            let empty = await LibraryMaintenance.background().isEmpty(profile: Profiles.currentId)
            await CloudSync.shared.waitUntilQuiet(idle: empty ? 90 : 15)
            // Two devices each make the main profile: fold the copies together before deciding.
            await LibraryMaintenance.background().mergeDuplicates()
            // (Not over a video: it can wait until that's been watched.)
            while NowPlaying.shared.visiblePages > 0 || PlaybackSession.anythingPlaying { try? await Task.sleep(for: .seconds(5)) }
            guard Profiles.needsSetUp(currentProfile()), showing == nil, settingUp == nil else { return }
            Profiles.editingSetup = false
            settingUp = .setup(currentProfile())
        }
    }

    private func currentProfile() -> Profile {
        let id = Profiles.currentId
        return context.profiles().profile(id) ?? context.mainProfile()
    }
}
