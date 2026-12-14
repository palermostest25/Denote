import SwiftUI

struct ProvidersView: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var model: AppModel
    @State private var editing: AIProfile?

    var body: some View {
        List {
            Section {
                ForEach(settings.profiles) { profile in
                    Button {
                        editing = profile
                    } label: {
                        HStack {
                            VStack(alignment: .leading) {
                                Text(profile.name).foregroundStyle(.primary)
                                Text(profile.model.isEmpty ? "No model selected" : profile.model)
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if profile.id == settings.defaultProfile?.id {
                                Text("Default").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .swipeActions {
                        Button("Delete", role: .destructive) {
                            try? model.secrets.delete(account: profile.keychainAccount)
                            settings.remove(profile)
                        }
                        if profile.id != settings.defaultProfile?.id {
                            Button("Make Default") { settings.defaultProfileID = profile.id }.tint(.accentColor)
                        }
                    }
                }
            } footer: {
                if settings.profiles.isEmpty {
                    Text("Add an OpenAI-compatible endpoint such as your CLIProxyAPI. Denote doesn't include or require any paid AI service.")
                }
            }
            Section {
                ForEach(AIProfile.Preset.allCases) { preset in
                    Button("Add \(preset.displayName)", systemImage: "plus.circle") {
                        editing = AIProfile(name: preset.displayName, preset: preset, baseURL: preset.suggestedBaseURL, model: "")
                    }
                    .accessibilityIdentifier("addProvider-\(preset.rawValue)")
                }
            }
        }
        .navigationTitle("AI Providers")
        .sheet(item: $editing) { profile in
            ProviderEditorView(profile: profile, isNew: !settings.profiles.contains { $0.id == profile.id })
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
    @State private var models: [String] = []
    @State private var status: String?
    @State private var statusIsError = false
    @State private var testing = false
    @State private var useTemperature = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Provider") {
                    TextField("Name", text: $profile.name)
                    TextField(profile.preset.baseURLPlaceholder, text: $profile.baseURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("baseURLField")
                    SecureField(profile.preset.requiresKey ? "API key" : "API key (optional)", text: $apiKey)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }
                Section {
                    TextField("Model ID", text: $profile.model)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("modelField")
                    if !models.isEmpty {
                        Picker("Available models", selection: $profile.model) {
                            if !models.contains(profile.model) { Text(profile.model.isEmpty ? "Choose…" : profile.model).tag(profile.model) }
                            ForEach(models, id: \.self) { Text($0).tag($0) }
                        }
                    }
                    Button("Load Models", systemImage: "arrow.down.circle") { Task { await loadModels() } }
                        .disabled(testing)
                } header: {
                    Text("Model")
                } footer: {
                    Text("If the endpoint doesn't list models, type the model ID exactly as your provider expects it.")
                }
                Section {
                    Button("Test Connection") { Task { await loadModels() } }
                        .disabled(testing)
                    Button("Send Test Message (uses tokens)") { Task { await testChat() } }
                        .disabled(testing || profile.model.isEmpty)
                    if testing { ProgressView() }
                    if let status {
                        Text(status).font(.footnote).foregroundStyle(statusIsError ? .red : .green)
                    }
                }
                Section {
                    Stepper("Context budget: \(profile.contextBudgetChars / 1000)k chars", value: $profile.contextBudgetChars, in: 4000...400_000, step: 4000)
                    Stepper("Timeout: \(Int(profile.timeoutSeconds)) s", value: $profile.timeoutSeconds, in: 15...600, step: 15)
                    Toggle("Stream chat responses", isOn: $profile.useStreaming)
                    Toggle("Request JSON mode", isOn: $profile.requestJSONMode)
                    Toggle("Send temperature", isOn: $useTemperature)
                    if useTemperature {
                        Stepper(String(format: "Temperature: %.1f", profile.temperature ?? 0.2),
                                value: Binding(get: { profile.temperature ?? 0.2 }, set: { profile.temperature = $0 }), in: 0...2, step: 0.1)
                    }
                } header: {
                    Text("Advanced")
                } footer: {
                    Text("Long transcripts are split into parts within the context budget and merged; nothing is silently cut. Turn off JSON mode or temperature if your model rejects them.")
                }
                Section {
                    Text("Use HTTPS where possible (for example a Tailscale HTTPS name). Plain http:// is only accepted for local network addresses.")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .navigationTitle(isNew ? "Add Provider" : "Edit Provider")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }
                        .disabled(profile.name.isEmpty || profile.baseURL.isEmpty)
                        .accessibilityIdentifier("saveProviderButton")
                }
            }
            .onAppear {
                guard !keyLoaded else { return }
                keyLoaded = true
                useTemperature = profile.temperature != nil
                do { apiKey = try model.secrets.read(account: profile.keychainAccount) ?? "" }
                catch { setStatus(error.localizedDescription, error: true) }
            }
        }
    }

    private func setStatus(_ text: String, error: Bool) {
        status = Redactor.redact(text, secret: apiKey)
        statusIsError = error
    }

    private func makeClient() throws -> OpenAICompatibleClient {
        let base = try EndpointURL.normalize(profile.baseURL)
        return OpenAICompatibleClient(baseURL: base, apiKey: apiKey, timeout: min(profile.timeoutSeconds, 60), session: AISessionFactory.shared)
    }

    private func loadModels() async {
        testing = true
        defer { testing = false }
        do {
            let client = try makeClient()
            models = try await client.listModels()
            setStatus(models.isEmpty ? "Connected, but the endpoint listed no models. Enter a model ID manually."
                                     : "Connected. \(models.count) model\(models.count == 1 ? "" : "s") available.", error: false)
        } catch {
            setStatus(error.localizedDescription, error: true)
        }
    }

    private func testChat() async {
        testing = true
        defer { testing = false }
        do {
            let reply = try await makeClient().complete(model: profile.model,
                                                       messages: [ChatMessagePayload(role: "user", content: "Reply with the single word: ok")],
                                                       temperature: useTemperature ? profile.temperature : nil)
            setStatus("Model replied: \(reply.prefix(80))", error: false)
        } catch {
            setStatus(error.localizedDescription, error: true)
        }
    }

    private func save() {
        do {
            _ = try EndpointURL.normalize(profile.baseURL)
        } catch {
            setStatus(error.localizedDescription, error: true)
            return
        }
        if !useTemperature { profile.temperature = nil }
        do {
            let trimmed = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if trimmed.isEmpty { try model.secrets.delete(account: profile.keychainAccount) }
            else { try model.secrets.write(trimmed, account: profile.keychainAccount) }
        } catch {
            // Never fall back to plaintext storage.
            setStatus(error.localizedDescription, error: true)
            return
        }
        profile.model = profile.model.trimmingCharacters(in: .whitespacesAndNewlines)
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
