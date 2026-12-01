#if !os(tvOS)
import Foundation
import SwiftData
import SwiftUI
import WebKit

/// A video played in YouTube's own embedded player, for the videos YouTube won't serve in full to
/// KoTube's player (those made for children, or when its streams are refused). History and watch
/// time are kept the same way as for KoTube's player; the controls are YouTube's.
@MainActor @Observable
final class EmbeddedPlayback {
    /// The one on screen (the last made, while its page is up).
    private(set) static weak var current: EmbeddedPlayback?

    let videoId: String
    /// Where it starts: where you left it, unless that was the end.
    let start: Double
    let autoplay: Bool
    private(set) var isPlaying = false
    /// Bumped each time it plays to the end (the page offers Up Next).
    private(set) var endedCount = 0
    /// YouTube's player refused it too (embedding turned off, private, removed), with its error code
    /// (nil when it never answered).
    var onFailed: ((Int?) -> Void)?

    @ObservationIgnored weak var webView: WKWebView?
    @ObservationIgnored private let context: ModelContext
    @ObservationIgnored private var record: WatchRecord
    @ObservationIgnored private let watchTime: WatchTimeTracker
    /// Where it is (for Handoff); not observed, as it changes every second.
    @ObservationIgnored private(set) var position: Double = 0
    @ObservationIgnored private var lastSaved: Double = 0
    /// The player has reported in; if it never does (offline, blocked), the page says it can't play.
    @ObservationIgnored private var heard = false
    @ObservationIgnored private let title: String
    @ObservationIgnored private let author: String?
    @ObservationIgnored private let channelId: String?
    @ObservationIgnored private let lengthSeconds: Int?

    init(videoId: String, title: String, author: String?, channelId: String?, lengthSeconds: Int?,
         context: ModelContext, autoplay: Bool) {
        self.videoId = videoId
        self.title = title
        self.author = author
        self.channelId = channelId
        self.lengthSeconds = lengthSeconds
        self.context = context
        self.autoplay = autoplay
        watchTime = WatchTimeTracker(videoId: videoId, title: title, channelId: channelId, channelName: author,
                                     lengthSeconds: lengthSeconds)
        let record = context.watchRecord(for: videoId) ?? {
            let new = WatchRecord(videoId: videoId, title: title, author: author, channelId: channelId, lengthSeconds: lengthSeconds)
            context.insert(new)
            return new
        }()
        record.lastWatched = .now
        if !title.isEmpty { record.title = title }
        record.lengthSeconds = lengthSeconds ?? record.lengthSeconds
        record.author = author ?? record.author
        record.channelId = channelId ?? record.channelId
        self.record = record
        try? context.save()
        // Picks up where you left off, as KoTube's player does, unless it was nearly finished.
        if let chosen = PlaybackSession.start(for: videoId) {
            start = chosen
        } else if let length = lengthSeconds, record.position > 5, !Watched.isFinished(position: record.position, length: Double(length)) {
            start = record.position
        } else {
            start = 0
        }
        position = start
        Self.current = self
        Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard let self, !self.heard else { return }
            self.onFailed?(nil)
        }
    }

    /// A message from the page's player script.
    func received(_ message: [String: Any]) {
        heard = true
        switch message["type"] as? String {
        case "tick":
            let playing = message["playing"] as? Bool ?? false
            if let time = message["time"] as? Double, time.isFinite, time > 0 { position = time }
            if playing != isPlaying { isPlaying = playing }
            StayAwake.shared.set(playing, for: self)
            watchTime.tick(playing: playing)
            save(force: !playing)
        case "ended":
            isPlaying = false
            StayAwake.shared.set(false, for: self)
            save(force: true)
            endedCount += 1
        case "error":
            save(force: true)
            onFailed?(message["code"] as? Int)
        default:
            break
        }
    }

    /// The page was left or covered: stopped, and where it was saved.
    func pause() {
        webView?.evaluateJavaScript("window.player && window.player.pauseVideo && window.player.pauseVideo()")
        isPlaying = false
        StayAwake.shared.set(false, for: self)
        save(force: true)
    }

    /// Every 30 s while playing, and on pause, the end, or leaving (as KoTube's player saves).
    private var heldBack = false

    private func save(force: Bool) {
        guard position > 0, force || abs(position - lastSaved) >= 30, position != lastSaved else { return }
        guard WatchLog.maySave(videoId, at: position) else { heldBack = true; return }
        if heldBack {
            heldBack = false
            watchTime.startNewSitting()
        }
        lastSaved = position
        // History can be cleared (or iCloud can merge this record away) while it plays.
        if record.isDeleted || record.modelContext == nil {
            record = context.watchRecord(for: videoId) ?? {
                let new = WatchRecord(videoId: videoId, title: title, author: author, channelId: channelId, lengthSeconds: lengthSeconds)
                context.insert(new)
                return new
            }()
        }
        record.position = position
        record.lastWatched = .now
        watchTime.write(into: context)
        try? context.save()
    }
}

