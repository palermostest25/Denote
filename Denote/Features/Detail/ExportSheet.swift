import SwiftUI

/// Exports a recording as meeting minutes, a brief, detailed notes or a transcript, in PDF, Word, Markdown or text.
struct ExportSheet: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    let recording: Recording

    @AppStorage("export.template") private var templateRaw = ExportTemplate.minutes.rawValue
    @AppStorage("export.format") private var formatRaw = ExportFormat.pdf.rawValue
    @AppStorage("export.includeTranscript") private var includeTranscript = false
    @AppStorage("export.timestamps") private var includeTimestamps = true
    @State private var shareItem: ShareItem?
    @State private var error: String?
    @State private var working = false

    private var template: ExportTemplate { ExportTemplate(rawValue: templateRaw) ?? .minutes }
    private var format: ExportFormat { ExportFormat(rawValue: formatRaw) ?? .pdf }
    private var hasNotes: Bool { recording.latestNotes != nil }
    private var hasTranscript: Bool { !recording.effectiveTranscript.isEmpty }

    var body: some View {
        NavigationStack {
            Form {
                Section("Template") {
                    ForEach(ExportTemplate.allCases) { option in
                        Button {
                            templateRaw = option.rawValue
                        } label: {
                            HStack(alignment: .top, spacing: 12) {
                                Image(systemName: option.symbol)
                                    .font(.title3)
                                    .foregroundStyle(.tint)
                                    .frame(width: 28)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(option.name).foregroundStyle(.primary)
                                    Text(option.detail).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if option == template {
                                    Image(systemName: "checkmark").foregroundStyle(.tint).fontWeight(.semibold)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(option == template ? .isSelected : [])
                        .accessibilityIdentifier("exportTemplate-\(option.rawValue)")
                    }
                }

                if template.usesNotes && !hasNotes {
                    Section {
                        Label("This recording has no notes yet, so the document will contain the details and transcript only.",
                              systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                        if settings.isAIReady && hasTranscript {
                            Button("Create Notes Now", systemImage: "sparkles") {
                                model.queue.enqueueNotes(for: recording, templateID: nil, profileID: nil)
                                dismiss()
                            }
                        }
                    }
                }

                Section("Format") {
                    Picker("Format", selection: $formatRaw) {
                        ForEach(ExportFormat.allCases) { Text($0.name).tag($0.rawValue) }
                    }
                    .pickerStyle(.segmented)
                    .accessibilityIdentifier("exportFormat")
                }

                Section {
                    if template != .transcript {
                        Toggle("Include Full Transcript", isOn: $includeTranscript)
                            .disabled(!hasTranscript)
                    }
                    Toggle("Timestamps in Transcript", isOn: $includeTimestamps)
                        .disabled(!hasTranscript)
                } header: {
                    Text("Options")
                } footer: {
                    if recording.speakerNames.isEmpty && hasTranscript {
                        Text("Tip: identify speakers in the Transcript tab to list attendees and label who said what.")
                    }
                }

                if let error {
                    Section { Text(error).font(.footnote).foregroundStyle(.red) }
                }
            }
            .navigationTitle("Export")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            }
            .safeAreaInset(edge: .bottom) {
                Button {
                    export()
                } label: {
                    HStack {
                        if working { ProgressView().tint(.white) }
                        Text("Export \(format.name)").font(.headline)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .disabled(working)
                .padding()
                .background(.bar)
                .accessibilityIdentifier("exportButton")
            }
            .sheet(item: $shareItem) { ShareSheet(items: [$0.url]) }
        }
    }

    private func export() {
        working = true
        error = nil
        defer { working = false }
        let source = ExportSource(title: recording.title, date: recording.createdAt, duration: recording.duration,
                                  notes: recording.latestNotes, segments: recording.effectiveTranscript,
                                  bookmarks: recording.bookmarks, speakers: recording.speakerNames)
        let doc = DocumentBuilder.build(source, template: template,
                                        options: ExportOptions(includeTranscript: includeTranscript, includeTimestamps: includeTimestamps))
        let name = Exporter.safeFileName(recording.title) + (template == .transcript ? " – Transcript" : " – \(template.name)")
        do {
            shareItem = ShareItem(url: try DocumentExporter.export(doc, format: format, fileName: name))
        } catch {
            self.error = "Export failed: \(error.localizedDescription)"
        }
    }
}
