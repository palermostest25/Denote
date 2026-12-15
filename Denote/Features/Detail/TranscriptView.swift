import SwiftData
import SwiftUI

struct TranscriptView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var queue: ProcessingQueue
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.modelContext) private var context
    @Bindable var recording: Recording
    @ObservedObject var player: PlaybackController
    @State private var search = ""
    @State private var editing: TranscriptSegment?
    @State private var showPaste = false
    @State private var confirmRevert = false
    @State private var showSetup = false
    @State private var showRenameSpeakers = false
    @State private var showAISetup = false
    @State private var confirmClearSpeakers = false

    var body: some View {
        Group {
            switch recording.transcriptionStatus {
            case .completed where !recording.effectiveTranscript.isEmpty:
                transcriptList
            case .queued, .running:
                progressState
            case .failed, .unavailable:
                failureState
            default:
                emptyState
            }
        }
        .sheet(item: $editing) { segment in
            SegmentEditor(segment: segment) { updated in save(updated) }
        }
        .sheet(isPresented: $showPaste) {
            PasteTranscriptView { text in
                recording.originalTranscript = [TranscriptSegment(id: 1, start: 0, end: recording.duration, text: text)]
                recording.editedTranscript = nil
                recording.transcriptionStatus = .completed
                recording.transcriptionEngine = "Manual entry (no timestamps)"
                recording.touch()
                try? context.save()
            }
        }
        .sheet(isPresented: $showSetup) { SetupAssistantView(isOnboarding: false, start: .speech) }
        .sheet(isPresented: $showAISetup) { SetupAssistantView(isOnboarding: false, start: .assistant) }
        .sheet(isPresented: $showRenameSpeakers) {
            SpeakerRenameSheet(recording: recording)
        }
        .confirmationDialog("Remove all speaker labels?", isPresented: $confirmClearSpeakers, titleVisibility: .visible) {
            Button("Remove Speaker Labels", role: .destructive) {
                recording.updateSpeakers { _ in nil }
                try? context.save()
            }
        }
        .confirmationDialog("Revert to the original transcript?", isPresented: $confirmRevert, titleVisibility: .visible) {
            Button("Revert", role: .destructive) {
                recording.editedTranscript = nil
                recording.touch()
                try? context.save()
            }
        } message: {
            Text("Your edits will be discarded. The original transcript is kept unchanged.")
        }
    }

    private var segments: [TranscriptSegment] {
        let all = recording.effectiveTranscript
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return all }
        return all.filter { $0.text.lowercased().contains(q) || ($0.speaker?.lowercased().contains(q) ?? false) }
    }

    private var activeSegmentID: Int? {
        let t = player.currentTime
        return recording.effectiveTranscript.last { $0.start <= t + 0.05 }?.id
    }

    private var transcriptList: some View {
        ScrollViewReader { proxy in
            List {
                Section {
                    HStack {
                        Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                        TextField("Search transcript", text: $search)
                            .textInputAutocapitalization(.never)
                    }
                } footer: {
                    HStack {
                        Text(sourceDescription)
                        if recording.hasTranscriptEdits {
                            Button("Revert edits") { confirmRevert = true }.font(.footnote)
                        }
                    }
                }
                speakerSection
                Section {
                    let shown = segments
                    let names = recording.speakerNames
                    ForEach(Array(shown.enumerated()), id: \.element.id) { index, segment in
                        SegmentRow(segment: segment, isActive: segment.id == activeSegmentID && player.isPlaying, query: search,
                                   showSpeaker: index == 0 || shown[index - 1].speaker != segment.speaker || !search.isEmpty,
                                   speakerColor: SpeakerPalette.color(for: segment.speaker, in: names))
                            .id(segment.id)
                            .contentShape(Rectangle())
                            .onTapGesture { player.seek(to: segment.start); if !player.isPlaying { player.play() } }
                            .swipeActions {
                                Button("Edit", systemImage: "pencil") { editing = segment }.tint(.accentColor)
                            }
                            .contextMenu {
                                Button("Play from Here", systemImage: "play") { player.seek(to: segment.start); player.play() }
                                Button("Edit Text or Speaker", systemImage: "pencil") { editing = segment }
                                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = segment.text }
                            }
                    }
                }
            }
            .listStyle(.plain)
            .onChange(of: activeSegmentID) { _, id in
                guard player.isPlaying, search.isEmpty, let id else { return }
                withAnimation { proxy.scrollTo(id, anchor: .center) }
            }
        }
    }

    private var isDetectingSpeakers: Bool {
        queue.isQueued(recording.id, kind: .speakers)
    }

    @ViewBuilder
    private var speakerSection: some View {
        let names = recording.speakerNames
        Section {
            if isDetectingSpeakers {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(queue.activeJob?.kind == .speakers && queue.activeJob?.recordingID == recording.id
                         ? "Identifying speakers…" : "Waiting to identify speakers…")
                        .font(.subheadline)
                    Spacer()
                    Button("Cancel") { queue.cancel(recordingID: recording.id, kind: .speakers) }.font(.footnote)
                }
            } else if names.isEmpty {
                Button {
                    if settings.isAIReady { queue.enqueueSpeakers(for: recording) } else { showAISetup = true }
                } label: {
                    Label(settings.isAIReady ? "Identify Speakers" : "Identify Speakers (connect AI assistant)", systemImage: "person.2.wave.2")
                }
                .accessibilityIdentifier("identifySpeakersButton")
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(names, id: \.self) { name in
                            Button {
                                showRenameSpeakers = true
                            } label: {
                                HStack(spacing: 6) {
                                    Circle().fill(SpeakerPalette.color(for: name, in: names) ?? .secondary).frame(width: 8, height: 8)
                                    Text(name).font(.subheadline.weight(.medium))
                                    Text("\(recording.effectiveTranscript.filter { $0.speaker == name }.count)")
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(Color(.secondarySystemBackground), in: Capsule())
                            }
                            .buttonStyle(.plain)
                        }
                        Menu {
                            Button("Rename Speakers…", systemImage: "pencil") { showRenameSpeakers = true }
                            Button("Identify Again", systemImage: "arrow.clockwise") { queue.enqueueSpeakers(for: recording) }
                                .disabled(!settings.isAIReady)
                            Button("Remove Speaker Labels", systemImage: "person.crop.circle.badge.xmark", role: .destructive) {
                                confirmClearSpeakers = true
                            }
                        } label: {
                            Image(systemName: "ellipsis.circle").font(.title3)
                        }
                        .accessibilityLabel("Speaker options")
                    }
                    .padding(.vertical, 2)
                }
            }
            if let error = queue.speakerErrors[recording.id], !isDetectingSpeakers {
                Label(error, systemImage: "exclamationmark.triangle").font(.footnote).foregroundStyle(.orange)
            }
        } footer: {
            if !names.isEmpty {
                Text("Estimated by your AI assistant from the wording. Tap a name to rename; long-press a line to fix its speaker.")
            } else if !isDetectingSpeakers {
                Text("Your AI assistant reads the transcript and labels who said what. Only text is sent.")
            }
        }
    }

    private var sourceDescription: String {
        var parts: [String] = []
        if let engine = recording.transcriptionEngine { parts.append(engine) }
        if let lang = recording.languageCode { parts.append(Locale.current.localizedString(forIdentifier: lang) ?? lang) }
        if recording.hasTranscriptEdits { parts.append("edited") }
        return parts.joined(separator: " · ")
    }

    private var progressState: some View {
        VStack(spacing: 16) {
            if let download = queue.downloadProgress, queue.activeJob?.recordingID == recording.id {
                ProgressView(value: download) { Text("Downloading speech model…") }
            } else if recording.transcriptionStatus == .running {
                ProgressView(value: recording.transcriptionProgress) {
                    Text("Transcribing with \(activeEngineName)… \(Int(recording.transcriptionProgress * 100))%")
                }
            } else {
                ProgressView { Text("Waiting to transcribe") }
            }
            Text("You can leave this screen. Progress is saved and resumes if Denote is closed.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Cancel", role: .cancel) { queue.cancel(recordingID: recording.id, kind: .transcribe) }
                .buttonStyle(.bordered)
        }
        .padding(32)
        .frame(maxHeight: .infinity)
    }

    private var failureState: some View {
        ContentUnavailableView {
            Label(recording.transcriptionStatus == .unavailable ? "Transcription Unavailable" : "Transcription Failed",
                  systemImage: "exclamationmark.triangle")
        } description: {
            Text(recording.transcriptionError ?? "Something went wrong. Your audio is safe.")
        } actions: {
            if !AppModel.hasGroqKey(model.secrets) {
                Button("Set Up Groq (Free, Recommended)") { showSetup = true }
                    .buttonStyle(.borderedProminent)
                Button("Try Again") { queue.enqueueTranscription(for: recording) }
            } else {
                Button("Try Again") { queue.enqueueTranscription(for: recording) }
                    .buttonStyle(.borderedProminent)
            }
            engineMenu(title: "Try Another Engine")
            Button("Enter Transcript Manually") { showPaste = true }
        }
    }

    private var activeEngineName: String {
        let kind = queue.activeJob?.engine.flatMap(TranscriptionEngineKind.init(rawValue:)) ?? settings.transcriptionEngine
        return kind == .appleOnDevice ? "on-device speech" : kind.displayName
    }

    /// Lets the user pick an engine for just this recording (e.g. Groq when on-device fails).
    private func engineMenu(title: String) -> some View {
        Menu(title) {
            ForEach(TranscriptionEngineKind.allCases) { kind in
                Button {
                    queue.enqueueTranscription(for: recording, engine: kind)
                } label: {
                    Label(kind.displayName + (kind == settings.transcriptionEngine ? " (default)" : ""), systemImage: kind.symbol)
                }
                .disabled(!isConfigured(kind))
            }
        }
    }

    private func isConfigured(_ kind: TranscriptionEngineKind) -> Bool {
        switch kind {
        case .appleOnDevice: return true
        case .groq: return AppModel.hasGroqKey(model.secrets)
        case .remote: return settings.remoteTranscription.enabled && !settings.remoteTranscription.baseURL.isEmpty
        }
    }

    private var emptyState: some View {
        ContentUnavailableView {
            Label("Not Transcribed", systemImage: "text.alignleft")
        } description: {
            Text(recording.transcriptionError ?? "Transcribe this recording to search it, jump to moments and generate notes.")
        } actions: {
            Button("Transcribe") { queue.enqueueTranscription(for: recording) }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("transcribeButton")
            engineMenu(title: "Transcribe With…")
            Button("Enter Transcript Manually") { showPaste = true }
        }
    }

    private func save(_ updated: TranscriptSegment) {
        var segments = recording.effectiveTranscript
        guard let index = segments.firstIndex(where: { $0.id == updated.id }) else { return }
        segments[index] = updated
        recording.editedTranscript = segments
        recording.touch()
        try? context.save()
    }
}