/// YouTube's embedded player in a web view, reporting where it is to `EmbeddedPlayback`. The page
/// names KoTube's bundle ID as its origin, which is how YouTube asks apps embedding its player to
/// identify themselves. No cookies are kept.
struct EmbeddedPlayerView {
    let playback: EmbeddedPlayback

    @MainActor fileprivate func makeWebView(coordinator: Coordinator) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.mediaTypesRequiringUserActionForPlayback = []
        #if os(iOS)
        configuration.allowsInlineMediaPlayback = true
        #endif
        configuration.userContentController.add(coordinator, name: "kotube")
        let view = WKWebView(frame: .zero, configuration: configuration)
        #if os(iOS)
        view.isOpaque = false
        view.backgroundColor = .black
        view.scrollView.isScrollEnabled = false
        #else
        view.setValue(false, forKey: "drawsBackground")
        #endif
        playback.webView = view
        view.loadHTMLString(page, baseURL: URL(string: "https://dev.metube.app/"))
        return view
    }

    private var page: String {
        var muted = false
        #if DEBUG
        muted = CommandLine.arguments.contains("--demo-silent")
        #endif
        let id = playback.videoId.filter { $0.isLetter || $0.isNumber || $0 == "-" || $0 == "_" }
        return """
        <!DOCTYPE html><html><head>
        <meta name="viewport" content="width=device-width, initial-scale=1, maximum-scale=1, user-scalable=no">
        <style>html,body{margin:0;height:100%;background:#000;overflow:hidden}#player{position:absolute;inset:0;width:100%;height:100%}</style>
        </head><body><div id="player"></div><script>
        function post(m){window.webkit.messageHandlers.kotube.postMessage(m)}
        var tag=document.createElement('script');tag.src='https://www.youtube.com/iframe_api';document.head.appendChild(tag);
        function report(){if(window.player&&player.getCurrentTime){post({type:'tick',time:player.getCurrentTime(),playing:player.getPlayerState()===1})}}
        function onYouTubeIframeAPIReady(){
          window.player=new YT.Player('player',{width:'100%',height:'100%',videoId:'\(id)',host:'https://www.youtube-nocookie.com',
            playerVars:{autoplay:\(playback.autoplay ? 1 : 0),playsinline:1,start:\(Int(playback.start)),rel:0,mute:\(muted ? 1 : 0),origin:'https://dev.metube.app'},
            events:{onStateChange:function(e){report();if(e.data===0){post({type:'ended'})}},
                    onError:function(e){post({type:'error',code:e.data})}}});
          setInterval(report,1000);
        }
        </script></body></html>
        """
    }

    final class Coordinator: NSObject, WKScriptMessageHandler {
        weak var playback: EmbeddedPlayback?
        init(playback: EmbeddedPlayback) { self.playback = playback }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any] else { return }
            MainActor.assumeIsolated { playback?.received(body) }
        }
    }
}

#if os(iOS)
extension EmbeddedPlayerView: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator(playback: playback) }
    func makeUIView(context: Context) -> WKWebView { makeWebView(coordinator: context.coordinator) }
    func updateUIView(_ view: WKWebView, context: Context) {}
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "kotube")
    }
}
#else
extension EmbeddedPlayerView: NSViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator(playback: playback) }
    func makeNSView(context: Context) -> WKWebView { makeWebView(coordinator: context.coordinator) }
    func updateNSView(_ view: WKWebView, context: Context) {}
    static func dismantleNSView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "kotube")
    }
}
#endif
#endif
