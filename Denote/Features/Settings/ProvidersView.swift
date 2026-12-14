import SwiftUI

struct ProvidersView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var model: AppModel
    @State private var editing: AIProfile?
    @State private var pendingDelete: AIProfile?

    var body: some View {
        List {
            Section {
                ForEach(settings.profiles) { profile in
                    Button {
                        editing = profile
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: profile.preset.symbol)
                                .foregroundStyle(.tint)
                                .frame(width: 28)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(profile.name).foregroundStyle(.primary)
                                Text(profile.model.isEmpty ? "No model selected" : profile.model)
                                    .font(.caption.monospaced())
                                    .foregroundStyle(profile.model.isEmpty ? Color.orange : Color.secondary)
                                    .lineLimit(1)
                            }
                            Spacer()
                            if profile.id == settings.defaultProfile?.id {
                                Text("Default")
                                    .font(.caption.weight(.semibold))
                                    .padding(.horizontal, 8).padding(.vertical, 3)
                                    .background(Color.accentColor.opacity(0.15), in: Capsule())
                                    .foregroundStyle(.tint)
                            }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .swipeActions {
                        Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = profile }
                        if profile.id != settings.defaultProfile?.id {
                            Button("Make Default", systemImage: "star") { settings.defaultProfileID = profile.id }.tint(.accentColor)
                        }
                    }
                    .contextMenu {
                        if profile.id != settings.defaultProfile?.id {
                            Button("Make Default", systemImage: "star") { settings.defaultProfileID = profile.id }
                        }
                        Button("Edit", systemImage: "pencil") { editing = profile }
                        Button("Delete", systemImage: "trash", role: .destructive) { pendingDelete = profile }
                    }
                }
            } footer: {
                if settings.profiles.isEmpty {
                    Text("Add the chat service that writes your notes and answers questions, such as your CLIProxyAPI server. Groq speech-to-text is set up separately under Settings › Speech-to-Text.")
                } else if settings.profiles.count > 1 {
                    Text("Notes and Ask use the default provider. Swipe or long-press to change it.")
                }
            }
            Section("Add Service") {
                ForEach(AIProfile.Preset.assistantChoices) { preset in
                    Button {
                        editing = AIProfile(name: preset.displayName, preset: preset, baseURL: preset.suggestedBaseURL, model: "")
                    } label: {
                        Label(preset.displayName, systemImage: preset.symbol)
                    }
                    .accessibilityIdentifier("addProvider-\(preset.rawValue)")
                }
            }
        }
        .navigationTitle("AI Assistant")
        .sheet(item: $editing) { profile in
            ProviderEditorView(profile: profile, isNew: !settings.profiles.contains { $0.id == profile.id })
        }
        .confirmationDialog("Delete \(pendingDelete?.name ?? "provider")?", isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
                            titleVisibility: .visible) {
            Button("Delete Provider", role: .destructive) {
                if let profile = pendingDelete {
                    try? model.secrets.delete(account: profile.keychainAccount)
                    settings.remove(profile)
                }
                pendingDelete = nil
            }
        } message: {
            Text("Its API key is removed from the Keychain. Recordings and notes are kept.")
        }
    }
}

