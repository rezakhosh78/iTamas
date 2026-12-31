import AVFoundation
import AudioToolbox
import UIKit
import Network

enum CallEndBeepPreference {
    static let key = "itamas.call-end-beep-enabled"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }

    static func setEnabled(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: key)
    }
}

enum CallRingtonePreference {
    static let sim1Key = "itamas.call-ringtone.sim1"
    static let sim2Key = "itamas.call-ringtone.sim2"
    static let defaultValue = "system"
    static let customOptionID = "custom"
    private static let customFileKeySIM1 = "itamas.call-ringtone.custom-file.sim1"
    private static let customFileKeySIM2 = "itamas.call-ringtone.custom-file.sim2"
    private static let customNameKeySIM1 = "itamas.call-ringtone.custom-name.sim1"
    private static let customNameKeySIM2 = "itamas.call-ringtone.custom-name.sim2"

    enum CustomImportError: LocalizedError {
        case unreadableAudio
        case conversionFailed

        var errorDescription: String? {
            switch self {
            case .unreadableAudio:
                return dashboardText("Could not open the selected audio file.", "باز کردن فایل صوتی انتخاب‌شده ممکن نبود.")
            case .conversionFailed:
                return dashboardText("Could not convert this audio file for CallKit ringtone.", "تبدیل این فایل صوتی برای زنگ تماس ممکن نشد.")
            }
        }
    }

    struct Option: Identifiable, Equatable {
        let id: String
        let englishTitle: String
        let persianTitle: String
        let fileName: String?
        let isLongRingtone: Bool
        let englishSubtitle: String?
        let persianSubtitle: String?
    }

    static let ringtoneOptions: [Option] = [
        Option(id: "system", englishTitle: "iOS Default", persianTitle: "پیش‌فرض iOS", fileName: nil, isLongRingtone: true, englishSubtitle: "System ringtone", persianSubtitle: "زنگ پیش‌فرض سیستم"),
        Option(id: "aurora", englishTitle: "Aurora", persianTitle: "آرورا", fileName: "ringtone-aurora.caf", isLongRingtone: true, englishSubtitle: "Modern glassy chime · 10s", persianSubtitle: "ملودی مدرن و شفاف · ۱۰ ثانیه"),
        Option(id: "marimba", englishTitle: "Marimba Pulse", persianTitle: "ماریمبا", fileName: "ringtone-marimba.caf", isLongRingtone: true, englishSubtitle: "Upbeat wooden rhythm · 8s", persianSubtitle: "ریتم شاد چوبی · ۸ ثانیه"),
        Option(id: "persian_harp", englishTitle: "Persian Strings", persianTitle: "نوای ایرانی", fileName: "ringtone-persian-harp.caf", isLongRingtone: true, englishSubtitle: "Santur & setar melody · 10s", persianSubtitle: "ملودی سنتور و سه‌تار · ۱۰ ثانیه"),
        Option(id: "horizon", englishTitle: "Horizon Chime", persianTitle: "افق", fileName: "ringtone-horizon.caf", isLongRingtone: true, englishSubtitle: "Warm electric piano · 9s", persianSubtitle: "پیانو الکتریک گرم · ۹ ثانیه"),
        Option(id: "classic_ring", englishTitle: "Classic Ring", persianTitle: "زنگ کلاسیک", fileName: "ringtone-classic-bell.caf", isLongRingtone: true, englishSubtitle: "Crisp telephone bell · 8s", persianSubtitle: "زنگ تلفن کلاسیک و رسا · ۸ ثانیه"),
        Option(id: "crystal", englishTitle: "Crystal Cascade", persianTitle: "کریستال", fileName: "ringtone-crystal.caf", isLongRingtone: true, englishSubtitle: "Bright sparkling bells · 9s", persianSubtitle: "زنگوله‌های شفاف و پرانرژی · ۹ ثانیه"),
        Option(id: "midnight", englishTitle: "Midnight Pulse", persianTitle: "نیمه‌شب", fileName: "ringtone-midnight.caf", isLongRingtone: true, englishSubtitle: "Smooth calm synth · 10s", persianSubtitle: "ملودی آرام و مدرن · ۱۰ ثانیه"),
        Option(id: "executive", englishTitle: "Executive Pulse", persianTitle: "تایم کاری", fileName: "ringtone-digital-triad.caf", isLongRingtone: true, englishSubtitle: "Clear 3-note work chime · 8s", persianSubtitle: "مناسب خط کاری · ۸ ثانیه"),
    ]

    static let shortToneOptions: [Option] = [
        Option(id: "itamas", englishTitle: "iTamas", persianTitle: "آی‌تماس", fileName: "iTamasTextTone.caf", isLongRingtone: false, englishSubtitle: nil, persianSubtitle: nil),
        Option(id: "santur", englishTitle: "Santur", persianTitle: "سنتور", fileName: "itell-santur.caf", isLongRingtone: false, englishSubtitle: nil, persianSubtitle: nil),
        Option(id: "tar", englishTitle: "Tar", persianTitle: "تار", fileName: "itell-tar.caf", isLongRingtone: false, englishSubtitle: nil, persianSubtitle: nil),
        Option(id: "daf", englishTitle: "Daf", persianTitle: "دف", fileName: "itell-daf.caf", isLongRingtone: false, englishSubtitle: nil, persianSubtitle: nil),
        Option(id: "kalimba", englishTitle: "Kalimba", persianTitle: "کالیمبا", fileName: "itell-kalimba.caf", isLongRingtone: false, englishSubtitle: nil, persianSubtitle: nil),
        Option(id: "glass", englishTitle: "Glass", persianTitle: "شیشه", fileName: "itell-glass.caf", isLongRingtone: false, englishSubtitle: nil, persianSubtitle: nil),
        Option(id: "bubble", englishTitle: "Bubble", persianTitle: "حباب", fileName: "itell-bubble.caf", isLongRingtone: false, englishSubtitle: nil, persianSubtitle: nil),
        Option(id: "drop", englishTitle: "Drop", persianTitle: "قطره", fileName: "itell-drop.caf", isLongRingtone: false, englishSubtitle: nil, persianSubtitle: nil),
        Option(id: "space", englishTitle: "Space", persianTitle: "فضا", fileName: "itell-space.caf", isLongRingtone: false, englishSubtitle: nil, persianSubtitle: nil),
        Option(id: "sparrow", englishTitle: "Sparrow", persianTitle: "گنجشک", fileName: "itell-sparrow.caf", isLongRingtone: false, englishSubtitle: nil, persianSubtitle: nil),
        Option(id: "telegraph", englishTitle: "Telegraph", persianTitle: "تلگراف", fileName: "itell-telegraph.caf", isLongRingtone: false, englishSubtitle: nil, persianSubtitle: nil),
    ]

    static let options: [Option] = ringtoneOptions + shortToneOptions

    static func key(forSlot slotIndex: Int?) -> String {
        slotIndex == 1 ? sim2Key : sim1Key
    }

    private static func customFileKey(forSlot slotIndex: Int?) -> String {
        slotIndex == 1 ? customFileKeySIM2 : customFileKeySIM1
    }

    private static func customNameKey(forSlot slotIndex: Int?) -> String {
        slotIndex == 1 ? customNameKeySIM2 : customNameKeySIM1
    }

