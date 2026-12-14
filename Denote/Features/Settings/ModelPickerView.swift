import SwiftUI

/// Searchable, grouped model list for one provider. Shows the cached list immediately, refreshes in the
/// background, and always lets the user use a typed model ID (search text) even if the server can't list models.
struct ModelPickerView: View {
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss

    /// Cache key (provider id).
    let cacheKey: String
    @Binding var selection: String
    /// Fetches the model list; nil when the connection details are incomplete.
    let loader: (() async throws -> [ModelInfo])?
    var dismissOnSelect = true

    @State private var models: [ModelInfo] = []
    @State private var query = ""
    @State private var loading = false
    @State private var error: String?
    @State private var lastLoaded: Date?
    @State private var showNonChat = false

    var body: some View {
        List {
            if let error {
                Section {
                    Label(error, systemImage: "exclamationmark.triangle.fill")
                        .font(.footnote)
                        .foregroundStyle(.orange)
                    Button("Try Again", systemImage: "arrow.clockwise") { Task { await load() } }
                        .disabled(loader == nil)
                }
            }
            if !trimmedQuery.isEmpty && !models.contains(where: { $0.id == trimmedQuery }) {
                Section {
                    Button {
                        choose(trimmedQuery)
                    } label: {
                        Label("Use “\(trimmedQuery)”", systemImage: "keyboard")
                    }
                    .accessibilityIdentifier("useTypedModel")
                } footer: {
                    Text("Uses this exact model ID, even if the server doesn't list it.")
                }
            }
            if trimmedQuery.isEmpty {
                if !selection.isEmpty {
                    Section("Selected") { row(ModelInfo(id: selection, ownedBy: nil)) }
                }
                let known = Set(models.map(\.id))
                let recents = settings.recentModels.filter { id in id != selection && (known.isEmpty || known.contains(id)) }
                if !recents.isEmpty {
                    Section("Recent") {
                        ForEach(recents.prefix(5), id: \.self) { row(ModelInfo(id: $0, ownedBy: nil)) }
                    }
                }
            }
            ForEach(groups) { group in
                if group.name == ModelCatalog.nonChatFamily && trimmedQuery.isEmpty {
                    Section {
                        DisclosureGroup("\(group.name) (\(group.models.count))", isExpanded: $showNonChat) {
                            ForEach(group.models) { row($0) }
                        }
                    } footer: {
                        Text("Embedding, speech and image models can't write notes or answer questions.")
                    }
                } else {
                    Section {
                        ForEach(group.models) { row($0) }
                    } header: {
                        Text("\(group.name) · \(group.models.count)")
                    }
                }
            }
        }
        .navigationTitle("Model")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Search or type a model ID")
        .textInputAutocapitalization(.never)
        .autocorrectionDisabled()
        .onSubmit(of: .search) {
            if let exact = filteredModels.first, filteredModels.count == 1 { choose(exact.id) }
            else if !trimmedQuery.isEmpty, !models.contains(where: { $0.id == trimmedQuery }) { choose(trimmedQuery) }
        }
        .refreshable { await load() }
        .overlay {
            if models.isEmpty && !loading && trimmedQuery.isEmpty && error == nil {
                ContentUnavailableView {
                    Label(loader == nil ? "Connection Needed" : "No Models Listed", systemImage: "cpu")
                } description: {
                    Text(loader == nil
                         ? "Enter the base URL (and API key if needed) first, or type a model ID in the search field."
                         : "This server didn't list any models. Type the model ID in the search field.")
                }
            } else if models.isEmpty && loading {
                ProgressView("Loading models…")
            }
        }
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                if loading {
                    ProgressView()
                } else {
                    Button("Refresh", systemImage: "arrow.clockwise") { Task { await load() } }
                        .disabled(loader == nil)
                }
            }
        }
        .task {
            models = settings.modelCache[cacheKey] ?? []
            await load()
        }
    }

    private var trimmedQuery: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    private var filteredModels: [ModelInfo] { models.filter { ModelCatalog.matches($0, query: trimmedQuery) } }

    private var groups: [ModelCatalog.Group] { ModelCatalog.grouped(models, query: trimmedQuery) }

    private func row(_ info: ModelInfo) -> some View {
        Button {
            choose(info.id)
        } label: {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(info.id)
                        .font(.body.monospaced())
                        .foregroundStyle(.primary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                    if let owner = info.ownedBy, owner.lowercased() != info.family.lowercased() {
                        Text(owner).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 8)
                if info.id == selection {
                    Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.tint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(info.id == selection ? .isSelected : [])
        .contextMenu {
            Button("Copy Model ID", systemImage: "doc.on.doc") { UIPasteboard.general.string = info.id }
        }
    }

    private func choose(_ id: String) {
        selection = id
        settings.noteRecentModel(id)
        if dismissOnSelect { dismiss() }
    }

    private func load() async {
        guard let loader, !loading else { return }
        loading = true
        defer { loading = false }
        do {
            let fetched = try await loader()
            withAnimation { models = fetched }
            settings.modelCache[cacheKey] = fetched
            lastLoaded = Date()
            error = nil
        } catch is CancellationError {
            // View went away.
        } catch {
            let mapped = OpenAICompatibleClient.map(error)
            guard mapped != .cancelled else { return }
            self.error = models.isEmpty
                ? mapped.localizedDescription
                : "Showing the last saved list. \(mapped.localizedDescription)"
        }
    }
}

/// A compact "current model" control for Notes and Ask: tap to search and switch the default provider's model.
struct ModelSwitcherButton: View {
    @EnvironmentObject private var settings: SettingsStore
    @State private var showPicker = false

    var body: some View {
        Button {
            showPicker = true
        } label: {
            HStack(spacing: 4) {
                Image(systemName: "cpu")
                Text(label)
                    .lineLimit(1)
                    .truncationMode(.middle)
                Image(systemName: "chevron.up.chevron.down").font(.caption2)
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(.thinMaterial, in: Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Model: \(label). Change model")
        .accessibilityIdentifier("modelSwitcher")
        .sheet(isPresented: $showPicker) {
            QuickModelSheet()
        }
    }

    private var label: String {
        guard let profile = settings.defaultProfile else { return "No provider" }
        return profile.model.isEmpty ? "Choose model" : profile.model
    }
}

/// Sheet version of the picker bound to the default provider, with a provider switcher when there are several.
struct QuickModelSheet: View {
    @EnvironmentObject private var settings: SettingsStore
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            if let profile = settings.defaultProfile {
                ModelPickerView(cacheKey: profile.id.uuidString,
                                selection: Binding(get: { settings.defaultProfile?.model ?? "" },
                                                   set: { settings.setModel($0, for: profile.id) }),
                                loader: ModelLoader.loader(for: profile, secrets: model.secrets),
                                dismissOnSelect: true)
                    .id(profile.id)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } }
                        if settings.profiles.count > 1 {
                            ToolbarItem(placement: .principal) {
                                Menu {
                                    Picker("Provider", selection: Binding(get: { settings.defaultProfile?.id },
                                                                          set: { settings.defaultProfileID = $0 })) {
                                        ForEach(settings.profiles) { Text($0.name).tag(Optional($0.id)) }
                                    }
                                } label: {
                                    HStack(spacing: 4) {
                                        Text(profile.name).font(.headline)
                                        Image(systemName: "chevron.down").font(.caption.weight(.semibold))
                                    }
                                    .foregroundStyle(.primary)
                                }
                            }
                        }
                    }
            } else {
                ContentUnavailableView("No AI Provider", systemImage: "cpu",
                                       description: Text("Add a provider in Settings › AI Providers."))
                    .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Done") { dismiss() } } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

enum ModelLoader {
    /// Builds a loader from a saved profile (key read from the Keychain).
    static func loader(for profile: AIProfile, secrets: SecretStore) -> (() async throws -> [ModelInfo])? {
        guard let base = try? EndpointURL.normalize(profile.baseURL) else { return nil }
        let key = (try? secrets.read(account: profile.keychainAccount)) ?? nil
        return loader(base: base, apiKey: key)
    }

    static func loader(base: URL, apiKey: String?) -> () async throws -> [ModelInfo] {
        {
            let client = OpenAICompatibleClient(baseURL: base, apiKey: apiKey, timeout: 30, session: AISessionFactory.shared,
                                                retry: RetryPolicy(maxAttempts: 2))
            return try await client.listModelInfos()
        }
    }
}
