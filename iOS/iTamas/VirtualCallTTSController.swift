import AVFoundation
import CallKit
import Foundation

enum VirtualCallTTSError: LocalizedError {
    case invalidPayload

    var errorDescription: String? {
        switch self {
        case .invalidPayload: return "Virtual caller has nothing to report"
        }
    }
}

/// Dashboard local media source for virtual incoming calls. CallKit is still responsible for system call lifecycle and audio routing,
/// But answering/hanging up does not send AT to the module, nor does it establish a public network PCM session.
@MainActor
final class VirtualCallTTSController: NSObject, AVSpeechSynthesizerDelegate {
    static let shared = VirtualCallTTSController()

    private let synthesizer = AVSpeechSynthesizer()
    private(set) var call: IncomingVoIPCall?
    private var started = false

    var isPrepared: Bool { call?.isVirtual == true }

    private override init() {
        super.init()
        synthesizer.delegate = self
        synthesizer.usesApplicationAudioSession = true
    }

    func prepare(_ incoming: IncomingVoIPCall) throws {
        guard incoming.isVirtual, incoming.ttsText?.isEmpty == false else {
            throw VirtualCallTTSError.invalidPayload
        }
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
        call = incoming
        started = false
    }

    /// Broadcasts can only be started after CXProvider activates the AVAudioSession of CallKit.
    func start() {
        guard !started, let text = call?.ttsText else { return }
        started = true
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "en-US")
        utterance.rate = AVSpeechUtteranceDefaultSpeechRate * 0.92
        utterance.preUtteranceDelay = 0.18
        synthesizer.speak(utterance)
    }

    func setMuted(_ muted: Bool) {
        if muted {
            _ = synthesizer.pauseSpeaking(at: .immediate)
        } else if synthesizer.isPaused {
            _ = synthesizer.continueSpeaking()
        }
    }

    func stop() {
        if synthesizer.isSpeaking {
            synthesizer.stopSpeaking(at: .immediate)
        }
        call = nil
        started = false
    }

    nonisolated func speechSynthesizer(
        _ synthesizer: AVSpeechSynthesizer,
        didFinish utterance: AVSpeechUtterance
    ) {
        Task { @MainActor in
            guard VirtualCallTTSController.shared.isPrepared else { return }
            // Broadcast completion is equivalent to the end of the distal; CallKit removes media status by didDeactivate.
            CallKitController.shared.reportCurrentCallEnded(reason: .remoteEnded)
        }
    }
}
