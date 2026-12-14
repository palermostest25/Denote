import SwiftData
import XCTest
@testable import Denote

final class PersistenceTests: XCTestCase {
    @MainActor
    func testRecordingRoundTripsThroughOnDiskStoreAcrossRelaunch() throws {
        let dir = Fixtures.tempDirectory()
        let url = dir.appendingPathComponent("test.store")
        let schema = Schema(versionedSchema: DenoteSchemaV1.self)
        let id = UUID()
        do {
            let container = try ModelContainer(for: schema, migrationPlan: DenoteMigrationPlan.self,
                                               configurations: [ModelConfiguration(schema: schema, url: url)])
            let context = ModelContext(container)
            let r = Recording(id: id, title: "Lecture", source: .microphone, audioFiles: ["audio.m4a"], captureState: .complete)
            r.duration = 3600
            r.originalTranscript = Fixtures.segments(3)
            var edited = Fixtures.segments(3)
            edited[0].text = "Edited text"
            edited[0].speaker = "Alex"
            r.editedTranscript = edited
            r.bookmarks = [Bookmark(time: 12, label: "Important")]
            r.noteVersions = [NoteVersion(isManualEdit: false, profileName: "P", model: "m", templateID: "meeting",
                                          notes: GeneratedNotes(summary: "Sum"), fallbackText: nil, coverage: nil)]
            r.chatMessages = [ChatMessage(role: .user, content: "q")]
            context.insert(r)
            try context.save()
        }
        // "Relaunch": a fresh container on the same file.
        let container = try ModelContainer(for: schema, migrationPlan: DenoteMigrationPlan.self,
                                           configurations: [ModelConfiguration(schema: schema, url: url)])
        let context = ModelContext(container)
        let fetched = try XCTUnwrap(context.fetch(FetchDescriptor<Recording>()).first)
        XCTAssertEqual(fetched.id, id)
        XCTAssertEqual(fetched.duration, 3600)
        XCTAssertEqual(fetched.originalTranscript?.first?.text, Fixtures.segments(3).first?.text, "original must be preserved")
        XCTAssertEqual(fetched.effectiveTranscript.first?.text, "Edited text")
        XCTAssertEqual(fetched.effectiveTranscript.first?.speaker, "Alex")
        XCTAssertEqual(fetched.bookmarks.first?.label, "Important")
        XCTAssertEqual(fetched.latestNotes?.notes?.summary, "Sum")
        XCTAssertEqual(fetched.chatMessages.count, 1)
        XCTAssertEqual(fetched.transcriptionStatus, .notStarted)
    }
}

final class JournalAndRecoveryTests: XCTestCase {
    func testJournalRoundTrip() throws {
        let dir = Fixtures.tempDirectory()
        let journal = RecordingJournal(id: UUID(), title: "T", startedAt: Date(timeIntervalSince1970: 1000), state: .recording,
                                       segments: ["segment-0001.m4a"], bookmarks: [Bookmark(time: 1, label: "b")], updatedAt: Date())
        let url = dir.appendingPathComponent("journal.json")
        try journal.save(to: url)
        let loaded = try RecordingJournal.load(from: url)
        XCTAssertEqual(loaded.id, journal.id)
        XCTAssertEqual(loaded.segments, journal.segments)
        XCTAssertEqual(loaded.state, .recording)
    }

    func testScannerFindsInterruptedAndOrphanedButNotFinished() throws {
        let store = FileStore(root: Fixtures.tempDirectory())
        // 1. Interrupted recording (journal says recording, not in DB)
        let interrupted = UUID()
        try store.createDirectory(for: interrupted)
        for name in ["segment-0002.m4a", "segment-0001.m4a", "segment-0003.m4a"] {
            try Data("x".utf8).write(to: store.directory(for: interrupted).appendingPathComponent(name))
        }
        try RecordingJournal(id: interrupted, title: "Crash", startedAt: Date(), state: .recording,
                             segments: ["segment-0001.m4a", "segment-0002.m4a"], bookmarks: [], updatedAt: Date())
            .save(to: store.journalURL(for: interrupted))
        // 2. Orphaned audio (no journal, not in DB)
        let orphan = UUID()
        try store.createDirectory(for: orphan)
        try Data("x".utf8).write(to: store.directory(for: orphan).appendingPathComponent("original.wav"))
        // 3. Known, finished recording
        let known = UUID()
        try store.createDirectory(for: known)
        try Data("x".utf8).write(to: store.directory(for: known).appendingPathComponent("audio.m4a"))
        // 4. Empty folder – ignored
        try store.createDirectory(for: UUID())

        let items = RecoveryScanner(fileStore: store).scan(knownIDs: [known], unfinishedIDs: [])
        XCTAssertEqual(items.count, 2)
        let crash = try XCTUnwrap(items.first { $0.id == interrupted })
        XCTAssertEqual(crash.kind, .interruptedRecording)
        XCTAssertEqual(crash.audioFiles, ["segment-0001.m4a", "segment-0002.m4a", "segment-0003.m4a"])
        XCTAssertEqual(items.first { $0.id == orphan }?.kind, .orphanedAudio)
        XCTAssertFalse(items.contains { $0.id == known })
    }

