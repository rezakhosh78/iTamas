import AVFoundation
import Combine
import CryptoKit
import Foundation
import Network
import UIKit

enum RemoteRelayError: LocalizedError {
    case notConfigured
    case notConnected
    case androidOffline
    case timeout
    case invalidResponse
    case serverError(String)

    var errorDescription: String? {
        switch self {
        case .notConfigured: return "Remote server is not configured"
        case .notConnected: return "Not connected to remote server"
        case .androidOffline: return "Android phone is offline on remote server"
        case .timeout: return "Remote server command timed out"
        case .invalidResponse: return "Invalid remote server response"
        case .serverError(let msg): return msg
        }
    }
}

struct RemoteRelayCallEvent: Equatable, Sendable {
    let callID: String
    let direction: String
    let state: String
    let number: String
    let slotIndex: Int
    let generation: UInt64
    var disconnectCode: Int? = nil
    var disconnectReason: String? = nil
}

/// Low-latency 8 kHz full-duplex AVAudioEngine for Remote Server voice calls (CallKit-compatible).
@MainActor
final class RemoteRelayAudioEngine {
    private(set) var running = false
    var onCapturedPCM: ((Data) -> Void)?

    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var captureSink: AVAudioSinkNode?
    private var encoder: VoicePCMEncoder?
    private var playbackFormat: AVAudioFormat?
    private var pendingCapture = Data()
    private var downlinkQueue: [Data] = []
    private var scheduledBuffers = 0
    private var muted = false
    private var desiredActive = false
    private var callKitAudioActive = false
    private var appOwnedAudioSession = false
    private(set) var voicemailNoMicMode = false
    private var syntheticUplinkTask: Task<Void, Never>?
    private var routeRecovery: Task<Void, Never>?
    private var configChangeObserver: NSObjectProtocol?
    private var interruptionObserver: NSObjectProtocol?