    static func librarySoundsDirectory() -> URL {
        let lib = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        let dir = lib.appendingPathComponent("Sounds", isDirectory: true)
        if !FileManager.default.fileExists(atPath: dir.path) {
            try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    static func customFileName(forSlot slotIndex: Int?, defaults: UserDefaults = .standard) -> String? {
        guard let name = defaults.string(forKey: customFileKey(forSlot: slotIndex)), !name.isEmpty else {
            return nil
        }
        let url = librarySoundsDirectory().appendingPathComponent(name)
        return FileManager.default.fileExists(atPath: url.path) ? name : nil
    }

    static func customDisplayName(forSlot slotIndex: Int?, defaults: UserDefaults = .standard) -> String? {
        guard customFileName(forSlot: slotIndex, defaults: defaults) != nil else { return nil }
        if let saved = defaults.string(forKey: customNameKey(forSlot: slotIndex)), !saved.isEmpty {
            return saved
        }
        return dashboardText("Custom Audio", "آهنگ دلخواه")
    }

    static func selectedID(forSlot slotIndex: Int?, defaults: UserDefaults = .standard) -> String {
        let saved = defaults.string(forKey: key(forSlot: slotIndex)) ?? defaultValue
        if saved == customOptionID && customFileName(forSlot: slotIndex, defaults: defaults) != nil {
            return customOptionID
        }
        return options.contains(where: { $0.id == saved }) ? saved : defaultValue
    }

    static func option(for id: String) -> Option {
        options.first(where: { $0.id == id }) ?? options[0]
    }

    static func displayTitle(forSlot slotIndex: Int?, id: String, defaults: UserDefaults = .standard) -> String {
        if id == customOptionID, let name = customDisplayName(forSlot: slotIndex, defaults: defaults) {
            return name
        }
        let opt = option(for: id)
        return dashboardText(opt.englishTitle, opt.persianTitle)
    }

    static func callKitRingtoneFileName(forSlot slotIndex: Int?, defaults: UserDefaults = .standard) -> String? {
        let current = selectedID(forSlot: slotIndex, defaults: defaults)
        if current == customOptionID {
            return customFileName(forSlot: slotIndex, defaults: defaults)
        }
        return option(for: current).fileName
    }

    static func soundFileURL(forSlot slotIndex: Int?, id: String, defaults: UserDefaults = .standard) -> URL? {
        if id == customOptionID {
            guard let fileName = customFileName(forSlot: slotIndex, defaults: defaults) else { return nil }
            let url = librarySoundsDirectory().appendingPathComponent(fileName)
            return FileManager.default.fileExists(atPath: url.path) ? url : nil
        }
        guard let fileName = option(for: id).fileName else { return nil }
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        return Bundle.main.url(forResource: base, withExtension: ext)
    }

    static func removeCustomRingtone(forSlot slotIndex: Int, defaults: UserDefaults = .standard) {
        if let existing = defaults.string(forKey: customFileKey(forSlot: slotIndex)), !existing.isEmpty {
            let url = librarySoundsDirectory().appendingPathComponent(existing)
            try? FileManager.default.removeItem(at: url)
        }
        defaults.removeObject(forKey: customFileKey(forSlot: slotIndex))
        defaults.removeObject(forKey: customNameKey(forSlot: slotIndex))
        if defaults.string(forKey: key(forSlot: slotIndex)) == customOptionID {
            defaults.set(defaultValue, forKey: key(forSlot: slotIndex))
        }
    }

    /// Imports an audio file chosen from iPhone Files, converts & trims it to <= 29s
    /// 44.1 kHz mono 16-bit PCM .caf inside Library/Sounds/ so CallKit plays it natively.
    static func importCustomRingtone(from sourceURL: URL, forSlot slotIndex: Int, defaults: UserDefaults = .standard) throws -> String {
        let accessed = sourceURL.startAccessingSecurityScopedResource()
        defer { if accessed { sourceURL.stopAccessingSecurityScopedResource() } }

        let inputFile: AVAudioFile
        do {
            inputFile = try AVAudioFile(forReading: sourceURL)
        } catch {
            throw CustomImportError.unreadableAudio
        }

        let targetSampleRate: Double = 44_100
        let maxDurationSeconds: Double = 29.0
        let maxOutputFrames = AVAudioFrameCount(targetSampleRate * maxDurationSeconds)

        guard let processingFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32,
            sampleRate: targetSampleRate,
            channels: 1,
            interleaved: false
        ), let converter = AVAudioConverter(from: inputFile.processingFormat, to: processingFormat) else {
            throw CustomImportError.conversionFailed
        }

        let soundsDir = librarySoundsDirectory()
        let prefix = "custom-sim\(slotIndex + 1)-"
        if let existingFiles = try? FileManager.default.contentsOfDirectory(at: soundsDir, includingPropertiesForKeys: nil) {
            for f in existingFiles where f.lastPathComponent.hasPrefix(prefix) {
                try? FileManager.default.removeItem(at: f)
            }
        }

        let newFileName = "\(prefix)\(UUID().uuidString.prefix(8).lowercased()).caf"
        let destURL = soundsDir.appendingPathComponent(newFileName)
        let outputSettings: [String: Any] = [
            AVFormatIDKey: kAudioFormatLinearPCM,
            AVSampleRateKey: targetSampleRate,
            AVNumberOfChannelsKey: 1,
            AVLinearPCMBitDepthKey: 16,
            AVLinearPCMIsFloatKey: false,
            AVLinearPCMIsBigEndianKey: false,
            AVLinearPCMIsNonInterleaved: false
        ]

        let outputFile: AVAudioFile
        do {
            outputFile = try AVAudioFile(
                forWriting: destURL,
                settings: outputSettings,
                commonFormat: .pcmFormatFloat32,
                interleaved: false
            )
        } catch {
            throw CustomImportError.conversionFailed
        }

        let inputChunk: AVAudioFrameCount = 8_192
        let outputChunk: AVAudioFrameCount = 8_192
        var writtenFrames: AVAudioFrameCount = 0
        var reachedEOF = false

        while writtenFrames < maxOutputFrames && !reachedEOF {
            let remaining = maxOutputFrames - writtenFrames
            let desiredOut = min(outputChunk, remaining)
            guard let outBuf = AVAudioPCMBuffer(pcmFormat: processingFormat, frameCapacity: desiredOut) else {
                throw CustomImportError.conversionFailed
            }
            var conversionError: NSError?
            let status = converter.convert(to: outBuf, error: &conversionError) { _, outStatus in
                guard let inBuf = AVAudioPCMBuffer(pcmFormat: inputFile.processingFormat, frameCapacity: inputChunk) else {
                    outStatus.pointee = .endOfStream
                    return nil
                }
                do {
                    try inputFile.read(into: inBuf)
                    if inBuf.frameLength == 0 {
                        outStatus.pointee = .endOfStream
                        return nil
                    }
                    outStatus.pointee = .haveData
                    return inBuf
                } catch {
                    outStatus.pointee = .endOfStream
                    return nil
                }
            }
            if conversionError != nil {
                try? FileManager.default.removeItem(at: destURL)
                throw CustomImportError.conversionFailed
            }
            if outBuf.frameLength > 0 {
                // Smooth fade-out on the final 0.35s if hitting the 29s CallKit limit
                let fadeStart = maxOutputFrames > 15_435 ? (maxOutputFrames - 15_435) : 0
                if writtenFrames + outBuf.frameLength > fadeStart, let ch = outBuf.floatChannelData?[0] {
                    let count = Int(outBuf.frameLength)
                    for idx in 0..<count {
                        let globalPos = writtenFrames + AVAudioFrameCount(idx)
                        if globalPos >= fadeStart {
                            let progress = Float(globalPos - fadeStart) / Float(max(1, maxOutputFrames - fadeStart))
                            ch[idx] *= max(0, 1.0 - progress)
                        }
                    }
                }
                do {
                    try outputFile.write(from: outBuf)
                } catch {
                    try? FileManager.default.removeItem(at: destURL)
                    throw CustomImportError.conversionFailed
                }
                writtenFrames += outBuf.frameLength
            }
            if status == .endOfStream || outBuf.frameLength == 0 {
                reachedEOF = true
            }
        }

        guard writtenFrames > 0 else {
            try? FileManager.default.removeItem(at: destURL)
            throw CustomImportError.unreadableAudio
        }

        let displayName = sourceURL.deletingPathExtension().lastPathComponent
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = displayName.isEmpty ? dashboardText("Custom Audio", "آهنگ دلخواه") : displayName
        defaults.set(newFileName, forKey: customFileKey(forSlot: slotIndex))
        defaults.set(cleanTitle, forKey: customNameKey(forSlot: slotIndex))
        defaults.set(customOptionID, forKey: key(forSlot: slotIndex))
        return cleanTitle
    }
}

/// Converts Objective-C NSException throws (such as AVAudioEngine graph/state assertions during
/// CallKit route changes) into catchable Swift Errors instead of terminating the app process.
enum ObjCExceptionBridge {
    static func run(_ block: () throws -> Void) throws {
        var swiftError: Error?
        let objcError: Error? = withoutActuallyEscaping(block) { escapable in
            iTamasObjCGuard.execute {
                do {
                    try escapable()
                } catch {
                    swiftError = error
                }
            }
        }
        if let swiftError { throw swiftError }
        if let objcError { throw objcError }
    }
}

/// Keep the codec's 8 kHz rate out of VoiceProcessingIO's hardware bus.
enum CallAudioGraph {
    static func connectPlayback(_ player: AVAudioPlayerNode, engine: AVAudioEngine,
                                format: AVAudioFormat) throws {
        let hardware = engine.outputNode.inputFormat(forBus: 0)
        guard hardware.sampleRate > 0, hardware.channelCount > 0 else {
            throw VoiceAudioError.microphoneUnavailable
        }
        do {
            try ObjCExceptionBridge.run {
                engine.connect(engine.mainMixerNode, to: engine.outputNode, format: hardware)
            }
        } catch {
            // During rapid CallKit route switches the hardware format can change mid-connect;
            // fall back to letting AVAudioEngine negotiate the output format automatically.
            try ObjCExceptionBridge.run {
                engine.connect(engine.mainMixerNode, to: engine.outputNode, format: nil)
            }
        }
        try ObjCExceptionBridge.run {
            engine.connect(player, to: engine.mainMixerNode, format: format)
        }
    }

    static func installCapture(_ input: AVAudioInputNode, format: AVAudioFormat?,
                               block: @escaping AVAudioNodeTapBlock) throws {
        let rate = input.outputFormat(forBus: 0).sampleRate
        guard rate > 0, input.outputFormat(forBus: 0).channelCount > 0 else {
            throw VoiceAudioError.microphoneUnavailable
        }
        // Use the public tap API supported by the full iOS 16.3+ deployment range.
        // A nil format keeps the input node's negotiated I/O format.
        try ObjCExceptionBridge.run {
            input.installTap(onBus: 0, bufferSize: 1024, format: nil, block: block)
        }
    }
}

@MainActor
protocol CallToneOutput: AnyObject {
    var isPlaying: Bool { get }
    func play(_ data: Data, looping: Bool, volume: Float, configureSession: Bool) throws
    func stop(deactivateSession: Bool)
}

@MainActor
final class SystemCallToneOutput: CallToneOutput {
    private let receiverOnly: Bool
    private var player: AVAudioPlayer?
    private var selectedBuiltInInput = false
    private var systemSoundActive = false

    init(receiverOnly: Bool = false) {
        self.receiverOnly = receiverOnly
    }

    static func receiverRouteReady(_ ports: [AVAudioSession.Port]) -> Bool {
        ports == [.builtInReceiver]
    }

    var isPlaying: Bool { player?.isPlaying == true || systemSoundActive }

    func play(_ data: Data, looping: Bool, volume: Float, configureSession: Bool) throws {
        try play(data, looping: looping, volume: volume, configureSession: configureSession, allowSystemSoundFallback: true)
    }

    func play(_ data: Data, looping: Bool, volume: Float, configureSession: Bool, allowSystemSoundFallback: Bool) throws {
        systemSoundActive = false
        let session = AVAudioSession.sharedInstance()
        if configureSession {
            if receiverOnly {
                let isForegroundActive = Thread.isMainThread
                    ? (UIApplication.shared.applicationState == .active)
                    : false
                let currentOutputs = session.currentRoute.outputs.map { $0.portType }
                let externalAudioActive = currentOutputs.contains {
                    $0 == .bluetoothHFP || $0 == .bluetoothA2DP || $0 == .bluetoothLE
                        || $0 == .headphones || $0 == .carAudio
                }
                var configuredReceiver = false
                if isForegroundActive && !externalAudioActive {
                    do {
                        try session.setCategory(.playAndRecord, mode: .default, options: [])
                        try session.setActive(true)
                        try session.overrideOutputAudioPort(.none)
                        if let mic = session.availableInputs?.first(where: { $0.portType == .builtInMic }),
                           session.preferredInput?.uid != mic.uid {
                            try? session.setPreferredInput(mic)
                            selectedBuiltInInput = session.preferredInput?.uid == mic.uid
                        }
                        configuredReceiver = true
                    } catch {
                        configuredReceiver = false
                    }
                }
                if !configuredReceiver {
                    // On Lock Screen / background (or Bluetooth/AirPods), iOS rejects activating a
                    // fresh .playAndRecord session. Use .playback with .mixWithOthers so the finite
                    // call-end beep bypasses the Silent Switch and plays audibly on the Lock Screen!
                    do {
                        try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
                        try session.setActive(true)
                    } catch {
                        if allowSystemSoundFallback && !looping, playViaSystemSoundFallback(data) {
                            return
                        }
                        throw error
                    }
                }
            } else {
                try session.setCategory(.playback, mode: .default, options: [.duckOthers])
                try session.setActive(true)
            }
        }
        do {
            let player = try AVAudioPlayer(data: data)
            player.numberOfLoops = looping ? -1 : 0; player.volume = volume
            player.prepareToPlay()
            guard player.play() else { throw VoiceAudioError.tonePlaybackFailed }
            self.player = player
        } catch {
            if allowSystemSoundFallback && receiverOnly && !looping && playViaSystemSoundFallback(data) {
                return
            }
            throw error
        }
    }

    private func playViaSystemSoundFallback(_ data: Data) -> Bool {
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("itamas-call-end-cue-\(data.count).wav")
        do {
            if !FileManager.default.fileExists(atPath: url.path) {
                try data.write(to: url, options: .atomic)
            }
            var soundID: SystemSoundID = 0
            guard AudioServicesCreateSystemSoundID(url as CFURL, &soundID) == kAudioServicesNoError else {
                return false
            }
            systemSoundActive = true
            AudioServicesPlaySystemSoundWithCompletion(soundID) { [weak self] in
                AudioServicesDisposeSystemSoundID(soundID)
                DispatchQueue.main.async {
                    self?.systemSoundActive = false
                }
            }
            return true
        } catch {
            return false
        }
    }

    func stop(deactivateSession: Bool) {
        player?.stop(); player = nil
        systemSoundActive = false
        guard deactivateSession, !CallKitController.shared.audioSessionIsActive else { return }
        let session = AVAudioSession.sharedInstance()
        if selectedBuiltInInput {
            if session.preferredInput?.portType == .builtInMic { try? session.setPreferredInput(nil) }
            selectedBuiltInInput = false
        }
        try? session.setActive(false, options: .notifyOthersOnDeactivation)
    }
}

enum PCMRoute: Equatable, Sendable {
    case vowlan(endpoint: VoWLANEndpoint, credential: VoWLANCredential)

    var host: String {
        switch self {
        case let .vowlan(endpoint, _): return endpoint.host
        }
    }

    var port: UInt16 {
        switch self {
        case let .vowlan(endpoint, _): return endpoint.pcmPort
        }
    }

    var usesTLS: Bool {
        if case let .vowlan(endpoint, _) = self { return endpoint.usesTLS }
        return false
    }

    var requiresWiFi: Bool {
        if case let .vowlan(endpoint, _) = self { return !VoWLANNetworkRoutePolicy.usesSystemRouting(host: endpoint.host) }
        return false
    }

    var usesSystemRouting: Bool {
        if case let .vowlan(endpoint, _) = self { return VoWLANNetworkRoutePolicy.usesSystemRouting(host: endpoint.host) }
        return false
    }

    /// VPN wording is reserved for tailnet/CGNAT addresses, not every private LAN.
    var isOverlayHost: Bool {
        if case let .vowlan(endpoint, _) = self { return VoWLANNetworkRoutePolicy.isOverlayHost(endpoint.host) }
        return false
    }

    func earlyMediaHandshake(_ grant: EarlyMediaGrant) throws -> Data {
        guard case let .vowlan(_, credential) = self,
              grant.permits(agentID: grant.agentID, callID: grant.callID,
                  now: Int64(Date().timeIntervalSince1970 + credential.clockOffset)) else {
            throw VoWLANAuthError.invalidSecret
        }
        let binding = "\(grant.agentID)\n\(grant.callID)\n\(grant.sessionID)\n\(grant.expiresAt)\nrecvonly\ns16le-8000-mono"
        let signed = try VoWLANRequestSigner(credential: credential).sign(
            method: "PCM", path: "/v1/pcm/early-media", body: Data(binding.utf8))
        let payload = Data(binding.utf8).base64EncodedString()
        return Data("ITAMASEM1 \(signed.timestamp) \(signed.nonce) \(signed.signature) \(payload)\n".utf8)
    }

