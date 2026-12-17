import AVFoundation
import CallKit
import CryptoKit
import Foundation
import Network
import PushKit
import Security
import WatchConnectivity

/// Apple Watch Register yourself VoIP PushOn the report CallKit And host the network PCM.
/// VoWLAN Dedicated Edition by iPhone Coordinated control,Watch Straight to Android PCM; Relay For push only.
@MainActor
final class WatchCallSession: NSObject, ObservableObject {
    @Published private(set) var call = WatchCallPayload(
        callID: "", callUUID: nil, phase: .idle, number: nil,
        callerName: nil, updatedAt: Date()
    )
    @Published private(set) var isSendingAction = false
    @Published private(set) var isDialing = false
    @Published var errorMessage: String?
	@Published private(set) var pushStatus = "Signing up for Watch VoIP..."
	@Published private(set) var microphoneStatus = "Is checking the mic permissions..."

    @Published private(set) var hangupFeedback: WatchEndDelivery?
    @Published private(set) var companionReachable = false
    @Published private(set) var audioStatus = "Audio not connected yet"
    private var endCheckTask: Task<Void, Never>?
    private var pendingEndCall: (call: WatchVoIPCall, action: String)?
    @Published private(set) var smsPage: WatchSMSPage?
    @Published private(set) var smsBusy = false
    @Published private(set) var confirmedReadSMSKeys = Set<String>()
    private func smsReadKey(_ row: WatchSMSRow) -> String { Data(row.agentID.utf8).base64EncodedString() + "." + row.id }
    func isSMSUnread(_ row: WatchSMSRow) -> Bool { !row.outgoing && row.unread && !confirmedReadSMSKeys.contains(smsReadKey(row)) }
    @Published private(set) var smsError: String?
    @Published private(set) var connectionTiming = "No connection measurement yet"
    private var smsRequestID = UUID()
    private var connectionStartedAt: UInt64?
    private var companionMilliseconds: Int?
    private var handshakeMilliseconds: Int?
    private var firstFrameMilliseconds: Int?
    private let provider: CXProvider
    private let callController = CXCallController()
    private let media = WatchCallMediaBridge()
    private var pushRegistry: PKPushRegistry!
    private var connectivity: WCSession?
    private var directIncoming: (uuid: UUID, route: WatchDirectCallRoute)?
    private var directMonitor: Task<Void, Never>?
    private var voIPCall: WatchVoIPCall? {
        didSet {
            if oldValue?.uuid != voIPCall?.uuid {
                directMonitor?.cancel()
                directMonitor = nil
                directIncoming = nil
                answerReadiness.begin(uuid: voIPCall?.uuid)
                audioStatus = "Audio not connected yet"
                if let next = voIPCall, pendingEndCall?.call.uuid != next.uuid {
                    pendingEndCall = nil
                    endCheckTask?.cancel()
                    hangupFeedback = nil
                }
            }
        }
    }
    private var pendingDialMirrors = WatchPendingDialMirrors()
    private var answerReadiness = WatchAnswerReadiness()
    private var answered = false
    private var answering = false
    private var dialRequestID: UUID?
    private var activeDialRequestID: UUID?
	private var pendingWatchToken: Data?
    private var endedCallIDs = Set<String>()
    private var endedCallUUIDs = Set<UUID>()
    private var latestMirrorUpdatedAt = [String: Date]()
    private let cloudMediaPreferenceKey = "airsim.watch.cloud-media-allowed"

    private var cloudMediaAllowed: Bool {
        WatchReliabilityPolicy.permitsCloud(
            vowlanOnly: (Bundle.main.object(forInfoDictionaryKey: "iTamasVoWLANCallsOnly") as? String) == "YES",
            cachedPermission: UserDefaults.standard.bool(forKey: cloudMediaPreferenceKey))
    }

