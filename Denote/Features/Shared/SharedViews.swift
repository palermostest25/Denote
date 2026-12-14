import SwiftUI
import UIKit

struct ShareItem: Identifiable {
    let id = UUID()
    let url: URL

    /// Writes text to a temporary file named after the recording so share targets get a sensible name.
    static func text(_ text: String, fileName: String) -> ShareItem? {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("denote-export-\(UUID().uuidString)", isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let url = dir.appendingPathComponent(fileName)
            try Data(text.utf8).write(to: url, options: .atomic)
            return ShareItem(url: url)
        } catch {
            return nil
        }
    }

    @MainActor
    static func markdown(for recording: Recording) -> ShareItem? {
        let md = Exporter.markdown(title: recording.title, date: recording.createdAt, duration: recording.duration,
                                   notes: recording.latestNotes, segments: recording.effectiveTranscript,
                                   bookmarks: recording.bookmarks)
        return text(md, fileName: Exporter.safeFileName(recording.title) + ".md")
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}

/// Live level meter drawn as mirrored rounded bars (Canvas, so 20 updates a second stay cheap).
struct WaveformView: View {
    let levels: [Float]
    var color: Color = .accentColor

    var body: some View {
        Canvas { context, size in
            let count = max(levels.count, 1)
            let spacing: CGFloat = 3
            let barWidth = max(1.5, (size.width - spacing * CGFloat(count - 1)) / CGFloat(count))
            for (index, level) in levels.enumerated() {
                let height = max(4, size.height * CGFloat(level))
                let x = CGFloat(index) * (barWidth + spacing)
                let rect = CGRect(x: x, y: (size.height - height) / 2, width: barWidth, height: height)
                // Older samples fade towards the left edge.
                let age = Double(index) / Double(count)
                context.fill(Path(roundedRect: rect, cornerRadius: barWidth / 2),
                             with: .color(color.opacity((0.25 + 0.75 * Double(level)) * (0.35 + 0.65 * age))))
            }
        }
        .accessibilityHidden(true)
    }
}

struct AIBadge: View {
    let text: String

    var body: some View {
        Label(text, systemImage: "sparkles")
            .font(.caption.weight(.medium))
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(Color.accentColor.opacity(0.12), in: Capsule())
            .foregroundStyle(Color.accentColor)
    }
}
