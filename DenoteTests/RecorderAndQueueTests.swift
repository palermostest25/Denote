import AVFoundation
import SwiftData
import XCTest
@testable import Denote

@MainActor
final class RecorderControllerTests: XCTestCase {
    var backend: MockRecordingBackend!
    var session: MockAudioSession!
    var store: FileStore!
    var center: NotificationCenter!
    var recorder: RecorderController!

    override func setUp() async throws {
        backend = MockRecordingBackend()
        session = MockAudioSession()
        store = FileStore(root: Fixtures.tempDirectory())
        center = NotificationCenter()
        let backend = self.backend!
        recorder = RecorderController(backendFactory: { backend }, session: session, fileStore: store, notificationCenter: center)
    }

    func testStartPauseResumeStopLifecycle() async throws {
        var started: UUID?
        var finished: FinishedRecording?
        recorder.onStart = { id, _, _ in started = id }
        recorder.onFinish = { finished = $0 }

        let ok = await recorder.start()
        XCTAssertTrue(ok)
        XCTAssertEqual(recorder.state, .recording)
        let id = try XCTUnwrap(started)
        XCTAssertEqual(session.activations, 1)
        // Journal is written immediately so a crash is recoverable.
        let journal = try RecordingJournal.load(from: store.journalURL(for: id))
        XCTAssertEqual(journal.state, .recording)

        recorder.pause()
        XCTAssertEqual(recorder.state, .paused)
        recorder.resume()
        XCTAssertEqual(recorder.state, .recording)

        backend.recordedDuration = 12.5
        recorder.addBookmark()
        XCTAssertEqual(recorder.bookmarks.first?.time, 12.5)

        await recorder.stop()
        XCTAssertEqual(recorder.state, .idle)
        XCTAssertEqual(backend.calls, ["start", "pause", "resume", "stop"])
        XCTAssertEqual(session.deactivations, 1)
        XCTAssertEqual(finished?.id, id)
        XCTAssertEqual(finished?.duration, 12.5)
        XCTAssertEqual(finished?.segments, ["segment-0001.m4a"])
        XCTAssertEqual(finished?.bookmarks.count, 1)
    }

    func testDeniedPermissionDoesNotRecord() async {
        session.microphonePermission = .denied
        let ok = await recorder.start()
        XCTAssertFalse(ok)
        XCTAssertEqual(recorder.state, .idle)
        XCTAssertNotNil(recorder.errorMessage)
        XCTAssertTrue(backend.calls.isEmpty, "no capture may begin without permission")
    }

    func testUndeterminedPermissionIsRequestedOnFirstRecord() async {
        session.microphonePermission = .undetermined
        session.grantOnRequest = false
        let ok = await recorder.start()
        XCTAssertFalse(ok)
        XCTAssertTrue(backend.calls.isEmpty)
    }

    func testBackendFailureCleansUp() async {
        backend.failStart = true
        let ok = await recorder.start()
        XCTAssertFalse(ok)
        XCTAssertEqual(recorder.state, .idle)
        XCTAssertEqual(session.deactivations, 1)
        XCTAssertTrue(store.recordingDirectoryIDs().isEmpty)
    }

