import SwiftData
import SwiftUI

/// Recording-scoped Q&A grounded in locally retrieved transcript segments.
@MainActor
final class ChatSession: ObservableObject {
    @Published var streamingText = ""
    @Published var isResponding = false
    @Published var error: String?
    private var task: Task<Void, Never>?

    func send(question: String, recording: Recording, profile: AIProfile, client: OpenAICompatibleClient, context: ModelContext) {
        guard !isResponding else { return }
        error = nil
        var history = recording.chatMessages
        history.append(ChatMessage(role: .user, content: question))
        recording.chatMessages = history
        try? context.save()
        run(history: history, recording: recording, profile: profile, client: client, context: context)
    }

    func retry(recording: Recording, profile: AIProfile, client: OpenAICompatibleClient, context: ModelContext) {
        var history = recording.chatMessages
        while let last = history.last, last.role == .assistant { history.removeLast() }
        guard history.last?.role == .user else { return }
        recording.chatMessages = history
        try? context.save()
        run(history: history, recording: recording, profile: profile, client: client, context: context)
    }

    func cancel() {
        task?.cancel()
    }

    static func buildMessages(history: [ChatMessage], segments: [TranscriptSegment], budget: Int) -> [ChatMessagePayload] {
        let question = history.last { $0.role == .user }?.content ?? ""
        let excerpts = TranscriptRetriever.relevant(segments, query: question, budget: budget)
        let coverage = excerpts.count == segments.count
            ? "The full transcript is included."
            : "Only the \(excerpts.count) most relevant of \(segments.count) segments are included; say if the answer may be elsewhere."
        var messages = [
            ChatMessagePayload(role: "system", content: Prompts.chatSystem),
            ChatMessagePayload(role: "user", content: Prompts.chatContext(excerpts: TranscriptFormatter.render(excerpts), coverageNote: coverage)),
            ChatMessagePayload(role: "assistant", content: "Understood. I'll answer only from these excerpts and cite segment IDs."),
        ]
        // Keep the last few turns for follow-ups.
        for message in history.filter({ !$0.isError }).suffix(8) {
            messages.append(ChatMessagePayload(role: message.role.rawValue, content: message.content))
        }
        return messages
    }

    private func run(history: [ChatMessage], recording: Recording, profile: AIProfile, client: OpenAICompatibleClient, context: ModelContext) {
        let segments = recording.effectiveTranscript
        let valid = Set(segments.map(\.id))
        let messages = Self.buildMessages(history: history, segments: segments, budget: profile.contextBudgetChars)
        isResponding = true
        streamingText = ""
        task = Task {
            var text = ""
            do {
                if profile.useStreaming {
                    for try await delta in client.stream(model: profile.model, messages: messages, temperature: profile.temperature) {
                        text += delta
                        streamingText = text
                    }
                } else {
                    text = try await client.complete(model: profile.model, messages: messages, temperature: profile.temperature)
                }
                append(ChatMessage(role: .assistant, content: text, citedSegmentIds: CitationParser.citedIds(in: text, valid: valid),
                                   model: profile.model), to: recording, context: context)
            } catch {
                let mapped = OpenAICompatibleClient.map(error)
                if !text.isEmpty {
                    // Keep the partial answer, clearly marked.
                    append(ChatMessage(role: .assistant, content: text + "\n\n— (incomplete: \(mapped.localizedDescription))",
                                       citedSegmentIds: CitationParser.citedIds(in: text, valid: valid), model: profile.model, isError: true),
                           to: recording, context: context)
                } else if mapped != .cancelled {
                    self.error = mapped.localizedDescription
                }
            }
            streamingText = ""
            isResponding = false
        }
    }

    private func append(_ message: ChatMessage, to recording: Recording, context: ModelContext) {
        guard !recording.isDeleted, recording.modelContext != nil else { return }
        var messages = recording.chatMessages
        messages.append(message)
        recording.chatMessages = messages
        try? context.save()
    }
}