    func testScannerFlagsKnownRecordingStillMarkedRecording() throws {
        let store = FileStore(root: Fixtures.tempDirectory())
        let id = UUID()
        try store.createDirectory(for: id)
        try Data("x".utf8).write(to: store.directory(for: id).appendingPathComponent("segment-0001.m4a"))
        let items = RecoveryScanner(fileStore: store).scan(knownIDs: [id], unfinishedIDs: [id])
        XCTAssertEqual(items.first?.kind, .interruptedRecording)
    }

    func testDeleteRemovesDirectory() throws {
        let store = FileStore(root: Fixtures.tempDirectory())
        let id = UUID()
        try store.createDirectory(for: id)
        XCTAssertTrue(store.recordingDirectoryIDs().contains(id))
        try store.deleteRecording(id: id)
        XCTAssertFalse(store.recordingDirectoryIDs().contains(id))
    }
}

final class BackupTests: XCTestCase {
    func testRoundTripPreservesAudioAndMetadataWithoutSecrets() throws {
        let dir = Fixtures.tempDirectory()
        let id = UUID()
        let audio = dir.appendingPathComponent("audio.m4a")
        let bytes = Data((0..<300_000).map { UInt8($0 % 251) })
        try bytes.write(to: audio)
        let snapshot = RecordingSnapshot(id: id, title: "Talk", createdAt: Date(timeIntervalSince1970: 5), modifiedAt: Date(timeIntervalSince1970: 6),
                                         duration: 42, source: "microphone", audioFiles: ["audio.m4a"], languageCode: "en-AU",
                                         isFavorite: true, folderName: "Uni", importHash: nil, transcriptionStatus: "completed",
                                         transcriptionEngine: "Mock", bookmarks: [], originalTranscript: Fixtures.segments(2),
                                         editedTranscript: nil, noteVersions: [], chat: [])
        let manifest = BackupManifest(appVersion: "test", recordings: [snapshot], folders: ["Uni"])
        let output = dir.appendingPathComponent("b.denotebackup")
        try BackupArchive.write(manifest: manifest, files: [(archivePath: "\(id.uuidString)/audio.m4a", url: audio)], to: output)

        let raw = try Data(contentsOf: output)
        XCTAssertNil(raw.range(of: Data("sk-".utf8)), "backup must not contain API keys")
        XCTAssertNil(raw.range(of: Data("Bearer".utf8)))

        let extractDir = dir.appendingPathComponent("extract")
        let (decoded, files) = try BackupArchive.read(from: output, extractTo: extractDir)
        XCTAssertEqual(decoded.recordings, [snapshot])
        XCTAssertEqual(decoded.folders, ["Uni"])
        let restored = try XCTUnwrap(files["\(id.uuidString)/audio.m4a"])
        XCTAssertEqual(try Data(contentsOf: restored), bytes)
    }

    func testRejectsNonBackupAndTraversal() throws {
        let dir = Fixtures.tempDirectory()
        let bogus = dir.appendingPathComponent("x.denotebackup")
        try Data("hello".utf8).write(to: bogus)
        XCTAssertThrowsError(try BackupArchive.read(from: bogus, extractTo: dir))
        XCTAssertNil(BackupArchive.sanitize("../etc/passwd"))
        XCTAssertNil(BackupArchive.sanitize("\(UUID().uuidString)/../x"))
        XCTAssertNil(BackupArchive.sanitize("not-a-uuid/file"))
        XCTAssertNotNil(BackupArchive.sanitize("\(UUID().uuidString)/audio.m4a"))
    }

    func testTruncatedBackupFails() throws {
        let dir = Fixtures.tempDirectory()
        let audio = dir.appendingPathComponent("a.m4a")
        try Data(repeating: 1, count: 10_000).write(to: audio)
        let id = UUID()
        let output = dir.appendingPathComponent("t.denotebackup")
        try BackupArchive.write(manifest: BackupManifest(appVersion: "t", recordings: [], folders: []),
                                files: [(archivePath: "\(id.uuidString)/a.m4a", url: audio)], to: output)
        let data = try Data(contentsOf: output)
        try data.prefix(data.count - 100).write(to: output)
        XCTAssertThrowsError(try BackupArchive.read(from: output, extractTo: dir.appendingPathComponent("e")))
    }
}

