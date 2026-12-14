import Foundation

/// An OpenAI-compatible endpoint the user configured. Contains no secrets; the API key lives in the
/// Keychain under `keychainAccount`.
struct AIProfile: Codable, Hashable, Identifiable, Sendable {
    enum Preset: String, Codable, CaseIterable, Identifiable, Sendable {
        case cliProxyAPI
        case groq
        case openRouter
        case ollama
        case custom

        var id: String { rawValue }

        var displayName: String {
            switch self {
            case .cliProxyAPI: return "CLIProxyAPI"
            case .groq: return "Groq"
            case .openRouter: return "OpenRouter"
            case .ollama: return "Ollama (local)"
            case .custom: return "Custom OpenAI-compatible"
            }
        }

        /// Placeholder only; never a real endpoint.
        var baseURLPlaceholder: String {
            switch self {
            case .cliProxyAPI: return "https://your-proxy.example/v1"
            case .groq: return "https://api.groq.com/openai/v1"
            case .openRouter: return "https://openrouter.ai/api/v1"
            case .ollama: return "http://your-mac.local:11434/v1"
            case .custom: return "https://api.example.com/v1"
            }
        }

        var suggestedBaseURL: String {
            switch self {
            case .openRouter: return "https://openrouter.ai/api/v1"
            case .groq: return "https://api.groq.com/openai/v1"
            default: return ""
            }
        }

        var symbol: String {
            switch self {
            case .cliProxyAPI: return "server.rack"
            case .groq: return "bolt.fill"
            case .openRouter: return "arrow.triangle.branch"
            case .ollama: return "desktopcomputer"
            case .custom: return "slider.horizontal.3"
            }
        }

        var requiresKey: Bool {
            switch self {
            case .ollama: return false
            default: return true
            }
        }
    }

    var id: UUID = UUID()
    var name: String
    var preset: Preset
    var baseURL: String
    var model: String
    /// Approximate characters of transcript per request. Conservative by default.
    var contextBudgetChars: Int = 24_000
    var timeoutSeconds: Double = 120
    var useStreaming: Bool = true
    /// Some reasoning models reject temperature; leave nil to omit it.
    var temperature: Double?
    /// Ask for `response_format: json_object`. Off by default for interoperability.
    var requestJSONMode: Bool = false

    var keychainAccount: String { "ai-profile-\(id.uuidString)" }
}

/// Optional OpenAI-compatible speech-to-text service (separate from chat profiles).
struct RemoteTranscriptionProfile: Codable, Hashable, Sendable {
    var baseURL: String = ""
    var model: String = "whisper-1"
    var timeoutSeconds: Double = 600
    var chunkMinutes: Double = 10
    var enabled: Bool = false

    static let keychainAccount = "remote-transcription"
}