    init() {
        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: AVAudioSession.sharedInstance(),
            queue: .main
        ) { [weak self] notification in
            let rawType = (notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) ?? 0
            guard rawType == AVAudioSession.InterruptionType.ended.rawValue else { return }
            Task { @MainActor [weak self] in
                guard let self, self.desiredActive else { return }
                self.restartEngineIfReady()
            }
        }
    }

    deinit {
        if let configChangeObserver { NotificationCenter.default.removeObserver(configChangeObserver) }
        if let interruptionObserver { NotificationCenter.default.removeObserver(interruptionObserver) }
    }

    func prepareAndStart(managedByCallKit: Bool, callKitAudioActive: Bool) async {
        desiredActive = true
        self.callKitAudioActive = callKitAudioActive
        let suppressMic = SmartVoicemailController.isMicSuppressed
        if !suppressMic {
            let granted: Bool
            if #available(iOS 17.0, *) {
                granted = await AVAudioApplication.requestRecordPermission()
            } else {
                granted = await withCheckedContinuation { cont in
                    AVAudioSession.sharedInstance().requestRecordPermission { cont.resume(returning: $0) }
                }
            }
            guard granted, desiredActive else { return }
        }
        guard desiredActive else { return }

        // Use playback-only category during Voicemail screening so the iPhone microphone
        // never turns on; otherwise use full-duplex playAndRecord/voiceChat.
        if !managedByCallKit || !callKitAudioActive {
            let session = AVAudioSession.sharedInstance()
            if suppressMic {
                try? session.setCategory(.playback, mode: .default, options: [])
            } else {
                try? session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
                // HFP negotiates its own clock. Avoid forcing a route reconfiguration.
                if !session.currentRoute.outputs.contains(where: { $0.portType == .bluetoothHFP }) {
                    try? session.setPreferredSampleRate(48_000)
                }
                try? session.setPreferredIOBufferDuration(0.02)
            }
            try? session.setActive(true)
            appOwnedAudioSession = true
        }
        startEngineIfNeeded()
        // Re-verify engine startup after 350ms in case AVAudioSession route settled asynchronously.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard let self, self.desiredActive, !self.running else { return }
            self.startEngineIfNeeded()
        }
    }

    func setCallKitAudioActive(_ active: Bool) {
        let wasCallKitActive = callKitAudioActive
        callKitAudioActive = active
        if active && desiredActive {
            // If engine was previously started before CallKit activated the audio session,
            // rebuild the AVAudioEngine graph on CallKit's active voiceChat session so mic & earpiece work!
            if running && (!wasCallKitActive || appOwnedAudioSession) {
                appOwnedAudioSession = false
                restartEngineIfReady()
            } else {
                appOwnedAudioSession = false
                startEngineIfNeeded()
            }
        } else if !active && !appOwnedAudioSession {
            teardownEngine()
        }
    }

    func setMuted(_ value: Bool) {
        muted = value
        encoder?.setMuted(value)
    }

    func restartForVoicemailTakeOver() async {
        guard desiredActive, voicemailNoMicMode else { return }
        if appOwnedAudioSession {
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playAndRecord, mode: .voiceChat, options: [.allowBluetoothHFP])
            try? session.setActive(true)
        }
        restartEngineIfReady()
    }

    func enqueueDownlinkPCM(_ pcm16: Data) {
        guard desiredActive, !pcm16.isEmpty else { return }
        // Keep max 8 frames (160ms) queued to absorb internet jitter without building latency.
        if downlinkQueue.count >= 8 {
            downlinkQueue.removeFirst(downlinkQueue.count - 5)
        }
        downlinkQueue.append(pcm16)
        if running {
            drainPlaybackQueue()
        }
    }

    func stop() {
        desiredActive = false
        downlinkQueue.removeAll()
        pendingCapture.removeAll()
        teardownEngine()
        if appOwnedAudioSession {
            appOwnedAudioSession = false
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }

    private func restartEngineIfReady() {
        teardownEngine()
        downlinkQueue.removeAll(keepingCapacity: true)
        if desiredActive && (callKitAudioActive || appOwnedAudioSession) {
            startEngineIfNeeded()
            if !running {
                routeRecovery = Task { @MainActor [weak self] in
                    for delay in [180, 400, 800] {
                        do { try await Task.sleep(for: .milliseconds(delay)) } catch { return }
                        guard let self, self.desiredActive, !self.running,
                              self.callKitAudioActive || self.appOwnedAudioSession else { return }
                        self.startEngineIfNeeded()
                    }
                }
            }
        }
    }

    private func startEngineIfNeeded() {
        guard !running, desiredActive else { return }
        do {
            let noMicScreening = SmartVoicemailController.isMicSuppressed
            self.voicemailNoMicMode = noMicScreening
            let engine = AVAudioEngine()
            let player = AVAudioPlayerNode()
            let encoder = VoicePCMEncoder()
            encoder.setMuted(muted)

            try ObjCExceptionBridge.run {
                engine.attach(player)
                if !noMicScreening {
                    try engine.inputNode.setVoiceProcessingEnabled(true)
                    engine.inputNode.isVoiceProcessingBypassed = false
                    engine.inputNode.isVoiceProcessingAGCEnabled = true
                }
            }
            guard let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: 8_000,
                channels: 1, interleaved: false
            ) else { return }
            self.playbackFormat = format
            try CallAudioGraph.connectPlayback(player, engine: engine, format: format)

            var inRate: Double = 0
            if !noMicScreening {
                let input = engine.inputNode
                let inputFormat = input.outputFormat(forBus: 0)
                guard inputFormat.channelCount > 0, inputFormat.sampleRate > 0 else {
                    throw NSError(domain: "iTamas.AudioRoute", code: 1)
                }
                inRate = inputFormat.sampleRate

                if inputFormat.commonFormat == .pcmFormatFloat32 {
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
                            Task { @MainActor [weak self, weak encoder] in
                                guard let self, let encoder, self.encoder === encoder else { return }
                                self.acceptCaptured(encoded)
                            }
                        }
                        return noErr
                    }
                    try ObjCExceptionBridge.run {
                        engine.attach(sink)
                        engine.connect(input, to: sink, format: inputFormat)
                    }
                    self.captureSink = sink
                } else {
                    try CallAudioGraph.installCapture(input, format: nil) { [weak self, weak encoder] buffer, _ in
                        guard let encoded = encoder?.encode(buffer), !encoded.isEmpty else { return }
                        Task { @MainActor [weak self, weak encoder] in
                            guard let self, let encoder, self.encoder === encoder else { return }
                            self.acceptCaptured(encoded)
                        }
                    }
                }
            }

            try ObjCExceptionBridge.run {
                engine.prepare()
                try engine.start()
                player.play()
            }

            self.engine = engine
            self.player = player
            self.encoder = encoder
            self.scheduledBuffers = 0
            self.running = true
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
                              self.engine === engine, self.running,
                              self.voicemailNoMicMode else { return }
                        self.onCapturedPCM?(silentChunk)
                    }
                }
            }
            Task {
                await AgentVerboseTraceRecorder.shared.recordEvent(
                    source: "ios", category: "remote_relay", phase: "audio_engine_ready",
                    title: "Remote Relay voice engine is up",
                    fields: ["input_rate": String(inRate), "callkit_audio": String(callKitAudioActive)]
                )
            }

            if let old = configChangeObserver { NotificationCenter.default.removeObserver(old) }
            configChangeObserver = NotificationCenter.default.addObserver(
                forName: .AVAudioEngineConfigurationChange,
                object: engine,
                queue: .main
            ) { [weak self, weak engine] _ in
                Task { @MainActor [weak self, weak engine] in
                    guard let self, let engine, self.engine === engine, self.desiredActive else { return }
                    self.routeRecovery?.cancel()
                    self.routeRecovery = Task { @MainActor [weak self, weak engine] in
                        do { try await Task.sleep(for: .milliseconds(90)) } catch { return }
                        guard let self, let engine, self.engine === engine, self.desiredActive else { return }
                        self.restartEngineIfReady()
                    }
                }
            }
            drainPlaybackQueue()
        } catch {
            let errText = error.localizedDescription
            Task {
                await AgentVerboseTraceRecorder.shared.recordEvent(
                    source: "ios", category: "remote_relay", phase: "audio_engine_failed",
                    title: "Remote Relay voice engine failed",
                    detail: errText, isFailure: true
                )
            }
            teardownEngine(cancelRecovery: false)
        }
    }

    private func teardownEngine(cancelRecovery: Bool = true) {
        if cancelRecovery { routeRecovery?.cancel(); routeRecovery = nil }
        syntheticUplinkTask?.cancel(); syntheticUplinkTask = nil
        voicemailNoMicMode = false
        if let obs = configChangeObserver {
            NotificationCenter.default.removeObserver(obs)
            configChangeObserver = nil
        }
        pendingCapture.removeAll(keepingCapacity: true)
        player?.stop()
        engine?.stop()
        engine = nil
        player = nil
        captureSink = nil
        encoder = nil
        scheduledBuffers = 0
        running = false
    }

    private func acceptCaptured(_ data: Data) {
        guard running else { return }
        pendingCapture.append(data)
        while pendingCapture.count >= 320 {
            let chunk = Data(pendingCapture.prefix(320))
            pendingCapture.removeFirst(320)
            onCapturedPCM?(chunk)
        }
    }

    private func drainPlaybackQueue() {
        guard running, let player, let format = playbackFormat else { return }
        if !player.isPlaying { player.play() }
        while scheduledBuffers < 6, !downlinkQueue.isEmpty {
            let pcm = downlinkQueue.removeFirst()
            let sampleCount = pcm.count / 2
            guard sampleCount > 0,
                  let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(sampleCount)),
                  let channel = buffer.floatChannelData?[0] else { continue }
            buffer.frameLength = AVAudioFrameCount(sampleCount)
            let silentScreening = SmartVoicemailController.shouldMuteLocalPlayback
            pcm.withUnsafeBytes { raw in
                let ints = raw.bindMemory(to: Int16.self)
                for i in 0..<sampleCount {
                    channel[i] = silentScreening ? 0 : (Float(Int16(littleEndian: ints[i])) / 32768.0)
                }
            }
            scheduledBuffers += 1
            player.scheduleBuffer(buffer, completionCallbackType: .dataConsumed) { [weak self, weak player] _ in
                Task { @MainActor [weak self, weak player] in
                    guard let self, let player, self.player === player else { return }
                    self.scheduledBuffers = max(0, self.scheduledBuffers - 1)
                    self.drainPlaybackQueue()
                }
            }
        }
    }
}

/// Zero-dependency WebSocket + AES-256-GCM E2EE Remote Relay client for iOS.
/// Bridges two-way CallKit voice calls, SMS, live metrics, and remote controls over the internet.
@MainActor
final class RemoteRelayController: ObservableObject {
    private static let enabledKey = "itamas.remote_relay.enabled"
    private static let serverURLKey = "itamas.remote_relay.server_url"
    private static let roomIDKey = "itamas.remote_relay.room_id"
    private static let secretKey = "itamas.remote_relay.secret"
    private static let authTokenKey = "itamas.remote_relay.auth_token"
    private static let barkEnabledKey = "itamas.remote_relay.bark_enabled"
    private static let barkURLKey = "itamas.remote_relay.bark_url"
    private static let preferRemoteOnlyKey = "itamas.remote_relay.prefer_remote_only"
    private static let audioMagic: UInt8 = 0xA1
    private static let audioDirUplink: UInt8 = 0x02

