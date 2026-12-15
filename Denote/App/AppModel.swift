import Foundation
import SwiftData
import SwiftUI

/// Top-level dependency container and coordinator. Everything here runs on the main actor; heavy work is
/// delegated to async engines and the audio backend.
@MainActor
final class AppModel: ObservableObject {
    let container: ModelContainer
    let settings: SettingsStore
    let secrets: SecretStore
    let fileStore: FileStore
    let audioSession: AudioSessionControlling
    let recorder: RecorderController
    let queue: ProcessingQueue
    let isUITesting: Bool
    let liveActivity: LiveActivityController

    @Published var recoverables: [RecoverableItem] = []
    @Published var showRecorder = false
    @Published var selectedRecordingID: UUID?
    @Published var banner: String?
    /// Set by App Intents; consumed by the UI when it is in the foreground.
    @Published var pendingStartRecording = false
    @Published var pendingOpenRecorder = false
    /// When false, the recorder opens in the ready state instead of starting immediately.
    var recorderAutoStart = true

    var context: ModelContext { container.mainContext }

    static let shared: AppModel = AppModel.makeDefault()

    init(container: ModelContainer, settings: SettingsStore, secrets: SecretStore, fileStore: FileStore,
         audioSession: AudioSessionControlling, backendFactory: @escaping () -> RecordingBackend,
         engineOverride: TranscriptionEngine? = nil, jobsURL: URL?, isUITesting: Bool) {
        self.container = container
        self.settings = settings
        self.secrets = secrets
        self.fileStore = fileStore
        self.audioSession = audioSession
        self.isUITesting = isUITesting
        recorder = RecorderController(backendFactory: backendFactory, session: audioSession, fileStore: fileStore)
        let secretsRef = secrets
        let settingsRef = settings
        queue = ProcessingQueue(
            storeURL: jobsURL, context: container.mainContext, settings: settings, fileStore: fileStore,
            engineProvider: { kind in
                if let engineOverride { return engineOverride }
                return AppModel.makeEngine(kind ?? settingsRef.transcriptionEngine, settings: settingsRef, secrets: secretsRef)
            },
            clientProvider: { profile in
                try AppModel.makeClient(profile: profile, secrets: secretsRef)
            }
        )
        liveActivity = LiveActivityController(isEnabled: { !isUITesting && settingsRef.showLiveActivity })
        liveActivity.bind(to: recorder)
        queue.fallbackEngineProvider = {
            guard engineOverride == nil, settingsRef.cloudFallback, settingsRef.transcriptionEngine == .appleOnDevice,
                  AppModel.hasGroqKey(secretsRef) else { return nil }
            return AppModel.makeEngine(.groq, settings: settingsRef, secrets: secretsRef)
        }
        recorder.onStart = { [weak self] id, title, date in self?.recordingStarted(id: id, title: title, date: date) }
        recorder.onFinish = { [weak self] finished in await self?.recordingFinished(finished) }
    }

    static func makeDefault() -> AppModel {
        let args = ProcessInfo.processInfo.arguments
        let uiTesting = args.contains("-uiTesting")
        do {
            if uiTesting {
                let temp = FileManager.default.temporaryDirectory.appendingPathComponent("denote-uitest-\(UUID().uuidString)")
                let defaults = UserDefaults(suiteName: "denote-uitest")!
                defaults.removePersistentDomain(forName: "denote-uitest")
                if args.contains("-skipOnboarding") { defaults.set(true, forKey: SettingsStore.Keys.onboarding) }
                let store = FileStore(root: temp)
                try store.ensureDirectory(temp)
                return AppModel(container: try ModelContainerFactory.make(inMemory: true), settings: SettingsStore(defaults: defaults),
                                secrets: InMemorySecretStore(), fileStore: store, audioSession: LiveAudioSession(),
                                backendFactory: { AudioEngineRecorder() }, engineOverride: MockTranscriptionEngine(),
                                jobsURL: nil, isUITesting: true)
            }
            let store = try FileStore.live()
            return AppModel(container: try ModelContainerFactory.make(inMemory: false), settings: SettingsStore(),
                            secrets: KeychainSecretStore(), fileStore: store, audioSession: LiveAudioSession(),
                            backendFactory: { AudioEngineRecorder() },
                            jobsURL: try FileStore.applicationSupportDirectory().appendingPathComponent("jobs.json"),
                            isUITesting: false)
        } catch {
            fatalError("Denote could not open its data store: \(error)")
        }
    }

