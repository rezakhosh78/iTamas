import Foundation

@MainActor
protocol VoBLECallControlling: AnyObject {
    var state: VoBLEConnectionState { get }
    var onEvent: ((VoBLEAndroidEvent) -> Void)? { get set }
    var onAudioDownlinkFragment: ((Data) -> Void)? { get set }
    var onReadyToSendAudio: (() -> Void)? { get set }
    var onDisconnected: (() -> Void)? { get set }
    var onReady: (() -> Void)? { get set }
    func send(command: String, callID: String, generation: UInt64,
              number: String) async throws -> VoBLEControlResponse
    func send(command: String, callID: String, generation: UInt64,
              number: String, simAccount: String?) async throws -> VoBLEControlResponse
    func mediaKey(callID: String, generation: UInt64) throws -> Data
    func synchronizeCallGeneration() async throws -> UInt64
    func playbackAge(callID: String, generation: UInt64, sequence: UInt32) async -> String?
    func reportPlayback(callID: String, generation: UInt64, sequence: UInt32, milliseconds: Int) async
    func ensureAudioSubscribed()
    func sendAudioProfile(callID: String, generation: UInt64, bluetoothHFP: Bool) async
}

extension VoBLECallControlling {
    func synchronizeCallGeneration() async throws -> UInt64 { 0 }
    func playbackAge(callID: String, generation: UInt64, sequence: UInt32) async -> String? { nil }
    func reportPlayback(callID: String, generation: UInt64, sequence: UInt32, milliseconds: Int) async {}
    func ensureAudioSubscribed() {}
    func sendAudioProfile(callID: String, generation: UInt64, bluetoothHFP: Bool) async {}
    func send(command: String, callID: String, generation: UInt64,
              number: String, simAccount: String?) async throws -> VoBLEControlResponse {
        try await send(command: command, callID: callID, generation: generation, number: number)
    }
}

extension VoBLECentralController: VoBLECallControlling {}

struct VoBLECallIdentity: Equatable, Sendable {
    let callID: String
    let generation: UInt64
    let uuid: UUID
    let direction: String
    let number: String?
    let isProvisional: Bool
    var slotIndex: Int? = nil
    var disconnectCode: Int? = nil
    var disconnectReason: String? = nil

    static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.callID == rhs.callID && lhs.generation == rhs.generation &&
            lhs.uuid == rhs.uuid && lhs.direction == rhs.direction &&
            lhs.number == rhs.number && lhs.isProvisional == rhs.isProvisional
    }

    var mediaIdentity: VoBLEMediaSessionIdentity {
        .init(callID: callID, generation: generation)
    }
}

enum VoBLECallTransition: Equatable, Sendable {
    case ignored
    case incoming(VoBLECallIdentity)
    case connecting(VoBLECallIdentity)
    case active(VoBLECallIdentity, startMedia: Bool)
    case ended(VoBLECallIdentity)
    case displacedEnded(VoBLECallIdentity)
}

/// Generation is the ownership boundary. A delayed event from a previous call must never
/// stop audio or CallKit for the current call.
struct VoBLECallLifecycleReducer: Sendable {
    private(set) var current: VoBLECallIdentity?
    private(set) var mediaRequested = false
    private var terminalKeys: Set<String> = []
    private var displaced: [String: VoBLECallIdentity] = [:]

    mutating func beginOutgoing(callID: String, generation: UInt64, number: String, uuid: UUID = UUID()) -> VoBLECallIdentity {
        let value = VoBLECallIdentity(
            callID: callID, generation: generation, uuid: uuid,
            direction: "outgoing", number: number, isProvisional: true)
        current = value
        mediaRequested = false
        return value
    }

    mutating func apply(_ event: VoBLEAndroidEvent) -> VoBLECallTransition {
        guard !event.callID.isEmpty, event.generation > 0 else { return .ignored }
        let key = "\(event.callID):\(event.generation)"
        if terminalKeys.contains(key) { return .ignored }

        if event.state == "ended" {
            if var old = displaced.removeValue(forKey: key) {
                terminalKeys.insert(key)
                old.disconnectCode = event.disconnectCode
                old.disconnectReason = event.disconnectReason
                return .displacedEnded(old)
            }
            guard let current,
                  current.callID == event.callID,
                  current.generation == event.generation else { return .ignored }
            terminalKeys.insert(key)
            self.current = nil
            mediaRequested = false
            var ended = current
            ended.slotIndex = event.slotIndex ?? current.slotIndex
            ended.disconnectCode = event.disconnectCode
            ended.disconnectReason = event.disconnectReason
            return .ended(ended)
        }

        let alreadyCurrentSameCall = current?.generation == event.generation && current?.callID == event.callID
        let identity: VoBLECallIdentity
        if let current, current.generation == event.generation {
            if current.callID != event.callID, !(current.direction == "outgoing" && current.isProvisional) { return .ignored }
            // Android assigns the authoritative Telecom call ID after an outgoing dial.
            identity = VoBLECallIdentity(
                callID: event.callID, generation: event.generation, uuid: current.uuid,
                direction: event.direction.isEmpty ? current.direction : event.direction,
                number: event.number.isEmpty ? current.number : event.number,
                isProvisional: false, slotIndex: event.slotIndex ?? current.slotIndex)
        } else {
            guard current == nil || event.generation > current!.generation else { return .ignored }
            if let previous = current, !previous.isProvisional,
               event.state == "incoming" || event.state == "waiting" {
                displaced["\(previous.callID):\(previous.generation)"] = previous
            }
            let resumed = displaced.removeValue(forKey: key)
            identity = VoBLECallIdentity(
                callID: event.callID, generation: event.generation, uuid: resumed?.uuid ?? UUID(),
                direction: event.direction, number: event.number.isEmpty ? nil : event.number,
                isProvisional: false, slotIndex: event.slotIndex)
            mediaRequested = false
        }
        current = identity

        switch event.state {
        case "incoming", "waiting":
            if alreadyCurrentSameCall { return .ignored }
            return .incoming(identity)
        case "active", "held":
            let shouldStart = !mediaRequested
            mediaRequested = true
            return .active(identity, startMedia: shouldStart)
        case "dialing", "connecting": return mediaRequested ? .ignored : .connecting(identity)
        default: return .ignored
        }
    }

