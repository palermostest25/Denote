import AVFoundation
import Foundation

@MainActor
final class PlaybackController: ObservableObject {
    @Published private(set) var isPlaying = false
    @Published private(set) var currentTime: Double = 0
    @Published private(set) var duration: Double = 0
    @Published private(set) var isReady = false
    @Published private(set) var loadError: String?
    @Published var rate: Float = 1.0 {
        didSet { if isPlaying { player?.rate = rate } }
    }

    static let rates: [Float] = [0.75, 1.0, 1.25, 1.5, 1.75, 2.0]

    private var player: AVPlayer?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private let session: AudioSessionControlling
    private var loadedFiles: [URL] = []

    private let isRecording: () -> Bool

    init(session: AudioSessionControlling, isRecording: @escaping () -> Bool = { false }) {
        self.session = session
        self.isRecording = isRecording
    }

    private func deactivateIfIdle() {
        if !isRecording() { session.deactivate() }
    }

    func load(urls: [URL]) async {
        guard urls != loadedFiles || player == nil else { return }
        teardown()
        loadedFiles = urls
        isReady = false
        loadError = nil
        guard !urls.isEmpty else {
            loadError = "No audio files are available for this recording."
            return
        }
        do {
            let composition = try await AudioTools.composition(of: urls)
            let item = AVPlayerItem(asset: composition)
            item.audioTimePitchAlgorithm = .timeDomain
            let player = AVPlayer(playerItem: item)
            self.player = player
            duration = composition.duration.seconds.isFinite ? composition.duration.seconds : 0
            timeObserver = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.1, preferredTimescale: 600), queue: .main) { [weak self] time in
                Task { @MainActor in self?.currentTime = time.seconds }
            }
            endObserver = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    self?.isPlaying = false
                    self?.deactivateIfIdle()
                }
            }
            isReady = true
        } catch {
            loadError = "Audio could not be loaded: \(error.localizedDescription)"
        }
    }

    func togglePlay() {
        isPlaying ? pause() : play()
    }

    func play() {
        guard let player else { return }
        // While recording, keep the record session (it already allows playback).
        if !isRecording() { try? session.activateForPlayback() }
        if duration > 0, currentTime >= duration - 0.05 { seek(to: 0) }
        player.playImmediately(atRate: rate)
        isPlaying = true
    }

    func pause() {
        player?.pause()
        isPlaying = false
    }

    func seek(to seconds: Double) {
        let clamped = max(0, min(seconds, duration))
        currentTime = clamped
        player?.seek(to: CMTime(seconds: clamped, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
    }

    func skip(by seconds: Double) {
        seek(to: currentTime + seconds)
    }

    func stop() {
        pause()
        if isPlaying == false { deactivateIfIdle() }
    }

    func teardown() {
        if let timeObserver { player?.removeTimeObserver(timeObserver) }
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        timeObserver = nil
        endObserver = nil
        player?.pause()
        player = nil
        isPlaying = false
        currentTime = 0
        loadedFiles = []
    }
}
