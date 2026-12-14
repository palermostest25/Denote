import AVFoundation
import Foundation

enum AudioToolsError: LocalizedError {
    case unreadable(String)
    case noAudioTrack
    case exportFailed(String)

    var errorDescription: String? {
        switch self {
        case .unreadable(let name): return "\(name) could not be read as audio."
        case .noAudioTrack: return "The file has no audio track."
        case .exportFailed(let detail): return "Audio export failed: \(detail)"
        }
    }
}

/// Stateless audio helpers. All work is async and never runs on the main thread's critical path.
enum AudioTools {
    /// Duration in seconds, or nil if the file is not readable audio (e.g. a segment truncated by a crash).
    static func duration(of url: URL) async -> Double? {
        let asset = AVURLAsset(url: url)
        guard let tracks = try? await asset.loadTracks(withMediaType: .audio), !tracks.isEmpty,
              let duration = try? await asset.load(.duration) else { return nil }
        let seconds = duration.seconds
        return seconds.isFinite && seconds > 0 ? seconds : nil
    }

    /// Filters to readable files and returns their durations.
    static func readableSegments(_ urls: [URL]) async -> [(url: URL, duration: Double)] {
        var out: [(URL, Double)] = []
        for url in urls {
            if let d = await duration(of: url) { out.append((url, d)) }
        }
        return out
    }

    /// Builds a gapless composition from ordered audio files.
    static func composition(of urls: [URL]) async throws -> AVMutableComposition {
        let composition = AVMutableComposition()
        guard let track = composition.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else {
            throw AudioToolsError.noAudioTrack
        }
        var cursor = CMTime.zero
        for url in urls {
            let asset = AVURLAsset(url: url)
            guard let source = try await asset.loadTracks(withMediaType: .audio).first else { continue }
            let range = try await source.load(.timeRange)
            try track.insertTimeRange(range, of: source, at: cursor)
            cursor = cursor + range.duration
        }
        return composition
    }

    /// Exports `urls` (optionally limited to a time range) as a single AAC .m4a.
    static func exportM4A(from urls: [URL], to output: URL, timeRange: CMTimeRange? = nil) async throws {
        let composition = try await composition(of: urls)
        try? FileManager.default.removeItem(at: output)
        guard let session = AVAssetExportSession(asset: composition, presetName: AVAssetExportPresetAppleM4A) else {
            throw AudioToolsError.exportFailed("No export session")
        }
        if let timeRange { session.timeRange = timeRange }
        do {
            try await session.export(to: output, as: .m4a)
        } catch {
            throw AudioToolsError.exportFailed(error.localizedDescription)
        }
    }

    /// Merges recorded segments into one file. Returns the merged file's duration.
    /// Segments are only deleted by the caller after the merged file is verified.
    static func merge(segments: [URL], into output: URL) async throws -> Double {
        try await exportM4A(from: segments, to: output)
        guard let merged = await duration(of: output) else {
            throw AudioToolsError.unreadable(output.lastPathComponent)
        }
        return merged
    }

    /// Splits audio into consecutive chunk files of at most `chunkSeconds`, for engines with length limits.
    /// Returns (fileURL, startOffsetSeconds) pairs. Callers must delete the returned files.
    static func split(_ urls: [URL], chunkSeconds: Double, into directory: URL) async throws -> [(url: URL, offset: Double)] {
        let total = try await composition(of: urls).duration.seconds
        guard total.isFinite, total > 0 else { throw AudioToolsError.noAudioTrack }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        var chunks: [(URL, Double)] = []
        var start = 0.0
        var index = 0
        while start < total - 0.05 {
            try Task.checkCancellation()
            let length = min(chunkSeconds, total - start)
            let out = directory.appendingPathComponent(String(format: "chunk-%04d.m4a", index))
            let range = CMTimeRange(start: CMTime(seconds: start, preferredTimescale: 600),
                                    duration: CMTime(seconds: length, preferredTimescale: 600))
            try await exportM4A(from: urls, to: out, timeRange: range)
            chunks.append((out, start))
            start += length
            index += 1
        }
        return chunks
    }
}
