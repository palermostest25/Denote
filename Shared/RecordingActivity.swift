import ActivityKit
import AppIntents
import Foundation

/// Live Activity (Lock Screen + Dynamic Island) for an in-progress recording.
/// Compiled into both the app and the widget extension.
struct RecordingActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable {
            case recording, paused, interrupted, saving, saved
        }

        var phase: Phase
        var title: String
        /// While recording, `now - elapsed`, so the widget can render a live timer without updates.
        var timerStart: Date
        /// Recorded seconds at the time of the last update (shown while not recording).
        var elapsed: Double
        var bookmarks: Int
    }

    var recordingID: String
    var startedAt: Date
}

enum DenoteLinks {
    static let scheme = "denote"
    static let record = URL(string: "denote://record")!
    static let recorder = URL(string: "denote://recorder")!

    static func recording(_ id: String) -> URL {
        URL(string: "denote://open?id=\(id)") ?? recorder
    }
}

enum ClockFormat {
    static func string(_ seconds: Double) -> String {
        let total = max(0, Int(seconds.isFinite ? seconds : 0))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}

// MARK: - Intents used by the Live Activity, Control Center and Shortcuts.
// The system runs LiveActivityIntents in the app's process, so the recorder is reachable without
// bringing Denote to the foreground. In the widget extension `perform` is never used.

struct ToggleRecordingPauseIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Pause or Resume Recording"
    static var description = IntentDescription("Pauses the current Denote recording, or resumes it if paused.")

    init() {}

    func perform() async throws -> some IntentResult {
        #if DENOTE_APP
        await RecordingIntentBridge.togglePause()
        #endif
        return .result()
    }
}

struct StopRecordingIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Stop Recording"
    static var description = IntentDescription("Stops and saves the current Denote recording.")

    init() {}

    func perform() async throws -> some IntentResult {
        #if DENOTE_APP
        await RecordingIntentBridge.stop()
        #endif
        return .result()
    }
}

struct AddBookmarkIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Add Bookmark"
    static var description = IntentDescription("Marks the current moment in the Denote recording.")

    init() {}

    func perform() async throws -> some IntentResult {
        #if DENOTE_APP
        await RecordingIntentBridge.bookmark()
        #endif
        return .result()
    }
}

/// Opens Denote with the recorder visible and starts recording. Assign it to the Action button,
/// Control Center or a Lock Screen control.
struct StartRecordingIntent: AppIntent {
    static var title: LocalizedStringResource = "Start Recording"
    static var description = IntentDescription("Opens Denote and starts a new recording.")
    static var openAppWhenRun: Bool = true

    init() {}

    func perform() async throws -> some IntentResult {
        #if DENOTE_APP
        await RecordingIntentBridge.start()
        #endif
        return .result()
    }
}
