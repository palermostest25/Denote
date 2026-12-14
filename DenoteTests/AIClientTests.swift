import XCTest
@testable import Denote

final class EndpointURLTests: XCTestCase {
    func testNormalizesTrailingSlashesAndOperationPaths() throws {
        XCTAssertEqual(try EndpointURL.normalize("https://proxy.example/v1/").absoluteString, "https://proxy.example/v1")
        XCTAssertEqual(try EndpointURL.normalize("https://proxy.example/v1/chat/completions").absoluteString, "https://proxy.example/v1")
        XCTAssertEqual(try EndpointURL.normalize("  proxy.example/api/v1  ").absoluteString, "https://proxy.example/api/v1")
        XCTAssertEqual(try EndpointURL.normalize("https://proxy.example/custom/prefix/v1/models").absoluteString, "https://proxy.example/custom/prefix/v1")
    }

    func testDropsQueryAndFragment() throws {
        XCTAssertEqual(try EndpointURL.normalize("https://h.example/v1?key=secret#x").absoluteString, "https://h.example/v1")
    }

    func testRejectsInsecureRemoteHTTPButAllowsLAN() {
        XCTAssertThrowsError(try EndpointURL.normalize("http://api.example.com/v1")) {
            XCTAssertEqual($0 as? EndpointURLError, .insecureRemoteHTTP)
        }
        XCTAssertNoThrow(try EndpointURL.normalize("http://192.168.1.20:11434/v1"))
        XCTAssertNoThrow(try EndpointURL.normalize("http://mac-mini.local:11434/v1"))
        XCTAssertNoThrow(try EndpointURL.normalize("http://100.101.102.103:8317/v1"))
        XCTAssertThrowsError(try EndpointURL.normalize("ftp://x.example"))
        XCTAssertThrowsError(try EndpointURL.normalize(""))
    }

    func testEndpointAvoidsDuplicateV1() {
        let base = URL(string: "https://p.example/v1")!
        XCTAssertEqual(EndpointURL.endpoint(base: base, path: "chat/completions").absoluteString, "https://p.example/v1/chat/completions")
        XCTAssertEqual(EndpointURL.endpoint(base: base, path: "/v1/models").absoluteString, "https://p.example/v1/models")
        let custom = URL(string: "https://p.example/openai")!
        XCTAssertEqual(EndpointURL.endpoint(base: custom, path: "models").absoluteString, "https://p.example/openai/models")
    }
}

final class SSEParserTests: XCTestCase {
    func testFragmentedEventsAndDone() {
        var parser = SSEParser()
        var events: [SSEParser.Event] = []
        events += parser.feed("data: {\"a\":")
        XCTAssertTrue(events.isEmpty)
        events += parser.feed("1}\n\n: keep-alive\n\ndata: [DONE]\n\n")
        XCTAssertEqual(events, [.data("{\"a\":1}"), .done])
    }

    func testCRLFAndFinish() {
        var parser = SSEParser()
        var events = parser.feed("data: x\r\n")
        events += parser.finish()
        XCTAssertEqual(events, [.data("x")])
    }

