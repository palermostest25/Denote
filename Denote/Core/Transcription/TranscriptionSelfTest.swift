import AVFoundation
import Foundation

/// Generates a short spoken sample with the system speech synthesizer and runs it through a transcription
/// engine, so the user can confirm transcription works (and see the exact error if it doesn't) without
/// recording anything.
enum TranscriptionSelfTest {
    static let phrase = "This is a Denote transcription test. The quick brown fox jumps over the lazy dog."

    struct Result: Equatable {
        var engine: String
        var text: String
        var seconds: Double
    }

    @MainActor
    static func run(engine: TranscriptionEngine, locale: Locale) async throws -> Result {
        let started = Date()
        let url = try await makeSample(locale: locale)
        defer { try? FileManager.default.removeItem(at: url) }
        let output = try await transcribeFile(url, engine: engine, locale: locale)
        let text = output.segments.map(\.text).joined(separator: " ")
        return Result(engine: output.engineName, text: text, seconds: Date().timeIntervalSince(started))
    }

    /// Transcribes one short file, preparing on-device assets first if needed.
    static func transcribeFile(_ url: URL, engine: TranscriptionEngine, locale: Locale) async throws -> TranscriptionOutput {
        switch await engine.availability(for: locale) {
        case .available: break
        case .needsDownload: try await engine.prepareAssets(for: locale) { _ in }
        case .unsupportedLocale(let id): throw TranscriptionError.unavailable("\(id) isn't supported by \(engine.name).")
        case .unavailable(let reason): throw TranscriptionError.unavailable(reason)
        }
        return try await engine.transcribe(TranscriptionInput(files: [url], locale: locale)) { _ in }
    }

    /// Writes synthesized speech to a temporary CAF file.
    @MainActor
    static func makeSample(locale: Locale) async throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("denote-selftest-\(UUID().uuidString).caf")
        let synthesizer = AVSpeechSynthesizer()
        let utterance = AVSpeechUtterance(string: phrase)
        let language = locale.language.languageCode?.identifier ?? "en"
        utterance.voice = AVSpeechSynthesisVoice(language: locale.identifier(.bcp47))
            ?? AVSpeechSynthesisVoice.speechVoices().first { $0.language.hasPrefix(language) }
            ?? AVSpeechSynthesisVoice(language: "en-US")

        final class State: @unchecked Sendable {
            let lock = NSLock()
            var file: AVAudioFile?
            var frames: AVAudioFramePosition = 0
            var finished = false
            var continuation: CheckedContinuation<Void, Error>?

            func finish(_ error: Error?) {
                lock.lock()
                guard !finished, let continuation else { lock.unlock(); return }
                finished = true
                self.continuation = nil
                file = nil // closes the file
                let hasAudio = frames > 0
                lock.unlock()
                if let error { continuation.resume(throwing: error) }
                else if !hasAudio { continuation.resume(throwing: TranscriptionError.failed("The speech synthesizer produced no audio.")) }
                else { continuation.resume() }
            }
        }
        let state = State()
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            state.continuation = continuation
            synthesizer.write(utterance) { buffer in
                guard let pcm = buffer as? AVAudioPCMBuffer else { return }
                if pcm.frameLength == 0 { state.finish(nil); return }
                state.lock.lock()
                defer { state.lock.unlock() }
                guard !state.finished else { return }
                do {
                    if state.file == nil {
                        state.file = try AVAudioFile(forWriting: url, settings: pcm.format.settings,
                                                     commonFormat: pcm.format.commonFormat, interleaved: pcm.format.isInterleaved)
                    }
                    try state.file?.write(from: pcm)
                    state.frames += AVAudioFramePosition(pcm.frameLength)
                } catch {
                    DispatchQueue.main.async { state.finish(error) }
                }
            }
            // Some iOS versions never deliver the final empty buffer; finish after a generous timeout.
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { state.finish(nil) }
        }
        withExtendedLifetime(synthesizer) {}
        return url
    }
}
