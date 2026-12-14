import Foundation

/// Removes credentials from strings that may appear in diagnostics or error messages.
enum Redactor {
    private static let patterns: [NSRegularExpression] = {
        let raw = [
            "(?i)(authorization\\s*:\\s*bearer\\s+)[^\\s\"']+",
            "(?i)(bearer\\s+)[A-Za-z0-9._~+/=-]{6,}",
            "(?i)((?:api[_-]?key|token|secret|password)\\s*[=:]\\s*\"?)[^\\s\"&]+",
            "(sk-[A-Za-z0-9_-]{4})[A-Za-z0-9_-]{8,}",
        ]
        return raw.compactMap { try? NSRegularExpression(pattern: $0) }
    }()

    static func redact(_ text: String) -> String {
        var result = text
        for regex in patterns {
            let range = NSRange(result.startIndex..., in: result)
            result = regex.stringByReplacingMatches(in: result, range: range, withTemplate: "$1[REDACTED]")
        }
        return result
    }

    /// Removes userinfo and query strings from a URL for display.
    static func redact(url: URL) -> String {
        guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return "[invalid URL]" }
        components.user = nil
        components.password = nil
        if components.queryItems != nil { components.query = "[REDACTED]" }
        return components.string ?? "[invalid URL]"
    }

    /// Redacts a specific known secret value wherever it appears.
    static func redact(_ text: String, secret: String?) -> String {
        guard let secret, secret.count >= 4 else { return redact(text) }
        return redact(text.replacingOccurrences(of: secret, with: "[REDACTED]"))
    }
}
