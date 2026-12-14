import AVFoundation
import Foundation

/// Abstraction over the audio capture backend so the recorder state machine is testable without a microphone.
protocol RecordingBackend: AnyObject {
    /// Called (on any thread) when the list of finalized + in-progress segment names changes.
    var onSegmentsChanged: (([String]) -> Void)? { get set }
    /// Seconds of audio written so far across all segments.
    var recordedDuration: Double { get }
    /// Normalized input level 0...1 of the latest buffer.
    var currentLevel: Float { get }
    /// All segment file names written (in order), including the one in progress.
    var segmentNames: [String] { get }

    func start(directory: URL) throws
    func pause()
    func resume() throws
    /// Called after an interruption or media-services reset; must leave existing segments intact.
    func suspendForInterruption()
    func rebuildAfterReset()
    /// Finalizes every segment. After this the backend cannot be restarted.
    func stop()
}

enum RecordingBackendError: LocalizedError {
    case noInput
    case cannotCreateFile(String)

    var errorDescription: String? {
        switch self {
        case .noInput: return "No audio input is available."
        case .cannotCreateFile(let detail): return "Could not create the audio file (\(detail))."
        }
    }
}

/// Records with AVAudioEngine into gapless ~60-second AAC (.m4a) segments. Closed segments are always
/// valid files, so a crash or termination loses at most the segment in progress.
final class AudioEngineRecorder: RecordingBackend, @unchecked Sendable {
    var onSegmentsChanged: (([String]) -> Void)?
    let segmentDuration: Double

    private var engine = AVAudioEngine()
    private let lock = NSLock()
    private var directory: URL?
    private var file: AVAudioFile?
    private var converter: AVAudioConverter?
    private var framesInSegment: AVAudioFramePosition = 0
    private var segmentSampleRate: Double = 48_000
    private var completedDuration: Double = 0
    private var names: [String] = []
    private var writing = false
    /// True while paused by the user: the input keeps running (not written) so resume works from the background.
    private var keepInputRunning = false
    private var level: Float = 0
    private var configObserver: NSObjectProtocol?
    private var stopped = false

    init(segmentDuration: Double = 60) {
        self.segmentDuration = segmentDuration
    }

    deinit {
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
    }

    var recordedDuration: Double {
        lock.lock(); defer { lock.unlock() }
        return completedDuration + Double(framesInSegment) / max(segmentSampleRate, 1)
    }

    var currentLevel: Float {
        lock.lock(); defer { lock.unlock() }
        return level
    }

    var segmentNames: [String] {
        lock.lock(); defer { lock.unlock() }
        return names
    }

    func start(directory: URL) throws {
        lock.lock()
        self.directory = directory
        lock.unlock()
        try startEngine()
        lock.lock(); writing = true; lock.unlock()
        observeConfigurationChanges()
    }

    /// Stops writing but keeps the input running, so Denote stays active in the background and can
    /// resume instantly from the Lock Screen, Dynamic Island or a Shortcut.
    func pause() {
        lock.lock(); writing = false; keepInputRunning = true; lock.unlock()
    }

    func resume() throws {
        if !engine.isRunning {
            try startEngine()
        }
        lock.lock(); writing = true; lock.unlock()
    }

    func suspendForInterruption() {
        lock.lock()
        writing = false
        keepInputRunning = false
        // Close the segment so audio captured so far is durable even if we never resume.
        closeSegmentLocked()
        lock.unlock()
        engine.pause()
    }

    func rebuildAfterReset() {
        lock.lock()
        writing = false
        closeSegmentLocked()
        lock.unlock()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        engine = AVAudioEngine()
        observeConfigurationChanges()
    }

    func stop() {
        lock.lock()
        writing = false
        stopped = true
        lock.unlock()
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        lock.lock()
        closeSegmentLocked()
        lock.unlock()
        if let configObserver { NotificationCenter.default.removeObserver(configObserver) }
        configObserver = nil
    }

    // MARK: - Engine

    private func startEngine() throws {
        let input = engine.inputNode
        let format = input.outputFormat(forBus: 0)
        guard format.sampleRate > 0, format.channelCount > 0 else { throw RecordingBackendError.noInput }
        input.removeTap(onBus: 0)
        // nil = use the bus's current hardware format, which avoids format-mismatch exceptions after route changes.
        input.installTap(onBus: 0, bufferSize: 4096, format: nil) { [weak self] buffer, _ in
            self?.process(buffer)
        }
        engine.prepare()
        try engine.start()
    }

