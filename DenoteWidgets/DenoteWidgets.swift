import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct DenoteWidgetsBundle: WidgetBundle {
    var body: some Widget {
        RecordingLiveActivity()
        QuickRecordWidget()
        RecordControl()
    }
}

private let brand = Color(red: 0.36, green: 0.33, blue: 0.95)

// MARK: - Live Activity

struct RecordingLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivityAttributes.self) { context in
            LockScreenRecordingView(state: context.state)
                .widgetURL(link(context))
                .activityBackgroundTint(Color.black.opacity(0.55))
                .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 6) {
                        PhaseIcon(phase: context.state.phase)
                        Text(phaseLabel(context.state.phase))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(phaseColor(context.state.phase))
                    }
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    TimerLabel(state: context.state)
                        .font(.title3.monospacedDigit().weight(.semibold))
                        .multilineTextAlignment(.trailing)
                        .frame(maxWidth: 110, alignment: .trailing)
                        .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    Text(context.state.title)
                        .font(.subheadline)
                        .lineLimit(1)
                        .foregroundStyle(.secondary)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    RecordingControls(state: context.state, compact: true)
                        .padding(.top, 4)
                }
            } compactLeading: {
                PhaseIcon(phase: context.state.phase)
                    .padding(.leading, 2)
            } compactTrailing: {
                TimerLabel(state: context.state)
                    .font(.caption.monospacedDigit().weight(.semibold))
                    .foregroundStyle(phaseColor(context.state.phase))
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 52, alignment: .trailing)
            } minimal: {
                PhaseIcon(phase: context.state.phase)
            }
            .widgetURL(link(context))
            .keylineTint(.red)
        }
    }

    private func link(_ context: ActivityViewContext<RecordingActivityAttributes>) -> URL {
        context.state.phase == .saved ? DenoteLinks.recording(context.attributes.recordingID) : DenoteLinks.recorder
    }
}

struct LockScreenRecordingView: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .center, spacing: 10) {
                PhaseIcon(phase: state.phase)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 2) {
                    Text(phaseLabel(state.phase))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(phaseColor(state.phase))
                    Text(state.title)
                        .font(.subheadline.weight(.medium))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                TimerLabel(state: state)
                    .font(.system(size: 30, weight: .semibold, design: .rounded).monospacedDigit())
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.trailing)
                    .frame(maxWidth: 140, alignment: .trailing)
            }
            if state.phase != .saved && state.phase != .saving {
                RecordingControls(state: state, compact: false)
            } else if state.phase == .saved {
                Label(state.bookmarks > 0 ? "Saved with \(state.bookmarks) bookmark\(state.bookmarks == 1 ? "" : "s"). Tap to open."
                                          : "Saved. Tap to open.", systemImage: "checkmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.8))
            }
        }
        .padding(16)
    }
}

struct RecordingControls: View {
    let state: RecordingActivityAttributes.ContentState
    let compact: Bool

    var body: some View {
        HStack(spacing: 10) {
            Button(intent: AddBookmarkIntent()) {
                control(state.bookmarks > 0 ? "\(state.bookmarks)" : "Mark", "bookmark.fill", tint: .white.opacity(0.18), fg: .white)
            }
            .buttonStyle(.plain)
            .disabled(state.phase == .interrupted)
            Button(intent: ToggleRecordingPauseIntent()) {
                control(state.phase == .recording ? "Pause" : "Resume",
                        state.phase == .recording ? "pause.fill" : "play.fill", tint: .white.opacity(0.18), fg: .white)
            }
            .buttonStyle(.plain)
            Button(intent: StopRecordingIntent()) {
                control("Stop", "stop.fill", tint: .red, fg: .white)
            }
            .buttonStyle(.plain)
        }
    }

    private func control(_ title: String, _ symbol: String, tint: Color, fg: Color) -> some View {
        Label(title, systemImage: symbol)
            .font((compact ? Font.caption : Font.subheadline).weight(.semibold))
            .foregroundStyle(fg)
            .lineLimit(1)
            .frame(maxWidth: .infinity)
            .padding(.vertical, compact ? 8 : 10)
            .background(tint, in: Capsule())
    }
}