struct SegmentRow: View {
    let segment: TranscriptSegment
    let isActive: Bool
    let query: String
    var showSpeaker: Bool = true
    var speakerColor: Color? = nil

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Text(segment.start.clockString)
                .font(.caption.monospacedDigit())
                .foregroundStyle(Color.accentColor)
                .frame(minWidth: 44, alignment: .leading)
            VStack(alignment: .leading, spacing: 2) {
                if let speaker = segment.speaker, showSpeaker {
                    Text(speaker).font(.caption.weight(.semibold)).foregroundStyle(speakerColor ?? .secondary)
                        .padding(.top, 4)
                }
                Text(highlighted)
                    .font(.body)
            }
        }
        .padding(.vertical, 4)
        .listRowBackground(isActive ? Color.accentColor.opacity(0.12) : Color.clear)
        .accessibilityElement(children: .combine)
        .accessibilityHint("Plays from \(segment.start.clockString)")
    }

    private var highlighted: AttributedString {
        var attributed = AttributedString(segment.text)
        let q = query.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return attributed }
        var searchStart = attributed.startIndex
        while let range = attributed[searchStart...].range(of: q, options: .caseInsensitive) {
            let highlight: Color = Color.yellow.opacity(0.4)
            attributed[range].backgroundColor = highlight
            searchStart = range.upperBound
        }
        return attributed
    }
}