    var isUIFixture: Bool {
#if DEBUG
        ProcessInfo.processInfo.arguments.contains("--watch-ui-fixture")
#else
        false
#endif
    }
    private func installUIFixture() {
        pushStatus = "Analog data · Not connecting the device"
        microphoneStatus = "Analog interface"
        companionReachable = true
        let rows = [
            WatchSMSRow(id: "fixture-1", agentID: "fixture-agent", sender: "Test contacts", preview: "This is an analog text message to check the watch reading experience.", timestamp: Date(), sim: "SIM 2", outgoing: false, unread: true),
            WatchSMSRow(id: "fixture-out", agentID: "fixture-agent", sender: "Test contacts", preview: "Okay, here's the mock reply I sent.", timestamp: Date().addingTimeInterval(-20), sim: "SIM 1", outgoing: true, unread: false),
            WatchSMSRow(id: "fixture-2", agentID: "fixture-agent", sender: "Carrier Services", preview: "Analog Long Text Messages: Chinese, Line Newing and Digital 123456.", timestamp: Date().addingTimeInterval(-3600), sim: "SIM 1", outgoing: false, unread: false)]
        smsPage = WatchSMSPage(devices: [.init(id: "fixture-agent", name: "Simulate Android")], selectedAgentID: "fixture-agent", rows: rows, total: rows.count, generatedAt: Date())
        if ProcessInfo.processInfo.arguments.contains("--watch-ui-interrupt-sms") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 12) { [weak self] in
                self?.call = WatchCallPayload(callID: "fixture-call", callUUID: UUID(), phase: .incoming,
                    number: "Analog incoming calls", callerName: "Test contacts", updatedAt: Date())
            }
        }
        if ProcessInfo.processInfo.arguments.contains("--watch-ui-active") {
            call = WatchCallPayload(callID: "fixture-call", callUUID: UUID(), phase: .active, number: "Analog call", callerName: "Test contacts", updatedAt: Date())
        }
        if ProcessInfo.processInfo.arguments.contains("--watch-ui-incoming") {
            call = WatchCallPayload(callID: "fixture-call", callUUID: UUID(), phase: .incoming, number: "Analog incoming calls", callerName: "Test contacts", updatedAt: Date())
        }
    }

    override init() {
        let configuration = CXProviderConfiguration()
        configuration.supportsVideo = false
        configuration.maximumCallGroups = 1
        configuration.maximumCallsPerCallGroup = 1
        configuration.supportedHandleTypes = [.phoneNumber, .generic]
        provider = CXProvider(configuration: configuration)
        super.init()
        if isUIFixture { installUIFixture(); return }

		requestMicrophonePermissionIfNeeded()

        provider.setDelegate(self, queue: .main)
        media.onRemoteEnded = { [weak self] uuid in
            DispatchQueue.main.async {
                guard WatchReliabilityPolicy.acceptsMediaCallback(currentUUID: self?.voIPCall?.uuid, callbackUUID: uuid) else { return }
                self?.finishRemoteCall()
            }
        }
        media.onStatus = { [weak self] uuid, status in
            DispatchQueue.main.async {
                guard WatchReliabilityPolicy.acceptsMediaCallback(currentUUID: self?.voIPCall?.uuid, callbackUUID: uuid) else { return }
                self?.handleMediaStatus(status)
            }
        }

        let registry = PKPushRegistry(queue: .main)
        registry.delegate = self
        pushRegistry = registry
		registry.desiredPushTypes = [.voIP]

        if WCSession.isSupported() {
            let session = WCSession.default
            connectivity = session
            session.delegate = self
            session.activate()
        }
    }

    var displayName: String {
        if let name = call.callerName, !name.isEmpty { return name }
        if let number = call.number, !number.isEmpty { return number }
        return "iTamas"
    }

    var secondaryText: String {
        guard let number = call.number, number != displayName else {
            return call.phase == .idle ? "Waiting for module to call" : "Apple Watch Network Voice"
        }
        return number
    }

    func requestLatestState() {
        if isUIFixture { return }
        companionReachable = connectivity?.isReachable == true
        guard let connectivity, connectivity.isReachable else { return }
        connectivity.sendMessage(["action": "status", "watch_direct_version": 2], replyHandler: { [weak self] reply in
            DispatchQueue.main.async {
                if let routes = reply["watch_direct_routes"] as? [[String: Any]] {
                    WatchDirectCallRoute.save(routes)
                }
                self?.receiveMirror(reply)
            }
        }, errorHandler: nil)
    }

    func answer() { request(answer: true) }
    func reject() { request(answer: false) }
    func end() { request(answer: false) }

    func dial(_ input: String) {
        if isUIFixture { errorMessage = "Analog interface does not initiate real calls"; return }
        guard let number = WatchDialNumber.validated(input) else {
            errorMessage = "Please enter a valid phone number"
            return
        }
        guard voIPCall == nil, call.phase == .idle || call.phase == .ended,
              !isDialing else {
            errorMessage = "Please end the current call"
            return
        }
        guard AVAudioApplication.shared.recordPermission == .granted else {
            errorMessage = "Please allow the watch to use a microphone first"
            return
        }
        guard let connectivity, connectivity.isReachable else {
            errorMessage = "Open iTamas on your paired iPhone nearby first"
            return
        }
        endCheckTask?.cancel(); hangupFeedback = nil
        pendingDialMirrors.reset()
        beginConnectionTiming()
        let requestID = UUID()
        dialRequestID = requestID
        isDialing = true
        errorMessage = nil
        connectivity.sendMessage([
            "action": "dial", "request_id": requestID.uuidString, "number": number,
        ], replyHandler: { [weak self] reply in
            DispatchQueue.main.async { self?.receiveDialReply(reply, requestID: requestID) }
        }, errorHandler: { [weak self] error in
            DispatchQueue.main.async {
                guard let self, self.dialRequestID == requestID else { return }
                self.dialRequestID = nil
                self.isDialing = false
                self.errorMessage = "iPhone Did not respond to dial-up requests:\(error.localizedDescription)"
                self.abortCompanionDial(requestID)
            }
        })
    }

    func cancelDial() {
        guard let requestID = dialRequestID else { return }
        dialRequestID = nil
        isDialing = false
        abortCompanionDial(requestID)
    }

    private func receiveDialReply(_ reply: [String: Any], requestID: UUID) {
        guard dialRequestID == requestID else {
            if reply["ok"] as? Bool == true { abortCompanionDial(requestID) }
            return
        }
        dialRequestID = nil
        isDialing = false
        recordConnectionTiming("companion")
        guard reply["ok"] as? Bool == true else {
            errorMessage = reply["error"] as? String ?? "Unable to initiate watch call"
            return
        }
        guard reply["request_id"] as? String == requestID.uuidString else {
            errorMessage = "Dial-up response does not match request"
            abortCompanionDial(requestID)
            return
        }
        do {
            let outgoing = try WatchVoIPCall(outgoingReply: reply)
            if case .cloud = outgoing.media, !cloudMediaAllowed { throw WatchMediaError.localRouteUnavailable }
            guard !endedCallIDs.contains(outgoing.callID), !endedCallUUIDs.contains(outgoing.uuid) else {
                abortCompanionDial(requestID)
                errorMessage = "This call is over and watch audio is not started"
                return
            }
            voIPCall = outgoing
            if let buffered = pendingDialMirrors.consume(uuid: outgoing.uuid) { receiveMirror(buffered.dictionary) }
            else { requestLatestState() }
            activeDialRequestID = requestID
            answered = false
            publishLocalPhase(.connecting)
            let handle = CallKitNumberPresentation.handle(number: outgoing.number, fallback: "iTamas")
            let action = CXStartCallAction(call: outgoing.uuid, handle: handle)
            isSendingAction = true
            callController.request(CXTransaction(action: action)) { [weak self] error in
                DispatchQueue.main.async {
                    guard let self else { return }
                    self.isSendingAction = false
                    if let error {
                        self.errorMessage = "CallKit Unable to initiate a call:\(error.localizedDescription)"
                        self.abortCompanionDial(requestID)
                        self.publishLocalPhase(.ended)
                        self.voIPCall = nil
                        self.activeDialRequestID = nil
                        self.call = WatchCallPayload(
                            callID: "", callUUID: nil, phase: .idle, number: nil,
                            callerName: nil, updatedAt: Date()
                        )
                    }
                }
            }
        } catch {
            errorMessage = error.localizedDescription
            abortCompanionDial(requestID)
        }
    }

    private func abortCompanionDial(_ requestID: UUID) {
        connectivity?.sendMessage(
            ["action": "cancel_dial", "request_id": requestID.uuidString],
            replyHandler: { _ in }, errorHandler: nil
        )
    }

    private func request(answer: Bool) {
        guard !isSendingAction else { return }
        if isUIFixture { errorMessage = "Analog interface does not operate real calls"; return }
        if voIPCall == nil, let uuid = call.callUUID, call.phase == .active || call.phase == .connecting {
            guard !answer else { errorMessage = "This call is made by iPhone Pick up"; return }
            let target = call
            isSendingAction = true
            Task {
                defer { self.isSendingAction = false }
                do {
                    let reply = try await self.companionRequest(["action": "watch_phone_end", "call_id": target.callID,
                        "call_uuid": uuid.uuidString])
                    guard self.voIPCall == nil, self.call.matches(callID: target.callID, callUUID: uuid) else { return }
                    guard reply["ok"] as? Bool == true else { throw WatchCompanionError.remote(reply["error"] as? String ?? "iPhone End of not confirmed") }
                    self.recordEnded(target.callID, uuid: uuid)
                    self.call = WatchCallPayload(callID: target.callID, callUUID: uuid, phase: .ended,
                        number: target.number, callerName: target.callerName, updatedAt: Date())
                    self.errorMessage = nil
                } catch { self.errorMessage = error.localizedDescription }
            }
            return
        }
        if answer, AVAudioApplication.shared.recordPermission != .granted {
            errorMessage = "Please allow the watch microphone before answering this call"
            requestMicrophonePermissionIfNeeded()
            return
        }
        guard let uuid = voIPCall?.uuid ?? call.callUUID else {
            errorMessage = "There are currently no actionable system calls"
            return
        }
        errorMessage = nil
        if answer { beginConnectionTiming() }
        let action: CXCallAction = answer
            ? CXAnswerCallAction(call: uuid)
            : CXEndCallAction(call: uuid)
        isSendingAction = true
        callController.request(CXTransaction(action: action)) { [weak self] error in
            DispatchQueue.main.async {
                self?.isSendingAction = false
                if let error { self?.errorMessage = error.localizedDescription }
            }
        }
    }

    private func publishLocalPhase(_ phase: WatchCallPhase, notifyPhone: Bool = true) {
        guard let voIPCall else { return }
        call = WatchCallPayload(
            callID: voIPCall.callID,
            callUUID: voIPCall.uuid,
            phase: phase,
            number: voIPCall.number,
            callerName: voIPCall.callerName,
            updatedAt: Date()
        )
        guard notifyPhone else { return }
        notifyCompanion(event: "watch_call_owner", extra: [
            "call_id": voIPCall.callID,
            "call_uuid": voIPCall.uuid.uuidString,
            "phase": phase.rawValue,
        ])
    }

    private func applyConfirmedAnswer() {
        guard let current = voIPCall, answered, answerReadiness.isActive(uuid: current.uuid) else { return }
        if current.isOutgoing, call.phase != .active {
            provider.reportOutgoingCall(with: current.uuid, connectedAt: Date())
        }
        publishLocalPhase(.active)
    }

    private func handleMediaStatus(_ status: String) {
        switch status {
        case "audio_ready", "pcm_first_frame":
            recordConnectionTiming(status == "audio_ready" ? "handshake" : "first_frame")
            audioStatus = status == "pcm_first_frame" ? "Received Android Audio" : "VoWLAN Audio link is connected"
            // True ringback may arrive before Android confirms answer.
            publishLocalPhase(WatchReliabilityPolicy.phaseAfterMediaReady(call.phase))
        case "active", "answer_ok":
            if cloudMediaAllowed { publishLocalPhase(.active) }
        case "local_failed":
            audioStatus = "Watch can't connect Android audio"
            errorMessage = "VoWLAN Audio connection failed, check watch with Android network"
            if let current = voIPCall {
                if !current.isOutgoing, call.phase != .active {
                    provider.reportCall(with: current.uuid, endedAt: Date(), reason: .failed)
                    abandonIncomingHandoff(current)
                } else { requestLocalEnd(current) }
            }
        case "ownership_lost": finishRemoteCall()
        case "rejected", "ended", "remote_ended": finishRemoteCall()
        default: break
        }
    }

    private func finishRemoteCall(reason: CXCallEndedReason = .remoteEnded) {
        guard let current = voIPCall else { return }
        recordEnded(current.callID, uuid: current.uuid)
        provider.reportCall(with: current.uuid, endedAt: Date(), reason: reason)
        media.stop()
        publishLocalPhase(.ended, notifyPhone: false)
        voIPCall = nil
        resetAnswerState()
    }

    private func resetAnswerState() {
        answerReadiness.begin(uuid: voIPCall?.uuid)
        audioStatus = "Audio not connected yet"
        answered = false
        answering = false
        activeDialRequestID = nil
    }

    private func receiveMirror(_ dictionary: [String: Any]) {
        if let language = dictionary["presentation_language"] as? String {
            UserDefaults.standard.set(language == "fa" ? "fa" : "en", forKey: "airsim.language")
        }
        if let allowed = dictionary["cloud_media_allowed"] as? Bool {
            UserDefaults.standard.set(allowed, forKey: cloudMediaPreferenceKey)
        }
        guard let payload = WatchCallPayload(dictionary: dictionary) else { return }
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            // An answer can arrive before the real-time dial reply. Preserve it
            // without tombstoning the new call as answered elsewhere.
            if self.voIPCall == nil, self.isDialing, payload.phase == .active {
                self.pendingDialMirrors.store(payload)
                return
            }
            let identityKeys = WatchCallMirrorPolicy.identityKeys(for: payload)
            let stale = identityKeys.contains {
                !WatchCallMirrorPolicy.isNewer(payload, than: self.latestMirrorUpdatedAt[$0])
            }
            let terminalForDisplay = WatchCallMirrorPolicy.acceptsTerminalForDisplay(payload, current: self.call)
            let strongTerminal = terminalForDisplay && payload.callUUID != nil && payload.callUUID == self.call.callUUID
            guard !stale || strongTerminal else { return }
            for key in identityKeys {
                self.latestMirrorUpdatedAt[key] = payload.updatedAt
            }
            if self.latestMirrorUpdatedAt.count > 128 {
                self.latestMirrorUpdatedAt.removeAll(keepingCapacity: true)
            }

            let ended = WatchCallMirrorPolicy.isTombstoned(
                payload, endedCallIDs: self.endedCallIDs, endedCallUUIDs: self.endedCallUUIDs
            )
            if ended && !WatchCallMirrorPolicy.acceptsTerminalForDisplay(payload, current: self.call) { return }
            let age = Date().timeIntervalSince(payload.updatedAt)

            if payload.phase == .incoming, self.voIPCall == nil,
               (-5...45).contains(age),
               let uuid = payload.callUUID,
               let incoming = try? WatchVoIPCall(userInfo: [
                    "event": "incoming_call", "call_id": payload.callID,
                    "call_uuid": uuid.uuidString, "number": payload.number ?? "",
                    "caller_name": payload.callerName ?? "",
                    "expires_at": Date().addingTimeInterval(45).timeIntervalSince1970,
               ]) {
                self.voIPCall = incoming
                self.resetAnswerState()
                self.call = payload
                let update = CallKitNumberPresentation.update(
                    number: incoming.number, callerName: incoming.callerName, fallback: "iTamas")
                update.supportsHolding = false
                update.supportsGrouping = false
                update.supportsUngrouping = false
                update.supportsDTMF = false
                self.provider.reportNewIncomingCall(with: uuid, update: update) { [weak self] error in
                    if let error {
                        Task { @MainActor [weak self] in
                            guard self?.voIPCall?.uuid == uuid else { return }
                            self?.errorMessage = error.localizedDescription
                            self?.voIPCall = nil
                        }
                    }
                }
            }

            guard let ownCall = self.voIPCall else {
                if payload.phase == .active || payload.phase == .ended {
                    self.recordEnded(payload.callID, uuid: payload.callUUID, aliases: payload.aliases)
                }
                self.call = payload
                return
            }
            guard payload.matches(callID: ownCall.callID, callUUID: ownCall.uuid) else { return }
            if payload.phase == .active { self.answerReadiness.noteAndroidActive(uuid: ownCall.uuid) }
            if payload.phase == .active, self.answered {
                if ownCall.isOutgoing, self.call.phase != .active {
                    self.provider.reportOutgoingCall(with: ownCall.uuid, connectedAt: Date())
                }
                self.call = payload
                return
            }
            if payload.phase == .active, !ownCall.isOutgoing, !self.answered, !self.answering {
                self.recordEnded(ownCall.callID, uuid: ownCall.uuid, aliases: payload.aliases)
                self.provider.reportCall(with: ownCall.uuid, endedAt: Date(), reason: .answeredElsewhere)
                self.media.stop()
                self.voIPCall = nil
                self.resetAnswerState()
            } else if payload.phase == .ended {
                self.recordEnded(ownCall.callID, uuid: ownCall.uuid, aliases: payload.aliases)
                self.provider.reportCall(with: ownCall.uuid, endedAt: Date(), reason: .remoteEnded)
                self.media.stop()
                self.voIPCall = nil
                self.resetAnswerState()
            }
            if self.voIPCall == nil { self.call = payload }
        }
    }


    private func sendWatchToken(_ token: Data) {
		pendingWatchToken = token
		pushStatus = "Watch VoIP is registered and syncing iPhone..."
#if DEBUG
		print(String(describing: "[iTamas Watch PushKit] token Generated; number of bytes=\(token.count), WC=\(connectivity?.activationState.rawValue ?? -1)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
        notifyCompanion(event: "watch_voip_registration", extra: [
            "watch_voip_token": token.map { String(format: "%02x", $0) }.joined(),
            "watch_bundle_id": Bundle.main.bundleIdentifier ?? "com.example.airsim.watchkitapp",
        ])
    }

    private func notifyCompanion(event: String, extra: [String: Any]) {
		guard let connectivity, connectivity.activationState == .activated else {
#if DEBUG
			print(String(describing: "[iTamas Watch WC] Wait for activation;event=\(event)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
			return
		}
        var payload = extra
        payload["event"] = event
		do {
			try connectivity.updateApplicationContext(payload)
		} catch {
#if DEBUG
			print(String(describing: "[iTamas Watch WC] updateApplicationContext Failure:\(error.localizedDescription)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
		}
		connectivity.transferUserInfo(payload)
        if connectivity.isReachable {
            connectivity.sendMessage(payload, replyHandler: nil, errorHandler: nil)
        }
		if event == "watch_voip_registration" {
			pushStatus = "Watch VoIP is synced"
		}
#if DEBUG
		print(String(describing: "[iTamas Watch WC] It has been sent;event=\(event), reachable=\(connectivity.isReachable), queued=\(connectivity.outstandingUserInfoTransfers.count)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
    }

    private func recordEnded(_ callID: String, uuid: UUID? = nil, aliases: [String] = []) {
        if endedCallUUIDs.count + endedCallIDs.count >= 64 {
            endedCallIDs.removeAll(); endedCallUUIDs.removeAll()
        }
        if let uuid {
            endedCallUUIDs.insert(uuid)
        } else {
            endedCallIDs.insert(callID)
            aliases.forEach { endedCallIDs.insert($0) }
        }
    }

    private func requestLocalEnd(_ call: WatchVoIPCall) {
        if let directIncoming, directIncoming.uuid == call.uuid {
            endDirectIncoming(call, route: directIncoming.route)
        } else {
            sendLocalEnd(call, action: "watch_local_end")
        }
    }

    /// Legacy replies acknowledge delivery only. New companions advertise a
    /// separate, scoped Android terminal-state check.
    private func sendLocalEnd(_ call: WatchVoIPCall, action: String) {
        endCheckTask?.cancel()
        pendingEndCall = (call, action)
        if hangupFeedback?.uuid != call.uuid || hangupFeedback?.callID != call.callID {
            hangupFeedback = WatchEndDelivery(callID: call.callID, uuid: call.uuid)
        }
        guard let connectivity, connectivity.activationState == .activated else {
            hangupFeedback?.record(callID: call.callID, uuid: call.uuid, accepted: false, now: Date())
            return
        }
        let payload: [String: Any] = ["event": action, "action": action,
            "call_id": call.callID, "call_uuid": call.uuid.uuidString]
        // Persist the scoped end before watchOS dismisses/suspends the call UI.
        // The companion deduplicates this backup against the live RPC.
        connectivity.transferUserInfo(payload)
        // Confirmation must not wait forever for the live RPC reply: watchOS
        // may close its call screen before that callback arrives.
        startAndroidEndCheck(call)
        guard connectivity.isReachable else {
            hangupFeedback?.record(callID: call.callID, uuid: call.uuid, accepted: false, now: Date())
            startAndroidEndCheck(call)
            return
        }
        connectivity.sendMessage(payload, replyHandler: { [weak self] reply in
            DispatchQueue.main.async {
                guard let self, self.hangupFeedback?.callID == call.callID,
                      self.hangupFeedback?.uuid == call.uuid else { return }
                let accepted = reply["ok"] as? Bool == true
                self.hangupFeedback?.record(callID: call.callID, uuid: call.uuid, accepted: accepted, now: Date())
                if reply["end_confirmation_supported"] as? Bool == true {
                    self.pendingEndCall = nil
                    self.startAndroidEndCheck(call)
                    return
                }
                if accepted {
                    self.pendingEndCall = nil
                    self.hangupFeedback?.useLegacyAcknowledgement()
                    self.endCheckTask?.cancel()
                    self.endCheckTask = Task { [weak self] in
                        do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { return }
                        guard let self, self.hangupFeedback?.callID == call.callID,
                              self.hangupFeedback?.uuid == call.uuid,
                              self.hangupFeedback?.shouldDismiss(at: Date()) == true else { return }
                        self.hangupFeedback = nil
                    }
                }
            }
        }, errorHandler: { [weak self] _ in
            DispatchQueue.main.async {
                guard let self, self.hangupFeedback?.callID == call.callID,
                      self.hangupFeedback?.uuid == call.uuid else { return }
                guard self.hangupFeedback?.acknowledgedAt == nil else { return }
                self.hangupFeedback?.record(callID: call.callID, uuid: call.uuid, accepted: false, now: Date())
                self.connectivity?.transferUserInfo(payload)
                self.startAndroidEndCheck(call)
            }
        })
    }

    private func beginConnectionTiming() {
        connectionStartedAt = DispatchTime.now().uptimeNanoseconds
        companionMilliseconds = nil; handshakeMilliseconds = nil; firstFrameMilliseconds = nil
        connectionTiming = "Time consuming to connect is being measured"
    }
    private func recordConnectionTiming(_ event: String) {
        guard let start = connectionStartedAt else { return }
        let milliseconds = Int((DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
        if event == "companion" { companionMilliseconds = milliseconds }
        if event == "handshake", handshakeMilliseconds == nil { handshakeMilliseconds = milliseconds }
        if event == "first_frame", firstFrameMilliseconds == nil { firstFrameMilliseconds = milliseconds }
        connectionTiming = [companionMilliseconds.map { "iPhone Response \($0) ms" },
                            handshakeMilliseconds.map { "Handshake done \($0) ms" },
                            firstFrameMilliseconds.map { "Receive audio \($0) ms" }].compactMap { $0 }.joined(separator: " · ")
    }

    private func startAndroidEndCheck(_ call: WatchVoIPCall) {
        hangupFeedback?.beginVerification()
        endCheckTask?.cancel()
        endCheckTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                let current = self?.hangupFeedback
                let delay = current?.confirmedAt.map { max(0.05, 5 - Date().timeIntervalSince($0)) }
                    ?? ((current?.checks ?? 0) < 10 ? 2.0 : 15.0)
                do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
                guard let self, self.hangupFeedback?.callID == call.callID,
                      self.hangupFeedback?.uuid == call.uuid else { return }
                if self.hangupFeedback?.shouldDismiss(at: Date()) == true { self.hangupFeedback = nil; return }
                if self.hangupFeedback?.confirmedAt != nil { continue }
                do {
                    let reply = try await self.companionRequest(["action": "watch_local_end_status",
                        "call_id": call.callID, "call_uuid": call.uuid.uuidString])
                    guard !Task.isCancelled, self.hangupFeedback?.uuid == call.uuid else { return }
                    let matches = reply["call_id"] as? String == call.callID
                        && (reply["call_uuid"] as? String).flatMap(UUID.init(uuidString:)) == call.uuid
                    self.hangupFeedback?.verify(callID: call.callID, uuid: call.uuid,
                        confirmed: matches && reply["confirmed"] as? Bool == true,
                        reachable: matches && reply["ok"] as? Bool == true, now: Date(),
                        issue: reply["error"] as? String == "unknown_call" ? "Android End Receipt for No Call" : nil)
                    if matches && reply["confirmed"] as? Bool == true { self.pendingEndCall = nil }
                } catch {
                    guard !Task.isCancelled, self.hangupFeedback?.uuid == call.uuid else { return }
                    self.hangupFeedback?.verify(callID: call.callID, uuid: call.uuid, confirmed: false, reachable: false, now: Date())
                }
            }
        }
    }

    @MainActor private func companionRequest(_ payload: [String: Any], timeout: TimeInterval = 10) async throws -> [String: Any] {
        guard let connectivity, connectivity.isReachable else { throw WatchCompanionError.unreachable }
        return try await sendCompanionMessage(payload, on: connectivity, timeout: timeout)
    }

    private func sendCompanionMessage(_ payload: [String: Any], on connectivity: WCSession,
                                      timeout: TimeInterval) async throws -> [String: Any] {
        try await withCheckedThrowingContinuation { continuation in
            let gate = WatchReplyGate { continuation.resume(with: $0) }
            connectivity.sendMessage(payload, replyHandler: { gate.finish(.success($0)) },
                                     errorHandler: { gate.finish(.failure($0)) })
            DispatchQueue.main.asyncAfter(deadline: .now() + timeout) { gate.finish(.failure(WatchCompanionError.timeout)) }
        }
    }

    @MainActor func refreshSMS(agentID: String? = nil) async {
        if isUIFixture { return }
        let requestID = UUID(); smsRequestID = requestID
        confirmedReadSMSKeys.removeAll()
        smsBusy = true; smsError = nil
        defer { if smsRequestID == requestID { smsBusy = false } }
        var payload: [String: Any] = ["action": "watch_sms_list"]
        if let agentID { payload["agent_id"] = agentID }
        do {
            let reply = try await companionRequest(payload)
            guard smsRequestID == requestID, !Task.isCancelled else { return }
            guard reply["ok"] as? Bool == true, let data = reply["sms_data"] as? Data else {
                throw WatchCompanionError.remote(reply["error"] as? String ?? "Please update iPhone Companion version")
            }
            let page = try JSONDecoder().decode(WatchSMSPage.self, from: data)
            guard agentID == nil || page.selectedAgentID == agentID else { throw WatchCompanionError.remote("SMS device mismatch") }
            guard page.rows.allSatisfy({ $0.agentID == page.selectedAgentID }) else { throw WatchCompanionError.remote("Text message source mismatch") }
            smsPage = page
        } catch { if smsRequestID == requestID { smsError = error.localizedDescription } }
    }
    func replyOptions(for conversation: WatchSMSConversation) async throws -> WatchSMSReplyOptions {
        if isUIFixture {
            return .init(recipient: "13800138000", slots: [
                .init(id: "sim1", label: "SIM 1", carrier: "China Mobile"),
                .init(id: "sim2", label: "SIM 2", carrier: "China Unicom")
            ], selectedID: "sim1")
        }
        let reply = try await companionRequest(["action": "watch_sms_reply_options",
            "agent_id": conversation.agentID, "peer": conversation.peer])
        guard reply["ok"] as? Bool == true, let data = reply["options"] as? Data else {
            throw WatchCompanionError.remote(reply["error"] as? String ?? "Unable to read sending card")
        }
        let options = try JSONDecoder().decode(WatchSMSReplyOptions.self, from: data)
        guard WatchSMSConversationPolicy.peer(options.recipient) == conversation.peer else {
            throw WatchCompanionError.remote("SMS recipient does not match the current session")
        }
        return options
    }

    func sendReply(to conversation: WatchSMSConversation, text: String, slotID: String) async -> WatchSMSReplyOutcome {
        if isUIFixture { return .sent }
        do {
            let reply = try await companionRequest(["action": "watch_sms_reply_send", "agent_id": conversation.agentID,
                "peer": conversation.peer, "body": text, "slot_id": slotID, "request_id": UUID().uuidString,
                "expires_at": Date().addingTimeInterval(15).timeIntervalSince1970], timeout: 82)
            if reply["ok"] as? Bool == true { return .sent }
            if reply["uncertain"] as? Bool == true { return .uncertain }
            return .failed(reply["error"] as? String ?? "Text message not sent")
        } catch WatchCompanionError.unreachable {
            return .failed("iPhone Currently not communicable, not sent yet")
        } catch { return .uncertain }
    }

    @MainActor func loadConversation(_ conversation: WatchSMSConversation) async throws -> WatchSMSPage {
        let prefix = Data(conversation.agentID.utf8).base64EncodedString() + "."
        confirmedReadSMSKeys = confirmedReadSMSKeys.filter { !$0.hasPrefix(prefix) }
        if isUIFixture {
            return WatchSMSPage(devices: smsPage?.devices ?? [], selectedAgentID: conversation.agentID,
                rows: conversation.rows, total: conversation.rows.count, generatedAt: Date())
        }
        let reply = try await companionRequest(["action": "watch_sms_thread", "agent_id": conversation.agentID, "peer": conversation.peer])
        try Task.checkCancellation()
        guard reply["ok"] as? Bool == true, let data = reply["sms_data"] as? Data else {
            throw WatchCompanionError.remote(reply["error"] as? String ?? "Session Read Failed")
        }
        let page = try JSONDecoder().decode(WatchSMSPage.self, from: data)
        guard page.selectedAgentID == conversation.agentID,
              page.rows.allSatisfy({ $0.agentID == conversation.agentID && WatchSMSConversationPolicy.peer($0.sender) == conversation.peer }) else {
            throw WatchCompanionError.remote("Text message session source mismatch")
        }
        return page
    }

    @MainActor func loadSMS(_ row: WatchSMSRow) async throws -> WatchSMSDetail {
        if isUIFixture {
            return WatchSMSDetail(row: row, body: String(repeating: "This is a text message body for simulated reading.\nChinese and Digital 123456 And expressions🙂.\n", count: 5), truncated: false)
        }
        let reply = try await companionRequest(["action": "watch_sms_detail", "agent_id": row.agentID, "message_id": row.id])
        guard reply["ok"] as? Bool == true, let data = reply["sms_data"] as? Data else {
            throw WatchCompanionError.remote(reply["error"] as? String ?? "Text message not available")
        }
        let detail = try JSONDecoder().decode(WatchSMSDetail.self, from: data)
        guard WatchSMSPolicy.matches(detail.row, agentID: row.agentID, id: row.id) else { throw WatchCompanionError.remote("Text message source mismatch") }
        return detail
    }
    @MainActor func markSMSRead(_ row: WatchSMSRow) async -> Bool {
        if isUIFixture { confirmedReadSMSKeys.insert(smsReadKey(row)); return true }
        guard let reply = try? await companionRequest(["action": "watch_sms_read", "agent_id": row.agentID, "message_id": row.id]),
              reply["ok"] as? Bool == true else { return false }
        confirmedReadSMSKeys.insert(smsReadKey(row))
        if let page = smsPage {
            smsPage = WatchSMSPage(devices: page.devices, selectedAgentID: page.selectedAgentID,
                rows: page.rows.map { value in
                    guard value.id == row.id, value.agentID == row.agentID else { return value }
                    return WatchSMSRow(id: value.id, agentID: value.agentID, sender: value.sender,
                        preview: value.preview, timestamp: value.timestamp, sim: value.sim, outgoing: value.outgoing, unread: false)
                }, total: page.total, generatedAt: page.generatedAt)
        }
        return true
    }

    private func retryPendingEndDelivery() {
        guard let pending = pendingEndCall, connectivity?.isReachable == true,
              hangupFeedback?.confirmedAt == nil else { return }
        sendLocalEnd(pending.call, action: pending.action)
    }

	private func requestMicrophonePermissionIfNeeded() {
		switch AVAudioApplication.shared.recordPermission {
		case .granted:
			microphoneStatus = "The microphone is authorized"
		case .denied:
			microphoneStatus = "Please allow microphones in watch settings"
		case .undetermined:
			AVAudioApplication.requestRecordPermission { [weak self] granted in
				DispatchQueue.main.async {
					self?.microphoneStatus = granted ? "The microphone is authorized" : "Please allow microphones in watch settings"
				}
			}
		@unknown default:
			microphoneStatus = "Microphone permission status unknown"
		}
	}
}

extension WatchCallSession: @preconcurrency PKPushRegistryDelegate {
    func pushRegistry(
        _ registry: PKPushRegistry,
        didUpdate pushCredentials: PKPushCredentials,
        for type: PKPushType
    ) {
        guard type == .voIP else { return }
        sendWatchToken(pushCredentials.token)
    }

    func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
        guard type == .voIP else { return }
        notifyCompanion(event: "watch_voip_registration", extra: [
            "watch_voip_token": "",
            "watch_bundle_id": Bundle.main.bundleIdentifier ?? "com.example.airsim.watchkitapp",
        ])
    }

    func pushRegistry(
        _ registry: PKPushRegistry,
        didReceiveIncomingPushWith payload: PKPushPayload,
        for type: PKPushType,
        completion: @escaping () -> Void
    ) {
        guard type == .voIP else { completion(); return }
        do {
            let incoming = try WatchVoIPCall(userInfo: payload.dictionaryPayload)
            let disposition = WatchReliabilityPolicy.incomingDisposition(currentUUID: voIPCall?.uuid,
                incomingUUID: incoming.uuid, retired: endedCallIDs.contains(incoming.callID) || endedCallUUIDs.contains(incoming.uuid))
            if disposition == .duplicate {
                // A WC mirror can arrive before APNs. Enrich the pending identity,
                // but never overwrite an already-owned local/cloud media route.
                if !answered, directIncoming == nil, voIPCall?.agentID == nil,
                   case .pendingLocal = voIPCall?.media, incoming.agentID != nil {
                    voIPCall = incoming
                }
                monitorRingingCall(incoming)
                let update = CallKitNumberPresentation.update(number: incoming.number, callerName: incoming.callerName, fallback: incoming.displayName)
                provider.reportNewIncomingCall(with: incoming.uuid, update: update) { _ in completion() }
                return
            }
            if disposition == .busy || disposition == .retired {
                // Fulfil the push report for this real call without replacing or ending
                // the different call that currently owns media and UI.
                let update = CallKitNumberPresentation.update(number: incoming.number, callerName: incoming.callerName, fallback: incoming.displayName)
                provider.reportNewIncomingCall(with: incoming.uuid, update: update) { [provider] error in
                    if error == nil { provider.reportCall(with: incoming.uuid, endedAt: Date(), reason: .unanswered) }
                    completion()
                }
                return
            }
            voIPCall = incoming
            resetAnswerState()
            errorMessage = nil
            publishLocalPhase(.incoming, notifyPhone: false)

            let update = CallKitNumberPresentation.update(
                number: incoming.number, callerName: incoming.callerName, fallback: incoming.displayName)
            update.hasVideo = false
            update.supportsHolding = false
            update.supportsGrouping = false
            update.supportsUngrouping = false
            update.supportsDTMF = false
            provider.reportNewIncomingCall(with: incoming.uuid, update: update) { [weak self] error in
                Task { @MainActor [weak self] in
                    guard let self, self.voIPCall?.uuid == incoming.uuid else { return }
                    if let error {
                        self.publishLocalPhase(.ended, notifyPhone: false)
                        self.voIPCall = nil
                        self.errorMessage = error.localizedDescription
                    } else {
                        self.monitorRingingCall(incoming)
                    }
                }
                completion()
            }
        } catch {
            errorMessage = error.localizedDescription
            completion()
        }
    }
}

extension WatchCallSession: @preconcurrency CXProviderDelegate {
    func providerDidReset(_ provider: CXProvider) {
        cancelDial()
        isSendingAction = false
        if let current = voIPCall, !current.isOutgoing, call.phase != .active {
            abandonIncomingHandoff(current); return
        }
        if let voIPCall { recordEnded(voIPCall.callID, uuid: voIPCall.uuid) }
        if let voIPCall, case .local = voIPCall.media { requestLocalEnd(voIPCall) }
        if voIPCall != nil { publishLocalPhase(.ended) }
        if let activeDialRequestID { abortCompanionDial(activeDialRequestID) }
        media.stop(); voIPCall = nil; answered = false; answering = false
        activeDialRequestID = nil
    }

    func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        guard let voIPCall, voIPCall.isOutgoing, voIPCall.uuid == action.callUUID else {
            action.fail(); return
        }
        do {
            try media.prepareForCallKit()
            provider.reportOutgoingCall(with: voIPCall.uuid, startedConnectingAt: Date())
            let update = CallKitNumberPresentation.update(number: voIPCall.number, callerName: voIPCall.callerName, fallback: "iTamas")
            update.supportsDTMF = false
            provider.reportCall(with: voIPCall.uuid, updated: update)
            media.connect(to: voIPCall.media, callUUID: voIPCall.uuid) { [weak self] error in
                DispatchQueue.main.async {
                    guard let self, self.voIPCall?.uuid == voIPCall.uuid else { action.fail(); return }
                    if let error {
                        self.errorMessage = "Watch Voice Connection Failed:\(error.localizedDescription)"
                        action.fail()
                        self.provider.reportCall(with: voIPCall.uuid, endedAt: Date(), reason: .failed)
                        if let requestID = self.activeDialRequestID { self.abortCompanionDial(requestID) }
                        self.publishLocalPhase(.ended)
                        self.media.stop()
                        self.voIPCall = nil
                        self.activeDialRequestID = nil
                    } else {
                        self.answered = true
                        self.answerReadiness.noteMediaReady(uuid: voIPCall.uuid)
                        self.applyConfirmedAnswer()
                        if case .cloud = voIPCall.media {
                            self.media.sendControl("answer", call: voIPCall)
                        }
                        action.fulfill()
                    }
                }
            }
        } catch {
            errorMessage = error.localizedDescription
            action.fail()
            if let activeDialRequestID { abortCompanionDial(activeDialRequestID) }
            publishLocalPhase(.ended)
            media.stop()
            self.voIPCall = nil
            activeDialRequestID = nil
        }
    }

    /// A failed handoff is local to Watch. Only an explicit end/reject action
    /// may terminate the Android call or withdraw the iPhone ringing surface.
    private func abandonIncomingHandoff(_ current: WatchVoIPCall) {
        guard !current.isOutgoing, voIPCall?.uuid == current.uuid else { return }
        notifyCompanion(event: "watch_call_owner", extra: [
            "phase": "handoff_failed", "call_id": current.callID,
            "call_uuid": current.uuid.uuidString,
        ])
        recordEnded(current.callID, uuid: current.uuid)
        publishLocalPhase(.ended, notifyPhone: false)
        media.stop()
        voIPCall = nil
        resetAnswerState()
    }

    private func monitorRingingCall(_ incoming: WatchVoIPCall) {
        guard directMonitor == nil, !answering, !answered, voIPCall?.isOutgoing == false,
              let agentID = incoming.agentID, let route = WatchDirectCallRoute.load(agentID: agentID) else { return }
        let deadline = min(incoming.expiresAt ?? .distantFuture, Date().addingTimeInterval(45))
        directMonitor = Task { [weak self] in
            while !Task.isCancelled, Date() < deadline {
                guard let self, self.voIPCall?.uuid == incoming.uuid, !self.answering, !self.answered else { return }
                let state = try? await route.status(incoming)
                guard !Task.isCancelled, self.voIPCall?.uuid == incoming.uuid, !self.answering, !self.answered else { return }
                if self.dismissRingingCallIfResolved(state) { return }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    /// This only clears the Watch presentation. The phone may own the live call.
    private func dismissRingingCallIfResolved(_ state: String?) -> Bool {
        switch WatchReliabilityPolicy.ringingResolution(state) {
        case .answeredElsewhere: finishRemoteCall(reason: .answeredElsewhere)
        case .ended: finishRemoteCall()
        case nil: return false
        }
        return true
    }

    private func monitorDirectIncoming(_ incoming: WatchVoIPCall, route: WatchDirectCallRoute) {
        directMonitor?.cancel()
        directMonitor = Task { [weak self] in
            while !Task.isCancelled, let self, self.voIPCall?.uuid == incoming.uuid {
                if let state = try? await route.status(incoming),
                   !Task.isCancelled, self.voIPCall?.uuid == incoming.uuid {
                    if state == "active" || state == "held" {
                        self.answerReadiness.noteAndroidActive(uuid: incoming.uuid)
                        if self.call.phase != .active { self.applyConfirmedAnswer() }
                    } else if state == "ended" || state == "failed" || state == "disconnected" {
                        self.finishRemoteCall()
                        return
                    }
                }
                try? await Task.sleep(for: .seconds(1))
            }
        }
    }

    private func endDirectIncoming(_ incoming: WatchVoIPCall, route: WatchDirectCallRoute,
                                   completion: ((Bool) -> Void)? = nil) {
        endCheckTask?.cancel()
        hangupFeedback = WatchEndDelivery(callID: incoming.callID, uuid: incoming.uuid)
        hangupFeedback?.beginVerification()
        endCheckTask = Task { [weak self] in
            let confirmed = await WatchDirectEndVerifier.verify(isCurrent: { [weak self] in
                guard let self else { return false }
                return self.hangupFeedback?.uuid == incoming.uuid
                    && (self.voIPCall == nil || self.voIPCall?.uuid == incoming.uuid)
            }, hangup: { try await route.command("hangup", call: incoming) },
               status: { try await route.status(incoming) },
               pause: { try await Task.sleep(for: .seconds(1)) })
            guard let self, !Task.isCancelled, self.hangupFeedback?.uuid == incoming.uuid else { return }
            self.hangupFeedback?.verify(callID: incoming.callID, uuid: incoming.uuid, confirmed: confirmed,
                reachable: confirmed, now: Date(), issue: confirmed ? nil : "No Android hang-up confirmation, check Android call")
            completion?(confirmed)
            if confirmed {
                try? await Task.sleep(for: .seconds(5))
                if !Task.isCancelled, self.hangupFeedback?.uuid == incoming.uuid { self.hangupFeedback = nil }
            }
        }
    }

    private func requestIncomingAnswer(_ incoming: WatchVoIPCall) async throws -> [String: Any] {
        guard let connectivity else { throw WatchCompanionError.unreachable }
        let clock = ContinuousClock()
        let retryUntil = clock.now.advanced(by: .seconds(4))
        let payload: [String: Any] = [
            "action": "watch_local_answer",
            "call_id": incoming.callID,
            "call_uuid": incoming.uuid.uuidString,
            "agent_id": incoming.agentID ?? "",
        ]
        var attempts = 0
        while clock.now < retryUntil {
            guard answering, voIPCall?.uuid == incoming.uuid else { throw CancellationError() }
            if connectivity.activationState == .activated {
                // A reachability snapshot in the system call UI can lag the
                // live route. Sending gives the framework a chance to wake iPhone.
                attempts += 1
                do {
                    return try await sendCompanionMessage(payload, on: connectivity, timeout: 6)
                } catch {
                    let failure = error as NSError
                    NSLog(String(format: "[iTamas Watch] answer delivery attempt %d failed: %@/%ld", attempts, failure.domain, failure.code).replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
                    // Retry only when WatchConnectivity explicitly could not deliver.
                    // A reply timeout might mean Android has already accepted the call.
                    guard failure.domain == WCErrorDomain,
                          failure.code == WCError.Code.notReachable.rawValue
                            || failure.code == WCError.Code.sessionNotActivated.rawValue else { throw error }
                }
            }
            try await Task.sleep(for: .milliseconds(350))
        }
        throw WatchCompanionError.unreachable
    }

    func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        guard let voIPCall, voIPCall.uuid == action.callUUID, !answering, !answered else { action.fail(); return }
        guard AVAudioApplication.shared.recordPermission == .granted else {
            errorMessage = "Watch microphone is not authorized, please try again"
            abandonIncomingHandoff(voIPCall)
            action.fail()
            return
        }
        errorMessage = nil
        let started = DispatchTime.now().uptimeNanoseconds
        NSLog(String(format: "[iTamas Watch] answer started, companion=%d", connectivity?.isReachable == true ? 1 : 0).replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
        beginConnectionTiming()
        do {
            try media.prepareForCallKit()
            answering = true
            publishLocalPhase(.connecting)
            let connect: (WatchCallMedia) -> Void = { [weak self] selectedMedia in
                guard let self else { action.fail(); return }
                NSLog(String(format: "[iTamas Watch] answer media stage after %llu ms", (DispatchTime.now().uptimeNanoseconds - started) / 1_000_000).replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
                self.media.connect(to: selectedMedia, callUUID: voIPCall.uuid) { [weak self] error in
                DispatchQueue.main.async {
                    guard let self, self.voIPCall?.uuid == voIPCall.uuid else { action.fail(); return }
                    if let error {
                        self.errorMessage = error.localizedDescription
                        self.answering = false
                        self.abandonIncomingHandoff(voIPCall)
                        action.fail()
                        self.provider.reportCall(with: voIPCall.uuid, endedAt: Date(), reason: .failed)
                    } else {
                        self.answered = true
                        self.answerReadiness.noteMediaReady(uuid: voIPCall.uuid)
                        self.applyConfirmedAnswer()
                        self.answering = false
                        if case .cloud = selectedMedia {
                            self.media.sendControl("answer", call: voIPCall)
                        }
                        action.fulfill()
                    }
                }
                }
            }
            Task {
                do {
                    // A companion mirror may precede the matching APNs identity.
                    // Give it a bounded opportunity to enrich the same pending call.
                    if self.voIPCall?.agentID == nil, case .pendingLocal = voIPCall.media {
                        for _ in 0..<5 where self.voIPCall?.agentID == nil {
                            try await Task.sleep(for: .milliseconds(100))
                            guard self.voIPCall?.uuid == voIPCall.uuid, answering else { return }
                        }
                    }
                    guard let directCall = self.voIPCall, directCall.uuid == voIPCall.uuid, answering else { return }
                    if let agentID = directCall.agentID, let route = WatchDirectCallRoute.load(agentID: agentID),
                       let state = try? await route.status(directCall) {
                        guard self.voIPCall?.uuid == voIPCall.uuid, answering else { return }
                        if dismissRingingCallIfResolved(state) {
                            action.fail()
                            return
                        }
                        if state == "incoming" || state == "waiting" {
                            directIncoming = (voIPCall.uuid, route)
                            let endpoint = try await route.answer(directCall)
                            guard self.voIPCall?.uuid == voIPCall.uuid, answering else { return }
                            self.answerReadiness.noteAndroidActive(uuid: voIPCall.uuid)
                            self.voIPCall = directCall.usingLocalMedia(endpoint)
                            monitorDirectIncoming(directCall, route: route)
                            connect(.local(endpoint))
                            return
                        }
                    }
                    guard self.voIPCall?.uuid == voIPCall.uuid, answering else { return }
                    let reply = try await requestIncomingAnswer(voIPCall)
                    guard self.voIPCall?.uuid == voIPCall.uuid, answering else { return }
                    recordConnectionTiming("companion")
                    if let allowed = reply["cloud_media_allowed"] as? Bool {
                        UserDefaults.standard.set(allowed, forKey: cloudMediaPreferenceKey)
                    }
                    guard reply["ok"] as? Bool == true,
                          reply["call_id"] as? String == voIPCall.callID,
                          (reply["call_uuid"] as? String).flatMap(UUID.init(uuidString:)) == voIPCall.uuid,
                          let endpoint = WatchLocalPCMEndpoint(dictionary: reply) else {
                        throw WatchCompanionError.remote(reply["error"] as? String ?? "iPhone This caller was not returned VoWLAN Routing")
                    }
                    self.voIPCall = voIPCall.usingLocalMedia(endpoint)
                    connect(.local(endpoint))
                } catch {
                    guard self.voIPCall?.uuid == voIPCall.uuid, answering else { return }
                    if directIncoming == nil, case .cloud = voIPCall.media, cloudMediaAllowed {
                        connect(voIPCall.media)
                    } else {
                        if case WatchCompanionError.unreachable = error {
                            errorMessage = "Failed to contact when answering iTamas, Please iPhone Pick up"
                        } else if case WatchCompanionError.timeout = error {
                            errorMessage = "iPhone Answer request response timeout, please iPhone View the call"
                        } else {
                            errorMessage = error.localizedDescription
                        }
                        abandonIncomingHandoff(voIPCall)
                        action.fail()
                    }
                }
            }
        } catch {
            answering = false
            errorMessage = error.localizedDescription
            abandonIncomingHandoff(voIPCall)
            action.fail()
        }
    }

    func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        guard let voIPCall, voIPCall.uuid == action.callUUID else { action.fulfill(); return }
        if let directIncoming, directIncoming.uuid == voIPCall.uuid {
            // Stop local audio immediately, but retain the action until Android
            // confirms this exact call ended. No companion/cloud fallback write.
            media.stop()
            isSendingAction = true
            endDirectIncoming(voIPCall, route: directIncoming.route) { [weak self] confirmed in
                guard let self else { if !action.isComplete { action.fail() }; return }
                if self.voIPCall?.uuid == action.callUUID {
                    self.isSendingAction = false
                    if confirmed { self.finishRemoteCall() }
                    else { self.errorMessage = "No Android hang-up confirmation, check Android call" }
                }
                if !action.isComplete { if confirmed { action.fulfill() } else { action.fail() } }
            }
            return
        }
        recordEnded(voIPCall.callID, uuid: voIPCall.uuid)
        if case .local = voIPCall.media {
            requestLocalEnd(voIPCall)
        } else if case .pendingLocal = voIPCall.media, !answered {
            sendLocalEnd(voIPCall, action: "watch_local_reject")
        } else if voIPCall.isOutgoing && !answered, let activeDialRequestID {
            abortCompanionDial(activeDialRequestID)
        } else {
            media.sendControl(answered || voIPCall.isOutgoing ? "end" : "reject", call: voIPCall)
        }
        publishLocalPhase(.ended)
        media.stop(); self.voIPCall = nil; answered = false; answering = false
        activeDialRequestID = nil
        action.fulfill()
    }

    func provider(_ provider: CXProvider, timedOutPerforming action: CXAction) {
        guard let callAction = action as? CXCallAction, let current = voIPCall,
              WatchReliabilityPolicy.acceptsMediaCallback(currentUUID: current.uuid, callbackUUID: callAction.callUUID) else { return }
        if action is CXEndCallAction, directIncoming?.uuid == current.uuid {
            media.stop()
            isSendingAction = false
            errorMessage = "Hang up to confirm timeout, checking Android call"
            return // The bounded, identity-scoped verifier already owns this command.
        }
        if action is CXAnswerCallAction {
            isSendingAction = false
            errorMessage = "Watch pick up timeout, please iPhone View Caller"
            abandonIncomingHandoff(current)
            provider.reportCall(with: current.uuid, endedAt: Date(), reason: .failed)
            return
        }
        if case .local = current.media { requestLocalEnd(current) }
        if let requestID = activeDialRequestID { abortCompanionDial(requestID) }
        isSendingAction = false
        errorMessage = "Watch call operation timeout, native audio has been stopped"
        recordEnded(current.callID, uuid: current.uuid)
        provider.reportCall(with: current.uuid, endedAt: Date(), reason: .failed)
        publishLocalPhase(.ended)
        media.stop()
        voIPCall = nil
        resetAnswerState()
    }

    func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        media.setMuted(action.isMuted)
        action.fulfill()
    }

    func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        do {
            // The Watch owns both ends of the audio session; watchOS selects its output route.
            try media.startAudio()
            if voIPCall?.isOutgoing != true,
               voIPCall?.media != .pendingLocal,
               !isLocalMedia {
                publishLocalPhase(.active)
            }
        } catch {
            errorMessage = "Watch Voice Start Failed:\(error.localizedDescription)"
            if let current = voIPCall, !current.isOutgoing, call.phase != .active {
                provider.reportCall(with: current.uuid, endedAt: Date(), reason: .failed)
                abandonIncomingHandoff(current); return
            }
            if let voIPCall, case .local = voIPCall.media { requestLocalEnd(voIPCall) }
            if let voIPCall { provider.reportCall(with: voIPCall.uuid, endedAt: Date(), reason: .failed) }
            if let activeDialRequestID { abortCompanionDial(activeDialRequestID) }
            if voIPCall != nil { publishLocalPhase(.ended) }
            media.stop()
            voIPCall = nil
            activeDialRequestID = nil
        }
    }

    private var isLocalMedia: Bool {
        guard let voIPCall else { return false }
        if case .local = voIPCall.media { return true }
        return false
    }

    func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        media.stopAudio()
    }
}

extension WatchCallSession: WCSessionDelegate {
    nonisolated func sessionReachabilityDidChange(_ session: WCSession) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.companionReachable = session.isReachable
            if session.isReachable {
                self.retryPendingEndDelivery()
                if let token = self.pendingWatchToken ?? self.pushRegistry.pushToken(for: .voIP) {
                    self.sendWatchToken(token)
                }
                self.requestLatestState()
            }
        }
    }

    nonisolated func session(_ session: WCSession,
        activationDidCompleteWith activationState: WCSessionActivationState, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self else { return }
            guard activationState == .activated else {
                self.pushStatus = "iPhone Connection not activated yet"; return
            }
            if let token = self.pendingWatchToken ?? self.pushRegistry.pushToken(for: .voIP) {
                self.sendWatchToken(token)
            }
            if !session.receivedApplicationContext.isEmpty { self.receiveMirror(session.receivedApplicationContext) }
            self.retryPendingEndDelivery()
            self.requestLatestState()
        }
    }

    nonisolated func session(_ session: WCSession, didReceiveApplicationContext applicationContext: [String: Any]) {
        Task { @MainActor [weak self] in self?.receiveMirror(applicationContext) }
    }
    nonisolated func session(_ session: WCSession, didReceiveUserInfo userInfo: [String: Any] = [:]) {
        Task { @MainActor [weak self] in self?.receiveMirror(userInfo) }
    }
    nonisolated func session(_ session: WCSession, didReceiveMessage message: [String: Any]) {
        Task { @MainActor [weak self] in self?.receiveMirror(message) }
    }
}

private final class WatchCallMediaBridge: @unchecked Sendable {
    var onRemoteEnded: ((UUID) -> Void)?
    var onStatus: ((UUID, String) -> Void)?

    private let queue = DispatchQueue(label: "com.example.airsim.watch-media")
    private var webSocket: URLSessionWebSocketTask?
    private var localTransport: WatchLocalPCMTransport?
    private var engine: AVAudioEngine?
    private var player: AVAudioPlayerNode?
    private var encoder: WatchVoicePCMEncoder?
    private var uplinkBuffer = Data()
    private var scheduledFrames = 0
    private var initialPCM = WatchInitialPCMBuffer()
    private var playbackUUID: UUID? // Main-thread ownership, including queued playback work.
    private var muted = false
    private var stopped = true
    private var mediaGeneration = UUID()
    private var callUUID: UUID?

    func prepareForCallKit() throws {
        try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat)
    }

    func connect(to media: WatchCallMedia, callUUID: UUID, completion: @escaping (Error?) -> Void) {
        if Thread.isMainThread { playbackUUID = callUUID; initialPCM.begin() }
        else {
            DispatchQueue.main.async { [weak self] in
                self?.playbackUUID = callUUID; self?.initialPCM.begin()
            }
        }
        queue.async { [weak self] in
            guard let self else { return }
            stopped = false
            self.callUUID = callUUID
            mediaGeneration = UUID()
            let generation = mediaGeneration
            switch media {
            case let .cloud(url):
                guard (Bundle.main.object(forInfoDictionaryKey: "iTamasVoWLANCallsOnly") as? String) != "YES" else {
                    completion(WatchMediaError.localRouteUnavailable); return
                }
                let socket = URLSession(configuration: .ephemeral).webSocketTask(with: url)
                webSocket = socket
                socket.resume()
                receiveNext(socket)
                socket.sendPing { error in completion(error) }
            case let .local(endpoint):
                var completed = false // Accessed only on the media queue.
                var receivedFrame = false
                let transport = WatchLocalPCMTransport(
                    endpoint: endpoint,
                    onPCM: { [weak self] data in
                        self?.queue.async { [weak self] in
                            guard let self, !self.stopped, self.mediaGeneration == generation else { return }
                            if !receivedFrame { receivedFrame = true; self.onStatus?(callUUID, "pcm_first_frame") }
                            DispatchQueue.main.async {
                                guard WatchReliabilityPolicy.acceptsMediaCallback(currentUUID: self.playbackUUID, callbackUUID: callUUID) else { return }
                                self.schedulePlayback(data)
                            }
                        }
                    },
                    onReady: { [weak self] in
                        self?.queue.async { [weak self] in
                            guard let self, !self.stopped, self.mediaGeneration == generation else { return }
                            self.onStatus?(callUUID, "audio_ready")
                            if !completed { completed = true; completion(nil) }
                        }
                    },
                    onFailure: { [weak self] message in
                        self?.queue.async { [weak self] in
                            guard let self, !self.stopped, self.mediaGeneration == generation else { return }
                            if !completed { completed = true; completion(WatchMediaError.localRouteUnavailable) }
                            self.onStatus?(callUUID, "local_failed")
                            self.onRemoteEnded?(callUUID)
                            NSLog(String(format: "[iTamas Watch Audio Bridge] %@", message).replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
                        }
                    }
                )
                localTransport = transport
                transport.start()
            case .pendingLocal:
                completion(WatchMediaError.localRouteUnavailable)
            }
        }
    }

    func sendControl(_ action: String, call: WatchVoIPCall) {
        guard let data = try? JSONSerialization.data(withJSONObject: call.controlMessage(action: action)),
              let text = String(data: data, encoding: .utf8) else { return }
        queue.async { [weak self] in self?.webSocket?.send(.string(text)) { _ in } }
    }

    func setMuted(_ muted: Bool) {
        queue.async { [weak self] in self?.muted = muted; self?.encoder?.setMuted(muted) }
    }

    func startAudio() throws {
        if engine?.isRunning == true { return }
		guard AVAudioApplication.shared.recordPermission == .granted else {
			throw WatchMediaError.microphonePermissionDenied
		}
        let engine = AVAudioEngine()
        let player = AVAudioPlayerNode()
        let encoder = WatchVoicePCMEncoder()
        encoder.setMuted(muted)
        engine.attach(player)
        guard let playbackFormat = AVAudioFormat(
            commonFormat: .pcmFormatFloat32, sampleRate: 8_000,
            channels: 1, interleaved: false
        ) else { throw WatchMediaError.invalidAudioFormat }
        engine.connect(player, to: engine.mainMixerNode, format: playbackFormat)

        let input = engine.inputNode
        try? input.setVoiceProcessingEnabled(true)
        let inputFormat = input.outputFormat(forBus: 0)
        guard inputFormat.channelCount > 0, inputFormat.sampleRate >= 8_000 else {
            throw WatchMediaError.microphoneUnavailable
        }
        input.installTap(onBus: 0, bufferSize: 960, format: inputFormat) { [weak self] buffer, _ in
            guard let self else { return }
            let pcm = encoder.encode(buffer)
            if !pcm.isEmpty { enqueueUplink(pcm) }
        }
        engine.prepare()
        try engine.start()
        player.play()
        self.engine = engine; self.player = player; self.encoder = encoder
        let earlyPCM = initialPCM.drain()
        if !earlyPCM.isEmpty { schedulePlayback(earlyPCM) }
    }

    func stopAudio() {
        initialPCM.discard()
        if engine != nil { engine?.inputNode.removeTap(onBus: 0) }
        player?.stop(); engine?.stop()
        engine = nil; player = nil; encoder = nil; scheduledFrames = 0
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            stopped = true
            mediaGeneration = UUID()
            webSocket?.cancel(with: .normalClosure, reason: nil)
            webSocket = nil
            localTransport?.stop()
            localTransport = nil
            uplinkBuffer.removeAll(keepingCapacity: false)
        }
        if Thread.isMainThread { playbackUUID = nil; stopAudio() }
        else { DispatchQueue.main.async { [weak self] in self?.playbackUUID = nil; self?.stopAudio() } }
    }

    private func receiveNext(_ socket: URLSessionWebSocketTask) {
        socket.receive { [weak self, weak socket] result in
            guard let self, let socket else { return }
            queue.async {
                guard !self.stopped, self.webSocket === socket else { return }
                switch result {
                case let .success(.data(data)):
                    let owner = self.callUUID
                    DispatchQueue.main.async {
                        guard let owner, WatchReliabilityPolicy.acceptsMediaCallback(currentUUID: self.playbackUUID, callbackUUID: owner) else { return }
                        self.schedulePlayback(data)
                    }
                    self.receiveNext(socket)
                case let .success(.string(text)):
                    self.consumeControl(text); self.receiveNext(socket)
                case .success:
                    self.receiveNext(socket)
                case .failure:
                    if let uuid = self.callUUID { self.onRemoteEnded?(uuid) }
                }
            }
        }
    }

    private func consumeControl(_ text: String) {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        if let status = object["status"] as? String ?? object["event"] as? String { if let uuid = callUUID { onStatus?(uuid, status) } }
    }

    private func enqueueUplink(_ data: Data) {
        queue.async { [weak self] in
            guard let self, !stopped else { return }
            uplinkBuffer.append(data)
            while uplinkBuffer.count >= 320 {
                let frame = Data(uplinkBuffer.prefix(320))
                uplinkBuffer.removeFirst(320)
                if let localTransport { localTransport.send(frame) }
                else { webSocket?.send(.data(frame)) { _ in } }
            }
            if uplinkBuffer.count > 2_560 { uplinkBuffer = Data(uplinkBuffer.suffix(320)) }
        }
    }

    private func schedulePlayback(_ pcm: Data) {
        guard !pcm.isEmpty else { return }
        guard let player, engine?.isRunning == true else { initialPCM.append(pcm); return }
        let frames = pcm.count / 2
        guard frames > 0, scheduledFrames + frames <= 3_200,
              let format = AVAudioFormat(
                commonFormat: .pcmFormatFloat32, sampleRate: 8_000,
                channels: 1, interleaved: false
              ),
              let buffer = AVAudioPCMBuffer(
                pcmFormat: format, frameCapacity: AVAudioFrameCount(frames)
              ), let output = buffer.floatChannelData?[0] else { return }
        buffer.frameLength = AVAudioFrameCount(frames)
        pcm.withUnsafeBytes { raw in
            let bytes = raw.bindMemory(to: UInt8.self)
            for frame in 0 ..< frames {
                let bits = UInt16(bytes[frame * 2]) | UInt16(bytes[frame * 2 + 1]) << 8
                output[frame] = Float(Int16(bitPattern: bits)) / 32_768
            }
        }
        scheduledFrames += frames
        player.scheduleBuffer(buffer, completionCallbackType: .dataPlayedBack) { [weak self] _ in
            DispatchQueue.main.async { self?.scheduledFrames = max(0, (self?.scheduledFrames ?? 0) - frames) }
        }
        if !player.isPlaying { player.play() }
    }
}

private final class WatchVoicePCMEncoder: @unchecked Sendable {
    private let lock = NSLock()
    private var samples: [Float] = []
    private var position = 0.0
    private var sampleRate = 0.0
    private var muted = false

    func setMuted(_ muted: Bool) { lock.lock(); self.muted = muted; lock.unlock() }

    func encode(_ buffer: AVAudioPCMBuffer) -> Data {
        guard let input = buffer.floatChannelData?[0] else { return Data() }
        let frameCount = Int(buffer.frameLength)
        let copied = Array(UnsafeBufferPointer(start: input, count: frameCount))
        let rate = buffer.format.sampleRate
        lock.lock(); defer { lock.unlock() }
        if sampleRate != rate { sampleRate = rate; samples.removeAll(keepingCapacity: true); position = 0 }
        samples.append(contentsOf: copied)
        let step = rate / 8_000
        var pcm = Data()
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
        if consumed > 0 { samples.removeFirst(consumed); position -= Double(consumed) }
        return pcm
    }
}

private enum WatchMediaError: LocalizedError {
    case invalidAudioFormat
    case microphoneUnavailable
	case microphonePermissionDenied
    case localRouteUnavailable

    var errorDescription: String? {
        switch self {
        case .invalidAudioFormat: return "Watch does not support 8 kHz voice format"
        case .microphoneUnavailable: return "Watch microphone is not currently available"
		case .microphonePermissionDenied: return "Please allow iTamas to use the watch microphone first"
        case .localRouteUnavailable: return "VoWLAN Local Voice Routing Not Available"
        }
    }
}

/// Watch directly authenticates to the paired VoWLAN PCM gateway. WCSession is never used for
/// audio frames; it is only the control channel to the iPhone.
private final class WatchLocalPCMTransport: @unchecked Sendable {
    private let endpoint: WatchLocalPCMEndpoint
    private let onPCM: (Data) -> Void
    private let onReady: () -> Void
    private let onFailure: (String) -> Void
    private let queue = DispatchQueue(label: "com.example.airsim.watch-local-pcm")
    private var connection: NWConnection?
    private var generation = 0
    private var stopped = false
    private var ready = false
    private var consecutiveFailures = 0
    private var deadline = DispatchTime.now()
    private var pending = Data()

    init(
        endpoint: WatchLocalPCMEndpoint,
        onPCM: @escaping (Data) -> Void,
        onReady: @escaping () -> Void,
        onFailure: @escaping (String) -> Void
    ) {
        self.endpoint = endpoint
        self.onPCM = onPCM
        self.onReady = onReady
        self.onFailure = onFailure
    }

    func start() {
        queue.async { [self] in
            stopped = false
            deadline = .now() + 45
            attempt()
        }
    }

    func stop() {
        queue.async { [self] in
            stopped = true
            generation += 1
            ready = false
            connection?.cancel()
            connection = nil
            pending.removeAll(keepingCapacity: false)
        }
    }

    func send(_ frame: Data) {
        queue.async { [self] in
            guard ready, let connection else { return }
            connection.send(content: frame, completion: .contentProcessed { _ in })
        }
    }

    private func attempt() {
        guard !stopped else { return }
        generation += 1
        let attemptID = generation
        ready = false
        pending.removeAll(keepingCapacity: true)
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.enableKeepalive = true
        let connection = NWConnection(
            host: NWEndpoint.Host(endpoint.host),
            port: NWEndpoint.Port(rawValue: endpoint.port)!,
            using: NWParameters(tls: endpoint.usesTLS ? NWProtocolTLS.Options() : nil, tcp: tcp)
        )
        self.connection = connection
        connection.stateUpdateHandler = { [weak self, weak connection] state in
            guard let self, let connection else { return }
            self.queue.async {
                guard !self.stopped, self.generation == attemptID else { return }
                switch state {
                case .ready: self.handshake(connection, attemptID: attemptID)
                case let .failed(error): self.retry(error.localizedDescription, attemptID: attemptID)
                default: break
                }
            }
        }
        connection.start(queue: queue)
        queue.asyncAfter(deadline: .now() + 6) { [weak self] in
            guard let self, self.generation == attemptID, !self.ready else { return }
            self.retry("VoWLAN Audio Bridge Handshake Timeout", attemptID: attemptID)
        }
    }

    private func handshake(_ connection: NWConnection, attemptID: Int) {
        let timestamp = Int64(Date().timeIntervalSince1970 + endpoint.clockOffset)
        let nonce = UUID().uuidString.lowercased()
        let digest = SHA256.hash(data: Data()).map { String(format: "%02x", $0) }.joined()
        let canonical = endpoint.watchGrant.map { "watch-pcm-v2\n\($0)\n\(timestamp)\n\(nonce)" }
            ?? "PCM\n/v1/pcm\n\(digest)\n\(timestamp)\n\(nonce)"
        let mac = HMAC<SHA256>.authenticationCode(
            for: Data(canonical.utf8), using: SymmetricKey(data: endpoint.secret)
        )
        let signature = Data(mac).base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
        let line = endpoint.watchGrant.map { "AIRSIMWATCH2 \($0) \(timestamp) \(nonce) \(signature)\n" }
            ?? "AIRSIMVWL1 \(timestamp) \(nonce) \(signature)\n"
        let preface = Data(line.utf8)
        connection.send(content: preface, completion: .contentProcessed { [weak self] error in
            guard let self else { return }
            self.queue.async {
                guard self.generation == attemptID, !self.stopped else { return }
                if let error { self.retry(error.localizedDescription, attemptID: attemptID) }
                else { self.receiveAcknowledgement(connection, attemptID: attemptID) }
            }
        })
    }

    private func receiveAcknowledgement(_ connection: NWConnection, attemptID: Int) {
        let acknowledgement = Data("AIRSIMREADY".utf8)
        connection.receive(minimumIncompleteLength: acknowledgement.count, maximumLength: 4_096) {
            [weak self] data, _, complete, error in
            guard let self else { return }
            self.queue.async {
                guard self.generation == attemptID, !self.stopped else { return }
                guard error == nil, !complete, let data,
                      data.count >= acknowledgement.count,
                      data.prefix(acknowledgement.count) == acknowledgement else {
                    self.retry("VoWLAN Audio Bridge authentication or audio host not ready", attemptID: attemptID)
                    return
                }
                self.ready = true
                self.consecutiveFailures = 0
                self.deadline = .now() + 45
                self.onReady()
                self.consume(Data(data.dropFirst(acknowledgement.count)))
                self.receiveLoop(connection, attemptID: attemptID)
            }
        }
    }

    private func receiveLoop(_ connection: NWConnection, attemptID: Int) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 4_096) {
            [weak self] data, _, complete, error in
            guard let self else { return }
            self.queue.async {
                guard self.generation == attemptID, !self.stopped else { return }
                if let data { self.consume(data) }
                if let error { self.retry(error.localizedDescription, attemptID: attemptID) }
                else if complete { self.retry("VoWLAN Audio Bridge is disconnected", attemptID: attemptID) }
                else { self.receiveLoop(connection, attemptID: attemptID) }
            }
        }
    }

    private func consume(_ data: Data) {
        pending.append(data)
        let complete = pending.count / 320 * 320
        if complete > 0 {
            onPCM(Data(pending.prefix(complete)))
            pending.removeFirst(complete)
        }
    }

    private func retry(_ reason: String, attemptID: Int) {
        guard !stopped, generation == attemptID else { return }
        // Retire this attempt immediately: an ACK already queued from the old
        // socket must not make the next attempt look authenticated.
        generation += 1
        let retryGeneration = generation
        connection?.cancel()
        connection = nil
        ready = false
        if DispatchTime.now() >= deadline {
            stopped = true
            generation += 1
            onFailure(reason)
            return
        }
        let delays: [Double] = [0.15, 0.35, 0.7, 1.0]
        let delay = delays[min(consecutiveFailures, delays.count - 1)]
        consecutiveFailures += 1
        queue.asyncAfter(deadline: .now() + delay) { [weak self] in
            guard let self, !self.stopped, self.generation == retryGeneration else { return }
            self.attempt()
        }
    }
}