struct TimerLabel: View {
    let state: RecordingActivityAttributes.ContentState

    var body: some View {
        if state.phase == .recording {
            Text(timerInterval: state.timerStart...Date.distantFuture, countsDown: false, showsHours: true)
        } else {
            Text(ClockFormat.string(state.elapsed))
        }
    }
}

struct PhaseIcon: View {
    let phase: RecordingActivityAttributes.ContentState.Phase

    var body: some View {
        Image(systemName: symbol)
            .foregroundStyle(phaseColor(phase))
            .accessibilityLabel(phaseLabel(phase))
    }

    private var symbol: String {
        switch phase {
        case .recording: return "waveform"
        case .paused: return "pause.circle.fill"
        case .interrupted: return "exclamationmark.circle.fill"
        case .saving: return "arrow.down.circle"
        case .saved: return "checkmark.circle.fill"
        }
    }
}

private func phaseLabel(_ phase: RecordingActivityAttributes.ContentState.Phase) -> String {
    switch phase {
    case .recording: return "Recording"
    case .paused: return "Paused"
    case .interrupted: return "Interrupted"
    case .saving: return "Saving…"
    case .saved: return "Saved"
    }
}

private func phaseColor(_ phase: RecordingActivityAttributes.ContentState.Phase) -> Color {
    switch phase {
    case .recording: return .red
    case .paused, .interrupted: return .orange
    case .saving: return .secondary
    case .saved: return .green
    }
}

// MARK: - Quick Record widget (Home Screen + Lock Screen)

struct QuickRecordEntry: TimelineEntry {
    let date: Date
}

struct QuickRecordProvider: TimelineProvider {
    func placeholder(in context: Context) -> QuickRecordEntry { QuickRecordEntry(date: Date()) }
    func getSnapshot(in context: Context, completion: @escaping (QuickRecordEntry) -> Void) { completion(QuickRecordEntry(date: Date())) }
    func getTimeline(in context: Context, completion: @escaping (Timeline<QuickRecordEntry>) -> Void) {
        completion(Timeline(entries: [QuickRecordEntry(date: Date())], policy: .never))
    }
}

struct QuickRecordWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "dev.denby.denote.quickrecord", provider: QuickRecordProvider()) { _ in
            QuickRecordView()
                .widgetURL(DenoteLinks.record)
        }
        .configurationDisplayName("Quick Record")
        .description("Start a Denote recording with one tap.")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}

struct QuickRecordView: View {
    @Environment(\.widgetFamily) private var family

    var body: some View {
        switch family {
        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "mic.fill").font(.title2)
            }
            .containerBackground(for: .widget) { Color.clear }
            .accessibilityLabel("Record with Denote")
        case .accessoryRectangular:
            HStack {
                Image(systemName: "record.circle").font(.title2)
                VStack(alignment: .leading) {
                    Text("Denote").font(.headline)
                    Text("Tap to record").font(.caption)
                }
            }
            .containerBackground(for: .widget) { Color.clear }
        case .accessoryInline:
            Label("Record", systemImage: "mic.fill")
                .containerBackground(for: .widget) { Color.clear }
        default:
            VStack(alignment: .leading) {
                Image(systemName: "waveform")
                    .font(.title2.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.9))
                Spacer()
                ZStack {
                    Circle().fill(.white.opacity(0.2)).frame(width: 64, height: 64)
                    Circle().fill(.red).frame(width: 44, height: 44)
                }
                .frame(maxWidth: .infinity)
                Spacer()
                Text("Record")
                    .font(.headline)
                    .foregroundStyle(.white)
            }
            .containerBackground(for: .widget) {
                LinearGradient(colors: [brand, brand.opacity(0.7)], startPoint: .topLeading, endPoint: .bottomTrailing)
            }
        }
    }
}

// MARK: - Control Center / Lock Screen / Action button control

struct RecordControl: ControlWidget {
    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: "dev.denby.denote.record-control") {
            ControlWidgetButton(action: StartRecordingIntent()) {
                Label("Record", systemImage: "record.circle")
            }
        }
        .displayName("Denote Record")
        .description("Open Denote and start recording.")
    }
}