    mutating func resetIfMatching(_ identity: VoBLECallIdentity) -> Bool {
        guard current == identity else { return false }
        current = nil
        mediaRequested = false
        return true
    }

    func hasEnded(_ identity: VoBLECallIdentity) -> Bool {
        terminalKeys.contains("\(identity.callID):\(identity.generation)")
    }
}

@MainActor
final class VoBLECallCoordinator {
    var onIncoming: ((IncomingVoIPCall) -> Void)?
    var onState: ((VoBLECallIdentity, CallLifecycleState) -> Void)?
    var onEnded: ((VoBLECallIdentity) -> Void)?
    var onDisplacedEnded: ((VoBLECallIdentity) -> Void)?
    var onError: ((String) -> Void)?
    var audioSessionContext: () -> (managedByCallKit: Bool, active: Bool) = { (true, false) }
    var mediaPermission: (VoBLECallIdentity) -> Bool = { _ in true }
    var onEarlyPlayback: (() -> Void)?
    var onEarlyMediaEnded: (() -> Void)?
    var onOutgoingRingbackOwnershipChanged: ((Bool) -> Void)?
    private(set) var earlyMediaAudible = false
    var suppressesExternalOutgoingRingback: Bool {
        guard let current = reducer.current,
              current.direction == "outgoing",
              !reducer.mediaRequested else { return false }
        return audio.ownsOutgoingRingback
            || prewarmTask != nil
            || prewarmedGeneration == current.generation
    }
    private(set) var earlyMediaUnavailable = false
    private var carrierEarlyMediaEnabled = true
    // Retry only admission or an explicit pre-start rejection, never an ambiguous timeout.
    var earlyMediaRetryWait: () async throws -> Void = { try await Task.sleep(for: .milliseconds(250)) }
    private var earlyAttempt: VoBLECallIdentity?
    private var earlyDeadlineTask: Task<Void, Never>?
    private var mediaRequestVersion = 0
    private var endingIdentity: VoBLECallIdentity?
    var onOutgoingIntent: ((VoBLECallIdentity) -> Void)?

    private let central: any VoBLECallControlling
    private let media: VoBLEGATTMediaTransport
    private let audio: VoBLEAudioEngine
    private let defaults: UserDefaults
    private let traceRecorder: AgentVerboseTraceRecorder
    private var reducer = VoBLECallLifecycleReducer()
    private var recoveryTask: Task<Void, Never>?
    private var recoveringIdentity: VoBLECallIdentity?
    private var pendingOutgoing: (callID: String, token: UUID)?
    private var mediaStartAttempts = 0
    private var mediaStartIdentity: VoBLECallIdentity?
    private var prewarmedGeneration: UInt64?
    private var prewarmTask: Task<Void, Never>?
    private var peerEarlyMediaUnsupported = false
    private var hfpCodecNegotiated = false
    private let generationKey = "itamas.voble.call-generation"