private struct WatchDirectCallRoute {
    let pcm: WatchLocalPCMEndpoint
    let controlPort: UInt16
    let clockOffset: Double

    private static let service = "iTamas.watch.direct-call.v2"
    private static var keychainQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service]
    }

    private init?(_ value: [String: Any]) {
        guard let pcm = WatchLocalPCMEndpoint(dictionary: value), !pcm.usesTLS,
              let port = value["control_port"] as? Int, (1024...65535).contains(port) else { return nil }
        self.pcm = pcm
        controlPort = UInt16(port)
        let offset = value["clock_offset"] as? Double ?? 0
        clockOffset = offset.isFinite && abs(offset) < 86_400 ? offset : 0
    }

    static func save(_ routes: [[String: Any]]) {
        let valid = routes.prefix(8).filter { WatchDirectCallRoute($0) != nil }
        if valid.isEmpty { SecItemDelete(keychainQuery as CFDictionary); return }
        guard let data = try? JSONSerialization.data(withJSONObject: Array(valid)) else { return }
        let values: [String: Any] = [kSecValueData as String: data]
        if SecItemUpdate(keychainQuery as CFDictionary, values as CFDictionary) == errSecItemNotFound {
            var item = keychainQuery
            item[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
            item[kSecValueData as String] = data
            SecItemAdd(item as CFDictionary, nil)
        }
    }

    static func load(agentID: String) -> WatchDirectCallRoute? {
        var query = keychainQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var raw: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &raw) == errSecSuccess,
              let data = raw as? Data,
              let routes = try? JSONSerialization.jsonObject(with: data) as? [[String: Any]],
              let value = routes.first(where: { $0["agent_id"] as? String == agentID }) else { return nil }
        return WatchDirectCallRoute(value)
    }

    func status(_ call: WatchVoIPCall) async throws -> String {
        try await request("status", call: call)["state"] as? String ?? "unknown"
    }

    func command(_ command: String, call: WatchVoIPCall) async throws {
        _ = try await request(command, call: call)
    }

    func answer(_ call: WatchVoIPCall) async throws -> WatchLocalPCMEndpoint {
        let deadline = ContinuousClock.now.advanced(by: .seconds(8))
        while ContinuousClock.now < deadline {
            try Task.checkCancellation()
            let reply = try await request("answer", call: call)
            if let grant = reply["grant"] as? String,
               ["active", "held"].contains(reply["state"] as? String ?? ""),
               WatchMediaGrantPolicy.valid(grant, call: call, now: Date().timeIntervalSince1970 + clockOffset) {
                let key = Data(HMAC<SHA256>.authenticationCode(for: Data("watch-media-v2\n\(grant)".utf8),
                    using: SymmetricKey(data: pcm.secret)))
                guard let endpoint = WatchLocalPCMEndpoint(dictionary: [
                    "pcm_host": pcm.host, "pcm_port": Int(pcm.port), "pcm_secret": key.base64EncodedString(),
                    "watch_grant": grant, "clock_offset": clockOffset]) else { throw WatchCompanionError.unreachable }
                return endpoint
            }
            guard ["incoming", "connecting"].contains(reply["state"] as? String ?? "") else {
                throw WatchCompanionError.remote("Android not authorized voice for this call")
            }
            try await Task.sleep(for: .milliseconds(200))
        }
        throw WatchCompanionError.remote("Android is not confirmed, please check your device; will not take another channel")
    }

    private func request(_ action: String, call: WatchVoIPCall) async throws -> [String: Any] {
        guard let agent = call.agentID, !call.isOutgoing else { throw WatchCompanionError.unreachable }
        var url = URLComponents()
        url.scheme = "http"; url.host = pcm.host; url.port = Int(controlPort)
        url.path = "/api/watch/\(action)"
        guard let endpoint = url.url else { throw WatchCompanionError.unreachable }
        let tuple: [String: Any] = ["agent_id": agent, "call_id": call.callID,
            "call_uuid": call.uuid.uuidString.lowercased(), "generation": call.generation]
        let body = try JSONSerialization.data(withJSONObject: tuple, options: .sortedKeys)
        let timestamp = Int64(Date().timeIntervalSince1970 + clockOffset)
        let nonce = UUID().uuidString.lowercased()
        let digest = SHA256.hash(data: body).map { String(format: "%02x", $0) }.joined()
        let canonical = "POST\n\(url.percentEncodedPath)\n\(digest)\n\(timestamp)\n\(nonce)"
        var request = URLRequest(url: endpoint, timeoutInterval: action == "status" ? 1.8 : 3.5)
        request.httpMethod = "POST"; request.httpBody = body
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("1", forHTTPHeaderField: "X-AirSIM-VoWLAN-Version")
        request.setValue("2", forHTTPHeaderField: "X-AirSIM-Watch-Control")
        request.setValue(String(timestamp), forHTTPHeaderField: "X-AirSIM-VoWLAN-Timestamp")
        request.setValue(nonce, forHTTPHeaderField: "X-AirSIM-VoWLAN-Nonce")
        request.setValue(signature(canonical), forHTTPHeaderField: "X-AirSIM-VoWLAN-Signature")
        let (data, raw) = try await Self.session.data(for: request)
        guard data.count < 16_384, let response = raw as? HTTPURLResponse, response.url == endpoint,
              let envelope = try JSONSerialization.jsonObject(with: data) as? [String: String],
              let payload = envelope["payload"], let proof = envelope["proof"],
              proof == signature("watch-response-v2\n\(nonce)\n\(response.statusCode)\n\(payload)"),
              (200...299).contains(response.statusCode), let decoded = WatchMediaGrantPolicy.decode(payload),
              let reply = try JSONSerialization.jsonObject(with: decoded) as? [String: Any],
              reply["version"] as? Int == 2, reply["agent_id"] as? String == agent,
              reply["call_id"] as? String == call.callID,
              reply["call_uuid"] as? String == call.uuid.uuidString.lowercased(),
              (reply["generation"] as? NSNumber)?.uint64Value == call.generation else {
            throw WatchCompanionError.remote("Gateway not confirming this call or not supported Watch Secure Direct")
        }
        return reply
    }

    private func signature(_ value: String) -> String {
        Data(HMAC<SHA256>.authenticationCode(for: Data(value.utf8), using: SymmetricKey(data: pcm.secret)))
            .base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }

    private static let session = URLSession(configuration: .ephemeral, delegate: WatchDirectNoRedirect(), delegateQueue: nil)
}