    private func observeConfigurationChanges() {
        configObserver = NotificationCenter.default.addObserver(
            forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil
        ) { [weak self] _ in
            self?.handleConfigurationChange()
        }
    }

    /// Route changes (e.g. headset connected) can change the input format. Start a fresh segment in the
    /// new format and keep recording if we were recording.
    private func handleConfigurationChange() {
        lock.lock()
        let wasWriting = writing || keepInputRunning
        closeSegmentLocked()
        let isStopped = stopped
        lock.unlock()
        guard !isStopped else { return }
        engine.inputNode.removeTap(onBus: 0)
        if wasWriting {
            try? startEngine()
        }
    }

    // MARK: - Writing (tap thread)

    private func process(_ buffer: AVAudioPCMBuffer) {
        let rms = Self.rmsLevel(buffer)
        lock.lock()
        defer { lock.unlock() }
        level = rms
        guard writing, !stopped else { return }
        do {
            if file == nil { try openSegmentLocked(inputFormat: buffer.format) }
            guard let file else { return }
            let output: AVAudioPCMBuffer
            if let converter {
                let ratio = file.processingFormat.sampleRate / buffer.format.sampleRate
                let capacity = AVAudioFrameCount(Double(buffer.frameLength) * ratio) + 32
                guard let converted = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: capacity) else { return }
                var consumed = false
                var error: NSError?
                converter.convert(to: converted, error: &error) { _, status in
                    if consumed {
                        status.pointee = .noDataNow
                        return nil
                    }
                    consumed = true
                    status.pointee = .haveData
                    return buffer
                }
                if error != nil { return }
                output = converted
            } else {
                output = buffer
            }
            try file.write(from: output)
            framesInSegment += AVAudioFramePosition(output.frameLength)
            if Double(framesInSegment) / segmentSampleRate >= segmentDuration {
                closeSegmentLocked()
            }
        } catch {
            // Drop this buffer; the next buffer will try to open a new segment.
            closeSegmentLocked()
        }
    }

    private func openSegmentLocked(inputFormat: AVAudioFormat) throws {
        guard let directory else { return }
        let name = String(format: "segment-%04d.m4a", names.count + 1)
        let url = directory.appendingPathComponent(name)
        let sampleRate = min(inputFormat.sampleRate, 48_000)
        var settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: sampleRate,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 64_000,
        ]
        let newFile: AVAudioFile
        do {
            newFile = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        } catch {
            settings.removeValue(forKey: AVEncoderBitRateKey)
            do {
                newFile = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
            } catch {
                throw RecordingBackendError.cannotCreateFile(error.localizedDescription)
            }
        }
        try? FileManager.default.setAttributes([.protectionKey: FileStore.fileProtection], ofItemAtPath: url.path)
        let processing = newFile.processingFormat
        if inputFormat == processing {
            converter = nil
        } else {
            converter = AVAudioConverter(from: inputFormat, to: processing)
        }
        file = newFile
        segmentSampleRate = processing.sampleRate
        framesInSegment = 0
        names.append(name)
        let snapshot = names
        let callback = onSegmentsChanged
        DispatchQueue.main.async { callback?(snapshot) }
    }

    private func closeSegmentLocked() {
        guard let file else { return }
        file.close()
        self.file = nil
        converter = nil
        completedDuration += Double(framesInSegment) / max(segmentSampleRate, 1)
        framesInSegment = 0
    }

    static func rmsLevel(_ buffer: AVAudioPCMBuffer) -> Float {
        guard let data = buffer.floatChannelData, buffer.frameLength > 0 else { return 0 }
        let samples = data[0]
        let n = Int(buffer.frameLength)
        var sum: Float = 0
        for i in 0..<n { sum += samples[i] * samples[i] }
        let rms = sqrt(sum / Float(n))
        // Map roughly -50 dB...0 dB to 0...1.
        let db = 20 * log10(max(rms, 0.000_01))
        return max(0, min(1, (db + 50) / 50))
    }
}
