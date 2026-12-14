import Foundation

/// One entry from an endpoint's `GET /models`.
struct ModelInfo: Codable, Hashable, Identifiable, Sendable {
    var id: String
    var ownedBy: String?

    /// Grouping label used by the model picker.
    var family: String { ModelCatalog.family(for: id, ownedBy: ownedBy) }
    /// Embedding, speech, image and moderation models can't be used for notes or chat.
    var isChatCapable: Bool { !ModelCatalog.isNonChat(id) }
}

enum ModelCatalog {
    static let otherFamily = "Other"
    static let nonChatFamily = "Not for chat"

    private static let families: [(String, [String])] = [
        ("Anthropic", ["claude"]),
        ("OpenAI", ["gpt", "chatgpt", "o1", "o3", "o4", "codex", "davinci", "babbage"]),
        ("Google", ["gemini", "gemma", "learnlm"]),
        ("DeepSeek", ["deepseek"]),
        ("Qwen", ["qwen", "qwq"]),
        ("Meta", ["llama", "codellama"]),
        ("Mistral", ["mistral", "mixtral", "codestral", "magistral", "devstral", "ministral", "pixtral"]),
        ("xAI", ["grok"]),
        ("Moonshot", ["kimi", "moonshot"]),
        ("Zhipu", ["glm", "chatglm"]),
        ("Microsoft", ["phi"]),
        ("Cohere", ["command"]),
        ("Amazon", ["nova", "titan"]),
        ("MiniMax", ["minimax", "abab"]),
    ]

    private static let vendorNames: [String: String] = [
        "anthropic": "Anthropic", "openai": "OpenAI", "google": "Google", "deepseek": "DeepSeek",
        "qwen": "Qwen", "alibaba": "Qwen", "meta-llama": "Meta", "meta": "Meta", "mistralai": "Mistral",
        "mistral": "Mistral", "x-ai": "xAI", "xai": "xAI", "moonshotai": "Moonshot", "z-ai": "Zhipu",
        "zhipuai": "Zhipu", "microsoft": "Microsoft", "cohere": "Cohere", "amazon": "Amazon", "minimax": "MiniMax",
    ]

    private static let nonChatMarkers = ["embed", "whisper", "tts", "dall-e", "dalle", "moderation", "rerank",
                                         "transcribe", "image", "imagen", "veo", "sora", "audio-preview", "realtime", "search-preview"]

    static func isNonChat(_ id: String) -> Bool {
        let lower = id.lowercased()
        return nonChatMarkers.contains { lower.contains($0) }
    }

    static func family(for id: String, ownedBy: String?) -> String {
        if isNonChat(id) { return nonChatFamily }
        let lower = id.lowercased()
        // "vendor/model" (OpenRouter and many proxies).
        if let slash = lower.firstIndex(of: "/") {
            let vendor = String(lower[..<slash])
            if let name = vendorNames[vendor] { return name }
            return family(forBareName: String(lower[lower.index(after: slash)...])) ?? vendor.capitalized
        }
        if let name = family(forBareName: lower) { return name }
        if let owner = ownedBy?.lowercased(), let name = vendorNames[owner] { return name }
        return otherFamily
    }

    private static func family(forBareName name: String) -> String? {
        // Ignore routing prefixes some proxies add, e.g. "[Gemini CLI] gemini-2.5-pro" or "models/gemini…".
        var trimmed = name
        if let bracket = trimmed.lastIndex(of: "]") { trimmed = String(trimmed[trimmed.index(after: bracket)...]) }
        trimmed = trimmed.trimmingCharacters(in: .whitespaces)
        for (family, prefixes) in families where prefixes.contains(where: { trimmed.hasPrefix($0) }) {
            return family
        }
        return nil
    }

    /// Case-insensitive match where every whitespace-separated term must appear ("gpt 4o" matches "gpt-4o-mini").
    static func matches(_ model: ModelInfo, query: String) -> Bool {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
        guard !terms.isEmpty else { return true }
        let haystack = (model.id + " " + (model.ownedBy ?? "") + " " + model.family).lowercased()
        return terms.allSatisfy { haystack.contains($0) }
    }

    struct Group: Identifiable, Equatable {
        var name: String
        var models: [ModelInfo]
        var id: String { name }
    }

    /// Groups by family: well-known families alphabetically, then "Other", then non-chat models last.
    static func grouped(_ models: [ModelInfo], query: String = "") -> [Group] {
        let filtered = models.filter { matches($0, query: query) }
        let byFamily = Dictionary(grouping: filtered, by: \.family)
        let names = byFamily.keys.sorted { a, b in
            func rank(_ n: String) -> Int { n == nonChatFamily ? 2 : (n == otherFamily ? 1 : 0) }
            if rank(a) != rank(b) { return rank(a) < rank(b) }
            return a.localizedCaseInsensitiveCompare(b) == .orderedAscending
        }
        return names.map { name in
            Group(name: name, models: (byFamily[name] ?? []).sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending })
        }
    }
}
