import Foundation

/// Non-secret preferences, persisted in UserDefaults. API keys are stored separately in the Keychain.
@MainActor
final class SettingsStore: ObservableObject {
    private let defaults: UserDefaults

    @Published var profiles: [AIProfile] { didSet { save(profiles, key: Keys.profiles) } }
    @Published var defaultProfileID: UUID? { didSet { defaults.set(defaultProfileID?.uuidString, forKey: Keys.defaultProfile) } }
    @Published var autoTranscribe: Bool { didSet { defaults.set(autoTranscribe, forKey: Keys.autoTranscribe) } }
    /// Off by default: transcript text is only sent after the user explicitly enables AI processing.
    @Published var autoSummarize: Bool { didSet { defaults.set(autoSummarize, forKey: Keys.autoSummarize) } }
    @Published var aiProcessingEnabled: Bool { didSet { defaults.set(aiProcessingEnabled, forKey: Keys.aiEnabled) } }
    @Published var transcriptionEngine: TranscriptionEngineKind { didSet { defaults.set(transcriptionEngine.rawValue, forKey: Keys.engine) } }
    /// nil = follow the device language.
    @Published var transcriptionLocaleID: String? { didSet { defaults.set(transcriptionLocaleID, forKey: Keys.locale) } }
    @Published var remoteTranscription: RemoteTranscriptionProfile { didSet { save(remoteTranscription, key: Keys.remote) } }
    @Published var defaultTemplateID: String { didSet { defaults.set(defaultTemplateID, forKey: Keys.template) } }
    @Published var customTemplates: [NoteTemplate] { didSet { save(customTemplates, key: Keys.customTemplates) } }
    @Published var hasCompletedOnboarding: Bool { didSet { defaults.set(hasCompletedOnboarding, forKey: Keys.onboarding) } }
    @Published var hasSeenConsentNotice: Bool { didSet { defaults.set(hasSeenConsentNotice, forKey: Keys.consent) } }
    /// Last model list fetched per provider (keyed by profile id), so the picker opens instantly and works offline.
    @Published var modelCache: [String: [ModelInfo]] { didSet { save(modelCache, key: Keys.modelCache) } }
    /// Most recently chosen model IDs, newest first.
    @Published var recentModels: [String] { didSet { defaults.set(recentModels, forKey: Keys.recentModels) } }
    @Published var groqModel: String { didSet { defaults.set(groqModel, forKey: Keys.groqModel) } }
    /// Opt-in: when on-device transcription fails, retry with Groq (uploads audio).
    @Published var cloudFallback: Bool { didSet { defaults.set(cloudFallback, forKey: Keys.cloudFallback) } }
    @Published var librarySort: LibrarySort { didSet { defaults.set(librarySort.rawValue, forKey: Keys.librarySort) } }
    @Published var showLiveActivity: Bool { didSet { defaults.set(showLiveActivity, forKey: Keys.liveActivity) } }
    /// Voice questions in Ask are sent as soon as they're transcribed.
    @Published var voiceAutoSend: Bool { didSet { defaults.set(voiceAutoSend, forKey: Keys.voiceAutoSend) } }
    /// Answers to spoken questions are read aloud.
    @Published var speakAnswers: Bool { didSet { defaults.set(speakAnswers, forKey: Keys.speakAnswers) } }
    /// The user acknowledged that library-wide Ask sends transcript excerpts to their provider.
    /// After transcription, ask the AI assistant to label speakers (only when the assistant is set up).
    @Published var autoDetectSpeakers: Bool { didSet { defaults.set(autoDetectSpeakers, forKey: Keys.autoSpeakers) } }
    @Published var libraryAskAcknowledged: Bool { didSet { defaults.set(libraryAskAcknowledged, forKey: Keys.libraryAsk) } }

