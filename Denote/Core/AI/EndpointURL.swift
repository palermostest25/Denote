import Foundation

enum EndpointURLError: LocalizedError, Equatable {
    case empty
    case invalid
    case unsupportedScheme
    case insecureRemoteHTTP

    var errorDescription: String? {
        switch self {
        case .empty: return "Enter a base URL."
        case .invalid: return "The base URL is not valid."
        case .unsupportedScheme: return "The base URL must start with https:// (or http:// for a local network server)."
        case .insecureRemoteHTTP: return "Plain http:// is only allowed for local network addresses (.local, private IPs, localhost). Use https:// or a Tailscale HTTPS name."
        }
    }
}

/// Normalizes user-entered base URLs for OpenAI-compatible APIs.
enum EndpointURL {
    /// Trims whitespace and trailing slashes, strips a pasted operation path (e.g. `/chat/completions`),
    /// preserves custom prefixes (e.g. `/api/v1`, `/proxy/openai/v1`) and rejects insecure remote HTTP.
    static func normalize(_ raw: String) throws -> URL {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw EndpointURLError.empty }
        if !text.contains("://") { text = "https://" + text }
        guard var components = URLComponents(string: text), let host = components.host, !host.isEmpty else {
            throw EndpointURLError.invalid
        }
        let scheme = components.scheme?.lowercased()
        guard scheme == "https" || scheme == "http" else { throw EndpointURLError.unsupportedScheme }
        if scheme == "http" && !isLocalHost(host) { throw EndpointURLError.insecureRemoteHTTP }
        components.scheme = scheme
        components.query = nil
        components.fragment = nil

        var path = components.path
        while path.hasSuffix("/") { path.removeLast() }
        for suffix in ["/chat/completions", "/completions", "/models", "/audio/transcriptions", "/responses"] {
            if path.lowercased().hasSuffix(suffix) {
                path.removeLast(suffix.count)
                break
            }
        }
        while path.hasSuffix("/") { path.removeLast() }
        components.path = path
        guard let url = components.url else { throw EndpointURLError.invalid }
        return url
    }

    /// Appends an API operation path such as `chat/completions` without duplicating `/v1`.
    static func endpoint(base: URL, path: String) -> URL {
        var trimmed = path
        while trimmed.hasPrefix("/") { trimmed.removeFirst() }
        if trimmed.hasPrefix("v1/") && base.path.lowercased().hasSuffix("/v1") {
            trimmed.removeFirst(3)
        }
        var components = URLComponents(url: base, resolvingAgainstBaseURL: false)!
        var basePath = components.path
        while basePath.hasSuffix("/") { basePath.removeLast() }
        components.path = basePath + "/" + trimmed
        return components.url!
    }

    static func isLocalHost(_ host: String) -> Bool {
        let h = host.lowercased()
        if h == "localhost" || h.hasSuffix(".local") || h == "127.0.0.1" || h == "::1" { return true }
        if !h.contains(".") && !h.contains(":") { return true } // unqualified LAN names
        let parts = h.split(separator: ".").compactMap { Int($0) }
        if parts.count == 4 {
            switch (parts[0], parts[1]) {
            case (10, _), (192, 168), (127, _), (169, 254): return true
            case (172, 16...31): return true
            case (100, 64...127): return true // CGNAT / Tailscale
            default: return false
            }
        }
        return false
    }
}