struct SegmentEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var segment: TranscriptSegment
    let onSave: (TranscriptSegment) -> Void
    @State private var speaker = ""

    init(segment: TranscriptSegment, onSave: @escaping (TranscriptSegment) -> Void) {
        _segment = State(initialValue: segment)
        _speaker = State(initialValue: segment.speaker ?? "")
        self.onSave = onSave
    }

    var body: some View {
        NavigationStack {
            Form {
                Section("Speaker (optional)") {
                    TextField("e.g. Alex", text: $speaker)
                }
                Section("Text at \(segment.start.clockString)") {
                    TextEditor(text: $segment.text)
                        .frame(minHeight: 160)
                }
            }
            .navigationTitle("Edit Segment")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let trimmed = speaker.trimmingCharacters(in: .whitespaces)
                        segment.speaker = trimmed.isEmpty ? nil : trimmed
                        onSave(segment)
                        dismiss()
                    }
                }
            }
        }
    }
}

struct PasteTranscriptView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    let onSave: (String) -> Void

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextEditor(text: $text).frame(minHeight: 240)
                } footer: {
                    Text("Paste or type a transcript. It won't have timestamps.")
                }
            }
            .navigationTitle("Enter Transcript")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !trimmed.isEmpty { onSave(trimmed) }
                        dismiss()
                    }
                }
            }
        }
    }
}

