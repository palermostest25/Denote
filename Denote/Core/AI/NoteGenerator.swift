import Foundation

/// Hierarchical notes generation: summarize each chunk, then merge. Never silently truncates; partial
/// results are kept with explicit coverage if a later chunk fails.
struct NoteGenerator {
    typealias Completion = ([ChatMessagePayload]) async throws -> String

    struct Result: Sendable {
        var notes: GeneratedNotes?
        var fallbackText: String?
        var coverage: Coverage
        var failure: String?
    }

    let budgetChars: Int
    let complete: Completion
    /// Maximum partial notes merged per request.
    var mergeFanIn: Int = 6

    func generate(segments: [TranscriptSegment], template: NoteTemplate,
                  progress: @escaping (Double) -> Void = { _ in }) async throws -> Result {
        let chunks = TranscriptChunker.chunk(segments, budget: budgetChars)
        let valid = Set(segments.map(\.id))
        guard !chunks.isEmpty else { throw AIClientError.notConfigured("There is no transcript to summarize.") }

        var partials: [GeneratedNotes] = []
        var lastText = ""
        var failure: String?
        for (index, chunk) in chunks.enumerated() {
            try Task.checkCancellation()
            let part: (Int, Int)? = chunks.count > 1 ? (index + 1, chunks.count) : nil
            let messages = [
                ChatMessagePayload(role: "system", content: Prompts.system),
                ChatMessagePayload(role: "user", content: Prompts.notesUser(template: template, transcript: TranscriptFormatter.render(chunk.segments), part: part)),
            ]
            do {
                let text = try await complete(messages)
                lastText = text
                if let notes = NotesParser.parse(text, validSegmentIds: valid) {
                    partials.append(notes)
                } else if chunks.count == 1 {
                    // Single chunk with non-JSON output: keep it as text rather than fail.
                    return Result(notes: nil, fallbackText: text,
                                  coverage: Coverage(totalChunks: 1, completedChunks: 1, firstSegmentId: chunk.firstId, lastSegmentId: chunk.lastId),
                                  failure: nil)
                } else {
                    partials.append(GeneratedNotes(summary: text.trimmingCharacters(in: .whitespacesAndNewlines)))
                }
            } catch let error as AIClientError where error == .cancelled {
                throw error
            } catch is CancellationError {
                throw AIClientError.cancelled
            } catch {
                failure = error.localizedDescription
                break
            }
            progress(Double(index + 1) / Double(chunks.count + (chunks.count > 1 ? 1 : 0)))
        }

        let covered = partials.count
        let coverage = Coverage(totalChunks: chunks.count, completedChunks: covered,
                                firstSegmentId: chunks.first?.firstId,
                                lastSegmentId: covered > 0 ? chunks[covered - 1].lastId : nil)
        guard !partials.isEmpty else {
            throw AIClientError.notConfigured(failure ?? "No notes were produced.")
        }
        if partials.count == 1 {
            return Result(notes: partials[0], fallbackText: partials[0].isEmpty ? lastText : nil, coverage: coverage, failure: failure)
        }

        do {
            let merged = try await merge(partials, template: template, valid: valid)
            progress(1)
            return Result(notes: merged, fallbackText: nil, coverage: coverage, failure: failure)
        } catch let error as AIClientError where error == .cancelled {
            throw error
        } catch {
            // Keep partial notes rather than losing them.
            return Result(notes: Self.concatenate(partials), fallbackText: nil, coverage: coverage,
                          failure: failure ?? "Merging failed: \(error.localizedDescription). Showing combined part notes.")
        }
    }

    private func merge(_ partials: [GeneratedNotes], template: NoteTemplate, valid: Set<Int>) async throws -> GeneratedNotes {
        var level = partials
        while level.count > 1 {
            try Task.checkCancellation()
            var next: [GeneratedNotes] = []
            var start = 0
            while start < level.count {
                let group = Array(level[start..<min(start + mergeFanIn, level.count)])
                start += mergeFanIn
                if group.count == 1 { next.append(group[0]); continue }
                let messages = [
                    ChatMessagePayload(role: "system", content: Prompts.system),
                    ChatMessagePayload(role: "user", content: Prompts.mergeUser(template: template, partials: group)),
                ]
                let text = try await complete(messages)
                next.append(NotesParser.parse(text, validSegmentIds: valid) ?? Self.concatenate(group))
            }
            level = next
        }
        return level[0]
    }

    static func concatenate(_ parts: [GeneratedNotes]) -> GeneratedNotes {
        GeneratedNotes(
            title: parts.first(where: { !$0.title.isEmpty })?.title ?? "",
            summary: parts.map(\.summary).filter { !$0.isEmpty }.joined(separator: "\n\n"),
            keyPoints: parts.flatMap(\.keyPoints),
            decisions: parts.flatMap(\.decisions),
            actionItems: parts.flatMap(\.actionItems),
            openQuestions: parts.flatMap(\.openQuestions)
        )
    }
}
