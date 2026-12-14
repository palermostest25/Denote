import AppIntents
import Foundation
import SwiftData

/// Opens Denote with the recorder visible and starts recording if the app is in the foreground and
/// microphone permission has already been granted. Assign a Shortcut using this to the Action Button.
struct StartRecordingIntent: AppIntent {
    static var title: LocalizedStringResource = "Start Recording"
    static var description = IntentDescription("Opens Denote and starts a new recording. Denote must be in the foreground to record.")
    static var openAppWhenRun: Bool = true

    @MainActor
    func perform() async throws -> some IntentResult {
        AppModel.shared.pendingStartRecording = true
        return .result()
    }
}

struct OpenRecorderIntent: AppIntent {
    static var title: LocalizedStringResource = "Open Recorder"
    static var description = IntentDescription("Opens Denote's recorder screen.")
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
        AppShortcut(intent: OpenRecorderIntent(),
                    phrases: ["Open the \(.applicationName) recorder"],
                    shortTitle: "Open Recorder", systemImageName: "mic")
        AppShortcut(intent: OpenRecentRecordingIntent(),
                    phrases: ["Open my latest \(.applicationName) recording"],
                    shortTitle: "Latest Recording", systemImageName: "waveform")
    }
}
