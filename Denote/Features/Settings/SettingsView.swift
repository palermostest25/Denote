import SwiftData
import SwiftUI
import UniformTypeIdentifiers

struct SettingsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @State private var shareItem: ShareItem?
    @State private var backupInProgress = false
    @State private var showRestore = false
    @State private var confirmDeleteAll = false
    @State private var message: String?
    @State private var storageUsed: Int64 = 0
    @State private var showSetup = false

    var body: some View {
        NavigationStack {
            Form {
                setupSection
                transcriptionSection
                aiSection
                recordingSection
                storageSection
                privacySection
                aboutSection
            }
            .navigationTitle("Settings")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } }
            }
            .sheet(item: $shareItem) { ShareSheet(items: [$0.url]) }
            .fileImporter(isPresented: $showRestore, allowedContentTypes: [UTType(filenameExtension: BackupArchive.fileExtension) ?? .data, .data]) { result in
                guard case .success(let url) = result else { return }
                Task {
                    do {
                        let count = try await model.restoreBackup(from: url)
                        message = "Restored \(count) recording\(count == 1 ? "" : "s"). Existing recordings were kept."
                    } catch {
                        message = error.localizedDescription
                    }
                }
            }
            .alert("Backup", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK") { message = nil }
            } message: {
                Text(message ?? "")
            }
            .confirmationDialog("Delete all recordings?", isPresented: $confirmDeleteAll, titleVisibility: .visible) {
                Button("Delete All Recordings", role: .destructive) {
                    model.deleteAllData()
                    storageUsed = model.fileStore.totalSize()
                }
            } message: {
                Text("Every recording, transcript and note on this device will be permanently deleted. Export a backup first if you might need them. AI provider settings are kept.")
            }
            .task { storageUsed = model.fileStore.totalSize() }
            .sheet(isPresented: $showSetup) {
                SetupAssistantView(isOnboarding: false)
                    .environmentObject(model)
                    .environmentObject(settings)
            }
        }
    }

    private var setupSection: some View {
        Section {
            Button {
                showSetup = true
            } label: {
                HStack(spacing: 14) {
                    Image(systemName: "wand.and.stars")
                        .font(.title2)
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(LinearGradient(colors: [.orange, .purple], startPoint: .topLeading, endPoint: .bottomTrailing),
                                    in: RoundedRectangle(cornerRadius: 11))
                    VStack(alignment: .leading, spacing: 3) {
                        Text("Setup Assistant").font(.headline).foregroundStyle(.primary)
                        Text(setupSummary).font(.footnote).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
                }
                .padding(.vertical, 4)
            }
            .accessibilityIdentifier("setupAssistantButton")
        } footer: {
            Text("Speech-to-Text (e.g. Groq) turns audio into words. The AI Assistant (e.g. CLIProxyAPI) writes notes and answers questions. They’re separate services with separate keys.")
        }
    }

    private var setupSummary: String {
        let speech = settings.transcriptionEngine == .groq ? "Groq" : settings.transcriptionEngine.displayName
        let ai = settings.isAIReady ? (settings.defaultProfile?.name ?? "Connected") : "not connected"
        return "Speech-to-Text: \(speech) · AI Assistant: \(ai)"
    }

    private var aiSection: some View {
        Section {
            Toggle("Enable AI Assistant", isOn: $settings.aiProcessingEnabled)
                .accessibilityIdentifier("aiEnabledToggle")
            NavigationLink {
                ProvidersView()
            } label: {
                LabeledContent("Service", value: settings.defaultProfile?.name ?? "None")
            }
            .accessibilityIdentifier("providersLink")
            if let profile = settings.defaultProfile {
                NavigationLink {
                    ModelPickerView(cacheKey: profile.id.uuidString,
                                    selection: Binding(get: { settings.defaultProfile?.model ?? "" },
                                                       set: { settings.setModel($0, for: profile.id) }),
                                    loader: ModelLoader.loader(for: profile, secrets: model.secrets))
                } label: {
                    LabeledContent("Model") {
                        Text(profile.model.isEmpty ? "Choose…" : profile.model)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .accessibilityIdentifier("settingsModelLink")
            }
            Toggle(isOn: $settings.autoSummarize) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Create Notes Automatically")
                    Text("After each transcription. Also sets the title.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(!settings.isAIReady)
            NavigationLink {
                TemplatesView()
            } label: {
                LabeledContent("Note Style", value: settings.template(id: nil).name)
            }
            Toggle(isOn: $settings.autoDetectSpeakers) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Identify Speakers Automatically")
                    Text("Labels who said what after each transcription.").font(.caption).foregroundStyle(.secondary)
                }
            }
            .disabled(!settings.isAIReady)
            Toggle("Send Spoken Questions Immediately", isOn: $settings.voiceAutoSend)
            Toggle("Read Answers to Spoken Questions Aloud", isOn: $settings.speakAnswers)
        } header: {
            Text("AI Assistant · Notes & Ask")
        } footer: {
            Text("Your own OpenAI-compatible server, such as CLIProxyAPI, OpenRouter or Ollama. Only transcript text is sent — never audio. Tap the microphone in Ask to ask by voice.")
        }
    }

    private var transcriptionSection: some View {
        Section {
            NavigationLink {
                TranscriptionSettingsView()
            } label: {
                LabeledContent("Engine", value: settings.transcriptionEngine == .groq
                               ? "Groq · \(settings.groqModel == GroqDefaults.transcriptionModel ? "Turbo" : "Large v3")"
                               : settings.transcriptionEngine.displayName)
            }
            Toggle("Transcribe Automatically", isOn: $settings.autoTranscribe)
        } header: {
            Text("Speech-to-Text")
        } footer: {
            Text("Turns recordings into text. Groq is recommended: free, fast and accurate. On-device keeps audio on this iPhone.")
        }
    }

    private var recordingSection: some View {
        Section {
            Toggle("Lock Screen & Dynamic Island", isOn: $settings.showLiveActivity)
        } header: {
            Text("Recording")
        } footer: {
            Text("Shows a live timer with Pause, Bookmark and Stop while recording. Add the Denote Record control to Control Center, the Lock Screen or the Action button (Settings › Action Button › Controls), or use the Start or Stop Recording shortcut.")
        }
    }

    private var storageSection: some View {
        Section {
            LabeledContent("Recordings use", value: ByteCountFormatter.string(fromByteCount: storageUsed, countStyle: .file))
            if let free = model.fileStore.availableCapacity() {
                LabeledContent("Free on device", value: ByteCountFormatter.string(fromByteCount: free, countStyle: .file))
            }
            Button {
                Task {
                    backupInProgress = true
                    defer { backupInProgress = false }
                    do { shareItem = ShareItem(url: try await model.makeBackup()) }
                    catch { message = "Backup failed: \(error.localizedDescription)" }
                }
            } label: {
                HStack {
                    Label("Export Backup…", systemImage: "externaldrive.badge.timemachine")
                    if backupInProgress { Spacer(); ProgressView() }
                }
            }
            .disabled(backupInProgress)
            Button("Restore from Backup…", systemImage: "arrow.down.doc") { showRestore = true }
            Button("Delete All Recordings…", systemImage: "trash", role: .destructive) { confirmDeleteAll = true }
                .disabled(model.recorder.state.isActive)
        } header: {
            Text("Storage & Backup")
        } footer: {
            Text("Re-signing or reinstalling Denote through Feather can erase app data. Export a backup to Files before updating. Backups include audio, transcripts and notes, but never API keys.")
        }
    }

    private var privacySection: some View {
        Section {
            Text(ConsentText.body).font(.callout)
            NavigationLink("Privacy Details") { PrivacyView() }
            NavigationLink("Diagnostics") { DiagnosticsView() }
        } header: {
            Text("Privacy & Consent")
        }
    }

    private var aboutSection: some View {
        Section("About") {
            LabeledContent("Version", value: AppInfo.version)
            LabeledContent("Build", value: AppInfo.build)
            LabeledContent("Commit", value: String(AppInfo.commit.prefix(12)))
        }
    }
}

struct PrivacyView: View {
    var body: some View {
        List {
            Section("What stays on this device") {
                Text("Audio, transcripts, notes, chat history and settings are stored in Denote's private app storage. There is no Denote server, account, analytics or tracking.")
            }
            Section("What can leave this device") {
                Text("• Transcript text, only when AI processing is enabled, and only to the AI provider you configure.")
                Text("• Audio, only if you explicitly enable a remote transcription server.")
                Text("• Files you export or share yourself.")
            }
            Section("Credentials") {
                Text("API keys are stored in the iOS Keychain for this device only. They are never written to backups, exports, logs or diagnostics.")
            }
            Section("Recording") {
                Text("Denote records only after you tap Record and shows a recording indicator while active. It cannot record calls or other apps' audio.")
                Text(ConsentText.body)
            }
        }
        .navigationTitle("Privacy")
    }
}

struct DiagnosticsView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var queue: ProcessingQueue
    @Query private var recordings: [Recording]
    @State private var speechStatus = "Checking…"

    var body: some View {
        List {
            Section("App") {
                LabeledContent("Version", value: AppInfo.versionString)
                LabeledContent("Commit", value: AppInfo.commit)
                LabeledContent("iOS", value: UIDevice.current.systemVersion)
                LabeledContent("Device", value: UIDevice.current.model)
            }
            Section("Library") {
                LabeledContent("Recordings", value: "\(recordings.count)")
                LabeledContent("Transcribed", value: "\(recordings.filter { $0.transcriptionStatus == .completed }.count)")
                LabeledContent("Failed transcriptions", value: "\(recordings.filter { $0.transcriptionStatus == .failed }.count)")
                LabeledContent("Queued jobs", value: "\(queue.jobs.count)")
                LabeledContent("Recoverable items", value: "\(model.recoverables.count)")
            }
            Section("Transcription") {
                LabeledContent("Engine", value: settings.transcriptionEngine.displayName)
                LabeledContent("Language", value: settings.transcriptionLocale.identifier)
                LabeledContent("On-device status", value: speechStatus)
            }
            Section("AI") {
                LabeledContent("AI processing", value: settings.aiProcessingEnabled ? "On" : "Off")
                LabeledContent("Providers", value: "\(settings.profiles.count)")
                if let p = settings.defaultProfile {
                    LabeledContent("Default host", value: (try? EndpointURL.normalize(p.baseURL).host) ?? "invalid")
                    LabeledContent("Model", value: p.model.isEmpty ? "not set" : p.model)
                }
            }
            Section {
                Button("Copy Diagnostics", systemImage: "doc.on.doc") { UIPasteboard.general.string = report }
            } footer: {
                Text("Diagnostics never include API keys, audio, transcripts or notes.")
            }
        }
        .navigationTitle("Diagnostics")
        .task {
            switch await AppleTranscriptionEngine().availability(for: settings.transcriptionLocale) {
            case .available: speechStatus = "Ready"
            case .needsDownload: speechStatus = "Model download needed"
            case .unsupportedLocale: speechStatus = "Language not supported"
            case .unavailable(let reason): speechStatus = reason
            }
        }
    }

    private var report: String {
        Redactor.redact("""
        Denote \(AppInfo.versionString) commit \(AppInfo.commit)
        iOS \(UIDevice.current.systemVersion) \(UIDevice.current.model)
        recordings=\(recordings.count) queued=\(queue.jobs.count) recoverable=\(model.recoverables.count)
        engine=\(settings.transcriptionEngine.rawValue) locale=\(settings.transcriptionLocale.identifier) speech=\(speechStatus)
        ai=\(settings.aiProcessingEnabled) providers=\(settings.profiles.count) autoSummary=\(settings.autoSummarize)
        """)
    }
}
