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
