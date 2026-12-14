import Foundation

enum FileStoreError: LocalizedError {
    case insufficientStorage(available: Int64)
    case missingAudio(String)

    var errorDescription: String? {
        switch self {
        case .insufficientStorage(let available):
            return "Not enough free storage (\(ByteCountFormatter.string(fromByteCount: available, countStyle: .file)) available)."
        case .missingAudio(let name):
            return "The audio file \(name) is missing."
        }
    }
}

/// Owns the on-disk layout: `Application Support/recordings/<UUID>/`.
/// Files use `completeUntilFirstUserAuthentication` so recording can continue while the device is locked.
struct FileStore: Sendable {
    let root: URL

    static let fileProtection = FileProtectionType.completeUntilFirstUserAuthentication

    static func applicationSupportDirectory() throws -> URL {
        let url = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                              appropriateFor: nil, create: true)
        return url
    }

    static func live() throws -> FileStore {
        let root = try applicationSupportDirectory().appendingPathComponent("recordings", isDirectory: true)
        let store = FileStore(root: root)
        try store.ensureDirectory(root)
        return store
    }

    init(root: URL) {
        self.root = root
    }

    func ensureDirectory(_ url: URL) throws {
        let fm = FileManager.default
        if !fm.fileExists(atPath: url.path) {
            try fm.createDirectory(at: url, withIntermediateDirectories: true,
                                   attributes: [.protectionKey: FileStore.fileProtection])
        }
    }

    func directory(for id: UUID) -> URL {
        root.appendingPathComponent(id.uuidString, isDirectory: true)
    }

    @discardableResult
    func createDirectory(for id: UUID) throws -> URL {
        let dir = directory(for: id)
        try ensureDirectory(dir)
        return dir
    }

    func audioURL(for id: UUID, relativePath: String) -> URL {
        directory(for: id).appendingPathComponent(relativePath)
    }

    func audioURLs(for id: UUID, files: [String]) -> [URL] {
        files.map { audioURL(for: id, relativePath: $0) }
    }

    func existingAudioURLs(for id: UUID, files: [String]) -> [URL] {
        audioURLs(for: id, files: files).filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    func journalURL(for id: UUID) -> URL {
        directory(for: id).appendingPathComponent("journal.json")
    }

    /// All recording directories present on disk.
    func recordingDirectoryIDs() -> [UUID] {
        let fm = FileManager.default
        guard let items = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.isDirectoryKey]) else { return [] }
        return items.compactMap { url in
            guard (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else { return nil }
            return UUID(uuidString: url.lastPathComponent)
        }
    }

    func deleteRecording(id: UUID) throws {
        let dir = directory(for: id)
        if FileManager.default.fileExists(atPath: dir.path) {
            try FileManager.default.removeItem(at: dir)
        }
    }

    func size(of id: UUID) -> Int64 {
        let dir = directory(for: id)
        guard let enumerator = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: [.fileSizeKey]) else { return 0 }
        var total: Int64 = 0
        for case let url as URL in enumerator {
            total += Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
        }
        return total
    }

    func totalSize() -> Int64 {
        recordingDirectoryIDs().reduce(0) { $0 + size(of: $1) }
    }

    /// Bytes available for important usage, or nil if unknown.
    func availableCapacity() -> Int64? {
        let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage
    }

    /// Roughly 30 MB per hour at 64 kbps; warn below 200 MB, refuse below 50 MB.
    static let warningThreshold: Int64 = 200 * 1024 * 1024
    static let minimumToRecord: Int64 = 50 * 1024 * 1024

    func checkCanRecord() throws {
        if let available = availableCapacity(), available < FileStore.minimumToRecord {
            throw FileStoreError.insufficientStorage(available: available)
        }
    }

    var isStorageLow: Bool {
        guard let available = availableCapacity() else { return false }
        return available < FileStore.warningThreshold
    }

    /// Atomically write data with the store's file protection.
    static func writeAtomically(_ data: Data, to url: URL) throws {
        try data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}