    func handshake() throws -> Data {
        switch self {
        case let .vowlan(_, credential): return try VoWLANPCMHandshake.make(credential: credential)
        }
    }
}

enum VoWLANPCMHandshake {
    static func make(
        credential: VoWLANCredential,
        timestamp: Int64? = nil,
        nonce: String = VoWLANRequestSigner.makeNonce()
    ) throws -> Data {
        let signed = try VoWLANRequestSigner(credential: credential).sign(
            method: "PCM", path: "/v1/pcm", body: Data(), timestamp: timestamp, nonce: nonce
        )
        return Data("ITAMASVWL1 \(signed.timestamp) \(signed.nonce) \(signed.signature)\n".utf8)
    }
}

final class PCMHandshakeSequence {
    private let makeHandshake: () throws -> Data

    init(makeHandshake: @escaping () throws -> Data) {
        self.makeHandshake = makeHandshake
    }

    func next() throws -> Data {
        try makeHandshake()
    }
}

enum SpeakerRoutePolicy {
    static let retryDelays: [TimeInterval] = [0, 0.15, 0.35, 0.7, 1.2]
    static let routeVerificationDelay: TimeInterval = 0.08

    static func toggledTarget(
        currentRouteIsSpeaker: Bool,
        pendingTarget: Bool? = nil
    ) -> Bool {
        !(pendingTarget ?? currentRouteIsSpeaker)
    }

    static func routeMatches(requestedSpeaker: Bool, currentRouteIsSpeaker: Bool) -> Bool {
        requestedSpeaker == currentRouteIsSpeaker
    }

    static func requestedSpeakerAfterSystemRouteChange(
        requestedSpeaker: Bool,
        observedRouteIsSpeaker: Bool
    ) -> Bool {
        // observedRouteIsSpeaker is deliberately not adopted: CallKit can briefly expose the
        // previous playback route while activating a new call. Only the user's button changes
        // the requested override.
        _ = observedRouteIsSpeaker
        return requestedSpeaker
    }
}

/// Manage bi-directional call audio between iPhone/iPad built-in microphone, speaker and VoWLAN network PCM.
enum CallAudioRouteKind: Equatable, Sendable {
    case receiver
    case speaker
    case bluetooth(uid: String, name: String)
    case wiredHeadset(uid: String, name: String)

    var isExternal: Bool {
        switch self {
        case .bluetooth, .wiredHeadset: return true
        case .receiver, .speaker: return false
        }
    }

    var isBluetooth: Bool {
        if case .bluetooth = self { return true }
        return false
    }
}

struct CallAudioRouteOption: Identifiable, Equatable, Sendable {
    let id: String
    let kind: CallAudioRouteKind
    let title: String
    let systemImage: String
    let isActive: Bool

    static func bluetoothSymbol(for name: String, isCarAudio: Bool = false) -> String {
        if isCarAudio { return "car.fill" }
        let lower = name.lowercased()
        if lower.contains("airpods max") { return "airpodsmax" }
        if lower.contains("airpod") { return "airpodspro" }
        return "headphones"
    }
}

@MainActor
final class AudioSessionController: ObservableObject {
    @Published private(set) var active = false
    @Published private(set) var routeDescription = ""
    @Published private(set) var transportReady = false
    @Published private(set) var hasReceivedEarlyMedia = false
    @Published private(set) var diagnosticDescription = ""
    @Published private(set) var moduleDiagnosticDescription = ""
    @Published private(set) var speakerEnabled = false
    @Published private(set) var speakerRoutePending = false
    @Published private(set) var activeAudioRoute: CallAudioRouteKind = .receiver
    @Published private(set) var availableAudioRoutes: [CallAudioRouteOption] = []
    @Published var errorMessage: String?

    var hasExternalAudioRoute: Bool {
        availableAudioRoutes.contains { $0.kind.isExternal }
    }

    private var engine: AVAudioEngine?
    private(set) var sessionOwner: UUID?
    private(set) var receiveOnly = false
    private var earlyMediaLease: EarlyMediaLeaseState?
    private var earlyMediaClockOffset: TimeInterval = 0
    private var captureInstalled = false
    private(set) var voicemailNoMicMode = false
    private var syntheticUplinkTask: Task<Void, Never>?
    private var player: AVAudioPlayerNode?
    private var transport: NetworkPCMTransport?
    private var encoder: VoicePCMEncoder?
    private let toneOutput: any CallToneOutput
    // CallKit cleanup and idle polling stop the ringing player independently.
    private let disconnectOutput: any CallToneOutput
    var disconnectCuePlaying: Bool { disconnectOutput.isPlaying }
    private var currentCallTone: CallTone?
    private var pendingCallTone: (tone: CallTone, looping: Bool)?
    private var endedToneTask: Task<Void, Never>?
    private var toneRouteRestartTask: Task<Void, Never>?
    private var lastCallKitActivateAt: Date = .distantPast
    private var lastObservedToneOutputs: [AVAudioSession.Port] = []
    var hasCallTone: Bool { currentCallTone != nil }
    private var muted = false
    private var requestedSpeakerOverride = false
    private var requestedAudioRoute: CallAudioRouteKind?
    private var speakerRouteRetryTask: Task<Void, Never>?
    private var speakerRouteRetryID = UUID()
    private let applySpeakerOverride: (Bool) throws -> Void
    private let observesSpeakerOutput: () -> Bool
    private var sessionActivationManagedByCallKit = false
    private var routeChangeObserver: NSObjectProtocol?
    private var playbackQueue = PlaybackQueueTracker(maximumFrames: 4_000)
    private var startupUptime: TimeInterval = 0
    private var recordedFirstDownlink = false

    private func recordStartup(_ phase: String) {
        let elapsed = Int(max(0, ProcessInfo.processInfo.systemUptime - startupUptime) * 1_000)
        Task { await AgentVerboseTraceRecorder.shared.recordAudioStartup(
            phase: phase, elapsedMilliseconds: elapsed
        ) }
    }

