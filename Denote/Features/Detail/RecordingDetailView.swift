import SwiftData
import SwiftUI

enum DetailTab: String, CaseIterable, Identifiable {
    case transcript = "Transcript"
    case notes = "Notes"
    case ask = "Ask"
    var id: String { rawValue }
}

struct RecordingDetailView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.modelContext) private var context
    @Bindable var recording: Recording
    @StateObject private var player: PlaybackController
    @State private var tab: DetailTab = .transcript
    @State private var shareItem: ShareItem?
    @State private var exportingAudio = false
    @State private var confirmDelete = false
    @State private var confirmRetranscribe = false
    /// The Ask box has focus: collapse the header and player so the conversation has room above the keyboard.
    @State private var composing = false
    @State private var showExport = false
    @FocusState private var titleFocused: Bool

    init(recording: Recording) {
        self.recording = recording
        _player = StateObject(wrappedValue: PlaybackController(session: AppModel.shared.audioSession,
                                                                isRecording: { AppModel.shared.recorder.state.isActive }))
    }

    var body: some View {
        if recording.captureState == .recording && recording.id == model.recorder.recordingID {
            ContentUnavailableView {
                Label("Recording in Progress", systemImage: "record.circle")
            } description: {
                Text("This recording is still being captured. Stop it to play, transcribe and summarize.")
            } actions: {
                Button("Open Recorder") { model.showRecorder = true }
                    .buttonStyle(.borderedProminent)
            }
        } else {
            content
        }
    }

    private var content: some View {
        VStack(spacing: 0) {
            if !(composing && tab == .ask) {
                header
                PlayerBar(player: player, bookmarks: recording.bookmarks)
                    .padding(.horizontal)
                    .padding(.bottom, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
            Picker("Section", selection: $tab) {
                ForEach(DetailTab.allCases) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented)
            .padding(.horizontal)
            .padding(.bottom, 8)
            .accessibilityIdentifier("detailTabs")
            Divider()
            Group {
                switch tab {
                case .transcript: TranscriptView(recording: recording, player: player)
                case .notes: NotesView(recording: recording, player: player)
                case .ask: ChatView(recording: recording, player: player, isComposing: $composing)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .animation(.snappy, value: composing)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { toolbarContent }
        .task(id: recording.audioFiles) {
            await player.load(urls: model.fileStore.existingAudioURLs(for: recording.id, files: recording.audioFiles))
        }
        .onDisappear { player.stop() }
        .sheet(item: $shareItem) { ShareSheet(items: [$0.url]) }
        .sheet(isPresented: $showExport) { ExportSheet(recording: recording) }
        .confirmationDialog("Delete this recording?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete Recording", role: .destructive) { model.delete(recording) }
        } message: {
            Text("The audio, transcript and notes will be permanently removed from this device.")
        }
        .confirmationDialog("Transcribe again?", isPresented: $confirmRetranscribe, titleVisibility: .visible) {
            Button("Transcribe Again") { model.queue.enqueueTranscription(for: recording) }
        } message: {
            Text(recording.hasTranscriptEdits ? "Your transcript edits will be replaced by the new transcript." : "The current transcript will be replaced.")
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            TextField("Title", text: $recording.title)
                .font(.title2.bold())
                .focused($titleFocused)
                .submitLabel(.done)
                .onChange(of: titleFocused) { _, focused in
                    if !focused { recording.touch(); try? context.save() }
                }
                .accessibilityIdentifier("detailTitle")
            HStack(spacing: 6) {
                Text(recording.createdAt.formatted(date: .abbreviated, time: .shortened))
                Text("·")
                Text(recording.duration.clockString)
                if recording.captureState == .recovered {
                    Text("·")
                    Label("Recovered", systemImage: "arrow.uturn.backward.circle").labelStyle(.titleAndIcon)
                }
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding()
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button(recording.isFavorite ? "Unfavourite" : "Favourite", systemImage: recording.isFavorite ? "star.fill" : "star") {
                recording.isFavorite.toggle()
                try? context.save()
            }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Button("Export", systemImage: "square.and.arrow.up") { showExport = true }
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Section("Export") {
                    Button("Minutes, Notes or Transcript (PDF, Word)…", systemImage: "doc.badge.arrow.up") { showExport = true }
                        .accessibilityIdentifier("exportDocumentButton")
                    Button("Notes & Transcript (Markdown)", systemImage: "doc.richtext") {
                        shareItem = ShareItem.markdown(for: recording)
                    }
                    Button("Transcript (Text)", systemImage: "doc.plaintext") {
                        shareItem = ShareItem.text(Exporter.transcriptText(title: recording.title, segments: recording.effectiveTranscript),
                                                   fileName: Exporter.safeFileName(recording.title) + ".txt")
                    }
                    .disabled(recording.effectiveTranscript.isEmpty)
                    Button("Subtitles (SRT)", systemImage: "captions.bubble") {
                        shareItem = ShareItem.text(Exporter.srt(recording.effectiveTranscript),
                                                   fileName: Exporter.safeFileName(recording.title) + ".srt")
                    }
                    .disabled(recording.effectiveTranscript.isEmpty)
                    Button("Audio (M4A)", systemImage: "waveform") { Task { await exportAudio() } }
                        .disabled(exportingAudio || recording.audioFiles.isEmpty)
                }
                Section {
                    Button("Transcribe Again", systemImage: "arrow.clockwise") {
                        if recording.originalTranscript == nil { model.queue.enqueueTranscription(for: recording) }
                        else { confirmRetranscribe = true }
                    }
                    .disabled(model.queue.isQueued(recording.id, kind: .transcribe))
                }
                Section {
                    Button("Delete Recording", systemImage: "trash", role: .destructive) { confirmDelete = true }
                }
            } label: {
                Label("More", systemImage: "ellipsis.circle")
            }
            .accessibilityIdentifier("detailMenu")
        }
    }

    private func exportAudio() async {
        exportingAudio = true
        defer { exportingAudio = false }
        let urls = model.fileStore.existingAudioURLs(for: recording.id, files: recording.audioFiles)
        guard !urls.isEmpty else { model.banner = "The audio file is missing."; return }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("denote-export-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let output = dir.appendingPathComponent(Exporter.safeFileName(recording.title) + ".m4a")
        do {
            if urls.count == 1, urls[0].pathExtension.lowercased() == "m4a" {
                try FileManager.default.copyItem(at: urls[0], to: output)
            } else if urls.count == 1 {
                let original = dir.appendingPathComponent(Exporter.safeFileName(recording.title) + "." + urls[0].pathExtension)
                try FileManager.default.copyItem(at: urls[0], to: original)
                shareItem = ShareItem(url: original)
                return
            } else {
                try await AudioTools.exportM4A(from: urls, to: output)
            }
            shareItem = ShareItem(url: output)
        } catch {
            model.banner = "Audio export failed: \(error.localizedDescription)"
        }
    }
}

struct PlayerBar: View {
    @ObservedObject var player: PlaybackController
    let bookmarks: [Bookmark]
    @State private var scrubbing: Double?

    var body: some View {
        VStack(spacing: 6) {
            if let error = player.loadError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.orange)
            }
            Slider(value: Binding(get: { scrubbing ?? player.currentTime }, set: { scrubbing = $0 }),
                   in: 0...max(player.duration, 0.1)) { editing in
                if !editing, let value = scrubbing {
                    player.seek(to: value)
                    scrubbing = nil
                }
            }
            .disabled(!player.isReady)
            .accessibilityLabel("Playback position")
            .accessibilityValue("\((scrubbing ?? player.currentTime).clockString) of \(player.duration.clockString)")
            HStack {
                Text((scrubbing ?? player.currentTime).clockString).monospacedDigit()
                Spacer()
                Button { player.skip(by: -15) } label: { Image(systemName: "gobackward.15") }
                    .accessibilityLabel("Back 15 seconds")
                Button { player.togglePlay() } label: {
                    Image(systemName: player.isPlaying ? "pause.circle.fill" : "play.circle.fill")
                        .font(.system(size: 40))
                }
                .padding(.horizontal, 16)
                .accessibilityLabel(player.isPlaying ? "Pause" : "Play")
                .accessibilityIdentifier("playButton")
                Button { player.skip(by: 15) } label: { Image(systemName: "goforward.15") }
                    .accessibilityLabel("Forward 15 seconds")
                Spacer()
                Menu {
                    Picker("Speed", selection: $player.rate) {
                        ForEach(PlaybackController.rates, id: \.self) { rate in
                            Text(Self.rateLabel(rate)).tag(rate)
                        }
                    }
                    if !bookmarks.isEmpty {
                        Section("Bookmarks") {
                            ForEach(bookmarks) { b in
                                Button("\(b.time.clockString) \(b.label)") { player.seek(to: b.time) }
                            }
                        }
                    }
                } label: {
                    Text(Self.rateLabel(player.rate))
                        .font(.subheadline.monospacedDigit().weight(.semibold))
                        .frame(minWidth: 44)
                }
                .accessibilityLabel("Playback speed \(Self.rateLabel(player.rate))")
            }
            .font(.title3)
            .disabled(!player.isReady)
        }
        .font(.caption)
    }

    static func rateLabel(_ rate: Float) -> String {
        rate == 1 ? "1×" : String(format: "%g×", rate)
    }
}