/// Stable colours for speaker labels, by order of first appearance.
enum SpeakerPalette {
    static let colors: [Color] = [.blue, .orange, .green, .purple, .pink, .teal, .brown, .indigo]

    static func color(for speaker: String?, in names: [String]) -> Color? {
        guard let speaker, let index = names.firstIndex(of: speaker) else { return nil }
        return colors[index % colors.count]
    }
}

/// Renames (or merges, by giving two speakers the same name) the speakers in a recording.
struct SpeakerRenameSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    @Bindable var recording: Recording
    @State private var names: [String: String] = [:]
    @State private var original: [String] = []

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(original, id: \.self) { name in
                        HStack(spacing: 12) {
                            Circle().fill(SpeakerPalette.color(for: name, in: original) ?? .secondary).frame(width: 10, height: 10)
                            TextField(name, text: Binding(get: { names[name] ?? name }, set: { names[name] = $0 }))
                                .textInputAutocapitalization(.words)
                            Spacer()
                            Text(sample(for: name)).font(.caption).foregroundStyle(.secondary).lineLimit(1).frame(maxWidth: 140, alignment: .trailing)
                        }
                    }
                } footer: {
                    Text("Give two speakers the same name to merge them. Clear a name to remove that label.")
                }
            }
            .navigationTitle("Speakers")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.fontWeight(.semibold)
                }
            }
            .onAppear {
                original = recording.speakerNames
            }
        }
    }

    private func sample(for name: String) -> String {
        recording.effectiveTranscript.first { $0.speaker == name }.map { "“\($0.text)”" } ?? ""
    }

    private func save() {
        let mapping = names.mapValues { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        recording.updateSpeakers { segment in
            guard let speaker = segment.speaker, let renamed = mapping[speaker] else { return segment.speaker }
            return renamed.isEmpty ? nil : String(renamed.prefix(40))
        }
        try? context.save()
        dismiss()
    }
}
