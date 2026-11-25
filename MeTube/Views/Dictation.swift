#if os(iOS)
import AVFoundation
import Observation
import Speech

/// Speak a search: the words appear in the search field as you say them, and the search runs when you
/// stop (tap the microphone again, or just stop talking).
@MainActor @Observable
final class Dictation {
    private(set) var isListening = false
    /// Microphone or speech recognition was refused (shown as an alert by the search page).
    var needsPermission = false

    private let engine = AVAudioEngine()
    private var request: SFSpeechAudioBufferRecognitionRequest?
    private var task: SFSpeechRecognitionTask?
    private var heard = ""
    private var onFinish: ((String) -> Void)?

    /// Starts listening, or finishes if already listening. `onText` gets the partial text as it comes;
    /// `onFinish` gets the final text once.
    func toggle(onText: @escaping (String) -> Void, onFinish: @escaping (String) -> Void) {
        if isListening { finish(); return }
        Task { await start(onText: onText, onFinish: onFinish) }
    }

    private func start(onText: @escaping (String) -> Void, onFinish: @escaping (String) -> Void) async {
        guard await Self.authorized() else { needsPermission = true; return }
        guard let recognizer = SFSpeechRecognizer(locale: .current) ?? SFSpeechRecognizer(), recognizer.isAvailable else { return }
        self.onFinish = onFinish
        heard = ""

        // Whatever's playing pauses while you speak (it would be heard, and the microphone needs the session).
        if let session = NowPlaying.shared.model?.playback, session.isPlaying { session.pause() }
        let audio = AVAudioSession.sharedInstance()
        do {
            try audio.setCategory(.record, mode: .measurement, options: .duckOthers)
            try audio.setActive(true, options: .notifyOthersOnDeactivation)
        } catch { return }

        let request = SFSpeechAudioBufferRecognitionRequest()
        request.shouldReportPartialResults = true
        self.request = request
        let input = engine.inputNode
        input.removeTap(onBus: 0)
        do {
            try input.__installTap(onBus: 0, bufferSize: 1024, format: input.outputFormat(forBus: 0), error: ()) { buffer, _ in
                request.append(buffer)
            }
            engine.prepare()
            try engine.start()
        } catch { stopEngine(); return }
        isListening = true

        task = recognizer.recognitionTask(with: request) { [weak self] result, error in
            // Results arrive on a background queue.
            let text = result?.bestTranscription.formattedString
            let isFinal = result?.isFinal ?? false
            let failed = error != nil
            Task { @MainActor in
                guard let self, self.isListening else { return }
                if let text, !text.isEmpty { self.heard = text; onText(text) }
                if isFinal || failed { self.finish() }
            }
        }
    }

    /// Stops listening and hands over what was heard.
    func finish() {
        guard isListening else { return }
        isListening = false
        stopEngine()
        let text = heard
        onFinish?(text)
        onFinish = nil
    }

    private func stopEngine() {
        engine.stop()
        engine.inputNode.removeTap(onBus: 0)
        request?.endAudio()
        task?.cancel()
        request = nil
        task = nil
        // Back to the category video playback uses.
        let audio = AVAudioSession.sharedInstance()
        try? audio.setCategory(.playback, mode: .moviePlayback)
        try? audio.setActive(true)
    }

    private static func authorized() async -> Bool {
        let speech = await withCheckedContinuation { (continuation: CheckedContinuation<SFSpeechRecognizerAuthorizationStatus, Never>) in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
        guard speech == .authorized else { return false }
        return await AVAudioApplication.requestRecordPermission()
    }
}
#endif