    @Published var enabled: Bool {
        didSet { UserDefaults.standard.set(enabled, forKey: Self.enabledKey) }
    }
    @Published var serverURL: String {
        didSet { UserDefaults.standard.set(serverURL, forKey: Self.serverURLKey) }
    }
    @Published var roomID: String {
        didSet { UserDefaults.standard.set(roomID, forKey: Self.roomIDKey) }
    }
    @Published var secret: String {
        didSet { UserDefaults.standard.set(secret, forKey: Self.secretKey) }
    }
    @Published var authToken: String {
        didSet { UserDefaults.standard.set(authToken, forKey: Self.authTokenKey) }
    }
    @Published var barkEnabled: Bool {
        didSet { UserDefaults.standard.set(barkEnabled, forKey: Self.barkEnabledKey) }
    }
    @Published var barkURL: String {
        didSet { UserDefaults.standard.set(barkURL, forKey: Self.barkURLKey) }
    }
    @Published var preferRemoteOnly: Bool {
        didSet {
            UserDefaults.standard.set(preferRemoteOnly, forKey: Self.preferRemoteOnlyKey)
            notifyConnectionStateIfChanged()
        }
    }

    @Published private(set) var isConnected = false
    @Published private(set) var androidOnline = false
    @Published private(set) var e2eeVerified = false
    @Published private(set) var pingMs: Int?
    @Published private(set) var lastError: String?
    @Published private(set) var deviceInformation: AndroidAgentMetadata?
    @Published private(set) var activeCallID: String?
    @Published private(set) var activeCallDirection: String?
    @Published private(set) var activeCallNumber: String?
    @Published private(set) var activeCallState: String?

    var hasActiveCall: Bool { activeCallID != nil }
    var isAudioRunning: Bool { audioEngine.running }

    var onSMS: ((VoBLEAndroidSMS, String?) -> Void)?
    var onCallState: ((RemoteRelayCallEvent) -> Void)?
    var onMetricsUpdated: (() -> Void)?
    var onPingHeartbeat: (() -> Void)?
    var onConnectionChanged: (() -> Void)?

    private final class SocketDelegate: NSObject, URLSessionWebSocketDelegate, @unchecked Sendable {
        var onOpen: ((URLSessionWebSocketTask) -> Void)?
        var onClose: ((URLSessionWebSocketTask, URLSessionWebSocketTask.CloseCode, Data?) -> Void)?
        var onComplete: ((URLSessionTask, Error?) -> Void)?

