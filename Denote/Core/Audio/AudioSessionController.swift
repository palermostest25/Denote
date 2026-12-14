import AVFoundation
import Foundation

enum MicrophonePermission: Equatable {
    case undetermined
    case granted
    case denied
}

protocol AudioSessionControlling: AnyObject {
    var microphonePermission: MicrophonePermission { get }
    func requestMicrophonePermission() async -> Bool
    func activateForRecording() throws
    func activateForPlayback() throws
    func deactivate()
    var currentInputName: String { get }
}

final class LiveAudioSession: AudioSessionControlling {
    var microphonePermission: MicrophonePermission {
        switch AVAudioApplication.shared.recordPermission {
        case .granted: return .granted
        case .denied: return .denied
        default: return .undetermined
        }
    }

    func requestMicrophonePermission() async -> Bool {
        await AVAudioApplication.requestRecordPermission()
    }

    func activateForRecording() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetoothHFP])
        try session.setActive(true)
    }

    func activateForPlayback() throws {
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playback, mode: .spokenAudio)
        try session.setActive(true)
    }

    func deactivate() {
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    var currentInputName: String {
        AVAudioSession.sharedInstance().currentRoute.inputs.first?.portName ?? "Microphone"
    }
}