    init(toneOutput: (any CallToneOutput)? = nil,
         disconnectOutput: (any CallToneOutput)? = nil,
         applySpeakerOverride: @escaping (Bool) throws -> Void = {
             try AVAudioSession.sharedInstance().overrideOutputAudioPort($0 ? .speaker : .none)
         }, observesSpeakerOutput: @escaping () -> Bool = {
             AVAudioSession.sharedInstance().currentRoute.outputs.contains { $0.portType == .builtInSpeaker }
         }) {
        self.toneOutput = toneOutput ?? SystemCallToneOutput()
        self.disconnectOutput = disconnectOutput ?? SystemCallToneOutput(
            receiverOnly: UIDevice.current.userInterfaceIdiom == .phone)
        self.applySpeakerOverride = applySpeakerOverride
        self.observesSpeakerOutput = observesSpeakerOutput
        // CallKitBluetooth or System Control Center can change the output route, and the button state must follow the real session.
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            // Snapshot at notification delivery, before an async hop or standby
            // activation changes the shared session again. Port types only: no
            // headset names, identifiers or audio are collected.
            let session = AVAudioSession.sharedInstance()
            let previous = notification.userInfo?[AVAudioSessionRouteChangePreviousRouteKey] as? AVAudioSessionRouteDescription
            let fields: [String: String] = [
                "reason": String((notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) ?? 0),
                "previous_outputs": previous?.outputs.map { $0.portType.rawValue }.joined(separator: ",") ?? "none",
                "outputs": session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ","),
                "inputs": session.currentRoute.inputs.map { $0.portType.rawValue }.joined(separator: ","),
                "category": session.category.rawValue,
                "mode": session.mode.rawValue,
                "category_options": String(session.categoryOptions.rawValue)
            ]
            Task { @MainActor [weak self] in
                self?.handleRouteChange(notification)
                await AgentVerboseTraceRecorder.shared.recordEvent(source: "APP", category: "audio-route",
                    phase: "route_changed", title: "System Audio Routing Changes", fields: fields)
            }
        }
    }

    deinit {
        if let routeChangeObserver {
            NotificationCenter.default.removeObserver(routeChangeObserver)
        }
    }

    var microphonePermissionIsUndetermined: Bool {
        if #available(iOS 17.0, *) {
            return AVAudioApplication.shared.recordPermission == .undetermined
        }
        return AVAudioSession.sharedInstance().recordPermission == .undetermined
    }

    func requestMicrophonePermission() async -> Bool {
        if #available(iOS 17.0, *) {
            return await AVAudioApplication.requestRecordPermission()
        }
        // iOS 16 still requests recording permissions through the AVAudioSession’s callback interface.
        return await withCheckedContinuation { continuation in
            AVAudioSession.sharedInstance().requestRecordPermission { granted in
                continuation.resume(returning: granted)
            }
        }
    }

    @discardableResult
    func activateForCall(
        route: PCMRoute,
        sessionAlreadyActive: Bool = false,
        owner: UUID = UUID(),
        earlyMedia: EarlyMediaGrant? = nil,
        isCurrent: () -> Bool = { true }
    ) async -> Bool {
        guard !Task.isCancelled, isCurrent() else { return false }
        guard !active else { return true }
        startupUptime = ProcessInfo.processInfo.systemUptime
        recordedFirstDownlink = false
        hasReceivedEarlyMedia = false
        recordStartup("phone_start")
        let receiveOnly = earlyMedia != nil
        let permission: Bool
        if receiveOnly { permission = true }
        else { permission = await requestMicrophonePermission() }
        // Authorization may outlive the call that asked for it.
        guard !Task.isCancelled, isCurrent() else { return false }
        guard permission else {
            recordStartup("failed")
            errorMessage = "Microphone permissions are required for two-way calls"
            return false
        }

        var startupPhase = "configure_session"
        do {
            let session = AVAudioSession.sharedInstance()
            sessionActivationManagedByCallKit = sessionAlreadyActive
            let noMicScreening = !receiveOnly && SmartVoicemailController.isMicSuppressed
            if receiveOnly || noMicScreening {
                if !sessionAlreadyActive { try session.setCategory(.playback, mode: .default) }
            } else { try configureCallAudioSession() }
            if !sessionAlreadyActive {
                try session.setActive(true, options: .notifyOthersOnDeactivation)
            }
            // Use the mickey by default for every call; only override output routes after the user actively turns on the speaker.
            if !receiveOnly || sessionAlreadyActive {
                try session.overrideOutputAudioPort(requestedSpeakerOverride ? .speaker : .none)
            }
            refreshRouteDescription()

            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            let encoder = VoicePCMEncoder()
            // The user may switch mute during permission popup or audio startup, and the new encoder must inherit the desired state.
            encoder.setMuted(muted)
            let earlyLease = earlyMedia.map(EarlyMediaLeaseState.init)
            let handshakeSequence = PCMHandshakeSequence {
                if let earlyLease { return try route.earlyMediaHandshake(earlyLease.current()) }
                return try route.handshake()
            }
            let transport = NetworkPCMTransport(
                host: NWEndpoint.Host(route.host),
                port: NWEndpoint.Port(rawValue: route.port)!,
                handshakeSequence: handshakeSequence,
                requiresWiFi: route.requiresWiFi,
                usesSystemRouting: route.usesSystemRouting,
                usesTLS: route.usesTLS,
                isOverlayHost: route.isOverlayHost,
                receiveOnly: receiveOnly,
                onPCM: { [weak self] pcm in
                    Task { @MainActor [weak self] in
                        guard self?.sessionOwner == owner else { return }
                        self?.schedulePlayback(pcm)
                    }
                },
                onEvent: { [weak self] event in
                    Task { @MainActor [weak self] in
                        guard self?.sessionOwner == owner else { return }
                        self?.handleTransportEvent(event)
                    }
                }
            )

            engine.attach(player)
            startupPhase = "enable_voice_processing"
            // Switching I/O must precede all fixed-rate graph connections.
            if !receiveOnly && !noMicScreening { try engine.inputNode.setVoiceProcessingEnabled(true) }
            guard let playbackFormat = AVAudioFormat(
                commonFormat: .pcmFormatFloat32,
                sampleRate: 8_000,
                channels: 1,
                interleaved: false
            ) else {
                throw VoiceAudioError.invalidPlaybackFormat
            }
            startupPhase = "connect_playback"
            try CallAudioGraph.connectPlayback(player, engine: engine, format: playbackFormat)

            if !receiveOnly && !noMicScreening {
            let input = engine.inputNode
            // Read the final input format only after enabling VoiceProcessingIO.
            let inputFormat = input.outputFormat(forBus: 0)
            guard inputFormat.channelCount > 0, inputFormat.sampleRate >= 8_000 else {
                throw VoiceAudioError.microphoneUnavailable
            }
            startupPhase = "install_capture_tap"
            try CallAudioGraph.installCapture(input, format: nil) {
                buffer, _ in
                let pcm = encoder.encode(buffer)
                if !pcm.isEmpty {
                    let outbound = SmartVoicemailController.interceptUplinkPCM(pcm)
                    CallRecordingEngine.feedUplinkPCM(outbound)
                    transport.sendPCM(outbound)
                }
            }

                captureInstalled = true
            }

            startupPhase = "start_engine"
            try ObjCExceptionBridge.run {
                engine.prepare()
                try engine.start()
                player.play()
            }
            recordStartup("engine_ready")

            self.engine = engine
            self.receiveOnly = receiveOnly
            self.voicemailNoMicMode = noMicScreening
            self.syntheticUplinkTask?.cancel()
            self.syntheticUplinkTask = nil
            if noMicScreening {
                self.syntheticUplinkTask = Task { @MainActor [weak self, weak engine] in
                    let silentChunk = Data(count: 320)
                    let clock = ContinuousClock()
                    var nextTick = clock.now
                    while !Task.isCancelled {
                        nextTick = nextTick.advanced(by: .milliseconds(20))
                        try? await clock.sleep(until: nextTick)
                        guard !Task.isCancelled, let self, let engine,
                              self.engine === engine, self.active,
                              self.voicemailNoMicMode, let activeTransport = self.transport else { return }
                        let outbound = SmartVoicemailController.interceptUplinkPCM(silentChunk)
                        CallRecordingEngine.feedUplinkPCM(outbound)
                        activeTransport.sendPCM(outbound)
                    }
                }
            }
            self.earlyMediaLease = earlyLease
            if case let .vowlan(_, credential) = route { earlyMediaClockOffset = credential.clockOffset }
            sessionOwner = owner
            self.player = player
            self.encoder = encoder
            self.transport = transport
            playbackQueue.reset()
            active = true
            transportReady = false
            routeDescription = route.isOverlayHost ? "Connecting to VPN Direct Voice..."
                : (route.requiresWiFi ? "Connecting VoWLAN Voice..." : "Is connecting module network voice...")
            diagnosticDescription = "\(DeviceContext.displayName) Audio Bridge No handshake yet"
            moduleDiagnosticDescription = ""
            errorMessage = nil
            if !receiveOnly { retryRequestedSpeakerRoute() }
            transport.start()
            return true
        } catch {
            let phase = startupPhase
            Task { await AgentVerboseTraceRecorder.shared.recordFailure(category: "vowlan", phase: phase, error: error) }
            recordStartup("failed")
            deactivate()
            errorMessage = "Unable to enable call audio:\(error.localizedDescription)"
            return false
        }
    }

    /// CallKit declares the voice category before executing the action, truly activated by the system then callback didActivate.
    func prepareForCallKit() throws {
        resetSpeakerPreferenceForNewCall()
        try configureCallAudioSession()
        try AVAudioSession.sharedInstance().overrideOutputAudioPort(.none)
        sessionActivationManagedByCallKit = true
    }

    func callKitDidActivate() {
        sessionActivationManagedByCallKit = true
        lastCallKitActivateAt = Date()
        lastObservedToneOutputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)
        toneRouteRestartTask?.cancel()
        toneRouteRestartTask = nil
        refreshRouteDescription()
        if let requested = requestedAudioRoute {
            retryRequestedAudioRoute(requested)
        } else {
            retryRequestedSpeakerRoute()
        }
        // Force-restart any looping ringback/ringtone once CallKit activates the
        // audio session: an AVAudioPlayer started before didActivate can report isPlaying==true
        // while staying silent until recreated on the active voiceChat session.
        resumeCallToneIfInterrupted(forceRestart: true)
    }

    func callKitDidDeactivate() {
        sessionActivationManagedByCallKit = false
        if let tone = currentCallTone, tone.isFiniteEndCue {
            // Preserve the call-ended cue across CallKit deactivation; if CallKit silenced it,
            // replay it cleanly on our standalone playback session so it is always audible.
            if !toneOutput.isPlaying {
                playCallTone(tone, looping: false, forceRestart: true)
            }
            return
        }
        stopCallTone(deactivateSession: false)
    }

    /// Re-starts a looping call tone (such as outgoing ringback) if CallKit session activation
    /// or an audio route change paused or silenced the underlying AVAudioPlayer while still dialing.
    func resumeCallToneIfInterrupted(forceRestart: Bool = false) {
        guard !active, let tone = currentCallTone ?? pendingCallTone?.tone else { return }
        switch tone {
        case .outgoingWaiting, .incoming:
            if forceRestart || !toneOutput.isPlaying {
                playCallTone(tone, looping: true, forceRestart: forceRestart)
            }
        case .outgoingEnded, .callEndedLocal, .callEndedRemote, .preview:
            break
        }
    }

    func setMuted(_ muted: Bool) {
        self.muted = muted
        encoder?.setMuted(muted)
    }

    /// Play the call or call out wait tone according to the module’s call status, and immediately give way to the network PCM.
    func updateCallTone(for call: CallRecord?) {
        guard !active else {
            // Keep the existing waiting tone until the early stream actually
            // delivers PCM. A lease/ACK alone is not an audible announcement.
            if receiveOnly, !hasReceivedEarlyMedia { return }
            stopCallTone()
            return
        }
        guard let call else {
            // Setup page audition is not a call state, idle polling cannot be stopped in advance.
            if case .preview? = currentCallTone { return }
            if currentCallTone?.isFiniteEndCue == true { return }
            stopCallTone()
            return
        }

        if call.direction == "incoming", ["incoming", "waiting"].contains(call.state) {
            let ringtone = CallRingtonePreference.callKitRingtoneFileName(forSlot: call.physicalSIMIndex)
                ?? (UserDefaults.standard.string(forKey: "itamas.ringtone") ?? "Hero")
            playCallTone(.incoming(ringtone), looping: true)
        } else if call.direction != "incoming", ["dialing", "alerting"].contains(call.state) {
            playCallTone(.outgoingWaiting, looping: true)
        } else {
            stopCallTone()
        }
    }

    /// The caller already verified the nonce-bound response proof. Renewal may
    /// only update this exact receive-only audio owner and its pinned session.
    func renewEarlyMedia(_ grant: EarlyMediaGrant, owner: UUID) -> Bool {
        guard active, receiveOnly, sessionOwner == owner, let earlyMediaLease else { return false }
        return earlyMediaLease.renew(grant, now: Int64(Date().timeIntervalSince1970 + earlyMediaClockOffset))
    }

    /// The settings page only try it again, can’t loop infinitely like a real caller.
    func previewRingtone(named ringtone: String) {
        guard !active else { return }
        playCallTone(.preview(ringtone), looping: false)
    }

    func stopRingtonePreview() {
        guard case .preview? = currentCallTone else { return }
        stopCallTone()
    }

    func playOutgoingEndedTone() {
        guard CallEndBeepPreference.isEnabled(), !active else { return }
        playCallTone(.outgoingEnded, looping: false)
        endedToneTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .milliseconds(650)) } catch { return }
            guard let self, case .outgoingEnded? = self.currentCallTone else { return }
            self.stopCallTone() // release playback/ducking after the finite cue
        }
    }

    @discardableResult
    func playCallEndedTone(locallyEnded: Bool, allowSystemSoundFallback: Bool = false) -> Bool {
        guard CallEndBeepPreference.isEnabled(), !active else { return false }
        let tone: CallTone = locallyEnded ? .callEndedLocal : .callEndedRemote
        let useLiveCallKitSession = CallKitController.shared.audioSessionIsActive
        let data = SynthesizedCallTone.wavData(for: tone)
        do {
            if let systemOutput = disconnectOutput as? SystemCallToneOutput {
                try systemOutput.play(data,
                                      looping: false, volume: tone.volume,
                                      configureSession: !useLiveCallKitSession,
                                      allowSystemSoundFallback: allowSystemSoundFallback)
            } else {
                try disconnectOutput.play(data,
                                          looping: false, volume: tone.volume,
                                          configureSession: !useLiveCallKitSession)
            }
            return true
        } catch {
            disconnectOutput.stop(deactivateSession: false)
            return false
        }
    }

    func finishDisconnectCue(releasingSession: Bool) {
        disconnectOutput.stop(deactivateSession: releasingSession && !active && !toneOutput.isPlaying)
    }

    func stopCallTone(deactivateSession: Bool = true) {
        endedToneTask?.cancel(); endedToneTask = nil
        toneRouteRestartTask?.cancel(); toneRouteRestartTask = nil
        let hadTone = currentCallTone != nil || pendingCallTone != nil
        currentCallTone = nil
        pendingCallTone = nil
        // Idle polling calls this method repeatedly; no session in use in background standby cannot be deactivated without ringing.
        // After CallKit’s didActivate callback, the audio session can only be released by the system.
        toneOutput.stop(deactivateSession: hadTone && deactivateSession && !active && !sessionActivationManagedByCallKit)
    }

    /// Switches the output route of the current call; handing back to the system when turning off the speaker to select a mickey or connected Bluetooth device.
    func setSpeakerEnabled(_ enabled: Bool) {
        requestedAudioRoute = nil
        requestedSpeakerOverride = enabled
        recordSpeakerRoute("requested")
        speakerRoutePending = !SpeakerRoutePolicy.routeMatches(
            requestedSpeaker: enabled,
            currentRouteIsSpeaker: speakerEnabled
        )
        retryRequestedSpeakerRoute()
    }

    func toggleSpeakerRoute() {
        let pendingTarget = speakerRoutePending ? requestedSpeakerOverride : nil
        setSpeakerEnabled(SpeakerRoutePolicy.toggledTarget(
            currentRouteIsSpeaker: speakerEnabled,
            pendingTarget: pendingTarget
        ))
    }

    func refreshAudioRoutes() {
        refreshRouteDescription()
    }

    /// Native iPhone-style call output switching between Speaker, iPhone (Receiver), and Bluetooth/Wired Headset.
    func selectAudioRoute(_ target: CallAudioRouteKind) {
        requestedAudioRoute = target
        requestedSpeakerOverride = (target == .speaker)
        speakerRoutePending = activeAudioRoute != target
        retryRequestedAudioRoute(target)
    }

    private func retryRequestedAudioRoute(_ target: CallAudioRouteKind) {
        speakerRouteRetryTask?.cancel()
        let retryID = UUID()
        speakerRouteRetryID = retryID
        speakerRouteRetryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if speakerRouteRetryID == retryID {
                    speakerRoutePending = false
                    speakerRouteRetryTask = nil
                }
            }
            for delay in SpeakerRoutePolicy.retryDelays {
                guard !Task.isCancelled, requestedAudioRoute == target else { return }
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled, requestedAudioRoute == target else { return }
                do {
                    try applyAudioRoute(target)
                    let verifyDelay = (target.isBluetooth || activeAudioRoute.isBluetooth)
                        ? 0.35
                        : SpeakerRoutePolicy.routeVerificationDelay
                    try? await Task.sleep(for: .seconds(verifyDelay))
                    guard !Task.isCancelled, requestedAudioRoute == target else { return }
                    refreshRouteDescription()
                    if audioRouteMatches(target, observed: activeAudioRoute) {
                        recordAudioRouteSelection(target, phase: "confirmed")
                        return
                    }
                } catch {
                    recordAudioRouteSelection(target, phase: "retry_failed", error: error as NSError)
                }
            }
            refreshRouteDescription()
        }
    }

    private func applyAudioRoute(_ target: CallAudioRouteKind) throws {
        let session = AVAudioSession.sharedInstance()
        switch target {
        case .speaker:
            // Move input off Bluetooth HFP onto built-in mic before forcing Speaker so
            // iPhone's speaker + built-in mic are used (matching native iPhone Phone app).
            if let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                try? session.setPreferredInput(builtIn)
            }
            try applySpeakerOverride(true)
        case .receiver:
            // Only clear speaker override if currently routed to speaker; calling
            // overrideOutputAudioPort(.none) unnecessarily can snap iPhone back to BT HFP.
            if observesSpeakerOutput() {
                try applySpeakerOverride(false)
            }
            if let builtIn = session.availableInputs?.first(where: { $0.portType == .builtInMic }) {
                try session.setPreferredInput(builtIn)
            } else {
                try session.setPreferredInput(nil)
            }
        case let .bluetooth(uid, name):
            if observesSpeakerOutput() {
                try applySpeakerOverride(false)
            }
            let inputs = session.availableInputs ?? []
            let match = inputs.first(where: { $0.uid == uid })
                ?? inputs.first(where: { $0.portName == name && ($0.portType == .bluetoothHFP || $0.portType == .carAudio) })
                ?? inputs.first(where: { $0.portType == .bluetoothHFP || $0.portType == .carAudio })
            if let match {
                try session.setPreferredInput(match)
            } else {
                try session.setPreferredInput(nil)
            }
        case let .wiredHeadset(uid, name):
            if observesSpeakerOutput() {
                try applySpeakerOverride(false)
            }
            let inputs = session.availableInputs ?? []
            let match = inputs.first(where: { $0.uid == uid })
                ?? inputs.first(where: { $0.portName == name && $0.portType == .headsetMic })
                ?? inputs.first(where: { $0.portType == .headsetMic })
            try session.setPreferredInput(match)
        }
    }

    private func audioRouteMatches(_ target: CallAudioRouteKind, observed: CallAudioRouteKind) -> Bool {
        switch (target, observed) {
        case (.speaker, .speaker), (.receiver, .receiver):
            return true
        case let (.bluetooth(tUID, tName), .bluetooth(oUID, oName)):
            return tUID == oUID || tName == oName
        case let (.wiredHeadset(tUID, tName), .wiredHeadset(oUID, oName)):
            return tUID == oUID || tName == oName
        default:
            return false
        }
    }

    private func recordAudioRouteSelection(_ target: CallAudioRouteKind, phase: String, error: NSError? = nil) {
        let session = AVAudioSession.sharedInstance()
        let targetName: String
        switch target {
        case .receiver: targetName = "receiver"
        case .speaker: targetName = "speaker"
        case .bluetooth: targetName = "bluetooth"
        case .wiredHeadset: targetName = "wired_headset"
        }
        var fields: [String: String] = [
            "target": targetName,
            "outputs": session.currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ","),
            "inputs": session.currentRoute.inputs.map { $0.portType.rawValue }.joined(separator: ",")
        ]
        if let error {
            fields["error_domain"] = error.domain
            fields["error_code"] = String(error.code)
        }
        Task {
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "APP", category: "call-audio",
                phase: "audio_route_" + phase,
                title: "Call Audio Route Switch",
                fields: fields, isFailure: error != nil
            )
        }
    }

    func resetSpeakerPreferenceForNewCall() {
        speakerRouteRetryTask?.cancel()
        speakerRouteRetryTask = nil
        requestedAudioRoute = nil
        requestedSpeakerOverride = false
        speakerRoutePending = false
        try? AVAudioSession.sharedInstance().setPreferredInput(nil)
        refreshRouteDescription()
    }

    /// There is a brief window between CallKit’s didActivate and AVAudioEngine actually booting.
    /// Switching within the window will get OSStatus-50, so leave the user selection and do a bounded retry.
    func retryRequestedSpeakerRoute() {
        let requested = requestedSpeakerOverride
        speakerRouteRetryTask?.cancel()
        let retryID = UUID()
        speakerRouteRetryID = retryID
        speakerRouteRetryTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if speakerRouteRetryID == retryID {
                    speakerRoutePending = false
                    speakerRouteRetryTask = nil
                }
            }
            for delay in SpeakerRoutePolicy.retryDelays {
                guard !Task.isCancelled, requestedSpeakerOverride == requested else { return }
                if delay > 0 { try? await Task.sleep(for: .seconds(delay)) }
                guard !Task.isCancelled, requestedSpeakerOverride == requested else { return }
                // Never call overrideOutputAudioPort(.none) when speaker is already off:
                // doing so resets a user-selected iPhone Receiver route back to Bluetooth HFP.
                if !requested && !observesSpeakerOutput() {
                    refreshRouteDescription()
                    recordSpeakerRoute("confirmed")
                    return
                }
                do {
                    try applySpeakerOverride(requested)
                    // API The return only indicates that the system accepted the request;currentRoute The switching is asynchronous.
                    // Wait for a very short confirmation window and then highlight the button with the real output port.
                    try? await Task.sleep(for: .seconds(SpeakerRoutePolicy.routeVerificationDelay))
                    guard !Task.isCancelled, requestedSpeakerOverride == requested else { return }
                    refreshRouteDescription()
                    if SpeakerRoutePolicy.routeMatches(
                        requestedSpeaker: requested,
                        currentRouteIsSpeaker: speakerEnabled
                    ) {
                        recordSpeakerRoute("confirmed")
                        return
                    }
                } catch {
                    // The audio session is not CallKit Retain selections when activated and wait for the next short retry.
                    recordSpeakerRoute("retry_failed", error: error as NSError)
                }
            }
            refreshRouteDescription()
        }
    }

    private func recordSpeakerRoute(_ phase: String, error: NSError? = nil) {
        let session = AVAudioSession.sharedInstance()
        var fields = ["requested_speaker": String(requestedSpeakerOverride),
                      "observed_speaker": String(observesSpeakerOutput()),
                      "category": session.category.rawValue, "mode": session.mode.rawValue]
        if let error { fields["error_domain"] = error.domain; fields["error_code"] = String(error.code) }
        Task { await AgentVerboseTraceRecorder.shared.recordEvent(source: "APP", category: "call-audio",
            phase: "speaker_" + phase, title: "Call Output Switching", fields: fields, isFailure: error != nil) }
    }

    /// Merge module side D5/D6 statistics to avoid putting TCP Communication is miscalculated as actual voice.
    func updateModuleDiagnostics(_ config: MaVoAudioHostConfig) {
        var details: [String] = []
        if let routeError = config.routeError, !routeError.isEmpty {
            details.append("Module Voice Bridge Error:\(routeError)")
        } else if config.routeRunning != true {
            details.append("Module Audio Bridge not starting")
        } else if config.routeSessionReady == false || config.routeReady == false {
            details.append("Module Voice Routing Not Ready")
        }
        if let statistics = config.statistics, config.statisticsAvailable == true {
            details.append("D5 ↑\(statistics.uplinkBytes)B Peak \(statistics.uplinkPeak) · D6 ↓\(statistics.downlinkBytes)B Peak \(statistics.downlinkPeak)")
        } else if config.routeRunning == true {
            details.append("Module Audio Bridge is started, waiting for the first statistical cycle")
        }
        // Show only the last log, keeping the real cause of startup failure, while avoiding the call page from being swiped by the log.
        if let lastLog = config.logTail?.last, !lastLog.isEmpty {
            details.append("Logs:\(lastLog)")
        }
        moduleDiagnosticDescription = details.joined(separator: "; ")
    }

    func deactivate(preservingSharedSession: Bool = false) {
        if active { recordStartup("stopped") }
        sessionOwner = nil
        let callKitManagedSession = sessionActivationManagedByCallKit
        sessionActivationManagedByCallKit = false
        muted = false
        requestedAudioRoute = nil
        requestedSpeakerOverride = false
        speakerRouteRetryTask?.cancel()
        speakerRouteRetryTask = nil
        speakerRoutePending = false
        stopCallTone(deactivateSession: !preservingSharedSession)
        transport?.stop()
        transport = nil
        encoder = nil
        if let engine {
            try? ObjCExceptionBridge.run {
                if captureInstalled { engine.inputNode.removeTap(onBus: 0) }
                engine.stop()
            }
        }
        syntheticUplinkTask?.cancel()
        syntheticUplinkTask = nil
        voicemailNoMicMode = false
        captureInstalled = false
        receiveOnly = false
        earlyMediaLease = nil
        earlyMediaClockOffset = 0
        hasReceivedEarlyMedia = false
        try? ObjCExceptionBridge.run { player?.stop() }
        player = nil
        engine = nil
        playbackQueue.reset()
        if !preservingSharedSession {
            do {
                let session = AVAudioSession.sharedInstance()
                // Clear the call’s outlay to avoid affecting the next call or other apps.
                try? session.setPreferredInput(nil)
                try session.overrideOutputAudioPort(.none)
                if !callKitManagedSession, !CallKitController.shared.audioSessionIsActive, !disconnectCuePlaying {
                    try session.setActive(false, options: .notifyOthersOnDeactivation)
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        active = false
        transportReady = false
        routeDescription = ""
        diagnosticDescription = ""
        moduleDiagnosticDescription = ""
        refreshRouteDescription()
    }

    private func playCallTone(_ tone: CallTone, looping: Bool, forceRestart: Bool = false) {
        guard forceRestart || currentCallTone != tone || !toneOutput.isPlaying else { return }
        endedToneTask?.cancel(); endedToneTask = nil
        toneOutput.stop(deactivateSession: false)
        pendingCallTone = looping ? (tone, looping) : nil

        do {
            try toneOutput.play(SynthesizedCallTone.wavData(for: tone), looping: looping, volume: tone.volume,
                                configureSession: !sessionActivationManagedByCallKit)
            currentCallTone = tone
        } catch {
            if sessionActivationManagedByCallKit && looping {
                // CallKit may not have delivered didActivate(audioSession:) yet.
                // Keep the desired tone so callKitDidActivate() starts it as soon as audio activates.
                currentCallTone = tone
                return
            }
            toneOutput.stop(deactivateSession: !sessionActivationManagedByCallKit)
            currentCallTone = nil
            pendingCallTone = nil
            errorMessage = "Unable to play call tone:\(error.localizedDescription)"
        }
    }

    private func configureCallAudioSession() throws {
        let session = AVAudioSession.sharedInstance()
        // voiceChat uses VoiceProcessingIO to provide system echo cancellation for both dictaphone and speaker calls.
        try session.setCategory(
            .playAndRecord,
            mode: .voiceChat,
            options: [.allowBluetoothHFP]
        )
        // HFP negotiates its own clock. Avoid forcing a route reconfiguration.
        if !session.currentRoute.outputs.contains(where: { $0.portType == .bluetoothHFP }) {
            try? session.setPreferredSampleRate(48_000)
        }
        try? session.setPreferredIOBufferDuration(0.02)
    }

    private func handleTransportEvent(_ event: NetworkPCMTransport.Event) {
        switch event {
        case .connected:
            recordStartup("pcm_ready")
            transportReady = true
            diagnosticDescription = "\(DeviceContext.displayName) Audio Bridge Handshake, waiting for voice data"
            refreshRouteDescription()
            errorMessage = nil
        case let .statistics(statistics):
            let fields = ["engine_running": String(engine?.isRunning == true),
                "player_playing": String(player?.isPlaying == true),
                "uplink_bytes": String(statistics.uplinkBytes), "uplink_peak": String(statistics.uplinkPeak),
                "downlink_bytes": String(statistics.downlinkBytes), "downlink_peak": String(statistics.downlinkPeak),
                "capture_buffers": String(encoder?.capturedBuffers ?? 0),
                "input_format": receiveOnly ? "recvonly (no input node)" : (engine?.inputNode.outputFormat(forBus: 0).description ?? "none"),
                "output_format": engine?.outputNode.inputFormat(forBus: 0).description ?? "none",
                "system_output_volume": String(AVAudioSession.sharedInstance().outputVolume),
                "player_volume": String(player?.volume ?? 0),
                "player_render_sample": String(player?.lastRenderTime?.sampleTime ?? -1),
                "input_route": AVAudioSession.sharedInstance().currentRoute.inputs.map(\.portType.rawValue).joined(separator: ","),
                "output_route": AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue).joined(separator: ",")]
            Task { await AgentVerboseTraceRecorder.shared.recordEvent(source: "APP", category: "vowlan",
                phase: "media_statistics", title: "VoWLAN Actual Audio Status", fields: fields) }
            let handshakeState = transportReady ? "Audio Bridge has been handshake" : "Audio Bridge has not yet shook hands"
            let playbackDrops = playbackQueue.droppedFrames > 0
                ? " · Play Discard \(playbackQueue.droppedFrames) Frame"
                : ""
            diagnosticDescription = "\(DeviceContext.displayName) \(handshakeState) ↑\(statistics.uplinkBytes)B Peak \(statistics.uplinkPeak) · ↓\(statistics.downlinkBytes)B Peak \(statistics.downlinkPeak)\(playbackDrops)"
            refreshRouteDescription()
        case let .status(message):
            // Connection status is displayed separately to avoid misreading ”not yet shaking hands” as the module has refused to shake hands.
            diagnosticDescription = "\(DeviceContext.displayName) Audio Bridge: \(message)"
        case let .failed(message):
            recordStartup("failed")
            transportReady = false
            routeDescription = "Voice over network not connected"
            diagnosticDescription = "\(DeviceContext.displayName) Audio Bridge Connection failed:\(message)"
            errorMessage = message
        case .closed:
            transportReady = false
        }
    }

    private func refreshRouteDescription() {
        let session = AVAudioSession.sharedInstance()
        let input = session.currentRoute.inputs.map { "\($0.portName)[\($0.portType.rawValue)]" }.joined(separator: ", ")
        let output = session.currentRoute.outputs.map { "\($0.portName)[\($0.portType.rawValue)]" }.joined(separator: ", ")
        let inputs = session.availableInputs?.map(\.portName).joined(separator: ", ") ?? "None"
        let routedToSpeaker = observesSpeakerOutput()
        if speakerEnabled != routedToSpeaker {
            speakerEnabled = routedToSpeaker
        }

        let currentOutputs = session.currentRoute.outputs
        let currentInputs = session.currentRoute.inputs
        let available = session.availableInputs ?? []

        let observedRoute: CallAudioRouteKind
        if routedToSpeaker {
            observedRoute = .speaker
        } else if let btOut = currentOutputs.first(where: {
            $0.portType == .bluetoothHFP || $0.portType == .bluetoothLE || $0.portType == .bluetoothA2DP || $0.portType == .carAudio
        }) {
            observedRoute = .bluetooth(uid: btOut.uid, name: btOut.portName)
        } else if let btIn = currentInputs.first(where: { $0.portType == .bluetoothHFP || $0.portType == .carAudio }) {
            observedRoute = .bluetooth(uid: btIn.uid, name: btIn.portName)
        } else if let wiredOut = currentOutputs.first(where: { $0.portType == .headphones }) {
            observedRoute = .wiredHeadset(uid: wiredOut.uid, name: wiredOut.portName)
        } else if let wiredIn = currentInputs.first(where: { $0.portType == .headsetMic }) {
            observedRoute = .wiredHeadset(uid: wiredIn.uid, name: wiredIn.portName)
        } else {
            observedRoute = .receiver
        }
        if activeAudioRoute != observedRoute {
            activeAudioRoute = observedRoute
        }

        var options: [CallAudioRouteOption] = []
        var seenBluetoothKeys = Set<String>()
        var seenWiredKeys = Set<String>()
        func appendExternalPort(_ port: AVAudioSessionPortDescription) {
            let cleanName = port.portName.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = cleanName.isEmpty ? port.uid : cleanName.lowercased()
            if port.portType == .bluetoothHFP || port.portType == .bluetoothLE || port.portType == .bluetoothA2DP || port.portType == .carAudio {
                guard seenBluetoothKeys.insert(key).inserted else { return }
                let displayName = cleanName.isEmpty ? dashboardText("Bluetooth", "بلوتوث") : cleanName
                let kind = CallAudioRouteKind.bluetooth(uid: port.uid, name: displayName)
                let isActive: Bool
                if case let .bluetooth(oUID, oName) = observedRoute {
                    isActive = (oUID == port.uid || oName.lowercased() == displayName.lowercased())
                } else {
                    isActive = false
                }
                options.append(CallAudioRouteOption(
                    id: "bt:\(key)",
                    kind: kind,
                    title: displayName,
                    systemImage: CallAudioRouteOption.bluetoothSymbol(for: displayName, isCarAudio: port.portType == .carAudio),
                    isActive: isActive
                ))
            } else if port.portType == .headsetMic || port.portType == .headphones {
                guard seenWiredKeys.insert(key).inserted else { return }
                let displayName = cleanName.isEmpty ? dashboardText("Headphones", "هدفون سیمی") : cleanName
                let kind = CallAudioRouteKind.wiredHeadset(uid: port.uid, name: displayName)
                let isActive: Bool
                if case .wiredHeadset = observedRoute { isActive = true } else { isActive = false }
                options.append(CallAudioRouteOption(
                    id: "wired:\(key)",
                    kind: kind,
                    title: displayName,
                    systemImage: "headphones",
                    isActive: isActive
                ))
            }
        }
        for port in available { appendExternalPort(port) }
        for port in currentOutputs { appendExternalPort(port) }
        for port in currentInputs { appendExternalPort(port) }
        options.append(CallAudioRouteOption(
            id: "receiver",
            kind: .receiver,
            title: dashboardText("iPhone", "آیفون"),
            systemImage: "iphone",
            isActive: observedRoute == .receiver
        ))
        options.append(CallAudioRouteOption(
            id: "speaker",
            kind: .speaker,
            title: dashboardText("Speaker", "اسپیکر"),
            systemImage: "speaker.wave.2.fill",
            isActive: observedRoute == .speaker
        ))
        if availableAudioRoutes != options {
            availableAudioRoutes = options
        }

        if let requested = requestedAudioRoute {
            speakerRoutePending = speakerRouteRetryTask != nil && !audioRouteMatches(requested, observed: observedRoute)
        } else {
            speakerRoutePending = speakerRouteRetryTask != nil && !SpeakerRoutePolicy.routeMatches(
                requestedSpeaker: requestedSpeakerOverride,
                currentRouteIsSpeaker: routedToSpeaker
            )
        }
        routeDescription = receiveOnly ? "Receive only → \(output.isEmpty ? "No output" : output)"
            : "\(input.isEmpty ? "No input" : input) ↔ Network  Audio Bridge ↔ \(output.isEmpty ? "No output" : output)(Available input:\(inputs))"
        IPhoneCloudCallSession.shared.recordAudioRoute(output.isEmpty ? "unknown" : output)
    }

    private func handleRouteChange(_ notification: Notification) {
        let reasonRaw = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) ?? 0
        let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw)
        let currentOutputs = AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType)
        let outputPortChanged = !lastObservedToneOutputs.isEmpty && currentOutputs != lastObservedToneOutputs
        lastObservedToneOutputs = currentOutputs
        refreshRouteDescription()
        resumeCallToneIfInterrupted()
        // Never chop/restart an active ringback tone on internal VoiceProcessingIO config changes
        // (reason=8) or same-port transitions (e.g. Receiver -> Receiver) or right after callKitDidActivate.
        let genuinePortChange = outputPortChanged && reason != .routeConfigurationChange
        let settledAfterActivate = Date().timeIntervalSince(lastCallKitActivateAt) >= 0.35
        if sessionActivationManagedByCallKit,
           CallKitController.shared.audioSessionIsActive,
           !active,
           (genuinePortChange || (!toneOutput.isPlaying && settledAfterActivate)),
           let tone = currentCallTone ?? pendingCallTone?.tone,
           (tone == .outgoingWaiting || { if case .incoming = tone { return true }; return false }()) {
            toneRouteRestartTask?.cancel()
            toneRouteRestartTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(150))
                guard !Task.isCancelled, let self, !self.active,
                      self.sessionActivationManagedByCallKit,
                      CallKitController.shared.audioSessionIsActive else { return }
                self.toneRouteRestartTask = nil
                self.resumeCallToneIfInterrupted(forceRestart: genuinePortChange || !self.toneOutput.isPlaying)
            }
        }
        guard speakerRouteRetryTask == nil else { return }
        requestedAudioRoute = nil
        requestedSpeakerOverride = SpeakerRoutePolicy.requestedSpeakerAfterSystemRouteChange(
            requestedSpeaker: requestedSpeakerOverride,
            observedRouteIsSpeaker: speakerEnabled
        )
        speakerRoutePending = false
    }

    private func schedulePlayback(_ pcm: Data) {
        guard active, let player, !pcm.isEmpty else { return }
        if !receiveOnly {
            CallRecordingEngine.feedDownlinkPCM(pcm)
        }
        let frames = pcm.count / MemoryLayout<Int16>.size
        guard frames > 0, playbackQueue.reserve(frames: frames) else { return }
        guard let format = AVAudioFormat(
                  commonFormat: .pcmFormatFloat32,
                  sampleRate: 8_000,
                  channels: 1,
                  interleaved: false
              ),
              let buffer = AVAudioPCMBuffer(
                  pcmFormat: format,
                  frameCapacity: AVAudioFrameCount(frames)
              ),
              let output = buffer.floatChannelData?[0] else {
            playbackQueue.complete(frames: frames)
            return
        }

        buffer.frameLength = AVAudioFrameCount(frames)
        if !recordedFirstDownlink {
            let audible: Bool = !receiveOnly || pcm.withUnsafeBytes { raw in
                let bytes = raw.bindMemory(to: UInt8.self)
                var loud = 0
                for idx in 0 ..< frames {
                    let bits = UInt16(bytes[idx * 2]) | (UInt16(bytes[idx * 2 + 1]) << 8)
                    let sample = Int(Int16(bitPattern: bits))
                    if sample >= 120 || sample <= -120 {
                        loud += 1
                        if loud >= 8 { return true }
                    }
                }
                return false
            }
            if audible {
                recordedFirstDownlink = true
                if receiveOnly {
                    stopCallTone(deactivateSession: false)
                    hasReceivedEarlyMedia = true
                }
                recordStartup("first_downlink")
            }
        }
        let silentScreening = !receiveOnly && SmartVoicemailController.shouldMuteLocalPlayback
        pcm.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            for frame in 0 ..< frames {
                let bits = UInt16(bytes[frame * 2]) |
                    UInt16(bytes[frame * 2 + 1]) << 8
                output[frame] = silentScreening ? 0 : (Float(Int16(bitPattern: bits)) / 32_768)
            }
        }
        guard engine?.isRunning == true else {
            playbackQueue.complete(frames: frames)
            return
        }
        do {
            try ObjCExceptionBridge.run {
                player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) {
                    [weak self] _ in
                    Task { @MainActor [weak self] in
                        self?.playbackQueue.complete(frames: frames)
                    }
                }
                if !player.isPlaying { player.play() }
            }
        } catch {
            playbackQueue.complete(frames: frames)
        }
    }
}

