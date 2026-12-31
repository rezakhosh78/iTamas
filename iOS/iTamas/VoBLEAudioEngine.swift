import AVFoundation
import Foundation

// Android reports elapsed time from reading the matched PCM frame to receiving
// our query. Subtract the known iOS dispatch delay. The remaining return leg
// is bounded by the query RTT. No comparison of absolute device clocks.
struct VoBLEPlaybackTiming {
    let lower: Int
    let upper: Int
    let rtt: Int
    var estimate: Int { (lower + upper) / 2 }
    init?(age: Int, sent: TimeInterval, rendered: TimeInterval, end: TimeInterval) {
        guard (0...5000).contains(age), end >= sent, sent >= rendered,
              end - sent <= 2, sent - rendered <= 5 else { return nil }
        let bound = age - Int((sent - rendered) * 1000)
        guard bound >= 0 else { return nil }
        rtt = Int(ceil((end - sent) * 1000))
        upper = bound + 1
        lower = max(0, bound - rtt - 1)
    }
}

enum VoBLEPlaybackScheduling {
    static func schedule(_ buffer: AVAudioPCMBuffer, on player: AVAudioPlayerNode,
                         confirmPlayback: Bool = false,
                         completion: @escaping @Sendable () -> Void) {
        // Refill when the player consumes data, not after Voice Processing I/O
        // and the receiver have presented it. The latter includes sink latency
        // and can starve a bounded streaming queue every few buffers.
        player.scheduleBuffer(buffer, completionCallbackType: confirmPlayback ? .dataPlayedBack : .dataConsumed) { _ in completion() }
    }
}

@MainActor
final class VoBLEAudioEngine: ObservableObject {
    @Published private(set) var running = false
    @Published private(set) var errorMessage: String?

    private let transport: VoBLEGATTMediaTransport
    private let enableVoiceProcessing: (AVAudioEngine) throws -> Void
    private let installInputTap: (AVAudioInputNode, AVAudioFormat?, @escaping AVAudioNodeTapBlock) throws -> Void
    private let usesCustomCaptureTap: Bool
    private var gate = VoBLEAudioStartGate()
    var callKitAudioActive: Bool { gate.callKitAudioActive }
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var ringbackPlayer: AVAudioPlayerNode?
    private var outgoingRingbackDesired = false
    private(set) var isPlayingOutgoingRingback = false
    var ownsOutgoingRingback: Bool { outgoingRingbackDesired && running && !receiveOnly }
    var onRingbackStateChanged: ((Bool) -> Void)?
    private var captureSink: AVAudioSinkNode?
    private var encoder: VoicePCMEncoder?
    private var playbackTask: Task<Void, Never>?
    private var syntheticUplinkTask: Task<Void, Never>?
    private var startRetryTask: Task<Void, Never>?
    private var configRestartTask: Task<Void, Never>?
    private var startRetryCount = 0
    private var configChangeObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var lastPlaybackCompletionAt: TimeInterval = 0
    private var playbackProbeAt: TimeInterval = 0
    private var playbackProbeConfirmed = false
    private var probeRenderSample: AVAudioFramePosition?
    private var repairedFrozenPlayer = false
    private var engineStartedAt: TimeInterval = 0
    private var watchdogRestartCount = 0
    private var playbackGeneration = UUID()
    private var playbackQueue = PlaybackQueueTracker(maximumFrames: 1280)
    private var lastOutputSample: Float = 0
    private var previousConcealed = false
    private var lastRealDownlinkPCM: Data?
    private var hardwarePLCStreak = 0
    private var pendingCapture = Data()
    private var muted = false
    private(set) var receiveOnly = false
    private(set) var voicemailNoMicMode = false
    private var captureInstalled = false
    private var earlyMediaAudibleObserved = false
    private var pendingEarlyFrames: [VoBLEPlaybackFrame] = []
    var onFirstRendered: ((UInt32, TimeInterval, Int, UUID) -> Void)?
    private var timedCall: VoBLEMediaSessionIdentity?
    private var activeAt: TimeInterval = 0
    private var firstScheduled = false
    var testingCallRoutes = false
    private var firstRendered = false
    private var profileKey: String?
    private var gapCount = 0
    private var stablePackets = 0
    private var desiredQueue = 1280
    private var fastCandidate = false

    func beginTiming(_ call: VoBLEMediaSessionIdentity) {
        setOutgoingRingbackEnabled(false)
        guard timedCall != call else { return }
        testingCallRoutes = false
        timedCall = call
        activeAt = ProcessInfo.processInfo.systemUptime
        firstScheduled = false
        firstRendered = false
        resetBufferPolicy()
    }

    func acceptsTiming(_ token: UUID) -> Bool {
        running && !receiveOnly && playbackGeneration == token && timedCall != nil
    }

    private func resetBufferPolicy() {
        profileKey = nil
        gapCount = 0
        stablePackets = 0
        desiredQueue = 1280
        fastCandidate = false
    }

