import SwiftData
import SwiftUI

struct NotesView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var queue: ProcessingQueue
    @Environment(\.modelContext) private var context
    @Bindable var recording: Recording
    @ObservedObject var player: PlaybackController
    @State private var versionIndex: Int?
    @State private var showGenerate = false
    @State private var showSetup = false
    @State private var showExport = false
    @State private var editingVersion: NoteVersion?

    var body: some View {
        Group {
            if recording.notesStatus == .running || recording.notesStatus == .queued {
                VStack(spacing: 16) {
                    ProgressView { Text(recording.notesStatus == .running ? "Generating notes…" : "Waiting…") }
                    Text("Only transcript text is sent, to \(settings.defaultProfile?.name ?? "your AI provider").")
                        .font(.footnote).foregroundStyle(.secondary)
                    Button("Cancel", role: .cancel) { queue.cancel(recordingID: recording.id, kind: .notes) }
                        .buttonStyle(.bordered)
                }
                .padding(32)
                .frame(maxHeight: .infinity)
            } else if let version = selectedVersion {
                notesContent(version)
            } else {
                emptyState
            }
        }
        .sheet(isPresented: $showGenerate) {
            GenerateNotesSheet(recording: recording)
        }
        .sheet(isPresented: $showExport) { ExportSheet(recording: recording) }
        .sheet(item: $editingVersion) { version in
            NotesEditor(version: version) { edited in
                var versions = recording.noteVersions
                versions.append(edited)
                recording.noteVersions = versions
                recording.touch()
                try? context.save()
                versionIndex = nil
            }
        }
    }

    private var selectedVersion: NoteVersion? {
        let versions = recording.noteVersions
        guard !versions.isEmpty else { return nil }
        if let versionIndex, versions.indices.contains(versionIndex) { return versions[versionIndex] }
        return versions.last
    }

    @ViewBuilder
    private var emptyState: some View {
        ContentUnavailableView {
            Label("No Notes Yet", systemImage: "sparkles")
        } description: {
            if recording.effectiveTranscript.isEmpty {
                Text("Transcribe the recording first. Notes are generated from the transcript.")
            } else if !settings.isAIReady {
                Text("Notes are written by your AI assistant (e.g. CLIProxyAPI). Connect it once and notes can be created automatically after every recording. Only transcript text is sent.")
            } else {
                Text(recording.notesError ?? "Generate a summary, key points, decisions and action items from the transcript.")
            }
        } actions: {
            if !recording.effectiveTranscript.isEmpty && !settings.isAIReady {
                Button("Set Up AI Assistant") { showSetup = true }
                    .buttonStyle(.borderedProminent)
            } else {
                Button("Generate Notes…") { showGenerate = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(recording.effectiveTranscript.isEmpty || !settings.isAIReady)
                    .accessibilityIdentifier("generateNotesButton")
            }
        }
        .sheet(isPresented: $showSetup) { SetupAssistantView(isOnboarding: false, start: .assistant) }
    }

    private func notesContent(_ version: NoteVersion) -> some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    if version.isManualEdit {
                        Label("Edited by you", systemImage: "pencil").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                    } else {
                        AIBadge(text: "AI-generated" + (version.model.map { " · \($0)" } ?? ""))
                    }
                    Text(version.createdAt.formatted(date: .abbreviated, time: .shortened)
                         + (version.templateID.map { " · " + settings.template(id: $0).name } ?? ""))
                        .font(.caption).foregroundStyle(.secondary)
                    if let coverage = version.coverage, !coverage.isComplete {
                        Label("Covers \(coverage.completedChunks) of \(coverage.totalChunks) parts of the transcript (up to S\(coverage.lastSegmentId ?? 0)).",
                              systemImage: "exclamationmark.triangle")
                            .font(.caption).foregroundStyle(.orange)
                    }
                    if let error = recording.notesError {
                        Text(error).font(.caption).foregroundStyle(.orange)
                    }
                }
                if recording.noteVersions.count > 1 {
                    Picker("Version", selection: Binding(get: { versionIndex ?? recording.noteVersions.count - 1 }, set: { versionIndex = $0 })) {
                        ForEach(Array(recording.noteVersions.enumerated()), id: \.offset) { index, v in
                            Text("\(index + 1). \(v.isManualEdit ? "Edited" : (v.model ?? "AI")) – \(v.createdAt.formatted(date: .omitted, time: .shortened))").tag(index)
                        }
                    }
                }
            }
            if let notes = version.notes {
                if !notes.summary.isEmpty {
                    Section("Summary") { Text(Citations.strip(notes.summary)).textSelection(.enabled) }
                }
                bulletSection("Key Points", notes.keyPoints)
                bulletSection("Decisions", notes.decisions)
                if !notes.actionItems.isEmpty {
                    Section("Action Items") {
                        ForEach(Array(notes.actionItems.enumerated()), id: \.offset) { _, item in
                            VStack(alignment: .leading, spacing: 4) {
                                Label(Citations.strip(item.task), systemImage: "circle")
                                HStack(spacing: 8) {
                                    Text("Owner: \(item.owner ?? "not stated")")
                                    Text("Due: \(item.dueDate ?? "not stated")")
                                }
                                .font(.caption).foregroundStyle(.secondary)
                                if !item.sourceSegmentIds.isEmpty {
                                    SegmentLinks(ids: item.sourceSegmentIds, segments: recording.effectiveTranscript, player: player)
                                }
                            }
                        }
                    }
                }
                bulletSection("Open Questions", notes.openQuestions)
            } else if let text = version.fallbackText {
                Section {
                    Text(Citations.strip(text)).textSelection(.enabled)
                } header: {
                    Text("Notes")
                } footer: {
                    Text("The model didn't return structured notes, so its reply is shown as text.")
                }
            }
            Section {
                Button("Regenerate…", systemImage: "arrow.clockwise") { showGenerate = true }
                    .disabled(!settings.aiProcessingEnabled || settings.defaultProfile == nil)
                Button("Edit Notes", systemImage: "pencil") { editingVersion = version }
                Button("Export Minutes (PDF, Word)…", systemImage: "doc.badge.arrow.up") { showExport = true }
                Button("Copy as Markdown", systemImage: "doc.on.doc") {
                    UIPasteboard.general.string = Exporter.markdown(title: recording.title, date: recording.createdAt,
                                                                    duration: recording.duration, notes: version,
                                                                    segments: [], bookmarks: [])
                }
            } footer: {
                Text("Regenerating keeps earlier versions, including your edits.")
            }
        }
        .listStyle(.insetGrouped)
    }

    @ViewBuilder
    private func bulletSection(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            Section(title) {
                ForEach(Array(items.enumerated()), id: \.offset) { _, text in
                    VStack(alignment: .leading, spacing: 4) {
                        Text("• " + Citations.strip(text)).textSelection(.enabled)
                        let cited = CitationParser.citedIds(in: text, valid: Set(recording.effectiveTranscript.map(\.id)))
                        if !cited.isEmpty {
                            SegmentLinks(ids: cited, segments: recording.effectiveTranscript, player: player)
                        }
                    }
                }
            }
        }
    }
}