    static func makeEngine(_ kind: TranscriptionEngineKind, settings: SettingsStore, secrets: SecretStore) -> TranscriptionEngine {
        switch kind {
        case .appleOnDevice:
            return AppleTranscriptionEngine()
        case .groq:
            let key = (try? secrets.read(account: GroqDefaults.keychainAccount)) ?? nil
            let profile = RemoteTranscriptionProfile(baseURL: GroqDefaults.baseURL, model: settings.groqModel,
                                                     timeoutSeconds: 300, chunkMinutes: 8, enabled: true)
            return RemoteTranscriptionEngine(profile: profile, apiKey: key, displayName: "Groq (\(settings.groqModel))",
                                             missingKeyMessage: "Add your Groq API key in Settings › Transcription.")
        case .remote:
            let key = (try? secrets.read(account: RemoteTranscriptionProfile.keychainAccount)) ?? nil
            return RemoteTranscriptionEngine(profile: settings.remoteTranscription, apiKey: key)
        }
    }

    static func hasGroqKey(_ secrets: SecretStore) -> Bool {
        guard let key = (try? secrets.read(account: GroqDefaults.keychainAccount)) ?? nil else { return false }
        return !key.isEmpty
    }

    static func makeClient(profile: AIProfile, secrets: SecretStore) throws -> OpenAICompatibleClient {
        let base = try EndpointURL.normalize(profile.baseURL)
        guard !profile.model.trimmingCharacters(in: .whitespaces).isEmpty else {
            throw AIClientError.notConfigured("Choose a model for \(profile.name) in Settings › AI Providers.")
        }
        let key: String?
        do {
            key = try secrets.read(account: profile.keychainAccount)
        } catch {
            throw AIClientError.notConfigured(error.localizedDescription)
        }
        if profile.preset.requiresKey && (key ?? "").isEmpty {
            // Some proxies don't need keys; warn but continue.
        }
        return OpenAICompatibleClient(baseURL: base, apiKey: key, timeout: profile.timeoutSeconds, session: AISessionFactory.shared)
    }

    // MARK: Setup helpers

    /// Recordings with audio whose transcription failed or couldn't run.
    func failedTranscriptions() -> [Recording] {
        let all = (try? context.fetch(FetchDescriptor<Recording>())) ?? []
        return all.filter {
            ($0.transcriptionStatus == .failed || $0.transcriptionStatus == .unavailable)
                && !$0.audioFiles.isEmpty && $0.captureState != .recording
        }
    }

    /// Queues every failed transcription again with the current engine. Returns how many were queued.
    @discardableResult
    func retryFailedTranscriptions() -> Int {
        let failed = failedTranscriptions()
        for recording in failed { queue.enqueueTranscription(for: recording) }
        return failed.count
    }

    /// Recordings that are transcribed but have no notes yet.
    func recordingsMissingNotes() -> [Recording] {
        let all = (try? context.fetch(FetchDescriptor<Recording>())) ?? []
        return all.filter { !$0.effectiveTranscript.isEmpty && $0.noteVersions.isEmpty && $0.notesStatus != .queued && $0.notesStatus != .running }
    }

    // MARK: Launch

    func onLaunch() {
        liveActivity.endStaleActivities()
        scanForRecoverables()
        queue.reconcile()
    }

    func scanForRecoverables() {
        let all = (try? context.fetch(FetchDescriptor<Recording>())) ?? []
        let known = Set(all.map(\.id))
        let unfinished = Set(all.filter { $0.captureState == .recording && $0.id != recorder.recordingID }.map(\.id))
        recoverables = RecoveryScanner(fileStore: fileStore).scan(knownIDs: known, unfinishedIDs: unfinished)
            .filter { $0.id != recorder.recordingID }
    }

    // MARK: Recording lifecycle

    private func recordingStarted(id: UUID, title: String, date: Date) {
        let recording = Recording(id: id, title: title, createdAt: date, source: .microphone, captureState: .recording)
        context.insert(recording)
        try? context.save()
    }

    private func recordingFinished(_ finished: FinishedRecording) async {
        let recording = fetch(finished.id) ?? {
            let r = Recording(id: finished.id, title: finished.title, createdAt: finished.startedAt, source: .microphone, captureState: .recording)
            context.insert(r)
            return r
        }()
        recording.title = finished.title
        recording.bookmarks = finished.bookmarks
        // Save immediately with the raw segments so nothing is lost even if merging fails.
        recording.audioFiles = finished.segments
        recording.duration = finished.duration
        recording.captureState = .complete
        if settings.autoTranscribe { recording.transcriptionStatus = .queued }
        recording.touch()
        try? context.save()
        selectedRecordingID = recording.id
        // Merge in the background so the recorder closes immediately; transcription starts after.
        let id = recording.id
        Task { @MainActor in
            guard let recording = self.fetch(id) else { return }
            await self.consolidateAudio(for: recording, segments: finished.segments)
            guard let recording = self.fetch(id) else { return }
            self.markJournalFinished(recording)
            if self.settings.autoTranscribe {
                recording.transcriptionStatus = .notStarted
                self.queue.enqueueTranscription(for: recording)
            }
        }
    }