    func applyTiming(_ timing: VoBLEPlaybackTiming, rom: UInt32) {
        let output = AVAudioSession.sharedInstance().currentRoute.outputs.first?.portType.rawValue ?? "unknown"
        let key = "voble.buffer.v1.\(rom).\(output)"
        profileKey = key
        let saved = UserDefaults.standard.integer(forKey: key)
        if saved == 1600 || gapCount >= 2 { desiredQueue = 1600 }
        if gapCount >= 2 && saved != 1600 { UserDefaults.standard.set(1600, forKey: key) }
        // Only shrink on consistently clean playback and a tight timing bound.
        fastCandidate = timing.rtt <= 100 && timing.lower > 120 && !lastObservedHFP
        if saved == 960 && fastCandidate && gapCount == 0 { desiredQueue = 960 }
    }

    private func trackQuality(gap: Bool) {
        guard timedCall != nil, !receiveOnly, !SmartVoicemailController.shouldMuteLocalPlayback else { return }
        if gap {
            gapCount = min(3, gapCount + 1)
            stablePackets = 0
            if gapCount >= 2 { desiredQueue = 1600 }
        } else {
            stablePackets += 1
            guard stablePackets >= 250 else { return }
            stablePackets = 0
            gapCount = 0
            desiredQueue = desiredQueue > 1280 ? 1280 : (fastCandidate ? 960 : 1280)
        }
        if let key = profileKey, UserDefaults.standard.integer(forKey: key) != desiredQueue {
            UserDefaults.standard.set(desiredQueue, forKey: key)
        }
    }

    var onEarlyPlayback: (() -> Void)?
    var onBluetoothHFPChanged: ((Bool) -> Void)?
    private var lastObservedHFP = false
    private var recentDownlinkPeak: Int = 0

    static func isBluetoothHFPRouteActive() -> Bool {
        let route = AVAudioSession.sharedInstance().currentRoute
        return route.outputs.contains(where: { $0.portType == .bluetoothHFP })
            || route.inputs.contains(where: { $0.portType == .bluetoothHFP })
    }
#if DEBUG
    private var capturedFrames = 0
    private var playedFrames = 0
#endif

