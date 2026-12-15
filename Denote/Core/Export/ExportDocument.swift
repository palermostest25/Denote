import Foundation

/// A format-neutral document built from a recording, rendered to PDF, Word, Markdown or text.
struct ExportDocument: Equatable {
    struct MetaItem: Equatable {
        var label: String
        var value: String
    }

    struct TranscriptLine: Equatable {
        var time: String?
        var speaker: String?
        var text: String
    }

    enum Block: Equatable {
        case meta([MetaItem])
        case heading(String)
        case paragraph(String)
        case bullets([String])
        case numbered([String])
        case checklist([String])
        case table(header: [String], rows: [[String]])
        case transcript([TranscriptLine])
        case note(String)
    }

    var title: String
    var subtitle: String
    var blocks: [Block]
}

enum ExportTemplate: String, CaseIterable, Identifiable {
    case minutes
    case brief
    case detailed
    case transcript

    var id: String { rawValue }

    var name: String {
        switch self {
        case .minutes: return "Meeting Minutes"
        case .brief: return "Executive Brief"
        case .detailed: return "Detailed Notes"
        case .transcript: return "Transcript"
        }
    }

    var detail: String {
        switch self {
        case .minutes: return "Formal minutes: details and attendees, summary, discussion, decisions, an action-item table and open questions."
        case .brief: return "One page: the summary, decisions and action items."
        case .detailed: return "Every section of the notes, plus bookmarks."
        case .transcript: return "The full transcript with speakers and timestamps."
        }
    }

    var symbol: String {
        switch self {
        case .minutes: return "list.clipboard"
        case .brief: return "doc.text.magnifyingglass"
        case .detailed: return "doc.richtext"
        case .transcript: return "text.quote"
        }
    }

    var usesNotes: Bool { self != .transcript }
}

enum ExportFormat: String, CaseIterable, Identifiable {
    case pdf, docx, markdown, text

    var id: String { rawValue }

    var name: String {
        switch self {
        case .pdf: return "PDF"
        case .docx: return "Word"
        case .markdown: return "Markdown"
        case .text: return "Text"
        }
    }

    var fileExtension: String {
        switch self {
        case .pdf: return "pdf"
        case .docx: return "docx"
        case .markdown: return "md"
        case .text: return "txt"
        }
    }
}

/// Plain values copied out of a `Recording`, so documents can be built and tested without SwiftData.
struct ExportSource {
    var title: String
    var date: Date
    var duration: Double
    var notes: NoteVersion?
    var segments: [TranscriptSegment]
    var bookmarks: [Bookmark]
    var speakers: [String]
}

struct ExportOptions: Equatable {
    var includeTranscript = false
    var includeTimestamps = true
}

