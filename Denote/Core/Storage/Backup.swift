import Foundation

/// Everything about a recording except the audio bytes. Contains no credentials.
struct RecordingSnapshot: Codable, Equatable, Sendable {
    var id: UUID
    var title: String
    var createdAt: Date
    var modifiedAt: Date
    var duration: Double
    var source: String
    var audioFiles: [String]
    var languageCode: String?
    var isFavorite: Bool
    var folderName: String?
    var importHash: String?
    var transcriptionStatus: String
    var transcriptionEngine: String?
    var bookmarks: [Bookmark]
    var originalTranscript: [TranscriptSegment]?
    var editedTranscript: [TranscriptSegment]?
    var noteVersions: [NoteVersion]
    var chat: [ChatMessage]
}

struct BackupManifest: Codable, Sendable {
    var format = "denote-backup"
    var version = 1
    var createdAt = Date()
    var appVersion: String
    var recordings: [RecordingSnapshot]
    var folders: [String]
}

enum BackupError: LocalizedError {
    case notABackup
    case unsupportedVersion(Int)
    case corrupt(String)

    var errorDescription: String? {
        switch self {
        case .notABackup: return "This file isn't a Denote backup."
        case .unsupportedVersion(let v): return "This backup was made by a newer version of Denote (format \(v))."
        case .corrupt(let detail): return "The backup is damaged: \(detail)"
        }
    }
}

/// A simple streaming archive: magic header, then entries of
/// `[UInt32 pathLength][path UTF-8][UInt64 dataLength][data]`. The first entry is `manifest.json`.
/// Streaming keeps memory flat for multi-hour audio. API keys are never written.
enum BackupArchive {
    static let magic = Data("DENOTEBK1\n".utf8)
    static let fileExtension = "denotebackup"

    static func write(manifest: BackupManifest, files: [(archivePath: String, url: URL)], to output: URL) throws {
        FileManager.default.createFile(atPath: output.path, contents: nil)
        let handle = try FileHandle(forWritingTo: output)
        defer { try? handle.close() }
        try handle.write(contentsOf: magic)
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys]
        let manifestData = try encoder.encode(manifest)
        try writeHeader(handle, path: "manifest.json", length: UInt64(manifestData.count))
        try handle.write(contentsOf: manifestData)
        for file in files {
            let size = (try FileManager.default.attributesOfItem(atPath: file.url.path)[.size] as? NSNumber)?.uint64Value ?? 0
            try writeHeader(handle, path: file.archivePath, length: size)
            let reader = try FileHandle(forReadingFrom: file.url)
            defer { try? reader.close() }
            var written: UInt64 = 0
            while let chunk = try reader.read(upToCount: 1 << 20), !chunk.isEmpty {
                try handle.write(contentsOf: chunk)
                written += UInt64(chunk.count)
            }
            guard written == size else { throw BackupError.corrupt("\(file.archivePath) changed while backing up") }
        }
    }

    private static func writeHeader(_ handle: FileHandle, path: String, length: UInt64) throws {
        let pathData = Data(path.utf8)
        var pathLength = UInt32(pathData.count).bigEndian
        var dataLength = length.bigEndian
        try handle.write(contentsOf: Data(bytes: &pathLength, count: 4))
        try handle.write(contentsOf: pathData)
        try handle.write(contentsOf: Data(bytes: &dataLength, count: 8))
    }

    /// Reads the manifest and extracts file entries into `directory` (paths are sanitized).
    static func read(from input: URL, extractTo directory: URL) throws -> (BackupManifest, [String: URL]) {
        let handle = try FileHandle(forReadingFrom: input)
        defer { try? handle.close() }
        guard let header = try handle.read(upToCount: magic.count), header == magic else { throw BackupError.notABackup }
        var manifest: BackupManifest?
        var files: [String: URL] = [:]
        while true {
            guard let lenData = try handle.read(upToCount: 4), !lenData.isEmpty else { break }
            guard lenData.count == 4 else { throw BackupError.corrupt("truncated header") }
            let pathLength = Int(lenData.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) }.bigEndian)
            guard pathLength > 0, pathLength < 4096, let pathData = try handle.read(upToCount: pathLength), pathData.count == pathLength,
                  let path = String(data: pathData, encoding: .utf8) else { throw BackupError.corrupt("bad path") }
            guard let sizeData = try handle.read(upToCount: 8), sizeData.count == 8 else { throw BackupError.corrupt("truncated size") }
            let size = sizeData.withUnsafeBytes { $0.loadUnaligned(as: UInt64.self) }.bigEndian

            if path == "manifest.json" {
                guard size < 200 * 1024 * 1024, let data = try handle.read(upToCount: Int(size)), data.count == Int(size) else {
                    throw BackupError.corrupt("manifest")
                }
                let decoder = JSONDecoder()
                decoder.dateDecodingStrategy = .iso8601
                let decoded = try decoder.decode(BackupManifest.self, from: data)
                guard decoded.format == "denote-backup" else { throw BackupError.notABackup }
                guard decoded.version <= 1 else { throw BackupError.unsupportedVersion(decoded.version) }
                manifest = decoded
                continue
            }
            guard let safe = sanitize(path) else { throw BackupError.corrupt("unsafe path \(path)") }
            let destination = directory.appendingPathComponent(safe)
            try FileManager.default.createDirectory(at: destination.deletingLastPathComponent(), withIntermediateDirectories: true)
            FileManager.default.createFile(atPath: destination.path, contents: nil)
            let writer = try FileHandle(forWritingTo: destination)
            var remaining = size
            while remaining > 0 {
                let count = Int(min(remaining, 1 << 20))
                guard let chunk = try handle.read(upToCount: count), !chunk.isEmpty else {
                    try? writer.close()
                    throw BackupError.corrupt("truncated \(path)")
                }
                try writer.write(contentsOf: chunk)
                remaining -= UInt64(chunk.count)
            }
            try writer.close()
            files[safe] = destination
        }
        guard let manifest else { throw BackupError.corrupt("missing manifest") }
        return (manifest, files)
    }

    /// Only `<UUID>/<filename>` paths are accepted, preventing path traversal.
    static func sanitize(_ path: String) -> String? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard parts.count == 2, UUID(uuidString: String(parts[0])) != nil else { return nil }
        let name = String(parts[1])
        guard !name.isEmpty, name != ".", name != "..", !name.contains("\\"), !name.hasPrefix(".") else { return nil }
        return "\(parts[0])/\(name)"
    }
}
