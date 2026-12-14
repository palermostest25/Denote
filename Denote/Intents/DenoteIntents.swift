import AppIntents
import Foundation
import SwiftData

/// App-side handlers for intents shared with the widget extension (see Shared/RecordingActivity.swift).
@MainActor
enum RecordingIntentBridge {
    static func start() {
        let model = AppModel.shared
        if model.recorder.state.isActive {
            model.pendingOpenRecorder = true
        } else {
            model.pendingStartRecording = true
        }
    }

    static func togglePause() {
        let recorder = AppModel.shared.recorder
        switch recorder.state {
        case .recording: recorder.pause()
        case .paused, .interrupted: recorder.resume()
        default: break
        }
    }

    static func stop() async {
        let model = AppModel.shared
        guard model.recorder.state.isActive else { return }
        await model.recorder.stop()
        model.showRecorder = false
    }

    static func bookmark() {
        AppModel.shared.recorder.addBookmark()
    }
}

/// One intent for the Action button: starts a recording, or stops the current one.
struct ToggleRecordingIntent: AppIntent {
    static var title: LocalizedStringResource = "Start or Stop Recording"
    static var description = IntentDescription("Starts a new Denote recording, or stops and saves the current one. Ideal for the Action button.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        if AppModel.shared.recorder.state.isActive {
            await RecordingIntentBridge.stop()
        } else {
            RecordingIntentBridge.start()
        }
        return .result()
    }
}

struct OpenRecorderIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Recorder"
    static var description = IntentDescription("Opens Denote's recorder screen without starting a recording.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.pendingOpenRecorder = true
        return .result()
    }
}

struct OpenRecentRecordingIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Latest Recording"
    static var description = IntentDescription("Opens your most recent Denote recording.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        let model = AppModel.shared
        let all = (try? model.context.fetch(FetchDescriptor<Recording>(sortBy: [SortDescriptor(\Recording.createdAt, order: .reverse)]))) ?? []
        model.selectedRecordingID = all.first?.id
        return .result()
    }
}

struct DenoteShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: StartRecordingIntent(),
                    phrases: ["Start recording in \(.applicationName)", "New \(.applicationName) recording"],
                    shortTitle: "Start Recording", systemImageName: "record.circle")
        AppShortcut(intent: ToggleRecordingIntent(),
                    phrases: ["Toggle \(.applicationName) recording"],
                    shortTitle: "Start or Stop", systemImageName: "record.circle.fill")
        AppShortcut(intent: StopRecordingIntent(),
                    phrases: ["Stop recording in \(.applicationName)", "Stop \(.applicationName)"],
                    shortTitle: "Stop Recording", systemImageName: "stop.circle")
        AppShortcut(intent: AddBookmarkIntent(),
                    phrases: ["Bookmark this in \(.applicationName)", "Add a \(.applicationName) bookmark"],
                    shortTitle: "Add Bookmark", systemImageName: "bookmark")
        AppShortcut(intent: OpenRecentRecordingIntent(),
                    phrases: ["Open my latest \(.applicationName) recording"],
                    shortTitle: "Latest Recording", systemImageName: "waveform")
    }
}
