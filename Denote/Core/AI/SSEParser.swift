import Foundation

/// Incremental Server-Sent Events parser for OpenAI-style streaming. Feed it lines as they arrive
/// (fragmented transport chunks should be split into lines by the caller, or fed via `feed(_:)`).
struct SSEParser {
    enum Event: Equatable {
        case data(String)
        case done
    }

    private var buffer = ""
    private var dataLines: [String] = []

    /// Feed raw text (may contain partial lines). Returns completed events.
    mutating func feed(_ chunk: String) -> [Event] {
        buffer += chunk
        var events: [Event] = []
        // "\r\n" is a single Character in Swift, so match both forms explicitly.
        while let index = buffer.firstIndex(where: { $0 == "\n" || $0 == "\r\n" }) {
            var line = String(buffer[buffer.startIndex..<index])
            buffer.removeSubrange(buffer.startIndex...index)
            if line.hasSuffix("\r") { line.removeLast() }
            events.append(contentsOf: consume(line: line))
        }
        return events
    }

    /// Feed one complete line (without newline).
    mutating func consume(line: String) -> [Event] {
        if line.isEmpty {
            return flush()
        }
        if line.hasPrefix(":") { return [] } // comment / keep-alive
        if line.hasPrefix("data:") {
            var value = String(line.dropFirst(5))
            if value.hasPrefix(" ") { value.removeFirst() }
            dataLines.append(value)
        }
        // event:, id:, retry: are ignored.
        return []
    }

    /// Emit any pending event (call at end of stream).
    mutating func flush() -> [Event] {
        guard !dataLines.isEmpty else { return [] }
        let payload = dataLines.joined(separator: "\n")
        dataLines.removeAll()
        if payload.trimmingCharacters(in: .whitespaces) == "[DONE]" { return [.done] }
        return [.data(payload)]
    }

    mutating func finish() -> [Event] {
        var events: [Event] = []
        if !buffer.isEmpty {
            let rest = buffer
            buffer = ""
            events.append(contentsOf: consume(line: rest.hasSuffix("\r") ? String(rest.dropLast()) : rest))
        }
        events.append(contentsOf: flush())
        return events
    }
}

/// Extracts the content delta from one streaming chunk JSON payload.
enum ChatStreamChunk {
    struct Payload: Decodable {
        struct Choice: Decodable {
            struct Delta: Decodable { let content: String? }
            let delta: Delta?
            let finish_reason: String?
        }
        struct APIError: Decodable { let message: String? }
        let choices: [Choice]?
        let error: APIError?
    }

    static func delta(from json: String) throws -> String? {
        let payload = try JSONDecoder().decode(Payload.self, from: Data(json.utf8))
        if let message = payload.error?.message { throw AIClientError.server(status: 200, message: message) }
        return payload.choices?.first?.delta?.content
    }
}