    init(
        central: any VoBLECallControlling,
        media: VoBLEGATTMediaTransport,
        audio: VoBLEAudioEngine,
        defaults: UserDefaults = .standard,
        traceRecorder: AgentVerboseTraceRecorder = .shared
    ) {
        self.central = central
        self.media = media
        self.audio = audio
        self.defaults = defaults
        self.traceRecorder = traceRecorder
        audio.onEarlyPlayback = { [weak self] in
            guard let self, !self.earlyMediaAudible, self.audio.receiveOnly, !self.reducer.mediaRequested,
                  let identity = self.reducer.current, self.mediaPermission(identity) else { return }
            self.earlyMediaAudible = true
            self.onEarlyPlayback?()
        }
        audio.onFirstRendered = { [weak self] sequence, rendered, localMs, token in
            guard let self, let call = self.reducer.current, self.reducer.mediaRequested,
                  self.media.isArmed(for: call.mediaIdentity) else { return }
            Task { @MainActor [weak self] in
                guard let self, self.reducer.current == call, self.audio.acceptsTiming(token) else { return }
                let local = "Active → playback  " + String(localMs) + " ms"
                UserDefaults.standard.set(local, forKey: "voble.lastPlayback.v1")
                let sent = ProcessInfo.processInfo.systemUptime
                let reply = await self.central.playbackAge(callID: call.callID,
                    generation: call.generation, sequence: sequence)
                let end = ProcessInfo.processInfo.systemUptime
                guard self.reducer.current == call, self.audio.acceptsTiming(token),
                      self.media.isArmed(for: call.mediaIdentity) else { return }
                var fields = ["active_event_to_playback_ms": String(localMs),
                              "sequence": String(sequence)]
                if let reply {
                    let parts = reply.split(separator: ",")
                    self.audio.testingCallRoutes = parts.count == 3 && parts.last == "test"
                    if parts.count == 2 || self.audio.testingCallRoutes, let age = Int(parts[0]), let rom = UInt32(parts[1], radix: 16),
                       let timing = VoBLEPlaybackTiming(age: age, sent: sent, rendered: rendered, end: end) {
                        fields["bridge_to_playback_ms"] = String(timing.estimate)
                        fields["lower_ms"] = String(timing.lower)
                        fields["upper_ms"] = String(timing.upper)
                        fields["rtt_ms"] = String(timing.rtt)
                        let summary = local + "\nBridge → playback  ≈ " + String(timing.estimate)
                            + " ms  (" + String(timing.lower) + "–" + String(timing.upper) + " ms)"
                        UserDefaults.standard.set(summary, forKey: "voble.lastPlayback.v1")
                        if !self.audio.testingCallRoutes { self.audio.applyTiming(timing, rom: rom) }
                        if timing.rtt <= 100 && timing.estimate > 0 {
                            await self.central.reportPlayback(callID: call.callID, generation: call.generation,
                                sequence: sequence, milliseconds: timing.estimate)
                        }
                    }
                }
                await self.traceRecorder.recordEvent(source: "APP", category: "voble",
                    phase: "first_signal_played", title: "First downlink signal played", fields: fields)
            }
        }
        audio.onBluetoothHFPChanged = { [weak self] isHFP in
            self?.handleBluetoothHFPChanged(isHFP)
        }
        audio.onRingbackStateChanged = { [weak self] active in
            self?.onOutgoingRingbackOwnershipChanged?(active)
        }
        central.onEvent = { [weak self] event in self?.receive(event) }
        central.onAudioDownlinkFragment = { [weak media] fragment in
            media?.receiveDownlinkFragment(fragment)
        }
        central.onReadyToSendAudio = { [weak media] in media?.peripheralIsReadyToSend() }
        central.onDisconnected = { [weak self] in self?.disconnect() }
        central.onReady = { [weak self] in self?.resumeAfterReconnect() }
    }

    var currentIdentity: VoBLECallIdentity? { reducer.current }
    var isReady: Bool { central.state == .ready }

    func cancelPendingOutgoing(callID: String) -> Bool {
        guard pendingOutgoing?.callID == callID else { return false }
        pendingOutgoing = nil
        return true
    }

    func startOutgoing(number: String, operationID: String? = nil, systemUUID: UUID? = nil,
                       simAccount: String? = nil) async throws -> VoBLECallIdentity {
        guard pendingOutgoing == nil, reducer.current == nil else { throw VoBLECentralError.bluetooth("call_in_progress") }
        carrierEarlyMediaEnabled = CarrierRingbackPreference.isEnabled()
        let provisionalID = operationID ?? UUID().uuidString.lowercased()
        let token = UUID()
        pendingOutgoing = (provisionalID, token)
        defer { if pendingOutgoing?.token == token { pendingOutgoing = nil } }
        var identity: VoBLECallIdentity?
        var phase = "generation_sync"
        do {
            let floor: UInt64
            do {
                floor = try await central.synchronizeCallGeneration()
            } catch VoBLECentralError.disconnected, VoBLECentralError.notReady {
                let reconnected = await waitForReady(maxSeconds: 2.8) { [self] in
                    !Task.isCancelled && pendingOutgoing?.token == token && reducer.current == nil
                }
                guard reconnected else { throw VoBLECentralError.disconnected }
                floor = try await central.synchronizeCallGeneration()
            }
            guard !Task.isCancelled, pendingOutgoing?.token == token, reducer.current == nil else {
                throw CancellationError()
            }
            let stored = UInt64(max(0, defaults.integer(forKey: generationKey)))
            let previous = max(stored, floor)
            guard previous < UInt64(Int.max) else { throw VoBLECentralError.invalidResponse }
            let generation = previous + 1
            defaults.set(Int(generation), forKey: generationKey)
            await traceRecorder.recordEvent(source: "APP", category: "voble", phase: "generation_sync",
                title: "Bluetooth dial serial number is synced", fields: ["peer_floor": String(floor), "generation": String(generation)])
            // Keep the cancellable reservation across every pre-dial await,
            // including diagnostics; a completed hangup must never dial later.
            guard !Task.isCancelled, pendingOutgoing?.token == token, reducer.current == nil else {
                throw CancellationError()
            }
            pendingOutgoing = nil
            let outgoing = reducer.beginOutgoing(callID: provisionalID, generation: generation,
                number: number, uuid: systemUUID ?? UUID())
            identity = outgoing
            if !carrierEarlyMediaEnabled || peerEarlyMediaUnsupported {
                if peerEarlyMediaUnsupported { earlyMediaUnavailable = true }
                scheduleFullDuplexAudioPrewarm(for: outgoing)
            }
            onOutgoingIntent?(outgoing)
            phase = "dial_command"
            let response = try await central.send(
                command: "dial", callID: provisionalID,
                generation: generation, number: number, simAccount: simAccount)
            guard response.success else {
                throw VoBLECentralError.bluetooth(response.detail.isEmpty ? response.code : response.detail)
            }
            await traceRecorder.recordEvent(source: "APP", category: "voble", phase: "dial_reply",
                title: "Bluetooth dialing is accepted", fields: ["generation": String(generation), "success": "true"])
            // Telecom events may arrive before the dial response. Never restore
            // the provisional ID or regress an already active call to connecting.
            guard let current = reducer.current, current.generation == generation else {
                throw CancellationError()
            }
            if current.isProvisional { onState?(current, .connecting) }
            if !carrierEarlyMediaEnabled && !reducer.mediaRequested {
                scheduleFullDuplexAudioPrewarm(for: current)
            }
            return current
        } catch {
            // Telecom may confirm the dial before the control reply is lost.
            // Keep the existing CallKit UUID and media. Never send another dial.
            if !(error is CancellationError), !Task.isCancelled,
               let attempted = identity, let live = reducer.current,
               live.uuid == attempted.uuid, live.generation == attempted.generation,
               live.direction == "outgoing", !live.isProvisional {
                return live
            }
            if let failedIdentity = identity {
                cancelPrewarmIfNeeded(for: failedIdentity.generation, stopAudio: true)
            }
            let wasPending = pendingOutgoing?.token == token
            let reset = identity.map { reducer.resetIfMatching($0) } ?? false
            if (reset || wasPending), !(error is CancellationError) {
                // Router rollback may already retire CallKit's UUID, making the
                // later provider callback stale. Keep this exact failure visible.
                onError?(error.localizedDescription)
            }
            if !(error is CancellationError) {
                await traceRecorder.recordFailure(category: "voble", phase: phase, error: error)
            }
            throw error
        }
    }

