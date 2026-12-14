import XCTest
@testable import Denote

final class ModelCatalogTests: XCTestCase {
    func testParsesOpenAIShapeAndSkipsBadEntries() throws {
        let data = Fixtures.json(["object": "list", "data": [
            ["id": "gpt-4o", "owned_by": "openai"],
            ["id": "claude-sonnet-4-5"],
            ["object": "model"],            // no id: skipped, not fatal
            ["id": "gpt-4o"],               // duplicate
            ["id": "  "],                   // blank
        ]])
        let models = try OpenAICompatibleClient.parseModelList(data)
        XCTAssertEqual(models.map(\.id), ["claude-sonnet-4-5", "gpt-4o"])
        XCTAssertEqual(models.last?.ownedBy, "openai")
    }

    func testParsesOllamaAndBareArrays() throws {
        let ollama = try OpenAICompatibleClient.parseModelList(Fixtures.json(["models": [["name": "llama3.2:3b"], ["model": "qwen2.5:7b"]]]))
        XCTAssertEqual(ollama.map(\.id), ["llama3.2:3b", "qwen2.5:7b"])
        let strings = try OpenAICompatibleClient.parseModelList(Data(#"["b-model","a-model"]"#.utf8))
        XCTAssertEqual(strings.map(\.id), ["a-model", "b-model"])
    }

    func testNaturalSortOrder() throws {
        let models = try OpenAICompatibleClient.parseModelList(Fixtures.json(["data": [["id": "model-10"], ["id": "model-9"]]]))
        XCTAssertEqual(models.map(\.id), ["model-9", "model-10"])
    }

    func testRejectsNonJSON() {
        XCTAssertThrowsError(try OpenAICompatibleClient.parseModelList(Data("<html>".utf8)))
        XCTAssertThrowsError(try OpenAICompatibleClient.parseModelList(Fixtures.json(["error": "nope"])))
    }

    func testFamilies() {
        XCTAssertEqual(ModelCatalog.family(for: "claude-opus-4-1", ownedBy: nil), "Anthropic")
        XCTAssertEqual(ModelCatalog.family(for: "gpt-5-codex", ownedBy: nil), "OpenAI")
        XCTAssertEqual(ModelCatalog.family(for: "o3-mini", ownedBy: nil), "OpenAI")
        XCTAssertEqual(ModelCatalog.family(for: "gemini-2.5-pro", ownedBy: "google"), "Google")
        XCTAssertEqual(ModelCatalog.family(for: "openai/gpt-oss-120b", ownedBy: nil), "OpenAI")
        XCTAssertEqual(ModelCatalog.family(for: "meta-llama/llama-4-scout", ownedBy: nil), "Meta")
        XCTAssertEqual(ModelCatalog.family(for: "llama-3.3-70b-versatile", ownedBy: "Meta"), "Meta")
        XCTAssertEqual(ModelCatalog.family(for: "whisper-large-v3", ownedBy: nil), ModelCatalog.nonChatFamily)
        XCTAssertEqual(ModelCatalog.family(for: "text-embedding-3-small", ownedBy: nil), ModelCatalog.nonChatFamily)
        XCTAssertEqual(ModelCatalog.family(for: "my-finetune", ownedBy: nil), ModelCatalog.otherFamily)
    }

    func testSearchMatchesAllTerms() {
        let m = ModelInfo(id: "gpt-4o-mini", ownedBy: "openai")
        XCTAssertTrue(ModelCatalog.matches(m, query: "gpt 4o"))
        XCTAssertTrue(ModelCatalog.matches(m, query: "MINI"))
        XCTAssertTrue(ModelCatalog.matches(m, query: "openai"))
        XCTAssertFalse(ModelCatalog.matches(m, query: "gpt claude"))
        XCTAssertTrue(ModelCatalog.matches(m, query: "  "))
    }

    func testGroupingOrdersOtherAndNonChatLast() {
        let models = ["whisper-1", "zeta-custom", "gpt-4o", "claude-3-haiku", "gemini-2.0-flash"].map { ModelInfo(id: $0, ownedBy: nil) }
        let groups = ModelCatalog.grouped(models)
        XCTAssertEqual(groups.map(\.name), ["Anthropic", "Google", "OpenAI", ModelCatalog.otherFamily, ModelCatalog.nonChatFamily])
        XCTAssertEqual(ModelCatalog.grouped(models, query: "gpt").map(\.name), ["OpenAI"])
    }

    func testSuggestedModelPrefersRecentThenKnownGood() {
        let models = ["text-embedding-3-small", "gpt-4o", "claude-sonnet-4-5", "claude-sonnet-4"].map { ModelInfo(id: $0, ownedBy: nil) }
        XCTAssertEqual(ProviderEditorView.suggestedModel(from: models, recents: ["gpt-4o"]), "gpt-4o")
        XCTAssertEqual(ProviderEditorView.suggestedModel(from: models, recents: ["missing"]), "claude-sonnet-4-5")
        XCTAssertNil(ProviderEditorView.suggestedModel(from: [ModelInfo(id: "a", ownedBy: nil), ModelInfo(id: "b", ownedBy: nil)], recents: []))
    }

    @MainActor
    func testRecentModelsAndSetModel() {
        let settings = SettingsStore(defaults: UserDefaults(suiteName: "denote-models-\(UUID().uuidString)")!)
        let profile = AIProfile(name: "P", preset: .custom, baseURL: "https://x.example/v1", model: "old")
        settings.upsert(profile)
        settings.setModel(" new-model ", for: profile.id)
        XCTAssertEqual(settings.defaultProfile?.model, "new-model")
        for i in 0..<10 { settings.noteRecentModel("m\(i)") }
        settings.noteRecentModel("m3")
        XCTAssertEqual(settings.recentModels.first, "m3")
        XCTAssertEqual(settings.recentModels.count, 6)
        XCTAssertEqual(Set(settings.recentModels).count, 6)
    }

    @MainActor
    func testOldProfilesStillDecode() throws {
        // A profile saved by 0.2.0 (no new fields) must still load after upgrading.
        let suite = "denote-compat-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        let legacy = #"[{"id":"9F1C2D3E-1111-2222-3333-444455556666","name":"Proxy","preset":"cliProxyAPI","baseURL":"https://p.example/v1","model":"m","contextBudgetChars":24000,"timeoutSeconds":120,"useStreaming":true,"requestJSONMode":false}]"#
        defaults.set(Data(legacy.utf8), forKey: SettingsStore.Keys.profiles)
        let settings = SettingsStore(defaults: defaults)
        XCTAssertEqual(settings.profiles.count, 1)
        XCTAssertEqual(settings.profiles.first?.model, "m")
        XCTAssertEqual(settings.librarySort, .newest)
        XCTAssertTrue(settings.showLiveActivity)
        XCTAssertFalse(settings.cloudFallback, "uploading audio must stay opt-in")
        XCTAssertEqual(settings.groqModel, "whisper-large-v3-turbo")
    }
}

final class RemoteRetryTests: XCTestCase {
    override func setUp() {
        super.setUp()
        MockURLProtocol.reset()
    }

    func makeEngine(key: String? = "gsk_test") -> RemoteTranscriptionEngine {
        var engine = RemoteTranscriptionEngine(
            profile: RemoteTranscriptionProfile(baseURL: GroqDefaults.baseURL, model: "whisper-large-v3-turbo",
                                                timeoutSeconds: 30, chunkMinutes: 8, enabled: true),
            apiKey: key, session: MockURLProtocol.session(), displayName: "Groq",
            missingKeyMessage: "Add your Groq API key.")
        engine.sleeper = { _ in }
        return engine
    }

    func testRetriesRateLimitThenSucceeds() async throws {
        let counter = Counter()
        MockURLProtocol.handler = { _ in
            if counter.next() == 1 { return .init(status: 429, headers: ["Retry-After": "2"], body: Fixtures.json(["error": ["message": "rate"]])) }
            return .init(body: Fixtures.json(["text": "hi", "segments": [["start": 0, "end": 1, "text": "hi"]]]))
        }
        let data = try await makeEngine().uploadWithRetry(audio: Data([1, 2, 3]), filename: "a.m4a",
                                                          base: URL(string: GroqDefaults.baseURL)!, language: "en")
        XCTAssertEqual(try RemoteTranscriptionEngine.parse(data).segments.first?.text, "hi")
        XCTAssertEqual(MockURLProtocol.recorded().count, 2)
        let request = try XCTUnwrap(MockURLProtocol.recorded().first)
        XCTAssertEqual(request.url?.absoluteString, "https://api.groq.com/openai/v1/audio/transcriptions")
        XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer gsk_test")
    }

    func testDoesNotRetryBadKey() async {
        MockURLProtocol.handler = { _ in .init(status: 401, body: Fixtures.json(["error": ["message": "invalid"]])) }
        do {
            _ = try await makeEngine().uploadWithRetry(audio: Data([1]), filename: "a.m4a",
                                                       base: URL(string: GroqDefaults.baseURL)!, language: nil)
            XCTFail("expected failure")
        } catch {
            XCTAssertTrue(error.localizedDescription.contains("API key"), error.localizedDescription)
        }
        XCTAssertEqual(MockURLProtocol.recorded().count, 1)
    }

    func testMissingGroqKeyIsUnavailable() async {
        let availability = await makeEngine(key: nil).availability(for: Locale(identifier: "en_AU"))
        XCTAssertEqual(availability, .unavailable("Add your Groq API key."))
    }
}

final class Counter: @unchecked Sendable {
    private let lock = NSLock()
    private var value = 0
    func next() -> Int { lock.lock(); defer { lock.unlock() }; value += 1; return value }
}
