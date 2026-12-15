import Foundation

/// A contiguous run of transcript segments that fits within a character budget.
struct TranscriptChunk: Equatable, Sendable {
    var segments: [TranscriptSegment]
    var firstId: Int { segments.first?.id ?? 0 }
    var lastId: Int { segments.last?.id ?? 0 }
}

enum TranscriptFormatter {
    /// `[S12 01:02] text` lines. Segment IDs are what the model must cite.
    static func render(_ segments: [TranscriptSegment]) -> String {
        segments.map(line).joined(separator: "\n")
    }

    static func line(_ s: TranscriptSegment) -> String {
        let speaker = s.speaker.map { " \($0):" } ?? ""
        return "[S\(s.id) \(s.start.clockString)]\(speaker) \(s.text)"
    }

    static func plainText(_ segments: [TranscriptSegment]) -> String {
        segments.map(\.text).joined(separator: " ")
    }
}

enum TranscriptChunker {
    /// Splits segments into chunks whose rendered size is at most `budget` characters.
    /// No segment is ever dropped: an oversize segment becomes its own chunk.
    static func chunk(_ segments: [TranscriptSegment], budget: Int) -> [TranscriptChunk] {
        let budget = max(budget, 500)
        var chunks: [TranscriptChunk] = []
        var current: [TranscriptSegment] = []
        var size = 0
        for segment in segments {
            let cost = TranscriptFormatter.line(segment).count + 1
            if !current.isEmpty && size + cost > budget {
                chunks.append(TranscriptChunk(segments: current))
                current = []
                size = 0
            }
            current.append(segment)
            size += cost
        }
        if !current.isEmpty { chunks.append(TranscriptChunk(segments: current)) }
        return chunks
    }
}

/// Local keyword retrieval for chat grounding (no embeddings, no network).
enum TranscriptRetriever {
    static let stopWords: Set<String> = [
        "the", "a", "an", "and", "or", "of", "to", "in", "on", "for", "is", "are", "was", "were", "it", "that",
        "this", "what", "who", "when", "where", "why", "how", "did", "do", "does", "we", "you", "i", "they",
        "he", "she", "about", "with", "be", "at", "as", "by", "from", "there", "their", "any", "can", "could",
    ]

    static func tokens(_ text: String) -> [String] {
        text.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count > 1 && !stopWords.contains($0) }
    }

    /// Returns the most relevant segments (plus immediate neighbours for context) in chronological order,
    /// limited to `budget` characters. Falls back to the beginning of the transcript when nothing matches.
    static func relevant(_ segments: [TranscriptSegment], query: String, budget: Int) -> [TranscriptSegment] {
        guard !segments.isEmpty else { return [] }
        let full = TranscriptFormatter.render(segments)
        if full.count <= budget { return segments }

        let queryTokens = Set(tokens(query))
        var documentFrequency: [String: Int] = [:]
        let segmentTokens = segments.map { Set(tokens($0.text)) }
        for set in segmentTokens { for t in set where queryTokens.contains(t) { documentFrequency[t, default: 0] += 1 } }
        let n = Double(segments.count)
        var scores: [(index: Int, score: Double)] = []
        for (i, set) in segmentTokens.enumerated() {
            var score = 0.0
            for t in set.intersection(queryTokens) {
                score += log(1 + n / Double(documentFrequency[t] ?? 1))
            }
            if score > 0 { scores.append((i, score)) }
        }
        scores.sort { $0.score > $1.score || ($0.score == $1.score && $0.index < $1.index) }

        var chosen = Set<Int>()
        var size = 0
        let ordered = scores.isEmpty ? segments.indices.map { ($0, 0.0) } : scores.map { ($0.index, $0.score) }
        outer: for (index, _) in ordered {
            for i in [index, index - 1, index + 1] where segments.indices.contains(i) && !chosen.contains(i) {
                let cost = TranscriptFormatter.line(segments[i]).count + 1
                if size + cost > budget { if chosen.isEmpty { continue } else { break outer } }
                chosen.insert(i)
                size += cost
            }
        }
        return chosen.sorted().map { segments[$0] }
    }
}

enum CitationParser {
    /// Finds `[S12]`, `[S12, S14]`, `S12` style references and keeps only IDs that exist.
    static func citedIds(in text: String, valid: Set<Int>) -> [Int] {
        guard let regex = try? NSRegularExpression(pattern: "\\bS(\\d{1,6})\\b") else { return [] }
        let range = NSRange(text.startIndex..., in: text)
        var seen = Set<Int>()
        var ordered: [Int] = []
        for match in regex.matches(in: text, range: range) {
            guard let r = Range(match.range(at: 1), in: text), let id = Int(text[r]) else { continue }
            if valid.contains(id) && !seen.contains(id) {
                seen.insert(id)
                ordered.append(id)
            }
        }
        return ordered
    }
}

/// Removes inline segment citations such as "[S12]", "(S3, S4)" or "[R2:S14]" from text shown to people.
/// Denote shows sources as tappable timestamps instead.
enum Citations {
    private static let pattern = try? NSRegularExpression(
        pattern: "\\s*[\\[(]\\s*(?:R\\d+\\s*:\\s*)?S\\d+(?:\\s*(?:[,;–-]|and|to)\\s*(?:R\\d+\\s*:\\s*)?S?\\d+)*\\s*[\\])]",
        options: [.caseInsensitive])

    static func strip(_ text: String) -> String {
        guard let pattern else { return text }
        let range = NSRange(text.startIndex..., in: text)
        var out = pattern.stringByReplacingMatches(in: text, range: range, withTemplate: "")
        out = out.replacingOccurrences(of: " +([.,;:!?])", with: "$1", options: .regularExpression)
        out = out.replacingOccurrences(of: "[ \\t]{2,}", with: " ", options: .regularExpression)
        return out.trimmingCharacters(in: .whitespaces)
    }
}

enum NotesParser {
    /// Extracts a JSON object from model output (handles code fences and leading prose) and validates it.
    /// Segment references that don't exist in the transcript are removed.
    static func parse(_ text: String, validSegmentIds: Set<Int>) -> GeneratedNotes? {
        guard let json = extractJSONObject(text), let data = json.data(using: .utf8),
              var notes = try? JSONDecoder().decode(GeneratedNotes.self, from: data) else { return nil }
        notes.actionItems = notes.actionItems.map { item in
            var item = item
            item.sourceSegmentIds = item.sourceSegmentIds.filter(validSegmentIds.contains)
            return item
        }.filter { !$0.task.trimmingCharacters(in: .whitespaces).isEmpty }
        notes.keyPoints = notes.keyPoints.filter { !$0.isEmpty }
        notes.decisions = notes.decisions.filter { !$0.isEmpty }
        notes.openQuestions = notes.openQuestions.filter { !$0.isEmpty }
        return notes.isEmpty ? nil : notes
    }

    static func extractJSONObject(_ text: String) -> String? {
        var body = text
        if let fence = body.range(of: "```json") ?? body.range(of: "```") {
            body = String(body[fence.upperBound...])
            if let end = body.range(of: "```") { body = String(body[..<end.lowerBound]) }
        }
        guard let start = body.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var index = start
        while index < body.endIndex {
            let c = body[index]
            if inString {
                if escaped { escaped = false }
                else if c == "\\" { escaped = true }
                else if c == "\"" { inString = false }
            } else {
                if c == "\"" { inString = true }
                else if c == "{" { depth += 1 }
                else if c == "}" {
                    depth -= 1
                    if depth == 0 { return String(body[start...index]) }
                }
            }
            index = body.index(after: index)
        }
        return nil
    }
}