struct ChatView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.modelContext) private var context
    @Bindable var recording: Recording
    @ObservedObject var player: PlaybackController
    /// True while the question box has focus, so the detail screen can make room for the keyboard.
    @Binding var isComposing: Bool
    @StateObject private var session = ChatSession()
    @State private var input = ""
    @State private var shareItem: ShareItem?
    @State private var confirmClear = false
    @State private var showSetup = false
    @State private var speakNextAnswer = false
    @FocusState private var inputFocused: Bool

    init(recording: Recording, player: PlaybackController, isComposing: Binding<Bool> = .constant(false)) {
        self.recording = recording
        self.player = player
        _isComposing = isComposing
    }

    var body: some View {
        Group {
            if recording.effectiveTranscript.isEmpty {
                ContentUnavailableView("Transcript Needed", systemImage: "text.bubble",
                                       description: Text("Ask questions once this recording has been transcribed."))
            } else if !settings.isAIReady {
                ContentUnavailableView {
                    Label("Connect Your AI Assistant", systemImage: "sparkles")
                } description: {
                    Text("Ask questions about this recording by typing or speaking. Connect your CLIProxyAPI server (or another OpenAI-compatible service) first — only transcript text is sent.")
                } actions: {
                    Button("Set Up AI Assistant") { showSetup = true }
                        .buttonStyle(.borderedProminent)
                }
            } else {
                chat
            }
        }
        .sheet(isPresented: $showSetup) {
            SetupAssistantView(isOnboarding: false, start: .assistant)
        }
    }

    private var chat: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 12) {
                        HStack(alignment: .center, spacing: 8) {
                            Text("Answers come only from this transcript. Check the cited moments.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Spacer(minLength: 8)
                            ModelSwitcherButton()
                        }
                        .padding(.bottom, 4)
                        if recording.chatMessages.isEmpty && !session.isResponding {
                            SuggestedQuestions(questions: SuggestedQuestions.recording) { question in
                                send(question, viaVoice: false)
                            }
                        }
                        ForEach(recording.chatMessages) { message in
                            MessageBubble(message: message, segments: recording.effectiveTranscript, player: player)
                                .id(message.id)
                        }
                        if session.isResponding {
                            MessageBubble(message: ChatMessage(role: .assistant, content: session.streamingText.isEmpty ? "…" : session.streamingText),
                                          segments: [], player: player)
                                .id("streaming")
                        }
                        if let error = session.error {
                            VStack(alignment: .leading, spacing: 8) {
                                Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                                Button("Retry") { retry() }.buttonStyle(.bordered)
                            }
                            .font(.callout)
                            .id("error")
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding()
                }
                .scrollDismissesKeyboard(.interactively)
                .defaultScrollAnchor(.bottom)
                .onChange(of: recording.chatMessages.count) { _, _ in
                    withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                }
                .onChange(of: session.streamingText) { _, _ in proxy.scrollTo("bottom", anchor: .bottom) }
                .onChange(of: inputFocused) { _, focused in
                    isComposing = focused
                    if focused {
                        Task {
                            try? await Task.sleep(nanoseconds: 350_000_000)
                            withAnimation { proxy.scrollTo("bottom", anchor: .bottom) }
                        }
                    }
                }
            }
            AskComposer(text: $input, placeholder: "Ask about this recording", isResponding: session.isResponding,
                        focus: $inputFocused, onSend: { question, voice in send(question, viaVoice: voice) },
                        onStop: { session.cancel() }) {
                Menu {
                    Button("Export Conversation", systemImage: "square.and.arrow.up") {
                        shareItem = ShareItem.text(Exporter.chatMarkdown(title: recording.title, messages: recording.chatMessages),
                                                   fileName: Exporter.safeFileName(recording.title) + " – Q&A.md")
                    }
                    Button("Clear Conversation", systemImage: "trash", role: .destructive) { confirmClear = true }
                } label: {
                    Image(systemName: "ellipsis")
                        .font(.system(size: 16, weight: .semibold))
                        .frame(width: 36, height: 36)
                        .background(Color(.secondarySystemBackground), in: Circle())
                }
                .disabled(recording.chatMessages.isEmpty)
                .accessibilityLabel("Conversation options")
            }
        }
        .onChange(of: session.isResponding) { _, responding in
            guard !responding, speakNextAnswer else { return }
            speakNextAnswer = false
            if let last = recording.chatMessages.last, last.role == .assistant, !last.isError {
                AnswerSpeaker.shared.speak(last.content, locale: settings.transcriptionLocale,
                                           recordingActive: model.recorder.state.isActive)
            }
        }
        .onDisappear {
            session.cancel()
            AnswerSpeaker.shared.stop()
            isComposing = false
        }
        .sheet(item: $shareItem) { ShareSheet(items: [$0.url]) }
        .confirmationDialog("Clear this conversation?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Clear", role: .destructive) {
                recording.chatMessages = []
                try? context.save()
            }
        }
    }

    private func client() -> (AIProfile, OpenAICompatibleClient)? {
        guard let profile = settings.defaultProfile else { return nil }
        do {
            return (profile, try AppModel.makeClient(profile: profile, secrets: model.secrets))
        } catch {
            session.error = error.localizedDescription
            return nil
        }
    }

    private func send(_ question: String, viaVoice: Bool) {
        let question = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !question.isEmpty, !session.isResponding, let pair = client() else { return }
        input = ""
        player.pause()
        speakNextAnswer = viaVoice && settings.speakAnswers
        session.send(question: question, recording: recording, profile: pair.0, client: pair.1, context: context)
    }

    private func retry() {
        guard let pair = client() else { return }
        session.retry(recording: recording, profile: pair.0, client: pair.1, context: context)
    }
}

