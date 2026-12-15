import Foundation
import SwiftData
import UIKit

struct ProcessingJob: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable {
        case transcribe
        case notes
        /// AI speaker labelling of an existing transcript.
        case speakers
    }

    var id: UUID = UUID()
    var recordingID: UUID
    var kind: Kind
    var templateID: String?
    var profileID: UUID?
    var model: String?
    /// Transcription engine override (raw `TranscriptionEngineKind`); nil uses the Settings choice.
    var engine: String?
    var createdAt: Date = Date()
    var attempts: Int = 0
}

/// A persisted, sequential job queue. Jobs survive suspension/termination and resume at next launch.
/// It never retries forever: a job that fails is removed and its recording shows a retryable error.
@MainActor
final class ProcessingQueue: ObservableObject {
    @Published private(set) var jobs: [ProcessingJob] = []
    @Published private(set) var activeJob: ProcessingJob?
    @Published private(set) var downloadProgress: Double?
    /// Last speaker-detection failure per recording, shown in the transcript.
    @Published var speakerErrors: [UUID: String] = [:]

    private let storeURL: URL?
    private let context: ModelContext
    private let settings: SettingsStore
    private let fileStore: FileStore
    private let engineProvider: @MainActor (TranscriptionEngineKind?) -> TranscriptionEngine
    /// Engine to retry with when the primary engine fails (opt-in cloud fallback). nil = no fallback.
    var fallbackEngineProvider: @MainActor () -> TranscriptionEngine? = { nil }
    private let clientProvider: @MainActor (AIProfile) throws -> OpenAICompatibleClient
    private var worker: Task<Void, Never>?
    private var currentTask: Task<Void, Never>?
    var isPaused = false
    /// Injectable for tests.
    var isAppActive: () -> Bool = { UIApplication.shared.applicationState == .active }

    init(storeURL: URL?, context: ModelContext, settings: SettingsStore, fileStore: FileStore,
         engineProvider: @escaping @MainActor (TranscriptionEngineKind?) -> TranscriptionEngine,
         clientProvider: @escaping @MainActor (AIProfile) throws -> OpenAICompatibleClient) {
        self.storeURL = storeURL
        self.context = context
        self.settings = settings
        self.fileStore = fileStore
        self.engineProvider = engineProvider
        self.clientProvider = clientProvider
        load()
    }

    // MARK: Public API

    func enqueueTranscription(for recording: Recording, engine: TranscriptionEngineKind? = nil) {
        guard !jobs.contains(where: { $0.recordingID == recording.id && $0.kind == .transcribe }) else { return }
        recording.transcriptionStatus = .queued
        recording.transcriptionError = nil
        recording.transcriptionProgress = 0
        save()
        append(ProcessingJob(recordingID: recording.id, kind: .transcribe, engine: engine?.rawValue))
    }

    func enqueueSpeakers(for recording: Recording) {
        guard !jobs.contains(where: { $0.recordingID == recording.id && $0.kind == .speakers }) else { return }
        speakerErrors[recording.id] = nil
        append(ProcessingJob(recordingID: recording.id, kind: .speakers))
    }

    func enqueueNotes(for recording: Recording, templateID: String?, profileID: UUID?, model: String? = nil) {
        guard !jobs.contains(where: { $0.recordingID == recording.id && $0.kind == .notes }) else { return }
        recording.notesStatus = .queued
        recording.notesError = nil
        save()
        append(ProcessingJob(recordingID: recording.id, kind: .notes, templateID: templateID, profileID: profileID, model: model))
    }

    func cancel(recordingID: UUID, kind: ProcessingJob.Kind? = nil) {
        let matches: (ProcessingJob) -> Bool = { $0.recordingID == recordingID && (kind == nil || $0.kind == kind) }
        if let active = activeJob, matches(active) {
            currentTask?.cancel()
        }
        let removed = jobs.filter(matches)
        jobs.removeAll(where: matches)
        persist()
        for job in removed where job != activeJob {
            if let recording = fetch(job.recordingID) {
                if job.kind == .transcribe { recording.transcriptionStatus = .notStarted }
                else if job.kind == .notes { recording.notesStatus = recording.noteVersions.isEmpty ? .notStarted : .completed }
            }
        }
        save()
    }