private final class WatchDirectNoRedirect: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

// MARK: Watch-only reliability policies
// Watch runtime policies; the SMS wire models live in the shared payload file.
enum WatchReliabilityPolicy {
    enum IncomingDisposition { case newCall, duplicate, busy, retired }
    static func incomingDisposition(currentUUID: UUID?, incomingUUID: UUID, retired: Bool) -> IncomingDisposition {
        if currentUUID == incomingUUID { return .duplicate }
        if currentUUID != nil { return .busy }
        return retired ? .retired : .newCall
    }
    enum RingingResolution { case answeredElsewhere, ended }

    static func ringingResolution(_ state: String?) -> RingingResolution? {
        switch state {
        case "active", "held": return .answeredElsewhere
        case "ended", "failed", "disconnected": return .ended
        default: return nil
        }
    }

    static func acceptsMediaCallback(currentUUID: UUID?, callbackUUID: UUID) -> Bool {
        currentUUID == callbackUUID
    }
    static func permitsCloud(vowlanOnly: Bool, cachedPermission: Bool) -> Bool {
        !vowlanOnly && cachedPermission
    }
    static func phaseAfterMediaReady(_ phase: WatchCallPhase) -> WatchCallPhase { phase }
}

struct WatchEndDelivery: Equatable {
    let callID: String
    let uuid: UUID
    private(set) var acknowledgedAt: Date?
    private(set) var confirmedAt: Date?
    private(set) var verifying = false
    private(set) var checks = 0
    private(set) var checkReachable = false
    private(set) var verificationIssue: String?
    private(set) var failed = false
    var text: String {
        if confirmedAt != nil { return "Android Confirms End of Call" }
        if verifying {
            if let verificationIssue { return verificationIssue }
            if checks < 10 { return "Auto confirm Android hangup result" }
            return checkReachable ? "Android has not returned the end record, keep checking" : "Connection exception, auto-check hang-up after recovery"
        }
        if acknowledgedAt != nil { return "iPhone A hang-up request has been received" }
        return failed ? "Hangup request not obtained iPhone To confirm, please check the connection" : "It is moving towards iPhone Send a hang-up request"
    }
    mutating func record(callID: String, uuid: UUID, accepted: Bool, now: Date) {
        guard self.callID == callID, self.uuid == uuid, acknowledgedAt == nil else { return }
        if accepted { acknowledgedAt = now; failed = false }
        else { failed = true }
    }
    mutating func beginVerification() { verifying = true }
    mutating func useLegacyAcknowledgement() { verifying = false }
    mutating func verify(callID: String, uuid: UUID, confirmed: Bool, reachable: Bool, now: Date, issue: String? = nil) {
        guard self.callID == callID, self.uuid == uuid, verifying, confirmedAt == nil else { return }
        checks += 1; checkReachable = reachable; verificationIssue = issue
        if confirmed { confirmedAt = now; failed = false; verificationIssue = nil }
    }
    func shouldDismiss(at now: Date) -> Bool {
        if verifying { return confirmedAt.map { now.timeIntervalSince($0) >= 5 } ?? false }
        return acknowledgedAt.map { now.timeIntervalSince($0) >= 5 } ?? false
    }
}