enum DocumentBuilder {
    static func build(_ source: ExportSource, template: ExportTemplate, options: ExportOptions,
                      locale: Locale = .current) -> ExportDocument {
        let dateText = source.date.formatted(Date.FormatStyle(date: .long, time: .omitted).locale(locale))
        let timeText = source.date.formatted(Date.FormatStyle(date: .omitted, time: .shortened).locale(locale))
        let notes = source.notes?.notes.map(Exporter.cleaned)
        let fallback = source.notes?.fallbackText.map(Citations.strip)
        let title = notes?.title.isEmpty == false && source.title.hasPrefix("Recording – ") ? notes!.title : source.title
        var blocks: [ExportDocument.Block] = []

        var meta = [
            ExportDocument.MetaItem(label: "Date", value: dateText),
            ExportDocument.MetaItem(label: "Time", value: timeText),
            ExportDocument.MetaItem(label: "Duration", value: durationText(source.duration)),
        ]
        if template == .minutes || template == .transcript {
            meta.append(.init(label: template == .minutes ? "Attendees" : "Speakers",
                              value: source.speakers.isEmpty ? "Not identified" : source.speakers.joined(separator: ", ")))
        }
        blocks.append(.meta(meta))

        let missingNotes = template.usesNotes && notes == nil && (fallback ?? "").isEmpty
        if missingNotes {
            blocks.append(.note("No notes have been created for this recording yet, so only the details and transcript are included."))
        }

        switch template {
        case .minutes:
            if let n = notes {
                section(&blocks, "Summary", n.summary)
                if !n.keyPoints.isEmpty { blocks.append(.heading("Discussion")); blocks.append(.numbered(n.keyPoints)) }
                if !n.decisions.isEmpty { blocks.append(.heading("Decisions")); blocks.append(.numbered(n.decisions)) }
                blocks.append(.heading("Action Items"))
                if n.actionItems.isEmpty {
                    blocks.append(.paragraph("No action items were recorded."))
                } else {
                    blocks.append(.table(header: ["#", "Action", "Owner", "Due"],
                                         rows: n.actionItems.enumerated().map { index, item in
                                             ["\(index + 1)", item.task, item.owner ?? "—", item.dueDate ?? "—"]
                                         }))
                }
                if !n.openQuestions.isEmpty { blocks.append(.heading("Open Questions")); blocks.append(.bullets(n.openQuestions)) }
            } else if let fallback, !fallback.isEmpty {
                section(&blocks, "Notes", fallback)
            }
        case .brief:
            if let n = notes {
                section(&blocks, "Summary", n.summary)
                if !n.decisions.isEmpty { blocks.append(.heading("Decisions")); blocks.append(.bullets(n.decisions)) }
                if !n.actionItems.isEmpty {
                    blocks.append(.heading("Next Steps"))
                    blocks.append(.checklist(n.actionItems.map(actionLine)))
                }
            } else if let fallback, !fallback.isEmpty {
                section(&blocks, "Summary", fallback)
            }
        case .detailed:
            if let n = notes {
                section(&blocks, "Summary", n.summary)
                if !n.keyPoints.isEmpty { blocks.append(.heading("Key Points")); blocks.append(.bullets(n.keyPoints)) }
                if !n.decisions.isEmpty { blocks.append(.heading("Decisions")); blocks.append(.bullets(n.decisions)) }
                if !n.actionItems.isEmpty {
                    blocks.append(.heading("Action Items"))
                    blocks.append(.table(header: ["Action", "Owner", "Due"],
                                         rows: n.actionItems.map { [$0.task, $0.owner ?? "—", $0.dueDate ?? "—"] }))
                }
                if !n.openQuestions.isEmpty { blocks.append(.heading("Open Questions")); blocks.append(.bullets(n.openQuestions)) }
            } else if let fallback, !fallback.isEmpty {
                section(&blocks, "Notes", fallback)
            }
            if !source.bookmarks.isEmpty {
                blocks.append(.heading("Bookmarks"))
                blocks.append(.bullets(source.bookmarks.map { "\($0.time.clockString)  \($0.label)" }))
            }
        case .transcript:
            break
        }

        let wantsTranscript = template == .transcript || options.includeTranscript || missingNotes
        if wantsTranscript && !source.segments.isEmpty {
            blocks.append(.heading("Transcript"))
            blocks.append(.transcript(transcriptLines(source.segments, timestamps: options.includeTimestamps)))
        } else if template == .transcript {
            blocks.append(.paragraph("This recording hasn’t been transcribed yet."))
        }

        if let version = source.notes, template.usesNotes, !version.isManualEdit, notes != nil || fallback != nil {
            blocks.append(.note("Notes generated by AI\(version.model.map { " (\($0))" } ?? "") from the recording’s transcript. Check them before sharing."))
        }

        return ExportDocument(title: title, subtitle: template.name, blocks: blocks)
    }

    /// Consecutive segments by the same speaker are merged into one paragraph.
    static func transcriptLines(_ segments: [TranscriptSegment], timestamps: Bool) -> [ExportDocument.TranscriptLine] {
        var lines: [ExportDocument.TranscriptLine] = []
        for segment in segments {
            let text = segment.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if segment.speaker != nil, let last = lines.last, last.speaker == segment.speaker {
                lines[lines.count - 1].text += " " + text
            } else {
                lines.append(.init(time: timestamps ? segment.start.clockString : nil, speaker: segment.speaker, text: text))
            }
        }
        return lines
    }

