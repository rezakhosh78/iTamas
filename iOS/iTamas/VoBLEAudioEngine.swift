import AVFoundation
import Foundation

enum VoBLEPlaybackScheduling {
    static func schedule(_ buffer: AVAudioPCMBuffer, on player: AVAudioPlayerNode,
                         completion: @escaping @Sendable () -> Void) {
        // Refill when the player consumes data, not after Voice Processing I/O
        // and the receiver have presented it. The latter includes sink latency
        // and can starve a bounded streaming queue every few buffers.
        player.scheduleBuffer(buffer, completionCallbackType: .dataConsumed) { _ in completion() }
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
    private var engineStartedAt: TimeInterval = 0
    private var watchdogRestartCount = 0
    private var playbackGeneration = UUID()
    private var playbackQueue = PlaybackQueueTracker(maximumFrames: 1280)
    private var lastRealDownlinkPCM: Data?
    private var hardwarePLCStreak = 0
    private var pendingCapture = Data()
    private var muted = false
    private(set) var receiveOnly = false
    private(set) var voicemailNoMicMode = false
    private var captureInstalled = false
    private var earlyMediaAudibleObserved = false
    private var pendingEarlyFrames: [VoBLEPlaybackFrame] = []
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

    func stop() {
        let deactivateAppSession = gate.appAudioSessionActive
        let fields = ["app_owned_session": String(deactivateAppSession),
                      "callkit_audio_active": String(gate.callKitAudioActive),
                      "outputs": AVAudioSession.sharedInstance().currentRoute.outputs.map { $0.portType.rawValue }.joined(separator: ",")]
        Task { await AgentVerboseTraceRecorder.shared.recordEvent(source: "APP", category: "voble",
            phase: "audio_release", title: "VoBLE Release call audio", fields: fields) }
        gate = VoBLEAudioStartGate()
        watchdogRestartCount = 0
        earlyMediaAudibleObserved = false
        pendingEarlyFrames.removeAll(keepingCapacity: false)
        stopEngine()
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
            let engineGeneration = UUID()
            let encoder = VoicePCMEncoder()
            encoder.setMuted(muted)
            let noMicScreening = !receiveOnly && SmartVoicemailController.isMicSuppressed
            self.voicemailNoMicMode = noMicScreening
            try ObjCExceptionBridge.run {
                engine.attach(player)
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
            self.engine = engine; self.player = player; self.encoder = encoder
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
            lastPlaybackCompletionAt = nowUptime
            running = true; errorMessage = nil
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
                        let fields = ["engine_running": String(self.engine?.isRunning == true),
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
        while running, playbackQueue.scheduledFrames < playbackQueue.maximumFrames {
            if !pendingEarlyFrames.isEmpty {
                schedulePlayback(pendingEarlyFrames.removeFirst())
                continue
            }
            if let frame = transport.dequeuePlayback() {
                if !frame.concealed {
                    lastRealDownlinkPCM = frame.pcm
                    hardwarePLCStreak = 0
                }
                schedulePlayback(frame)
                continue
            }
            // Genuine hardware underrun PLC ONLY when AVAudioPlayerNode has 0 frames left!
            if !receiveOnly, playbackQueue.scheduledFrames == 0,
               let prev = lastRealDownlinkPCM, hardwarePLCStreak < 2 {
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
        var framePeak = 0
        frame.pcm.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for index in 0..<samples {
                let bits = UInt16(bytes[index * 2]) | UInt16(bytes[index * 2 + 1]) << 8
                let sample = Int16(bitPattern: bits)
                let amp = abs(Int(sample))
                if amp > framePeak { framePeak = amp }
                output[index] = silentScreening ? 0 : (Float(sample) / 32_768)
            }
        }
        if framePeak > recentDownlinkPeak { recentDownlinkPeak = framePeak }
        guard playbackQueue.reserve(frames: samples) else { return }
        let generation = playbackGeneration
        do {
            try ObjCExceptionBridge.run {
                VoBLEPlaybackScheduling.schedule(buffer, on: player) {
                    [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.running, self.playbackGeneration == generation else { return }
                        self.lastPlaybackCompletionAt = ProcessInfo.processInfo.systemUptime
                        self.playbackQueue.complete(frames: samples)
                        self.fillPlaybackQueue()
                    }
                }
                if !player.isPlaying { player.play() }
            }
#if DEBUG
            playedFrames += 1
#endif
        } catch {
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
        try? ObjCExceptionBridge.run { player?.stop() }
        player = nil; engine = nil; encoder = nil; running = false
    }
}
