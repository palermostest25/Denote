import CryptoKit
import Foundation
import UniformTypeIdentifiers

enum ImportError: LocalizedError, Equatable {
    case tooLarge(Int64)
    case unsupportedType(String)
    case unreadable
    case duplicate(UUID)
    case accessDenied

    var errorDescription: String? {
        switch self {
        case .tooLarge(let size):
            return "The file is too large (\(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))). The limit is 2 GB."
        case .unsupportedType(let type): return "\(type) files aren't supported. Try M4A, WAV, MP3 or another audio format."
        case .unreadable: return "The file couldn't be read as audio. It may be corrupt."
        case .duplicate: return "This file has already been imported."
        case .accessDenied: return "Denote couldn't access the selected file."
        }
    }
}

struct ImportedAudio: Sendable {
    var id: UUID
    var fileName: String
    var title: String
    var duration: Double
    var hash: String
}

enum AudioImporter {
    static let maxBytes: Int64 = 2 * 1024 * 1024 * 1024

    static func sha256(of url: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let data = try handle.read(upToCount: 1 << 20), !data.isEmpty {
            hasher.update(data: data)
        }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    /// Copies a user-selected (possibly security-scoped) file into the store after validation.
    static func importAudio(from source: URL, fileStore: FileStore, existingHashes: [String: UUID]) async throws -> ImportedAudio {
        let scoped = source.startAccessingSecurityScopedResource()
        defer { if scoped { source.stopAccessingSecurityScopedResource() } }

        let values = try? source.resourceValues(forKeys: [.fileSizeKey, .contentTypeKey])
        if let size = values?.fileSize, Int64(size) > maxBytes { throw ImportError.tooLarge(Int64(size)) }
        if let type = values?.contentType, !(type.conforms(to: .audio) || type.conforms(to: .audiovisualContent)) {
            throw ImportError.unsupportedType(type.localizedDescription ?? type.identifier)
        }
        guard FileManager.default.isReadableFile(atPath: source.path) else { throw ImportError.accessDenied }

        let hash = try sha256(of: source)
        if let existing = existingHashes[hash] { throw ImportError.duplicate(existing) }

        let id = UUID()
        let dir = try fileStore.createDirectory(for: id)
        let ext = source.pathExtension.isEmpty ? "m4a" : source.pathExtension.lowercased()
        let fileName = "original.\(ext)"
        let destination = dir.appendingPathComponent(fileName)
        do {
            try FileManager.default.copyItem(at: source, to: destination)
            try? FileManager.default.setAttributes([.protectionKey: FileStore.fileProtection], ofItemAtPath: destination.path)
        } catch {
            try? fileStore.deleteRecording(id: id)
            throw ImportError.accessDenied
        }
        guard let duration = await AudioTools.duration(of: destination) else {
            try? fileStore.deleteRecording(id: id)
            throw ImportError.unreadable
        }
        let title = source.deletingPathExtension().lastPathComponent
        return ImportedAudio(id: id, fileName: fileName, title: title, duration: duration, hash: hash)
    }
}

/// Text exports. None of these include credentials.
enum Exporter {
    static func transcriptText(title: String, segments: [TranscriptSegment], includeTimestamps: Bool = true) -> String {
        var out = "\(title)\n\n"
        for s in segments {
            let speaker = s.speaker.map { "\($0): " } ?? ""
            out += includeTimestamps ? "[\(s.start.clockString)] \(speaker)\(s.text)\n" : "\(speaker)\(s.text)\n"
        }
        return out
    }

    static func srt(_ segments: [TranscriptSegment]) -> String {
        func stamp(_ t: Double) -> String {
            let ms = Int((t * 1000).rounded())
            return String(format: "%02d:%02d:%02d,%03d", ms / 3_600_000, (ms / 60_000) % 60, (ms / 1000) % 60, ms % 1000)
        }
        return segments.enumerated().map { index, s in
            "\(index + 1)\n\(stamp(s.start)) --> \(stamp(max(s.end, s.start + 0.5)))\n\(s.text)\n"
        }.joined(separator: "\n")
    }

    static func markdown(title: String, date: Date, duration: Double, notes: NoteVersion?, segments: [TranscriptSegment],
                         bookmarks: [Bookmark]) -> String {
        let df = DateFormatter()
        df.dateStyle = .long
        df.timeStyle = .short
        var md = "# \(title)\n\n*\(df.string(from: date)) · \(duration.clockString)*\n\n"
        if let version = notes {
            let origin = version.isManualEdit ? "Edited manually" : "AI-generated" + (version.model.map { " with \($0)" } ?? "")
            md += "> \(origin) on \(df.string(from: version.createdAt))\n\n"
            if let n = version.notes.map(Exporter.cleaned) {
                if !n.summary.isEmpty { md += "## Summary\n\n\(n.summary)\n\n" }
                if !n.keyPoints.isEmpty { md += "## Key points\n\n" + n.keyPoints.map { "- \($0)" }.joined(separator: "\n") + "\n\n" }
                if !n.decisions.isEmpty { md += "## Decisions\n\n" + n.decisions.map { "- \($0)" }.joined(separator: "\n") + "\n\n" }
                if !n.actionItems.isEmpty {
                    md += "## Action items\n\n" + n.actionItems.map { item in
                        var line = "- [ ] \(item.task)"
                        if let owner = item.owner { line += " — \(owner)" }
                        if let due = item.dueDate { line += " (due \(due))" }
                        return line
                    }.joined(separator: "\n") + "\n\n"
                }
                if !n.openQuestions.isEmpty { md += "## Open questions\n\n" + n.openQuestions.map { "- \($0)" }.joined(separator: "\n") + "\n\n" }
            } else if let text = version.fallbackText {
                md += "## Notes\n\n\(Citations.strip(text))\n\n"
            }
        }
        if !bookmarks.isEmpty {
            md += "## Bookmarks\n\n" + bookmarks.map { "- \($0.time.clockString) \($0.label)" }.joined(separator: "\n") + "\n\n"
        }
        if !segments.isEmpty {
            md += "## Transcript\n\n" + segments.map { s in
                let speaker = s.speaker.map { "**\($0):** " } ?? ""
                return "**[\(s.start.clockString)]** \(speaker)\(s.text)"
            }.joined(separator: "\n\n") + "\n"
        }
        return md
    }

    /// Notes with inline segment citations removed, for documents people read.
    static func cleaned(_ notes: GeneratedNotes) -> GeneratedNotes {
        var n = notes
        n.title = Citations.strip(n.title)
        n.summary = Citations.strip(n.summary)
        n.keyPoints = n.keyPoints.map(Citations.strip)
        n.decisions = n.decisions.map(Citations.strip)
        n.openQuestions = n.openQuestions.map(Citations.strip)
        n.actionItems = n.actionItems.map { item in
            var item = item
            item.task = Citations.strip(item.task)
            return item
        }
        return n
    }

    static func chatMarkdown(title: String, messages: [ChatMessage]) -> String {
        "# Questions about \(title)\n\n" + messages.map { m in
            (m.role == .user ? "**You:** " : "**AI:** ") + (m.role == .user ? m.content : Citations.strip(m.content))
        }.joined(separator: "\n\n") + "\n"
    }

    static func safeFileName(_ title: String) -> String {
        let invalid = CharacterSet(charactersIn: "/\\?%*|\"<>:").union(.newlines)
        let cleaned = title.components(separatedBy: invalid).joined(separator: "-").trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? "Denote Recording" : String(cleaned.prefix(80))
    }
}