    func prepareForCall(managedByCallKit: Bool, callKitAudioActive: Bool, receiveOnly: Bool = false) async throws {
        if self.receiveOnly != receiveOnly {
            earlyMediaAudibleObserved = false
            pendingEarlyFrames.removeAll(keepingCapacity: false)
            stopEngine()
            gate.mediaReady = false
        }
        self.receiveOnly = receiveOnly
        let suppressMicForVoicemail = !receiveOnly && SmartVoicemailController.isMicSuppressed
        if !receiveOnly && !suppressMicForVoicemail {
            let granted: Bool
            if #available(iOS 17.0, *) {
                if AVAudioApplication.shared.recordPermission == .granted {
                    granted = true
                } else {
                    granted = await AVAudioApplication.requestRecordPermission()
                }
            } else if AVAudioSession.sharedInstance().recordPermission == .granted {
                granted = true
            } else {
                granted = await withCheckedContinuation { continuation in
                    AVAudioSession.sharedInstance().requestRecordPermission {
                        continuation.resume(returning: $0)
                    }
                }
            }
            guard granted else { throw VoiceAudioError.microphoneUnavailable }
        }
        gate.callKitAudioActive = callKitAudioActive
        if !managedByCallKit {
            let session = AVAudioSession.sharedInstance()
            let playbackOnlySession = receiveOnly || suppressMicForVoicemail
            try session.setCategory(playbackOnlySession ? .playback : .playAndRecord, mode: playbackOnlySession ? .default : .voiceChat, options: playbackOnlySession ? [] : [.allowBluetoothHFP])
            // HFP negotiates its own clock. Avoid forcing a route reconfiguration.
            if !session.currentRoute.outputs.contains(where: { $0.portType == .bluetoothHFP }) {
                try? session.setPreferredSampleRate(48_000)
            }
            try? session.setPreferredIOBufferDuration(0.02)
            try session.setActive(true)
            try session.overrideOutputAudioPort(.none)
            gate.appAudioSessionActive = true
        }
        updateRunningState()
    }

    init(transport: VoBLEGATTMediaTransport,
         enableVoiceProcessing: @escaping (AVAudioEngine) throws -> Void = {
             try $0.inputNode.setVoiceProcessingEnabled(true)
             if #available(iOS 17.0, *) {
                 $0.inputNode.voiceProcessingOtherAudioDuckingConfiguration =
                     AVAudioVoiceProcessingOtherAudioDuckingConfiguration(
                         enableAdvancedDucking: false,
                         duckingLevel: .min
                     )
             }
         }, installInputTap: ((AVAudioInputNode, AVAudioFormat?, @escaping AVAudioNodeTapBlock) throws -> Void)? = nil) {
        self.transport = transport
        self.enableVoiceProcessing = enableVoiceProcessing
        self.usesCustomCaptureTap = installInputTap != nil
        self.installInputTap = installInputTap ?? {
            try CallAudioGraph.installCapture($0, format: $1, block: $2)
        }
        self.transport.onPlaybackReady = { [weak self] in
            self?.fillPlaybackQueue()
        }
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let rawType = (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) ?? 0
            guard rawType == AVAudioSession.InterruptionType.ended.rawValue else { return }
            Task { @MainActor [weak self] in
                guard let self, self.gate.canStart else { return }
                self.restartEngineIfNeeded(reason: "interruption_ended")
            }
        }
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let reasonRaw = (notification.userInfo?[AVAudioSessionRouteChangeReasonKey] as? UInt) ?? 0
            let reason = AVAudioSession.RouteChangeReason(rawValue: reasonRaw)
            // Ignore internal category/override churn; react to actual device changes (AirPods, BT HFP, Speaker).
            let shouldCheckHFP = reason == .newDeviceAvailable || reason == .oldDeviceUnavailable
                || reason == .override || reason == .categoryChange || reason == .routeConfigurationChange
            guard shouldCheckHFP else { return }
            let allowRestart = reason == .newDeviceAvailable || reason == .oldDeviceUnavailable
                || reason == .override || reason == .routeConfigurationChange
            Task { @MainActor [weak self] in
                guard let self, self.gate.canStart, self.running else { return }
                self.syncRouteCoexistenceProfile(notify: true)
                if allowRestart && (self.engine?.isRunning != true || self.player?.isPlaying != true) {
                    self.scheduleDebouncedRestart(reason: "route_change_\(reasonRaw)", delayMs: 120)
                }
            }
        }
    }

    deinit {
        if let configChangeObserver { NotificationCenter.default.removeObserver(configChangeObserver) }
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
        if let routeChangeObserver { NotificationCenter.default.removeObserver(routeChangeObserver) }
    }

    func setMediaReady(_ ready: Bool) {
        gate.mediaReady = ready
#if DEBUG
        print(String(describing: "[iTamas VoBLE Audio] mediaReady=\(ready) callKitActive=\(gate.callKitAudioActive) appActive=\(gate.appAudioSessionActive)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
        updateRunningState()
    }

    func setCallKitAudioActive(_ active: Bool) {
        gate.callKitAudioActive = active
#if DEBUG
        print(String(describing: "[iTamas VoBLE Audio] callKitActive=\(active) mediaReady=\(gate.mediaReady) appActive=\(gate.appAudioSessionActive)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
        updateRunningState()
    }

    func setMuted(_ value: Bool) {
        muted = value
        encoder?.setMuted(value)
    }

    func discardPendingCapture() {
        pendingCapture.removeAll(keepingCapacity: true)
    }

    func restartForVoicemailTakeOver() async {
        guard voicemailNoMicMode, gate.canStart, !receiveOnly else { return }
        if gate.appAudioSessionActive {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
            try? session.setActive(true)
        }
        restartEngineIfNeeded(reason: "voicemail_takeover")
    }

    func setOutgoingRingbackEnabled(_ enabled: Bool) {
        let wasOwning = ownsOutgoingRingback
        outgoingRingbackDesired = enabled
        if enabled {
            if running && !receiveOnly && !isPlayingOutgoingRingback {
                startRingbackOnEngine()
            }
        } else {
            stopRingbackOnEngine()
        }
        let nowOwning = ownsOutgoingRingback
        if wasOwning != nowOwning {
            onRingbackStateChanged?(nowOwning)
        }
    }

    private static func makeOutgoingRingbackBuffer(format: AVAudioFormat) -> AVAudioPCMBuffer? {
        // Classic smooth telephone ringback cadence: 425 Hz, 1.0s ON / 3.5s OFF
        // with a 0.12s initial lead-in and 25ms raised-cosine fade-in/out (zero click).
        let sampleRate = format.sampleRate
        let totalSamples = Int(4.5 * sampleRate)
        guard totalSamples > 0,
              let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(totalSamples)),
              let out = buffer.floatChannelData?[0] else { return nil }
        buffer.frameLength = AVAudioFrameCount(totalSamples)
        let leadIn = Int(0.12 * sampleRate)
        let toneLength = Int(1.0 * sampleRate)
        let toneEnd = min(totalSamples, leadIn + toneLength)
        let fadeSamples = max(1, Int(0.025 * sampleRate))
        let amplitude: Double = 0.45
        for i in 0..<totalSamples {
            if i < leadIn || i >= toneEnd {
                out[i] = 0
                continue
            }
            let localIdx = i - leadIn
            let edge = min(localIdx, toneLength - localIdx - 1)
            let env: Double
            if edge < fadeSamples {
                let ratio = Double(edge) / Double(fadeSamples)
                env = 0.5 * (1.0 - cos(.pi * ratio))
            } else {
                env = 1.0
            }
            let t = Double(localIdx) / sampleRate
            out[i] = Float(sin(2.0 * .pi * 425.0 * t) * amplitude * env)
        }
        return buffer
    }

    private func startRingbackOnEngine() {
        guard outgoingRingbackDesired, running, !receiveOnly, !isPlayingOutgoingRingback,
              let engine, engine.isRunning, let ringbackPlayer else { return }
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 8_000,
            channels: 1, interleaved: false),
              let buffer = Self.makeOutgoingRingbackBuffer(format: format) else { return }
        try? ObjCExceptionBridge.run {
            ringbackPlayer.stop()
            ringbackPlayer.volume = 0.85
            ringbackPlayer.scheduleBuffer(buffer, at: nil, options: .loops, completionHandler: nil)
            ringbackPlayer.play()
        }
        isPlayingOutgoingRingback = ringbackPlayer.isPlaying
    }

    private func stopRingbackOnEngine() {
        isPlayingOutgoingRingback = false
        try? ObjCExceptionBridge.run { ringbackPlayer?.stop() }
    }

    func stop() {
        let wasOwningRingback = ownsOutgoingRingback
        outgoingRingbackDesired = false
        isPlayingOutgoingRingback = false
        let deactivateAppSession = gate.appAudioSessionActive
        let fields = ["app_owned_session": String(deactivateAppSession),
                      "callkit_audio_active": String(gate.callKitAudioActive),
                      "outputs": AVAudioSession.sharedInstance().currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")]
        Task { await AgentVerboseTraceRecorder.shared.recordEvent(source: "APP", category: "voble",
            phase: "audio_release", title: "VoBLE Release call audio", fields: fields) }
        gate = VoBLEAudioStartGate()
        timedCall = nil
        resetBufferPolicy()
        watchdogRestartCount = 0
        repairedFrozenPlayer = false
        earlyMediaAudibleObserved = false
        pendingEarlyFrames.removeAll(keepingCapacity: false)
        stopEngine()
        if wasOwningRingback {
            onRingbackStateChanged?(false)
        }
        if deactivateAppSession {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func updateRunningState() {
        if gate.canStart {
            if receiveOnly && !earlyMediaAudibleObserved {
                // Keep AVAudioEngine idle until audible early-media PCM arrives so we never
                // silence the local CallKit ringback player while waiting for carrier audio.
                drainEarlyMediaUntilAudible()
                return
            }
            if !running {
                startRetryCount = 0
                startEngine()
            }
        } else {
            startRetryTask?.cancel(); startRetryTask = nil
            configRestartTask?.cancel(); configRestartTask = nil
            startRetryCount = 0
            earlyMediaAudibleObserved = false
            pendingEarlyFrames.removeAll(keepingCapacity: false)
            if running { stopEngine() }
        }
    }

    private func scheduleDebouncedRestart(reason: String, delayMs: Int = 180) {
        guard gate.canStart else { return }
        configRestartTask?.cancel()
        configRestartTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(delayMs))
            guard !Task.isCancelled, let self, self.gate.canStart else { return }
            self.configRestartTask = nil
            self.restartEngineIfNeeded(reason: reason)
        }
    }

    private func restartEngineIfNeeded(reason: String) {
        guard gate.canStart else { return }
        configRestartTask?.cancel(); configRestartTask = nil
        stopEngine()
        startRetryCount = 0
        Task { await AgentVerboseTraceRecorder.shared.recordEvent(source: "ios", category: "voble",
            phase: "engine_restart", title: "Restarting Bluetooth voice engine",
            fields: ["reason": reason]) }
        startEngine()
    }

    private func startEngine() {
        var phase = "enable_voice_processing"
        do {
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            let ringbackPlayer = AVAudioPlayerNode()
            let engineGeneration = UUID()
            let encoder = VoicePCMEncoder()
            encoder.setMuted(muted)
            let noMicScreening = !receiveOnly && SmartVoicemailController.isMicSuppressed
            self.voicemailNoMicMode = noMicScreening
            try ObjCExceptionBridge.run {
                engine.attach(player)
                engine.attach(ringbackPlayer)
                // VoiceProcessingIO replaces the I/O nodes. Configure it before
                // connecting the fixed-rate player graph. Never open mic hardware during Voicemail!
                if !receiveOnly && !noMicScreening {
                    try enableVoiceProcessing(engine)
                    engine.inputNode.isVoiceProcessingBypassed = false
                    engine.inputNode.isVoiceProcessingAGCEnabled = true
                    if #available(iOS 17.0, *) {
                        engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(
                            enableAdvancedDucking: false,
                            duckingLevel: .min
                        )
                    }
                }
            }
            guard let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: 8_000,
                channels: 1, interleaved: false) else {
                throw VoiceAudioError.invalidPlaybackFormat
            }
            phase = "connect_playback"
            try CallAudioGraph.connectPlayback(player, engine: engine, format: format)
            try ObjCExceptionBridge.run {
                engine.connect(ringbackPlayer, to: engine.mainMixerNode, format: format)
            }
            var inputRate: Double = 0
            if !receiveOnly && !noMicScreening {
            let input = engine.inputNode
            let inputFormat = input.outputFormat(forBus: 0)
            guard inputFormat.channelCount > 0 else { throw VoiceAudioError.microphoneUnavailable }
            inputRate = inputFormat.sampleRate
            if !usesCustomCaptureTap,
               inputFormat.commonFormat == .pcmFormatFloat32,
               inputFormat.sampleRate > 0 {
                // AVAudioSinkNode delivers every 20 ms VoiceProcessingIO slice immediately,
                // avoiding AVAudioNode.installTap's mandatory ~100 ms Apple buffering delay.
                phase = "install_capture_sink"
                let rate = inputFormat.sampleRate
                let channels = Int(inputFormat.channelCount)
                let interleaved = inputFormat.isInterleaved
                let sink = AVAudioSinkNode { [weak self, weak encoder] _, frameCount, audioBufferList in
                    let count = Int(frameCount)
                    guard count > 0, let encoder else { return noErr }
                    let buffers = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: audioBufferList))
                    guard let first = buffers.first, let rawData = first.mData else { return noErr }
                    let strideChannels = (interleaved && channels > 1) ? channels : 1
                    let requiredBytes = count * strideChannels * MemoryLayout<Float>.size
                    guard requiredBytes > 0, Int(first.mDataByteSize) >= requiredBytes else { return noErr }
                    let floats = rawData.assumingMemoryBound(to: Float.self)
                    let copied: [Float]
                    if interleaved && channels > 1 {
                        var mono = [Float](repeating: 0, count: count)
                        for idx in 0..<count { mono[idx] = floats[idx * channels] }
                        copied = mono
                    } else {
                        copied = Array(UnsafeBufferPointer(start: floats, count: count))
                    }
                    let encoded = encoder.encodeSamples(copied, sampleRate: rate)
                    if !encoded.isEmpty {
                        Task { @MainActor [weak self] in self?.acceptCaptured(encoded, generation: engineGeneration) }
                    }
                    return noErr
                }
                try ObjCExceptionBridge.run {
                    engine.attach(sink)
                    engine.connect(input, to: sink, format: inputFormat)
                }
                self.captureSink = sink
                captureInstalled = false
            } else {
                phase = "install_capture_tap"
                try installInputTap(input, nil) {
                    [weak self, weak encoder] buffer, _ in
                    guard let encoded = encoder?.encode(buffer), !encoded.isEmpty else { return }
                    Task { @MainActor [weak self] in self?.acceptCaptured(encoded, generation: engineGeneration) }
                }
                captureInstalled = true
            }
            }
            phase = "start_engine"
            try ObjCExceptionBridge.run {
                engine.prepare()
                try engine.start()
                player.play()
            }
            self.engine = engine; self.player = player; self.ringbackPlayer = ringbackPlayer; self.encoder = encoder
            if let oldObserver = configChangeObserver {
                NotificationCenter.default.removeObserver(oldObserver)
            }
            configChangeObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: engine,
                queue: .main
            ) { [weak self, weak engine] _ in
                Task { @MainActor [weak self, weak engine] in
                    guard let self, let engine, self.engine === engine, self.gate.canStart else { return }
                    self.scheduleDebouncedRestart(reason: "config_change")
                }
            }
            startRetryTask?.cancel(); startRetryTask = nil
            startRetryCount = 0
            playbackGeneration = engineGeneration
            if !firstRendered { firstScheduled = false }
            playbackQueue.reset()
            syntheticUplinkTask?.cancel()
            syntheticUplinkTask = nil
            if noMicScreening {
                // Pump 20ms (320-byte @ 8kHz Int16) synthetic Voicemail greeting/silence frames
                // without ever opening the iPhone microphone input hardware!
                syntheticUplinkTask = Task { @MainActor [weak self] in
                    let silentChunk = Data(count: 320)
                    let clock = ContinuousClock()
                    var nextTick = clock.now
                    while !Task.isCancelled {
                        nextTick = nextTick.advanced(by: .milliseconds(20))
                        try? await clock.sleep(until: nextTick)
                        guard !Task.isCancelled, let self, self.running,
                              self.playbackGeneration == engineGeneration,
                              self.voicemailNoMicMode else { return }
                        self.acceptCaptured(silentChunk, generation: engineGeneration)
                    }
                }
            }
            lastRealDownlinkPCM = nil
            hardwarePLCStreak = 0
            syncRouteCoexistenceProfile(notify: true)
            let nowUptime = ProcessInfo.processInfo.systemUptime
            engineStartedAt = nowUptime
            playbackProbeAt = 0
            playbackProbeConfirmed = false
            lastPlaybackCompletionAt = nowUptime
            running = true; errorMessage = nil
            if outgoingRingbackDesired && !receiveOnly {
                startRingbackOnEngine()
                if ownsOutgoingRingback {
                    onRingbackStateChanged?(true)
                }
            }
            Task { await AgentVerboseTraceRecorder.shared.recordEvent(source: "ios", category: "voble",
                phase: "engine_ready", title: "Bluetooth voice engine is up",
                fields: ["input_rate": String(inputRate)]) }
