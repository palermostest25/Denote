import Foundation

/// A timed span of transcript text. `id` is stable within a recording's transcript and is
/// what AI notes and chat citations refer to.
struct TranscriptSegment: Codable, Hashable, Identifiable, Sendable {
    var id: Int
    var start: Double
    var end: Double
    var text: String
    /// Only set when an engine actually returned a speaker, or the user labelled it manually.
    var speaker: String?

    init(id: Int, start: Double, end: Double, text: String, speaker: String? = nil) {
        self.id = id
        self.start = start
        self.end = end
        self.text = text
        self.speaker = speaker
    }
}

struct Bookmark: Codable, Hashable, Identifiable, Sendable {
    var id: UUID = UUID()
    var time: Double
    var label: String
}

enum RecordingSource: String, Codable, Sendable {
    case microphone
    case imported
    case recovered
}

enum CaptureState: String, Codable, Sendable {
    /// Audio is still being written by the recorder.
    case recording
    /// The recorder finished normally.
    case complete
    /// The app ended while recording; audio was recovered from the journal.
    case recovered
}

enum TranscriptionStatus: String, Codable, Sendable {
    case notStarted
    case queued
    case running
    case completed
    case failed
    case unavailable
}

enum NotesStatus: String, Codable, Sendable {
    case notStarted
    case queued
    case running
    case completed
    case failed
}

struct ActionItem: Codable, Hashable, Sendable {
    var task: String
    var owner: String?
    var dueDate: String?
    var sourceSegmentIds: [Int]

    init(task: String, owner: String? = nil, dueDate: String? = nil, sourceSegmentIds: [Int] = []) {
        self.task = task
        self.owner = owner
        self.dueDate = dueDate
        self.sourceSegmentIds = sourceSegmentIds
    }

    enum CodingKeys: String, CodingKey { case task, owner, dueDate, sourceSegmentIds }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        task = try c.decode(String.self, forKey: .task)
        owner = try c.decodeIfPresent(String.self, forKey: .owner).flatMap { $0.isEmpty ? nil : $0 }
        dueDate = try c.decodeIfPresent(String.self, forKey: .dueDate).flatMap { $0.isEmpty ? nil : $0 }
        sourceSegmentIds = (try? c.decodeIfPresent([Int].self, forKey: .sourceSegmentIds)) ?? []
    }
}

/// Structured AI notes, matching the JSON schema in the prompts.
struct GeneratedNotes: Codable, Hashable, Sendable {
    var title: String
    var summary: String
    var keyPoints: [String]
    var decisions: [String]
    var actionItems: [ActionItem]
    var openQuestions: [String]

    init(title: String = "", summary: String = "", keyPoints: [String] = [], decisions: [String] = [],
         actionItems: [ActionItem] = [], openQuestions: [String] = []) {
        self.title = title
        self.summary = summary
        self.keyPoints = keyPoints
        self.decisions = decisions
        self.actionItems = actionItems
        self.openQuestions = openQuestions
    }

    enum CodingKeys: String, CodingKey { case title, summary, keyPoints, decisions, actionItems, openQuestions }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = (try? c.decodeIfPresent(String.self, forKey: .title)) ?? ""
        summary = (try? c.decodeIfPresent(String.self, forKey: .summary)) ?? ""
        keyPoints = (try? c.decodeIfPresent([String].self, forKey: .keyPoints)) ?? []
        decisions = (try? c.decodeIfPresent([String].self, forKey: .decisions)) ?? []
        actionItems = (try? c.decodeIfPresent([ActionItem].self, forKey: .actionItems)) ?? []
        openQuestions = (try? c.decodeIfPresent([String].self, forKey: .openQuestions)) ?? []
    }

    var isEmpty: Bool {
        title.isEmpty && summary.isEmpty && keyPoints.isEmpty && decisions.isEmpty && actionItems.isEmpty && openQuestions.isEmpty
    }
}

/// How much of the transcript an AI generation actually covered.
struct Coverage: Codable, Hashable, Sendable {
    var totalChunks: Int
    var completedChunks: Int
    var firstSegmentId: Int?
    var lastSegmentId: Int?

    var isComplete: Bool { totalChunks > 0 && completedChunks == totalChunks }
}

/// One generation (or manual edit) of notes. Regenerating appends a new version; nothing is overwritten.
struct NoteVersion: Codable, Hashable, Identifiable, Sendable {
    var id: UUID = UUID()
    var createdAt: Date = Date()
    var isManualEdit: Bool
    var profileName: String?
    var model: String?
    var templateID: String?
    var notes: GeneratedNotes?
    /// Used when the model did not return valid JSON; shown verbatim as text.
    var fallbackText: String?
    var coverage: Coverage?
}

enum ChatRole: String, Codable, Sendable {
    case user
    case assistant
}

struct ChatMessage: Codable, Hashable, Identifiable, Sendable {
    var id: UUID = UUID()
    var role: ChatRole
    var content: String
    var createdAt: Date = Date()
    /// Validated segment IDs cited by an assistant message.
    var citedSegmentIds: [Int] = []
    var model: String?
    var isError: Bool = false
}

extension TimeInterval {
    /// 1:05 or 1:02:05
    var clockString: String {
        guard isFinite, self >= 0 else { return "0:00" }
        let total = Int(self.rounded(.down))
        let h = total / 3600, m = (total % 3600) / 60, s = total % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, s) : String(format: "%d:%02d", m, s)
    }
}