    static func actionLine(_ item: ActionItem) -> String {
        var line = item.task
        if let owner = item.owner { line += " — \(owner)" }
        if let due = item.dueDate { line += " (due \(due))" }
        return line
    }

    static func durationText(_ seconds: Double) -> String {
        let formatter = DateComponentsFormatter()
        formatter.allowedUnits = seconds >= 3600 ? [.hour, .minute] : [.minute, .second]
        formatter.unitsStyle = .abbreviated
        return formatter.string(from: max(0, seconds)) ?? seconds.clockString
    }

    private static func section(_ blocks: inout [ExportDocument.Block], _ heading: String, _ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        blocks.append(.heading(heading))
        for paragraph in trimmed.components(separatedBy: "\n\n") where !paragraph.isEmpty {
            blocks.append(.paragraph(paragraph))
        }
    }
}

// MARK: Text renderers

enum DocumentTextRenderer {
    static func markdown(_ doc: ExportDocument) -> String {
        var out = "# \(doc.title)\n\n*\(doc.subtitle)*\n\n"
        for block in doc.blocks {
            switch block {
            case .meta(let items):
                out += items.map { "**\($0.label):** \($0.value)  " }.joined(separator: "\n") + "\n\n"
            case .heading(let text):
                out += "## \(text)\n\n"
            case .paragraph(let text):
                out += "\(text)\n\n"
            case .bullets(let items):
                out += items.map { "- \($0)" }.joined(separator: "\n") + "\n\n"
            case .numbered(let items):
                out += items.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n") + "\n\n"
            case .checklist(let items):
                out += items.map { "- [ ] \($0)" }.joined(separator: "\n") + "\n\n"
            case .table(let header, let rows):
                func row(_ cells: [String]) -> String {
                    "| " + cells.map { $0.replacingOccurrences(of: "|", with: "\\|").replacingOccurrences(of: "\n", with: " ") }
                        .joined(separator: " | ") + " |"
                }
                out += row(header) + "\n" + row(header.map { _ in "---" }) + "\n" + rows.map(row).joined(separator: "\n") + "\n\n"
            case .transcript(let lines):
                out += lines.map { line in
                    let time = line.time.map { "`\($0)` " } ?? ""
                    let speaker = line.speaker.map { "**\($0):** " } ?? ""
                    return time + speaker + line.text
                }.joined(separator: "\n\n") + "\n\n"
            case .note(let text):
                out += "> \(text)\n\n"
            }
        }
        return out
    }

    static func plainText(_ doc: ExportDocument) -> String {
        var out = "\(doc.title.uppercased())\n\(doc.subtitle)\n\n"
        for block in doc.blocks {
            switch block {
            case .meta(let items):
                out += items.map { "\($0.label): \($0.value)" }.joined(separator: "\n") + "\n\n"
            case .heading(let text):
                out += "\(text.uppercased())\n\(String(repeating: "-", count: min(text.count, 60)))\n"
            case .paragraph(let text):
                out += "\(text)\n\n"
            case .bullets(let items):
                out += items.map { "• \($0)" }.joined(separator: "\n") + "\n\n"
            case .numbered(let items):
                out += items.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "\n") + "\n\n"
            case .checklist(let items):
                out += items.map { "☐ \($0)" }.joined(separator: "\n") + "\n\n"
            case .table(let header, let rows):
                out += rows.map { cells in
                    zip(header, cells).map { "\($0): \($1)" }.joined(separator: " · ")
                }.joined(separator: "\n") + "\n\n"
            case .transcript(let lines):
                out += lines.map { line in
                    let time = line.time.map { "[\($0)] " } ?? ""
                    let speaker = line.speaker.map { "\($0): " } ?? ""
                    return time + speaker + line.text
                }.joined(separator: "\n\n") + "\n\n"
            case .note(let text):
                out += "(\(text))\n\n"
            }
        }
        return out
    }
}
