import ActivityKit
import Combine
import Foundation

/// Mirrors the recorder into a Live Activity (Lock Screen + Dynamic Island). Updates only on state
/// changes; the widget renders the running timer itself from `timerStart`.
@MainActor
final class LiveActivityController {
    private var activity: Activity<RecordingActivityAttributes>?
    private var cancellables = Set<AnyCancellable>()
    private weak var recorder: RecorderController?
    private let isEnabled: () -> Bool
    private var lastState: RecordingActivityAttributes.ContentState?

    init(isEnabled: @escaping () -> Bool) {
        self.isEnabled = isEnabled
    }

    func bind(to recorder: RecorderController) {
        self.recorder = recorder
        recorder.$state
            .removeDuplicates()
            .sink { [weak self] state in
                // @Published emits before the property changes; read the rest on the next run loop turn.
                DispatchQueue.main.async { self?.sync(state: state) }
            }
            .store(in: &cancellables)
        recorder.$bookmarks
            .map(\.count)
            .removeDuplicates()
            .dropFirst()
            .sink { [weak self] _ in DispatchQueue.main.async { self?.sync(state: nil) } }
            .store(in: &cancellables)
        recorder.$title
            .removeDuplicates()
            .debounce(for: .seconds(1), scheduler: RunLoop.main)
            .sink { [weak self] _ in self?.sync(state: nil) }
            .store(in: &cancellables)
    }

    /// Ends activities left over from a previous run (e.g. after a crash) when nothing is recording.
    func endStaleActivities() {
        guard recorder?.state.isActive != true else { return }
        for activity in Activity<RecordingActivityAttributes>.activities {
            Task { await activity.end(nil, dismissalPolicy: .immediate) }
        }
        activity = nil
    }

    private func sync(state explicit: RecorderController.State?) {
        guard let recorder else { return }
        let state = explicit ?? recorder.state
        let phase: RecordingActivityAttributes.ContentState.Phase
        switch state {
        case .idle:
            finish()
            return
        case .recording: phase = .recording
        case .paused: phase = .paused
        case .interrupted: phase = .interrupted
        case .finishing: phase = .saving
        }
        let elapsed = recorder.elapsed
        let content = RecordingActivityAttributes.ContentState(
            phase: phase, title: recorder.title, timerStart: Date().addingTimeInterval(-elapsed),
            elapsed: elapsed, bookmarks: recorder.bookmarks.count)
        if let activity {
            guard content.phase != lastState?.phase || content.title != lastState?.title || content.bookmarks != lastState?.bookmarks else { return }
            lastState = content
            Task { await activity.update(ActivityContent(state: content, staleDate: nil)) }
        } else if phase == .recording || phase == .paused || phase == .interrupted {
            start(content: content, recordingID: recorder.recordingID)
        }
    }

    private func start(content: RecordingActivityAttributes.ContentState, recordingID: UUID?) {
        guard isEnabled(), ActivityAuthorizationInfo().areActivitiesEnabled, let recordingID else { return }
        let attributes = RecordingActivityAttributes(recordingID: recordingID.uuidString, startedAt: Date())
        do {
            activity = try Activity.request(attributes: attributes, content: ActivityContent(state: content, staleDate: nil), pushType: nil)
            lastState = content
        } catch {
            activity = nil
        }
    }

    private func finish() {
        guard let activity else { return }
        self.activity = nil
        var final = lastState ?? RecordingActivityAttributes.ContentState(phase: .saved, title: "", timerStart: Date(), elapsed: 0, bookmarks: 0)
        final.phase = .saved
        if let duration = recorder?.lastFinishedDuration { final.elapsed = duration }
        lastState = nil
        Task {
            await activity.end(ActivityContent(state: final, staleDate: nil), dismissalPolicy: .after(Date().addingTimeInterval(8)))
        }
    }
}