final class ExportTests: XCTestCase {
    func testMarkdownDistinguishesAIAndIncludesSections() {
        let notes = GeneratedNotes(title: "T", summary: "Summary here", keyPoints: ["K1"], decisions: ["D1"],
                                   actionItems: [ActionItem(task: "Do it", owner: nil, dueDate: "Friday")], openQuestions: ["Q?"])
        let version = NoteVersion(isManualEdit: false, profileName: "P", model: "model-x", templateID: nil, notes: notes, fallbackText: nil, coverage: nil)
        let md = Exporter.markdown(title: "Meeting", date: Date(), duration: 65, notes: version, segments: Fixtures.segments(2), bookmarks: [])
        XCTAssertTrue(md.contains("# Meeting"))
        XCTAssertTrue(md.contains("AI-generated with model-x"))
        XCTAssertTrue(md.contains("- [ ] Do it (due Friday)"))
        XCTAssertFalse(md.contains("—"), "no owner should be invented")
        XCTAssertTrue(md.contains("## Transcript"))
    }

    func testSRTFormatting() {
        let srt = Exporter.srt([TranscriptSegment(id: 1, start: 3661.5, end: 3662.25, text: "Hi")])
        XCTAssertEqual(srt, "1\n01:01:01,500 --> 01:01:02,250\nHi\n")
    }

    func testSafeFileName() {
        XCTAssertEqual(Exporter.safeFileName("a/b:c"), "a-b-c")
        XCTAssertEqual(Exporter.safeFileName("   "), "Denote Recording")
    }

    func testClockString() {
        XCTAssertEqual(65.0.clockString, "1:05")
        XCTAssertEqual(3725.0.clockString, "1:02:05")
        XCTAssertEqual(Double.nan.clockString, "0:00")
    }
}

final class SecurityTests: XCTestCase {
    func testRedactorRemovesCredentials() {
        let text = "Authorization: Bearer abc.def-123456 api_key=supersecret token: xyz123 sk-abcd1234567890"
        let redacted = Redactor.redact(text)
        XCTAssertFalse(redacted.contains("abc.def-123456"))
        XCTAssertFalse(redacted.contains("supersecret"))
        XCTAssertFalse(redacted.contains("xyz123"))
        XCTAssertFalse(redacted.contains("1234567890"))
        XCTAssertEqual(Redactor.redact("key is hunter22", secret: "hunter22"), "key is [REDACTED]")
        let safeURL = Redactor.redact(url: URL(string: "https://u:p@h.example/v1?key=1")!)
        XCTAssertFalse(safeURL.contains("u:p@"))
        XCTAssertFalse(safeURL.contains("key=1"))
        XCTAssertTrue(safeURL.hasPrefix("https://h.example/v1"))
    }

    func testInMemoryStoreSurfacesEntitlementFailure() {
        let store = InMemorySecretStore()
        store.failure = .missingEntitlement
        XCTAssertThrowsError(try store.write("k", account: "a")) {
            XCTAssertEqual($0 as? SecretStoreError, .missingEntitlement)
        }
        XCTAssertTrue(SecretStoreError.missingEntitlement.localizedDescription.contains("never stores keys in plain text"))
    }

    func testKeychainStoreRoundTripOrReportsEntitlement() throws {
        let store = KeychainSecretStore(service: "dev.denby.denote.tests.\(UUID().uuidString)")
        do {
            try store.write("value-1", account: "acct")
            XCTAssertEqual(try store.read(account: "acct"), "value-1")
            try store.write("value-2", account: "acct")
            XCTAssertEqual(try store.read(account: "acct"), "value-2")
            try store.delete(account: "acct")
            XCTAssertNil(try store.read(account: "acct"))
        } catch SecretStoreError.missingEntitlement {
            throw XCTSkip("Keychain unavailable in this unsigned simulator build; mapping verified separately.")
        }
    }

    func testMissingEntitlementStatusMaps() {
        XCTAssertEqual(KeychainSecretStore.map(errSecMissingEntitlement), .missingEntitlement)
        XCTAssertEqual(KeychainSecretStore.map(errSecInteractionNotAllowed), .interactionNotAllowed)
    }

    @MainActor
    func testSettingsNeverPersistKeys() throws {
        let suite = "denote-test-\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: suite))
        let settings = SettingsStore(defaults: defaults)
        settings.upsert(AIProfile(name: "Proxy", preset: .cliProxyAPI, baseURL: "https://p.example/v1", model: "m"))
        XCTAssertFalse(settings.autoSummarize, "AI auto-summary must be off by default")
        XCTAssertFalse(settings.aiProcessingEnabled, "AI processing must be off by default")
        XCTAssertTrue(settings.autoTranscribe)
        let dump = defaults.dictionaryRepresentation().description
        XCTAssertFalse(dump.lowercased().contains("apikey"))
        let reloaded = SettingsStore(defaults: defaults)
        XCTAssertEqual(reloaded.profiles.first?.name, "Proxy")
        XCTAssertEqual(reloaded.defaultProfile?.id, settings.profiles.first?.id)
        defaults.removePersistentDomain(forName: suite)
    }
}