struct MessageBubble: View {
    let message: ChatMessage
    let segments: [TranscriptSegment]
    @ObservedObject var player: PlaybackController

    var body: some View {
        VStack(alignment: message.role == .user ? .trailing : .leading, spacing: 6) {
            Text(Self.render(message.role == .assistant ? Citations.strip(message.content) : message.content))
                .textSelection(.enabled)
                .padding(12)
                .background(message.role == .user ? Color.accentColor.opacity(0.15) : Color(.secondarySystemBackground),
                            in: RoundedRectangle(cornerRadius: 14))
            if message.role == .assistant && !message.citedSegmentIds.isEmpty {
                SegmentLinks(ids: message.citedSegmentIds, segments: segments, player: player)
            }
            if message.role == .assistant && !message.content.isEmpty && message.content != "…" {
                Button("Copy", systemImage: "doc.on.doc") { UIPasteboard.general.string = Citations.strip(message.content) }
                    .labelStyle(.iconOnly)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: message.role == .user ? .trailing : .leading)
    }

    static func render(_ text: String) -> AttributedString {
        (try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text)
    }
}

/// Tappable starter questions shown in an empty conversation.
struct SuggestedQuestions: View {
    static let recording = [
        "Summarize this in three bullet points",
        "What decisions were made?",
        "List every action item with its owner",
        "What questions were left unanswered?",
        "What are the most important numbers or dates mentioned?",
    ]
    static let library = [
        "What did I record about this topic?",
        "Summarize the recurring themes across these recordings",
        "Which open action items are mentioned?",
    ]

    let questions: [String]
    let onPick: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Try asking").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(questions, id: \.self) { question in
                Button {
                    onPick(question)
                } label: {
                    HStack {
                        Image(systemName: "sparkle").foregroundStyle(.tint)
                        Text(question).multilineTextAlignment(.leading)
                        Spacer(minLength: 0)
                    }
                    .font(.subheadline)
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 12))
                }
                .buttonStyle(.plain)
            }
        }
    }
}
