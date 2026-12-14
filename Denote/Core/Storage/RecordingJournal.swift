import Foundation

/// A small JSON file written next to the audio while recording. It survives a crash or termination and
/// lets the next launch rebuild the recording from its finished segments.
struct RecordingJournal: Codable, Equatable, Sendable {
    enum State: String, Codable, Sendable {
        case recording
        case finished
    }

    var version: Int = 1
    var id: UUID
    var title: String
    var startedAt: Date
    var state: State
    /// Relative file names of audio segments, in order.
    var segments: [String]
    var bookmarks: [Bookmark]
    var updatedAt: Date

    static func load(from url: URL) throws -> RecordingJournal {
        let data = try Data(contentsOf: url)
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return try decoder.decode(RecordingJournal.self, from: data)
    }

    func save(to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileStore.writeAtomically(try encoder.encode(self), to: url)
    }
}

/// Something found on disk at launch that the library does not fully account for.
struct RecoverableItem: Identifiable, Equatable, Sendable {
    enum Kind: Equatable, Sendable {
        /// A journal says recording was in progress when the app ended.
        case interruptedRecording
        /// Audio exists in a folder that has no library entry.
        case orphanedAudio
    }

    var id: UUID
    var kind: Kind
    var title: String
    var startedAt: Date
    var audioFiles: [String]
    var bookmarks: [Bookmark]
}

/// Reconciles the file store against the set of recordings known to the database.
/// It only reports; nothing is deleted without the user's consent.
struct RecoveryScanner {
    let fileStore: FileStore
    static let audioExtensions: Set<String> = ["caf", "m4a", "wav", "mp3", "aac", "aiff", "aif", "mp4"]

    func scan(knownIDs: Set<UUID>, unfinishedIDs: Set<UUID>) -> [RecoverableItem] {
        var items: [RecoverableItem] = []
        for id in fileStore.recordingDirectoryIDs() {
            let journalURL = fileStore.journalURL(for: id)
            let journal = try? RecordingJournal.load(from: journalURL)
            let audio = audioFiles(in: fileStore.directory(for: id))
            guard !audio.isEmpty else { continue }

            let journalSaysRecording = journal?.state == .recording && !knownIDs.contains(id)
            if journalSaysRecording || unfinishedIDs.contains(id) {
                // Prefer the journal's ordering but include any segment it did not record yet.
                let listed = journal?.segments ?? []
                let ordered = listed.filter(audio.contains) + audio.filter { !listed.contains($0) }
                let created = (try? fileStore.directory(for: id).resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
                items.append(RecoverableItem(id: id, kind: .interruptedRecording, title: journal?.title ?? "Recovered recording",
                                             startedAt: journal?.startedAt ?? created, audioFiles: ordered,
                                             bookmarks: journal?.bookmarks ?? []))
            } else if !knownIDs.contains(id) {
                let created = (try? fileStore.directory(for: id).resourceValues(forKeys: [.creationDateKey]).creationDate) ?? Date()
                items.append(RecoverableItem(id: id, kind: .orphanedAudio, title: journal?.title ?? "Recovered recording",
                                             startedAt: journal?.startedAt ?? created, audioFiles: audio,
                                             bookmarks: journal?.bookmarks ?? []))
            }
        }
        return items.sorted { $0.startedAt > $1.startedAt }
    }

    func audioFiles(in dir: URL) -> [String] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
        return names
            .filter { RecoveryScanner.audioExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
            .filter { !$0.hasPrefix(".") }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }
}