struct SegmentLinks: View {
    let ids: [Int]
    let segments: [TranscriptSegment]
    @ObservedObject var player: PlaybackController

    var body: some View {
        HStack {
            ForEach(ids.prefix(6), id: \.self) { id in
                if let segment = segments.first(where: { $0.id == id }) {
                    Button(segment.start.clockString) { player.seek(to: segment.start); player.play() }
                        .font(.caption.monospacedDigit())
                        .buttonStyle(.bordered)
                        .controlSize(.mini)
                        .accessibilityLabel("Play source at \(segment.start.clockString)")
                }
            }
        }
    }
}

struct GenerateNotesSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    let recording: Recording
    @State private var templateID = ""
    @State private var profileID: UUID?
    @State private var modelOverride = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Template") {
                    Picker("Template", selection: $templateID) {
                        ForEach(settings.allTemplates) { Text($0.name).tag($0.id) }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                Section {
                    Picker("Provider", selection: $profileID) {
                        ForEach(settings.profiles) { Text($0.name).tag(Optional($0.id)) }
                    }
                    if let profile = settings.profile(id: profileID) {
                        NavigationLink {
                            ModelPickerView(cacheKey: profile.id.uuidString, selection: $modelOverride,
                                            loader: ModelLoader.loader(for: profile, secrets: model.secrets))
                        } label: {
                            LabeledContent("Model") {
                                Text(modelOverride.isEmpty ? "Choose…" : modelOverride)
                                    .font(.body.monospaced())
                                    .lineLimit(1)
                                    .truncationMode(.middle)
                            }
                        }
                    }
                } header: {
                    Text("AI Provider")
                } footer: {
                    Text("The transcript text (not audio) is sent to \(settings.profile(id: profileID)?.name ?? "the selected provider"). It is not sent anywhere else.")
                }
            }
            .navigationTitle("Generate Notes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Generate") {
                        let chosen = modelOverride.trimmingCharacters(in: .whitespaces)
                        model.queue.enqueueNotes(for: recording, templateID: templateID, profileID: profileID, model: chosen)
                        dismiss()
                    }
                    .fontWeight(.semibold)
                    .disabled(settings.profiles.isEmpty || modelOverride.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                templateID = settings.defaultTemplateID
                profileID = settings.defaultProfile?.id
                modelOverride = settings.defaultProfile?.model ?? ""
            }
            .onChange(of: profileID) { _, id in
                modelOverride = settings.profile(id: id)?.model ?? ""
            }
        }
    }
}

