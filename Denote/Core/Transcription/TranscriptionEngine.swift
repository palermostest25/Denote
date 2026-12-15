import Foundation

enum TranscriptionEngineKind: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Apple SpeechAnalyzer/SpeechTranscriber (on device), falling back to on-device SFSpeechRecognizer.
    case appleOnDevice
    /// Groq's hosted Whisper (OpenAI-compatible). Uploads audio; opt-in only.
    case groq
    /// User-configured OpenAI-compatible /audio/transcriptions endpoint. Uploads audio; opt-in only.
    case remote

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .appleOnDevice: return "On-device"
        case .groq: return "Groq Whisper"
        case .remote: return "Custom Whisper server"
        }
    }

    var detail: String {
        switch self {
        case .appleOnDevice: return "Private and offline. Uses Apple's speech model on this device."
        case .groq: return "Recommended. Fast and very accurate. Needs a free Groq key; audio is uploaded to Groq only to transcribe it."
        case .remote: return "Any OpenAI-compatible /audio/transcriptions server, e.g. self-hosted faster-whisper."
        }
    }

    var symbol: String {
        switch self {
        case .appleOnDevice: return "iphone"
        case .groq: return "bolt.fill"
        case .remote: return "server.rack"
        }
    }

    var uploadsAudio: Bool { self != .appleOnDevice }
}

enum EngineAvailability: Equatable, Sendable {
    case available
    /// Model assets must be downloaded first (on-device engines).
    case needsDownload
    case unsupportedLocale(String)
    case unavailable(String)
}

struct TranscriptionInput: Sendable {
    /// Ordered audio files; timestamps are continuous across them.
    var files: [URL]
    var locale: Locale
}

struct TranscriptionOutput: Sendable {
    var segments: [TranscriptSegment]
    var engineName: String
    var localeIdentifier: String?
    /// True when the engine provided real timestamps (false for text-only remote responses).
    var hasTimestamps: Bool
}

enum TranscriptionError: LocalizedError, Equatable {
    case unavailable(String)
    case permissionDenied
    case noSpeechDetected
    case failed(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .unavailable(let detail): return detail
        case .permissionDenied: return "Speech recognition permission is off. Enable it in Settings › Privacy & Security › Speech Recognition."
        case .noSpeechDetected: return "No speech was detected in this recording."
        case .failed(let detail): return "Transcription failed: \(detail)"
        case .cancelled: return "Transcription was cancelled."
        }
    }
}

protocol TranscriptionEngine: Sendable {
    var name: String { get }
    func availability(for locale: Locale) async -> EngineAvailability
    /// Downloads any required on-device assets. No-op for engines without assets.
    func prepareAssets(for locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws
    func transcribe(_ input: TranscriptionInput, progress: @escaping @Sendable (Double) -> Void) async throws -> TranscriptionOutput
}

enum SegmentBuilder {
    /// Assigns sequential IDs, drops empty text, and sorts by start time.
    static func finalize(_ raw: [(start: Double, end: Double, text: String, speaker: String?)]) -> [TranscriptSegment] {
        raw.filter { !$0.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            .sorted { $0.start < $1.start }
            .enumerated()
            .map { index, item in
                TranscriptSegment(id: index + 1, start: max(0, item.start), end: max(item.start, item.end),
                                  text: item.text.trimmingCharacters(in: .whitespacesAndNewlines), speaker: item.speaker)
            }
    }

    /// Merges very short pieces into sentence-sized segments (max ~`maxSeconds` each).
    static func coalesce(_ pieces: [(start: Double, end: Double, text: String)], maxSeconds: Double = 20, maxGap: Double = 1.5) -> [(start: Double, end: Double, text: String, speaker: String?)] {
        var out: [(start: Double, end: Double, text: String, speaker: String?)] = []
        for piece in pieces {
            let text = piece.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if var last = out.last,
               piece.start - last.end <= maxGap,
               piece.end - last.start <= maxSeconds,
               !(last.text.hasSuffix(".") || last.text.hasSuffix("?") || last.text.hasSuffix("!")) {
                last.text += " " + text
                last.end = max(last.end, piece.end)
                out[out.count - 1] = last
            } else {
                out.append((piece.start, piece.end, text, nil))
            }
        }
        return out
    }
}

/// Deterministic engine used by UI tests and previews (never in release flows unless launched with -uiTesting).
struct MockTranscriptionEngine: TranscriptionEngine {
    var name = "Mock"
    var result: [TranscriptSegment] = [
        TranscriptSegment(id: 1, start: 0, end: 4, text: "This is a synthetic test transcript."),
        TranscriptSegment(id: 2, start: 4, end: 9, text: "We agreed to ship the beta on Friday."),
    ]
    var failure: TranscriptionError?

    func availability(for locale: Locale) async -> EngineAvailability { .available }
    func prepareAssets(for locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {}
    func transcribe(_ input: TranscriptionInput, progress: @escaping @Sendable (Double) -> Void) async throws -> TranscriptionOutput {
        if let failure { throw failure }
        progress(1)
        return TranscriptionOutput(segments: result, engineName: name, localeIdentifier: input.locale.identifier, hasTimestamps: true)
    }
}