struct ProviderEditorView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State var profile: AIProfile
    let isNew: Bool
    @State private var apiKey = ""
    @State private var keyLoaded = false
    @State private var showKey = false
    @State private var connection: ConnectionState = .idle
    @State private var chatTest: String?
    @State private var chatTestIsError = false
    @State private var testingChat = false
    @State private var useTemperature = false
    @State private var saveError: String?

    enum ConnectionState: Equatable {
        case idle
        case checking
        case connected(Int)
        case failed(String)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $profile.name)
                    TextField(profile.preset.baseURLPlaceholder, text: $profile.baseURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .textContentType(.URL)
                        .accessibilityIdentifier("baseURLField")
                    HStack {
                        Group {
                            if showKey {
                                TextField(keyPlaceholder, text: $apiKey)
                            } else {
                                SecureField(keyPlaceholder, text: $apiKey)
                            }
                        }
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .font(apiKey.isEmpty ? .body : .body.monospaced())
                        .accessibilityIdentifier("apiKeyField")
                        Button(showKey ? "Hide key" : "Show key", systemImage: showKey ? "eye.slash" : "eye") { showKey.toggle() }
                            .labelStyle(.iconOnly)
                            .foregroundStyle(.secondary)
                            .buttonStyle(.borderless)
                    }
                    if let warning = SetupHints.aiWarning(key: apiKey, baseURL: profile.baseURL) {
                        Label(warning, systemImage: "exclamationmark.triangle.fill")
                            .font(.footnote)
                            .foregroundStyle(.orange)
                    }
                    connectionRow
                } header: {
                    Text("Connection")
                } footer: {
                    Text(connectionFooter)
                }

                Section {
                    NavigationLink {
                        ModelPickerView(cacheKey: profile.id.uuidString, selection: $profile.model, loader: currentLoader)
                    } label: {
                        LabeledContent("Model") {
                            Text(profile.model.isEmpty ? "Choose…" : profile.model)
                                .font(profile.model.isEmpty ? .body : .body.monospaced())
                                .foregroundStyle(profile.model.isEmpty ? Color.accentColor : .secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                        }
                    }
                    .accessibilityIdentifier("modelPickerLink")
                    Button {
                        Task { await testChat() }
                    } label: {
                        HStack {
                            Label("Send Test Message", systemImage: "paperplane")
                            if testingChat { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(testingChat || profile.model.isEmpty || currentLoader == nil)
                    if let chatTest {
                        Text(chatTest).font(.footnote).foregroundStyle(chatTestIsError ? .red : .green)
                            .textSelection(.enabled)
                    }
                } header: {
                    Text("Model")
                } footer: {
                    Text("Search the server's models, or type any model ID. The test message uses a few tokens.")
                }

                Section {
                    Stepper("Context budget: \(profile.contextBudgetChars / 1000)k chars", value: $profile.contextBudgetChars, in: 4000...400_000, step: 4000)
                    Stepper("Timeout: \(Int(profile.timeoutSeconds)) s", value: $profile.timeoutSeconds, in: 15...600, step: 15)
                    Toggle("Stream Responses", isOn: $profile.useStreaming)
                    Toggle("Request JSON Mode", isOn: $profile.requestJSONMode)
                    Toggle("Send Temperature", isOn: $useTemperature)
                    if useTemperature {
                        Stepper(String(format: "Temperature: %.1f", profile.temperature ?? 0.2),
                                value: Binding(get: { profile.temperature ?? 0.2 }, set: { profile.temperature = $0 }), in: 0...2, step: 0.1)
                    }
                } header: {
                    Text("Advanced")
                } footer: {
                    Text("Long transcripts are split into parts within the context budget and merged; nothing is silently cut. Turn off JSON mode or temperature if your model rejects them. Plain http:// is only accepted for local network addresses.")
                }
            }
            .navigationTitle(isNew ? "Add \(profile.preset.displayName)" : profile.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .fontWeight(.semibold)
                        .disabled(profile.name.trimmingCharacters(in: .whitespaces).isEmpty || profile.baseURL.isEmpty)
                        .accessibilityIdentifier("saveProviderButton")
                }
            }
            .alert("Couldn't Save", isPresented: Binding(get: { saveError != nil }, set: { if !$0 { saveError = nil } })) {
                Button("OK") { saveError = nil }
            } message: {
                Text(saveError ?? "")
            }
            .onAppear {
                guard !keyLoaded else { return }
                keyLoaded = true
                useTemperature = profile.temperature != nil
                do { apiKey = try model.secrets.read(account: profile.keychainAccount) ?? "" }
                catch { connection = .failed(error.localizedDescription) }
            }
            // Re-check the connection whenever the URL or key changes (debounced).
            .task(id: ConnectionKey(url: profile.baseURL, key: apiKey)) {
                try? await Task.sleep(nanoseconds: 700_000_000)
                guard !Task.isCancelled else { return }
                await checkConnection()
            }
        }
    }

    private struct ConnectionKey: Equatable { var url: String; var key: String }

    private var keyPlaceholder: String { profile.preset.requiresKey ? "API key" : "API key (optional)" }

    @ViewBuilder
    private var connectionRow: some View {
        switch connection {
        case .idle:
            EmptyView()
        case .checking:
            LabeledContent("Status") { HStack(spacing: 6) { ProgressView(); Text("Checking…") } }
        case .connected(let count):
            LabeledContent("Status") {
                Label(count == 0 ? "Connected" : "Connected · \(count) models", systemImage: "checkmark.circle.fill")
                    .foregroundStyle(.green)
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label("Can't connect", systemImage: "xmark.octagon.fill").foregroundStyle(.red).font(.subheadline.weight(.semibold))
                Text(message).font(.footnote).foregroundStyle(.secondary).textSelection(.enabled)
                Button("Retry", systemImage: "arrow.clockwise") { Task { await checkConnection() } }
                    .font(.footnote)
                    .buttonStyle(.borderless)
            }
        }
    }

    private var connectionFooter: String {
        switch profile.preset {
        case .cliProxyAPI: return "Your CLIProxyAPI address, e.g. https://proxy.your-tailnet.ts.net (/v1 is added for you), and one of the api-keys from its config. Not your Groq key."
        case .groq: return "Create a free key at console.groq.com/keys. Good chat models include llama-3.3-70b-versatile and openai/gpt-oss-120b."
        case .openRouter: return "Create a key at openrouter.ai/keys."
        case .ollama: return "Your Mac or server running Ollama, e.g. http://192.168.1.20:11434/v1."
        case .custom: return "Any server that implements the OpenAI /v1/models and /v1/chat/completions APIs."
        }
    }

    /// Loader using the unsaved values in this form.
    private var currentLoader: (() async throws -> [ModelInfo])? {
        guard let base = try? EndpointURL.normalize(SetupHints.normalizedServerAddress(profile.baseURL)) else { return nil }
        let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        return ModelLoader.loader(base: base, apiKey: key.isEmpty ? nil : key)
    }

    private func checkConnection() async {
        guard !profile.baseURL.trimmingCharacters(in: .whitespaces).isEmpty else { connection = .idle; return }
        let base: URL
        do { base = try EndpointURL.normalize(SetupHints.normalizedServerAddress(profile.baseURL)) } catch {
            connection = .failed(error.localizedDescription)
            return
        }
        connection = .checking
        do {
            let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let models = try await ModelLoader.loader(base: base, apiKey: key.isEmpty ? nil : key)()
            guard !Task.isCancelled else { return }
            settings.modelCache[profile.id.uuidString] = models
            connection = .connected(models.count)
            // Pick a sensible model automatically the first time.
            if profile.model.isEmpty, let suggestion = Self.suggestedModel(from: models, recents: settings.recentModels) {
                profile.model = suggestion
            }
        } catch is CancellationError {
            return
        } catch {
            let mapped = OpenAICompatibleClient.map(error)
            guard mapped != .cancelled, !Task.isCancelled else { return }
            connection = .failed(Redactor.redact(mapped.localizedDescription, secret: apiKey))
        }
    }

    static func suggestedModel(from models: [ModelInfo], recents: [String]) -> String? {
        let ids = Set(models.map(\.id))
        if let recent = recents.first(where: { ids.contains($0) }) { return recent }
        let chat = models.filter(\.isChatCapable)
        let preferences = ["claude-sonnet", "gpt-5", "gemini-2.5-pro", "gpt-4.1", "gpt-4o", "llama-3.3-70b", "gpt-oss-120b"]
        for preference in preferences {
            if let match = chat.filter({ $0.id.lowercased().contains(preference) }).max(by: { $0.id < $1.id }) { return match.id }
        }
        return chat.count == 1 ? chat[0].id : nil
    }

    private func testChat() async {
        testingChat = true
        chatTest = nil
        defer { testingChat = false }
        do {
            let base = try EndpointURL.normalize(SetupHints.normalizedServerAddress(profile.baseURL))
            let key = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            let client = OpenAICompatibleClient(baseURL: base, apiKey: key.isEmpty ? nil : key,
                                                timeout: min(profile.timeoutSeconds, 60), session: AISessionFactory.shared)
            let started = Date()
            let reply = try await client.complete(model: profile.model,
                                                  messages: [ChatMessagePayload(role: "user", content: "Reply with the single word: ok")],
                                                  temperature: useTemperature ? profile.temperature : nil)
            let elapsed = Date().timeIntervalSince(started)
            chatTest = String(format: "Replied in %.1f s: ", elapsed) + String(reply.trimmingCharacters(in: .whitespacesAndNewlines).prefix(80))
            chatTestIsError = false
        } catch {
            chatTest = Redactor.redact(OpenAICompatibleClient.map(error).localizedDescription, secret: apiKey)
            chatTestIsError = true
        }
    }

    private func save() {
        profile.baseURL = SetupHints.normalizedServerAddress(profile.baseURL)
        do {
            _ = try EndpointURL.normalize(profile.baseURL)
        } catch {
            saveError = error.localizedDescription
            return
        }
        if !useTemperature { profile.temperature = nil }
        do {
            let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { try model.secrets.delete(account: profile.keychainAccount) }
            else { try model.secrets.write(trimmed, account: profile.keychainAccount) }
        } catch {
            // Never fall back to plaintext storage.
            saveError = error.localizedDescription
            return
        }
        profile.name = profile.name.trimmingCharacters(in: .whitespacesAndNewlines)
        profile.model = profile.model.trimmingCharacters(in: .whitespacesAndNewlines)
        if !profile.model.isEmpty { settings.noteRecentModel(profile.model) }
        settings.upsert(profile)
        dismiss()
    }
}