    func isQueued(_ recordingID: UUID, kind: ProcessingJob.Kind) -> Bool {
        jobs.contains { $0.recordingID == recordingID && $0.kind == kind }
    }

    /// Reconciles recordings whose status says in-progress but which have no job (e.g. after a crash).
    func reconcile() {
        let descriptor = FetchDescriptor<Recording>()
        guard let all = try? context.fetch(descriptor) else { return }
        for recording in all {
            if [.queued, .running].contains(recording.transcriptionStatus), !isQueued(recording.id, kind: .transcribe) {
                append(ProcessingJob(recordingID: recording.id, kind: .transcribe), start: false)
                recording.transcriptionStatus = .queued
            }
            if [.queued, .running].contains(recording.notesStatus), !isQueued(recording.id, kind: .notes) {
                recording.notesStatus = recording.noteVersions.isEmpty ? .notStarted : .completed
            }
        }
        save()
        startIfNeeded()
    }

    func startIfNeeded() {
        guard worker == nil, !isPaused, !jobs.isEmpty else { return }
        worker = Task { [weak self] in
            await self?.runLoop()
        }
    }

    // MARK: Worker

    private func runLoop() async {
        while let job = jobs.first, !isPaused {
            activeJob = job
            var background = UIBackgroundTaskIdentifier.invalid
            background = UIApplication.shared.beginBackgroundTask(withName: "Denote processing") { [weak self] in
                // Out of background time: stop cleanly; the job stays queued and resumes next launch.
                MainActor.assumeIsolated {
                    self?.isPaused = true
                    self?.currentTask?.cancel()
                }
            }
            let task = Task { [weak self] in
                guard let self else { return }
                switch job.kind {
                case .transcribe: await self.runTranscription(job)
                case .notes: await self.runNotes(job)
                case .speakers: await self.runSpeakers(job)
                }
            }
            currentTask = task
            await task.value
            currentTask = nil
            if background != .invalid { UIApplication.shared.endBackgroundTask(background) }
            if isPaused {
                // Expired: keep the job for next launch, mark recording as queued.
                if let recording = fetch(job.recordingID) {
                    if job.kind == .transcribe { recording.transcriptionStatus = .queued }
                    else if job.kind == .notes { recording.notesStatus = .queued }
                    save()
                }
                break
            }
            jobs.removeAll { $0.id == job.id }
            persist()
            activeJob = nil
        }
        activeJob = nil
        worker = nil
    }

    /// Called when the app returns to the foreground.
    func resume() {
        isPaused = false
        startIfNeeded()
    }