struct PlaybackQueueTracker {
    var maximumFrames: Int
    private(set) var scheduledFrames = 0
    private(set) var droppedFrames = 0

    mutating func reserve(frames: Int) -> Bool {
        guard frames > 0 else { return false }
        guard scheduledFrames + frames <= maximumFrames else {
            droppedFrames += frames
            return false
        }
        scheduledFrames += frames
        return true
    }

    mutating func complete(frames: Int) {
        scheduledFrames = max(0, scheduledFrames - max(0, frames))
    }

    mutating func reset() {
        scheduledFrames = 0
        droppedFrames = 0
    }
}

struct PCMFrameAccumulator {
    let frameBytes: Int
    private var bytes = Data()

    init(frameBytes: Int) {
        self.frameBytes = frameBytes
    }

    var pendingByteCount: Int { bytes.count }

    mutating func append(_ data: Data) -> Data? {
        guard frameBytes > 0, !data.isEmpty else { return nil }
        bytes.append(data)
        let completeByteCount = (bytes.count / frameBytes) * frameBytes
        guard completeByteCount > 0 else { return nil }
        let batch = Data(bytes.prefix(completeByteCount))
        bytes.removeFirst(completeByteCount)
        return batch
    }

    mutating func reset() {
        bytes.removeAll(keepingCapacity: false)
    }
}

