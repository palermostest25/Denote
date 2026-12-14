import SwiftUI

struct RecorderView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var recorder: RecorderController
    @Environment(\.dismiss) private var dismiss
    @State private var startedOnce = false
    @State private var pulse = false
    @FocusState private var titleFocused: Bool

    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                statusHeader
                    .padding(.top, 8)
                TextField("Add a title", text: $recorder.title, axis: .vertical)
                    .lineLimit(1...2)
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                    .focused($titleFocused)
                    .submitLabel(.done)
                    .disabled(recorder.state == .finishing)
                    .padding(.horizontal, 32)
                    .padding(.top, 20)
                    .accessibilityIdentifier("recorderTitleField")

                Spacer(minLength: 16)

                Text(recorder.elapsed.clockString)
                    .font(.system(size: 76, weight: .thin, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText())
                    .foregroundStyle(recorder.state == .recording ? .primary : .secondary)
                    .minimumScaleFactor(0.5)
                    .lineLimit(1)
                    .accessibilityLabel("Elapsed time \(recorder.elapsed.clockString)")
                    .accessibilityIdentifier("elapsedTime")

                WaveformView(levels: recorder.levels, color: recorder.state == .recording ? .red : .secondary)
                    .frame(height: 96)
                    .padding(.horizontal, 24)
                    .padding(.top, 12)

                bookmarksStrip
                    .frame(height: 44)
                    .padding(.top, 12)

                Spacer(minLength: 16)
                messages
                controls
                    .padding(.top, 12)
                hint
                    .padding(.top, 10)
                    .padding(.bottom, 12)
            }
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .background(background.ignoresSafeArea())
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(recorder.state.isActive ? "Hide" : "Close", systemImage: "chevron.down") { dismiss() }
                        .accessibilityHint(recorder.state.isActive ? "Recording continues in the background" : "")
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { titleFocused = false }
                }
            }
            .interactiveDismissDisabled(recorder.state == .finishing)
            .sensoryFeedback(.start, trigger: recorder.state == .recording)
            .sensoryFeedback(.success, trigger: recorder.state == .finishing)
            .sensoryFeedback(.impact(weight: .light), trigger: recorder.bookmarks.count)
            .background(shortcuts)
        }
        .task {
            // One tap from the library starts recording immediately.
            guard !startedOnce, recorder.state == .idle else { return }
            startedOnce = true
            let autoStart = model.recorderAutoStart
            model.recorderAutoStart = true
            if autoStart { await recorder.start() }
        }
    }

    // MARK: Pieces

    private var background: some View {
        LinearGradient(colors: [indicatorColor.opacity(recorder.state == .recording ? 0.14 : 0.06), Color(.systemBackground)],
                       startPoint: .top, endPoint: .center)
            .animation(.easeInOut(duration: 0.6), value: recorder.state)
    }

    private var statusHeader: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(indicatorColor)
                .frame(width: 10, height: 10)
                .scaleEffect(recorder.state == .recording && pulse ? 1.35 : 1)
                .opacity(recorder.state == .recording && pulse ? 0.6 : 1)
                .animation(recorder.state == .recording ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true) : .default, value: pulse)
                .onAppear { pulse = true }
                .accessibilityHidden(true)
            Text(statusText)
                .font(.subheadline.weight(.semibold))
            if !recorder.routeName.isEmpty && recorder.state.isActive {
                Text("·")
                Label(recorder.routeName, systemImage: "mic")
                    .labelStyle(.titleAndIcon)
                    .font(.subheadline)
                    .lineLimit(1)
            }
        }
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.thinMaterial, in: Capsule())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("recorderStatus")
    }

    @ViewBuilder
    private var bookmarksStrip: some View {
        if recorder.bookmarks.isEmpty {
            if recorder.state == .recording || recorder.state == .paused {
                Text("Tap the bookmark to mark an important moment")
                    .font(.footnote)
                    .foregroundStyle(.tertiary)
            }
        } else {
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 8) {
                        ForEach(recorder.bookmarks) { b in
                            Label(b.time.clockString, systemImage: "bookmark.fill")
                                .font(.caption.monospacedDigit().weight(.medium))
                                .foregroundStyle(.tint)
                                .padding(.horizontal, 10).padding(.vertical, 6)
                                .background(Color.accentColor.opacity(0.12), in: Capsule())
                                .id(b.id)
                        }
                    }
                    .padding(.horizontal, 24)
                }
                .onChange(of: recorder.bookmarks.count) { _, _ in
                    withAnimation { proxy.scrollTo(recorder.bookmarks.last?.id, anchor: .trailing) }
                }
            }
        }
    }

    @ViewBuilder
    private var messages: some View {
        VStack(spacing: 8) {
            if case .interrupted(let reason) = recorder.state {
                Label(reason, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.orange)
            }
            if let warning = recorder.storageWarning {
                Label(warning, systemImage: "externaldrive.badge.exclamationmark")
                    .foregroundStyle(.orange)
            }
            if let error = recorder.errorMessage {
                Label(error, systemImage: "mic.slash.fill")
                    .foregroundStyle(.red)
                if recorder.state == .idle {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                    .buttonStyle(.bordered)
                }
            }
        }
        .font(.callout)
        .multilineTextAlignment(.center)
        .padding(.horizontal, 24)
    }

    private var controls: some View {
        HStack(spacing: 40) {
            sideButton(symbol: "bookmark.fill", label: "Add bookmark") { recorder.addBookmark() }
                .disabled(!(recorder.state == .recording || recorder.state == .paused))
                .accessibilityIdentifier("bookmarkButton")

            mainButton

            sideButton(symbol: recorder.state == .recording ? "pause.fill" : "play.fill",
                       label: recorder.state == .recording ? "Pause" : "Resume") {
                switch recorder.state {
                case .recording: recorder.pause()
                case .paused, .interrupted: recorder.resume()
                default: break
                }
            }
            .disabled(!(recorder.state == .recording || recorder.state == .paused || isInterrupted))
            .accessibilityIdentifier("pauseResumeButton")
        }
    }

    private func sideButton(symbol: String, label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.title2)
                .contentTransition(.symbolEffect(.replace))
                .frame(width: 64, height: 64)
                .background(.thinMaterial, in: Circle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    @ViewBuilder
    private var mainButton: some View {
        if recorder.state == .idle {
            Button {
                Task { await recorder.start() }
            } label: {
                ZStack {
                    Circle().stroke(.primary.opacity(0.15), lineWidth: 5).frame(width: 92, height: 92)
                    Circle().fill(.red).frame(width: 76, height: 76)
                }
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Start recording")
            .accessibilityIdentifier("startRecordingButton")
        } else if recorder.state == .finishing {
            ProgressView()
                .controlSize(.large)
                .frame(width: 92, height: 92)
                .accessibilityLabel("Saving")
        } else {
            Button {
                Task {
                    await recorder.stop()
                    dismiss()
                }
            } label: {
                ZStack {
                    Circle().stroke(.primary.opacity(0.15), lineWidth: 5).frame(width: 92, height: 92)
                    RoundedRectangle(cornerRadius: 10).fill(.red).frame(width: 38, height: 38)
                }
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Stop and save recording")
            .accessibilityIdentifier("stopRecordingButton")
        }
    }

    @ViewBuilder
    private var hint: some View {
        if recorder.state.isActive && recorder.state != .finishing {
            Text("Keeps recording when locked. Control it from the Lock Screen or Dynamic Island.")
                .font(.caption)
                .foregroundStyle(.tertiary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)
        }
    }

    /// Hardware-keyboard shortcuts (iPad / keyboard): Space pause/resume, ⌘B bookmark, ⌘↩ stop.
    private var shortcuts: some View {
        Group {
            Button("Pause or Resume") {
                switch recorder.state {
                case .recording: recorder.pause()
                case .paused, .interrupted: recorder.resume()
                default: break
                }
            }
            .keyboardShortcut(.space, modifiers: [])
            Button("Bookmark") { recorder.addBookmark() }
                .keyboardShortcut("b", modifiers: .command)
            Button("Stop") {
                guard recorder.state.isActive, recorder.state != .finishing else { return }
                Task { await recorder.stop(); dismiss() }
            }
            .keyboardShortcut(.return, modifiers: .command)
        }
        .opacity(0)
        .frame(width: 0, height: 0)
        .accessibilityHidden(true)
        .disabled(titleFocused)
    }

    // MARK: Helpers

    private var isInterrupted: Bool {
        if case .interrupted = recorder.state { return true }
        return false
    }

    private var indicatorColor: Color {
        switch recorder.state {
        case .recording: return .red
        case .paused, .interrupted: return .orange
        default: return .secondary
        }
    }

    private var statusText: String {
        switch recorder.state {
        case .idle: return "Ready"
        case .recording: return "Recording"
        case .paused: return "Paused"
        case .interrupted: return "Interrupted"
        case .finishing: return "Saving…"
        }
    }
}
