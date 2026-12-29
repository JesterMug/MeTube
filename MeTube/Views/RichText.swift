import SwiftUI

/// Descriptions and comments as people write them on YouTube: links you can follow, @channels,
/// #hashtags and timestamps, each doing the obvious thing inside KoTube.
///
/// - A YouTube video link plays here; a channel link or an @handle opens that channel here.
/// - A #hashtag searches for it.
/// - A timestamp (2:15) jumps the video there, on a page that has one playing.
/// - Any other link opens in the browser, and an email address starts a message.
///
/// The text is read once and kept (pages redraw often; the text doesn't change).
enum RichText {
    /// Inside the app: what a tapped piece of text asks for.
    static let scheme = "kotube-text"

    private static let cache: NSCache<NSString, Box> = {
        let cache = NSCache<NSString, Box>()
        cache.countLimit = 300
        return cache
    }()
    private final class Box { let value: AttributedString; init(_ value: AttributedString) { self.value = value } }

    /// One pass over the text for everything worth a tap. Order matters: a link is taken whole before
    /// anything inside it could be read as a handle or a tag.
    private static let pattern = try? NSRegularExpression(pattern: [
        #"(?<url>(?:https?://|www\.)[^\s<>"]+)"#,
        #"(?<mail>[A-Za-z0-9._%+\-]+@[A-Za-z0-9\-]+(?:\.[A-Za-z0-9\-]+)*\.[A-Za-z]{2,})"#,
        #"(?<![\w@/.])(?<handle>@[A-Za-z0-9_.\-]{3,30})"#,
        #"(?<![\w&#])(?<tag>#[\p{L}\p{N}_]{2,50})"#,
        #"(?<![\d:])(?<time>(?:\d{1,2}:)?\d{1,2}:\d{2})(?![\d:])"#,
    ].joined(separator: "|"))

    /// - Parameter timestamps: whether times are links (only where there's a video to jump in).
    static func attributed(_ text: String, timestamps: Bool) -> AttributedString {
        #if os(tvOS)
        // Nothing in running text can take the remote's focus: plain there.
        return AttributedString(text)
        #else
        let key = "\(timestamps ? "t" : "n")|\(text)" as NSString
        if let hit = cache.object(forKey: key) { return hit.value }
        var result = AttributedString()
        let whole = text as NSString
        var cursor = 0
        func plain(to end: Int) {
            if end > cursor { result += AttributedString(whole.substring(with: NSRange(location: cursor, length: end - cursor))) }
        }
        for match in pattern?.matches(in: text, range: NSRange(location: 0, length: whole.length)) ?? [] {
            var range = match.range
            var piece = whole.substring(with: range)
            var shown = piece
            var target: URL?
            if match.range(withName: "url").location != NSNotFound {
                // Punctuation that ends the sentence, not the address.
                while let last = piece.last, ".,;:!?)]}'\"".contains(last), piece.count > 10 {
                    // (A bracket the address opened itself is its own: ".../Mercury_(planet)".)
                    if let opening = ["]": "[", ")": "(", "}": "{"][last] as Character?, piece.count(where: { $0 == last }) <= piece.count(where: { $0 == opening }) { break }
                    piece.removeLast()
                    range.length -= 1
                }
                target = destination(forLink: piece)
                shown = display(ofLink: piece)
            } else if match.range(withName: "mail").location != NSNotFound {
                target = URL(string: "mailto:\(piece)")
            } else if match.range(withName: "handle").location != NSNotFound {
                // (None begins with these: "@...what" is only a manner of speaking.)
                guard let first = piece.dropFirst().first, first != ".", first != "-" else { continue }
                let name = String(piece.dropFirst().reversed().drop { $0 == "." || $0 == "-" }.reversed())
                range.length = name.count + 1
                piece = "@" + name
                shown = piece
                target = name.count >= 3 ? inside("handle", name) : nil
            } else if match.range(withName: "tag").location != NSNotFound {
                // "#1" is a ranking, not a tag.
                target = piece.dropFirst().allSatisfy(\.isNumber) ? nil : inside("tag", String(piece.dropFirst()))
            } else if timestamps {
                target = seconds(in: piece).map { inside("time", String($0)) } ?? nil
            }
            guard let target else { continue }
            plain(to: range.location)
            var link = AttributedString(shown)
            link.link = target
            result += link
            cursor = range.location + range.length
        }
        plain(to: whole.length)
        cache.setObject(Box(result), forKey: key)
        return result
        #endif
    }

    /// "2:15" as seconds, in any script's digits (Persian and Hindi comments write times in their own).
    static func seconds(in time: String) -> Int? {
        var total = 0
        for part in time.split(separator: ":") {
            var value = 0
            for character in part {
                guard let digit = character.wholeNumberValue, (0...9).contains(digit) else { return nil }
                value = value * 10 + digit
            }
            total = total * 60 + value
        }
        return total
    }