/// The type of sound used in the call waiting stage; the associated value is simultaneously used to detect whether the user has switched the incoming ringtone.
private enum CallTone: Equatable {
    case incoming(String)
    case outgoingWaiting
    case outgoingEnded
    case callEndedLocal
    case callEndedRemote
    case preview(String)

    var isFiniteEndCue: Bool {
        switch self {
        case .outgoingEnded, .callEndedLocal, .callEndedRemote: return true
        default: return false
        }
    }

    var ringtoneName: String {
        switch self {
        case let .incoming(name), let .preview(name): return name
        case .outgoingWaiting: return "Exhale waiting"
        case .outgoingEnded, .callEndedLocal, .callEndedRemote: return "End of call"
        }
    }

    var volume: Float {
        switch self {
        case .outgoingWaiting: return 0.88
        case .outgoingEnded: return 0.55
        case .callEndedLocal: return 0.95
        case .callEndedRemote: return 1.0
        case .incoming, .preview: return 0.85
        }
    }
}

/// Runtime synthesizes short, copyright-free dependent PCM ringtones and encapsulates as WAV readable by AVAudioPlayer.
private enum SynthesizedCallTone {
    private struct Segment {
        let frequencies: [Double]
        let duration: Double
        let amplitude: Double

        static func silence(_ duration: Double) -> Segment {
            Segment(frequencies: [], duration: duration, amplitude: 0)
        }
    }

