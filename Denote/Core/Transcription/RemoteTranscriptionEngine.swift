import Foundation

/// OpenAI-compatible `POST {base}/audio/transcriptions` (e.g. a self-hosted faster-whisper / WhisperX
/// server). Audio is uploaded, so this engine is only used when the user explicitly enables it.
struct RemoteTranscriptionEngine: TranscriptionEngine {
    let profile: RemoteTranscriptionProfile
    let apiKey: String?
    var session: URLSession = AISessionFactory.shared
    var displayName: String?
    /// When set, a missing API key makes the engine unavailable with this message.
    var missingKeyMessage: String?
    var sleeper: @Sendable (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }

    var name: String { displayName ?? "Remote (\(profile.model))" }

    func availability(for locale: Locale) async -> EngineAvailability {
        guard profile.enabled else { return .unavailable("Remote transcription is turned off.") }
        if let missingKeyMessage, (apiKey ?? "").isEmpty { return .unavailable(missingKeyMessage) }
        do {
            _ = try EndpointURL.normalize(profile.baseURL)
            return .available
        } catch {
            return .unavailable(error.localizedDescription)
        }
    }

    func prepareAssets(for locale: Locale, progress: @escaping @Sendable (Double) -> Void) async throws {}

    func transcribe(_ input: TranscriptionInput, progress: @escaping @Sendable (Double) -> Void) async throws -> TranscriptionOutput {
        guard profile.enabled else { throw TranscriptionError.unavailable("Remote transcription is turned off.") }
        if let missingKeyMessage, (apiKey ?? "").isEmpty { throw TranscriptionError.unavailable(missingKeyMessage) }
        let base: URL
        do { base = try EndpointURL.normalize(profile.baseURL) } catch {
            throw TranscriptionError.unavailable(error.localizedDescription)
        }
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("denote-remote-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: temp) }
        let chunks = try await AudioTools.split(input.files, chunkSeconds: max(60, profile.chunkMinutes * 60), into: temp)
        var pieces: [(start: Double, end: Double, text: String, speaker: String?)] = []
        var allTimed = true
        let language = input.locale.language.languageCode?.identifier
        for (index, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            let data = try Data(contentsOf: chunk.url)
            let response = try await uploadWithRetry(audio: data, filename: chunk.url.lastPathComponent, base: base, language: language)
            let parsed = try Self.parse(response)
            if parsed.timed {
                pieces.append(contentsOf: parsed.segments.map { (chunk.offset + $0.start, chunk.offset + $0.end, $0.text, $0.speaker) })
            } else {
                allTimed = false
                // Text-only response: one segment for the whole chunk; no invented timestamps inside it.
                let duration = await AudioTools.duration(of: chunk.url) ?? 0
                pieces.append((chunk.offset, chunk.offset + duration, parsed.segments.first?.text ?? "", nil))
            }
            progress(Double(index + 1) / Double(chunks.count))
        }
        let segments = SegmentBuilder.finalize(pieces)
        guard !segments.isEmpty else { throw TranscriptionError.noSpeechDetected }
        return TranscriptionOutput(segments: segments, engineName: name, localeIdentifier: language, hasTimestamps: allTimed)
    }

    /// Retries rate limits (honouring Retry-After, e.g. Groq's free tier) and transient server errors.
    func uploadWithRetry(audio: Data, filename: String, base: URL, language: String?) async throws -> Data {
        var attempt = 0
        while true {
            attempt += 1
            do {
                return try await upload(audio: audio, filename: filename, base: base, language: language)
            } catch let error as RemoteUploadError {
                guard error.isRetryable, attempt < 5 else { throw TranscriptionError.failed(error.message) }
                let wait = min(max(error.retryAfter ?? pow(2, Double(attempt)), 1), 60)
                try await sleeper(wait)
            }
        }
    }

    func upload(audio: Data, filename: String, base: URL, language: String?) async throws -> Data {
        let boundary = "denote-\(UUID().uuidString)"
        var request = URLRequest(url: EndpointURL.endpoint(base: base, path: "audio/transcriptions"), timeoutInterval: profile.timeoutSeconds)
        request.httpMethod = "POST"
        request.setValue("multipart/form-data; boundary=\(boundary)", forHTTPHeaderField: "Content-Type")
        if let apiKey, !apiKey.isEmpty { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        var fields = [("model", profile.model), ("response_format", "verbose_json"), ("timestamp_granularities[]", "segment")]
        if let language { fields.append(("language", language)) }
        request.httpBody = Self.multipartBody(boundary: boundary, fields: fields, fileField: "file", filename: filename,
                                              mimeType: "audio/mp4", fileData: audio)
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw TranscriptionError.failed("Not an HTTP response") }
            guard (200..<300).contains(http.statusCode) else {
                let mapped = OpenAICompatibleClient.httpError(http, body: data)
                var message = mapped.localizedDescription
                if http.statusCode == 413 { message = "The audio chunk was too large for the server (HTTP 413). Lower the chunk length." }
                if http.statusCode == 401 || http.statusCode == 403 { message = "The transcription server rejected the API key (HTTP \(http.statusCode))." }
                let retryAfter = (http.value(forHTTPHeaderField: "Retry-After")).flatMap(Double.init)
                throw RemoteUploadError(message: message, isRetryable: http.statusCode == 429 || http.statusCode >= 500,
                                        retryAfter: retryAfter)
            }
            return data
        } catch let error as TranscriptionError {
            throw error
        } catch let error as RemoteUploadError {
            throw error
        } catch {
            let mapped = OpenAICompatibleClient.map(error)
            if mapped == .cancelled { throw TranscriptionError.cancelled }
            throw RemoteUploadError(message: mapped.localizedDescription, isRetryable: mapped == .timeout, retryAfter: nil)
        }
    }

    static func multipartBody(boundary: String, fields: [(String, String)], fileField: String, filename: String,
                              mimeType: String, fileData: Data) -> Data {
        var body = Data()
        for (name, value) in fields {
            body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(name)\"\r\n\r\n\(value)\r\n".utf8))
        }
        body.append(Data("--\(boundary)\r\nContent-Disposition: form-data; name=\"\(fileField)\"; filename=\"\(filename)\"\r\nContent-Type: \(mimeType)\r\n\r\n".utf8))
        body.append(fileData)
        body.append(Data("\r\n--\(boundary)--\r\n".utf8))
        return body
    }

    struct Parsed {
        var segments: [(start: Double, end: Double, text: String, speaker: String?)]
        var timed: Bool
    }

    /// Accepts verbose_json (with segments, optional `speaker`), plain json `{text}`, or plain text.
    static func parse(_ data: Data) throws -> Parsed {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let segments = obj["segments"] as? [[String: Any]], !segments.isEmpty {
                let mapped: [(Double, Double, String, String?)] = segments.compactMap { seg in
                    guard let text = seg["text"] as? String,
                          let start = (seg["start"] as? NSNumber)?.doubleValue,
                          let end = (seg["end"] as? NSNumber)?.doubleValue else { return nil }
                    return (start, end, text, seg["speaker"] as? String)
                }
                if !mapped.isEmpty { return Parsed(segments: mapped, timed: true) }
            }
            if let text = obj["text"] as? String {
                return Parsed(segments: [(0, 0, text, nil)], timed: false)
            }
            throw TranscriptionError.failed("Unexpected transcription response format.")
        }
        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !text.isEmpty else { throw TranscriptionError.noSpeechDetected }
        return Parsed(segments: [(0, 0, text, nil)], timed: false)
    }
}

struct RemoteUploadError: Error {
    var message: String
    var isRetryable: Bool
    var retryAfter: Double?
}
