import XCTest
@testable import Denote

final class SetupHintsTests: XCTestCase {
    func testRecognisesGroqKeys() {
        XCTAssertTrue(SetupHints.looksLikeGroqKey("  gsk_abc123 "))
        XCTAssertFalse(SetupHints.looksLikeGroqKey("sk-proxy-key"))
        XCTAssertNil(SetupHints.groqKeyWarning(""))
        XCTAssertNil(SetupHints.groqKeyWarning("gsk_abc"))
        XCTAssertNotNil(SetupHints.groqKeyWarning("my-cliproxy-key"))
    }

    func testWarnsWhenGroqIsUsedAsTheAssistant() {
        XCTAssertNotNil(SetupHints.aiWarning(key: "gsk_abc", baseURL: "https://proxy.example.com/v1"))
        XCTAssertNotNil(SetupHints.aiWarning(key: "", baseURL: "https://api.groq.com/openai/v1"))
        XCTAssertNil(SetupHints.aiWarning(key: "proxy-key", baseURL: "https://proxy.example.com/v1"))
    }

    func testNormalizesServerAddresses() {
        XCTAssertEqual(SetupHints.normalizedServerAddress("proxy.example.com"), "https://proxy.example.com/v1")
        XCTAssertEqual(SetupHints.normalizedServerAddress("https://proxy.example.com/"), "https://proxy.example.com/v1")
        XCTAssertEqual(SetupHints.normalizedServerAddress("https://proxy.example.com/v1/"), "https://proxy.example.com/v1")
        XCTAssertEqual(SetupHints.normalizedServerAddress("https://openrouter.ai/api/v1"), "https://openrouter.ai/api/v1")
        XCTAssertEqual(SetupHints.normalizedServerAddress("192.168.1.20:11434"), "http://192.168.1.20:11434/v1")
        XCTAssertEqual(SetupHints.normalizedServerAddress("http://100.101.1.2:8317"), "http://100.101.1.2:8317/v1")
        XCTAssertEqual(SetupHints.normalizedServerAddress("  "), "")
    }

    func testAssistantChoicesExcludeGroq() {
        XCTAssertFalse(AIProfile.Preset.assistantChoices.contains(.groq))
        XCTAssertEqual(AIProfile.Preset.assistantChoices.first, .cliProxyAPI)
    }

    func testSpeakableTextDropsCitationsAndMarkdown() {
        let answer = "**Decision:** ship on Friday [S12].\n- Alice owns the release [S3, S4]\n# Notes\nSee `config` [R2:S14]."
        let spoken = AnswerSpeaker.speakable(answer)
        XCTAssertFalse(spoken.contains("["))
        XCTAssertFalse(spoken.contains("*"))
        XCTAssertFalse(spoken.contains("#"))
        XCTAssertFalse(spoken.contains("`"))
        XCTAssertTrue(spoken.contains("Decision: ship on Friday."))
        XCTAssertTrue(spoken.contains("Alice owns the release"))
    }
}

@MainActor
final class SetupSettingsTests: XCTestCase {
    func testAIReadyNeedsEnabledProviderAndModel() {
        let defaults = UserDefaults(suiteName: "setup-\(UUID().uuidString)")!
        let settings = SettingsStore(defaults: defaults)
        XCTAssertFalse(settings.isAIReady)
        var profile = AIProfile(name: "Proxy", preset: .cliProxyAPI, baseURL: "https://p.example/v1", model: "")
        settings.upsert(profile)
        settings.aiProcessingEnabled = true
        XCTAssertFalse(settings.isAIReady, "no model chosen yet")
        profile.model = "claude-sonnet-4-5"
        settings.upsert(profile)
        XCTAssertTrue(settings.isAIReady)
        settings.aiProcessingEnabled = false
        XCTAssertFalse(settings.isAIReady)
    }

    func testVoiceDefaults() {
        let defaults = UserDefaults(suiteName: "setup-\(UUID().uuidString)")!
        let settings = SettingsStore(defaults: defaults)
        XCTAssertTrue(settings.voiceAutoSend)
        XCTAssertTrue(settings.speakAnswers)
        XCTAssertFalse(settings.libraryAskAcknowledged)
        XCTAssertFalse(settings.autoSummarize, "automatic notes stay off until the user turns them on")
    }
}