    /// Verifies segments, merges them into one M4A when possible, and only then removes the segments.
    func consolidateAudio(for recording: Recording, segments: [String]) async {
        let urls = fileStore.audioURLs(for: recording.id, files: segments)
        let readable = await AudioTools.readableSegments(urls)
        guard !readable.isEmpty else {
            banner = "No audio was captured for \(recording.title)."
            return
        }
        let readableNames = readable.map { $0.url.lastPathComponent }
        let total = readable.reduce(0) { $0 + $1.duration }
        recording.audioFiles = readableNames
        recording.duration = total
        try? context.save()
        guard readable.count > 1 else { return }
        let merged = fileStore.directory(for: recording.id).appendingPathComponent("audio.m4a")
        do {
            let mergedDuration = try await AudioTools.merge(segments: readable.map(\.url), into: merged)
            guard abs(mergedDuration - total) < max(1.0, total * 0.01) else {
                try? FileManager.default.removeItem(at: merged)
                return
            }
            try? FileManager.default.setAttributes([.protectionKey: FileStore.fileProtection], ofItemAtPath: merged.path)
            recording.audioFiles = ["audio.m4a"]
            recording.duration = mergedDuration
            try? context.save()
            for url in readable.map(\.url) { try? FileManager.default.removeItem(at: url) }
        } catch {
            // Keep the segments; playback and transcription work across them.
            try? FileManager.default.removeItem(at: merged)
        }
    }

    private func markJournalFinished(_ recording: Recording) {
        let url = fileStore.journalURL(for: recording.id)
        guard var journal = try? RecordingJournal.load(from: url) else { return }
        journal.state = .finished
        journal.segments = recording.audioFiles
        journal.updatedAt = Date()
        try? journal.save(to: url)
    }

    // MARK: Recovery

    func recover(_ item: RecoverableItem) async {
        let recording = fetch(item.id) ?? {
            let r = Recording(id: item.id, title: item.title, createdAt: item.startedAt, source: .recovered, captureState: .recovered)
            context.insert(r)
            return r
        }()
        recording.captureState = .recovered
        recording.bookmarks = item.bookmarks
        recording.audioFiles = item.audioFiles
        try? context.save()
        await consolidateAudio(for: recording, segments: item.audioFiles)
        markJournalFinished(recording)
        recoverables.removeAll { $0.id == item.id }
        if settings.autoTranscribe && !recording.audioFiles.isEmpty { queue.enqueueTranscription(for: recording) }
    }

    /// Deletes recoverable files. Only called after explicit user confirmation.
    func discard(_ item: RecoverableItem) {
        if let recording = fetch(item.id) { context.delete(recording); try? context.save() }
        try? fileStore.deleteRecording(id: item.id)
        recoverables.removeAll { $0.id == item.id }
    }

    // MARK: Library operations

