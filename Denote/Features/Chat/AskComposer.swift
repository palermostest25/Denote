import SwiftUI

/// The question box used by Ask (one recording) and Ask Your Library: a growing text field where Return sends,
/// a microphone for spoken questions, and send/stop buttons.
struct AskComposer<Leading: View>: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @StateObject private var voice = VoiceInputController()
    @ObservedObject private var speaker = AnswerSpeaker.shared

    @Binding var text: String
    let placeholder: String
    let isResponding: Bool
    /// Extra gating from the parent (e.g. library acknowledgement).
    var canSend: Bool = true
    var focus: FocusState<Bool>.Binding
    /// Called with the question and whether it was spoken.
    let onSend: (String, Bool) -> Void
    let onStop: () -> Void
    @ViewBuilder var leading: () -> Leading

    private var trimmed: String { text.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 8) {
            if let error = voice.error {
                HStack(alignment: .top, spacing: 8) {
                    Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
                    Text(error).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                    Button("Dismiss", systemImage: "xmark") { voice.error = nil }
                        .labelStyle(.iconOnly)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                .padding(10)
                .background(Color.orange.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
            }
            if voice.phase == .listening {
                listeningBar
            } else if voice.phase == .transcribing {
                statusBar(symbol: "waveform", text: "Transcribing your question…", showsProgress: true)
            } else if speaker.isSpeaking {
                HStack {
                    Label("Reading the answer aloud", systemImage: "speaker.wave.2.fill").font(.footnote)
                    Spacer()
                    Button("Stop") { speaker.stop() }.font(.footnote.weight(.semibold))
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(Color.accentColor.opacity(0.1), in: Capsule())
            }
            HStack(alignment: .bottom, spacing: 8) {
                leading()
                TextField(placeholder, text: $text, axis: .vertical)
                    .lineLimit(1...6)
                    .focused(focus)
                    .submitLabel(.send)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 9)
                    .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color(.separator).opacity(0.5)))
                    .disabled(voice.phase != .idle)
                    .onChange(of: text) { old, new in
                        // With a multi-line field, Return inserts a newline; treat a single trailing newline as Send.
                        if new.count == old.count + 1, new.hasSuffix("\n") {
                            text = old
                            submitTyped()
                        }
                    }
                    .accessibilityIdentifier("chatInput")
                actionButton
            }
        }
        .padding(.horizontal)
        .padding(.vertical, 10)
        .background(.bar)
        .onDisappear {
            voice.cancel(model: model)
        }
    }

    @ViewBuilder
    private var actionButton: some View {
        if isResponding {
            circleButton("stop.fill", tint: .primary, label: "Stop answering") { onStop() }
        } else {
            switch voice.phase {
            case .transcribing:
                ProgressView().frame(width: 36, height: 36)
            case .listening:
                circleButton("stop.fill", tint: .red, label: "Stop and ask") { Task { await finishVoice() } }
                    .scaleEffect(1 + CGFloat(voice.level) * 0.18)
                    .animation(.easeOut(duration: 0.1), value: voice.level)
            case .idle:
                if trimmed.isEmpty {
                    circleButton("mic.fill", tint: .accentColor, label: "Ask by voice") {
                        focus.wrappedValue = false
                        Task { await voice.start(model: model) }
                    }
                    .accessibilityIdentifier("voiceAskButton")
                } else {
                    circleButton("arrow.up", tint: .accentColor, label: "Send") { submitTyped() }
                        .disabled(!canSend)
                        .opacity(canSend ? 1 : 0.4)
                        .accessibilityIdentifier("sendButton")
                }
            }
        }
    }

    private func circleButton(_ symbol: String, tint: Color, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(tint == .primary ? Color(.systemBackground) : .white)
                .frame(width: 36, height: 36)
                .background(tint, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    private var listeningBar: some View {
        HStack(spacing: 10) {
            Circle().fill(.red).frame(width: 8, height: 8)
            Text("Listening…").font(.footnote.weight(.semibold))
            LevelBars(level: voice.level).frame(width: 44, height: 16)
            Text(voice.elapsed.clockString).font(.footnote.monospacedDigit()).foregroundStyle(.secondary)
            Spacer()
            Button("Cancel") { voice.cancel(model: model) }.font(.footnote)
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color.red.opacity(0.1), in: Capsule())
        .accessibilityElement(children: .combine)
    }

    private func statusBar(symbol: String, text: String, showsProgress: Bool) -> some View {
        HStack(spacing: 8) {
            if showsProgress { ProgressView().controlSize(.small) } else { Image(systemName: symbol) }
            Text(text).font(.footnote)
            Spacer()
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(Color(.secondarySystemBackground), in: Capsule())
    }

    private func submitTyped() {
        let question = trimmed
        guard !question.isEmpty, canSend, !isResponding else { return }
        text = ""
        onSend(question, false)
    }

    private func finishVoice() async {
        guard let heard = await voice.finish(model: model) else { return }
        if settings.voiceAutoSend && canSend && !isResponding {
            text = ""
            onSend(heard, true)
        } else {
            text = heard
            focus.wrappedValue = true
        }
    }
}

extension AskComposer where Leading == EmptyView {
    init(text: Binding<String>, placeholder: String, isResponding: Bool, canSend: Bool = true,
         focus: FocusState<Bool>.Binding, onSend: @escaping (String, Bool) -> Void, onStop: @escaping () -> Void) {
        self.init(text: text, placeholder: placeholder, isResponding: isResponding, canSend: canSend, focus: focus,
                  onSend: onSend, onStop: onStop, leading: { EmptyView() })
    }
}

/// Small animated microphone level meter.
struct LevelBars: View {
    let level: Float
    private let weights: [CGFloat] = [0.5, 0.8, 1.0, 0.7, 0.45]

    var body: some View {
        GeometryReader { geo in
            HStack(alignment: .center, spacing: 3) {
                ForEach(weights.indices, id: \.self) { i in
                    Capsule()
                        .fill(.red)
                        .frame(height: max(3, geo.size.height * CGFloat(level) * weights[i]))
                }
            }
            .frame(maxHeight: .infinity)
            .animation(.easeOut(duration: 0.1), value: level)
        }
        .accessibilityHidden(true)
    }
}
