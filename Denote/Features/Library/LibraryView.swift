import SwiftData
import SwiftUI
import UniformTypeIdentifiers

enum LibraryFilter: Hashable {
    case all
    case favorites
    case folder(String)
}

struct LibraryView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.modelContext) private var context
    @Query(sort: \Recording.createdAt, order: .reverse) private var recordings: [Recording]
    @Query(sort: \Folder.name) private var folders: [Folder]
    @Binding var showSettings: Bool
    let onRecord: () -> Void

    @State private var searchText = ""
    @State private var filter: LibraryFilter = .all
    @State private var showImporter = false
    @State private var renaming: Recording?
    @State private var renameText = ""
    @State private var pendingDelete: Recording?
    @State private var moving: Recording?
    @State private var newFolderName = ""
    @State private var showNewFolder = false
    @State private var discardCandidate: RecoverableItem?
    @State private var shareItem: ShareItem?
    @State private var showLibraryChat = false
    @EnvironmentObject private var settings: SettingsStore

    var body: some View {
        dialogs(decorated(list))
    }

    private var list: some View {
        List(selection: $model.selectedRecordingID) {
            if showFilterBar {
                filterBar
                    .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
                    .listRowBackground(Color.clear)
            }
            recoverableSection
            ForEach(sections, id: \.title) { section in
                Section(section.title) {
                    ForEach(section.items) { recording in
                        row(for: recording)
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Denote")
        .searchable(text: $searchText, prompt: "Search titles, transcripts, notes")
        .overlay {
            if recordings.isEmpty && model.recoverables.isEmpty {
                ContentUnavailableView {
                    Label("No Recordings Yet", systemImage: "waveform.circle")
                } description: {
                    Text("Record a meeting, lecture or idea. Everything stays on this device unless you turn on AI features.")
                } actions: {
                    Button("Record", systemImage: "record.circle", action: onRecord)
                        .buttonStyle(.borderedProminent)
                        .accessibilityIdentifier("emptyRecordButton")
                    Button("Import Audio", systemImage: "square.and.arrow.down") { showImporter = true }
                }
            } else if !recordings.isEmpty && filtered.isEmpty {
                ContentUnavailableView.search(text: searchText)
            }
        }
    }

    private func decorated<V: View>(_ content: V) -> some View {
        content
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                Button("Settings", systemImage: "gearshape") { showSettings = true }
                    .keyboardShortcut(",", modifiers: .command)
                    .accessibilityIdentifier("settingsButton")
            }
            ToolbarItemGroup(placement: .topBarTrailing) {
                if settings.isAIReady {
                    Button("Ask", systemImage: "sparkles") { showLibraryChat = true }
                        .keyboardShortcut("k", modifiers: .command)
                        .accessibilityLabel("Ask across recordings")
                }
                Menu {
                    Picker("Show", selection: $filter) {
                        Label("All Recordings", systemImage: "tray.full").tag(LibraryFilter.all)
                        Label("Favourites", systemImage: "star").tag(LibraryFilter.favorites)
                        ForEach(folders) { folder in
                            Label(folder.name, systemImage: "folder").tag(LibraryFilter.folder(folder.name))
                        }
                    }
                    Picker("Sort", selection: $settings.librarySort) {
                        ForEach(LibrarySort.allCases) { Text($0.label).tag($0) }
                    }
                    Divider()
                    Button("New Folder…", systemImage: "folder.badge.plus") { showNewFolder = true }
                    Button("Import Audio…", systemImage: "square.and.arrow.down") { showImporter = true }
                    Button("Ask Across Recordings…", systemImage: "sparkles") { showLibraryChat = true }
                        .disabled(!settings.isAIReady)
                } label: {
                    Label("Filter", systemImage: filter == .all ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityIdentifier("libraryMenu")
            }
            ToolbarItem(placement: .bottomBar) {
                Button(action: onRecord) {
                    Label("Record", systemImage: "record.circle.fill")
                        .font(.title3.weight(.semibold))
                }
                .buttonStyle(.glassProminent)
                .tint(.red)
                .controlSize(.large)
                .keyboardShortcut("n", modifiers: .command)
                .accessibilityIdentifier("recordButton")
            }
        }
        .fileImporter(isPresented: $showImporter, allowedContentTypes: [.audio, .mpeg4Audio, .mp3, .wav, .aiff, .audiovisualContent],
                      allowsMultipleSelection: true) { result in
            guard case .success(let urls) = result else { return }
            Task { for url in urls { await model.importAudio(from: url) } }
        }
    }

    private func dialogs<V: View>(_ content: V) -> some View {
        content
        .alert("Rename Recording", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Title", text: $renameText)
            Button("Save") {
                let trimmed = renameText.trimmingCharacters(in: .whitespacesAndNewlines)
                if let renaming, !trimmed.isEmpty { renaming.title = trimmed; renaming.touch(); try? context.save() }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        }
        .alert("New Folder", isPresented: $showNewFolder) {
            TextField("Name", text: $newFolderName)
            Button("Create") { createFolder() }
            Button("Cancel", role: .cancel) { newFolderName = "" }
        }
        .confirmationDialog("Delete this recording?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete Recording", role: .destructive) {
                if let pendingDelete { model.delete(pendingDelete) }
                pendingDelete = nil
            }
        } message: {
            Text("The audio, transcript and notes will be permanently removed from this device.")
        }
        .confirmationDialog("Discard recovered audio?", isPresented: Binding(get: { discardCandidate != nil }, set: { if !$0 { discardCandidate = nil } }),
                            titleVisibility: .visible) {
            Button("Discard Audio", role: .destructive) {
                if let discardCandidate { model.discard(discardCandidate) }
                discardCandidate = nil
            }
        } message: {
            Text("This permanently deletes the recovered audio files.")
        }
        .sheet(item: $moving) { recording in
            MoveToFolderView(recording: recording, folders: folders.map(\.name))
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url])
        }
        .sheet(isPresented: $showLibraryChat) {
            LibraryChatView()
        }
    }



    @ViewBuilder
    private var recoverableSection: some View {
        if !model.recoverables.isEmpty {
            Section("Needs attention") {
                ForEach(model.recoverables) { item in
                    RecoverableRow(item: item) {
                        Task { await model.recover(item) }
                    } discard: {
                        discardCandidate = item
                    }
                }
            }
        }
    }

    private func row(for recording: Recording) -> some View {
        LibraryRow(recording: recording, isRecordingNow: recording.id == model.recorder.recordingID)
            .tag(recording.id)
            .swipeActions(edge: .trailing) {
                Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = recording }
            }
            .swipeActions(edge: .leading) {
                Button(recording.isFavorite ? "Unfavourite" : "Favourite",
                       systemImage: recording.isFavorite ? "star.slash" : "star") {
                    recording.isFavorite.toggle()
                    try? context.save()
                }
                .tint(.yellow)
            }
            .contextMenu { contextMenu(for: recording) }
    }

    // MARK: Filtering

    private var filtered: [Recording] {
        let query = searchText.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return recordings.filter { r in
            switch filter {
            case .all: break
            case .favorites: if !r.isFavorite { return false }
            case .folder(let name): if r.folderName != name { return false }
            }
            guard !query.isEmpty else { return true }
            if r.title.lowercased().contains(query) { return true }
            if let notes = r.latestNotes?.notes, (notes.summary + " " + notes.keyPoints.joined(separator: " ")).lowercased().contains(query) { return true }
            return r.effectiveTranscript.contains { $0.text.lowercased().contains(query) }
        }
    }

    private struct DateSection {
        var title: String
        var items: [Recording]
    }

    private var sections: [DateSection] {
        switch settings.librarySort {
        case .longest:
            return [DateSection(title: "Longest First", items: filtered.sorted { $0.duration > $1.duration })]
        case .title:
            return [DateSection(title: "By Title", items: filtered.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending })]
        case .newest, .oldest:
            break
        }
        let calendar = Calendar.current
        let monthFormatter = DateFormatter()
        monthFormatter.dateFormat = "MMMM yyyy"
        var order: [String] = []
        var groups: [String: [Recording]] = [:]
        let items: [Recording] = settings.librarySort == .oldest ? Array(filtered.reversed()) : filtered
        for r in items {
            let title: String
            if calendar.isDateInToday(r.createdAt) { title = "Today" }
            else if calendar.isDateInYesterday(r.createdAt) { title = "Yesterday" }
            else if let days = calendar.dateComponents([.day], from: r.createdAt, to: Date()).day, days < 7 { title = "Previous 7 Days" }
            else { title = monthFormatter.string(from: r.createdAt) }
            if groups[title] == nil { order.append(title) }
            groups[title, default: []].append(r)
        }
        return order.map { DateSection(title: $0, items: groups[$0] ?? []) }
    }

    // MARK: Filter bar

    private var showFilterBar: Bool {
        !recordings.isEmpty && (!folders.isEmpty || recordings.contains(where: \.isFavorite) || filter != .all)
    }

    private var filterBar: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                chip("All", systemImage: "tray.full", value: .all)
                chip("Favourites", systemImage: "star.fill", value: .favorites)
                ForEach(folders) { folder in
                    chip(folder.name, systemImage: "folder.fill", value: .folder(folder.name))
                }
            }
            .padding(.horizontal, 16)
        }
    }

    private func chip(_ title: String, systemImage: String, value: LibraryFilter) -> some View {
        let selected = filter == value
        return Button {
            withAnimation(.snappy) { filter = value }
        } label: {
            Label(title, systemImage: systemImage)
                .font(.subheadline.weight(selected ? .semibold : .regular))
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .foregroundStyle(selected ? Color.white : Color.primary)
                .background(selected ? Color.accentColor : Color(.secondarySystemGroupedBackground), in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    // MARK: Actions

    @ViewBuilder
    private func contextMenu(for recording: Recording) -> some View {
        Button("Rename", systemImage: "pencil") {
            renameText = recording.title
            renaming = recording
        }
        Button(recording.isFavorite ? "Unfavourite" : "Favourite", systemImage: recording.isFavorite ? "star.slash" : "star") {
            recording.isFavorite.toggle()
            try? context.save()
        }
        Button("Move to Folder…", systemImage: "folder") { moving = recording }
        Button("Export Notes & Transcript", systemImage: "square.and.arrow.up") {
            shareItem = ShareItem.markdown(for: recording)
        }
        Divider()
        Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = recording }
            .disabled(recording.id == model.recorder.recordingID)
    }

    private func createFolder() {
        let name = newFolderName.trimmingCharacters(in: .whitespacesAndNewlines)
        newFolderName = ""
        guard !name.isEmpty, !folders.contains(where: { $0.name == name }) else { return }
        context.insert(Folder(name: name))
        try? context.save()
    }
}

struct LibraryRow: View {
    let recording: Recording
    let isRecordingNow: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                if recording.isFavorite {
                    Image(systemName: "star.fill").foregroundStyle(.yellow).font(.caption)
                        .accessibilityLabel("Favourite")
                }
                Text(recording.title)
                    .font(.headline)
                    .lineLimit(2)
                Spacer(minLength: 4)
                Text(recording.duration.clockString)
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            HStack(spacing: 6) {
                Text(recording.createdAt, format: .dateTime.hour().minute())
                if let folder = recording.folderName {
                    Text("·")
                    Label(folder, systemImage: "folder").labelStyle(.titleAndIcon)
                }
                Spacer()
                StatusBadge(recording: recording, isRecordingNow: isRecordingNow)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            if let summary = recording.latestNotes?.notes?.summary, !summary.isEmpty {
                Text(summary)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}

struct StatusBadge: View {
    let recording: Recording
    let isRecordingNow: Bool

    var body: some View {
        if isRecordingNow {
            badge("Recording", "record.circle", .red)
        } else {
            switch recording.transcriptionStatus {
            case .queued: badge("Queued", "clock", .secondary)
            case .running: badge("Transcribing \(Int(recording.transcriptionProgress * 100))%", "waveform", .accentColor)
            case .failed: badge("Transcription failed", "exclamationmark.triangle", .orange)
            case .unavailable: badge("Not transcribed", "exclamationmark.circle", .orange)
            case .completed:
                switch recording.notesStatus {
                case .running, .queued: badge("Summarizing", "sparkles", .accentColor)
                case .completed: badge("Notes", "sparkles", .secondary)
                case .failed: badge("Notes failed", "exclamationmark.triangle", .orange)
                case .notStarted: badge("Transcribed", "text.alignleft", .secondary)
                }
            case .notStarted:
                EmptyView()
            }
        }
    }

    private func badge(_ text: String, _ symbol: String, _ color: Color) -> some View {
        Label(text, systemImage: symbol)
            .labelStyle(.titleAndIcon)
            .foregroundStyle(color)
    }
}

struct RecoverableRow: View {
    let item: RecoverableItem
    let recover: () -> Void
    let discard: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Label(item.kind == .interruptedRecording ? "Unfinished recording found" : "Audio without a library entry",
                  systemImage: "exclamationmark.arrow.circlepath")
                .font(.subheadline.weight(.semibold))
            Text("\(item.title) · \(item.startedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
            HStack {
                Button("Recover", action: recover).buttonStyle(.borderedProminent)
                Button("Discard…", role: .destructive, action: discard).buttonStyle(.bordered)
            }
            .controlSize(.small)
        }
        .padding(.vertical, 4)
    }
}

struct MoveToFolderView: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(\.modelContext) private var context
    let recording: Recording
    let folders: [String]

    var body: some View {
        NavigationStack {
            List {
                Button {
                    recording.folderName = nil
                    try? context.save()
                    dismiss()
                } label: {
                    HStack {
                        Label("No Folder", systemImage: "tray")
                        Spacer()
                        if recording.folderName == nil { Image(systemName: "checkmark") }
                    }
                }
                ForEach(folders, id: \.self) { name in
                    Button {
                        recording.folderName = name
                        try? context.save()
                        dismiss()
                    } label: {
                        HStack {
                            Label(name, systemImage: "folder")
                            Spacer()
                            if recording.folderName == name { Image(systemName: "checkmark") }
                        }
                    }
                }
            }
            .navigationTitle("Move to Folder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .presentationDetents([.medium, .large])
    }
}