    func fetch(_ id: UUID) -> Recording? {
        var descriptor = FetchDescriptor<Recording>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    func delete(_ recording: Recording) {
        guard recording.id != recorder.recordingID else { return }
        queue.cancel(recordingID: recording.id)
        let id = recording.id
        // Leave the screen first so no view reads the object after it is deleted.
        if selectedRecordingID == id { selectedRecordingID = nil }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 400_000_000)
            guard let target = self.fetch(id) else { return }
            self.context.delete(target)
            try? self.context.save()
            try? self.fileStore.deleteRecording(id: id)
        }
    }

    func importAudio(from url: URL) async {
        let all = (try? context.fetch(FetchDescriptor<Recording>())) ?? []
        var hashes: [String: UUID] = [:]
        for r in all { if let h = r.importHash { hashes[h] = r.id } }
        do {
            let imported = try await AudioImporter.importAudio(from: url, fileStore: fileStore, existingHashes: hashes)
            let recording = Recording(id: imported.id, title: imported.title, source: .imported,
                                      audioFiles: [imported.fileName], captureState: .complete)
            recording.duration = imported.duration
            recording.importHash = imported.hash
            context.insert(recording)
            try? context.save()
            if settings.autoTranscribe { queue.enqueueTranscription(for: recording) }
            selectedRecordingID = recording.id
            banner = "Imported \(imported.title)."
        } catch ImportError.duplicate(let existing) {
            banner = ImportError.duplicate(existing).localizedDescription
            selectedRecordingID = existing
        } catch {
            banner = error.localizedDescription
        }
    }

    func snapshot(_ r: Recording) -> RecordingSnapshot {
        RecordingSnapshot(id: r.id, title: r.title, createdAt: r.createdAt, modifiedAt: r.modifiedAt, duration: r.duration,
                          source: r.sourceRaw, audioFiles: r.audioFiles, languageCode: r.languageCode, isFavorite: r.isFavorite,
                          folderName: r.folderName, importHash: r.importHash, transcriptionStatus: r.transcriptionStatusRaw,
                          transcriptionEngine: r.transcriptionEngine, bookmarks: r.bookmarks,
                          originalTranscript: r.originalTranscript, editedTranscript: r.editedTranscript,
                          noteVersions: r.noteVersions, chat: r.chatMessages)
    }

    /// Writes a backup of all recordings (audio + metadata, no credentials) to a temporary file.
    func makeBackup() async throws -> URL {
        let all = (try? context.fetch(FetchDescriptor<Recording>(sortBy: [SortDescriptor(\.createdAt)]))) ?? []
        let folders = ((try? context.fetch(FetchDescriptor<Folder>())) ?? []).map(\.name)
        let finished = all.filter { $0.id != recorder.recordingID }
        let manifest = BackupManifest(appVersion: AppInfo.versionString, recordings: finished.map(snapshot), folders: folders)
        var files: [(String, URL)] = []
        for r in finished {
            for name in r.audioFiles {
                let url = fileStore.audioURL(for: r.id, relativePath: name)
                if FileManager.default.fileExists(atPath: url.path) { files.append(("\(r.id.uuidString)/\(name)", url)) }
            }
        }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd-HHmm"
        let output = FileManager.default.temporaryDirectory.appendingPathComponent("Denote-Backup-\(df.string(from: Date())).\(BackupArchive.fileExtension)")
        try? FileManager.default.removeItem(at: output)
        let filesCopy = files
        try await Task.detached(priority: .userInitiated) {
            try BackupArchive.write(manifest: manifest, files: filesCopy.map { (archivePath: $0.0, url: $0.1) }, to: output)
        }.value
        return output
    }

    /// Restores recordings from a backup. Existing recordings with the same ID are kept (not overwritten).
    func restoreBackup(from url: URL) async throws -> Int {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let staging = FileManager.default.temporaryDirectory.appendingPathComponent("denote-restore-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: staging) }
        let (manifest, extracted) = try await Task.detached(priority: .userInitiated) {
            try BackupArchive.read(from: url, extractTo: staging)
        }.value
        var restored = 0
        for snap in manifest.recordings where fetch(snap.id) == nil {
            let dir = try fileStore.createDirectory(for: snap.id)
            var files: [String] = []
            for name in snap.audioFiles {
                guard let source = extracted["\(snap.id.uuidString)/\(name)"] else { continue }
                let destination = dir.appendingPathComponent(name)
                try? FileManager.default.removeItem(at: destination)
                try FileManager.default.moveItem(at: source, to: destination)
                try? FileManager.default.setAttributes([.protectionKey: FileStore.fileProtection], ofItemAtPath: destination.path)
                files.append(name)
            }
            let r = Recording(id: snap.id, title: snap.title, createdAt: snap.createdAt,
                              source: RecordingSource(rawValue: snap.source) ?? .imported, audioFiles: files, captureState: .complete)
            r.modifiedAt = snap.modifiedAt
            r.duration = snap.duration
            r.languageCode = snap.languageCode
            r.isFavorite = snap.isFavorite
            r.folderName = snap.folderName
            r.importHash = snap.importHash
            let status = TranscriptionStatus(rawValue: snap.transcriptionStatus) ?? .notStarted
            r.transcriptionStatus = (status == .completed) ? .completed : .notStarted
            r.transcriptionEngine = snap.transcriptionEngine
            r.bookmarks = snap.bookmarks
            r.originalTranscript = snap.originalTranscript
            r.editedTranscript = snap.editedTranscript
            r.noteVersions = snap.noteVersions
            r.notesStatus = snap.noteVersions.isEmpty ? .notStarted : .completed
            r.chatMessages = snap.chat
            context.insert(r)
            restored += 1
        }
        let existingFolders = Set(((try? context.fetch(FetchDescriptor<Folder>())) ?? []).map(\.name))
        for name in Set(manifest.folders).subtracting(existingFolders) { context.insert(Folder(name: name)) }
        try context.save()
        return restored
    }

    /// Deletes every recording and file. Settings and API keys are kept unless `includeSettings`.
    func deleteAllData() {
        guard !recorder.state.isActive else { return }
        let all = (try? context.fetch(FetchDescriptor<Recording>())) ?? []
        for r in all { queue.cancel(recordingID: r.id); context.delete(r) }
        for f in (try? context.fetch(FetchDescriptor<Folder>())) ?? [] { context.delete(f) }
        try? context.save()
        for id in fileStore.recordingDirectoryIDs() { try? fileStore.deleteRecording(id: id) }
        recoverables = []
        selectedRecordingID = nil
    }
}

enum AppInfo {
    static var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?" }
    static var build: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?" }
    static var commit: String { Bundle.main.object(forInfoDictionaryKey: "DenoteGitCommit") as? String ?? "local" }
    static var versionString: String { "\(version) (\(build))" }
}