    private static let sampleRate = 16_000

    static func wavData(for tone: CallTone) -> Data {
        if case let .incoming(name) = tone, name.hasSuffix(".caf") {
            let customURL = CallRingtonePreference.librarySoundsDirectory().appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: customURL.path),
               let customData = try? Data(contentsOf: customURL) {
                return customData
            }
            let base = (name as NSString).deletingPathExtension
            let ext = (name as NSString).pathExtension
            if let url = Bundle.main.url(forResource: base, withExtension: ext),
               let bundled = try? Data(contentsOf: url) {
                return bundled
            }
        }
        let segments = pattern(for: tone)
        var samples = [Int16]()
        samples.reserveCapacity(Int(segments.reduce(0) { $0 + $1.duration } * Double(sampleRate)))

        let isRingback: Bool = {
            if case .outgoingWaiting = tone { return true }
            return false
        }()
        for segment in segments {
            let sampleCount = max(1, Int(segment.duration * Double(sampleRate)))
            let fadeCap = isRingback ? (sampleRate / 40) : (sampleRate / 100)
            let envelopeSamples = min(sampleCount / 2, fadeCap)
            for index in 0..<sampleCount {
                guard !segment.frequencies.isEmpty else {
                    samples.append(0)
                    continue
                }
                let time = Double(index) / Double(sampleRate)
                let wave = segment.frequencies.reduce(0.0) {
                    $0 + sin(2 * .pi * $1 * time)
                } / Double(segment.frequencies.count)
                let edge = min(index, sampleCount - index - 1)
                let envelope: Double
                if envelopeSamples > 0 && edge < envelopeSamples {
                    let ratio = Double(edge) / Double(envelopeSamples)
                    envelope = isRingback ? (0.5 * (1.0 - cos(.pi * ratio))) : ratio
                } else {
                    envelope = 1
                }
                let value = max(-1, min(1, wave * segment.amplitude * envelope))
                samples.append(Int16(value * Double(Int16.max)))
            }
        }
        return encodeWAV(samples)
    }

    private static func pattern(for tone: CallTone) -> [Segment] {
        if case .outgoingEnded = tone {
            // A neutral local two-note cue, never a simulated carrier announcement.
            return [Segment(frequencies: [660], duration: 0.12, amplitude: 0.3),
                    .silence(0.08), Segment(frequencies: [440], duration: 0.2, amplitude: 0.3)]
        }
        if case .callEndedLocal = tone {
            // Crisp, soft descending two-note confirmation when the local user hangs up.
            return [
                Segment(frequencies: [587], duration: 0.09, amplitude: 0.78),
                .silence(0.04),
                Segment(frequencies: [392], duration: 0.16, amplitude: 0.74),
            ]
        }
        if case .callEndedRemote = tone {
            // Distinct classic three-pulse disconnect tone when the remote party hangs up.
            return [
                Segment(frequencies: [480, 620], duration: 0.14, amplitude: 0.88),
                .silence(0.09),
                Segment(frequencies: [480, 620], duration: 0.14, amplitude: 0.88),
                .silence(0.09),
                Segment(frequencies: [480, 620], duration: 0.18, amplitude: 0.88),
            ]
        }
        if case .outgoingWaiting = tone {
            // Classic smooth telephone ringback cadence (425 Hz, 1.0s tone / 3.5s pause)
            // with a 0.35s initial lead-in so CallKit activation settles cleanly before beep #1.
            return [
                .silence(0.35),
                Segment(frequencies: [425], duration: 1.0, amplitude: 0.65),
                .silence(3.15),
            ]
        }

        switch tone.ringtoneName {
        case "Signal":
            return [
                Segment(frequencies: [880], duration: 0.16, amplitude: 0.38), .silence(0.12),
                Segment(frequencies: [880], duration: 0.16, amplitude: 0.38), .silence(0.12),
                Segment(frequencies: [1_176], duration: 0.3, amplitude: 0.34), .silence(1.5),
            ]
        case "Beacon":
            return [
                Segment(frequencies: [523, 784], duration: 0.32, amplitude: 0.38), .silence(0.16),
                Segment(frequencies: [659, 988], duration: 0.32, amplitude: 0.38), .silence(0.16),
                Segment(frequencies: [784, 1_046], duration: 0.48, amplitude: 0.34), .silence(1.5),
            ]
        case "System Default", "\u{7cfb}\u{7edf}\u{9ed8}\u{8ba4}":
            return [
                Segment(frequencies: [440, 480], duration: 0.8, amplitude: 0.38), .silence(0.35),
                Segment(frequencies: [440, 480], duration: 0.8, amplitude: 0.38), .silence(2.0),
            ]
        default:
            return [
                Segment(frequencies: [523, 659], duration: 0.3, amplitude: 0.38), .silence(0.1),
                Segment(frequencies: [659, 784], duration: 0.3, amplitude: 0.38), .silence(0.1),
                Segment(frequencies: [784, 1_046], duration: 0.45, amplitude: 0.34), .silence(0.18),
                Segment(frequencies: [659, 784], duration: 0.3, amplitude: 0.34), .silence(1.6),
            ]
        }
    }

    private static func encodeWAV(_ samples: [Int16]) -> Data {
        let pcmByteCount = UInt32(samples.count * MemoryLayout<Int16>.size)
        var data = Data()
        data.reserveCapacity(44 + Int(pcmByteCount))
        data.append(contentsOf: "RIFF".utf8)
        append(UInt32(36) + pcmByteCount, to: &data)
        data.append(contentsOf: "WAVEfmt ".utf8)
        append(UInt32(16), to: &data)
        append(UInt16(1), to: &data)
        append(UInt16(1), to: &data)
        append(UInt32(sampleRate), to: &data)
        append(UInt32(sampleRate * 2), to: &data)
        append(UInt16(2), to: &data)
        append(UInt16(16), to: &data)
        data.append(contentsOf: "data".utf8)
        append(pcmByteCount, to: &data)
        for sample in samples { append(UInt16(bitPattern: sample), to: &data) }
        return data
    }

    private static func append<T: FixedWidthInteger>(_ value: T, to data: inout Data) {
        var littleEndian = value.littleEndian
        withUnsafeBytes(of: &littleEndian) { data.append(contentsOf: $0) }
    }
}

/// Maintains low latency TCP byte streams; generates a new authentication handshake with each connection attempt.
final class NetworkPCMTransport: @unchecked Sendable {
    enum Event: Sendable {
        case connected
        case statistics(NetworkPCMStatistics)
        case status(String)
        case failed(String)
        case closed
    }

    private let host: NWEndpoint.Host
    private let port: NWEndpoint.Port
    private let handshakeSequence: PCMHandshakeSequence
    private let requiresWiFi: Bool
    private let usesSystemRouting: Bool
    private let usesTLS: Bool
    private let receiveOnly: Bool
    private let isOverlayHost: Bool
    private let queue = DispatchQueue(label: "com.jieden.itamas.network-pcm")
    private let onPCM: @Sendable (Data) -> Void
    private let onEvent: @Sendable (Event) -> Void
    private var connection: NWConnection?
    private var generation = 0
    private var stopped = false
    private var readyForPCM = false
    private var pcmAccumulator = PCMFrameAccumulator(frameBytes: 320)
    private var deadline: UInt64 = 0
    private var uplinkBytes: UInt64 = 0
    private var uplinkPeak = 0
    private var downlinkBytes: UInt64 = 0
    private var downlinkPeak = 0
    private var nextStatisticsEmission: UInt64 = 0
    private var fallbackAttempted = false
    private var lastFailureMessage = ""

    private static let acknowledgement = Data("ITAMASREADY".utf8)
    // The first time the module loads the voice driver, ACDB calibration and D4 route session takes about 35 seconds at worst.
    private static let coldStartRetryWindowNanoseconds: UInt64 = 45_000_000_000

    init(
        host: NWEndpoint.Host,
        port: NWEndpoint.Port,
        handshakeSequence: PCMHandshakeSequence,
        requiresWiFi: Bool,
        usesSystemRouting: Bool,
        usesTLS: Bool,
        isOverlayHost: Bool,
        receiveOnly: Bool = false,
        onPCM: @escaping @Sendable (Data) -> Void,
        onEvent: @escaping @Sendable (Event) -> Void
    ) {
        self.host = host
        self.port = port
        self.handshakeSequence = handshakeSequence
        self.requiresWiFi = requiresWiFi
        self.usesSystemRouting = usesSystemRouting
        self.usesTLS = usesTLS
        self.isOverlayHost = isOverlayHost
        self.receiveOnly = receiveOnly
        self.onPCM = onPCM
        self.onEvent = onEvent
    }

    func start() {
        queue.async { [self] in
            stopped = false
            uplinkBytes = 0
            uplinkPeak = 0
            downlinkBytes = 0
            downlinkPeak = 0
            nextStatisticsEmission = 0
            fallbackAttempted = false
            lastFailureMessage = ""
            deadline = DispatchTime.now().uptimeNanoseconds
                + Self.coldStartRetryWindowNanoseconds
            startAttempt()
        }
    }

    func stop() {
        queue.async { [self] in
            stopped = true
            readyForPCM = false
            generation += 1
            connection?.cancel()
            connection = nil
            pcmAccumulator.reset()
            onEvent(.closed)
        }
    }

    func sendPCM(_ pcm: Data) {
        guard !receiveOnly, !pcm.isEmpty else { return }
        queue.async { [self] in
            guard readyForPCM, let connection else { return }
            let attempt = generation
            connection.send(content: pcm, completion: .contentProcessed { [weak self] error in
                guard let self else { return }
                self.queue.async {
                    guard !self.stopped, self.generation == attempt else { return }
                    if let error {
                        self.retryOrFail("Microphone Uplink Send Failed:\(error.localizedDescription)", attempt: attempt)
                        return
                    }
                    self.uplinkBytes += UInt64(pcm.count)
                    self.uplinkPeak = max(self.uplinkPeak, Self.peak(of: pcm))
                    self.emitStatisticsIfNeeded()
                }
            })
        }
    }