    private func runTranscription(_ job: ProcessingJob) async {
        let recordingID = job.recordingID
        guard let recording = fetch(recordingID) else { return }
        recording.transcriptionStatus = .running
        recording.transcriptionProgress = 0
        recording.transcriptionError = nil
        save()
        let files = fileStore.existingAudioURLs(for: recording.id, files: recording.audioFiles)
        guard !files.isEmpty else {
            fail(recording, "The audio file is missing, so it can't be transcribed.")
            return
        }
        let primary = engineProvider(job.engine.flatMap(TranscriptionEngineKind.init(rawValue:)))
        let locale = recording.languageCode.map(Locale.init(identifier:)) ?? settings.transcriptionLocale
        do {
            let output: TranscriptionOutput
            do {
                output = try await transcribe(recordingID: recordingID, files: files, locale: locale, engine: primary)
            } catch {
                if Self.isCancellation(error) || !isAppActive() { throw error }
                guard job.engine == nil, let fallback = fallbackEngineProvider() else { throw error }
                // Opt-in cloud fallback: the user chose to upload audio if on-device transcription fails.
                if let recording = fetch(recordingID) { recording.transcriptionProgress = 0 }
                do {
                    output = try await transcribe(recordingID: recordingID, files: files, locale: locale, engine: fallback)
                } catch {
                    if Self.isCancellation(error) { throw error }
                    throw TranscriptionError.failed("On-device and \(fallback.name) both failed. \(error.localizedDescription)")
                }
            }
            guard let recording = fetch(recordingID) else { return }
            recording.originalTranscript = output.segments
            recording.editedTranscript = nil
            recording.transcriptionEngine = output.engineName
            recording.languageCode = output.localeIdentifier ?? recording.languageCode
            recording.transcriptionStatus = .completed
            recording.transcriptionProgress = 1
            recording.transcriptionError = nil
            recording.touch()
            save()
            // Speakers first, so the notes can use their names.
            if settings.autoDetectSpeakers, settings.isAIReady {
                enqueueSpeakers(for: recording)
            }
            if settings.autoSummarize, settings.aiProcessingEnabled, settings.defaultProfile != nil {
                enqueueNotes(for: recording, templateID: nil, profileID: nil)
            }
        } catch {
            downloadProgress = nil
            guard let recording = fetch(recordingID) else { return }
            if Self.isCancellation(error) {
                if isPaused { return }
                recording.transcriptionStatus = .notStarted
                recording.transcriptionError = "Cancelled."
                save()
            } else if !isAppActive() {
                // On-device speech can be refused while the app is in the background. Keep the job and
                // resume it when Denote is next opened instead of reporting a failure.
                isPaused = true
                recording.transcriptionStatus = .queued
                save()
            } else if case TranscriptionError.unavailable(let reason) = error {
                recording.transcriptionStatus = .unavailable
                recording.transcriptionError = reason
                save()
            } else {
                fail(recording, error.localizedDescription)
            }
        }
    }

    private static func isCancellation(_ error: Error) -> Bool {
        Task.isCancelled || (error as? TranscriptionError) == .cancelled || error is CancellationError
    }

    private func transcribe(recordingID: UUID, files: [URL], locale: Locale, engine: TranscriptionEngine) async throws -> TranscriptionOutput {
        switch await engine.availability(for: locale) {
        case .available: break
        case .needsDownload:
            downloadProgress = 0
            do {
                try await engine.prepareAssets(for: locale) { value in
                    Task { @MainActor [weak self] in self?.downloadProgress = value }
                }
            } catch {
                downloadProgress = nil
                if Task.isCancelled { throw error }
                throw TranscriptionError.unavailable("Apple's speech model for \(locale.identifier) needs to download once before on-device transcription works. Connect to the internet and tap Try Again, or use Groq in Settings › Transcription. (\(error.localizedDescription))")
            }
            downloadProgress = nil
        case .unsupportedLocale(let id):
            throw TranscriptionError.unavailable("On-device transcription doesn't support \(id) on this device. Choose another language or switch to Groq in Settings › Transcription. Your audio is saved.")
        case .unavailable(let reason):
            throw TranscriptionError.unavailable(reason)
        }
        return try await engine.transcribe(TranscriptionInput(files: files, locale: locale)) { value in
            Task { @MainActor [weak self] in
                guard let self, let r = self.fetch(recordingID), r.transcriptionStatus == .running else { return }
                r.transcriptionProgress = value
            }
        }
    }

