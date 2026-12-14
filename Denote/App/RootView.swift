import SwiftData
import SwiftUI

struct RootView: View {
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: SettingsStore
    @State private var showSettings = false
    @State private var showConsent = false
    @State private var columnVisibility: NavigationSplitViewVisibility = .automatic

    var body: some View {
        NavigationSplitView(columnVisibility: $columnVisibility) {
            LibraryView(showSettings: $showSettings, onRecord: beginRecordingFlow)
        } detail: {
            if let id = model.selectedRecordingID, let recording = model.fetch(id) {
                RecordingDetailView(recording: recording)
                    .id(id)
            } else {
                ContentUnavailableView {
                    Label("No Recording Selected", systemImage: "waveform")
                } description: {
                    Text("Choose a recording from the library, or start a new one.")
                } actions: {
                    Button("Record", systemImage: "record.circle", action: beginRecordingFlow)
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if !model.showRecorder {
                RecordingIndicatorBar { model.showRecorder = true }
            }
        }
        .fullScreenCover(isPresented: $model.showRecorder) {
            RecorderView()
                .environmentObject(model)
                .environmentObject(model.recorder)
                .environmentObject(settings)
        }
        .sheet(isPresented: $showSettings) {
            SettingsView()
                .environmentObject(model)
                .environmentObject(settings)
                .environmentObject(model.queue)
        }
        .sheet(isPresented: $showConsent, onDismiss: {
            // Present the recorder only after the sheet has fully dismissed (two modals can't overlap).
            if settings.hasSeenConsentNotice { model.showRecorder = true }
        }) {
            ConsentNoticeView {
                settings.hasSeenConsentNotice = true
                showConsent = false
            }
            .presentationDetents([.medium, .large])
        }
        .fullScreenCover(isPresented: Binding(get: { !settings.hasCompletedOnboarding }, set: { _ in })) {
            SetupAssistantView(isOnboarding: true)
                .environmentObject(model)
                .environmentObject(settings)
        }
        .overlay(alignment: .top) {
            if let banner = model.banner {
                BannerView(text: banner) { model.banner = nil }
                    .padding(.horizontal)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .task {
                        try? await Task.sleep(nanoseconds: 4_000_000_000)
                        withAnimation { model.banner = nil }
                    }
            }
        }
        .animation(.default, value: model.banner)
        .onAppear {
            // Handle intents that ran before the UI existed (cold launch from a Shortcut).
            if model.pendingOpenRecorder {
                model.pendingOpenRecorder = false
                model.recorderAutoStart = false
                beginRecordingFlow()
            } else if model.pendingStartRecording {
                model.pendingStartRecording = false
                beginRecordingFlow()
            }
        }
        .onChange(of: model.pendingStartRecording) { _, pending in
            if pending {
                model.pendingStartRecording = false
                beginRecordingFlow()
            }
        }
        .onChange(of: model.pendingOpenRecorder) { _, pending in
            if pending {
                model.pendingOpenRecorder = false
                model.recorderAutoStart = false
                beginRecordingFlow()
            }
        }
        .onOpenURL { url in
            switch url.host {
            case "record":
                beginRecordingFlow()
            case "recorder":
                if model.recorder.state.isActive { model.showRecorder = true }
            case "open":
                let id = URLComponents(url: url, resolvingAgainstBaseURL: false)?
                    .queryItems?.first { $0.name == "id" }?.value.flatMap(UUID.init(uuidString:))
                if let id, model.fetch(id) != nil {
                    model.showRecorder = false
                    model.selectedRecordingID = id
                }
            default:
                break
            }
        }
    }

    private func beginRecordingFlow() {
        if model.recorder.state.isActive {
            model.showRecorder = true
        } else if !settings.hasSeenConsentNotice {
            showConsent = true
        } else {
            model.showRecorder = true
        }
    }
}

struct RecordingIndicatorBar: View {
    @EnvironmentObject private var recorder: RecorderController
    let action: () -> Void

    var body: some View {
        if recorder.state.isActive {
            bar
        }
    }

    private var bar: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Circle().fill(.red).frame(width: 10, height: 10)
                    .accessibilityHidden(true)
                Text(statusText).font(.subheadline.weight(.semibold))
                Spacer()
                Text(recorder.elapsed.clockString).font(.subheadline.monospacedDigit())
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
            .background(.regularMaterial, in: Capsule())
            .padding(.horizontal)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(statusText), \(recorder.elapsed.clockString). Open recorder.")
    }

    private var statusText: String {
        switch recorder.state {
        case .paused: return "Recording paused"
        case .interrupted: return "Recording interrupted"
        case .finishing: return "Saving recording"
        default: return "Recording"
        }
    }
}

struct BannerView: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .top) {
            Text(text).font(.subheadline)
            Spacer(minLength: 8)
            Button("Dismiss", systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly)
                .font(.subheadline)
        }
        .padding(12)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: 14))
        .accessibilityElement(children: .combine)
    }
}

struct ConsentNoticeView: View {
    let onContinue: () -> Void

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    Image(systemName: "person.2.wave.2")
                        .font(.system(size: 40))
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    Text("Before you record")
                        .font(.title2.bold())
                    Text(ConsentText.body)
                        .font(.body)
                    Text("Denote only records while the recorder is open and running, and always shows a recording indicator. The indicator is not a substitute for consent.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
                .padding()
            }
            .safeAreaInset(edge: .bottom) {
                Button(action: onContinue) {
                    Text("I Understand").frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .padding()
            }
        }
    }
}

enum ConsentText {
    static let body = "Get consent from everyone you record where it's required, and follow local laws and any school or workplace policies. Recording private conversations can be subject to strict legal limits on recording and sharing."
}
