import Foundation
@testable import Denote

/// Intercepts URLSession requests so the AI client can be tested without a network.
final class MockURLProtocol: URLProtocol {
    struct Response {
        var status: Int = 200
        var headers: [String: String] = ["Content-Type": "application/json"]
        var body: Data = Data()
        var chunks: [Data]? = nil
        var error: Error? = nil
    }

    nonisolated(unsafe) static var handler: ((URLRequest) -> Response)?
    nonisolated(unsafe) static var requests: [URLRequest] = []
    static let lock = NSLock()

    static func reset() {
        lock.lock(); defer { lock.unlock() }
        handler = nil
        requests = []
    }

    static func recorded() -> [URLRequest] {
        lock.lock(); defer { lock.unlock() }
        return requests
    }

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        var captured = request
        if captured.httpBody == nil, let stream = request.httpBodyStream {
            captured.httpBody = Self.readAll(stream)
        }
        Self.lock.lock()
        Self.requests.append(captured)
        let handler = Self.handler
        Self.lock.unlock()
        guard let response = handler?(captured) else {
            client?.urlProtocol(self, didFailWithError: URLError(.badServerResponse))
            return
        }
        if let error = response.error {
            client?.urlProtocol(self, didFailWithError: error)
            return
        }
        let http = HTTPURLResponse(url: request.url!, statusCode: response.status, httpVersion: "HTTP/1.1", headerFields: response.headers)!
        client?.urlProtocol(self, didReceive: http, cacheStoragePolicy: .notAllowed)
        for chunk in response.chunks ?? [response.body] {
            client?.urlProtocol(self, didLoad: chunk)
        }
        client?.urlProtocolDidFinishLoading(self)
    }

    override func stopLoading() {}

    static func readAll(_ stream: InputStream) -> Data {
        stream.open()
        defer { stream.close() }
        var data = Data()
        var buffer = [UInt8](repeating: 0, count: 4096)
        while stream.hasBytesAvailable {
            let n = stream.read(&buffer, maxLength: buffer.count)
            if n <= 0 { break }
            data.append(buffer, count: n)
        }
        return data
    }

    static func session() -> URLSession {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [MockURLProtocol.self]
        return URLSession(configuration: config)
    }
}

enum Fixtures {
    /// Synthetic transcript – no real recordings are ever used in tests.
    static func segments(_ count: Int, wordsEach: Int = 12) -> [TranscriptSegment] {
        (1...count).map { i in
            let words = (0..<wordsEach).map { "word\(($0 + i) % 17)" }.joined(separator: " ")
            return TranscriptSegment(id: i, start: Double(i - 1) * 5, end: Double(i) * 5, text: "Segment \(i) \(words).")
        }
    }

    static func json(_ object: Any) -> Data {
        try! JSONSerialization.data(withJSONObject: object)
    }

    static func completion(_ text: String) -> Data {
        json(["choices": [["message": ["role": "assistant", "content": text]]]])
    }

    static func tempDirectory() -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("denote-tests-\(UUID().uuidString)", isDirectory: true)
        try! FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }
}

/// A recording backend that writes nothing and reports deterministic durations.
final class MockRecordingBackend: RecordingBackend {
    var onSegmentsChanged: (([String]) -> Void)?
    var recordedDuration: Double = 0
    var currentLevel: Float = 0.5
    var segmentNames: [String] = []
    var calls: [String] = []
    var failStart = false
    var failResume = false

    func start(directory: URL) throws {
        calls.append("start")
        if failStart { throw RecordingBackendError.noInput }
        segmentNames = ["segment-0001.m4a"]
    }
    func pause() { calls.append("pause") }
    func resume() throws {
        calls.append("resume")
        if failResume { throw RecordingBackendError.noInput }
    }
    func suspendForInterruption() { calls.append("suspend") }
    func rebuildAfterReset() { calls.append("rebuild") }
    func stop() { calls.append("stop") }
}

final class MockAudioSession: AudioSessionControlling {
    var microphonePermission: MicrophonePermission = .granted
    var grantOnRequest = true
    var activations = 0
    var deactivations = 0

    func requestMicrophonePermission() async -> Bool {
        microphonePermission = grantOnRequest ? .granted : .denied
        return grantOnRequest
    }
    func activateForRecording() throws { activations += 1 }
    func activateForPlayback() throws {}
    func deactivate() { deactivations += 1 }
    var currentInputName: String { "Test Mic" }
}
