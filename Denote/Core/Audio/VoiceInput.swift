import AVFoundation
import Foundation

/// Push-to-talk for Ask: records a short spoken question, transcribes it with the user's speech-to-text engine
/// (or Groq, if the user enabled it as a fallback), and returns the text.
@MainActor
final class VoiceInputController: ObservableObject {
    enum Phase: Equatable { case idle, listening, transcribing }

    @Published private(set) var phase: Phase = .idle
    /// 0...1 microphone level while listening.
    @Published private(set) var level: Float = 0
    @Published private(set) var elapsed: TimeInterval = 0
    @Published var error: String?

    static let maxDuration: TimeInterval = 120

    private var recorder: AVAudioRecorder?
    private var fileURL: URL?
    private var meterTask: Task<Void, Never>?
    private var startedAt = Date()

    func start(model: AppModel) async {
        guard phase == .idle else { return }
        error = nil
        if model.recorder.state.isActive {
            error = "Stop the current recording to ask by voice."
            return
        }
        AnswerSpeaker.shared.stop()
        if model.audioSession.microphonePermission != .granted {
            guard await model.audioSession.requestMicrophonePermission() else {
                error = "Microphone access is off. Turn it on in iOS Settings › Denote."
                return
            }
        }
        do {
            try model.audioSession.activateForRecording()
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("denote-question-\(UUID().uuidString).m4a")
            let settings: [String: Any] = [
                AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 16_000,
                AVNumberOfChannelsKey: 1,
                AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
            ]
            let recorder = try AVAudioRecorder(url: url, settings: settings)
            recorder.isMeteringEnabled = true
            guard recorder.record(forDuration: Self.maxDuration) else {
                throw TranscriptionError.failed("The microphone didn't start.")
            }
            self.recorder = recorder
            fileURL = url
            startedAt = Date()
            elapsed = 0
            phase = .listening
            meterTask = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(nanoseconds: 60_000_000)
                    guard let self, let recorder = self.recorder else { return }
                    recorder.updateMeters()
                    let power = recorder.averagePower(forChannel: 0)
                    self.level = max(0, min(1, (power + 50) / 50))
                    self.elapsed = Date().timeIntervalSince(self.startedAt)
                    if !recorder.isRecording { self.level = 0; return }
                }
            }
        } catch {
            model.audioSession.deactivate()
            self.error = "Couldn't start the microphone: \(error.localizedDescription)"
        }
    }

    func cancel(model: AppModel) {
        guard phase == .listening else { return }
        stopRecorder(model: model)
        if let fileURL { try? FileManager.default.removeItem(at: fileURL) }
        fileURL = nil
        phase = .idle
    }

    /// Stops listening and returns the transcribed question, or nil (with `error` set) if nothing usable was heard.
    func finish(model: AppModel) async -> String? {
        guard phase == .listening, let url = fileURL else { return nil }
        let duration = Date().timeIntervalSince(startedAt)
        stopRecorder(model: model)
        fileURL = nil
        defer { try? FileManager.default.removeItem(at: url) }
        guard duration >= 0.7 else {
            phase = .idle
            error = "That was too short. Tap the microphone, ask your question, then tap stop."
            return nil
        }
        phase = .transcribing
        defer { phase = .idle }

        let settings = model.settings
        var engines = [AppModel.makeEngine(settings.transcriptionEngine, settings: settings, secrets: model.secrets)]
        if settings.transcriptionEngine == .appleOnDevice, settings.cloudFallback, AppModel.hasGroqKey(model.secrets) {
            engines.append(AppModel.makeEngine(.groq, settings: settings, secrets: model.secrets))
        }
        var lastError: Error?
        for engine in engines {
            do {
                let output = try await TranscriptionSelfTest.transcribeFile(url, engine: engine, locale: settings.transcriptionLocale)
                let text = output.segments.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty { return text }
                lastError = TranscriptionError.noSpeechDetected
            } catch {
                lastError = error
            }
        }
        if (lastError as? TranscriptionError) == .noSpeechDetected {
            error = "Didn't catch that. Try again a little closer to the microphone."
        } else {
            error = "Couldn't transcribe your question. \(lastError?.localizedDescription ?? "")"
        }
        return nil
    }

    private func stopRecorder(model: AppModel) {
        meterTask?.cancel()
        meterTask = nil
        recorder?.stop()
        recorder = nil
        level = 0
        if !model.recorder.state.isActive { model.audioSession.deactivate() }
    }
}

/// Reads AI answers aloud after a spoken question.
@MainActor
final class AnswerSpeaker: NSObject, ObservableObject, AVSpeechSynthesizerDelegate {
    static let shared = AnswerSpeaker()

    @Published private(set) var isSpeaking = false
    private let synthesizer = AVSpeechSynthesizer()

    override init() {
        super.init()
        synthesizer.delegate = self
    }

    /// Speaks `text`. Does nothing while a recording is in progress, so answers never end up in a recording.
    func speak(_ text: String, locale: Locale, recordingActive: Bool) {
        stop()
        let clean = Self.speakable(text)
        guard !clean.isEmpty, !recordingActive else { return }
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .spokenAudio)
        try? session.setActive(true)
        let utterance = AVSpeechUtterance(string: clean)
        utterance.voice = AVSpeechSynthesisVoice(language: locale.identifier(.bcp47))
            ?? AVSpeechSynthesisVoice(language: AVSpeechSynthesisVoice.currentLanguageCode())
        isSpeaking = true
        synthesizer.speak(utterance)
    }

    func stop() {
        if synthesizer.isSpeaking { synthesizer.stopSpeaking(at: .immediate) }
        isSpeaking = false
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished() }
    }

    nonisolated func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
        Task { @MainActor in self.finished() }
    }

    private func finished() {
        isSpeaking = false
        let session = AVAudioSession.sharedInstance()
        // Leave the session alone if a recording has taken it over.
        if session.category == .playback {
            try? session.setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    /// Strips citations like [S12], [S3, S4] or [R2:S14] and Markdown markup so answers sound natural.
    nonisolated static func speakable(_ text: String) -> String {
        var value = text
        let patterns = [
            "\\[[^\\]]*\\b[RS]\\d+[^\\]]*\\]",   // citations
            "(?m)^\\s{0,3}#{1,6}\\s*",          // headings
            "(?m)^\\s*[-*•]\\s+",               // bullets
            "\\*\\*|__|`",                      // emphasis / code
            "\\*",
        ]
        for pattern in patterns {
            value = value.replacingOccurrences(of: pattern, with: "", options: .regularExpression)
        }
        value = value.replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
        value = value.replacingOccurrences(of: " ([.,;:!?])", with: "$1", options: .regularExpression)
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