#if DEBUG
            capturedFrames = 0
            playedFrames = 0
            print(String(describing: "[iTamas VoBLE Audio] started inputRate=\(inputRate) route=\(AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue))").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
            playbackTask = Task { @MainActor [weak self] in
                var diagnosticTicks = 0
#if DEBUG
                var ticks = 0
#endif
                while !Task.isCancelled {
                    // This task primes/restarts a starved player and watches for stuck playback/capture.
                    if let self, self.running {
                        let now = ProcessInfo.processInfo.systemUptime
                        // A missing receipt alone can mean a slow sink. Only restart
                        // once per call, with queued PCM and a frozen render clock.
                        if !self.repairedFrozenPlayer, !self.playbackProbeConfirmed,
                           self.playbackProbeAt > 0, now - self.playbackProbeAt > 2,
                           self.playbackQueue.scheduledFrames > 0, self.gate.canStart,
                           let sample = self.probeRenderSample, let player = self.player,
                           player.isPlaying, player.lastRenderTime?.sampleTime == sample {
                            self.repairedFrozenPlayer = true
                            self.restartEngineIfNeeded(reason: "frozen_playback_clock")
                            return
                        }
                        // 1. Recover stalled playbackQueue (dropped completion callback on route switch)
                        if self.playbackQueue.scheduledFrames >= self.playbackQueue.maximumFrames,
                           (now - self.lastPlaybackCompletionAt) > 0.45 {
                            self.playbackQueue.reset()
                            self.lastPlaybackCompletionAt = now
                            if let player = self.player, !player.isPlaying {
                                try? ObjCExceptionBridge.run { player.play() }
                            }
                        }
                        // 2. Self-heal dead microphone capture on full-duplex call (>1.5s with 0 captured buffers)
                        if !self.receiveOnly,
                           !self.voicemailNoMicMode,
                           self.watchdogRestartCount < 3,
                           (now - self.engineStartedAt) > 1.5,
                           (self.encoder?.capturedBuffers ?? 0) == 0 {
                            self.watchdogRestartCount += 1
                            self.restartEngineIfNeeded(reason: "zero_capture_watchdog")
                            return
                        }
                    }
                    self?.fillPlaybackQueue()
                    diagnosticTicks += 1
                    if diagnosticTicks % 200 == 0, let self {
                        defer { self.recentDownlinkPeak = 0 }
                        let probeAge = ProcessInfo.processInfo.systemUptime - self.playbackProbeAt
                        let probe = self.playbackProbeAt == 0 ? "unknown" :
                            (self.playbackProbeConfirmed ? "confirmed" : (probeAge > 2 ? "timeout" : "pending"))
                        let fields = ["played_back": probe, "engine_running": String(self.engine?.isRunning == true),
                            "player_playing": String(self.player?.isPlaying == true),
                            "capture_buffers": String(self.encoder?.capturedBuffers ?? 0),
                            "input_format": self.receiveOnly ? "recvonly" : (self.engine?.inputNode.outputFormat(forBus: 0).description ?? "none"),
                            "output_format": self.engine?.outputNode.inputFormat(forBus: 0).description ?? "none",
                            "system_output_volume": String(AVAudioSession.sharedInstance().outputVolume),
                            "player_volume": String(self.player?.volume ?? 0),
                            "player_render_sample": String(self.player?.lastRenderTime?.sampleTime ?? -1),
                            "rx_peak": String(self.recentDownlinkPeak),
                            "queued_frames": String(self.transport.queuedFrameCount),
                            "dropped_frames": String(self.transport.droppedFrameCount),
                            "queue_limit_samples": String(self.playbackQueue.maximumFrames),
                            "buffer_gaps": String(self.gapCount),
                            "jitter_frames": String(self.transport.jitterTargetFrames),
                            "hfp_codec": self.transport.hfpCoexistenceMode ? "ima_adpcm_40ms" : "g711_20ms",
                            "media": self.transport.diagnosticSummary,
                            "input_route": AVAudioSession.sharedInstance().currentRoute.inputs.map(\.portType.rawValue).joined(separator: ","),
                            "output_route": AVAudioSession.sharedInstance().currentRoute.outputs.map(\.portType.rawValue).joined(separator: ",")]
                        await AgentVerboseTraceRecorder.shared.recordEvent(source: "APP", category: "voble",
                            phase: "media_statistics", title: "VoBLE Actual Audio Status", fields: fields)
                    }
#if DEBUG
                    ticks += 1
                    if ticks % 100 == 0, let self {
                        print(String(describing: "[iTamas VoBLE Audio] stats engineRunning=\(self.engine?.isRunning == true) captured=\(self.capturedFrames) played=\(self.playedFrames) dropped=\(self.transport.droppedFrameCount) \(self.transport.diagnosticSummary)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
                    }
#endif
                    try? await Task.sleep(for: .milliseconds(10))
                }
            }
        } catch {
            let failedPhase = phase
            Task { await AgentVerboseTraceRecorder.shared.recordFailure(category: "voble", phase: failedPhase, error: error) }
            stopEngine()
            errorMessage = "Unable to start Bluetooth call audio:\(error.localizedDescription)"
            Task { await AgentVerboseTraceRecorder.shared.recordEvent(source: "ios", category: "voble",
                phase: "engine_failed", title: "Bluetooth Voice Engine Start Failed",
                fields: ["error_domain": (error as NSError).domain,
                         "error_code": String((error as NSError).code),
                         "attempt": String(startRetryCount + 1)], isFailure: true) }
            if gate.canStart, startRetryCount < 3 {
                let attempt = startRetryCount
                startRetryCount += 1
                let delayMs = attempt == 0 ? 150 : (attempt == 1 ? 350 : 700)
                startRetryTask?.cancel()
                startRetryTask = Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(delayMs))
                    guard !Task.isCancelled, let self, self.gate.canStart, !self.running else { return }
                    self.startRetryTask = nil
                    self.startEngine()
                }
            }
#if DEBUG
            print(String(describing: "[iTamas VoBLE Audio] start_failed \(error.localizedDescription)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
        }
    }

    private func acceptCaptured(_ data: Data, generation: UUID) {
        guard running, playbackGeneration == generation, !receiveOnly else { return }
        pendingCapture.append(data)
        while pendingCapture.count >= 320 {
            let rawChunk = Data(pendingCapture.prefix(320))
            let outboundChunk = SmartVoicemailController.interceptUplinkPCM(rawChunk)
            CallRecordingEngine.feedUplinkPCM(outboundChunk)
            transport.enqueueCapturedPCM(outboundChunk)
#if DEBUG
            capturedFrames += 1
#endif
            pendingCapture.removeFirst(320)
        }
    }

    private func drainEarlyMediaUntilAudible() {
        guard receiveOnly, gate.canStart, !earlyMediaAudibleObserved else { return }
        while let frame = transport.dequeuePlayback() {
            if Self.hasAudibleEnergy(frame.pcm) {
                earlyMediaAudibleObserved = true
                pendingEarlyFrames.append(frame)
                // Stop local ringback BEFORE spinning up AVAudioEngine so the transition is seamless.
                onEarlyPlayback?()
                if !running {
                    startRetryCount = 0
                    startEngine()
                }
                if running { fillPlaybackQueue() }
                return
            }
        }
    }

    private func fillPlaybackQueue() {
        if receiveOnly && !running {
            drainEarlyMediaUntilAudible()
            return
        }
        guard running else { return }
        if engine?.isRunning != true {
            restartEngineIfNeeded(reason: "engine_not_running")
            return
        }
        // Drain excess queued frames naturally. Never discard a frame on shrink.
        if !receiveOnly { playbackQueue.maximumFrames = desiredQueue }
        while running, playbackQueue.scheduledFrames < playbackQueue.maximumFrames {
            if !pendingEarlyFrames.isEmpty {
                schedulePlayback(pendingEarlyFrames.removeFirst())
                continue
            }
            // During a 20/40 ms codec transition retain a full slot for the
            // next packet instead of dequeuing and then rejecting it.
            if !receiveOnly && playbackQueue.maximumFrames - playbackQueue.scheduledFrames < 320 { return }
            if let frame = transport.dequeuePlayback() {
                trackQuality(gap: frame.concealed || frame.resumed)
                if !frame.concealed {
                    lastRealDownlinkPCM = frame.pcm
                    hardwarePLCStreak = 0
                }
                schedulePlayback(frame)
                continue
            }
            // Genuine hardware underrun PLC ONLY when AVAudioPlayerNode has 0 frames left!
            if !receiveOnly, playbackQueue.scheduledFrames == 0,
               let prev = lastRealDownlinkPCM, hardwarePLCStreak < (prev.count >= 640 ? 1 : 2) {
                if hardwarePLCStreak == 0 { trackQuality(gap: true) }
                hardwarePLCStreak += 1
                let factor: Float = hardwarePLCStreak == 1 ? 0.65 : 0.35
                var faded = Data(capacity: prev.count)
                let totalSamples = prev.count / 2
                prev.withUnsafeBytes { raw in
                    let bytes = raw.bindMemory(to: UInt8.self)
                    for i in 0..<totalSamples {
                        let bits = UInt16(bytes[i * 2]) | (UInt16(bytes[i * 2 + 1]) << 8)
                        let sample = Int16(bitPattern: bits)
                        var out = Int16(max(-32_768, min(32_767, Int(Float(sample) * factor)))).littleEndian
                        withUnsafeBytes(of: &out) { faded.append(contentsOf: $0) }
                    }
                }
                lastRealDownlinkPCM = faded
                schedulePlayback(VoBLEPlaybackFrame(sequence: 0, pcm: faded, concealed: true))
            }
            return
        }
    }

    private static func hasAudibleEnergy(_ pcm: Data) -> Bool {
        let samples = pcm.count / 2
        guard samples > 0 else { return false }
        return pcm.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            var loud = 0
            for idx in 0..<samples {
                let bits = UInt16(bytes[idx * 2]) | (UInt16(bytes[idx * 2 + 1]) << 8)
                let sample = Int(Int16(bitPattern: bits))
                if sample >= 48 || sample <= -48 {
                    loud += 1
                    if loud >= 6 { return true }
                }
            }
            return false
        }
    }

    private func syncRouteCoexistenceProfile(notify: Bool) {
        let isHFP = !receiveOnly && Self.isBluetoothHFPRouteActive()
        playbackQueue.maximumFrames = 1280
        if isHFP != lastObservedHFP {
            resetBufferPolicy()
            lastObservedHFP = isHFP
            if notify {
                onBluetoothHFPChanged?(isHFP)
            }
        }
    }

    private func schedulePlayback(_ frame: VoBLEPlaybackFrame) {
        guard running, let player, engine?.isRunning == true else { return }
        if receiveOnly, Self.hasAudibleEnergy(frame.pcm) { onEarlyPlayback?() }
        let samples = frame.pcm.count / 2
        if samples > 160, playbackQueue.maximumFrames < 960 {
            playbackQueue.maximumFrames = 960
        }
        guard let format = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 8_000,
            channels: 1, interleaved: false),
              let buffer = AVAudioPCMBuffer(
                pcmFormat: format, frameCapacity: AVAudioFrameCount(samples)),
              let output = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(samples)
        if !receiveOnly {
            CallRecordingEngine.feedDownlinkPCM(frame.pcm)
        }
        let silentScreening = !receiveOnly && SmartVoicemailController.shouldMuteLocalPlayback
        let blend = !silentScreening && (frame.concealed || frame.resumed || previousConcealed)
        var framePeak = 0
        var low = Int16.max
        var high = Int16.min
        frame.pcm.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for index in 0..<samples {
                let bits = UInt16(bytes[index * 2]) | UInt16(bytes[index * 2 + 1]) << 8
                let sample = Int16(bitPattern: bits)
                let amp = abs(Int(sample))
                if !firstScheduled {
                    low = min(low, sample)
                    high = max(high, sample)
                }
                if amp > framePeak { framePeak = amp }
                let value = silentScreening ? Float.zero : Float(sample) / 32_768
                // Smooth the 2 ms boundary in place, without appending extra samples.
                output[index] = blend && index < 16
                    ? lastOutputSample + (value - lastOutputSample) * Float(index + 1) / 16 : value
            }
        }
        if framePeak > recentDownlinkPeak { recentDownlinkPeak = framePeak }
        if !receiveOnly && (isPlayingOutgoingRingback || outgoingRingbackDesired) && !frame.concealed && framePeak > 32 {
            setOutgoingRingbackEnabled(false)
        }
        guard playbackQueue.reserve(frames: samples) else { return }
        let generation = playbackGeneration
        // All but the sampled frame use dataConsumed. At most one delayed receipt
        // can occupy a queue slot, even if the output device disappears.
        let now = ProcessInfo.processInfo.systemUptime
        let first = timedCall != nil && !firstScheduled && !receiveOnly && !silentScreening
            && (playbackProbeAt == 0 || playbackProbeConfirmed)
            && !frame.concealed && framePeak > 64 && Int(high) - Int(low) > 64 && Self.hasAudibleEnergy(frame.pcm)
        let sequence = frame.sequence
        if first { firstScheduled = true }
        let trialSample = testingCallRoutes && firstRendered && !receiveOnly && !silentScreening
            && !frame.concealed && framePeak > 64 && playbackProbeConfirmed
            && now - playbackProbeAt >= 0.8 && Self.hasAudibleEnergy(frame.pcm)
        let verify = first || trialSample || (firstRendered && !receiveOnly && !silentScreening && !frame.concealed
            && framePeak > 64 && player.isPlaying && playbackQueue.maximumFrames >= samples * 4
            && now - engineStartedAt >= 1 && (playbackProbeAt == 0
                || (playbackProbeConfirmed && now - playbackProbeAt >= 5)))
        if verify {
            playbackProbeAt = now
            probeRenderSample = player.lastRenderTime?.sampleTime
            playbackProbeConfirmed = false
        }
        do {
            try ObjCExceptionBridge.run {
                VoBLEPlaybackScheduling.schedule(buffer, on: player, confirmPlayback: verify) {
                    [weak self] in
                    let rendered = ProcessInfo.processInfo.systemUptime
                    Task { @MainActor [weak self] in
                        guard let self, self.running, self.playbackGeneration == generation else { return }
                        if (first && !self.firstRendered) || trialSample {
                            self.firstRendered = true
                            self.onFirstRendered?(sequence, rendered,
                                max(0, Int((rendered - self.activeAt) * 1000)), generation)
                        }
                        if verify { self.playbackProbeConfirmed = true }
                        self.lastPlaybackCompletionAt = ProcessInfo.processInfo.systemUptime
                        self.playbackQueue.complete(frames: samples)
                        self.fillPlaybackQueue()
                    }
                }
                if !player.isPlaying { player.play() }
            }
            lastOutputSample = samples > 0 ? output[samples - 1] : 0
            previousConcealed = frame.concealed
#if DEBUG
            playedFrames += 1
#endif
        } catch {
            if first { firstScheduled = false }
            if verify { playbackProbeAt = 0; probeRenderSample = nil }
            playbackQueue.complete(frames: samples)
            Task { await AgentVerboseTraceRecorder.shared.recordFailure(category: "voble", phase: "schedule_playback", error: error) }
            scheduleDebouncedRestart(reason: "playback_exception")
        }
    }

    private func stopEngine() {
#if DEBUG
        if running { print(String(describing: "[iTamas VoBLE Audio] stopped").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression)) }