    private func runNotes(_ job: ProcessingJob) async {
        guard let recording = fetch(job.recordingID) else { return }
        guard settings.aiProcessingEnabled else {
            recording.notesStatus = .failed
            recording.notesError = "AI processing is turned off in Settings."
            save()
            return
        }
        guard var profile = settings.profile(id: job.profileID) else {
            recording.notesStatus = .failed
            recording.notesError = "Add an AI provider in Settings first."
            save()
            return
        }
        if let model = job.model, !model.isEmpty { profile.model = model }
        let segments = recording.effectiveTranscript
        guard !segments.isEmpty else {
            recording.notesStatus = .failed
            recording.notesError = "Transcribe the recording before generating notes."
            save()
            return
        }
        recording.notesStatus = .running
        save()
        let template = settings.template(id: job.templateID)
        do {
            let client = try clientProvider(profile)
            let generator = NoteGenerator(budgetChars: profile.contextBudgetChars) { messages in
                try await client.complete(model: profile.model, messages: messages, temperature: profile.temperature,
                                          jsonMode: profile.requestJSONMode)
            }
            let result = try await generator.generate(segments: segments, template: template)
            guard let recording = fetch(job.recordingID) else { return }
            var versions = recording.noteVersions
            versions.append(NoteVersion(isManualEdit: false, profileName: profile.name, model: profile.model,
                                        templateID: template.id, notes: result.notes, fallbackText: result.fallbackText,
                                        coverage: result.coverage))
            recording.noteVersions = versions
            if let title = result.notes?.title, !title.isEmpty, recording.title.hasPrefix("Recording – ") {
                recording.title = title
            }
            recording.notesStatus = .completed
            recording.notesError = result.failure.map { "Partial notes: \($0)" }
            recording.touch()
            save()
        } catch {
            guard let recording = fetch(job.recordingID) else { return }
            if Task.isCancelled || (error as? AIClientError) == .cancelled {
                if isPaused { return }
                recording.notesStatus = recording.noteVersions.isEmpty ? .notStarted : .completed
                recording.notesError = "Cancelled."
            } else {
                recording.notesStatus = .failed
                recording.notesError = error.localizedDescription
            }
            save()
        }
    }

    private func runSpeakers(_ job: ProcessingJob) async {
        guard let recording = fetch(job.recordingID) else { return }
        guard settings.aiProcessingEnabled, let profile = settings.profile(id: job.profileID) else {
            speakerErrors[job.recordingID] = "Connect your AI assistant in Settings to identify speakers."
            return
        }
        let segments = recording.effectiveTranscript
        guard !segments.isEmpty else { return }
        do {
            let client = try clientProvider(profile)
            let detector = SpeakerDetector(budgetChars: profile.contextBudgetChars) { messages in
                try await client.complete(model: profile.model, messages: messages, temperature: profile.temperature,
                                          jsonMode: profile.requestJSONMode)
            }
            let labels = try await detector.detect(segments: segments)
            guard let recording = fetch(job.recordingID) else { return }
            recording.updateSpeakers { labels[$0.id] ?? $0.speaker }
            speakerErrors[job.recordingID] = nil
            save()
        } catch {
            if Task.isCancelled || (error as? AIClientError) == .cancelled { return }
            speakerErrors[job.recordingID] = error.localizedDescription
        }
    }

    private func fail(_ recording: Recording, _ message: String) {
        recording.transcriptionStatus = .failed
        recording.transcriptionError = message
        save()
    }

    // MARK: Persistence

    private func append(_ job: ProcessingJob, start: Bool = true) {
        jobs.append(job)
        persist()
        if start { startIfNeeded() }
    }

    private func fetch(_ id: UUID) -> Recording? {
        var descriptor = FetchDescriptor<Recording>(predicate: #Predicate { $0.id == id })
        descriptor.fetchLimit = 1
        return try? context.fetch(descriptor).first
    }

    private func save() {
        try? context.save()
    }

    private func load() {
        guard let storeURL, let data = try? Data(contentsOf: storeURL) else { return }
        jobs = (try? JSONDecoder().decode([ProcessingJob].self, from: data)) ?? []
    }

    private func persist() {
        guard let storeURL, let data = try? JSONEncoder().encode(jobs) else { return }
        try? FileStore.writeAtomically(data, to: storeURL)
    }
}