struct WatchAnswerReadiness {
    private(set) var uuid: UUID?
    private var androidActive = false
    private var mediaReady = false
    mutating func begin(uuid: UUID?) { self.uuid = uuid; androidActive = false; mediaReady = false }
    mutating func noteAndroidActive(uuid: UUID) {
        guard self.uuid == uuid else { return }; androidActive = true
    }
    mutating func noteMediaReady(uuid: UUID) {
        guard self.uuid == uuid else { return }; mediaReady = true
    }
    func isActive(uuid: UUID) -> Bool { self.uuid == uuid && androidActive && mediaReady }
}

private enum WatchCompanionError: LocalizedError {
    case unreachable, timeout, remote(String)
    var errorDescription: String? {
        switch self {
        case .unreachable: return "iPhone Not currently communicable, please come near iPhone and open iTamas Post retry"
        case .timeout: return "iPhone Response timeout, please try again"
        case let .remote(message):
            if ["unsupported_action", "missing_action", "stale_call"].contains(message) {
                return "This is iPhone Version does not support current watch request, please use companion version"
            }
            return message
        }
    }
}
final class WatchReplyGate: @unchecked Sendable {
    private let lock = NSLock()
    private var callback: ((Result<[String: Any], Error>) -> Void)?
    init(_ callback: @escaping (Result<[String: Any], Error>) -> Void) { self.callback = callback }
    func finish(_ result: Result<[String: Any], Error>) {
        lock.lock(); let action = callback; callback = nil; lock.unlock()
        action?(result)
    }
}

