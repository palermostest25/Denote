import SwiftUI

struct TranscriptionSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var model: AppModel
    @State private var locales: [Locale] = []
    @State private var status: EngineAvailability?
    @State private var downloading: Double?
    @State private var downloadError: String?
    @State private var groqKey = ""
    @State private var remoteKey = ""
    @State private var keysLoaded = false
    @State private var keyMessage: String?
    @State private var testing = false
    @State private var testResult: TranscriptionSelfTest.Result?
    @State private var testError: String?
    @State private var failedCount = 0
    @State private var retryMessage: String?

    var body: some View {
        Form {
            engineSection
            switch settings.transcriptionEngine {
            case .appleOnDevice:
                onDeviceSection
            case .groq:
                groqSection
            case .remote:
                remoteSection
            }
            languageSection
            testSection
            if failedCount > 0 || retryMessage != nil { retrySection }
        }
        .navigationTitle("Speech-to-Text")
        .task(id: settings.transcriptionLocaleID) {
            if locales.isEmpty {
                locales = await AppleTranscriptionEngine.supportedLocales().sorted { $0.identifier < $1.identifier }
            }
            status = await AppleTranscriptionEngine().availability(for: settings.transcriptionLocale)
        }
        .onAppear {
            loadKeys()
            failedCount = model.failedTranscriptions().count
        }
        .onChange(of: settings.transcriptionEngine) { _, _ in testResult = nil; testError = nil }
    }

    // MARK: Engine

    private var engineSection: some View {
        Section {
            ForEach(TranscriptionEngineKind.allCases) { kind in
                Button {
                    withAnimation { settings.transcriptionEngine = kind }
                } label: {
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: kind.symbol)
                            .font(.title3)
                            .foregroundStyle(.tint)
                            .frame(width: 28)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(kind.displayName).foregroundStyle(.primary)
                            Text(kind.detail).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if settings.transcriptionEngine == kind {
                            Image(systemName: "checkmark").foregroundStyle(.tint).fontWeight(.semibold)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(settings.transcriptionEngine == kind ? .isSelected : [])
                .accessibilityIdentifier("engine-\(kind.rawValue)")
            }
            Toggle("Transcribe Automatically", isOn: $settings.autoTranscribe)
        } header: {
            Text("Engine")
        } footer: {
            Text("Speech-to-text only turns audio into words. Notes and questions use your AI Assistant (e.g. CLIProxyAPI), set up separately. You can also pick an engine for one recording from its Transcript tab.")
        }
    }

    // MARK: On-device

    private var onDeviceSection: some View {
        Section {
            statusRow
            Toggle("Use Groq if On-Device Fails", isOn: $settings.cloudFallback)
                .disabled(groqKey.trimmingCharacters(in: .whitespaces).isEmpty)
            if settings.cloudFallback || !groqKey.isEmpty {
                groqKeyField
                groqKeyWarning
            }
        } header: {
            Text("On-Device")
        } footer: {
            Text("Audio never leaves this device unless you turn on the Groq fallback, which uploads audio only when on-device transcription fails. Add a Groq key to enable it.")
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        switch status {
        case .none:
            LabeledContent("Speech model") { ProgressView() }
        case .available:
            LabeledContent("Speech model") { Label("Ready", systemImage: "checkmark.circle.fill").foregroundStyle(.green) }
        case .needsDownload:
            if let downloading {
                ProgressView(value: downloading) { Text("Downloading speech model…") }
            } else {
                Button("Download Speech Model", systemImage: "arrow.down.circle") { Task { await download() } }
            }
            if let downloadError { Text(downloadError).font(.footnote).foregroundStyle(.red) }
        case .unsupportedLocale:
            Text("This language isn't supported for on-device transcription here. Choose another language or use Groq.")
                .font(.footnote).foregroundStyle(.orange)
        case .unavailable(let reason):
            Text(reason).font(.footnote).foregroundStyle(.orange)
        }
    }

    // MARK: Groq

    private var groqKeyField: some View {
        HStack {
            SecureField("Groq API key (gsk_…)", text: $groqKey)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .textContentType(.password)
                .onSubmit { saveGroqKey() }
                .onChange(of: groqKey) { _, _ in saveGroqKey() }
                .accessibilityIdentifier("groqKeyField")
            if SetupHints.looksLikeGroqKey(groqKey) {
                Image(systemName: "checkmark.seal.fill").foregroundStyle(.green).accessibilityLabel("Key saved")
            }
            Button("Paste", systemImage: "doc.on.clipboard") {
                if let value = UIPasteboard.general.string { groqKey = SetupHints.trimmed(value) }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.borderless)
        }
    }

    @ViewBuilder
    private var groqKeyWarning: some View {
        if let warning = SetupHints.groqKeyWarning(groqKey) {
            Label(warning, systemImage: "exclamationmark.triangle.fill").font(.footnote).foregroundStyle(.orange)
        }
    }

    private var groqSection: some View {
        Section {
            groqKeyField
            groqKeyWarning
            Link(destination: GroqDefaults.consoleURL) {
                Label("Get a free key at console.groq.com", systemImage: "arrow.up.right.square")
            }
            Picker("Model", selection: $settings.groqModel) {
                Text("Large v3 Turbo (Recommended)").tag("whisper-large-v3-turbo")
                Text("Large v3 (Most Accurate)").tag("whisper-large-v3")
            }
            if let keyMessage { Text(keyMessage).font(.footnote).foregroundStyle(.red) }
        } header: {
            Text("Groq Speech-to-Text")
        } footer: {
            Text("Use Turbo — it’s fast and accurate for almost everything. Switch to Large v3 only for heavy accents or noisy audio. This key is only for transcription; it isn’t your AI assistant. Audio is uploaded in 8-minute parts, and rate limits are retried automatically.")
        }
    }

    // MARK: Custom server

    private var remoteSection: some View {
        Section {
            Toggle("Allow audio upload", isOn: $settings.remoteTranscription.enabled)
            TextField("https://your-whisper-server/v1", text: $settings.remoteTranscription.baseURL)
                .keyboardType(.URL)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            TextField("Model (e.g. whisper-1, large-v3)", text: $settings.remoteTranscription.model)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            SecureField("API key (optional)", text: $remoteKey)
                .textInputAutocapitalization(.never)
                .onChange(of: remoteKey) { _, _ in saveRemoteKey() }
            Stepper("Upload parts: \(Int(settings.remoteTranscription.chunkMinutes)) min",
                    value: $settings.remoteTranscription.chunkMinutes, in: 1...30)
            if let keyMessage { Text(keyMessage).font(.footnote).foregroundStyle(.red) }
        } header: {
            Text("Custom Server")
        } footer: {
            Text("Any OpenAI-compatible POST /audio/transcriptions endpoint, such as self-hosted faster-whisper or WhisperX. CLIProxyAPI usually doesn't offer transcription.")
        }
    }

    // MARK: Language

    private var languageSection: some View {
        Section {
            Picker("Language", selection: Binding(get: { settings.transcriptionLocaleID ?? "" },
                                                  set: { settings.transcriptionLocaleID = $0.isEmpty ? nil : $0 })) {
                Text("Device language (\(Locale.current.localizedString(forIdentifier: Locale.current.identifier) ?? Locale.current.identifier))").tag("")
                ForEach(locales, id: \.identifier) { locale in
                    Text(Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier).tag(locale.identifier)
                }
            }
        } header: {
            Text("Language")
        } footer: {
            Text(settings.transcriptionEngine == .appleOnDevice
                 ? "iOS downloads the speech model the first time a language is used; after that, transcription works offline."
                 : "The language is sent as a hint so Whisper doesn't have to guess.")
        }
    }

    // MARK: Test

    private var testSection: some View {
        Section {
            Button {
                Task { await runTest() }
            } label: {
                HStack {
                    Label("Test Transcription", systemImage: "waveform.badge.magnifyingglass")
                    if testing { Spacer(); ProgressView() }
                }
            }
            .disabled(testing || model.recorder.state.isActive)
            .accessibilityIdentifier("testTranscriptionButton")
            if let testResult {
                VStack(alignment: .leading, spacing: 4) {
                    Label("Working · \(testResult.engine) · \(String(format: "%.1f", testResult.seconds)) s", systemImage: "checkmark.circle.fill")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.green)
                    Text("“\(testResult.text)”").font(.footnote).textSelection(.enabled)
                }
            }
            if let testError {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Failed", systemImage: "xmark.octagon.fill").font(.footnote.weight(.semibold)).foregroundStyle(.red)
                    Text(testError).font(.footnote).textSelection(.enabled)
                    Button("Copy Error", systemImage: "doc.on.doc") { UIPasteboard.general.string = testError }
                        .font(.footnote)
                }
            }
        } footer: {
            Text("Speaks a short sentence with the system voice and transcribes it with the selected engine. Nothing is recorded.")
        }
    }

    private var retrySection: some View {
        Section {
            if failedCount > 0 {
                Button("Transcribe \(failedCount) Failed Recording\(failedCount == 1 ? "" : "s") Again", systemImage: "arrow.clockwise") {
                    let count = model.retryFailedTranscriptions()
                    failedCount = 0
                    retryMessage = "Queued \(count) recording\(count == 1 ? "" : "s") with \(settings.transcriptionEngine.displayName)."
                }
            }
            if let retryMessage {
                Label(retryMessage, systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(.green)
            }
        } footer: {
            Text("Retries recordings whose transcription failed earlier, using the engine selected above.")
        }
    }

    // MARK: Actions

    private func loadKeys() {
        guard !keysLoaded else { return }
        keysLoaded = true
        do {
            groqKey = try model.secrets.read(account: GroqDefaults.keychainAccount) ?? ""
            remoteKey = try model.secrets.read(account: RemoteTranscriptionProfile.keychainAccount) ?? ""
        } catch {
            keyMessage = error.localizedDescription
        }
    }

    private func saveGroqKey() {
        guard keysLoaded else { return }
        keyMessage = store(groqKey, account: GroqDefaults.keychainAccount)
        if groqKey.trimmingCharacters(in: .whitespaces).isEmpty { settings.cloudFallback = false }
    }

    private func saveRemoteKey() {
        guard keysLoaded else { return }
        keyMessage = store(remoteKey, account: RemoteTranscriptionProfile.keychainAccount)
    }

    /// Returns an error message, or nil on success.
    private func store(_ value: String, account: String) -> String? {
        do {
            let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { try model.secrets.delete(account: account) }
            else { try model.secrets.write(trimmed, account: account) }
            return nil
        } catch {
            return error.localizedDescription
        }
    }

    private func runTest() async {
        testing = true
        testResult = nil
        testError = nil
        defer { testing = false }
        let engine = AppModel.makeEngine(settings.transcriptionEngine, settings: settings, secrets: model.secrets)
        do {
            testResult = try await TranscriptionSelfTest.run(engine: engine, locale: settings.transcriptionLocale)
            status = await AppleTranscriptionEngine().availability(for: settings.transcriptionLocale)
        } catch {
            testError = Redactor.redact(error.localizedDescription, secret: groqKey)
        }
    }

    private func download() async {
        downloading = 0
        downloadError = nil
        do {
            try await AppleTranscriptionEngine().prepareAssets(for: settings.transcriptionLocale) { value in
                Task { @MainActor in downloading = value }
            }
            status = await AppleTranscriptionEngine().availability(for: settings.transcriptionLocale)
        } catch {
            downloadError = error.localizedDescription
        }
        downloading = nil
    }
}