    func testDeltaExtraction() throws {
        XCTAssertEqual(try ChatStreamChunk.delta(from: #"{"choices":[{"delta":{"content":"Hi"}}]}"#), "Hi")
        XCTAssertNil(try ChatStreamChunk.delta(from: #"{"choices":[{"delta":{}}]}"#))
        XCTAssertThrowsError(try ChatStreamChunk.delta(from: #"{"error":{"message":"bad"}}"#))
    }
}

final class OpenAIClientTests: XCTestCase {
    var sleeps: [Double] = []

    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
        sleeps = []
    }

    func makeClient(key: String? = "sk-test-secret-123456") -> OpenAICompatibleClient {
        OpenAICompatibleClient(baseURL: URL(string: "https://proxy.example/v1")!, apiKey: key, timeout: 10,
                               session: MockURLProtocol.session(), retry: RetryPolicy(maxAttempts: 3, baseDelay: 1, maxDelay: 10),
                               sleeper: { [weak self] seconds in self?.sleeps.append(seconds) })
    }

    func testListModelsSendsBearerAndParses() async throws {
        MockURLProtocol.handler = { _ in .init(body: Fixtures.json(["data": [["id": "gpt-b"], ["id": "gpt-a"], ["id": "gpt-a"]]])) }
        let models = try await makeClient().listModels()
        XCTAssertEqual(models, ["gpt-a", "gpt-b"])
        let request = try XCTUnwrap(MockURLProtocol.recorded().first)
        XCTAssertEqual(request.url?.absoluteString, "https://proxy.example/v1/models")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer sk-test-secret-123456")
    }

    func testNoAuthorizationHeaderWithoutKey() async throws {
        MockURLProtocol.handler = { _ in .init(body: Fixtures.json(["data": []])) }
        _ = try await makeClient(key: nil).listModels()
        XCTAssertNil(MockURLProtocol.recorded().first?.value(forHTTPHeaderField: "Authorization"))
    }

    func testChatPayloadIsMinimal() async throws {
        MockURLProtocol.handler = { _ in .init(body: Fixtures.completion("hello")) }
        let text = try await makeClient().complete(model: "m1", messages: [ChatMessagePayload(role: "user", content: "hi")])
        XCTAssertEqual(text, "hello")
        let body = try XCTUnwrap(MockURLProtocol.recorded().first?.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["model"] as? String, "m1")
        XCTAssertNil(json["temperature"], "temperature must be omitted unless configured")
        XCTAssertNil(json["response_format"])
        XCTAssertNil(json["tools"], "Denote never sends tools")
        XCTAssertNil(json["stream"])
    }

    func testUnauthorizedIsNotRetried() async {
        MockURLProtocol.handler = { _ in .init(status: 401, body: Fixtures.json(["error": ["message": "bad key sk-test-secret-123456"]])) }
        do {
            _ = try await makeClient().listModels()
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? AIClientError, .unauthorized(401))
        }
        XCTAssertEqual(MockURLProtocol.recorded().count, 1)
    }

    func testNotFoundMessage() async {
        MockURLProtocol.handler = { _ in .init(status: 404, body: Fixtures.json(["error": ["message": "model not found"]])) }
        do {
            _ = try await makeClient().complete(model: "x", messages: [])
            XCTFail("expected error")
        } catch let error as AIClientError {
            guard case .notFound(let message) = error else { return XCTFail("\(error)") }
            XCTAssertTrue(message.contains("model not found"))
        } catch { XCTFail("\(error)") }
    }

    func testRateLimitHonoursRetryAfterThenSucceeds() async throws {
        var count = 0
        MockURLProtocol.handler = { _ in
            count += 1
            if count == 1 { return .init(status: 429, headers: ["Retry-After": "3"], body: Data()) }
            return .init(body: Fixtures.completion("ok"))
        }
        let text = try await makeClient().complete(model: "m", messages: [])
        XCTAssertEqual(text, "ok")
        XCTAssertEqual(sleeps, [3])
    }

    func testServerErrorsRetryWithBackoffThenFail() async {
        MockURLProtocol.handler = { _ in .init(status: 503, body: Data("upstream down".utf8)) }
        do {
            _ = try await makeClient().complete(model: "m", messages: [])
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? AIClientError, .server(status: 503, message: "upstream down"))
        }
        XCTAssertEqual(MockURLProtocol.recorded().count, 3)
        XCTAssertEqual(sleeps, [1, 2])
    }

    func testMalformedAndEmptyResponses() async {
        MockURLProtocol.handler = { _ in .init(body: Data("not json".utf8)) }
        do { _ = try await makeClient().complete(model: "m", messages: []); XCTFail() } catch {
            guard case .malformedResponse = error as? AIClientError else { return XCTFail("\(error)") }
        }
        MockURLProtocol.handler = { _ in .init(body: Fixtures.completion("   ")) }
        do { _ = try await makeClient().complete(model: "m", messages: []); XCTFail() } catch {
            XCTAssertEqual(error as? AIClientError, .emptyResponse)
        }
    }

    func testErrorMessagesAreRedacted() {
        let http = HTTPURLResponse(url: URL(string: "https://x")!, statusCode: 500, httpVersion: nil, headerFields: nil)!
        let error = OpenAICompatibleClient.httpError(http, body: Fixtures.json(["error": ["message": "Authorization: Bearer abcdefghijkl failed"]]))
        XCTAssertFalse(error.localizedDescription.contains("abcdefghijkl"))
    }

    func testStreamingDeltas() async throws {
        let events = [
            "data: {\"choices\":[{\"delta\":{\"role\":\"assistant\"}}]}\n\n",
            "data: {\"choices\":[{\"delta\":{\"content\":\"Hel\"}}]}\n\n",
            "data: {\"choices\":[{\"delta\":{\"content\":\"lo [S2]\"}}]}\n\n",
            "data: [DONE]\n\n",
        ]
        MockURLProtocol.handler = { _ in .init(headers: ["Content-Type": "text/event-stream"], chunks: events.map { Data($0.utf8) }) }
        var text = ""
        for try await delta in makeClient().stream(model: "m", messages: []) { text += delta }
        XCTAssertEqual(text, "Hello [S2]")
        let body = try XCTUnwrap(MockURLProtocol.recorded().first?.httpBody)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: body) as? [String: Any])
        XCTAssertEqual(json["stream"] as? Bool, true)
    }

    func testStreamingFallsBackToNonStreamingJSON() async throws {
        MockURLProtocol.handler = { _ in .init(body: Fixtures.completion("whole answer")) }
        var text = ""
        for try await delta in makeClient().stream(model: "m", messages: []) { text += delta }
        XCTAssertEqual(text, "whole answer")
    }

    func testStreamingHTTPErrorSurfaces() async {
        MockURLProtocol.handler = { _ in .init(status: 401, body: Data()) }
        do {
            for try await _ in makeClient().stream(model: "m", messages: []) {}
            XCTFail("expected error")
        } catch {
            XCTAssertEqual(error as? AIClientError, .unauthorized(401))
        }
    }

    func testCancellationStopsRequest() async {
        MockURLProtocol.handler = { _ in .init(body: Fixtures.completion("late")) }
        let client = makeClient()
        let task = Task { try await client.complete(model: "m", messages: []) }
        task.cancel()
        do {
            _ = try await task.value
        } catch {
            XCTAssertEqual(error as? AIClientError, .cancelled)
        }
    }

    func testRetryPolicyCapsDelay() {
        let policy = RetryPolicy(maxAttempts: 5, baseDelay: 2, maxDelay: 5)
        XCTAssertEqual(policy.delay(forAttempt: 1, retryAfter: nil), 2)
        XCTAssertEqual(policy.delay(forAttempt: 3, retryAfter: nil), 5)
        XCTAssertEqual(policy.delay(forAttempt: 1, retryAfter: 100), 5)
    }
}