        func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
            onOpen?(webSocketTask)
        }
        func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didCloseWith closeCode: URLSessionWebSocketTask.CloseCode, reason: Data?) {
            onClose?(webSocketTask, closeCode, reason)
        }
        func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
            onComplete?(task, error)
        }
    }

    private let audioEngine = RemoteRelayAudioEngine()
    private var audioUplinkSeq: UInt32 = 0
    private var mediaRequestedForCallID: String?
    private var mediaStartInFlightForCallID: String?
    private var wsSession: URLSession?
    private var wsDelegate: SocketDelegate?
    private var socketTask: URLSessionWebSocketTask?
    private var loopTask: Task<Void, Never>?
    private var loopGeneration: UInt64 = 0
    private var lastReportedConnectionKey = ""
    private var peerRevision: UInt64 = 0
    private var currentPeerID: String?
    private var radioReceivedAt: Date?

    // Retain names for the offline card, but never reuse a previous session's bars.
    var liveActivityPeerID: String? {
        guard isReadyForCommands, e2eeVerified,
              Date().timeIntervalSince(lastAndroidActivityAt) < 65 else { return nil }
        return currentPeerID
    }

    var liveActivityRadio: AndroidAgentMetadata? {
        guard liveActivityPeerID != nil, let radioReceivedAt,
              Date().timeIntervalSince(radioReceivedAt) < 65 else { return nil }
        return deviceInformation
    }

    private func notifyConnectionStateIfChanged(force: Bool = false) {
        let key = "\(enabled)|\(isConnected)|\(androidOnline)|\(e2eeVerified)|\(preferRemoteOnly)"
        guard force || key != lastReportedConnectionKey else { return }
        if !isReadyForCommands || !e2eeVerified {
            peerRevision &+= 1
            currentPeerID = nil
            radioReceivedAt = nil
        }
        lastReportedConnectionKey = key
        onConnectionChanged?()
    }
    private var pingTask: Task<Void, Never>?
    private var pendingRelayPingSentAt: Date?
    private var lastServerActivityAt: Date = .distantPast
    private var lastAndroidActivityAt: Date = .distantPast
    private var androidLivenessProbeInFlight = false
    private var pathMonitor: NWPathMonitor?
    private var lastNetworkSatisfied: Bool?
    private var lastNetworkInterfaceSignature: String?
    private var pending: [String: (CheckedContinuation<(ok: Bool, code: String, detail: String), Error>, Task<Void, Never>)] = [:]

    var isReadyForCommands: Bool {
        enabled && isConnected && androidOnline
    }

    var statusTextEN: String {
        guard enabled else { return "Disabled" }
        if let err = lastError, err.contains("mismatch") || err.contains("E2EE") {
            return "Key mismatch · Re-scan QR"
        }
        if isConnected && androidOnline && e2eeVerified { return "Connected · Android online" }
        if isConnected && androidOnline { return "Verifying encryption key…" }
        if isConnected { return "Connected · waiting for Android" }
        if !serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "Connecting…" }
        return "Not configured"
    }

    var statusTextFA: String {
        guard enabled else { return "غیرفعال" }
        if let err = lastError, err.contains("mismatch") || err.contains("E2EE") {
            return "خطای کلید مشترک · QR را دوباره اسکن کنید"
        }
        if isConnected && androidOnline && e2eeVerified { return "متصل · اندروید آنلاین است" }
        if isConnected && androidOnline { return "در حال تایید کلید رمزنگاری…" }
        if isConnected { return "متصل به سرور · در انتظار اندروید" }
        if !serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return "در حال اتصال…" }
        return "تنظیم نشده"
    }

    init() {
        let d = UserDefaults.standard
        enabled = d.bool(forKey: Self.enabledKey)
        serverURL = d.string(forKey: Self.serverURLKey) ?? ""
        roomID = d.string(forKey: Self.roomIDKey) ?? ""
        secret = d.string(forKey: Self.secretKey) ?? ""
        authToken = d.string(forKey: Self.authTokenKey) ?? ""
        barkEnabled = d.object(forKey: Self.barkEnabledKey) as? Bool ?? true
        barkURL = d.string(forKey: Self.barkURLKey) ?? ""
        preferRemoteOnly = d.bool(forKey: Self.preferRemoteOnlyKey)
        audioEngine.onCapturedPCM = { [weak self] pcm in
            self?.sendAudioPCM(pcm)
        }
    }

    func beginCall(callID: String, direction: String, number: String, state: String) {
        activeCallID = callID
        activeCallDirection = direction
        activeCallNumber = number
        activeCallState = state
    }

    func updateCallState(callID: String, state: String, number: String? = nil) {
        if activeCallID == nil || (activeCallID?.hasPrefix("pending-remote") == true) || activeCallID == callID {
            activeCallID = callID
        }
        activeCallState = state
        if let number, !number.isEmpty { activeCallNumber = number }
    }

    func clearActiveCall() {
        stopAudio()
        activeCallID = nil
        activeCallDirection = nil
        activeCallNumber = nil
        activeCallState = nil
        mediaRequestedForCallID = nil
        mediaStartInFlightForCallID = nil
    }

    func acknowledgeSMS(deliveryID: String) {
        let clean = deliveryID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !clean.isEmpty, isReadyForCommands else { return }
        Task {
            _ = try? await sendCommand("sms_ack", body: ["delivery_id": clean], timeout: 6)
        }
    }

    func requestSMSRefresh() async {
        guard isReadyForCommands else { return }
        _ = try? await sendCommand("sms_refresh", timeout: 8)
    }

    func ensureRemoteAudioStarted(
        managedByCallKit: Bool,
        callKitAudioActive: Bool,
        forceMediaStart: Bool = false
    ) async {
        let callID = activeCallID ?? "remote-call"
        // Start local audio engine immediately in parallel with Android start_media negotiation
        await audioEngine.prepareAndStart(managedByCallKit: managedByCallKit, callKitAudioActive: callKitAudioActive)
        if forceMediaStart {
            mediaRequestedForCallID = nil
        }
        if mediaRequestedForCallID != callID && (forceMediaStart || mediaStartInFlightForCallID != callID) {
            mediaStartInFlightForCallID = callID
            defer {
                if mediaStartInFlightForCallID == callID {
                    mediaStartInFlightForCallID = nil
                }
            }
            for attempt in 1...3 {
                guard hasActiveCall, (activeCallID ?? "remote-call") == callID else { return }
                let reqBody: [String: Any] = forceMediaStart ? ["force_restart": true] : [:]
                let reply = try? await sendCommand("start_media", callID: callID, body: reqBody, timeout: 8)
                let ok = reply?.ok == true
                Task {
                    await AgentVerboseTraceRecorder.shared.recordEvent(
                        source: "ios", category: "remote_relay", phase: "start_media",
                        title: "Remote Relay start_media",
                        fields: ["attempt": String(attempt), "ok": String(ok), "detail": reply?.detail ?? "timeout"],
                        isFailure: !ok
                    )
                }
                if ok {
                    mediaRequestedForCallID = callID
                    break
                }
                if attempt < 3 {
                    try? await Task.sleep(for: .milliseconds(attempt == 1 ? 350 : 750))
                }
            }
        }
    }

    func setCallKitAudioActive(_ active: Bool) {
        audioEngine.setCallKitAudioActive(active)
    }

    func setMuted(_ muted: Bool) {
        audioEngine.setMuted(muted)
    }

    func restartAudioForVoicemailTakeOver() async {
        await audioEngine.restartForVoicemailTakeOver()
    }

    func stopAudio() {
        audioEngine.stop()
        audioUplinkSeq = 0
    }

    func startIfEnabled() {
        guard enabled else { stop(); return }
        guard !serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !roomID.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !secret.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            return
        }
        startNetworkPathMonitorIfNeeded()
        if loopTask != nil { return }
        loopGeneration &+= 1
        let myGen = loopGeneration
        lastError = nil
        loopTask = Task { @MainActor [weak self] in
            await self?.runConnectionLoop(generation: myGen)
        }
    }

    private func startNetworkPathMonitorIfNeeded() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        monitor.pathUpdateHandler = { [weak self] path in
            let satisfied = (path.status == .satisfied)
            var ifaceParts: [String] = []
            if path.usesInterfaceType(.wifi) { ifaceParts.append("wifi") }
            if path.usesInterfaceType(.cellular) { ifaceParts.append("cell") }
            if path.usesInterfaceType(.wiredEthernet) { ifaceParts.append("eth") }
            let sig = ifaceParts.joined(separator: ",")
            Task { @MainActor [weak self] in
                guard let self, self.enabled else { return }
                let prevSatisfied = self.lastNetworkSatisfied
                let prevSig = self.lastNetworkInterfaceSignature
                self.lastNetworkSatisfied = satisfied
                self.lastNetworkInterfaceSignature = sig
                if !satisfied {
                    // iPhone lost internet completely: tear down any half-open WebSocket IMMEDIATELY
                    // so Dynamic Island & UI drop to Offline right away instead of hanging on TCP!
                    if self.isConnected || self.androidOnline || self.socketTask != nil {
                        self.lastError = "No internet connection"
                        self.socketTask?.cancel(with: .goingAway, reason: nil)
                        self.wsSession?.invalidateAndCancel()
                        self.pingTask?.cancel(); self.pingTask = nil
                        self.socketTask = nil
                        self.wsSession = nil
                        self.wsDelegate = nil
                        self.isConnected = false
                        self.androidOnline = false
                        self.e2eeVerified = false
                        self.pingMs = nil
                        self.pendingRelayPingSentAt = nil
                        self.failAllPending(RemoteRelayError.notConnected)
                        self.notifyConnectionStateIfChanged()
                    }
                } else if prevSatisfied == false || (prevSig != nil && prevSig != sig && !sig.isEmpty) {
                    // Network returned or switched interface (e.g. Wi-Fi <-> 5G): verify/reconnect fast!
                    if self.isConnected {
                        self.measurePingNow()
                    } else if self.enabled {
                        self.restart()
                    }
                }
            }
        }
        monitor.start(queue: DispatchQueue(label: "com.itamas.remote.pathmonitor", qos: .utility))
        pathMonitor = monitor
    }

    private func stopNetworkPathMonitor() {
        pathMonitor?.cancel()
        pathMonitor = nil
        lastNetworkSatisfied = nil
        lastNetworkInterfaceSignature = nil
    }

    func restart() {
        stop()
        startIfEnabled()
    }

    func disconnect() {
        enabled = false
        lastError = nil
        clearActiveCall()
        stop()
        Task {
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "ios", category: "remote_relay", phase: "disconnected_by_user",
                title: "Remote Server disconnected by user"
            )
        }
    }

    func stop() {
        loopGeneration &+= 1
        stopNetworkPathMonitor()
        stopAudio()
        loopTask?.cancel(); loopTask = nil
        pingTask?.cancel(); pingTask = nil
        socketTask?.cancel(with: .normalClosure, reason: nil)
        socketTask = nil
        wsSession?.invalidateAndCancel()
        wsSession = nil
        wsDelegate = nil
        isConnected = false
        androidOnline = false
        e2eeVerified = false
        pingMs = nil
        pendingRelayPingSentAt = nil
        androidLivenessProbeInFlight = false
        failAllPending(RemoteRelayError.notConnected)
        notifyConnectionStateIfChanged()
    }

    func applyConfig(enabled: Bool, url: String, room: String, secret: String, token: String, barkOn: Bool? = nil, bark: String? = nil, preferRemoteOnly: Bool? = nil) {
        var cleanURL = url.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleanURL.hasSuffix("/") { cleanURL.removeLast() }
        let cleanRoom = room.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanSecret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        let transportChanged = (cleanURL != self.serverURL)
            || (cleanRoom != self.roomID)
            || (cleanSecret != self.secret)
            || (cleanToken != self.authToken)
        self.serverURL = cleanURL
        self.roomID = cleanRoom
        self.secret = cleanSecret
        self.authToken = cleanToken
        if let barkOn {
            self.barkEnabled = barkOn
        }
        if let bark {
            var cleanBark = bark.trimmingCharacters(in: .whitespacesAndNewlines)
            while cleanBark.hasSuffix("/") { cleanBark.removeLast() }
            if !cleanBark.isEmpty && !cleanBark.hasPrefix("http://") && !cleanBark.hasPrefix("https://") {
                cleanBark = "https://api.day.app/" + cleanBark
            }
            self.barkURL = cleanBark
        }
        if let preferRemoteOnly {
            self.preferRemoteOnly = preferRemoteOnly
        }
        self.enabled = enabled
        if enabled && !cleanURL.isEmpty {
            if !transportChanged && loopTask != nil && isConnected {
                syncBarkConfigToServer()
                notifyConnectionStateIfChanged(force: true)
            } else {
                restart()
                notifyConnectionStateIfChanged(force: true)
            }
        } else {
            stop()
            notifyConnectionStateIfChanged(force: true)
        }
    }

    func syncBarkConfigToServer() {
        guard isConnected, let socket = socketTask else { return }
        var cleaned = barkURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while cleaned.hasSuffix("/") { cleaned.removeLast() }
        let payload: [String: Any] = [
            "relay_config": [
                "bark_enabled": barkEnabled && !cleaned.isEmpty,
                "bark_url": cleaned
            ]
        ]
        if let data = try? JSONSerialization.data(withJSONObject: payload),
           let str = String(data: data, encoding: .utf8) {
            socket.send(.string(str)) { _ in }
        }
    }

    @discardableResult
    func importFromShareURI(_ raw: String) -> Bool {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let components = URLComponents(string: trimmed),
              let items = components.queryItems else { return false }
        let map = Dictionary(uniqueKeysWithValues: items.compactMap { item -> (String, String)? in
            guard let val = item.value else { return nil }
            return (item.name, val)
        })
        guard let u = map["url"], !u.isEmpty,
              let r = map["room"], !r.isEmpty,
              let s = map["secret"], !s.isEmpty else { return false }
        applyConfig(enabled: true, url: u, room: r, secret: s, token: map["token"] ?? "")
        return true
    }

    func sendCommand(
        _ command: String,
        callID: String = "",
        generation: UInt64 = 0,
        body: [String: Any] = [:],
        timeout: TimeInterval = 22
    ) async throws -> (ok: Bool, code: String, detail: String) {
        guard enabled else { throw RemoteRelayError.notConfigured }
        guard isConnected, let socket = socketTask else { throw RemoteRelayError.notConnected }
        guard androidOnline || command == "ping" else { throw RemoteRelayError.androidOffline }

        let reqID = UUID().uuidString
        let envelope: [String: Any] = [
            "type": "request",
            "request_id": reqID,
            "command": command,
            "call_id": callID,
            "generation": generation,
            "body": body,
            "ts": Int(Date().timeIntervalSince1970 * 1000)
        ]
        let encryptedText = try encryptJSON(envelope)

        return try await withCheckedThrowingContinuation { continuation in
            let timerTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(timeout))
                guard !Task.isCancelled, let self, let entry = self.pending.removeValue(forKey: reqID) else { return }
                entry.0.resume(throwing: RemoteRelayError.timeout)
            }
            pending[reqID] = (continuation, timerTask)
            socket.send(.string(encryptedText)) { [weak self] error in
                if let error {
                    Task { @MainActor [weak self] in
                        if let entry = self?.pending.removeValue(forKey: reqID) {
                            entry.1.cancel()
                            entry.0.resume(throwing: error)
                        }
                    }
                }
            }
        }
    }

    private func verifyE2EEHandshake() {
        Task { @MainActor [weak self] in
            guard let self, self.isReadyForCommands else { return }
            do {
                let startedAt = Date()
                let reply = try await self.sendCommand("ping", timeout: 8)
                if reply.ok {
                    let measured = max(1, Int((Date().timeIntervalSince(startedAt) * 1000).rounded()))
                    self.pingMs = measured
                    if !self.e2eeVerified {
                        self.e2eeVerified = true
                        if self.lastError?.contains("mismatch") == true || self.lastError?.contains("E2EE") == true {
                            self.lastError = nil
                        }
                        self.notifyConnectionStateIfChanged()
                    }
                    await self.refreshDeviceInformation()
                }
            } catch {
                // Keep existing state; explicit decrypt failures already update lastError.
            }
        }
    }

    func measurePingNow() {
        guard isConnected, let task = socketTask else { return }
        let sentAt = Date()
        pendingRelayPingSentAt = sentAt
        task.send(.string("{\"relay_ping\":true}")) { [weak self, weak task] err in
            if let err {
                Task { @MainActor [weak self, weak task] in
                    guard let self, let task, self.socketTask === task else { return }
                    self.lastError = err.localizedDescription
                    task.cancel(with: .goingAway, reason: nil)
                }
            }
        }
        // Fail fast if a background-resumed socket is half-open and ignores the ping.
        Task { @MainActor [weak self, weak task] in
            try? await Task.sleep(for: .seconds(5.0))
            guard let self, let task, self.socketTask === task, self.isConnected else { return }
            if let pending = self.pendingRelayPingSentAt, pending == sentAt {
                self.lastError = "Remote Server ping timed out"
                task.cancel(with: .goingAway, reason: nil)
            }
        }
    }

    func refreshDeviceInformation() async {
        guard isReadyForCommands, e2eeVerified else { return }
        let revision = peerRevision
        do {
            let startedAt = Date()
            let reply = try await sendCommand("device_info", timeout: 10)
            guard revision == peerRevision, isReadyForCommands, e2eeVerified, reply.ok, let data = reply.detail.data(using: .utf8) else { return }
            if pingMs == nil {
                pingMs = max(1, Int((Date().timeIntervalSince(startedAt) * 1000).rounded()))
            }
            applyDecodedMetadata(from: data)
        } catch {
            // Keep existing metadata on transient failure
        }
    }

    private func sendAudioPCM(_ pcm16: Data) {
        guard enabled, isConnected, hasActiveCall, let socket = socketTask else { return }
        let outbound = SmartVoicemailController.interceptUplinkPCM(pcm16)
        CallRecordingEngine.feedUplinkPCM(outbound)
        let mulaw = VoBLEMULaw.encode(outbound)
        guard !mulaw.isEmpty else { return }
        let seq = audioUplinkSeq
        audioUplinkSeq &+= 1
        guard let packet = try? encryptBinaryAudio(direction: Self.audioDirUplink, seq: seq, mulaw: mulaw) else { return }
        socket.send(.data(packet)) { _ in }
    }

    private func handleIncomingBinary(_ data: Data) {
        guard data.count >= 34, data[data.startIndex] == Self.audioMagic else { return }
        guard let mulaw = try? decryptBinaryAudio(data) else { return }
        lastAndroidActivityAt = Date()
        if !e2eeVerified {
            e2eeVerified = true
            if lastError?.contains("mismatch") == true || lastError?.contains("E2EE") == true {
                lastError = nil
            }
            onConnectionChanged?()
        }
        let pcm16 = VoBLEMULaw.decode(mulaw)
        CallRecordingEngine.feedDownlinkPCM(pcm16)
        audioEngine.enqueueDownlinkPCM(pcm16)
    }

    private func buildWebSocketURL() -> URL? {
        var raw = serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while raw.hasSuffix("/") { raw.removeLast() }
        guard !raw.isEmpty else { return nil }
        let lower = raw.lowercased()
        if lower.hasPrefix("https://") { raw = "wss://" + raw.dropFirst(8) }
        else if lower.hasPrefix("http://") { raw = "ws://" + raw.dropFirst(7) }
        else if lower.hasPrefix("wss://") { raw = "wss://" + raw.dropFirst(6) }
        else if lower.hasPrefix("ws://") { raw = "ws://" + raw.dropFirst(5) }
        else { raw = "wss://" + raw }

        guard var comps = URLComponents(string: raw) else { return nil }
        if comps.path.isEmpty || comps.path == "/" { comps.path = "/ws" }
        var queryItems = [
            URLQueryItem(name: "room", value: roomID.trimmingCharacters(in: .whitespacesAndNewlines)),
            URLQueryItem(name: "role", value: "ios")
        ]
        let tok = authToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !tok.isEmpty { queryItems.append(URLQueryItem(name: "token", value: tok)) }
        comps.queryItems = queryItems
        return comps.url
    }

    private func runConnectionLoop(generation myGen: UInt64) async {
        var backoff: Double = 2.0
        while !Task.isCancelled && enabled && loopGeneration == myGen {
            guard let wsURL = buildWebSocketURL() else {
                if loopGeneration == myGen { lastError = "Invalid server URL" }
                break
            }
            let hostLabel = wsURL.host ?? "unknown"
            Task {
                await AgentVerboseTraceRecorder.shared.recordEvent(
                    source: "ios", category: "remote_relay", phase: "connecting",
                    title: "Remote Server connecting", fields: ["host": hostLabel]
                )
            }

            let config = URLSessionConfiguration.ephemeral
            // Bypass system HTTP/SOCKS proxies; note iOS OS-level VPN tunnels are controlled by the VPN app.
            config.connectionProxyDictionary = [:]
            config.waitsForConnectivity = false
            config.timeoutIntervalForRequest = 15
            config.timeoutIntervalForResource = 3600

            let delegate = SocketDelegate()
            let session = URLSession(configuration: config, delegate: delegate, delegateQueue: nil)
            wsDelegate = delegate
            wsSession = session

            var request = URLRequest(url: wsURL)
            request.timeoutInterval = 15
            request.setValue("iTamas-iOS/1.1.5", forHTTPHeaderField: "User-Agent")

            let task = session.webSocketTask(with: request)
            socketTask = task

            delegate.onOpen = { [weak self, weak task] openedTask in
                Task { @MainActor [weak self, weak task] in
                    guard let self, let task, self.loopGeneration == myGen,
                          self.socketTask === task, openedTask === task else { return }
                    self.isConnected = true
                    self.lastServerActivityAt = Date()
                    self.lastError = nil
                    self.syncBarkConfigToServer()
                    if self.hasActiveCall && self.activeCallState == "active", let cid = self.activeCallID {
                        self.mediaRequestedForCallID = nil
                        self.mediaStartInFlightForCallID = nil
                        Task { @MainActor [weak self] in
                            guard let self, self.loopGeneration == myGen else { return }
                            await self.ensureRemoteAudioStarted(
                                managedByCallKit: CallKitController.shared.managesCurrentCall,
                                callKitAudioActive: CallKitController.shared.audioSessionIsActive
                            )
                            _ = cid
                        }
                    }
                    self.notifyConnectionStateIfChanged()
                    await AgentVerboseTraceRecorder.shared.recordEvent(
                        source: "ios", category: "remote_relay", phase: "connected",
                        title: "Remote Server connected", fields: ["host": hostLabel]
                    )
                }
            }
            delegate.onClose = { [weak self, weak task] closedTask, code, _ in
                Task { @MainActor [weak self, weak task] in
                    guard let self, let task, self.loopGeneration == myGen,
                          self.socketTask === task, closedTask === task else { return }
                    task.cancel(with: .goingAway, reason: nil)
                    await AgentVerboseTraceRecorder.shared.recordEvent(
                        source: "ios", category: "remote_relay", phase: "closed",
                        title: "Remote Server closed", fields: ["code": String(code.rawValue)]
                    )
                }
            }

            task.resume()

            pingTask?.cancel()
            pingTask = Task { @MainActor [weak self, weak task] in
                var firstTick = true
                while !Task.isCancelled, let self, let task, self.loopGeneration == myGen, self.socketTask === task {
                    try? await Task.sleep(for: .seconds(firstTick ? 1.5 : 6))
                    firstTick = false
                    guard !Task.isCancelled, self.loopGeneration == myGen,
                          self.socketTask === task, self.isConnected else { continue }
                    let now = Date()
                    // 1. Dead-socket detector: if our previous relay_ping got ZERO relay_pong
                    //    within 5.5s (half-open TCP / silent network drop), cancel immediately so
                    //    Dynamic Island & UI flip to Offline instead of staying stuck online!
                    if let unansweredAt = self.pendingRelayPingSentAt,
                       now.timeIntervalSince(unansweredAt) >= 5.5 {
                        self.lastError = "Remote Server timed out"
                        self.pendingRelayPingSentAt = nil
                        task.cancel(with: .goingAway, reason: nil)
                        break
                    }
                    // 2. Send app-level relay_ping (keeps VPS & Cloudflare Worker alive + measures RTT).
                    self.pendingRelayPingSentAt = now
                    task.send(.string("{\"relay_ping\":true}")) { [weak self, weak task] err in
                        if let err {
                            Task { @MainActor [weak self, weak task] in
                                guard let self, let task, self.loopGeneration == myGen,
                                      self.socketTask === task else { return }
                                self.lastError = err.localizedDescription
                                task.cancel(with: .goingAway, reason: nil)
                            }
                        }
                    }
                    // 3. Fast silent Android peer detector (8–12s total detection time):
                    //    if Android hasn't sent any genuine E2EE frame for >=8s, send a lightweight
                    //    E2EE ping (4s timeout) so silent Android internet loss flips Dynamic Island
                    //    & Lock Screen to Offline cleanly even when relay_pong still succeeds!
                    if self.androidOnline,
                       !self.androidLivenessProbeInFlight,
                       now.timeIntervalSince(self.lastAndroidActivityAt) >= 8.0 {
                        self.androidLivenessProbeInFlight = true
                        Task { @MainActor [weak self, weak task] in
                            guard let self, let task else { return }
                            defer { self.androidLivenessProbeInFlight = false }
                            do {
                                let started = Date()
                                let reply = try await self.sendCommand("ping", timeout: 4)
                                guard self.loopGeneration == myGen, self.socketTask === task else { return }
                                if reply.ok {
                                    self.lastAndroidActivityAt = Date()
                                    let rtt = max(1, Int((Date().timeIntervalSince(started) * 1000).rounded()))
                                    if rtt < 15_000 { self.pingMs = rtt }
                                    self.onPingHeartbeat?()
                                }
                            } catch {
                                guard self.loopGeneration == myGen, self.socketTask === task else { return }
                                // Android stopped answering E2EE ping -> mark Android offline immediately
                                // so Dynamic Island & Lock Screen drop to 0 bars (Offline)!
                                if self.androidOnline || self.e2eeVerified {
                                    self.androidOnline = false
                                    self.e2eeVerified = false
                                    self.pingMs = nil
                                    self.failAllPending(RemoteRelayError.androidOffline)
                                    self.notifyConnectionStateIfChanged()
                                    Task {
                                        await AgentVerboseTraceRecorder.shared.recordEvent(
                                            source: "ios", category: "remote_relay",
                                            phase: "android_liveness_timeout",
                                            title: "Android peer timed out on Remote Server",
                                            fields: ["host": hostLabel], isFailure: true
                                        )
                                    }
                                }
                            }
                        }
                    }
                }
            }

            do {
                while !Task.isCancelled && enabled && loopGeneration == myGen && socketTask === task {
                    let message = try await task.receive()
                    guard loopGeneration == myGen && socketTask === task else { break }
                    lastServerActivityAt = Date()
                    if !isConnected {
                        isConnected = true
                        lastError = nil
                        notifyConnectionStateIfChanged()
                    }
                    backoff = 2.0
                    switch message {
                    case .string(let text):
                        handleIncomingText(text)
                    case .data(let data):
                        if data.first == Self.audioMagic {
                            handleIncomingBinary(data)
                        } else if let text = String(data: data, encoding: .utf8) {
                            handleIncomingText(text)
                        }
                    @unknown default:
                        break
                    }
                }
            } catch {
                if !Task.isCancelled && enabled && loopGeneration == myGen {
                    let errMsg = error.localizedDescription
                    if lastError != errMsg { lastError = errMsg }
                    Task {
                        await AgentVerboseTraceRecorder.shared.recordEvent(
                            source: "ios", category: "remote_relay", phase: "error",
                            title: "Remote Server connection failed",
                            detail: errMsg,
                            fields: ["host": hostLabel], isFailure: true
                        )
                    }
                }
            }

            task.cancel(with: .goingAway, reason: nil)
            session.invalidateAndCancel()
            // Strict generation fence: an older cancelled loop MUST NEVER touch the newer
            // loop's socketTask, pingTask, loopTask, or connection state!
            guard loopGeneration == myGen else { return }
            pingTask?.cancel(); pingTask = nil
            if socketTask === task { socketTask = nil }
            if wsSession === session { wsSession = nil; wsDelegate = nil }
            isConnected = false
            androidOnline = false
            e2eeVerified = false
            pingMs = nil
            pendingRelayPingSentAt = nil
            failAllPending(RemoteRelayError.notConnected)
            notifyConnectionStateIfChanged()

            guard !Task.isCancelled && enabled && loopGeneration == myGen else { break }
            let waitSec = hasActiveCall ? min(backoff, 1.0) : backoff
            try? await Task.sleep(for: .seconds(waitSec))
            backoff = hasActiveCall ? 1.0 : min(15.0, backoff * 2.0)
        }
        if loopGeneration == myGen {
            loopTask = nil
        }
    }

    private func handleIncomingText(_ text: String) {
        guard let rawData = text.data(using: .utf8),
              let wrapper = (try? JSONSerialization.jsonObject(with: rawData)) as? [String: Any] else { return }

        if let ev = wrapper["relay_event"] as? String {
            if ev == "peer_status" {
                let online = wrapper["android_online"] as? Bool ?? false
                let changed = androidOnline != online
                androidOnline = online
                if !online {
                    e2eeVerified = false
                }
                if changed { notifyConnectionStateIfChanged() }
                if online && (changed || !e2eeVerified) {
                    verifyE2EEHandshake()
                }
            } else if ev == "peer_offline" {
                if androidOnline || e2eeVerified {
                    androidOnline = false
                    e2eeVerified = false
                    notifyConnectionStateIfChanged()
                }
            }
            return
        }
        if wrapper["relay_pong"] != nil {
            if let sentAt = pendingRelayPingSentAt {
                pendingRelayPingSentAt = nil
                let ms = max(1, Int((Date().timeIntervalSince(sentAt) * 1000).rounded()))
                if ms < 15_000 {
                    pingMs = ms
                }
            }
            // Intentionally do NOT call `onPingHeartbeat?()` on server-generated `relay_pong`:
            // only genuine decrypted E2EE frames/pings from Android may slide Dynamic Island's staleDate!
            return
        }
        guard wrapper["v"] as? String == "e2ee",
              let ivB64 = wrapper["iv"] as? String,
              let ctB64 = wrapper["ct"] as? String else { return }
        let envelope: [String: Any]
        do {
            envelope = try decryptJSON(ivB64: ivB64, ctB64: ctB64)
        } catch {
            let mismatchMsg = "Shared secret mismatch (Re-scan QR)"
            let changed = e2eeVerified || lastError != mismatchMsg
            e2eeVerified = false
            lastError = mismatchMsg
            if changed { notifyConnectionStateIfChanged() }
            let errDetail = error.localizedDescription
            Task {
                await AgentVerboseTraceRecorder.shared.recordEvent(
                    source: "ios", category: "remote_relay", phase: "e2ee_mismatch",
                    title: "Remote Server key mismatch",
                    detail: errDetail, isFailure: true
                )
            }
            return
        }
        lastAndroidActivityAt = Date()
        if !androidOnline {
            androidOnline = true
            notifyConnectionStateIfChanged()
        }
        if !e2eeVerified {
            e2eeVerified = true
            if lastError?.contains("mismatch") == true || lastError?.contains("E2EE") == true {
                lastError = nil
            }
            notifyConnectionStateIfChanged()
        }
        // Genuine E2EE traffic arrived from Android -> slide Dynamic Island's 65s keepalive forward.
        if isReadyForCommands {
            onPingHeartbeat?()
        }

        let kind = envelope["type"] as? String ?? ""
        if kind == "response", let reqID = envelope["request_id"] as? String {
            if let entry = pending.removeValue(forKey: reqID) {
                entry.1.cancel()
                let ok = envelope["ok"] as? Bool ?? false
                let code = envelope["code"] as? String ?? ""
                let detail = envelope["detail"] as? String ?? ""
                entry.0.resume(returning: (ok, code, detail))
            }
            return
        }

        if kind == "event" {
            let cmd = envelope["command"] as? String ?? ""
            let body = envelope["body"] as? [String: Any] ?? [:]
            if cmd == "metrics_update" {
                if let data = try? JSONSerialization.data(withJSONObject: body) {
                    applyDecodedMetadata(from: data)
                }
            } else if cmd == "sms_event" {
                let sms = VoBLEAndroidSMS(
                    sender: body["sender"] as? String ?? "",
                    content: body["content"] as? String ?? "",
                    timestamp: body["timestamp"] as? String ?? "",
                    deliveryID: body["delivery_id"] as? String ?? "",
                    simSlot: body["sim_slot"] as? String ?? ""
                )
                onSMS?(sms, deviceInformation?.agentID)
            } else if cmd == "call_state" {
                let callID = envelope["call_id"] as? String ?? ""
                let gen = (envelope["generation"] as? NSNumber)?.uint64Value ?? 0
                let dcCode = (body["disconnect_code"] as? NSNumber)?.intValue
                let dcReason = (body["disconnect_reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                let event = RemoteRelayCallEvent(
                    callID: callID,
                    direction: body["direction"] as? String ?? "incoming",
                    state: body["state"] as? String ?? "",
                    number: body["number"] as? String ?? "",
                    slotIndex: (body["slot_index"] as? NSNumber)?.intValue ?? -1,
                    generation: gen,
                    disconnectCode: dcCode,
                    disconnectReason: dcReason?.isEmpty == false ? dcReason : nil
                )
                onCallState?(event)
            }
        }
    }

    private func applyDecodedMetadata(from data: Data) {
        if let rawObj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let agentID = rawObj["agent_id"] as? String, !agentID.isEmpty {
            let hasRadio = rawObj["radio_slots"] is [Any] || rawObj["sim_slots"] is [Any]
            if currentPeerID == agentID, rawObj["sim_slots"] == nil, let current = deviceInformation,
               let merged = try? AndroidAgentMetadata.mergingMetrics(data, expectedID: agentID, into: current) {
                let changed = liveActivityRadio == nil || !merged.isVisuallyEquivalent(to: current)
                if hasRadio { radioReceivedAt = Date() }
                deviceInformation = merged
                if changed {
                    onMetricsUpdated?()
                }
                return
            }
            if let decoded = try? AndroidAgentMetadata.decode(data, expectedID: agentID) {
                currentPeerID = agentID
                radioReceivedAt = hasRadio ? Date() : nil
                deviceInformation = decoded
                PairedAndroidDeviceStore.remember(PairedAndroidDeviceRecord(
                    id: decoded.agentID,
                    deviceName: decoded.deviceName,
                    agentKind: decoded.agentKind
                ))
                onMetricsUpdated?()
            }
        }
    }

    private func derivedKey() -> SymmetricKey {
        let material = Data("\(secret.trimmingCharacters(in: .whitespacesAndNewlines)):itamas-relay-v1".utf8)
        let hash = SHA256.hash(data: material)
        return SymmetricKey(data: hash)
    }

    private func encryptBinaryAudio(direction: UInt8, seq: UInt32, mulaw: Data) throws -> Data {
        let nonce = AES.GCM.Nonce()
        let sealed = try AES.GCM.seal(mulaw, using: derivedKey(), nonce: nonce)
        var out = Data(capacity: 18 + sealed.ciphertext.count + 16)
        out.append(Self.audioMagic)
        out.append(direction)
        var seqBE = seq.bigEndian
        withUnsafeBytes(of: &seqBE) { out.append(contentsOf: $0) }
        out.append(contentsOf: Data(nonce))
        out.append(sealed.ciphertext)
        out.append(sealed.tag)
        return out
    }

    private func decryptBinaryAudio(_ packet: Data) throws -> Data {
        guard packet.count >= 34 else { throw RemoteRelayError.invalidResponse }
        let iv = packet.subdata(in: 6..<18)
        let ctEnd = packet.count - 16
        let ct = packet.subdata(in: 18..<ctEnd)
        let tag = packet.subdata(in: ctEnd..<packet.count)
        let nonce = try AES.GCM.Nonce(data: iv)
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ct, tag: tag)
        return try AES.GCM.open(box, using: derivedKey())
    }

    private func encryptJSON(_ object: [String: Any]) throws -> String {
        let plain = try JSONSerialization.data(withJSONObject: object)
        let nonce = AES.GCM.Nonce()
        let sealed = try AES.GCM.seal(plain, using: derivedKey(), nonce: nonce)
        let combinedCT = sealed.ciphertext + sealed.tag
        let wrapper: [String: Any] = [
            "v": "e2ee",
            "iv": Data(nonce).base64EncodedString(),
            "ct": combinedCT.base64EncodedString()
        ]
        let out = try JSONSerialization.data(withJSONObject: wrapper)
        guard let str = String(data: out, encoding: .utf8) else { throw RemoteRelayError.invalidResponse }
        return str
    }

    private func decryptJSON(ivB64: String, ctB64: String) throws -> [String: Any] {
        guard let ivData = Data(base64Encoded: ivB64),
              let ctAndTag = Data(base64Encoded: ctB64),
              ctAndTag.count >= 16 else { throw RemoteRelayError.invalidResponse }
        let nonce = try AES.GCM.Nonce(data: ivData)
        let ct = Data(ctAndTag.dropLast(16))
        let tag = Data(ctAndTag.suffix(16))
        let box = try AES.GCM.SealedBox(nonce: nonce, ciphertext: ct, tag: tag)
        let plain = try AES.GCM.open(box, using: derivedKey())
        guard let obj = try JSONSerialization.jsonObject(with: plain) as? [String: Any] else {
            throw RemoteRelayError.invalidResponse
        }
        return obj
    }

    private func failAllPending(_ error: Error) {
        let all = pending
        pending.removeAll()
        for (_, entry) in all {
            entry.1.cancel()
            entry.0.resume(throwing: error)
        }
    }
}
