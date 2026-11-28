import Foundation
import Observation

/// A saved setting a view can follow without being redrawn whenever any other setting is saved, as it
/// is with `@AppStorage` (the Spotlight index, Siri and the window's own frame all save settings, and on
/// the Mac a redraw in the middle of a scroll snapped the page back). Only a real change to this one is
/// passed on, whoever saved it: Settings, another window, a profile switch or a restored backup.
@MainActor @Observable
final class WatchedSetting<Value: Equatable & Sendable> {
    let key: String
    @ObservationIgnored private let fallback: Value

    var value: Value {
        didSet { if value != oldValue { UserDefaults.standard.set(value, forKey: key) } }
    }

    init(_ key: String, default fallback: Value) {
        self.key = key
        self.fallback = fallback
        value = UserDefaults.standard.object(forKey: key) as? Value ?? fallback
        NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.reload() }
        }
    }

    private func reload() {
        let saved = UserDefaults.standard.object(forKey: key) as? Value ?? fallback
        if saved != value { value = saved }
    }
}
