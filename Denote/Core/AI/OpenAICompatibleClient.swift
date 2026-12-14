import Foundation

enum AIClientError: LocalizedError, Equatable {
    case notConfigured(String)
    case unauthorized(Int)
    case notFound(String)
    case rateLimited(retryAfter: Double?)
    case server(status: Int, message: String)
    case malformedResponse(String)
    case emptyResponse
    case timeout
    case offline(String)
    case cancelled

    var errorDescription: String? {
        switch self {
        case .notConfigured(let detail): return detail
        case .unauthorized(let status):
            return "The server rejected the API key (HTTP \(status)). Check the key in Settings › AI Providers."
        case .notFound(let detail):
            return "Not found (HTTP 404). Check the base URL and model ID. \(detail)"
        case .rateLimited(let retryAfter):
            if let retryAfter { return "Rate limited. Try again in \(Int(retryAfter.rounded(.up))) s." }
            return "Rate limited by the provider. Try again shortly."
        case .server(let status, let message):
            return "Server error (HTTP \(status)): \(message)"
        case .malformedResponse(let detail): return "The server returned an unexpected response: \(detail)"
        case .emptyResponse: return "The model returned an empty response."
        case .timeout: return "The request timed out."
        case .offline(let detail): return "Couldn't reach the server: \(detail)"
        case .cancelled: return "Cancelled."
        }
    }

    var isTransient: Bool {
        switch self {
        case .rateLimited, .timeout: return true
        case .server(let status, _): return status >= 500
        default: return false
        }
    }
}

struct ChatMessagePayload: Codable, Equatable, Sendable {
    var role: String
    var content: String
}

struct RetryPolicy: Sendable {
    var maxAttempts: Int = 3
    var baseDelay: Double = 1.0
    var maxDelay: Double = 20.0

    func delay(forAttempt attempt: Int, retryAfter: Double?) -> Double {
        if let retryAfter { return min(max(retryAfter, 0), maxDelay) }
        return min(baseDelay * pow(2, Double(attempt - 1)), maxDelay)
    }
}

/// Minimal OpenAI-compatible client: `GET /models` and `POST /chat/completions` (optionally streaming).
/// No tool calling is ever sent; transcript text is the only user content.
final class OpenAICompatibleClient: @unchecked Sendable {
    let baseURL: URL
    let apiKey: String?
    let timeout: Double
    let session: URLSession
    let retry: RetryPolicy
    let sleeper: @Sendable (Double) async throws -> Void