    func answer() async throws {
        guard let identity = reducer.current else { throw VoBLECentralError.invalidResponse }
        // Telecom ACTIVE can arrive before the answer command acknowledgement.
        // A late timeout/failure for that command must not make CallKit tear down
        // the exact call Android has already confirmed as connected.
        let stillCurrent = { [self] in
            reducer.current?.callID == identity.callID
                && reducer.current?.generation == identity.generation
                && reducer.current?.uuid == identity.uuid
                && endingIdentity != identity
        }
        if reducer.mediaRequested { return }
        // Start warming up VoiceProcessingIO AVAudioEngine in parallel with Android's
        // modem/Telecom answer handshake so the 330ms iOS audio engine boot is hidden.
        scheduleFullDuplexAudioPrewarm(for: identity)
        do {
            try await requireSuccess("answer", identity: identity)
        } catch {
            if stillCurrent(), reducer.mediaRequested { return }
            if stillCurrent() {
                if case VoBLECentralError.disconnected = error {
                    _ = await waitForReady(maxSeconds: 3.2) { [self] in
                        stillCurrent() && !reducer.mediaRequested
                    }
                } else if case VoBLECentralError.notReady = error {
                    _ = await waitForReady(maxSeconds: 3.2) { [self] in
                        stillCurrent() && !reducer.mediaRequested
                    }
                } else {
                    try? await Task.sleep(for: .milliseconds(450))
                }
                if stillCurrent(), !reducer.mediaRequested {
                    do {
                        try await requireSuccess("answer", identity: identity)
                        if stillCurrent(), !reducer.mediaRequested { onState?(identity, .connecting) }
                        return
                    } catch {
                        if stillCurrent(), reducer.mediaRequested { return }
                        cancelPrewarmIfNeeded(for: identity.generation, stopAudio: true)
                        throw error
                    }
                }
            }
            cancelPrewarmIfNeeded(for: identity.generation, stopAudio: true)
            throw error
        }
        guard stillCurrent() else { throw CancellationError() }
        if !reducer.mediaRequested { onState?(identity, .connecting) }
    }