struct WatchPendingDialMirrors {
    private var values: [UUID: WatchCallPayload] = [:]
    var count: Int { values.count }
    mutating func reset() { values.removeAll() }
    mutating func store(_ payload: WatchCallPayload) {
        guard payload.phase == .active, let uuid = payload.callUUID else { return }
        if let previous = values[uuid], previous.updatedAt.timeIntervalSince1970 >= payload.updatedAt.timeIntervalSince1970 { return }
        values[uuid] = payload
        if values.count > 8, let oldest = values.min(by: { $0.value.updatedAt.timeIntervalSince1970 < $1.value.updatedAt.timeIntervalSince1970 })?.key {
            values.removeValue(forKey: oldest)
        }
    }
    mutating func consume(uuid: UUID) -> WatchCallPayload? {
        let payload = values[uuid]
        reset()
        return payload
    }
}

/// Retain at most 160 ms that arrives before CallKit starts the playback engine.
/// No steady-state delay or uplink buffering is introduced.
struct WatchInitialPCMBuffer {
    private var bytes = Data()
    private var accepting = false
    static let capacity = 2_560 // 8 kHz × Int16 × 160 ms
    var count: Int { bytes.count }
    mutating func begin() { bytes.removeAll(keepingCapacity: true); accepting = true }
    mutating func append(_ pcm: Data) {
        guard accepting, pcm.count.isMultiple(of: 2) else { return }
        bytes.append(pcm)
        if bytes.count > Self.capacity { bytes.removeFirst(bytes.count - Self.capacity) }
    }
    mutating func drain() -> Data { let result = bytes; discard(); return result }
    mutating func discard() { bytes.removeAll(keepingCapacity: false); accepting = false }
}