struct NotesEditor: View {
    @Environment(\.dismiss) private var dismiss
    let version: NoteVersion
    let onSave: (NoteVersion) -> Void
    @State private var title = ""
    @State private var summary = ""
    @State private var keyPoints = ""
    @State private var decisions = ""
    @State private var actions = ""
    @State private var questions = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("Summary") { TextEditor(text: $summary).frame(minHeight: 120) }
                Section("Key points (one per line)") { TextEditor(text: $keyPoints).frame(minHeight: 100) }
                Section("Decisions (one per line)") { TextEditor(text: $decisions).frame(minHeight: 80) }
                Section("Action items (one per line)") { TextEditor(text: $actions).frame(minHeight: 80) }
                Section("Open questions (one per line)") { TextEditor(text: $questions).frame(minHeight: 80) }
            }
            .navigationTitle("Edit Notes")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        func lines(_ s: String) -> [String] {
                            s.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                        }
                        let previous = version.notes?.actionItems ?? []
                        let items = lines(actions).map { task in
                            previous.first { $0.task == task } ?? ActionItem(task: task)
                        }
                        let notes = GeneratedNotes(title: title, summary: summary.trimmingCharacters(in: .whitespacesAndNewlines),
                                                   keyPoints: lines(keyPoints), decisions: lines(decisions),
                                                   actionItems: items, openQuestions: lines(questions))
                        onSave(NoteVersion(isManualEdit: true, profileName: nil, model: nil, templateID: version.templateID,
                                           notes: notes, fallbackText: nil, coverage: version.coverage))
                        dismiss()
                    }
                }
            }
            .onAppear {
                let n = version.notes ?? GeneratedNotes(summary: version.fallbackText ?? "")
                title = n.title
                summary = n.summary
                keyPoints = n.keyPoints.joined(separator: "\n")
                decisions = n.decisions.joined(separator: "\n")
                actions = n.actionItems.map(\.task).joined(separator: "\n")
                questions = n.openQuestions.joined(separator: "\n")
            }
        }
    }
}
