import SwiftUI

struct TranscriptionSettingsView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var model: AppModel
    @State private var locales: [Locale] = []
    @State private var status: EngineAvailability?
    @State private var downloading: Double?
    @State private var downloadError: String?
    @State private var remoteKey = ""
    @State private var remoteKeyLoaded = false
    @State private var remoteMessage: String?

    var body: some View {
        Form {
            Section {
                Picker("Engine", selection: $settings.transcriptionEngine) {
                    ForEach(TranscriptionEngineKind.allCases) { Text($0.displayName).tag($0) }
                }
            } footer: {
                Text(settings.transcriptionEngine == .appleOnDevice
                     ? "Audio is transcribed on this iPhone or iPad. Denote never uses Apple's server-based recognition."
                     : "Audio will be uploaded to your remote server for transcription.")
            }

            Section {
                Picker("Language", selection: Binding(get: { settings.transcriptionLocaleID ?? "" },
                                                      set: { settings.transcriptionLocaleID = $0.isEmpty ? nil : $0 })) {
                    Text("Device language (\(Locale.current.identifier))").tag("")
                    ForEach(locales, id: \.identifier) { locale in
                        Text(Locale.current.localizedString(forIdentifier: locale.identifier) ?? locale.identifier).tag(locale.identifier)
                    }
                }
                if settings.transcriptionEngine == .appleOnDevice {
                    statusRow
                }
            } header: {
                Text("Language")
            } footer: {
                Text("Speech models are downloaded by iOS the first time a language is used; after that, transcription works offline.")
            }

            if settings.transcriptionEngine == .remote {
                remoteSection
            }
        }
        .navigationTitle("Transcription")
        .task(id: settings.transcriptionLocaleID) {
            if locales.isEmpty {
                locales = await AppleTranscriptionEngine.supportedLocales().sorted { $0.identifier < $1.identifier }
            }
            status = await AppleTranscriptionEngine().availability(for: settings.transcriptionLocale)
        }
    }

    @ViewBuilder
    private var statusRow: some View {
        switch status {
        case .none:
            LabeledContent("Status") { ProgressView() }
        case .available:
            LabeledContent("Status", value: "Ready on this device")
        case .needsDownload:
            if let downloading {
                ProgressView(value: downloading) { Text("Downloading speech model…") }
            } else {
                Button("Download Speech Model") { Task { await download() } }
            }
            if let downloadError { Text(downloadError).font(.footnote).foregroundStyle(.red) }
        case .unsupportedLocale:
            Text("This language isn't supported for on-device transcription on this device. Choose another language or use a remote server.")
                .font(.footnote).foregroundStyle(.orange)
        case .unavailable(let reason):
            Text(reason).font(.footnote).foregroundStyle(.orange)
        }
    }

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
                .onSubmit { saveKey() }
            Stepper("Upload chunks: \(Int(settings.remoteTranscription.chunkMinutes)) min",
                    value: $settings.remoteTranscription.chunkMinutes, in: 1...30)
            Button("Save Key") { saveKey() }
            if let remoteMessage { Text(remoteMessage).font(.footnote).foregroundStyle(.secondary) }
        } header: {
            Text("Remote Server")
        } footer: {
            Text("Any OpenAI-compatible POST /audio/transcriptions endpoint, such as a self-hosted faster-whisper or WhisperX server. Audio is uploaded in chunks. This is separate from your AI chat provider; CLIProxyAPI usually doesn't offer transcription.")
        }
        .onAppear {
            guard !remoteKeyLoaded else { return }
            remoteKeyLoaded = true
            do { remoteKey = try model.secrets.read(account: RemoteTranscriptionProfile.keychainAccount) ?? "" }
            catch { remoteMessage = error.localizedDescription }
        }
    }

    private func saveKey() {
        do {
            let trimmed = remoteKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { try model.secrets.delete(account: RemoteTranscriptionProfile.keychainAccount) }
            else { try model.secrets.write(trimmed, account: RemoteTranscriptionProfile.keychainAccount) }
            remoteMessage = "Saved to Keychain."
        } catch {
            remoteMessage = error.localizedDescription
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
