import Foundation
#if !os(tvOS)
import FoundationModels
#endif

/// Apple Intelligence in KoTube: everything runs in Apple's on-device model, so nothing about what you
/// watch leaves the device. Optional throughout: without it (an older device, Apple TV, or switched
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

    static var status: Status {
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

    /// The line under the Settings switch.
    static var statusDescription: String {
        switch status {
        case .ready: "Runs on this device. What you watch never leaves it."
        case .notSupported: "This device doesn't support Apple Intelligence. Recaps use their standard captions."
        case .turnedOff: "Turn on Apple Intelligence in System Settings to use it in KoTube."
        case .preparing: "Apple Intelligence is still getting ready on this device. Try again soon."
        case .unsupportedLanguage: "Apple Intelligence doesn't support this device's language yet."
        }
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
                return "Apple Intelligence couldn't work with this video's content."
            case .unsupportedLanguageOrLocale:
                return "Apple Intelligence doesn't support this video's language yet."
            case .rateLimited, .timeout:
                return "Apple Intelligence is busy. Try again in a moment."
            case .contextSizeExceeded:
                return "This video is too long to summarize."
            default:
                break
            }
        }
        return "Apple Intelligence couldn't finish. Try again."
    }

    /// Too much text for one request (the caller splits it and tries again).
    static func isContextOverflow(_ error: Error) -> Bool {
        if let error = error as? LanguageModelError, case .contextSizeExceeded = error { return true }
        return false
    }
}
#endif