    init(baseURL: URL, apiKey: String?, timeout: Double = 120, session: URLSession = .shared,
         retry: RetryPolicy = RetryPolicy(),
         sleeper: @escaping @Sendable (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1_000_000_000)) }) {
        self.baseURL = baseURL
        self.apiKey = apiKey?.isEmpty == true ? nil : apiKey
        self.timeout = timeout
        self.session = session
        self.retry = retry
        self.sleeper = sleeper
    }

    // MARK: Requests

    func makeRequest(path: String, method: String, body: Data?) -> URLRequest {
        var request = URLRequest(url: EndpointURL.endpoint(base: baseURL, path: path), timeoutInterval: timeout)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let body {
            request.httpBody = body
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if let apiKey { request.setValue("Bearer \(apiKey)", forHTTPHeaderField: "Authorization") }
        return request
    }

    static func chatBody(model: String, messages: [ChatMessagePayload], stream: Bool,
                         temperature: Double?, jsonMode: Bool) throws -> Data {
        var body: [String: Any] = [
            "model": model,
            "messages": messages.map { ["role": $0.role, "content": $0.content] },
        ]
        if stream { body["stream"] = true }
        if let temperature { body["temperature"] = temperature }
        if jsonMode { body["response_format"] = ["type": "json_object"] }
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])
    }

    // MARK: Models

    func listModels() async throws -> [String] {
        try await listModelInfos().map(\.id)
    }

    func listModelInfos() async throws -> [ModelInfo] {
        let request = makeRequest(path: "models", method: "GET", body: nil)
        let data = try await sendWithRetry(request)
        return try Self.parseModelList(data)
    }

    /// Accepts the shapes real servers return: OpenAI `{"data":[{"id":…}]}`, Ollama-style
    /// `{"models":[{"name":…}]}`, a bare array of objects or strings. Entries without an id are skipped
    /// rather than failing the whole list.
    static func parseModelList(_ data: Data) throws -> [ModelInfo] {
        guard let json = try? JSONSerialization.jsonObject(with: data) else {
            throw AIClientError.malformedResponse("model list was not JSON")
        }
        let items: [Any]
        if let dict = json as? [String: Any] {
            if let list = dict["data"] as? [Any] { items = list }
            else if let list = dict["models"] as? [Any] { items = list }
            else if let nested = dict["data"] as? [String: Any], let list = nested["models"] as? [Any] { items = list }
            else { throw AIClientError.malformedResponse("model list had no \"data\" array") }
        } else if let list = json as? [Any] {
            items = list
        } else {
            throw AIClientError.malformedResponse("model list was not in the expected format")
        }
        var seen = Set<String>()
        var result: [ModelInfo] = []
        for item in items {
            var id: String?
            var owner: String?
            if let string = item as? String {
                id = string
            } else if let object = item as? [String: Any] {
                id = (object["id"] as? String) ?? (object["name"] as? String) ?? (object["model"] as? String)
                owner = (object["owned_by"] as? String) ?? (object["provider"] as? String)
            }
            guard let raw = id?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty, seen.insert(raw).inserted else { continue }
            result.append(ModelInfo(id: raw, ownedBy: owner?.isEmpty == true ? nil : owner))
        }
        return result.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending }
    }

    // MARK: Chat

    func complete(model: String, messages: [ChatMessagePayload], temperature: Double? = nil, jsonMode: Bool = false) async throws -> String {
        let body = try Self.chatBody(model: model, messages: messages, stream: false, temperature: temperature, jsonMode: jsonMode)
        let data = try await sendWithRetry(makeRequest(path: "chat/completions", method: "POST", body: body))
        return try Self.parseCompletion(data)
    }

    static func parseCompletion(_ data: Data) throws -> String {
        struct Response: Decodable {
            struct Choice: Decodable {
                struct Message: Decodable { let content: String? }
                let message: Message?
                let text: String?
            }
            let choices: [Choice]?
        }
        guard let response = try? JSONDecoder().decode(Response.self, from: data) else {
            throw AIClientError.malformedResponse("could not decode chat completion")
        }
        guard let choice = response.choices?.first else { throw AIClientError.malformedResponse("no choices") }
        let text = (choice.message?.content ?? choice.text ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw AIClientError.emptyResponse }
        return text
    }

    /// Streams content deltas. If the server ignores `stream` and returns JSON, falls back to one delta.
    func stream(model: String, messages: [ChatMessagePayload], temperature: Double? = nil) -> AsyncThrowingStream<String, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let body = try Self.chatBody(model: model, messages: messages, stream: true, temperature: temperature, jsonMode: false)
                    var request = makeRequest(path: "chat/completions", method: "POST", body: body)
                    request.setValue("text/event-stream, application/json", forHTTPHeaderField: "Accept")
                    let (bytes, response) = try await performBytes(request)
                    let contentType = (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "Content-Type") ?? ""
                    if !contentType.lowercased().contains("event-stream") {
                        var data = Data()
                        for try await byte in bytes { data.append(byte) }
                        continuation.yield(try Self.parseCompletion(data))
                        continuation.finish()
                        return
                    }
                    var parser = SSEParser()
                    var receivedAny = false
                    var finished = false
                    for try await line in bytes.lines {
                        try Task.checkCancellation()
                        for event in parser.consume(line: line) + parser.flush() {
                            switch event {
                            case .done:
                                finished = true
                            case .data(let json):
                                if let delta = try ChatStreamChunk.delta(from: json), !delta.isEmpty {
                                    receivedAny = true
                                    continuation.yield(delta)
                                }
                            }
                        }
                        if finished { break }
                    }
                    if !finished {
                        for event in parser.finish() {
                            if case .data(let json) = event, let delta = try ChatStreamChunk.delta(from: json), !delta.isEmpty {
                                receivedAny = true
                                continuation.yield(delta)
                            }
                        }
                    }
                    if !receivedAny { throw AIClientError.emptyResponse }
                    continuation.finish()
                } catch is CancellationError {
                    continuation.finish(throwing: AIClientError.cancelled)
                } catch {
                    continuation.finish(throwing: Self.map(error))
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    // MARK: Transport

    private func performBytes(_ request: URLRequest) async throws -> (URLSession.AsyncBytes, URLResponse) {
        var attempt = 1
        while true {
            do {
                let (bytes, response) = try await session.bytes(for: request)
                if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
                    var data = Data()
                    for try await byte in bytes {
                        data.append(byte)
                        if data.count > 64_000 { break }
                    }
                    throw Self.httpError(http, body: data)
                }
                return (bytes, response)
            } catch {
                let mapped = Self.map(error)
                guard mapped.isTransient, attempt < retry.maxAttempts else { throw mapped }
                try await sleeper(retry.delay(forAttempt: attempt, retryAfter: Self.retryAfter(mapped)))
                attempt += 1
            }
        }
    }

    func sendWithRetry(_ request: URLRequest) async throws -> Data {
        var attempt = 1
        while true {
            do {
                try Task.checkCancellation()
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else { throw AIClientError.malformedResponse("not HTTP") }
                guard (200..<300).contains(http.statusCode) else { throw Self.httpError(http, body: data) }
                return data
            } catch {
                let mapped = Self.map(error)
                guard mapped.isTransient, attempt < retry.maxAttempts else { throw mapped }
                try await sleeper(retry.delay(forAttempt: attempt, retryAfter: Self.retryAfter(mapped)))
                attempt += 1
            }
        }
    }

    private static func retryAfter(_ error: AIClientError) -> Double? {
        if case .rateLimited(let value) = error { return value }
        return nil
    }

    static func httpError(_ http: HTTPURLResponse, body: Data) -> AIClientError {
        let message = Redactor.redact(extractMessage(body) ?? HTTPURLResponse.localizedString(forStatusCode: http.statusCode))
        switch http.statusCode {
        case 401, 403: return .unauthorized(http.statusCode)
        case 404: return .notFound(message)
        case 429:
            let header = http.value(forHTTPHeaderField: "Retry-After")
            return .rateLimited(retryAfter: header.flatMap(Double.init))
        default: return .server(status: http.statusCode, message: message)
        }
    }

    static func extractMessage(_ data: Data) -> String? {
        if let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            if let err = obj["error"] as? [String: Any], let message = err["message"] as? String { return String(message.prefix(300)) }
            if let message = obj["error"] as? String { return String(message.prefix(300)) }
            if let message = obj["message"] as? String { return String(message.prefix(300)) }
        }
        let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : String(text.prefix(300))
    }

    static func map(_ error: Error) -> AIClientError {
        if let error = error as? AIClientError { return error }
        if error is CancellationError { return .cancelled }
        if let urlError = error as? URLError {
            switch urlError.code {
            case .cancelled: return .cancelled
            case .timedOut: return .timeout
            case .notConnectedToInternet, .networkConnectionLost, .cannotFindHost, .cannotConnectToHost, .dnsLookupFailed:
                return .offline(urlError.localizedDescription)
            case .secureConnectionFailed, .serverCertificateUntrusted, .serverCertificateHasBadDate, .serverCertificateNotYetValid, .serverCertificateHasUnknownRoot:
                return .offline("TLS failed: \(urlError.localizedDescription). Denote never disables certificate checks.")
            case .appTransportSecurityRequiresSecureConnection:
                return .offline("This address requires HTTPS.")
            default: return .offline(urlError.localizedDescription)
            }
        }
        return .offline(Redactor.redact(error.localizedDescription))
    }
}

/// Prevents the Authorization header from following redirects to another host.
final class SafeRedirectDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest) async -> URLRequest? {
        guard let original = task.originalRequest?.url, let target = request.url else { return nil }
        if original.host == target.host && original.scheme == target.scheme { return request }
        var stripped = request
        stripped.setValue(nil, forHTTPHeaderField: "Authorization")
        return stripped
    }
}

enum AISessionFactory {
    static let shared: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.httpCookieStorage = nil
        config.urlCache = nil
        return URLSession(configuration: config, delegate: SafeRedirectDelegate(), delegateQueue: nil)
    }()
}