    func end(rejectIfRinging: Bool) async throws {
        guard let identity = reducer.current else { throw VoBLECentralError.invalidResponse }
        endingIdentity = identity
        prewarmTask?.cancel(); prewarmTask = nil; prewarmedGeneration = nil
        earlyDeadlineTask?.cancel(); earlyDeadlineTask = nil
        mediaRequestVersion += 1; earlyMediaAudible = false
        audio.stop(); media.stop(identity: identity.mediaIdentity)
        do {
            try await requireSuccess(rejectIfRinging ? "reject" : "end", identity: identity)
        } catch {
            // The authenticated terminal event is authoritative even if an
            // older Android build rejects the later command as call_mismatch.
            guard reducer.hasEnded(identity) else { throw error }
#if DEBUG
            print(String(describing: "[iTamas VoBLE Call] end acknowledged by terminal event").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
            return
        }
        // An ended event or a newer call can win while awaiting the reply.
        // Never resurrect the old call or overwrite the replacement's state.
        guard reducer.current == identity else { return }
        onState?(identity, .ending)
    }

    func sendDTMF(_ digits: String) async throws {
        guard let identity = reducer.current else { throw VoBLECentralError.invalidResponse }
        for digit in digits where "0123456789*#".contains(digit) {
            let response = try await central.send(
                command: "dtmf", callID: identity.callID,
                generation: identity.generation, number: String(digit))
            guard response.success else { throw VoBLECentralError.bluetooth(response.code) }
        }
    }

    func setMuted(_ muted: Bool) { audio.setMuted(muted) }
    func setCallKitAudioActive(_ active: Bool) { audio.setCallKitAudioActive(active) }

    func disconnect() {
        peerEarlyMediaUnsupported = false
        audio.setOutgoingRingbackEnabled(false)
        prewarmTask?.cancel(); prewarmTask = nil; prewarmedGeneration = nil
        hfpCodecNegotiated = false
        earlyDeadlineTask?.cancel(); earlyDeadlineTask = nil
        mediaRequestVersion += 1; earlyMediaAudible = false
        pendingOutgoing = nil
        guard let identity = reducer.current, recoveringIdentity == nil else { return }
        audio.setMediaReady(false)
        media.stop(identity: identity.mediaIdentity)
        recoveringIdentity = identity
        recoveryTask?.cancel()
        recoveryTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(12))
            guard !Task.isCancelled else { return }
            self?.failRecovery(identity)
        }
    }

    private func stopEarlyMedia(_ identity: VoBLECallIdentity) {
        guard reducer.current == identity, !reducer.mediaRequested else { return }
        mediaRequestVersion += 1
        earlyDeadlineTask?.cancel(); earlyDeadlineTask = nil
        earlyMediaAudible = false; earlyMediaUnavailable = true
        audio.stop(); media.stop(identity: identity.mediaIdentity)
        onEarlyMediaEnded?()
        scheduleFullDuplexAudioPrewarm(for: identity)
    }

    private func receive(_ event: VoBLEAndroidEvent) {
        if event.state == "early_media_stopped" {
            if let identity = reducer.current, identity.callID == event.callID,
               identity.generation == event.generation { stopEarlyMedia(identity) }
            return
        }
#if DEBUG
        print(String(describing: "[iTamas VoBLE Call] event state=\(event.state) generation=\(event.generation)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
        if let recoveringIdentity, event.generation != recoveringIdentity.generation { return }
        if let endingIdentity, event.callID == endingIdentity.callID,
           event.generation == endingIdentity.generation, event.state != "ended" { return }
        defaults.set(Int(max(event.generation, UInt64(max(0, defaults.integer(forKey: generationKey))))),
                     forKey: generationKey)
        switch reducer.apply(event) {
        case .ignored: return
        case let .incoming(identity):
            onIncoming?(IncomingVoIPCall(
                bluetoothCallID: identity.callID, uuid: identity.uuid,
                generation: identity.generation, number: identity.number))
            onState?(identity, .ringing)
        case let .connecting(identity):
            onState?(identity, .connecting)
            let canAttemptEarly = CarrierRingbackPreference.allowsReceiveOnly(
                enabled: carrierEarlyMediaEnabled,
                outgoing: identity.direction == "outgoing", state: .connecting)
                && !peerEarlyMediaUnsupported
            if canAttemptEarly, event.state == "dialing", earlyAttempt != identity {
                earlyMediaUnavailable = false
                earlyAttempt = identity
                Task { await startMedia(for: identity, receiveOnly: true) }
            } else if identity.direction == "outgoing",
                      (!carrierEarlyMediaEnabled || earlyMediaUnavailable || peerEarlyMediaUnsupported),
                      !reducer.mediaRequested {
                if peerEarlyMediaUnsupported { earlyMediaUnavailable = true }
                scheduleFullDuplexAudioPrewarm(for: identity)
            }
        case let .active(identity, shouldStartMedia):
            audio.setOutgoingRingbackEnabled(false)
            if event.state == "active" { audio.beginTiming(identity.mediaIdentity) }
            earlyMediaAudible = false
            onState?(identity, .active)
            if shouldStartMedia { Task { await startMedia(for: identity) } }
        case let .displacedEnded(identity):
            // Retire only the older presentation. Keep the newer media running.
            onDisplacedEnded?(identity)
        case let .ended(identity):
            if endingIdentity == identity { endingIdentity = nil }
            if recoveringIdentity == identity {
                recoveryTask?.cancel()
                recoveryTask = nil
                recoveringIdentity = nil
            }
            audio.setOutgoingRingbackEnabled(false)
            prewarmTask?.cancel(); prewarmTask = nil; prewarmedGeneration = nil
            hfpCodecNegotiated = false
            earlyDeadlineTask?.cancel(); earlyDeadlineTask = nil
            mediaRequestVersion += 1; earlyMediaAudible = false; earlyAttempt = nil
            audio.stop()
            media.stop(identity: identity.mediaIdentity)
            onEnded?(identity)
        }
    }

    private func resumeAfterReconnect() {
        guard let identity = recoveringIdentity,
              reducer.current == identity else { return }
        recoveryTask?.cancel()
        recoveryTask = nil
        recoveringIdentity = nil
        Task { await startMedia(for: identity, receiveOnly: !reducer.mediaRequested) }
    }

    private func failRecovery(_ identity: VoBLECallIdentity) {
        guard recoveringIdentity == identity else { return }
        recoveringIdentity = nil
        recoveryTask = nil
        prewarmTask?.cancel(); prewarmTask = nil; prewarmedGeneration = nil
        guard reducer.resetIfMatching(identity) else { return }
        audio.stop()
        onEnded?(identity)
    }

    private func cancelPrewarmIfNeeded(for generation: UInt64, stopAudio: Bool) {
        audio.setOutgoingRingbackEnabled(false)
        prewarmTask?.cancel()
        prewarmTask = nil
        if prewarmedGeneration == generation {
            prewarmedGeneration = nil
            if stopAudio && !reducer.mediaRequested {
                audio.stop()
                if let current = reducer.current, current.generation == generation {
                    media.stop(identity: current.mediaIdentity)
                }
            }
        }
    }

    private func scheduleFullDuplexAudioPrewarm(for identity: VoBLECallIdentity) {
        let targetGeneration = identity.generation
        if prewarmedGeneration == targetGeneration && audio.running && !audio.receiveOnly {
            if identity.direction == "outgoing" && !reducer.mediaRequested {
                audio.setOutgoingRingbackEnabled(true)
            }
            if (identity.direction == "incoming" || !identity.isProvisional),
               !media.isArmed(for: identity.mediaIdentity),
               let preKey = try? central.mediaKey(callID: identity.callID, generation: identity.generation) {
                try? media.start(
                    identity: identity.mediaIdentity,
                    mediaKey: preKey,
                    receiveOnly: false,
                    earlyKeepalive: false,
                    waitForBridge: true
                )
            }
            return
        }
        // Never interrupt an active receive-only carrier early-media stream.
        if earlyAttempt?.generation == targetGeneration && !earlyMediaUnavailable { return }
        prewarmTask?.cancel()
        let isOutgoing = identity.direction == "outgoing"
        if isOutgoing {
            onOutgoingRingbackOwnershipChanged?(true)
        }
        prewarmTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.prewarmTask = nil
                if isOutgoing && !self.audio.ownsOutgoingRingback && !self.reducer.mediaRequested
                    && self.reducer.current?.generation == targetGeneration {
                    self.audio.setOutgoingRingbackEnabled(false)
                    self.onOutgoingRingbackOwnershipChanged?(false)
                }
            }
            // Wait briefly for CallKit's didActivate callback (~8-150ms after user taps Answer/Dial).
            // In unit tests audioSessionContext().active remains false, so this safely no-ops.
            var ctx = self.audioSessionContext()
            var waitedMs = 0
            while !ctx.active && waitedMs < 1_500 {
                guard !Task.isCancelled,
                      self.reducer.current?.generation == targetGeneration,
                      self.endingIdentity?.generation != targetGeneration,
                      !self.reducer.mediaRequested else { return }
                try? await Task.sleep(for: .milliseconds(20))
                waitedMs += 20
                ctx = self.audioSessionContext()
            }
            guard !Task.isCancelled,
                  ctx.active,
                  let liveIdentity = self.reducer.current,
                  liveIdentity.generation == targetGeneration,
                  self.endingIdentity?.generation != targetGeneration,
                  !self.reducer.mediaRequested,
                  self.earlyAttempt?.generation != targetGeneration || self.earlyMediaUnavailable,
                  self.mediaPermission(liveIdentity) else { return }
            do {
                try await self.audio.prepareForCall(
                    managedByCallKit: ctx.managedByCallKit,
                    callKitAudioActive: ctx.active,
                    receiveOnly: false
                )
                guard !Task.isCancelled,
                      let confirmedIdentity = self.reducer.current,
                      confirmedIdentity.generation == targetGeneration,
                      self.endingIdentity?.generation != targetGeneration,
                      !self.reducer.mediaRequested,
                      self.earlyAttempt?.generation != targetGeneration || self.earlyMediaUnavailable,
                      self.mediaPermission(confirmedIdentity) else {
                    if self.reducer.current == nil { self.audio.stop() }
                    return
                }
                self.central.ensureAudioSubscribed()
                // Pre-arm VoBLEGATTMediaTransport with waitForBridge: true for BOTH incoming
                // calls and non-provisional outgoing calls (once Android assigns the real callID)
                // so ZERO uplink frames leave before Android's first downlink frame arrives,
                // while frame #0 from Android plays immediately with 0ms loss!
                if confirmedIdentity.direction == "incoming" || !confirmedIdentity.isProvisional {
                    if let preKey = try? self.central.mediaKey(
                        callID: confirmedIdentity.callID,
                        generation: confirmedIdentity.generation
                    ) {
                        try? self.media.start(
                            identity: confirmedIdentity.mediaIdentity,
                            mediaKey: preKey,
                            receiveOnly: false,
                            earlyKeepalive: false,
                            waitForBridge: true
                        )
                    }
                }
                if confirmedIdentity.direction == "outgoing" && !self.reducer.mediaRequested {
                    self.audio.setOutgoingRingbackEnabled(true)
                }
                self.audio.setMediaReady(true)
                if self.audio.running && !self.audio.receiveOnly {
                    self.prewarmedGeneration = targetGeneration
                }
            } catch {
                self.audio.setOutgoingRingbackEnabled(false)
                // Non-fatal: normal startMedia() on STATE_ACTIVE will retry cleanly.
            }
        }
    }

    private func startMedia(for identity: VoBLECallIdentity, receiveOnly: Bool = false, earlyRetry: Int = 0) async {
        guard !receiveOnly || carrierEarlyMediaEnabled else { return }
        guard endingIdentity != identity, reducer.current == identity, reducer.mediaRequested != receiveOnly,
              !receiveOnly || (identity.direction == "outgoing" && !identity.isProvisional) else { return }
        if !receiveOnly { audio.setOutgoingRingbackEnabled(false) }
        prewarmTask?.cancel(); prewarmTask = nil
        let alreadyPrewarmed = !receiveOnly && prewarmedGeneration == identity.generation && audio.running && !audio.receiveOnly
        let alreadyArmedMedia = alreadyPrewarmed && media.isArmed(for: identity.mediaIdentity)
        prewarmedGeneration = nil
        mediaRequestVersion += 1
        earlyDeadlineTask?.cancel(); earlyDeadlineTask = nil
        let version = mediaRequestVersion
        let nonce = UUID().uuidString.lowercased()
        if !alreadyPrewarmed {
            audio.setMediaReady(false)
        }
        if !alreadyArmedMedia {
            media.stop(identity: identity.mediaIdentity)
        }
        if mediaStartIdentity != identity {
            mediaStartIdentity = identity
            mediaStartAttempts = 0
        }
        let permitted = mediaPermission(identity), matches = reducer.current == identity
        Task { await AgentVerboseTraceRecorder.shared.recordEvent(source: "ios", category: "voble",
            phase: "media_admission", title: "Bluetooth Media Belonging Check",
            fields: ["permitted": String(permitted), "identity_current": String(matches),
                     "generation": String(identity.generation),
                     "prewarmed": String(alreadyPrewarmed)], isFailure: !permitted || !matches) }
        guard permitted, matches else {
            if alreadyPrewarmed { audio.setMediaReady(false) }
            if receiveOnly, matches {
                await retryEarlyMedia(identity, version: version, attempt: earlyRetry)
            }
            return
        }
        var preArmedFullDuplex = false
        do {
            let context = audioSessionContext()
            // For receive-only early media, negotiate BLE `start_early_media` BEFORE starting
            // AVAudioEngine so devices that decline early media (e.g. MTK Android 13+) never
            // start & tear down a throwaway audio engine in the middle of the first ringback beep!
            if !receiveOnly {
                if !alreadyPrewarmed {
                    try await audio.prepareForCall(
                        managedByCallKit: context.managedByCallKit,
                        callKitAudioActive: context.active, receiveOnly: false)
                    guard mediaRequestVersion == version, reducer.current == identity, reducer.mediaRequested != receiveOnly, mediaPermission(identity) else {
                        if reducer.current == nil { audio.stop() }
                        return
                    }
                }
                // Permission prompts can yield while CallKit activates its session.
                audio.setCallKitAudioActive(audioSessionContext().active)
            }
            central.ensureAudioSubscribed()
            // Parallel full-duplex startup: arm deterministic mediaKey + VoiceProcessingIO AVAudioEngine
            // BEFORE awaiting BLE `start_media` so iOS audio boot overlaps Android's PCM open and frame #0 plays immediately!
            if !receiveOnly {
                if alreadyArmedMedia {
                    // Keep the pre-armed transport (and any live frame #0 already flowing) intact!
                    preArmedFullDuplex = true
                } else {
                    if alreadyPrewarmed {
                        audio.discardPendingCapture()
                    }
                    let preKey = try central.mediaKey(callID: identity.callID, generation: identity.generation)
                    try media.start(identity: identity.mediaIdentity,
                                    mediaKey: preKey,
                                    receiveOnly: false, earlyKeepalive: false, waitForBridge: true)
                    if !alreadyPrewarmed {
                        audio.setMediaReady(true)
                    }
                    preArmedFullDuplex = true
                }
            }
            let response = try await central.send(
                command: receiveOnly ? "start_early_media" : "start_media", callID: identity.callID,
                generation: identity.generation, number: receiveOnly ? nonce : "")
            guard mediaRequestVersion == version, reducer.current == identity, reducer.mediaRequested != receiveOnly else {
                // A newer attempt may own the same call ID. Never stop its engine.
                if mediaRequestVersion == version && preArmedFullDuplex {
                    audio.setMediaReady(false)
                    media.stop(identity: identity.mediaIdentity)
                }
                return
            }
            if receiveOnly, !response.success, response.code == "early_media_not_ready" {
                await retryEarlyMedia(identity, version: version, attempt: earlyRetry)
                return
            }
            let earlyKeepalive = receiveOnly && response.detail == "early_media_ready_keepalive_v1"
            let hfpNegotiated = !receiveOnly && response.detail == "media_ready_hfp_v1"
            let mediaReady = receiveOnly
                ? (response.detail == "early_media_ready_v1" || earlyKeepalive)
                : (response.detail == "media_ready" || hfpNegotiated)
            guard response.success, mediaReady,
                  mediaPermission(identity) else {
                throw VoBLECentralError.bluetooth(
                    response.detail.isEmpty ? response.code : response.detail)
            }
            hfpCodecNegotiated = hfpNegotiated
            if preArmedFullDuplex {
                if hfpNegotiated {
                    media.setHfpCoexistenceMode(VoBLEAudioEngine.isBluetoothHFPRouteActive())
                }
                media.confirmBridge(identity.mediaIdentity)
            } else {
                if receiveOnly {
                    let latestContext = audioSessionContext()
                    try await audio.prepareForCall(
                        managedByCallKit: latestContext.managedByCallKit,
                        callKitAudioActive: latestContext.active, receiveOnly: true)
                    guard mediaRequestVersion == version, reducer.current == identity, reducer.mediaRequested != receiveOnly, mediaPermission(identity) else {
                        if reducer.current == nil { audio.stop() }
                        return
                    }
                    audio.setCallKitAudioActive(audioSessionContext().active)
                }
                let key = try central.mediaKey(callID: identity.callID, generation: identity.generation)
                try media.start(identity: identity.mediaIdentity,
                                mediaKey: receiveOnly ? VoBLEGATTMediaTransport.earlyMediaKey(key, nonce: nonce) : key,
                                receiveOnly: receiveOnly, earlyKeepalive: earlyKeepalive)
                if hfpNegotiated {
                    media.setHfpCoexistenceMode(VoBLEAudioEngine.isBluetoothHFPRouteActive())
                }
                audio.setMediaReady(true)
            }
            if receiveOnly {
                earlyDeadlineTask = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(120))
                    guard !Task.isCancelled, let self, self.mediaRequestVersion == version else { return }
                    self.stopEarlyMedia(identity)
                }
            }
            mediaStartAttempts = 0
        } catch {
            guard mediaRequestVersion == version, reducer.current == identity else { return }
            // A lost control acknowledgement must not tear down a working call.
            if case VoBLECentralError.commandTimedOut = error,
               preArmedFullDuplex, reducer.mediaRequested, endingIdentity != identity,
               mediaPermission(identity), audio.running,
               media.hasLiveDownlink(for: identity.mediaIdentity) {
                mediaStartAttempts = 0
                return
            }
            if preArmedFullDuplex {
                audio.setMediaReady(false)
                media.stop(identity: identity.mediaIdentity)
            }
            if receiveOnly {
                // Old/MTK agents decline optional early media. Remember for this session so
                // future outgoing dials skip the round-trip, and never stop an already-clean session.
                if audio.running && audio.receiveOnly {
                    audio.stop()
                }
                earlyMediaAudible = false
                earlyMediaUnavailable = true
                if case VoBLECentralError.bluetooth(let code) = error,
                   code == "early_media_unavailable" {
                    peerEarlyMediaUnsupported = true
                }
                onEarlyMediaEnded?()
                await traceRecorder.recordEvent(source: "APP", category: "voble", phase: "early_media_unavailable",
                    title: "This device does not provide pre-connect operator audio", fields: [:])
                scheduleFullDuplexAudioPrewarm(for: identity)
                return
            }
            await AgentVerboseTraceRecorder.shared.recordFailure(category: "voble", phase: "start_media", error: error)
            onError?(error.localizedDescription)
            // Only retry failures that prove the command never reached a ready
            // peer. A protocol rejection or timeout is ambiguous and retrying
            // start_media could double-start the Android media session.
            let retryable: Bool
            switch error {
            case VoBLECentralError.disconnected, VoBLECentralError.notReady, VoBLECentralError.commandTimedOut:
                retryable = true
            case VoBLECentralError.bluetooth(let detail):
                let low = detail.lowercased()
                retryable = low.contains("connectexception") || low.contains("socketexception")
                    || low.contains("pcm_unavailable") || low.contains("ioexception")
                    || low.contains("timeout") || low.contains("reset")
            default:
                retryable = false
            }
            guard mediaRequestVersion == version, retryable, mediaStartAttempts < 4,
                  reducer.current == identity, mediaPermission(identity) else { return }
            mediaStartAttempts += 1
            try? await Task.sleep(for: .milliseconds(200))
            guard !Task.isCancelled, mediaRequestVersion == version, reducer.current == identity else { return }
            await startMedia(for: identity)
        }
    }

    private func handleBluetoothHFPChanged(_ isHFP: Bool) {
        guard hfpCodecNegotiated,
              let identity = reducer.current,
              reducer.mediaRequested,
              endingIdentity != identity,
              !audio.receiveOnly else { return }
        media.setHfpCoexistenceMode(isHFP)
        Task { [weak self] in
            guard let self else { return }
            await self.central.sendAudioProfile(
                callID: identity.callID,
                generation: identity.generation,
                bluetoothHFP: isHFP
            )
        }
    }

    private func retryEarlyMedia(_ identity: VoBLECallIdentity, version: Int, attempt: Int) async {
        guard attempt < 24 else {
            earlyMediaUnavailable = true
            return
        }
        do { try await earlyMediaRetryWait() } catch { return }
        guard !Task.isCancelled, mediaRequestVersion == version,
              reducer.current == identity, !reducer.mediaRequested,
              endingIdentity != identity else { return }
        await startMedia(for: identity, receiveOnly: true, earlyRetry: attempt + 1)
    }

    private func waitForReady(maxSeconds: Double, while condition: () -> Bool) async -> Bool {
        let deadline = Date().addingTimeInterval(maxSeconds)
        while condition() && Date() < deadline {
            if central.state == .ready { return true }
            try? await Task.sleep(for: .milliseconds(120))
        }
        return condition() && central.state == .ready
    }

    private func requireSuccess(_ command: String, identity: VoBLECallIdentity) async throws {
#if DEBUG
        print(String(describing: "[iTamas VoBLE Call] command=\(command) generation=\(identity.generation)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
        let response = try await central.send(
            command: command, callID: identity.callID, generation: identity.generation, number: "")
#if DEBUG
        print(String(describing: "[iTamas VoBLE Call] response command=\(command) success=\(response.success) code=\(response.code)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
        guard response.success else {
            throw VoBLECentralError.bluetooth(response.detail.isEmpty ? response.code : response.detail)
        }
    }
}
