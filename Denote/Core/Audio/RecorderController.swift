import AVFoundation
import Foundation
import SwiftUI

struct FinishedRecording: Equatable, Sendable {
    var id: UUID
    var title: String
    var startedAt: Date
    var segments: [String]
    var bookmarks: [Bookmark]
    var duration: Double
}

/// The recording state machine. UI state lives on the main actor; audio I/O happens in the backend.
@MainActor
final class RecorderController: ObservableObject {
    enum State: Equatable {
        case idle
        case recording
        case paused
        case interrupted(String)
        case finishing

        var isActive: Bool {
            switch self {
            case .idle: return false
            default: return true
            }
        }
    }

    @Published private(set) var state: State = .idle
    @Published private(set) var elapsed: Double = 0
    @Published private(set) var levels: [Float] = Array(repeating: 0, count: RecorderController.levelHistory)
    @Published private(set) var bookmarks: [Bookmark] = []
    @Published private(set) var routeName: String = ""
    @Published private(set) var storageWarning: String?
    @Published private(set) var recordingID: UUID?
    @Published var title: String = ""
    @Published var errorMessage: String?
    /// Duration of the most recently stopped recording (for the Live Activity's final state).
    private(set) var lastFinishedDuration: Double?

    static let levelHistory = 64

    var onStart: ((UUID, String, Date) -> Void)?
    var onFinish: ((FinishedRecording) async -> Void)?

    private let backendFactory: () -> RecordingBackend
    private let session: AudioSessionControlling
    private let fileStore: FileStore
    private let notificationCenter: NotificationCenter
    private var backend: RecordingBackend?
    private var startedAt = Date()
    private var userPaused = false
    private var timer: Timer?
    private var observers: [NSObjectProtocol] = []
    private var lastSegments: [String] = []

    init(backendFactory: @escaping () -> RecordingBackend,
         session: AudioSessionControlling,
         fileStore: FileStore,
         notificationCenter: NotificationCenter = .default) {
        self.backendFactory = backendFactory
        self.session = session
        self.fileStore = fileStore
        self.notificationCenter = notificationCenter
        observeSession()
    }

    // MARK: - Commands

