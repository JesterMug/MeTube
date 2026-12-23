#if os(iOS) || os(tvOS)
import AVFAudio

/// A call, an alarm or Siri takes the sound, and the video stops. When it's over and the system says to
/// carry on, a video that was playing does. One you had paused stays paused.
@MainActor
final class Interruptions {
    static let shared = Interruptions()

    /// The video that was playing as the sound was taken.
    private weak var interrupted: PlaybackSession?
    private var isListening = false

    func listen() {
        guard !isListening else { return }
        isListening = true
        let center = NotificationCenter.default
        center.addObserver(forName: AVAudioSession.didBecomeInactiveNotification, object: nil, queue: .main) { note in
            let context = note.userInfo?[AVAudioSession.deactivationContextKey] as? AVAudioSession.DeactivationContext
            // (An app letting go of its own sound is no interruption. Neither is headphones being taken off.)
            let taken = context?.source == .system && context?.interruptionContext?.reason != .routeDisconnected
            MainActor.assumeIsolated { Interruptions.shared.began(taken: taken) }
        }
        center.addObserver(forName: AVAudioSession.resumptionRecommendationNotification, object: nil, queue: .main) { note in
            let context = note.userInfo?[AVAudioSession.resumptionContextKey] as? AVAudioSession.ResumptionContext
            let resumes = context?.recommendation == .shouldResume
            MainActor.assumeIsolated { Interruptions.shared.ended(resumes: resumes) }
        }
    }

    private func began(taken: Bool) {
        guard taken, let session = PlaybackSession.current, session.wasJustPlaying else { return }
        interrupted = session
    }

    private func ended(resumes: Bool) {
        defer { interrupted = nil }
        guard resumes, let session = interrupted, session === PlaybackSession.current, session.waitsToCarryOn else { return }
        session.resume()
    }
}
#endif
