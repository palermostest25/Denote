import AVFoundation
import CoreMedia
import Foundation
import Speech

/// On-device transcription. Uses SpeechAnalyzer + SpeechTranscriber (iOS 26) when the locale is supported
/// on this device; otherwise SFSpeechRecognizer with `requiresOnDeviceRecognition` if genuinely available.
/// It never falls back to Apple's server-based recognition.
struct AppleTranscriptionEngine: TranscriptionEngine {
    let name = "Apple on-device"

    // MARK: Availability

    func availability(for locale: Locale) async -> EngineAvailability {
        if SpeechTranscriber.isAvailable, let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) {
            let installed = await SpeechTranscriber.installedLocales
            let isInstalled = installed.contains { $0.identifier(.bcp47) == supported.identifier(.bcp47) }
            return isInstalled ? .available : .needsDownload
        }
        if let recognizer = SFSpeechRecognizer(locale: locale), recognizer.supportsOnDeviceRecognition {
            return .available
        }
        return .unsupportedLocale(locale.identifier)
    }

    static func supportedLocales() async -> [Locale] {
        guard SpeechTranscriber.isAvailable else { return [] }
        return await SpeechTranscriber.supportedLocales
    }

    func prepareAssets(for locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {
        guard SpeechTranscriber.isAvailable, let supported = await SpeechTranscriber.supportedLocale(equivalentTo: locale) else { return }
        await Self.reserve(supported)
        let transcriber = SpeechTranscriber(locale: supported, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) {
            let observer = Task {
                while !Task.isCancelled {
                    progress(request.progress.fractionCompleted)
                    try? await Task.sleep(nanoseconds: 300_000_000)
                }
            }
            defer { observer.cancel() }
            try await request.downloadAndInstall()
        }
        progress(1)
    }

    // MARK: Transcription

    func transcribe(_ input: TranscriptionInput, progress: @escaping @Sendable (Double) -> Void) async throws -> TranscriptionOutput {
        if SpeechTranscriber.isAvailable, let supported = await SpeechTranscriber.supportedLocale(equivalentTo: input.locale) {
            do {
                await Self.reserve(supported)
                try await prepareAssets(for: supported, progress: { _ in })
                return try await transcribeWithAnalyzer(input, locale: supported, progress: progress)
            } catch {
                if Task.isCancelled || (error as? TranscriptionError) == .cancelled { throw TranscriptionError.cancelled }
                if (error as? TranscriptionError) == .noSpeechDetected { throw error }
                // SpeechAnalyzer failed: try the older on-device recognizer before giving up.
                guard let recognizer = SFSpeechRecognizer(locale: input.locale), recognizer.supportsOnDeviceRecognition else {
                    throw error
                }
                do {
                    return try await transcribeWithRecognizer(input, progress: progress)
                } catch {
                    if (error as? TranscriptionError) == .cancelled { throw error }
                    throw TranscriptionError.failed("Apple's on-device speech engines couldn't transcribe this audio (\(error.localizedDescription)). Try Groq in Settings › Transcription.")
                }
            }
        }
        return try await transcribeWithRecognizer(input, progress: progress)
    }

    /// Apps must reserve a speech locale before using its assets; reserving an already reserved locale is harmless.
    static func reserve(_ locale: Locale) async {
        let reserved = await AssetInventory.reservedLocales
        guard !reserved.contains(where: { $0.identifier(.bcp47) == locale.identifier(.bcp47) }) else { return }
        if reserved.count >= AssetInventory.maximumReservedLocales, let oldest = reserved.first {
            _ = await AssetInventory.release(reservedLocale: oldest)
        }
        _ = try? await AssetInventory.reserve(locale: locale)
    }

    private func transcribeWithAnalyzer(_ input: TranscriptionInput, locale: Locale,
                                        progress: @escaping @Sendable (Double) -> Void) async throws -> TranscriptionOutput {
        let readable = await AudioTools.readableSegments(input.files)
        guard !readable.isEmpty else { throw TranscriptionError.failed("No readable audio.") }
        let total = readable.reduce(0) { $0 + $1.duration }
        var pieces: [(start: Double, end: Double, text: String)] = []
        var offset = 0.0
        // Analyze each file with its own analyzer; time offsets keep timestamps continuous.
        // Merged recordings are a single file, so boundaries only occur for unmerged/recovered segments.
        for (url, duration) in readable {
            try Task.checkCancellation()
            let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [],
                                                attributeOptions: [.audioTimeRange])
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let file = try AVAudioFile(forReading: url)
            let fileOffset = offset
            let collector = Task { () -> [(start: Double, end: Double, text: String)] in
                var collected: [(start: Double, end: Double, text: String)] = []
                for try await result in transcriber.results {
                    let text = String(result.text.characters)
                    let range = result.range
                    let start = range.start.seconds.isFinite ? range.start.seconds : 0
                    let end = range.end.seconds.isFinite ? range.end.seconds : start
                    collected.append((fileOffset + start, fileOffset + end, text))
                    if total > 0 { progress(min(0.99, (fileOffset + end) / total)) }
                }
                return collected
            }
            do {
                try await analyzer.start(inputAudioFile: file, finishAfterFile: true)
                let collected = try await withTaskCancellationHandler {
                    try await collector.value
                } onCancel: {
                    collector.cancel()
                }
                pieces.append(contentsOf: collected)
            } catch {
                collector.cancel()
                await analyzer.cancelAndFinishNow()
                if error is CancellationError || Task.isCancelled { throw TranscriptionError.cancelled }
                throw TranscriptionError.failed(error.localizedDescription)
            }
            offset += duration
        }
        let segments = SegmentBuilder.finalize(SegmentBuilder.coalesce(pieces))
        guard !segments.isEmpty else { throw TranscriptionError.noSpeechDetected }
        progress(1)
        return TranscriptionOutput(segments: segments, engineName: "Apple SpeechTranscriber",
                                   localeIdentifier: locale.identifier, hasTimestamps: true)
    }

    // MARK: SFSpeechRecognizer fallback (on-device only)

    private func transcribeWithRecognizer(_ input: TranscriptionInput, progress: @escaping @Sendable (Double) -> Void) async throws -> TranscriptionOutput {
        guard let recognizer = SFSpeechRecognizer(locale: input.locale), recognizer.supportsOnDeviceRecognition else {
            throw TranscriptionError.unavailable("On-device transcription isn't available for \(input.locale.identifier) on this device. Your audio is saved; you can choose another language or configure a remote transcription server.")
        }
        let status = await Self.requestAuthorization()
        guard status == .authorized else { throw TranscriptionError.permissionDenied }

        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("denote-sf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        // SFSpeechRecognizer has practical length limits; process ~50 s pieces with time offsets.
        let chunks = try await AudioTools.split(input.files, chunkSeconds: 50, into: temp)
        var pieces: [(start: Double, end: Double, text: String)] = []
        for (index, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            let request = SFSpeechURLRecognitionRequest(url: chunk.url)
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = false
            request.addsPunctuation = true
            let result = try await Self.recognize(recognizer: recognizer, request: request)
            if let result {
                for seg in result.bestTranscription.segments {
                    pieces.append((chunk.offset + seg.timestamp, chunk.offset + seg.timestamp + seg.duration, seg.substring))
                }
            }
            progress(Double(index + 1) / Double(chunks.count))
        }
        let segments = SegmentBuilder.finalize(SegmentBuilder.coalesce(pieces, maxSeconds: 15, maxGap: 1.0))
        guard !segments.isEmpty else { throw TranscriptionError.noSpeechDetected }
        return TranscriptionOutput(segments: segments, engineName: "Apple SFSpeechRecognizer (on-device)",
                                   localeIdentifier: input.locale.identifier, hasTimestamps: true)
    }

    static func requestAuthorization() async -> SFSpeechRecognizerAuthorizationStatus {
        let current = SFSpeechRecognizer.authorizationStatus()
        guard current == .notDetermined else { return current }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { continuation.resume(returning: $0) }
        }
    }

    private static func recognize(recognizer: SFSpeechRecognizer, request: SFSpeechURLRecognitionRequest) async throws -> SFSpeechRecognitionResult? {
        final class Box: @unchecked Sendable {
            var task: SFSpeechRecognitionTask?
            var resumed = false
            let lock = NSLock()
        }
        let box = Box()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<SFSpeechRecognitionResult?, Error>) in
                box.task = recognizer.recognitionTask(with: request) { result, error in
                    box.lock.lock()
                    defer { box.lock.unlock() }
                    guard !box.resumed else { return }
                    if let result, result.isFinal {
                        box.resumed = true
                        continuation.resume(returning: result)
                    } else if let error {
                        box.resumed = true
                        let nsError = error as NSError
                        // 1110 = no speech detected in this chunk; treat as empty, not fatal.
                        if nsError.code == 1110 || nsError.code == 203 {
                            continuation.resume(returning: nil)
                        } else {
                            continuation.resume(throwing: TranscriptionError.failed(error.localizedDescription))
                        }
                    }
                }
            }
        } onCancel: {
            box.task?.cancel()
        }
    }
}
