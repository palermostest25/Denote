import Foundation

/// Catches the most common setup mix-up: Groq (speech-to-text) and the AI assistant (e.g. CLIProxyAPI) are
/// different services with different keys.
enum SetupHints {
    static func trimmed(_ value: String) -> String { value.trimmingCharacters(in: .whitespacesAndNewlines) }

    static func looksLikeGroqKey(_ key: String) -> Bool { trimmed(key).hasPrefix("gsk_") }

    static func isGroqURL(_ url: String) -> Bool { trimmed(url).lowercased().contains("groq.com") }

    /// Warning for the Groq speech-to-text key field, or nil if it looks fine.
    static func groqKeyWarning(_ key: String) -> String? {
        let key = trimmed(key)
        guard !key.isEmpty, !looksLikeGroqKey(key) else { return nil }
        return "Groq keys start with “gsk_”. If this is your CLIProxyAPI key, it belongs in AI Assistant instead."
    }

    /// Warning for the AI assistant connection, or nil if it looks fine.
    static func aiWarning(key: String, baseURL: String) -> String? {
        if isGroqURL(baseURL) {
            return "This is Groq’s address. Groq is set up under Speech-to-Text; the AI assistant is your CLIProxyAPI server (or another chat provider)."
        }
        if looksLikeGroqKey(key) {
            return "That’s a Groq key (gsk_…). Use an API key from your CLIProxyAPI server here; the Groq key goes in Speech-to-Text."
        }
        return nil
    }

    /// Adds `/v1` when the user typed a bare server address such as `https://proxy.example.com`.
    static func normalizedServerAddress(_ input: String) -> String {
        var value = trimmed(input)
        guard !value.isEmpty else { return value }
        if !value.contains("://") {
            // Local servers (Ollama, a LAN or Tailscale IP) usually speak plain http.
            let host = URLComponents(string: "https://" + value)?.host ?? ""
            value = (EndpointURL.isLocalHost(host) ? "http://" : "https://") + value
        }
        while value.hasSuffix("/") { value.removeLast() }
        if let url = URL(string: value), url.path.isEmpty || url.path == "/" { value += "/v1" }
        return value
    }
}
