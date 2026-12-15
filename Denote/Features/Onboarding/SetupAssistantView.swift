import SwiftUI

enum SetupStep: Int, CaseIterable, Identifiable, Comparable {
    case welcome, speech, assistant, automation, done
    var id: Int { rawValue }
    static func < (lhs: SetupStep, rhs: SetupStep) -> Bool { lhs.rawValue < rhs.rawValue }
}

/// Guided setup. Speech-to-text (Groq or on-device) and the AI assistant (CLIProxyAPI or similar) are
/// separate steps with separate keys, so they can't be confused. Runs at first launch and from Settings.
struct SetupAssistantView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL

    let isOnboarding: Bool
    @State private var step: SetupStep
    @State private var loaded = false

    // Speech-to-text
    @State private var speechChoice: TranscriptionEngineKind = .groq
    @State private var groqKey = ""
    @State private var speechTest: TestState = .idle

    // AI assistant
    @State private var provider = AIProfile(name: "CLIProxyAPI", preset: .cliProxyAPI, baseURL: "", model: "")
    @State private var aiKey = ""
    @State private var connection: ProviderEditorView.ConnectionState = .idle
    @State private var aiSaved = false
    @State private var showAIKey = false

    // Automation
    @State private var autoNotes = true
    @State private var autoSpeakers = true
    @State private var queuedMessage: String?
    @State private var errorMessage: String?

    enum TestState: Equatable {
        case idle, running, passed(String), failed(String)
    }

    init(isOnboarding: Bool, start: SetupStep = .welcome) {
        self.isOnboarding = isOnboarding
        _step = State(initialValue: start)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 24) {
                    if step != .welcome && step != .done { progress }
                    switch step {
                    case .welcome: welcome
                    case .speech: speech
                    case .assistant: assistant
                    case .automation: automation
                    case .done: done
                    }
                }
                .padding(.horizontal, 20)
                .padding(.vertical, 12)
                .frame(maxWidth: 620)
                .frame(maxWidth: .infinity)
            }
            .scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom) { footer }
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if step > .welcome && step < .done {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Back", systemImage: "chevron.left") { go(SetupStep(rawValue: step.rawValue - 1) ?? .welcome) }
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if step != .done {
                        Button(isOnboarding ? "Skip" : "Close") { finish() }
                            .accessibilityIdentifier("skipOnboarding")
                    }
                }
            }
            .alert("Couldn’t Save", isPresented: Binding(get: { errorMessage != nil }, set: { if !$0 { errorMessage = nil } })) {
                Button("OK") { errorMessage = nil }
            } message: {
                Text(errorMessage ?? "")
            }
        }
        .interactiveDismissDisabled(isOnboarding)
        .onAppear(perform: load)
    }

    // MARK: Layout pieces

    private var progress: some View {
        let index = step.rawValue
        return VStack(alignment: .leading, spacing: 8) {
            Text("Step \(index) of 3").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack(spacing: 6) {
                ForEach(1...3, id: \.self) { i in
                    Capsule()
                        .fill(i <= index ? Color.accentColor : Color(.tertiarySystemFill))
                        .frame(height: 4)
                }
            }
        }
    }

    private var footer: some View {
        VStack(spacing: 10) {
            Button(action: primaryAction) {
                Text(primaryTitle)
                    .font(.headline)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 6)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .disabled(!primaryEnabled)
            .accessibilityIdentifier(step == .done ? "finishOnboarding" : "setupContinue")
            if let secondary = secondaryTitle {
                Button(secondary, action: secondaryAction)
                    .font(.subheadline)
            }
        }
        .padding(.horizontal, 20)
        .padding(.top, 12)
        .padding(.bottom, 8)
        .frame(maxWidth: 620)
        .frame(maxWidth: .infinity)
        .background(.bar)
    }

    private func header(_ symbol: String, _ tint: Color, _ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Image(systemName: symbol)
                .font(.system(size: 30, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 56, height: 56)
                .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 14))
                .accessibilityHidden(true)
            Text(title).font(.largeTitle.bold())
            Text(subtitle).font(.body).foregroundStyle(.secondary)
        }
    }

    private func card<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 12, content: content)
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    private func note(_ text: String, symbol: String = "info.circle.fill", tint: Color = .secondary) -> some View {
        Label {
            Text(text).font(.footnote)
        } icon: {
            Image(systemName: symbol).foregroundStyle(tint)
        }
        .foregroundStyle(tint == .secondary ? HierarchicalShapeStyle.secondary : HierarchicalShapeStyle.primary)
    }

    // MARK: Welcome

    private var welcome: some View {
        VStack(alignment: .leading, spacing: 24) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: "waveform")
                    .font(.system(size: 54, weight: .light))
                    .foregroundStyle(.tint)
                    .padding(.top, 24)
                    .accessibilityHidden(true)
                Text("Welcome to Denote").font(.largeTitle.bold())
                Text("Record anything. Get a transcript, notes and answers.").font(.title3).foregroundStyle(.secondary)
            }
            Text("Setup takes about two minutes and connects two separate things:")
                .font(.body)
            pillar(number: 1, symbol: "waveform", tint: .orange, title: "Speech-to-Text",
                   text: "Turns your audio into words. Recommended: Groq — free, fast and accurate.")
            pillar(number: 2, symbol: "sparkles", tint: .purple, title: "AI Assistant",
                   text: "Writes notes and answers your questions. Uses your CLIProxyAPI server.")
            note("Groq and CLIProxyAPI are different services with different keys. Each gets its own step.",
                 symbol: "exclamationmark.circle.fill", tint: .orange)
            note("Recordings stay on this iPhone. No account, no subscription.", symbol: "lock.fill")
        }
    }

    private func pillar(number: Int, symbol: String, tint: Color, title: String, text: String) -> some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: symbol)
                .font(.title2.weight(.semibold))
                .foregroundStyle(tint)
                .frame(width: 48, height: 48)
                .background(tint.opacity(0.15), in: RoundedRectangle(cornerRadius: 12))
            VStack(alignment: .leading, spacing: 4) {
                Text("\(number). \(title)").font(.headline)
                Text(text).font(.subheadline).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
    }

    // MARK: Speech-to-text

    private var speech: some View {
        VStack(alignment: .leading, spacing: 20) {
            header("waveform", .orange, "Speech-to-Text",
                   "Turns your recordings into text. This isn’t the AI chat — that’s the next step.")
            VStack(spacing: 10) {
                choice(.groq, title: "Groq", badge: "Recommended",
                       text: "Fast and very accurate, even for long recordings. Needs a free Groq key. Audio is sent to Groq only to transcribe it.")
                choice(.appleOnDevice, title: "On This iPhone", badge: nil,
                       text: "Private and offline, using Apple’s speech model. Less accurate, and not available for every language.")
            }
            if speechChoice == .groq {
                card {
                    Text("Get your free Groq key").font(.headline)
                    stepLine(1) {
                        Button("Open console.groq.com/keys", systemImage: "arrow.up.right.square") { openURL(GroqDefaults.consoleURL) }
                    }
                    stepLine(2) { Text("Sign in, tap **Create API Key** and copy it.") }
                    stepLine(3) { Text("Paste it here:") }
                    keyField("gsk_…", text: $groqKey, identifier: "setupGroqKey")
                    if let warning = SetupHints.groqKeyWarning(groqKey) {
                        note(warning, symbol: "exclamationmark.triangle.fill", tint: .orange)
                    }
                    speechTestRow
                }
                note("Uses Whisper Large v3 Turbo — the best balance of speed and accuracy. You can switch to Large v3 in Settings for difficult audio.")
            } else {
                card {
                    Text("Check that it works").font(.headline)
                    Text("Denote speaks a test sentence and transcribes it. The first time, iOS may download the speech model.")
                        .font(.subheadline).foregroundStyle(.secondary)
                    speechTestRow
                    Button("Run Test", systemImage: "play.circle") { Task { await runSpeechTest() } }
                        .disabled(speechTest == .running)
                }
                if case .failed = speechTest {
                    note("On-device transcription isn’t working on this iPhone. Choose Groq above instead — it’s free.",
                         symbol: "lightbulb.fill", tint: .orange)
                }
            }
        }
        .task(id: groqKey) {
            guard speechChoice == .groq, loaded else { return }
            storeGroqKey()
            guard SetupHints.looksLikeGroqKey(groqKey) else { speechTest = .idle; return }
            try? await Task.sleep(nanoseconds: 800_000_000)
            guard !Task.isCancelled else { return }
            await runSpeechTest()
        }
    }

    private func choice(_ kind: TranscriptionEngineKind, title: String, badge: String?, text: String) -> some View {
        let selected = speechChoice == kind
        return Button {
            withAnimation(.snappy) { speechChoice = kind; speechTest = .idle }
            if kind == .groq && SetupHints.looksLikeGroqKey(groqKey) { Task { await runSpeechTest() } }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    .font(.title2)
                    .foregroundStyle(selected ? Color.accentColor : Color.secondary)
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(title).font(.headline).foregroundStyle(.primary)
                        if let badge {
                            Text(badge)
                                .font(.caption2.weight(.bold))
                                .padding(.horizontal, 7).padding(.vertical, 2)
                                .background(Color.green.opacity(0.18), in: Capsule())
                                .foregroundStyle(.green)
                        }
                    }
                    Text(text).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            .padding(14)
            .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16))
            .overlay(RoundedRectangle(cornerRadius: 16).strokeBorder(selected ? Color.accentColor : .clear, lineWidth: 2))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityIdentifier("setupEngine-\(kind.rawValue)")
    }

    private func stepLine<Content: View>(_ number: Int, @ViewBuilder _ content: () -> Content) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(number)")
                .font(.caption.weight(.bold))
                .frame(width: 22, height: 22)
                .background(Color.accentColor.opacity(0.15), in: Circle())
                .foregroundStyle(.tint)
            content().font(.subheadline)
        }
    }

    private func keyField(_ placeholder: String, text: Binding<String>, identifier: String, reveal: Binding<Bool>? = nil) -> some View {
        HStack(spacing: 8) {
            Group {
                if reveal?.wrappedValue == true {
                    TextField(placeholder, text: text)
                } else {
                    SecureField(placeholder, text: text)
                }
            }
            .textInputAutocapitalization(.never)
            .autocorrectionDisabled()
            .font(.body.monospaced())
            .padding(10)
            .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
            .accessibilityIdentifier(identifier)
            if let reveal {
                Button(reveal.wrappedValue ? "Hide" : "Show", systemImage: reveal.wrappedValue ? "eye.slash" : "eye") { reveal.wrappedValue.toggle() }
                    .labelStyle(.iconOnly)
                    .buttonStyle(.borderless)
            }
            Button("Paste", systemImage: "doc.on.clipboard") {
                if let value = UIPasteboard.general.string { text.wrappedValue = SetupHints.trimmed(value) }
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.bordered)
            .accessibilityLabel("Paste")
        }
    }

    @ViewBuilder
    private var speechTestRow: some View {
        switch speechTest {
        case .idle:
            EmptyView()
        case .running:
            HStack(spacing: 8) { ProgressView(); Text("Testing transcription…").font(.subheadline).foregroundStyle(.secondary) }
        case .passed(let heard):
            VStack(alignment: .leading, spacing: 4) {
                Label("Working", systemImage: "checkmark.circle.fill").font(.subheadline.weight(.semibold)).foregroundStyle(.green)
                Text("Heard: “\(heard)”").font(.footnote).foregroundStyle(.secondary).lineLimit(3)
            }
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label("Not working yet", systemImage: "xmark.octagon.fill").font(.subheadline.weight(.semibold)).foregroundStyle(.red)
                Text(message).font(.footnote).textSelection(.enabled)
                HStack {
                    Button("Try Again", systemImage: "arrow.clockwise") { Task { await runSpeechTest() } }
                    Button("Copy Error", systemImage: "doc.on.doc") { UIPasteboard.general.string = message }
                }
                .font(.footnote)
                .buttonStyle(.bordered)
            }
        }
    }

    // MARK: AI assistant

    private var assistant: some View {
        VStack(alignment: .leading, spacing: 20) {
            header("sparkles", .purple, "AI Assistant",
                   "Writes notes and answers questions about your recordings. It only ever receives transcript text — never audio.")
            card {
                HStack {
                    Text("Service").font(.subheadline.weight(.semibold))
                    Spacer()
                    Menu {
                        ForEach(AIProfile.Preset.assistantChoices) { preset in
                            Button(preset.displayName, systemImage: preset.symbol) { choosePreset(preset) }
                        }
                    } label: {
                        Label(provider.preset.displayName, systemImage: provider.preset.symbol)
                    }
                    .accessibilityIdentifier("setupProviderMenu")
                }
                Divider()
                VStack(alignment: .leading, spacing: 6) {
                    Text("Server address").font(.subheadline.weight(.semibold))
                    TextField(provider.preset.baseURLPlaceholder, text: $provider.baseURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .padding(10)
                        .background(Color(.tertiarySystemFill), in: RoundedRectangle(cornerRadius: 10))
                        .accessibilityIdentifier("setupBaseURL")
                    Text(addressHelp).font(.caption).foregroundStyle(.secondary)
                }
                VStack(alignment: .leading, spacing: 6) {
                    Text(provider.preset.requiresKey ? "API key" : "API key (optional)").font(.subheadline.weight(.semibold))
                    keyField("API key", text: $aiKey, identifier: "setupAIKey", reveal: $showAIKey)
                    Text(keyHelp).font(.caption).foregroundStyle(.secondary)
                }
                if let warning = SetupHints.aiWarning(key: aiKey, baseURL: provider.baseURL) {
                    note(warning, symbol: "exclamationmark.triangle.fill", tint: .orange)
                }
                connectionStatus
                if case .connected = connection {
                    Divider()
                    NavigationLink {
                        ModelPickerView(cacheKey: provider.id.uuidString, selection: $provider.model, loader: assistantLoader)
                    } label: {
                        HStack {
                            Text("Model").font(.subheadline.weight(.semibold)).foregroundStyle(.primary)
                            Spacer()
                            Text(provider.model.isEmpty ? "Choose…" : provider.model)
                                .font(.subheadline.monospaced())
                                .foregroundStyle(provider.model.isEmpty ? Color.accentColor : .secondary)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Image(systemName: "chevron.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
                        }
                    }
                    .accessibilityIdentifier("setupModelLink")
                    if !provider.model.isEmpty {
                        Text("Picked automatically — tap to change. You can also switch models from the Notes and Ask screens.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .task(id: "\(provider.baseURL)|\(aiKey)") {
            guard loaded else { return }
            try? await Task.sleep(nanoseconds: 700_000_000)
            guard !Task.isCancelled else { return }
            await checkConnection()
        }
    }

    private var addressHelp: String {
        switch provider.preset {
        case .cliProxyAPI: return "Where your CLIProxyAPI runs, e.g. https://proxy.your-tailnet.ts.net — /v1 is added for you."
        case .ollama: return "Your computer running Ollama, e.g. http://192.168.1.20:11434."
        case .openRouter: return "Already filled in."
        default: return "Any OpenAI-compatible server address."
        }
    }

    private var keyHelp: String {
        switch provider.preset {
        case .cliProxyAPI: return "One of the api-keys from your CLIProxyAPI config file. Not your Groq key."
        case .openRouter: return "From openrouter.ai/keys."
        case .ollama: return "Usually not needed."
        default: return "Stored securely in the iOS Keychain."
        }
    }

    @ViewBuilder
    private var connectionStatus: some View {
        switch connection {
        case .idle:
            EmptyView()
        case .checking:
            HStack(spacing: 8) { ProgressView(); Text("Connecting…").font(.subheadline).foregroundStyle(.secondary) }
        case .connected(let count):
            Label(count == 0 ? "Connected" : "Connected · \(count) models available", systemImage: "checkmark.circle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.green)
        case .failed(let message):
            VStack(alignment: .leading, spacing: 6) {
                Label("Can’t connect", systemImage: "xmark.octagon.fill").font(.subheadline.weight(.semibold)).foregroundStyle(.red)
                Text(message).font(.footnote).textSelection(.enabled)
                Button("Try Again", systemImage: "arrow.clockwise") { Task { await checkConnection() } }
                    .font(.footnote)
                    .buttonStyle(.bordered)
            }
        }
    }

    // MARK: Automation

    private var automation: some View {
        VStack(alignment: .leading, spacing: 20) {
            header("bolt.badge.automatic", .blue, "Make It Automatic", "Choose what happens when you stop recording.")
            card {
                Toggle(isOn: $settings.autoTranscribe) {
                    toggleLabel("Transcribe automatically", "Starts as soon as you stop recording.")
                }
                if settings.isAIReady {
                    Divider()
                    Toggle(isOn: $autoNotes) {
                        toggleLabel("Create notes automatically",
                                    "After transcription, the transcript is sent to \(settings.defaultProfile?.name ?? "your AI assistant") for a summary, key points and action items. The title is filled in for you.")
                    }
                    .accessibilityIdentifier("setupAutoNotes")
                    if autoNotes {
                        Picker("Note style", selection: $settings.defaultTemplateID) {
                            ForEach(settings.allTemplates) { Text($0.name).tag($0.id) }
                        }
                        .pickerStyle(.menu)
                    }
                    Divider()
                    Toggle(isOn: $autoSpeakers) {
                        toggleLabel("Identify speakers automatically",
                                    "Labels who said what (Speaker 1, Speaker 2, or names when they’re mentioned). Rename them any time.")
                    }
                    .accessibilityIdentifier("setupAutoSpeakers")
                }
                if speechChoice == .appleOnDevice && SetupHints.looksLikeGroqKey(groqKey) {
                    Divider()
                    Toggle(isOn: $settings.cloudFallback) {
                        toggleLabel("Use Groq if on-device fails", "Uploads the audio to Groq only when on-device transcription doesn’t work.")
                    }
                }
                if settings.isAIReady {
                    Divider()
                    Toggle(isOn: $settings.speakAnswers) {
                        toggleLabel("Read answers aloud", "When you ask a question by voice, the answer is spoken back.")
                    }
                }
            }
            if !settings.isAIReady {
                note("Connect an AI assistant to create notes automatically and ask questions. You can do it later in Settings.",
                     symbol: "sparkles")
            }
        }
    }

    private func toggleLabel(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.body.weight(.medium))
            Text(detail).font(.footnote).foregroundStyle(.secondary)
        }
    }

    // MARK: Done

    private var done: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 10) {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: 54))
                    .foregroundStyle(.green)
                    .padding(.top, 24)
                Text("You’re All Set").font(.largeTitle.bold())
            }
            card {
                summaryRow("waveform", .orange, "Speech-to-Text", speechSummary, ok: true)
                Divider()
                summaryRow("sparkles", .purple, "AI Assistant", aiSummary, ok: settings.isAIReady)
                Divider()
                summaryRow("bolt.fill", .blue, "Automatic", automationSummary, ok: true)
            }
            let failed = model.failedTranscriptions().count
            let missing = settings.isAIReady ? model.recordingsMissingNotes().count : 0
            if failed > 0 || missing > 0 || queuedMessage != nil {
                card {
                    Text("Catch up").font(.headline)
                    if failed > 0 {
                        Button("Transcribe \(failed) earlier recording\(failed == 1 ? "" : "s") again", systemImage: "arrow.clockwise") {
                            let count = model.retryFailedTranscriptions()
                            queuedMessage = "Queued \(count) recording\(count == 1 ? "" : "s") for transcription."
                        }
                    }
                    if missing > 0 {
                        Button("Create notes for \(missing) transcribed recording\(missing == 1 ? "" : "s")", systemImage: "sparkles") {
                            let items = model.recordingsMissingNotes()
                            for recording in items { model.queue.enqueueNotes(for: recording, templateID: nil, profileID: nil) }
                            queuedMessage = "Creating notes for \(items.count) recording\(items.count == 1 ? "" : "s")."
                        }
                    }
                    if let queuedMessage {
                        Label(queuedMessage, systemImage: "checkmark.circle.fill").font(.footnote).foregroundStyle(.green)
                    }
                }
            }
            card {
                Text("Tips").font(.headline)
                tip("mic.fill", "Tap the microphone in **Ask** to ask a question out loud.")
                tip("lock.iphone", "While recording, the timer and controls appear on the Lock Screen and in the Dynamic Island.")
                tip("button.horizontal.top.press", "Add **Denote Record** to Control Center or the Action button to start recording in one press.")
            }
        }
    }

    private func summaryRow(_ symbol: String, _ tint: Color, _ title: String, _ value: String, ok: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: symbol).foregroundStyle(tint).frame(width: 26)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline.weight(.semibold))
                Text(value).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
            }
            Spacer()
            Image(systemName: ok ? "checkmark.circle.fill" : "minus.circle")
                .foregroundStyle(ok ? Color.green : Color.secondary)
        }
    }

    private func tip(_ symbol: String, _ text: LocalizedStringKey) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol).foregroundStyle(.tint).frame(width: 26)
            Text(text).font(.subheadline)
        }
    }

    private var speechSummary: String {
        settings.transcriptionEngine == .groq ? "Groq · Whisper Large v3 Turbo" : settings.transcriptionEngine.displayName
    }

    private var aiSummary: String {
        guard settings.isAIReady, let profile = settings.defaultProfile else { return "Not set up — add it any time in Settings." }
        return "\(profile.name) · \(profile.model)"
    }

    private var automationSummary: String {
        var parts: [String] = []
        parts.append(settings.autoTranscribe ? "Transcribe on stop" : "Transcribe manually")
        if settings.isAIReady {
            parts.append(settings.autoSummarize ? "notes created automatically" : "notes on request")
            if settings.autoDetectSpeakers { parts.append("speakers identified") }
        }
        return parts.joined(separator: ", ")
    }

    // MARK: Navigation

    private var primaryTitle: String {
        switch step {
        case .welcome: return "Set Up Denote"
        case .speech: return "Continue"
        case .assistant: return "Continue"
        case .automation: return "Continue"
        case .done: return isOnboarding ? "Start Using Denote" : "Done"
        }
    }

    private var primaryEnabled: Bool {
        switch step {
        case .speech:
            return speechChoice == .appleOnDevice || !SetupHints.trimmed(groqKey).isEmpty
        case .assistant:
            if case .connected = connection { return !SetupHints.trimmed(provider.model).isEmpty }
            return false
        default:
            return true
        }
    }

    private var secondaryTitle: String? {
        switch step {
        case .welcome: return isOnboarding ? "Skip — I’ll set up later" : nil
        case .assistant: return "Skip — set up the AI assistant later"
        default: return nil
        }
    }

    private func primaryAction() {
        switch step {
        case .welcome:
            go(.speech)
        case .speech:
            storeGroqKey()
            settings.transcriptionEngine = speechChoice
            if speechChoice == .groq { settings.cloudFallback = false }
            go(.assistant)
        case .assistant:
            if saveAssistant() { go(.automation) }
        case .automation:
            settings.autoSummarize = settings.isAIReady && autoNotes
            settings.autoDetectSpeakers = settings.isAIReady && autoSpeakers
            go(.done)
        case .done:
            finish()
        }
    }

    private func secondaryAction() {
        switch step {
        case .welcome: finish()
        case .assistant: go(.automation)
        default: break
        }
    }

    private func go(_ next: SetupStep) {
        withAnimation(.snappy) { step = next }
    }

    private func finish() {
        if isOnboarding { settings.hasCompletedOnboarding = true }
        dismiss()
    }

    // MARK: Actions

    private func load() {
        guard !loaded else { return }
        speechChoice = settings.transcriptionEngine == .appleOnDevice && !settings.hasCompletedOnboarding ? .groq : settings.transcriptionEngine
        if speechChoice == .remote { speechChoice = .groq }
        groqKey = ((try? model.secrets.read(account: GroqDefaults.keychainAccount)) ?? nil) ?? ""
        if let existing = settings.defaultProfile, existing.preset != .groq {
            provider = existing
            aiKey = ((try? model.secrets.read(account: existing.keychainAccount)) ?? nil) ?? ""
        }
        autoNotes = settings.hasCompletedOnboarding ? settings.autoSummarize : true
        autoSpeakers = settings.hasCompletedOnboarding ? settings.autoDetectSpeakers : true
        // Mark loaded after state settles so the change-driven tasks don't fire for the initial values.
        DispatchQueue.main.async {
            loaded = true
            if !provider.baseURL.isEmpty { Task { await checkConnection() } }
        }
    }

    private func choosePreset(_ preset: AIProfile.Preset) {
        guard preset != provider.preset else { return }
        let existingID = settings.profiles.contains { $0.id == provider.id } ? nil : provider.id
        provider = AIProfile(id: existingID ?? UUID(), name: preset.displayName, preset: preset,
                             baseURL: preset.suggestedBaseURL, model: "")
        aiKey = ""
        connection = .idle
    }

    private func storeGroqKey() {
        let key = SetupHints.trimmed(groqKey)
        do {
            if key.isEmpty { try model.secrets.delete(account: GroqDefaults.keychainAccount) }
            else { try model.secrets.write(key, account: GroqDefaults.keychainAccount) }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    private func runSpeechTest() async {
        speechTest = .running
        if speechChoice == .groq { storeGroqKey() }
        let previousModel = settings.groqModel
        if speechChoice == .groq && !GroqDefaults.transcriptionModels.contains(previousModel) {
            settings.groqModel = GroqDefaults.transcriptionModel
        }
        let engine = AppModel.makeEngine(speechChoice, settings: settings, secrets: model.secrets)
        do {
            let result = try await TranscriptionSelfTest.run(engine: engine, locale: settings.transcriptionLocale)
            speechTest = result.text.isEmpty ? .failed("The test audio came back empty.") : .passed(result.text)
        } catch {
            speechTest = .failed(Redactor.redact(error.localizedDescription, secret: groqKey))
        }
    }

    private var assistantBase: URL? {
        try? EndpointURL.normalize(SetupHints.normalizedServerAddress(provider.baseURL))
    }

    private var assistantLoader: (() async throws -> [ModelInfo])? {
        guard let base = assistantBase else { return nil }
        let key = SetupHints.trimmed(aiKey)
        return ModelLoader.loader(base: base, apiKey: key.isEmpty ? nil : key)
    }

    private func checkConnection() async {
        guard !SetupHints.trimmed(provider.baseURL).isEmpty else { connection = .idle; return }
        let address = SetupHints.normalizedServerAddress(provider.baseURL)
        let base: URL
        do { base = try EndpointURL.normalize(address) } catch {
            connection = .failed(error.localizedDescription)
            return
        }
        connection = .checking
        do {
            let key = SetupHints.trimmed(aiKey)
            let models = try await ModelLoader.loader(base: base, apiKey: key.isEmpty ? nil : key)()
            guard !Task.isCancelled else { return }
            settings.modelCache[provider.id.uuidString] = models
            connection = .connected(models.count)
            if provider.model.isEmpty || (!models.isEmpty && !models.contains { $0.id == provider.model }) {
                provider.model = ProviderEditorView.suggestedModel(from: models, recents: settings.recentModels)
                    ?? models.first(where: \.isChatCapable)?.id ?? ""
            }
        } catch is CancellationError {
            return
        } catch {
            let mapped = OpenAICompatibleClient.map(error)
            guard mapped != .cancelled, !Task.isCancelled else { return }
            var message = Redactor.redact(mapped.localizedDescription, secret: aiKey)
            if let warning = SetupHints.aiWarning(key: aiKey, baseURL: provider.baseURL) { message += "\n\n" + warning }
            connection = .failed(message)
        }
    }

    private func saveAssistant() -> Bool {
        var profile = provider
        profile.baseURL = SetupHints.normalizedServerAddress(profile.baseURL)
        profile.model = SetupHints.trimmed(profile.model)
        if SetupHints.trimmed(profile.name).isEmpty { profile.name = profile.preset.displayName }
        do {
            let key = SetupHints.trimmed(aiKey)
            if key.isEmpty { try model.secrets.delete(account: profile.keychainAccount) }
            else { try model.secrets.write(key, account: profile.keychainAccount) }
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
        settings.upsert(profile)
        settings.defaultProfileID = profile.id
        settings.noteRecentModel(profile.model)
        settings.aiProcessingEnabled = true
        provider = profile
        aiSaved = true
        return true
    }
}

extension AIProfile.Preset {
    /// Chat services offered for the AI assistant. Groq is deliberately not offered here: in Denote it is the
    /// speech-to-text service, and listing it twice confused people.
    static var assistantChoices: [AIProfile.Preset] { [.cliProxyAPI, .openRouter, .ollama, .custom] }
}