    private static func inside(_ kind: String, _ value: String) -> URL? {
        var components = URLComponents()
        components.scheme = scheme
        components.host = kind
        components.path = "/" + value
        return components.url
    }

    /// Where a written link leads: into KoTube for a YouTube video, channel or @handle; itself otherwise.
    private static func destination(forLink text: String) -> URL? {
        guard let url = URL(string: text.hasPrefix("www.") ? "https://" + text : text), let host = url.host()?.lowercased() else { return nil }
        guard host.hasSuffix("youtube.com") || host.hasSuffix("youtu.be") else { return url }
        let parts = url.pathComponents.filter { $0 != "/" }
        if let first = parts.first, first.hasPrefix("@"), first.count > 3 { return inside("handle", String(first.dropFirst())) }
        if parts.count >= 2, parts[0] == "channel", parts[1].hasPrefix("UC") { return DeepLink.channel(id: parts[1], name: nil).url }
        if let id = DeepLink.youTubeVideoId(in: text) { return DeepLink.video(id: id, title: nil, at: DeepLink.startTime(in: text)).url }
        return url
    }

    /// A link as it reads best in a paragraph: no "https://www.", and not a hundred characters long.
    private static func display(ofLink text: String) -> String {
        var shown = text
        for prefix in ["https://", "http://", "www."] where shown.hasPrefix(prefix) { shown.removeFirst(prefix.count) }
        if shown.hasSuffix("/") { shown.removeLast() }
        return shown.count > 44 ? shown.prefix(42) + "…" : shown
    }

    /// The first few hashtags in a text, without the #, for showing as chips.
    static func hashtags(in text: String, limit: Int = 3) -> [String] {
        var seen = Set<String>(), tags: [String] = []
        let whole = text as NSString
        for match in pattern?.matches(in: text, range: NSRange(location: 0, length: whole.length)) ?? [] {
            let range = match.range(withName: "tag")
            guard range.location != NSNotFound else { continue }
            let tag = String(whole.substring(with: range).dropFirst())
            if !tag.allSatisfy(\.isNumber), seen.insert(tag.lowercased()).inserted { tags.append(tag) }
            if tags.count == limit { break }
        }
        return tags
    }

    /// Paragraphs kept, runs of blank lines and stray spaces at line ends not.
    static func tidied(_ text: String) -> String {
        text.replacingOccurrences(of: #"[ \t]+\n"#, with: "\n", options: .regularExpression)
            .replacingOccurrences(of: #"\n{3,}"#, with: "\n\n", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

extension EnvironmentValues {
    /// Jumps the video on this page to a time (set by the watch page): what a tapped timestamp does.
    @Entry var seekInVideo: SeekInVideo? = nil
}

/// The watch page's way of jumping to a time. The same for as long as the same video is showing, so
/// handing it down the page doesn't redraw everything that reads it.
struct SeekInVideo: Equatable {
    let videoId: String
    let run: @MainActor (Double) -> Void

    static func == (a: SeekInVideo, b: SeekInVideo) -> Bool { a.videoId == b.videoId }
    @MainActor func callAsFunction(_ seconds: Double) { run(seconds) }
}

extension View {
    /// Makes the links in `RichText` do their jobs for everything inside this view.
    func richTextLinks() -> some View { modifier(RichTextLinks()) }
}

private struct RichTextLinks: ViewModifier {
    @Environment(\.seekInVideo) private var seek
    /// (Optional: comments also show in sheets, which don't always carry it.)
    @Environment(AppState.self) private var appState: AppState?

    func body(content: Content) -> some View {
        // Links in the system's link blue, whatever the page around them is tinted (the watch page
        // tints white, which made them look like the rest of the text).
        content.tint(.blue).environment(\.openURL, OpenURLAction { url in
            guard url.scheme == RichText.scheme else {
                // A video or channel on YouTube opens here; anything else is the system's.
                guard let link = DeepLink(url: url) else { return .systemAction }
                DeepLinkRouter.shared.open(link)
                return .handled
            }
            let value = String(url.path().dropFirst()).removingPercentEncoding ?? ""
            switch url.host() {
            case "time":
                if let seconds = Double(value) { seek?(seconds) }
            case "tag":
                DeepLinkRouter.shared.open(.search("#\(value)"))
            case "handle":
                Task {
                    do {
                        if let id = try await YouTubeEngine.shared.channelId(forHandle: value) {
                            DeepLinkRouter.shared.open(.channel(id: id, name: "@\(value)"))
                        } else {
                            appState?.alert = AppState.AlertMessage(title: "Channel Not Found", message: "There's no channel called @\(value) on YouTube now.")
                        }
                    } catch {
                        // Not an answer about the channel: it couldn't be asked.
                        appState?.alert = AppState.AlertMessage(title: "Couldn't Open @\(value)",
                                                                message: Connection.isUp ? "YouTube didn't answer. Try again in a moment." : "There's no internet connection.")
                    }
                }
            default:
                break
            }
            return .handled
        })
    }
}