    private func startAttempt() {
        guard !stopped else { return }
        generation += 1
        let attempt = generation
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 2
        let parameters = NWParameters(tls: usesTLS ? NWProtocolTLS.Options() : nil, tcp: tcp)
        if requiresWiFi {
            parameters.requiredInterfaceType = .wifi
        }
        let connection = NWConnection(host: host, port: port, using: parameters)
        self.connection = connection
        readyForPCM = false
        onEvent(.status(usesTLS ? "Connecting audio via a self-built TLS gateway" : isOverlayHost ? "Directly connecting to Audio Bridge via VPN" : (requiresWiFi ? "Connecting Audio Bridge via VoWLAN" : "Going back to normal TCP connection Audio Bridge")))
        connection.pathUpdateHandler = { [weak self, weak connection] path in
            guard let self, connection != nil else { return }
            self.queue.async {
                guard !self.stopped, self.generation == attempt else { return }
                let interfaces = path.availableInterfaces.map { String(describing: $0.type) }.joined(separator: ",")
                let route = path.status == .satisfied ? "Available" : "Not available"
                self.onEvent(.status("Audio Bridge Network Path \(route): \(interfaces.isEmpty ? "Unknown Interface" : interfaces)"))
            }
        }
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            self.queue.async {
                guard !self.stopped, self.generation == attempt else { return }
                switch state {
                case .ready:
                    self.sendHandshake(connection, attempt: attempt)
                case let .waiting(error):
                    // NWConnection briefly reports POSIX 61 on cold start of module helper;
                    // This is recoverable and cannot expose the underlying error as a call failure.
                    self.onEvent(.status(self.transientStatus(for: error)))
                case let .failed(error):
                    self.retryOrFail(error.localizedDescription, attempt: attempt, allowFallback: !self.usesSystemRouting)
                case .cancelled:
                    break
                default:
                    break
                }
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 8) { [weak self] in
            guard let self, !self.stopped, self.generation == attempt,
                  !self.readyForPCM else { return }
            self.retryOrFail("Connection VoWLAN Audio Bridge timeout", attempt: attempt, allowFallback: !self.usesSystemRouting)
        }
    }

    private func sendHandshake(_ connection: NWConnection, attempt: Int) {
        let handshake: Data
        do {
            handshake = try handshakeSequence.next()
        } catch {
            retryOrFail("Audio Bridge Authentication Handshake Generation Failed:\(error.localizedDescription)", attempt: attempt)
            return
        }
        connection.send(content: handshake, completion: .contentProcessed {
            [weak self, weak connection] error in
            guard let self, let connection else { return }
            self.queue.async {
                guard !self.stopped, self.generation == attempt else { return }
                if let error {
                    self.retryOrFail(error.localizedDescription, attempt: attempt, allowFallback: !self.fallbackAttempted)
                } else {
                    self.receiveAcknowledgement(connection, attempt: attempt)
                }
            }
        })
    }

    private func receiveAcknowledgement(_ connection: NWConnection, attempt: Int) {
        connection.receive(
            minimumIncompleteLength: Self.acknowledgement.count,
            maximumLength: 4_096
        ) { [weak self, weak connection] data, _, isComplete, error in
            guard let self, let connection else { return }
            self.queue.async {
                guard !self.stopped, self.generation == attempt else { return }
                if let error {
                    self.retryOrFail(error.localizedDescription, attempt: attempt, allowFallback: !self.fallbackAttempted)
                    return
                }
                guard var data, data.count >= Self.acknowledgement.count,
                      data.prefix(Self.acknowledgement.count) == Self.acknowledgement else {
                    self.retryOrFail("Module network Audio Bridge handshake not valid", attempt: attempt, allowFallback: !self.fallbackAttempted)
                    return
                }
                data.removeFirst(Self.acknowledgement.count)
                self.readyForPCM = true
                // Reopen the recovery window with each successful handshake to avoid long calls permanently muted after the first 45-second window.
                self.deadline = DispatchTime.now().uptimeNanoseconds
                    + Self.coldStartRetryWindowNanoseconds
                self.onEvent(.connected)
                self.emitStatisticsIfNeeded(force: true)
                if !data.isEmpty { self.consumeDownlink(data) }
                if isComplete {
                    self.retryOrFail("Module Network Audio Bridge is disconnected", attempt: attempt)
                } else {
                    self.receiveLoop(connection, attempt: attempt)
                }
            }
        }
    }

    private func receiveLoop(_ connection: NWConnection, attempt: Int) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) {
            [weak self, weak connection] data, _, isComplete, error in
            guard let self, let connection else { return }
            self.queue.async {
                guard !self.stopped, self.generation == attempt else { return }
                if let data, !data.isEmpty { self.consumeDownlink(data) }
                if let error {
                    self.retryOrFail(error.localizedDescription, attempt: attempt, allowFallback: !self.fallbackAttempted)
                } else if isComplete {
                    self.retryOrFail("Module Network Audio Bridge is disconnected", attempt: attempt, allowFallback: !self.fallbackAttempted)
                } else {
                    self.receiveLoop(connection, attempt: attempt)
                }
            }
        }
    }

    private func consumeDownlink(_ data: Data) {
        downlinkBytes += UInt64(data.count)
        downlinkPeak = max(downlinkPeak, Self.peak(of: data))
        emitStatisticsIfNeeded()
        // A complete 20 ms frame in a Network.framework callback is merged and then crossed to the main thread,
        // Avoid creating a MainActor task for each small frame causing playback scheduling jitter.
        if let batch = pcmAccumulator.append(data) { onPCM(batch) }
    }

    private func emitStatisticsIfNeeded(force: Bool = false) {
        let now = DispatchTime.now().uptimeNanoseconds
        guard force || now >= nextStatisticsEmission else { return }
        nextStatisticsEmission = now + 1_000_000_000
        onEvent(.statistics(NetworkPCMStatistics(
            uplinkBytes: uplinkBytes,
            uplinkPeak: uplinkPeak,
            downlinkBytes: downlinkBytes,
            downlinkPeak: downlinkPeak
        )))
    }

    private static func peak(of pcm: Data) -> Int {
        pcm.withUnsafeBytes { rawBuffer in
            let bytes = rawBuffer.bindMemory(to: UInt8.self)
            var peak = 0
            var offset = 0
            while offset + 1 < bytes.count {
                let bits = UInt16(bytes[offset]) | UInt16(bytes[offset + 1]) << 8
                let sample = Int(Int16(bitPattern: bits))
                peak = max(peak, sample == -32_768 ? 32_768 : abs(sample))
                offset += 2
            }
            return peak
        }
    }

    private func retryOrFail(_ message: String, attempt: Int, allowFallback: Bool = false) {
        guard generation == attempt else { return }
        lastFailureMessage = message
        readyForPCM = false
        connection?.cancel()
        connection = nil
        if allowFallback && !fallbackAttempted {
            // Relax interface screening when local Wi-Fi paths fail, but do not change the destination address;
            // The remote/overlay address has gone the system route and does not require this step.
            fallbackAttempted = true
            onEvent(.status("Wi-Fi path connection failed, retrying Audio Bridge"))
            queue.asyncAfter(deadline: .now() + 0.1) { [weak self] in self?.startAttempt() }
            return
        }
        if !stopped, DispatchTime.now().uptimeNanoseconds < deadline {
            // Connection rejection usually only indicates that the module voice bridge is still starting; retry is reserved, but does not show NWError.
            onEvent(.status(transientStatus(for: message)))
            queue.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                self?.startAttempt()
            }
        } else if !stopped {
            onEvent(.failed("Wait for Android Voice Bridge Ready Timeout, Retry Call After Keeping Android Online"))
        }
    }

    /// Compresses the underlying connection error in the startup phase into a recoverable state understandable to the user.
    private func transientStatus(for error: NWError) -> String {
        transientStatus(for: error.localizedDescription)
    }

    private func transientStatus(for message: String) -> String {
        let normalized = message.lowercased()
        if normalized.contains("connection refused") || normalized.contains("error 61") {
            return "Module Voice Bridge is starting up and is retrying the connection..."
        }
        return "Module Voice Bridge is starting up and is retrying the network Audio Bridge..."
    }
}

struct NetworkPCMStatistics: Sendable {
    let uplinkBytes: UInt64
    let uplinkPeak: Int
    let downlinkBytes: UInt64
    let downlinkPeak: Int
}

/// Voice band limits and linear downsampling for the microphone, the output module requires 8 kHz PCM16LE.
final class VoicePCMEncoder: @unchecked Sendable {
    private let lock = NSLock()
    private var conditioner = VoiceCaptureConditioner()
    private var samples: [Float] = []
    private var position = 0.0
    private var sampleRate = 0.0
    private var muted = false
    private var bufferCount: UInt64 = 0
    var capturedBuffers: UInt64 { lock.withLock { bufferCount } }

    func setMuted(_ muted: Bool) {
        lock.lock()
        self.muted = muted
        lock.unlock()
    }

    func encode(_ buffer: AVAudioPCMBuffer) -> Data {
        guard let input = buffer.floatChannelData?[0] else { return Data() }
        let frameCount = Int(buffer.frameLength)
        let copied = Array(UnsafeBufferPointer(start: input, count: frameCount))
        return encodeSamples(copied, sampleRate: buffer.format.sampleRate)
    }

    func encodeSamples(_ copied: [Float], sampleRate rate: Double) -> Data {
        lock.withLock { bufferCount &+= 1 }
        guard !copied.isEmpty, rate > 0 else { return Data() }
        let frameCount = copied.count

        lock.lock()
        defer { lock.unlock() }
        if sampleRate != rate {
            sampleRate = rate
            samples.removeAll(keepingCapacity: true)
            position = 0
            conditioner.reset(sampleRate: rate)
        }
        samples.append(contentsOf: conditioner.process(copied, sampleRate: rate))
        let step = rate / 8_000
        var pcm = Data()
        pcm.reserveCapacity(frameCount / max(1, Int(step)) * 2 + 4)

        while position + 1 < Double(samples.count) {
            let lower = Int(position)
            let fraction = Float(position - Double(lower))
            let value = samples[lower] * (1 - fraction) + samples[lower + 1] * fraction
            let scaled = muted ? Int16(0) : Int16(max(-1, min(1, value)) * 32_767)
            var littleEndian = scaled.littleEndian
            withUnsafeBytes(of: &littleEndian) { pcm.append(contentsOf: $0) }
            position += step
        }
        let consumed = max(0, min(Int(position), samples.count - 1))
        if consumed > 0 {
            samples.removeFirst(consumed)
            position -= Double(consumed)
        }
        return pcm
    }
}

/// Two-stage low pass avoids downsampling mixing, high pass removes DC and desktop low frequency vibration.
private struct VoiceCaptureConditioner {
    private var sampleRate = 0.0
    private var previousInput: Float = 0
    private var highPassOutput: Float = 0
    private var lowPassStage1: Float = 0
    private var lowPassStage2: Float = 0

    mutating func process(_ samples: [Float], sampleRate: Double) -> [Float] {
        guard sampleRate > 0, !samples.isEmpty else { return [] }
        if self.sampleRate != sampleRate { reset(sampleRate: sampleRate) }
        let timeStep = 1 / sampleRate
        let highPassRC = 1 / (2 * Double.pi * 80)
        let highPassAlpha = Float(highPassRC / (highPassRC + timeStep))
        let lowPassCutoff = min(3_400, sampleRate * 0.45)
        let lowPassAlpha = Float(1 - exp(-2 * Double.pi * lowPassCutoff / sampleRate))
        return samples.map { sample in
            highPassOutput = highPassAlpha * (highPassOutput + sample - previousInput)
            previousInput = sample
            lowPassStage1 += lowPassAlpha * (highPassOutput - lowPassStage1)
            lowPassStage2 += lowPassAlpha * (lowPassStage1 - lowPassStage2)
            return max(-1, min(1, lowPassStage2))
        }
    }

    mutating func reset(sampleRate: Double = 0) {
        self.sampleRate = sampleRate
        previousInput = 0
        highPassOutput = 0
        lowPassStage1 = 0
        lowPassStage2 = 0
    }
}

enum VoiceAudioError: LocalizedError {
    case microphoneUnavailable
    case invalidPlaybackFormat
    case tonePlaybackFailed

    var errorDescription: String? {
        switch self {
        case .microphoneUnavailable: return "No microphone input device available"
        case .invalidPlaybackFormat: return "Unable to create 8 kHz call playback format"
        case .tonePlaybackFailed: return "System refuses to start prompt tone player"
        }
    }
}