struct TemplatesView: View {
    @EnvironmentObject private var settings: SettingsStore
    @State private var editing: NoteTemplate?

    var body: some View {
        List {
            Section("Default") {
                Picker("Default template", selection: $settings.defaultTemplateID) {
                    ForEach(settings.allTemplates) { Text($0.name).tag($0.id) }
                }
            }
            Section("Built-in") {
                ForEach(NoteTemplate.builtIn) { t in
                    VStack(alignment: .leading) {
                        Text(t.name)
                        Text(t.focus).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section("Custom") {
                ForEach(settings.customTemplates) { t in
                    Button { editing = t } label: {
                        VStack(alignment: .leading) {
                            Text(t.name).foregroundStyle(.primary)
                            Text(t.focus).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                }
                .onDelete { settings.customTemplates.remove(atOffsets: $0) }
                Button("Add Template", systemImage: "plus") {
                    editing = NoteTemplate(id: "custom-\(UUID().uuidString)", name: "", focus: "", isBuiltIn: false)
                }
            }
        }
        .navigationTitle("Note Templates")
        .sheet(item: $editing) { template in
            TemplateEditor(template: template) { updated in
                if let index = settings.customTemplates.firstIndex(where: { $0.id == updated.id }) {
                    settings.customTemplates[index] = updated
                } else {
                    settings.customTemplates.append(updated)
                }
            }
        }
    }
}

struct TemplateEditor: View {
    @Environment(\.dismiss) private var dismiss
    @State var template: NoteTemplate
    let onSave: (NoteTemplate) -> Void

    var body: some View {
        NavigationStack {
            Form {
                TextField("Name", text: $template.name)
                Section {
                    TextEditor(text: $template.focus).frame(minHeight: 160)
                } header: {
                    Text("Instructions")
                } footer: {
                    Text("Describe what the notes should focus on. The output format and the rule to use only the transcript are always applied.")
                }
            }
            .navigationTitle("Template")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { onSave(template); dismiss() }
                        .disabled(template.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