    enum Keys {
        static let profiles = "ai.profiles"
        static let defaultProfile = "ai.defaultProfile"
        static let autoTranscribe = "transcription.auto"
        static let autoSummarize = "ai.autoSummarize"
        static let aiEnabled = "ai.enabled"
        static let engine = "transcription.engine"
        static let locale = "transcription.locale"
        static let remote = "transcription.remote"
        static let template = "ai.defaultTemplate"
        static let customTemplates = "ai.customTemplates"
        static let onboarding = "app.onboardingComplete"
        static let consent = "app.consentNoticeSeen"
        static let modelCache = "ai.modelCache"
        static let recentModels = "ai.recentModels"
        static let groqModel = "transcription.groqModel"
        static let cloudFallback = "transcription.cloudFallback"
        static let librarySort = "library.sort"
        static let liveActivity = "recorder.liveActivity"
        static let voiceAutoSend = "ask.voiceAutoSend"
        static let speakAnswers = "ask.speakAnswers"
        static let libraryAsk = "ask.libraryAcknowledged"
        static let autoSpeakers = "ai.autoSpeakers"
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        profiles = Self.load([AIProfile].self, defaults, Keys.profiles) ?? []
        defaultProfileID = defaults.string(forKey: Keys.defaultProfile).flatMap(UUID.init(uuidString:))
        autoTranscribe = defaults.object(forKey: Keys.autoTranscribe) as? Bool ?? true
        autoSummarize = defaults.object(forKey: Keys.autoSummarize) as? Bool ?? false
        aiProcessingEnabled = defaults.object(forKey: Keys.aiEnabled) as? Bool ?? false
        transcriptionEngine = defaults.string(forKey: Keys.engine).flatMap(TranscriptionEngineKind.init(rawValue:)) ?? .appleOnDevice
        transcriptionLocaleID = defaults.string(forKey: Keys.locale)
        remoteTranscription = Self.load(RemoteTranscriptionProfile.self, defaults, Keys.remote) ?? RemoteTranscriptionProfile()
        defaultTemplateID = defaults.string(forKey: Keys.template) ?? "meeting"
        customTemplates = Self.load([NoteTemplate].self, defaults, Keys.customTemplates) ?? []
        hasCompletedOnboarding = defaults.bool(forKey: Keys.onboarding)
        hasSeenConsentNotice = defaults.bool(forKey: Keys.consent)
        modelCache = Self.load([String: [ModelInfo]].self, defaults, Keys.modelCache) ?? [:]
        recentModels = defaults.stringArray(forKey: Keys.recentModels) ?? []
        groqModel = defaults.string(forKey: Keys.groqModel) ?? GroqDefaults.transcriptionModel
        cloudFallback = defaults.bool(forKey: Keys.cloudFallback)
        librarySort = defaults.string(forKey: Keys.librarySort).flatMap(LibrarySort.init(rawValue:)) ?? .newest
        showLiveActivity = defaults.object(forKey: Keys.liveActivity) as? Bool ?? true
        voiceAutoSend = defaults.object(forKey: Keys.voiceAutoSend) as? Bool ?? true
        speakAnswers = defaults.object(forKey: Keys.speakAnswers) as? Bool ?? true
        libraryAskAcknowledged = defaults.bool(forKey: Keys.libraryAsk)
        autoDetectSpeakers = defaults.bool(forKey: Keys.autoSpeakers)
    }

    func noteRecentModel(_ id: String) {
        let trimmed = id.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        recentModels = Array(([trimmed] + recentModels.filter { $0 != trimmed }).prefix(6))
    }

    /// Sets the model of a provider (used by quick switchers in Notes and Ask).
    func setModel(_ id: String, for profileID: UUID) {
        guard let index = profiles.firstIndex(where: { $0.id == profileID }) else { return }
        profiles[index].model = id.trimmingCharacters(in: .whitespacesAndNewlines)
        noteRecentModel(id)
    }

    /// The AI assistant is ready to use (enabled, with a provider and a model).
    var isAIReady: Bool {
        aiProcessingEnabled && !(defaultProfile?.model.trimmingCharacters(in: .whitespaces).isEmpty ?? true)
    }

    var allTemplates: [NoteTemplate] { NoteTemplate.builtIn + customTemplates }

    func template(id: String?) -> NoteTemplate {
        allTemplates.first { $0.id == id } ?? allTemplates.first { $0.id == defaultTemplateID } ?? NoteTemplate.builtIn[0]
    }

    var defaultProfile: AIProfile? {
        profiles.first { $0.id == defaultProfileID } ?? profiles.first
    }

    func profile(id: UUID?) -> AIProfile? {
        guard let id else { return defaultProfile }
        return profiles.first { $0.id == id } ?? defaultProfile
    }

    var transcriptionLocale: Locale {
        transcriptionLocaleID.map(Locale.init(identifier:)) ?? Locale.current
    }

    func upsert(_ profile: AIProfile) {
        if let index = profiles.firstIndex(where: { $0.id == profile.id }) {
            profiles[index] = profile
        } else {
            profiles.append(profile)
            if defaultProfileID == nil { defaultProfileID = profile.id }
        }
    }

    func remove(_ profile: AIProfile) {
        profiles.removeAll { $0.id == profile.id }
        modelCache[profile.id.uuidString] = nil
        if defaultProfileID == profile.id { defaultProfileID = profiles.first?.id }
    }

    private func save<T: Encodable>(_ value: T, key: String) {
        if let data = try? JSONEncoder().encode(value) { defaults.set(data, forKey: key) }
    }

    private static func load<T: Decodable>(_ type: T.Type, _ defaults: UserDefaults, _ key: String) -> T? {
        guard let data = defaults.data(forKey: key) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }
}

enum LibrarySort: String, CaseIterable, Identifiable {
    case newest, oldest, longest, title
    var id: String { rawValue }
    var label: String {
        switch self {
        case .newest: return "Newest First"
        case .oldest: return "Oldest First"
        case .longest: return "Longest First"
        case .title: return "Title"
        }
    }
}

enum GroqDefaults {
    static let baseURL = "https://api.groq.com/openai/v1"
    static let transcriptionModel = "whisper-large-v3-turbo"
    static let transcriptionModels = ["whisper-large-v3-turbo", "whisper-large-v3"]
    static let keychainAccount = "groq-transcription"
    static let consoleURL = URL(string: "https://console.groq.com/keys")!
}