    /// Starts a new recording. Returns false (with `errorMessage` set) if recording cannot begin.
    @discardableResult
    func start() async -> Bool {
        guard state == .idle else { return false }
        errorMessage = nil
        switch session.microphonePermission {
        case .denied:
            errorMessage = "Microphone access is turned off. Enable it for Denote in Settings › Privacy & Security › Microphone."
            return false
        case .undetermined:
            let granted = await session.requestMicrophonePermission()
            guard granted else {
                errorMessage = "Denote needs microphone access to record."
                return false
            }
        case .granted:
            break
        }
        do {
            try fileStore.checkCanRecord()
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
        storageWarning = fileStore.isStorageLow ? "Storage is low. Long recordings may stop early." : nil

        let id = UUID()
        let now = Date()
        let defaultTitle = title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? RecorderController.defaultTitle(for: now) : title
        do {
            try session.activateForRecording()
            let dir = try fileStore.createDirectory(for: id)
            let backend = backendFactory()
            backend.onSegmentsChanged = { [weak self] names in
                Task { @MainActor in self?.segmentsChanged(names) }
            }
            try backend.start(directory: dir)
            self.backend = backend
        } catch {
            session.deactivate()
            try? fileStore.deleteRecording(id: id)
            errorMessage = "Could not start recording: \(error.localizedDescription)"
            return false
        }
        recordingID = id
        startedAt = now
        title = defaultTitle
        bookmarks = []
        elapsed = 0
        lastSegments = []
        userPaused = false
        routeName = session.currentInputName
        state = .recording
        writeJournal()
        startTimer()
        onStart?(id, defaultTitle, now)
        return true
    }

    func pause() {
        guard state == .recording, let backend else { return }
        backend.pause()
        elapsed = backend.recordedDuration
        userPaused = true
        state = .paused
        writeJournal()
    }

    func resume() {
        guard let backend else { return }
        switch state {
        case .paused, .interrupted:
            do {
                try session.activateForRecording()
                try backend.resume()
                userPaused = false
                state = .recording
                errorMessage = nil
            } catch {
                errorMessage = "Could not resume: \(error.localizedDescription)"
            }
        default:
            break
        }
    }

    func addBookmark(label: String? = nil) {
        guard state.isActive, state != .finishing else { return }
        let time = backend?.recordedDuration ?? elapsed
        bookmarks.append(Bookmark(time: time, label: label ?? "Bookmark \(bookmarks.count + 1)"))
        writeJournal()
    }

    /// Stops and flushes audio, then hands the finished recording to `onFinish`.
    func stop() async {
        guard let backend, let id = recordingID else { return }
        switch state {
        case .recording, .paused, .interrupted: break
        default: return
        }
        state = .finishing
        stopTimer()
        backend.stop()
        session.deactivate()
        let finished = FinishedRecording(id: id, title: title, startedAt: startedAt,
                                         segments: backend.segmentNames, bookmarks: bookmarks,
                                         duration: backend.recordedDuration)
        lastSegments = finished.segments
        lastFinishedDuration = finished.duration
        writeJournal()
        self.backend = nil
        await onFinish?(finished)
        reset()
    }

    private func reset() {
        state = .idle
        recordingID = nil
        elapsed = 0
        bookmarks = []
        title = ""
        levels = Array(repeating: 0, count: RecorderController.levelHistory)
        storageWarning = nil
    }

    // MARK: - Session events

    private func observeSession() {
        observers.append(notificationCenter.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] note in
            let info = note.userInfo ?? [:]
            Task { @MainActor in self?.handleInterruption(info) }
        })
        observers.append(notificationCenter.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleRouteChange() }
        })
        observers.append(notificationCenter.addObserver(forName: AVAudioSession.mediaServicesWereResetNotification, object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.handleMediaServicesReset() }
        })
    }

    func handleInterruption(_ info: [AnyHashable: Any]) {
        guard let raw = info[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: raw) else { return }
        switch type {
        case .began:
            guard state == .recording || state == .paused else { return }
            backend?.suspendForInterruption()
            state = .interrupted("Recording paused by another app or a call. Audio so far is saved.")
            writeJournal()
        case .ended:
            guard case .interrupted = state else { return }
            let optionsRaw = info[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let shouldResume = AVAudioSession.InterruptionOptions(rawValue: optionsRaw).contains(.shouldResume)
            // Only resume automatically if the user had not paused and the system says it's appropriate.
            if shouldResume && !userPaused {
                resume()
            }
        @unknown default:
            break
        }
    }

    func handleRouteChange() {
        guard state.isActive else { return }
        routeName = session.currentInputName
    }

    func handleMediaServicesReset() {
        guard state.isActive, state != .finishing else { return }
        backend?.rebuildAfterReset()
        state = .interrupted("Audio services restarted. Audio so far is saved; tap Resume to continue.")
        writeJournal()
    }

    // MARK: - Internals

    private func segmentsChanged(_ names: [String]) {
        lastSegments = names
        writeJournal()
    }

    private func writeJournal() {
        guard let id = recordingID else { return }
        let segments = backend?.segmentNames ?? lastSegments
        let journal = RecordingJournal(id: id, title: title, startedAt: startedAt,
                                       state: .recording,
                                       segments: segments, bookmarks: bookmarks, updatedAt: Date())
        try? journal.save(to: fileStore.journalURL(for: id))
    }

    private func startTimer() {
        stopTimer()
        let timer = Timer(timeInterval: 0.05, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.tick() }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func stopTimer() {
        timer?.invalidate()
        timer = nil
    }

    private var ticks = 0

    func tick() {
        guard let backend else { return }
        ticks += 1
        if ticks % 200 == 0 { checkStorage() } // every ~10 s
        elapsed = backend.recordedDuration
        let level: Float = state == .recording ? backend.currentLevel : 0
        var next = levels
        next.removeFirst()
        next.append(level)
        levels = next
    }

    /// Stops safely before the disk is full, keeping everything recorded so far.
    func checkStorage() {
        guard state == .recording || state == .paused, let available = fileStore.availableCapacity() else { return }
        if available < FileStore.minimumToRecord / 2 {
            Task {
                await stop()
                errorMessage = "Storage is almost full, so the recording was stopped and saved."
            }
        } else if available < FileStore.warningThreshold {
            storageWarning = "Storage is low (\(ByteCountFormatter.string(fromByteCount: available, countStyle: .file)) free)."
        }
    }

    static func defaultTitle(for date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "EEE d MMM, h:mm a"
        return "Recording – " + formatter.string(from: date)
    }
}
