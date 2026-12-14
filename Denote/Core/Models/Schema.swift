import Foundation
import SwiftData

/// Schema V1. Structured, frequently-replaced data (transcripts, note versions, chat) is stored as
/// JSON blobs so the SwiftData schema stays small and migrations stay predictable. Any change to stored
/// properties must add a new `VersionedSchema` and a stage in `DenoteMigrationPlan`.
enum DenoteSchemaV1: VersionedSchema {
    static var versionIdentifier = Schema.Version(1, 0, 0)
    static var models: [any PersistentModel.Type] { [Recording.self, Folder.self] }

    @Model
    final class Recording {
        @Attribute(.unique) var id: UUID
        var title: String
        var createdAt: Date
        var modifiedAt: Date
        var duration: Double
        var sourceRaw: String
        /// Paths relative to the recording's directory, in playback order.
        var audioFiles: [String]
        var captureStateRaw: String
        var languageCode: String?
        var isFavorite: Bool
        var folderName: String?
        var importHash: String?

        var transcriptionStatusRaw: String
        var transcriptionError: String?
        var transcriptionEngine: String?
        var transcriptionProgress: Double

        var notesStatusRaw: String
        var notesError: String?

        var bookmarksData: Data
        var originalTranscriptData: Data?
        var editedTranscriptData: Data?
        var noteVersionsData: Data
        var chatData: Data

        init(id: UUID = UUID(), title: String, createdAt: Date = Date(), source: RecordingSource,
             audioFiles: [String] = [], captureState: CaptureState) {
            self.id = id
            self.title = title
            self.createdAt = createdAt
            self.modifiedAt = createdAt
            self.duration = 0
            self.sourceRaw = source.rawValue
            self.audioFiles = audioFiles
            self.captureStateRaw = captureState.rawValue
            self.languageCode = nil
            self.isFavorite = false
            self.folderName = nil
            self.importHash = nil
            self.transcriptionStatusRaw = TranscriptionStatus.notStarted.rawValue
            self.transcriptionError = nil
            self.transcriptionEngine = nil
            self.transcriptionProgress = 0
            self.notesStatusRaw = NotesStatus.notStarted.rawValue
            self.notesError = nil
            self.bookmarksData = Data("[]".utf8)
            self.originalTranscriptData = nil
            self.editedTranscriptData = nil
            self.noteVersionsData = Data("[]".utf8)
            self.chatData = Data("[]".utf8)
        }
    }

    @Model
    final class Folder {
        @Attribute(.unique) var name: String
        var createdAt: Date

        init(name: String, createdAt: Date = Date()) {
            self.name = name
            self.createdAt = createdAt
        }
    }
}

typealias Recording = DenoteSchemaV1.Recording
typealias Folder = DenoteSchemaV1.Folder

enum DenoteMigrationPlan: SchemaMigrationPlan {
    static var schemas: [any VersionedSchema.Type] { [DenoteSchemaV1.self] }
    static var stages: [MigrationStage] { [] }
}

enum ModelContainerFactory {
    static func make(inMemory: Bool) throws -> ModelContainer {
        let schema = Schema(versionedSchema: DenoteSchemaV1.self)
        let config: ModelConfiguration
        if inMemory {
            config = ModelConfiguration("Denote", schema: schema, isStoredInMemoryOnly: true, allowsSave: true)
        } else {
            let url = try FileStore.applicationSupportDirectory().appendingPathComponent("Denote.store")
            config = ModelConfiguration("Denote", schema: schema, url: url, allowsSave: true, cloudKitDatabase: .none)
        }
        return try ModelContainer(for: schema, migrationPlan: DenoteMigrationPlan.self, configurations: [config])
    }
}

private let jsonEncoder: JSONEncoder = {
    let e = JSONEncoder()
    e.dateEncodingStrategy = .iso8601
    return e
}()

private let jsonDecoder: JSONDecoder = {
    let d = JSONDecoder()
    d.dateDecodingStrategy = .iso8601
    return d
}()

extension DenoteSchemaV1.Recording {
    var source: RecordingSource { RecordingSource(rawValue: sourceRaw) ?? .microphone }

    var captureState: CaptureState {
        get { CaptureState(rawValue: captureStateRaw) ?? .complete }
        set { captureStateRaw = newValue.rawValue }
    }

    var transcriptionStatus: TranscriptionStatus {
        get { TranscriptionStatus(rawValue: transcriptionStatusRaw) ?? .notStarted }
        set { transcriptionStatusRaw = newValue.rawValue }
    }

    var notesStatus: NotesStatus {
        get { NotesStatus(rawValue: notesStatusRaw) ?? .notStarted }
        set { notesStatusRaw = newValue.rawValue }
    }

    var bookmarks: [Bookmark] {
        get { (try? jsonDecoder.decode([Bookmark].self, from: bookmarksData)) ?? [] }
        set { bookmarksData = (try? jsonEncoder.encode(newValue)) ?? Data("[]".utf8) }
    }

    /// The transcript exactly as the engine produced it. Never modified by edits.
    var originalTranscript: [TranscriptSegment]? {
        get { originalTranscriptData.flatMap { try? jsonDecoder.decode([TranscriptSegment].self, from: $0) } }
        set { originalTranscriptData = newValue.flatMap { try? jsonEncoder.encode($0) } }
    }

    /// User-edited transcript, if any.
    var editedTranscript: [TranscriptSegment]? {
        get { editedTranscriptData.flatMap { try? jsonDecoder.decode([TranscriptSegment].self, from: $0) } }
        set { editedTranscriptData = newValue.flatMap { try? jsonEncoder.encode($0) } }
    }

    /// The transcript the app should display and send to AI: edits win over the original.
    var effectiveTranscript: [TranscriptSegment] { editedTranscript ?? originalTranscript ?? [] }

    var hasTranscriptEdits: Bool { editedTranscriptData != nil }

    var noteVersions: [NoteVersion] {
        get { (try? jsonDecoder.decode([NoteVersion].self, from: noteVersionsData)) ?? [] }
        set { noteVersionsData = (try? jsonEncoder.encode(newValue)) ?? Data("[]".utf8) }
    }

    var latestNotes: NoteVersion? { noteVersions.last }

    var chatMessages: [ChatMessage] {
        get { (try? jsonDecoder.decode([ChatMessage].self, from: chatData)) ?? [] }
        set { chatData = (try? jsonEncoder.encode(newValue)) ?? Data("[]".utf8) }
    }

    func touch() { modifiedAt = Date() }
}