#endif
        playbackTask?.cancel(); playbackTask = nil
        syntheticUplinkTask?.cancel(); syntheticUplinkTask = nil
        voicemailNoMicMode = false
        configRestartTask?.cancel(); configRestartTask = nil
        if let observer = configChangeObserver {
            NotificationCenter.default.removeObserver(observer)
            configChangeObserver = nil
        }
        playbackGeneration = UUID()
        lastOutputSample = 0
        previousConcealed = false
        lastObservedHFP = false
        playbackQueue.maximumFrames = 1280
        playbackQueue.reset()
        lastRealDownlinkPCM = nil
        hardwarePLCStreak = 0
        pendingCapture.removeAll(keepingCapacity: true)
        if let engine {
            try? ObjCExceptionBridge.run {
                if captureInstalled { engine.inputNode.removeTap(onBus: 0) }
                if let sink = captureSink {
                    engine.disconnectNodeInput(sink)
                    engine.detach(sink)
                }
                engine.stop()
            }
        }
        captureSink = nil
        captureInstalled = false
        isPlayingOutgoingRingback = false
        try? ObjCExceptionBridge.run { ringbackPlayer?.stop() }
        try? ObjCExceptionBridge.run { player?.stop() }
        ringbackPlayer = nil; player = nil; engine = nil; encoder = nil; running = false
    }
}