    func testInterruptionResumesOnlyWhenAppropriate() async {
        await recorder.start()
        recorder.handleInterruption([AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        guard case .interrupted = recorder.state else { return XCTFail("expected interrupted") }
        XCTAssertTrue(backend.calls.contains("suspend"))

        // Ended without shouldResume: stay interrupted.
        recorder.handleInterruption([AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
                                     AVAudioSessionInterruptionOptionKey: UInt(0)])
        guard case .interrupted = recorder.state else { return XCTFail("should not auto-resume") }

        // Ended with shouldResume: resume.
        recorder.handleInterruption([AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
                                     AVAudioSessionInterruptionOptionKey: AVAudioSession.InterruptionOptions.shouldResume.rawValue])
        XCTAssertEqual(recorder.state, .recording)
    }

    func testUserPauseIsRespectedAfterInterruption() async {
        await recorder.start()
        recorder.pause()
        recorder.handleInterruption([AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        recorder.handleInterruption([AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.ended.rawValue,
                                     AVAudioSessionInterruptionOptionKey: AVAudioSession.InterruptionOptions.shouldResume.rawValue])
        guard case .interrupted = recorder.state else { return XCTFail("must not resume a recording the user paused") }
    }

    func testMediaServicesResetPreservesAndRequiresResume() async {
        await recorder.start()
        recorder.handleMediaServicesReset()
        XCTAssertTrue(backend.calls.contains("rebuild"))
        guard case .interrupted = recorder.state else { return XCTFail() }
        recorder.resume()
        XCTAssertEqual(recorder.state, .recording)
    }

    func testStopAfterInterruptionStillSaves() async {
        var finished: FinishedRecording?
        recorder.onFinish = { finished = $0 }
        await recorder.start()
        recorder.handleInterruption([AVAudioSessionInterruptionTypeKey: AVAudioSession.InterruptionType.began.rawValue])
        await recorder.stop()
        XCTAssertNotNil(finished)
        XCTAssertEqual(recorder.state, .idle)
    }

    func testCannotStartTwice() async {
        await recorder.start()
        let second = await recorder.start()
        XCTAssertFalse(second)
    }
}

@MainActor
final class ProcessingQueueTests: XCTestCase {
    var container: ModelContainer!
    var settings: SettingsStore!
    var store: FileStore!
    var engine: MockTranscriptionEngine!
    var jobsURL: URL!

    override func setUp() async throws {
        container = try ModelContainerFactory.make(inMemory: true)
        let suite = "denote-queue-\(UUID().uuidString)"
        settings = SettingsStore(defaults: UserDefaults(suiteName: suite)!)
        store = FileStore(root: Fixtures.tempDirectory())
        engine = MockTranscriptionEngine()
        jobsURL = Fixtures.tempDirectory().appendingPathComponent("jobs.json")
    }

    func makeQueue(client: OpenAICompatibleClient? = nil) -> ProcessingQueue {
        let engine = self.engine!
        let queue = ProcessingQueue(storeURL: jobsURL, context: container.mainContext, settings: settings, fileStore: store,
                               engineProvider: { _ in engine },
                               clientProvider: { _ in
                                   guard let client else { throw AIClientError.notConfigured("none") }
                                   return client
                               })
        queue.isAppActive = { true }
        return queue
    }

    func testBackgroundFailureStaysQueuedForNextLaunch() async throws {
        engine.failure = .failed("background refused")
        let r = try insertRecording()
        let queue = makeQueue()
        queue.isAppActive = { false }
        queue.enqueueTranscription(for: r)
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(r.transcriptionStatus, .queued)
        XCTAssertEqual(queue.jobs.count, 1, "job is kept to resume when the app is active again")
        engine.failure = nil
    }

    func insertRecording(withAudio: Bool = true) throws -> Recording {
        let r = Recording(title: "Recording – test", source: .imported, audioFiles: ["audio.m4a"], captureState: .complete)
        if withAudio {
            try store.createDirectory(for: r.id)
            try Data("fake".utf8).write(to: store.audioURL(for: r.id, relativePath: "audio.m4a"))
        }
        container.mainContext.insert(r)
        try container.mainContext.save()
        return r
    }

    func waitUntilIdle(_ queue: ProcessingQueue, timeout: TimeInterval = 5) async {
        let deadline = Date().addingTimeInterval(timeout)
        while (!queue.jobs.isEmpty || queue.activeJob != nil) && Date() < deadline {
            try? await Task.sleep(nanoseconds: 20_000_000)
        }
    }

    func testTranscriptionCompletesAndStoresSegments() async throws {
        let r = try insertRecording()
        let queue = makeQueue()
        queue.enqueueTranscription(for: r)
        await waitUntilIdle(queue)
        XCTAssertEqual(r.transcriptionStatus, .completed)
        XCTAssertEqual(r.originalTranscript?.count, 2)
        XCTAssertEqual(r.transcriptionEngine, "Mock")
        XCTAssertEqual(r.notesStatus, .notStarted, "auto-summary is off by default")
    }

    func testFailureIsRecordedAndRetryable() async throws {
        engine.failure = .failed("synthetic failure")
        let r = try insertRecording()
        let queue = makeQueue()
        queue.enqueueTranscription(for: r)
        await waitUntilIdle(queue)
        XCTAssertEqual(r.transcriptionStatus, .failed)
        XCTAssertTrue(r.transcriptionError?.contains("synthetic failure") ?? false)
        XCTAssertTrue(queue.jobs.isEmpty, "failed jobs must not loop forever")
    }

    func testFallbackEngineIsUsedWhenPrimaryFails() async throws {
        engine.failure = .failed("on-device refused")
        let r = try insertRecording()
        let queue = makeQueue()
        queue.fallbackEngineProvider = { MockTranscriptionEngine(name: "Groq (mock)") }
        queue.enqueueTranscription(for: r)
        await waitUntilIdle(queue)
        XCTAssertEqual(r.transcriptionStatus, .completed)
        XCTAssertEqual(r.transcriptionEngine, "Groq (mock)")
        XCTAssertNil(r.transcriptionError)
    }

    func testNoFallbackForExplicitEngineChoice() async throws {
        engine.failure = .failed("chosen engine failed")
        let r = try insertRecording()
        let queue = makeQueue()
        queue.fallbackEngineProvider = { MockTranscriptionEngine(name: "Fallback") }
        queue.enqueueTranscription(for: r, engine: .groq)
        await waitUntilIdle(queue)
        XCTAssertEqual(r.transcriptionStatus, .failed)
    }

    func testUnavailableEngineIsReportedAsUnavailable() async throws {
        engine.failure = .unavailable("Add your Groq API key.")
        let r = try insertRecording()
        let queue = makeQueue()
        queue.enqueueTranscription(for: r)
        await waitUntilIdle(queue)
        XCTAssertEqual(r.transcriptionStatus, .unavailable)
        XCTAssertEqual(r.transcriptionError, "Add your Groq API key.")
    }

    func testMissingAudioFailsClearly() async throws {
        let r = try insertRecording(withAudio: false)
        let queue = makeQueue()
        queue.enqueueTranscription(for: r)
        await waitUntilIdle(queue)
        XCTAssertEqual(r.transcriptionStatus, .failed)
    }

    func testJobsPersistAndResumeAfterRelaunch() async throws {
        let r = try insertRecording()
        let first = makeQueue()
        first.isPaused = true
        first.enqueueTranscription(for: r)
        XCTAssertEqual(first.jobs.count, 1)
        // Simulated relaunch: a new queue reads the persisted jobs.
        let second = makeQueue()
        XCTAssertEqual(second.jobs.count, 1)
        second.reconcile()
        await waitUntilIdle(second)
        XCTAssertEqual(r.transcriptionStatus, .completed)
    }

    func testReconcileRequeuesInterruptedTranscription() async throws {
        let r = try insertRecording()
        r.transcriptionStatus = .running
        try container.mainContext.save()
        let queue = makeQueue()
        queue.reconcile()
        await waitUntilIdle(queue)
        XCTAssertEqual(r.transcriptionStatus, .completed)
    }

    func testNotesRequireAIEnabled() async throws {
        let r = try insertRecording()
        r.originalTranscript = Fixtures.segments(3)
        r.transcriptionStatus = .completed
        settings.upsert(AIProfile(name: "P", preset: .custom, baseURL: "https://p.example/v1", model: "m"))
        let queue = makeQueue()
        queue.enqueueNotes(for: r, templateID: nil, profileID: nil)
        await waitUntilIdle(queue)
        XCTAssertEqual(r.notesStatus, .failed)
        XCTAssertTrue(r.noteVersions.isEmpty, "nothing may be sent while AI processing is off")
    }

    func testNotesGeneratedAndVersioned() async throws {
        MockURLProtocol.reset()
        MockURLProtocol.handler = { _ in
            .init(body: Fixtures.completion(#"{"title":"Sprint planning","summary":"We planned.","keyPoints":[],"decisions":[],"actionItems":[],"openQuestions":[]}"#))
        }
        let client = OpenAICompatibleClient(baseURL: URL(string: "https://p.example/v1")!, apiKey: nil, session: MockURLProtocol.session())
        let r = try insertRecording()
        r.originalTranscript = Fixtures.segments(3)
        r.transcriptionStatus = .completed
        settings.aiProcessingEnabled = true
        settings.upsert(AIProfile(name: "P", preset: .custom, baseURL: "https://p.example/v1", model: "m"))
        let queue = makeQueue(client: client)
        queue.enqueueNotes(for: r, templateID: "lecture", profileID: nil)
        await waitUntilIdle(queue)
        XCTAssertEqual(r.notesStatus, .completed)
        XCTAssertEqual(r.noteVersions.count, 1)
        XCTAssertEqual(r.latestNotes?.model, "m")
        XCTAssertEqual(r.latestNotes?.templateID, "lecture")
        XCTAssertEqual(r.title, "Sprint planning", "default titles are replaced by the AI title")

        queue.enqueueNotes(for: r, templateID: nil, profileID: nil)
        await waitUntilIdle(queue)
        XCTAssertEqual(r.noteVersions.count, 2, "regeneration appends a version")
        // Only transcript text was sent, no audio.
        let body = try XCTUnwrap(MockURLProtocol.recorded().first?.httpBody)
        XCTAssertLessThan(body.count, 50_000)
    }

    func testCancelRemovesQueuedJob() throws {
        let r = try insertRecording()
        let queue = makeQueue()
        queue.isPaused = true
        queue.enqueueTranscription(for: r)
        queue.cancel(recordingID: r.id)
        XCTAssertTrue(queue.jobs.isEmpty)
        XCTAssertEqual(r.transcriptionStatus, .notStarted)
    }
}

final class RemoteTranscriptionTests: XCTestCase {
    func testParsesVerboseJSONWithSpeakers() throws {
        let data = Fixtures.json(["text": "a b", "segments": [
            ["start": 0.0, "end": 1.5, "text": " Hello", "speaker": "SPEAKER_00"],
            ["start": 1.5, "end": 3, "text": " world"],
        ]])
        let parsed = try RemoteTranscriptionEngine.parse(data)
        XCTAssertTrue(parsed.timed)
        XCTAssertEqual(parsed.segments.count, 2)
        XCTAssertEqual(parsed.segments[0].speaker, "SPEAKER_00")
        XCTAssertNil(parsed.segments[1].speaker)
    }

    func testTextOnlyResponsesHaveNoInventedTimestamps() throws {
        let parsed = try RemoteTranscriptionEngine.parse(Fixtures.json(["text": "just text"]))
        XCTAssertFalse(parsed.timed)
        let plain = try RemoteTranscriptionEngine.parse(Data("plain body".utf8))
        XCTAssertFalse(plain.timed)
        XCTAssertEqual(plain.segments.first?.text, "plain body")
    }

    func testMultipartBodyContainsFieldsAndFile() {
        let body = RemoteTranscriptionEngine.multipartBody(boundary: "B", fields: [("model", "whisper-1")], fileField: "file",
                                                           filename: "chunk.m4a", mimeType: "audio/mp4", fileData: Data("AUDIO".utf8))
        let text = String(decoding: body, as: UTF8.self)
        XCTAssertTrue(text.contains("name=\"model\"\r\n\r\nwhisper-1"))
        XCTAssertTrue(text.contains("filename=\"chunk.m4a\""))
        XCTAssertTrue(text.contains("AUDIO"))
        XCTAssertTrue(text.hasSuffix("--B--\r\n"))
    }

    func testDisabledRemoteEngineIsUnavailable() async {
        let engine = RemoteTranscriptionEngine(profile: RemoteTranscriptionProfile(), apiKey: nil)
        let availability = await engine.availability(for: Locale(identifier: "en_AU"))
        guard case .unavailable = availability else { return XCTFail("remote must be opt-in") }
    }
}

final class AudioToolsTests: XCTestCase {
    /// Writes a synthetic sine-wave file (no real recordings), then checks duration, composition and split.
    func makeTone(seconds: Double, at url: URL) throws {
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
        let file = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: 16_000,
                                                               AVNumberOfChannelsKey: 1, AVLinearPCMBitDepthKey: 16,
                                                               AVLinearPCMIsFloatKey: false])
        let frames = AVAudioFrameCount(seconds * 16_000)
        let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames)!
        buffer.frameLength = frames
        for i in 0..<Int(frames) { buffer.floatChannelData![0][i] = 0.2 * sin(Float(i) * 0.05) }
        try file.write(from: buffer)
    }

    func testDurationSplitAndUnreadable() async throws {
        let dir = Fixtures.tempDirectory()
        let a = dir.appendingPathComponent("a.wav")
        let b = dir.appendingPathComponent("b.wav")
        try makeTone(seconds: 3, at: a)
        try makeTone(seconds: 2, at: b)
        let da = await AudioTools.duration(of: a)
        XCTAssertEqual(da ?? 0, 3, accuracy: 0.05)

        let corrupt = dir.appendingPathComponent("c.m4a")
        try Data("not audio".utf8).write(to: corrupt)
        let readable = await AudioTools.readableSegments([a, corrupt, b])
        XCTAssertEqual(readable.map(\.url), [a, b], "truncated/corrupt segments are skipped, not fatal")

        let composition = try await AudioTools.composition(of: [a, b])
        XCTAssertEqual(composition.duration.seconds, 5, accuracy: 0.05)
    }
}
