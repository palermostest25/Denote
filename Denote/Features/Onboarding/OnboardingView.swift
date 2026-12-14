import SwiftUI

struct OnboardingView: View {
    @EnvironmentObject private var settings: SettingsStore
    @State private var page = 0
    @State private var showProviders = false

    var body: some View {
        NavigationStack {
            TabView(selection: $page) {
                welcome.tag(0)
                privacy.tag(1)
                ai.tag(2)
            }
            .tabViewStyle(.page(indexDisplayMode: .always))
            .indexViewStyle(.page(backgroundDisplayMode: .always))
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Skip") { finish() }
                        .accessibilityIdentifier("skipOnboarding")
                }
            }
            .sheet(isPresented: $showProviders) {
                NavigationStack {
                    ProvidersView()
                        .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showProviders = false } } }
                }
            }
        }
    }

    private var welcome: some View {
        onboardingPage(symbol: "waveform", title: "Denote", subtitle: "Record. Transcribe. Remember.",
             text: "One tap to record meetings, lectures and ideas. Transcripts are made on this device, and you can search, replay and ask questions later.") {
            Button("Continue") { withAnimation { page = 1 } }
                .buttonStyle(.borderedProminent)
        }
    }

    private var privacy: some View {
        onboardingPage(symbol: "lock.shield", title: "Private by Default", subtitle: nil,
             text: "Recordings stay on this device. No account, no tracking. Microphone access is requested the first time you record.\n\n" + ConsentText.body) {
            Button("Continue") { withAnimation { page = 2 } }
                .buttonStyle(.borderedProminent)
        }
    }

    private var ai: some View {
        onboardingPage(symbol: "sparkles", title: "Bring Your Own AI", subtitle: "Optional",
             text: "Connect your own OpenAI-compatible endpoint, like CLIProxyAPI, OpenRouter or Ollama, for summaries and Q&A. Only transcript text is sent, and only after you turn it on.") {
            VStack(spacing: 12) {
                Button("Set Up AI Now") {
                    settings.aiProcessingEnabled = true
                    showProviders = true
                }
                .buttonStyle(.bordered)
                Button("Start Using Denote") { finish() }
                    .buttonStyle(.borderedProminent)
                    .accessibilityIdentifier("finishOnboarding")
            }
        }
    }

    private func onboardingPage<Actions: View>(symbol: String, title: String, subtitle: String?, text: String,
                                     @ViewBuilder actions: () -> Actions) -> some View {
        ScrollView {
            VStack(spacing: 20) {
                Spacer(minLength: 40)
                Image(systemName: symbol)
                    .font(.system(size: 64, weight: .light))
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text(title).font(.largeTitle.bold())
                if let subtitle { Text(subtitle).font(.title3).foregroundStyle(.secondary) }
                Text(text)
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                actions()
                    .controlSize(.large)
                    .padding(.top)
                Spacer(minLength: 60)
            }
            .frame(maxWidth: 560)
            .frame(maxWidth: .infinity)
            .padding()
        }
    }

    private func finish() {
        settings.hasCompletedOnboarding = true
    }
}
