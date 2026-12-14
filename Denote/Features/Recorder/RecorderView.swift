import SwiftUI

struct RecorderView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var recorder: RecorderController
    @Environment(\.dismiss) private var dismiss
    @State private var startedOnce = false

    var body: some View {
        NavigationStack {
            VStack(spacing: 24) {
                statusHeader
                TextField("Title (optional)", text: $recorder.title)
                    .textFieldStyle(.roundedBorder)
                    .font(.title3)
                    .multilineTextAlignment(.center)
                    .disabled(recorder.state == .finishing)
                    .padding(.horizontal)
                    .accessibilityIdentifier("recorderTitleField")

                Text(recorder.elapsed.clockString)
                    .font(.system(size: 64, weight: .light, design: .rounded).monospacedDigit())
                    .contentTransition(.numericText())
                    .accessibilityLabel("Elapsed time \(recorder.elapsed.clockString)")
                    .accessibilityIdentifier("elapsedTime")

                WaveformView(levels: recorder.levels, color: recorder.state == .recording ? .red : .secondary)
                    .frame(height: 80)
                    .padding(.horizontal)

                if !recorder.bookmarks.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack {
                            ForEach(recorder.bookmarks) { b in
                                Label(b.time.clockString, systemImage: "bookmark.fill")
                                    .font(.caption.monospacedDigit())
                                    .padding(.horizontal, 10).padding(.vertical, 6)
                                    .background(.thinMaterial, in: Capsule())
                            }
                        }
                        .padding(.horizontal)
                    }
                }

                Spacer()
                messages
                controls
            }
            .padding(.vertical)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(recorder.state.isActive ? "Hide" : "Close") { dismiss() }
                        .accessibilityHint(recorder.state.isActive ? "Recording continues in the background" : "")
                }
            }
            .interactiveDismissDisabled(recorder.state == .finishing)
            .sensoryFeedback(.start, trigger: recorder.state == .recording)
            .sensoryFeedback(.success, trigger: recorder.state == .finishing)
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

    private var statusHeader: some View {
        HStack(spacing: 8) {
            Circle()
                .fill(indicatorColor)
                .frame(width: 12, height: 12)
                .accessibilityHidden(true)
            Text(statusText)
                .font(.headline)
            if !recorder.routeName.isEmpty && recorder.state.isActive {
                Text("· \(recorder.routeName)")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("recorderStatus")
    }

    @ViewBuilder
    private var messages: some View {
        VStack(spacing: 8) {
            if case .interrupted(let reason) = recorder.state {
                Label(reason, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            }
            if let warning = recorder.storageWarning {
                Label(warning, systemImage: "externaldrive.badge.exclamationmark")
                    .foregroundStyle(.orange)
            }
            if let error = recorder.errorMessage {
                Label(error, systemImage: "mic.slash")
                    .foregroundStyle(.red)
                if recorder.state == .idle {
                    Button("Open Settings") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                    }
                }
            }
        }
        .font(.callout)
        .multilineTextAlignment(.center)
        .padding(.horizontal)
    }

    private var controls: some View {
        HStack(spacing: 36) {
            Button {
                recorder.addBookmark()
            } label: {
                Image(systemName: "bookmark")
                    .font(.title2)
                    .frame(width: 60, height: 60)
                    .background(.thinMaterial, in: Circle())
            }
            .disabled(!(recorder.state == .recording || recorder.state == .paused))
            .accessibilityLabel("Add bookmark")

            mainButton

            Button {
                switch recorder.state {
                case .recording: recorder.pause()
                case .paused, .interrupted: recorder.resume()
                default: break
                }
            } label: {
                Image(systemName: recorder.state == .recording ? "pause.fill" : "play.fill")
                    .font(.title2)
                    .frame(width: 60, height: 60)
                    .background(.thinMaterial, in: Circle())
            }
            .disabled(!(recorder.state == .recording || recorder.state == .paused || isInterrupted))
            .accessibilityLabel(recorder.state == .recording ? "Pause" : "Resume")
            .accessibilityIdentifier("pauseResumeButton")
        }
        .padding(.bottom, 24)
    }

    @ViewBuilder
    private var mainButton: some View {
        if recorder.state == .idle {
            Button {
                Task { await recorder.start() }
            } label: {
                Circle().fill(.red)
                    .frame(width: 84, height: 84)
                    .overlay(Circle().stroke(.primary.opacity(0.15), lineWidth: 4).padding(-6))
            }
            .accessibilityLabel("Start recording")
            .accessibilityIdentifier("startRecordingButton")
        } else if recorder.state == .finishing {
            ProgressView()
                .controlSize(.large)
                .frame(width: 84, height: 84)
                .accessibilityLabel("Saving")
        } else {
            Button {
                Task {
                    await recorder.stop()
                    dismiss()
                }
            } label: {
                RoundedRectangle(cornerRadius: 8).fill(.red)
                    .frame(width: 36, height: 36)
                    .frame(width: 84, height: 84)
                    .background(Circle().stroke(.primary.opacity(0.15), lineWidth: 4).padding(-6))
            }
            .accessibilityLabel("Stop and save recording")
            .accessibilityIdentifier("stopRecordingButton")
        }
    }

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
