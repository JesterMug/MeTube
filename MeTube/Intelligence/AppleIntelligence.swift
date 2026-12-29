import Foundation
import os
#if !os(tvOS)
import FoundationModels
#endif

/// Apple Intelligence in KoTube, through Apple's on-device model (Foundation Models). Optional throughout: without it (an older device, Apple TV, or switched
/// off) every feature falls back to its plain version.
enum AppleIntelligence {
    static let enabledKey = "intelligence.enabled"

    /// Settings › Apple Intelligence (on unless turned off).
    static var isEnabled: Bool { UserDefaults.standard.object(forKey: enabledKey) as? Bool ?? true }

    enum Status: Equatable {
        case ready
        /// This device can't run it (or it's an Apple TV).
        case notSupported
        /// Supported, but turned off in System Settings.
        case turnedOff
        /// Supported and on; the model is still downloading.
        case preparing
        /// The device's language isn't one the model speaks yet.
        case unsupportedLanguage
    }

    /// Asked of the system at most every half minute: views read it while drawing, and the check isn't
    /// free. (It changes rarely: the model finishing its download, or the system setting.)
    static var status: Status {
        let now = ContinuousClock.now
        return statusCache.withLock { cache in
            if let cache = cache, now - cache.checked < .seconds(30) { return cache.status }
            let status = checkStatus()
            cache = (status, now)
            return status
        }
    }

    /// Asked of the system now.
    static func freshStatus() -> Status {
        statusCache.withLock { $0 = nil }
        return status
    }

    private static let statusCache = OSAllocatedUnfairLock<(status: Status, checked: ContinuousClock.Instant)?>(initialState: nil)

    private static func checkStatus() -> Status {
        #if os(tvOS)
        return .notSupported
        #else
        let model = SystemLanguageModel.default
        switch model.availability {
        case .available:
            return model.supportsLocale() ? .ready : .unsupportedLanguage
        case .unavailable(.deviceNotEligible): return .notSupported
        case .unavailable(.appleIntelligenceNotEnabled): return .turnedOff
        case .unavailable(.modelNotReady): return .preparing
        case .unavailable: return .notSupported
        }
        #endif
    }

    /// Ready, and not switched off in KoTube's Settings.
    static var isReady: Bool { isEnabled && status == .ready }

    /// What the system calls its own settings.
    nonisolated static var settingsName: String {
        #if os(macOS)
        "System Settings"
        #else
        "Settings"
        #endif
    }

    /// The line under the Settings switch.
    static var statusDescription: String {
        switch status {
        case .ready: "Ready to use."
        case .notSupported: "This device doesn't support Apple Intelligence. Recaps use their standard captions."
        case .turnedOff: "Turn on Apple Intelligence in \(settingsName) to use it in KoTube."
        case .preparing: "Apple Intelligence is still getting ready on this device. Try again soon."
        case .unsupportedLanguage: "Apple Intelligence doesn't support this device's language yet."
        }
    }

    /// A rest between pieces of model work nobody is waiting for (finding topics), so it trickles
    /// along at a fraction of the chip instead of running flat out: a few seconds off after every
    /// short question, longer when the device is warm, and no work at all while a video is playing,
    /// the device is hot or Low Power Mode is on.
    ///
    /// Returns whether the work may go on. It waits a while for a bad moment to pass, never for
    /// ever: false means give up for now (nothing half-done is kept, and it's tried again later),
    /// so nobody waiting on the result is left waiting for a film to end.
    @MainActor static func rest() async -> Bool {
        try? await Task.sleep(for: .seconds(ProcessInfo.processInfo.thermalState == .nominal ? 3 : 8))
        var waited = 0
        while !mayWorkNow, waited < 60, !Task.isCancelled {
            try? await Task.sleep(for: .seconds(10))
            waited += 10
        }
        return mayWorkNow && !Task.isCancelled
    }

    /// Whether this is a moment for model work nobody asked for: no video playing, the device cool
    /// enough (`isCoolEnough`), and not in Low Power Mode.
    @MainActor static var mayWorkNow: Bool {
        let process = ProcessInfo.processInfo
        return !PlaybackSession.anythingPlaying && !process.isLowPowerModeEnabled && isCoolEnough
    }

    /// Cool enough for the model's work. A phone or iPad only while it's cool: going on once it's
    /// warmed ("fair") is what makes it feel warm in the hand. A Mac has the room until it's hot.
    nonisolated static var isCoolEnough: Bool {
        let state = ProcessInfo.processInfo.thermalState
        #if os(macOS)
        return state != .serious && state != .critical
        #else
        return state == .nominal
        #endif
    }

    /// The language to write in: the device's own.
    static var outputLanguage: String {
        let code = Locale.current.language.languageCode?.identifier ?? "en"
        return Locale(identifier: "en").localizedString(forLanguageCode: code) ?? "English"
    }
}

#if !os(tvOS)
extension AppleIntelligence {
    /// A friendly reason for a failed request.
    static func message(for error: Error) -> String {
        if let error = error as? LanguageModelError {
            switch error {
            case .guardrailViolation, .refusal:
                return "Apple Intelligence couldn't help with that. Try putting it another way."
            case .unsupportedLanguageOrLocale:
                return "Apple Intelligence doesn't support that language yet."
            case .rateLimited, .timeout:
                return "Apple Intelligence is busy. Try again in a moment."
            default:
                break
            }
        }
        return "Apple Intelligence couldn't finish. Try again."
    }
}
#endif

#if !os(tvOS)
/// One-question sessions with the on-device model, warmed up ahead of time: the model starts loading
/// while the person is still choosing or typing, so the answer comes back sooner when they ask.
enum WarmSessions {
    private static let waiting = OSAllocatedUnfairLock<[String: LanguageModelSession]>(initialState: [:])

    /// Gets a session with these instructions ready (once; nothing without Apple Intelligence).
    static func prepare(_ instructions: String) {
        guard AppleIntelligence.isReady else { return }
        let session: LanguageModelSession? = waiting.withLock { sessions in
            guard sessions[instructions] == nil else { return nil }
            let session = LanguageModelSession(instructions: instructions)
            sessions[instructions] = session
            return session
        }
        session?.prewarm()
    }

    /// A session for one question: the warmed one when there is one, otherwise a new one.
    static func take(_ instructions: String) -> LanguageModelSession {
        waiting.withLock { $0.removeValue(forKey: instructions) } ?? LanguageModelSession(instructions: instructions)
    }
}
#endif
