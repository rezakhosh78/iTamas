import CallKit
import Combine
import CryptoKit
import Foundation
import NetworkExtension
import SQLite3
import UIKit
import WidgetKit

enum AppForegroundRecoveryPolicy {
    /// Foreground return may restart discovery only while idle. An active call keeps
    /// its locked route; network recovery resumes after the call, never as a handover.
    static func shouldRestartVoWLAN(mode: iTamasConnectionMode, callActive: Bool) -> Bool {
        !callActive && ConnectionModeRuntimePolicy(mode: mode).startsVoWLAN
    }
}

enum AppRefreshPolicy {
    static func shouldRunAgentPolling(mode: iTamasConnectionMode) -> Bool { mode != .bluetooth }
    static func shouldRefreshSupplementalState(appIsActive: Bool) -> Bool { appIsActive }

    static func shouldQueryCloudStatus(
        cloudModeEnabled: Bool,
        lastAttempt: Date,
        appIsForeground: Bool,
        beforeLiveActivityCall: Bool = false
    ) -> Bool {
        guard cloudModeEnabled, appIsForeground || beforeLiveActivityCall else { return false }
        // Foreground entry explicitly re-arms this sentinel. Elapsed time alone never polls Relay.
        return lastAttempt == .distantPast
    }
}

/// Serializes first-launch permission prompts so the microphone request cannot be
/// displaced by notification or local-network authorization.
@MainActor
final class InitialPermissionCoordinator {
    private(set) var didStartDiscovery = false
    private var didRequestNotifications = false

    func requestIfNeeded(
        isForeground: () -> Bool,
        microphoneIsUndetermined: () -> Bool,
        requestMicrophone: () async -> Void,
        startDiscovery: () -> Void,
        requestNotifications: () -> Void
    ) async {
        guard isForeground() else { return }
        if microphoneIsUndetermined() { await requestMicrophone() }
        // If iOS deferred the prompt while the app was inactive, the next foreground
        // transition retries it instead of recording a request that never happened.
        guard isForeground(), !microphoneIsUndetermined() else { return }
        if !didStartDiscovery {
            didStartDiscovery = true
            startDiscovery()
        }
        if !didRequestNotifications {
            didRequestNotifications = true
            requestNotifications()
        }
    }
}

enum CallPresentationSurface: Equatable, Sendable {
    case system
    case app
}

enum CallAudioStatusPresentation {
    static func text(transport: CallTransport?, bluetoothRunning: Bool,
                     bluetoothError: String?, localAudioActive: Bool,
                     cloudState: CloudCallAudioState) -> String {
        if transport == .bluetooth {
            if bluetoothRunning { return "Bluetooth Audio Bridge link connected" }
            return bluetoothError ?? "Building a Bluetooth voice link"
        }
        switch cloudState {
        case .idle: return localAudioActive ? "Voice link is connected" : "Voice link is being established"
        case let .connecting(attempt, maximum): return "Retry Cloud Voice  \(attempt)/\(maximum)"
        case .connected: return "Cloud voice is connected"
        case let .failed(message): return message
        }
    }
}

/// Orders time-critical call work separately from coalesced metadata/push work.
@MainActor
final class CallUpdateWorkScheduler {
    private var supplementalTask: Task<Void, Never>?
    private var revision = UUID()

    func process(
        isCurrent: @escaping @MainActor () -> Bool,
        synchronizeCall: @MainActor () -> Void,
        updateAudio: @MainActor () async -> Void,
        updateSupplemental: @escaping @MainActor (@escaping @MainActor () -> Bool) async -> Void
    ) async {
        let token = revision
        guard !Task.isCancelled, isCurrent() else { return }
        synchronizeCall()
        guard !Task.isCancelled, revision == token, isCurrent() else { return }
        await updateAudio()
        guard !Task.isCancelled, revision == token, isCurrent(), supplementalTask == nil else { return }
        supplementalTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer { if revision == token { supplementalTask = nil } }
            let canApply: @MainActor () -> Bool = { [weak self] in
                !Task.isCancelled && self?.revision == token && isCurrent()
            }
            guard canApply() else { return }
            await updateSupplemental(canApply)
        }
    }

    func cancel() {
        revision = UUID()
        supplementalTask?.cancel()
        supplementalTask = nil
    }
}

enum CallPresentationPolicy {
    static func inAppCall(
        surface: CallPresentationSurface?,
        local: CallRecord?,
        remote: CallRecord?,
        pending: CallRecord? = nil
    ) -> CallRecord? {
        guard surface == .app else { return nil }
        return [local, remote, pending].compactMap { $0 }.first {
            $0.endedAt == nil && !["ending", "ended", "failed"].contains($0.state)
        }
    }

    static func shouldPresentWhenAppBecomesActive(
        managesSystemCall: Bool,
        hasLocalCall: Bool,
        hasRemoteCall: Bool
    ) -> Bool {
        managesSystemCall || hasLocalCall || hasRemoteCall
    }
}

enum CallAnswerConfirmationPolicy {
    static func shouldMarkActiveImmediately(transport: CallTransport?) -> Bool {
        transport == .vowlan
    }
}

enum CallKitEndDecision {
    enum Route: Equatable {
        case cloudReject
        case cloudEnd
        case localReject
        case localHangup
    }

    static func route(
        transport: CallTransport?,
        cloudSessionPrepared: Bool,
        hasIncomingPush: Bool,
        systemCallAnswered: Bool,
        activeIncomingRinging: Bool
    ) -> Route {
        if hasIncomingPush, !systemCallAnswered,
           transport != .vowlan {
            return .cloudReject
        }
        if transport == .cloud || cloudSessionPrepared { return .cloudEnd }
        return activeIncomingRinging || (hasIncomingPush && !systemCallAnswered)
            ? .localReject : .localHangup
    }
}

/// Authenticated local events may retire the same pushed call, not another
/// device's presentation. An active event only withdraws an unanswered call;
/// a terminal event also closes a call already answered on this iPhone.
enum PushedCallTerminationPolicy {
    enum Action: Equatable {
        case answeredElsewhere
        case ended
    }

    static func matchesBackendCall(_ event: DeviceCallEvent, call: IncomingVoIPCall) -> Bool {
        guard let agentID = call.agentID, !agentID.isEmpty, event.agentID == agentID else { return false }
        return event.callID == call.callID || event.backendCallID == call.callID
            || event.replacesCallID == call.callID
    }

    static func action(
        event: DeviceCallEvent,
        call: IncomingVoIPCall,
        state: CallLifecycleState,
        answered: Bool,
        systemAnswered: Bool
    ) -> Action? {
        guard state.representsCall, matchesBackendCall(event, call: call) else { return nil }
        // Backend generations are scoped to their transport, not Relay's counter.
        // DeviceCallRegistry validates them before this presentation policy runs.
        if event.state.isTerminal { return .ended }
        guard event.state == .active, !answered, !systemAnswered, state != .active else { return nil }
        return .answeredElsewhere
    }
}

enum LocalCallControlTarget {
    static func select<Service>(
        locked: Service?,
        observed: (callID: String, service: Service)?,
        fallback: Service?,
        targetCallID: String?
    ) -> Service? {
        if let locked { return locked }
        guard let targetCallID, !targetCallID.isEmpty else { return nil }
        if let observed {
            return observed.callID == targetCallID ? observed.service : nil
        }
        return fallback
    }
}

enum CallAnswerCompletionCoordinator {
    @MainActor
    static func complete(
        transport: CallTransport?,
        confirmActive: () -> Void,
        startAudio: () async -> Void
    ) async {
        guard CallAnswerConfirmationPolicy.shouldMarkActiveImmediately(
            transport: transport
        ) else { return }
        confirmActive()
        await startAudio()
    }
}

enum AgentEventPollingPolicy {
    static func timeout(hasActiveCall: Bool) -> TimeInterval {
        hasActiveCall ? 3 : 15
    }

    static func shouldFetchSMS(pending: Int, eventRevision: UInt64, observedSMSRevision: UInt64) -> Bool {
        // An earlier fetch or local save may have failed after this revision was observed.
        // The Agent's unacknowledged queue is authoritative, including after a restart.
        pending > 0
    }
}

protocol AgentSMSInboxServicing: Sendable {
    func messages() async throws -> [SMSMessage]
}

extension iTamasAPI: AgentSMSInboxServicing {}

enum AgentSMSInboxFetch {
    static func fetch<Service: AgentSMSInboxServicing>(
        reportingAgent: Service?, discoveredAgent: Service
    ) async throws -> (agent: Service, messages: [SMSMessage]) {
        let agent = reportingAgent ?? discoveredAgent
        return (agent, try await agent.messages())
    }
}

protocol LegacyAgentPolling: Sendable {
    func callStatus() async throws -> CallStatus
    func smsStatus() async throws -> SMSStatus
}

extension iTamasAPI: LegacyAgentPolling {}

struct LegacyAgentPollResult: Sendable {
    let call: CallStatus
    let smsChanged: Bool
}

enum LegacyAgentPoller {
    static func next(_ api: some LegacyAgentPolling) async throws -> LegacyAgentPollResult {
        let call = try await api.callStatus()
        // Legacy SMS status can stall independently of call events. Deliver a
        // live/terminal call immediately; inbox refresh remains supplemental.
        if call.active != nil || call.history?.contains(where: { $0.isTerminal }) == true {
            return LegacyAgentPollResult(call: call, smsChanged: true)
        }
        let sms = try? await api.smsStatus()
        // Older Agents may not expose /api/sms/status. In that case, fetch the
        // inbox directly instead of silently missing messages.
        return LegacyAgentPollResult(call: call, smsChanged: sms.map { ($0.count ?? 0) > 0 } ?? true)
    }
}

enum AgentEventCursor {
    /// Impossible to be produced by a normal counter for requiring Agent to immediately return the current snapshot when first connecting.
    static let initial = UInt64.max

    static func advanced(from _: UInt64, to incoming: UInt64) -> UInt64 {
        // After the Agent restarts, revision returns to 0 and cannot use max, otherwise it will continue to immediately return to form idling.
        incoming
    }
}

enum ModuleConnectivityPolicy {
    static let offlineFailureThreshold = 3
    static let callTransitionGraceInterval: TimeInterval = 8

    static func shouldConfirmOffline(
        consecutiveFailures: Int,
        now: Date,
        protectedUntil: Date
    ) -> Bool {
        consecutiveFailures >= offlineFailureThreshold && now.timeIntervalSinceReferenceDate >= protectedUntil.timeIntervalSinceReferenceDate
    }

    static func shouldMarkOffline(
        consecutiveFailures: Int,
        healthRequestSucceeded: Bool,
        now: Date,
        protectedUntil: Date
    ) -> Bool {
        shouldConfirmOffline(
            consecutiveFailures: consecutiveFailures,
            now: now,
            protectedUntil: protectedUntil
        ) && !healthRequestSucceeded
    }
}

/// Main Status Center for Mobile App: Front Desk Poll Module Agent and drive five main pages.
@MainActor
final class AppModel: ObservableObject {
    @Published var activeCall: CallRecord?
    @Published var callHistory: [CallRecord] = [] { didSet {
        latestBridgeMissed = callHistory.lazy.filter { $0.missed && $0.importedFromAndroid != true }.map { $0.endedAt ?? $0.updatedAt }.max()
        refreshHistoryAttention()
        incomingNotifier.reconcileHistory(callHistory.filter { $0.importedFromAndroid != true },
            previous: oldValue.filter { $0.importedFromAndroid != true },
            callerName: { contacts.displayName(for: $0) })
    } }
    @Published var messages: [SMSMessage] = [] { didSet {
        refreshHistoryAttention()
        consumePendingNotificationReads()
    } }
    private var latestUnreadIslandSMS: SMSMessage?
    private var islandAttentionRefreshTask: Task<Void, Never>?
    private var latestBridgeMissed: Date?
    /// Unread non-spam message IDs (used for Home Screen badge, Messages tab badge, Dynamic Island, Widget).
    @Published private(set) var unreadMessageIDs: Set<String> = []
    /// All unread message IDs including Spam (used inside the Spam folder only).
    @Published private(set) var allUnreadMessageIDs: Set<String> = []
    @Published private(set) var unseenMissedCallIDs: Set<String> = []
    @Published private(set) var historyTransferKind: String?
    @Published private(set) var historyTransferProgress: Double = 0
    @Published private(set) var historyTransferStatus: [String: String] = [:]
    private var historyTransferTask: Task<Void, Never>?
    @Published var numberInput = ""
    @Published var ussdResponseMessage: String?
    @Published var ussdInteractive = false
    private var ussdSessionActive = false
    @Published var ussdBusy = false
    @Published var isOnline = false
    @Published private(set) var isReconnecting = false
    @Published var connectionMessage: String?
    @Published var isBusy = false
    @Published var isMuted = false
    @Published var isRecording = false
    @Published var errorMessage: String?
    @Published private(set) var modemStatus: ModemStatus?
    @Published private(set) var agentVersion: String?
    @Published private(set) var connectionSummary: ModuleConnectionSummary = .offline
    @Published private(set) var cloudAgentStatus: CloudAgentStatus?
    @Published private(set) var cloudAgentDirectory: CloudAgentStatus?
    @Published private(set) var cloudStatusError: String?
    @Published private(set) var remoteCall: CallRecord?
    @Published private(set) var pendingOutgoingCall: CallRecord?
    @Published private(set) var callPresentationSurface: CallPresentationSurface?
    @Published private(set) var cloudCallAudioState: CloudCallAudioState = .idle
    @Published private(set) var callLifecycleSnapshot: CallLifecycleSnapshot = .idle
    private var outgoingAttemptID = UUID()
    private var outgoingIntentGate = OutgoingDialIntentGate()
    private var dialSubmissionInFlight = false
    private var directDialIntentID: UUID?
    private var localEndUUID: UUID?
    private var locallyEndedCallKeys: Set<DeviceCallKey> = []
    private var locallyEndedCallIDs: Set<String> = []
    private var coldLaunchGraceUntil: Date = .distantPast
    private var endFeedback = OutgoingEndFeedbackPolicy()
    @Published var callEndNotice: String?
    @Published var callEndNoticeIsRejection = false
    @Published var callEndNoticeIsLocal = false
    @Published private(set) var callEndFeedbackRevision: UInt64 = 0
    private var connectedEndFeedbackUUIDs: Set<UUID> = []
    private var disconnectCueTask: Task<Void, Never>?
    private var disconnectCueID: UUID?
    private var deferredCallKitEnd: (uuid: UUID, reason: CXCallEndedReason)?
    private var carrierEarlyMediaEnabled = CarrierRingbackPreference.isEnabled()
    @Published private(set) var carrierEarlyMediaNotice: String?
    @Published private(set) var isFindingAndroidPhone = false
    private var findPhoneResetTask: Task<Void, Never>?
    private var oneTimeCallSIMOverride: (agentID: String, slotID: String, expiresAt: Date)?
    private var earlyMediaTask: Task<Void, Never>?
    private var earlyMediaAttempted = Set<UUID>()
    @Published private var cachedHotspotSSIDs: [String: String] = [:]
    private var hotspotSSIDFetchInFlight = Set<String>()

    let contacts: ContactStore
    let audio: AudioSessionController
    let callKit: CallKitController
    let backgroundStandby = BackgroundStandbyController()
    let vowlan = VoWLANController()
    let vobleHub: VoBLEDeviceHub
    let remoteRelay = RemoteRelayController()
    private var remoteRelayCallUUID: UUID?
    private var recentIncomingSMSKeys: [String] = []
    var voble: VoBLECentralController { vobleHub.selected.central }
    private(set) lazy var localDevices = LocalDeviceDirectory(bluetoothReady: { [weak self] id in
        self?.vobleHub.session(for: id) != nil
    })
    private var localDirectoryRefresh: Task<Void, Never>?
    private var localDirectoryRefreshPending = false
    @Published private(set) var pairedDeviceRecords = PairedAndroidDeviceStore.records()
    let incomingNotifier = IncomingCallNotifier.shared
    let incomingSMSNotifier = IncomingSMSNotifier()
    let liveActivity = LiveActivityController()
    private var liveActivityAgentPage = 0
    private var bleOfflineLiveActivityTask: Task<Void, Never>?
    private var confirmedBLELoss: UUID?

    private let historyStore: LocalHistoryStore
    private let pairedDeviceDefaults: UserDefaults
    private lazy var vobleMode = VoBLEModeController(bluetooth: vobleHub)
    private var ownedBLESession: VoBLEDeviceSession {
        if let agent = deviceCalls.active?.agentID ?? presentedDeviceCall?.agentID,
           let value = vobleHub.retainedBundle(for: agent) { return value }
        return vobleHub.selected
    }
    private var vobleAudio: VoBLEAudioEngine { ownedBLESession.audio }
    private var vobleMedia: VoBLEGATTMediaTransport { ownedBLESession.media }
    private var vobleCalls: VoBLECallCoordinator { ownedBLESession.calls }
    private var cancellables: Set<AnyCancellable> = []
    private var lastWidgetSnapshot: iTamasWidgetSnapshot?
    private var lastWidgetReloadAt = Date.distantPast
    private var widgetSnapshotTask: Task<Void, Never>?
    private var lastSyncedAirplaneCC: Bool?
    private var lastSyncedHotspotCC: Bool?
    private var lastSyncedMobileDataSignature: String?
    private var lastKnownMobileData: Bool?
    private var controlAgentID: String?
    private var lastControlRepair = Date.distantPast
    private var controlRecheck: Task<Void, Never>?
    private var pendingControlKinds = Set<String>()

    private var pollingTask: Task<Void, Never>?
    private let callUpdateWork = CallUpdateWorkScheduler()
    private var moduleMetadataTask: Task<Void, Never>?
    private var activeOperationCount = 0
    private let localAudioStartup = LocalCallAudioStartupCoordinator()
    private var currentCallTransport: CallTransport?
    private var lockedCallTransport: LockedCallTransport?
    private var currentLocalAPI: iTamasAPI?
    private var currentPCMRoute: PCMRoute?
    private var lastSuccessfulLocalAPI: iTamasAPI?
    private var observedCallLocalAPI: (callID: String, service: iTamasAPI)?
    private var callLifecycleStore = CallLifecycleStore()
    @Published private(set) var callConnectedAt: Date?
    let deviceCallContext = DeviceCallContext()
    private let deviceBackendOverride: ((String, CallTransport) -> (any DeviceCallBackend)?)?
    var deviceCalls: DeviceCallRegistry {
        get { deviceCallContext.registry }
        set { deviceCallContext.registry = newValue }
    }
    private(set) lazy var deviceCallRouter: DeviceCallActionRouter = {
        let router = DeviceCallActionRouter(context: deviceCallContext) { [weak self] id, transport in
            guard let self else { return nil }
            if let override = self.deviceBackendOverride { return override(id, transport) }
            if transport == .vowlan, self.localDevices.metadata(for: id)?.canonicalCallIDs == true,
               let api = self.localDevices.api(for: id) {
                return WLANDeviceCallBackend(api: api, epoch: self.localDevices.transportEpoch(for: id), agentID: id)
            }
            if transport == .bluetooth, let session = self.vobleHub.bundle(for: id) {
                return BLEDeviceCallBackend(session: session)
            }
            return nil
        }
        router.onActivate = { [weak self] route in self?.activateOwnedRoute(route) }
        router.onFinish = { [weak self] key, authoritative in
            guard let self, self.presentedDeviceCall == key else { return }
            self.presentOwnedCall(key, state: .ended, source: authoritative ? .agent : .app)
        }
        router.onAnswerFailed = { [weak self] key in self?.restoreRingingAfterAnswerFailure(key) }
        router.onTerminationSettled = { [weak self] in self?.releaseInactiveLocalTransports() }
        return router
    }()
    private var presentedDeviceCall: DeviceCallKey?
    // Retain the backend identity through a local CallKit end (.ending), so
    // a later authoritative terminal event still closes the original lifecycle.
    private var pushedCallIdentity: IncomingVoIPCall?
    private var answerSnapshot: CallLifecycleSnapshot?
    private var callAnswerInFlight = false
    /// A non-terminal local call is currently presented (ringing or owned).
    var ownsLocalCallPresentation: Bool {
        presentedDeviceCall.flatMap { deviceCallRouter.route(for: $0) } != nil
    }
    /// A cloud call owns the primary lifecycle (ringing/connecting/active).
    var cloudCallOwnsPrimaryPresentation: Bool {
        callLifecycleSnapshot.state.representsCall
            && (currentCallTransport == .cloud || callLifecycleSnapshot.source == .relay)
    }
    private var ownedWLANLossTask: Task<Void, Never>?
    private var ownedWLANEpoch: UInt64?
    private var ownedRecords: [DeviceCallKey: CallRecord] = [:]
    // A local ringing surface can end while the carrier call continues on Watch.
    // Retain its exact presentation until the matching backend terminal arrives.
    private var observedWatchCalls: [DeviceCallKey: (id: String, uuid: UUID)] = [:]
    private var ownedHistoryFinished = Set<DeviceCallKey>()
    @Published var focusedOtherDeviceCall: OtherDeviceCallReminder?
    private lazy var otherCallReminders: OtherDeviceCallReminderController = {
        let controller = OtherDeviceCallReminderController(lookup: { [weak self] key in self?.lookupOtherCall(key) })
        controller.objectWillChange.sink { [weak self] _ in self?.notifyObjectWillChangeOnMain() }.store(in: &cancellables)
        controller.onNewReminder = { _ in
            if UIApplication.shared.applicationState == .active { UINotificationFeedbackGenerator().notificationOccurred(.warning) }
        }
        return controller
    }()
    var otherDeviceCallReminders: [OtherDeviceCallReminder] { otherCallReminders.reminders }
    private var pushResolutionJobs: [DeviceCallKey: Task<Void, Never>] = [:]
    private var pushResolutionAttempts: [DeviceCallKey: UUID] = [:]

    // A cloud UUID and Telecom ID are separate namespaces. Resolve their signed
    // association before classifying an unowned LAN event as another call.
    private func resolvePendingPushedCall(_ key: DeviceCallKey, event: DeviceCallEvent) {
        if event.transport == .bluetooth,
           ConnectionModePreference.selected() == .bluetooth,
           let push = pushedCallIdentity ?? callKit.currentIncomingPush,
           reconcileBluetoothPush(push) != nil { return }
        guard ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected()).startsVoWLAN,
              event.state == .ringing, event.transport == .vowlan,
              let push = pushedCallIdentity ?? callKit.currentIncomingPush,
              push.agentID == key.agentID, callLifecycleSnapshot.callUUID == push.uuid,
              callLifecycleSnapshot.state == .ringing,
              pushResolutionAttempts[key] != push.uuid,
              let api = localDevices.api(for: key.agentID) else { return }
        pushResolutionAttempts[key] = push.uuid
        pushResolutionJobs[key] = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.pushResolutionAttempts[key] == push.uuid { self.pushResolutionJobs.removeValue(forKey: key) }
                self.otherCallReminders.consume([])
            }
            do {
                let status = try await api.resolvePushedCall(push)
                guard !Task.isCancelled, self.localDevices.api(for: key.agentID)?.route == api.route else { return }
                _ = self.reconcileResolvedPushedCall(push, status: status, key: key, api: api)
            } catch {
                // One bounded resolution per session; a mismatch leaves genuine
                // call waiting available, without affecting the CallKit answer.
                self.traceTerminalProcessing("push_identity_unresolved", fields: [
                    "device_id": key.agentID, "call_id": event.callID,
                    "call_uuid": push.uuid.uuidString,
                    "failure_reason": String(describing: type(of: error))])
            }
        }
    }

    /// BLE generations are independent of Relay generations. Only an authenticated
    /// device and its exact Telecom ID can join a pushed CallKit presentation.
    private func reconcileBluetoothPush(_ push: IncomingVoIPCall) -> LockedDeviceCallRoute? {
        guard let agent = push.agentID, let bundle = vobleHub.bundle(for: agent),
              let identity = bundle.calls.currentIdentity,
              let key = deviceCalls.key(agentID: agent, callID: identity.callID),
              let event = deviceCalls.latestEvent(for: key),
              BluetoothIncomingCallPolicy.matches(push: push, event: event,
                  authenticatedAgent: bundle.central.authenticatedIdentity,
                  callID: identity.callID, generation: identity.generation,
                  epoch: bundle.central.transportEpoch),
              callLifecycleSnapshot.callUUID == push.uuid,
              callLifecycleSnapshot.callID == push.callID,
              callLifecycleSnapshot.generation == push.generation,
              callLifecycleSnapshot.state == .ringing else { return nil }
        do {
            let route = try deviceCallRouter.adoptIncoming(event, systemUUID: push.uuid,
                service: BLEDeviceCallBackend(session: bundle),
                presentationCallID: push.callID, presentationGeneration: push.generation)
            presentedDeviceCall = route.key
            _ = presentOwnedCall(route.key, state: .ringing)
            return route
        } catch { return nil }
    }

    @Published private(set) var bluetoothIncomingRecoveryPending = false

    private func answerBluetoothPush(_ push: IncomingVoIPCall, origin: CallAnswerOrigin,
                                     isCurrent: () -> Bool) async throws {
        guard let agent = push.agentID, !agent.isEmpty else { throw CallKitBridgeError.bluetoothUnavailable }
        if vobleHub.bundle(for: agent) == nil { vobleHub.ensureConnected(agentID: agent) }
        bluetoothIncomingRecoveryPending = true
        let recoveryStarted = ProcessInfo.processInfo.systemUptime
        traceTerminalProcessing("bluetooth_answer_recovery_started", fields: ["budget_seconds": "35"])
        var refreshedEpoch: UInt64?
        var refreshTask: Task<Void, Never>?
        defer {
            refreshTask?.cancel()
            bluetoothIncomingRecoveryPending = false
            traceTerminalProcessing("bluetooth_answer_recovery_finished", fields: [
                "elapsed_ms": String(Int((ProcessInfo.processInfo.systemUptime - recoveryStarted) * 1000))])
        }
        let route = try await BluetoothIncomingRecovery.wait(isCurrent: {
            if let key = self.deviceCalls.key(agentID: agent, callID: push.callID),
               let event = self.deviceCalls.latestEvent(for: key),
               event.state.isTerminal || event.state == .ending { return false }
            return isCurrent() && self.localEndUUID != push.uuid
                && self.callKit.currentSystemCallUUID == push.uuid
                && (push.expiresAt.map { $0 > Date() } ?? true)
        }, resolve: {
            // An authenticated event may already have bound this presentation
            // while the reconnect was suspended. Reuse that exact locked route.
            if let route = self.deviceCallRouter.route(for: push.uuid),
               route.key.agentID == agent, route.key.callID == push.callID,
               route.transport == .bluetooth,
               self.deviceCalls.latestEvent(for: route.key)?.state == .ringing {
                return route
            }
            return self.reconcileBluetoothPush(push)
        }, refresh: {
            guard let bundle = self.vobleHub.bundle(for: agent),
                  refreshedEpoch != bundle.central.transportEpoch else { return }
            refreshedEpoch = bundle.central.transportEpoch
            refreshTask?.cancel()
            // Snapshot requests must not block the deadline/cancellation check.
            // A new authenticated epoch needs its own snapshot after reconnect.
            refreshTask = Task { @MainActor in
                await bundle.central.refreshDeviceInformation(preserveCachedUntilResponse: true)
            }
        })
        guard let route else { throw CallKitBridgeError.bluetoothUnavailable }
        guard isCurrent(), localEndUUID != push.uuid else { throw CancellationError() }
        try await answerOwnedCall(route.key, source: origin == .system ? "callkit" : "app")
    }

    @discardableResult
    func reconcileResolvedPushedCall(_ push: IncomingVoIPCall, status: CallStatus,
                                    key: DeviceCallKey, api: iTamasAPI) -> Bool {
        guard push.agentID == key.agentID, callLifecycleSnapshot.callUUID == push.uuid,
              callLifecycleSnapshot.callID == push.callID, callLifecycleSnapshot.generation == push.generation,
              callLifecycleSnapshot.state == .ringing, deviceCalls.active == nil,
              status.lastPollError.isEmpty, let call = status.active, !call.isTerminal,
              ["incoming", "waiting"].contains(call.state),
              let event = deviceCalls.latestEvent(for: key), event.state == .ringing,
              event.transport == .vowlan,
              [call.id, call.androidID].compactMap({ $0 }).contains(event.callID),
              event.backendCallID == nil || event.backendCallID == call.id else { return false }
        do {
            let route = try deviceCallRouter.adoptIncoming(event, systemUUID: push.uuid,
                service: WLANDeviceCallBackend(api: api, epoch: event.transportEpoch, agentID: key.agentID),
                presentationCallID: push.callID, presentationGeneration: push.generation)
            presentedDeviceCall = route.key
            let applied = presentOwnedCall(route.key, state: .ringing)
            traceTerminalProcessing("push_identity_bound", fields: ["device_id": key.agentID,
                "call_id": event.callID, "call_uuid": push.uuid.uuidString,
                "generation": String(push.generation), "status_revision": String(status.revision ?? 0)])
            return applied
        } catch { return false }
    }

    private func lookupOtherCall(_ key: DeviceCallKey) -> OtherDeviceCallReminder? {
        guard pushResolutionJobs[key] == nil, key != presentedDeviceCall, key != deviceCalls.active,
              let event = deviceCalls.latestEvent(for: key), event.state == .ringing else { return nil }
        // A PushKit presentation may precede directory ownership. Match the
        // authenticated device AND exact canonical/backend ID, never the number.
        if let pushed = pushedCallIdentity ?? callKit.currentIncomingPush,
           pushed.agentID == key.agentID, callLifecycleSnapshot.callUUID == pushed.uuid,
           callLifecycleSnapshot.state.representsCall,
           pushed.callID == event.callID || pushed.callID == event.backendCallID { return nil }
        let name = pairedAndroidAgents.first { $0.id == key.agentID }?.deviceName ?? "Android Phone"
        return .init(key: key, deviceName: name, number: event.number, stillRinging: true)
    }
    @discardableResult
    func openOtherDeviceCallNotification(_ info: [AnyHashable: Any]) -> Bool {
        guard let key = OtherDeviceCallReminder.key(from: info), let current = lookupOtherCall(key) else { return false }
        focusedOtherDeviceCall = current
        return true
    }
    func answerOtherDeviceCall(_ key: DeviceCallKey) async throws {
        guard deviceCalls.active == nil, deviceCallContext.admissionReservation == nil,
              !cloudCallOwnsPrimaryPresentation else { throw DeviceCallRoutingError.busy }
        guard lookupOtherCall(key) != nil else { throw DeviceCallRoutingError.stale }
        if let previous = presentedDeviceCall, previous != key {
            // End only the iPhone presentation, not the other Android's ringing call.
            if let old = deviceCallRouter.route(for: previous) {
                callKit.withdrawLocalPresentation(uuid: old.systemUUID)
                if let id = callLifecycleSnapshot.callID {
                    _ = applyCallLifecycle(.init(callID: id, callUUID: old.systemUUID,
                        generation: previous.generation, state: .ended, source: .app,
                        timestamp: Date(), traceID: nil, failure: nil))
                }
            }
            presentedDeviceCall = nil; remoteCall = nil
        }
        try deviceCallRouter.renewIdlePresentation(for: key)
        try await answerOwnedCall(key, source: "other_device")
        focusedOtherDeviceCall = nil
        otherCallReminders.consume([])
    }

    @discardableResult
    func receiveDeviceCallEvent(_ event: DeviceCallEvent,
                                presentation: CallLifecycleEvent? = nil) -> [DeviceCallEffect] {
        if let key = deviceCalls.key(agentID: event.agentID, callID: event.callID),
           deviceCallRouter.route(for: key) != nil {
            return receiveOwnedCallEvent(event)
        }
        let effects = deviceCalls.apply(event)
        guard let key = deviceCalls.key(agentID: event.agentID, callID: event.callID) else { return effects }
        if finishPushedCallIfNeeded(event, key: key) { return effects }
        // Explicit cloud mode must not turn an Android LAN discovery event into
        // an in-app ringing page. That page has no cloud media URL and its answer
        // falls back to VoWLAN, producing a misleading timeout. Cloud calls enter
        // through PushKit/CallKit or an already prepared cloud session.
        if ConnectionModePreference.selected() == .cloud, event.transport != .cloud {
            return effects
        }
        if presentedDeviceCall == nil, event.state.representsCall { presentedDeviceCall = key }
        if let presentation, deviceCallCanPresent(key),
           deviceCalls.latestEvent(for: key)?.state == event.state,
           deviceCalls.latestEvent(for: key)?.callID == event.callID {
            _ = applyCallLifecycle(presentation, replacingProvisionalCallID: event.replacesCallID)
        }
        if event.state.isTerminal, presentedDeviceCall == key { presentedDeviceCall = nil }
        return effects
    }

    @discardableResult
    func activateDeviceCall(_ key: DeviceCallKey) -> Bool {
        guard deviceCalls.activate(key) else { return false }
        presentedDeviceCall = key
        return true
    }

    private func deviceCallCanPresent(_ key: DeviceCallKey) -> Bool {
        if let owner = deviceCalls.active { return owner == key }
        return presentedDeviceCall == key
    }

    private func activateOwnedRoute(_ route: LockedDeviceCallRoute) {
        presentedDeviceCall = route.key
        currentCallTransport = route.transport
        lockedCallTransport = LockedCallTransport(transport: route.transport, generation: route.presentationGeneration ?? route.key.generation)
        if route.transport == .vowlan, let service = localDevices.api(for: route.key.agentID) {
            ownedWLANEpoch = localDevices.transportEpoch(for: route.key.agentID)
            currentLocalAPI = service
            currentPCMRoute = Self.pcmRoute(for: service.route)
        }
        presentOwnedCall(route.key, state: .connecting)
    }

    /// All local event subscriptions (including unselected phones) enter here.
    /// UI identity is scoped; backend/Telecom IDs remain exclusively in Router.
    @discardableResult
    func receiveOwnedCallEvent(_ event: DeviceCallEvent) -> [DeviceCallEffect] {
        var effects = deviceCallRouter.ingest(event, mode: ConnectionModePreference.selected())
        if event.state.isTerminal {
            let key = deviceCalls.key(agentID: event.agentID, callID: event.callID)
            traceTerminalProcessing("router_terminal", fields: [
                "known_identity": String(key != nil),
                "registry_terminal": String(key.flatMap { deviceCalls.latestEvent(for: $0)?.state.isTerminal } ?? false),
                "lifecycle_terminal": String(callLifecycleSnapshot.state.isTerminal),
                "matches_presentation": String(key != nil && key == presentedDeviceCall),
                "transport_epoch": String(event.transportEpoch),
                "end_source": "android_gateway", "device_id": event.agentID,
                "call_id": event.callID, "call_uuid": key.flatMap { deviceCallRouter.route(for: $0)?.systemUUID.uuidString } ?? "none"
            ])
        }
        defer {
            otherCallReminders.consume(effects)
            if let focus = focusedOtherDeviceCall, lookupOtherCall(focus.key) == nil { focusedOtherDeviceCall = nil }
        }
        guard let key = deviceCalls.key(agentID: event.agentID, callID: event.callID),
              let latest = deviceCalls.latestEvent(for: key) else { return effects }
        let previousRecord = ownedRecords[key]
        resolvePendingPushedCall(key, event: latest)
        // A prior VoBLE session can leave the registry's active owner behind
        // after iOS has already cleared its CallKit presentation. Release only
        // that orphaned reservation so the next real incoming call is reported
        // to CallKit instead of being downgraded to an "Other Android Caller" alert.
        if latest.state == .ringing, let oldOwner = deviceCalls.active, oldOwner != key,
           !ownsLocalCallPresentation, !cloudCallOwnsPrimaryPresentation,
           callKit.currentSystemCallUUID == nil, !callLifecycleSnapshot.state.representsCall {
            deviceCalls.deactivate(oldOwner)
            effects.removeAll { effect in
                if case .remind(let remindedKey) = effect { return remindedKey == key }
                return false
            }
            effects.append(.present(key))
            traceTerminalProcessing("orphaned_call_owner_released", fields: [
                "device_id": event.agentID, "call_id": event.callID,
                "transport": String(describing: event.transport)
            ])
        }
        if effects.contains(.ended(key)) || latest.state.isTerminal {
            persistOwnedTerminal(key, event: latest, previous: previousRecord)
            if let observed = observedWatchCalls.removeValue(forKey: key) {
                WatchCallCoordinator.shared.publish(callID: observed.id, callUUID: observed.uuid,
                    phase: .ended, number: latest.number, callerName: nil)
            }
        } else if !latest.state.isTerminal {
            ownedRecords[key] = CallRecord(id: latest.callID, index: 0, direction: latest.direction,
                state: latest.state.callRecordState, number: latest.number,
                startedAt: previousRecord?.startedAt ?? Date(), updatedAt: Date(), endedAt: nil, missed: false,
                connectedAt: previousRecord?.connectedAt ?? (latest.state == .active ? Date() : nil),
                slotIndex: latest.slotIndex ?? previousRecord?.slotIndex, slotID: previousRecord?.slotID)
        }
        if finishPushedCallIfNeeded(event, key: key) { return effects }
        // A rejected/duplicate snapshot is not a new presentation transition.
        // In particular, a stale terminal must not republish the current .active.
        guard !effects.isEmpty else { return effects }
        if latest.state.isTerminal {
            if presentedDeviceCall == key { presentOwnedCall(key, state: latest.state) }
            return effects
        }
        if deviceCallContext.admissionReservation != nil, deviceCalls.active == nil { return effects }
        // A cloud call already owns the primary presentation. A local ringing
        // call on another transport must stay a reminder instead of taking
        // presentedDeviceCall or touching the authoritative lifecycle store.
        if latest.state == .ringing, cloudCallOwnsPrimaryPresentation {
            return effects
        }
        if latest.state == .active, deviceCalls.active != key, presentedDeviceCall == key {
            // Android itself answered. Retire this iPhone's ringing surface,
            // without acquiring PCM or ending the Android conversation.
            if let route = deviceCallRouter.route(for: key) {
                observeWatchCall(key, id: localPresentationID(key), uuid: route.systemUUID)
                callKit.withdrawLocalPresentation(uuid: route.systemUUID, reason: .answeredElsewhere)
                _ = applyCallLifecycle(.init(callID: localPresentationID(key), callUUID: route.systemUUID,
                    generation: route.presentationGeneration ?? key.generation, state: .ended, source: .agent, timestamp: Date(), traceID: nil, failure: nil), watchPhaseOverride: .active)
            }
            remoteCall = nil; presentedDeviceCall = nil
            updateOwnedPrimaryAlerts(nil)
            refreshVoBLELiveActivity()
            return effects
        }
        // An unsolicited Android-local active call never acquires remote media.
        guard deviceCalls.active == key || latest.state == .ringing else { return effects }
        guard deviceCalls.active == key || presentedDeviceCall == nil || presentedDeviceCall == key else { return effects }
        guard deviceCalls.active == nil || deviceCalls.active == key else { return effects }
        let wasPresented = presentedDeviceCall == key
        presentedDeviceCall = key
        if !presentOwnedCall(key, state: latest.state), !wasPresented {
            presentedDeviceCall = nil
        }
        return effects
    }

    private func observeWatchCall(_ key: DeviceCallKey, id: String, uuid: UUID) {
        if observedWatchCalls.count >= 128 { observedWatchCalls.removeAll() }
        observedWatchCalls[key] = (id, uuid)
    }

    private func localPresentationID(_ key: DeviceCallKey) -> String {
        if let id = deviceCallRouter.route(for: key)?.presentationCallID { return id }
        return "local:\(Data(key.agentID.utf8).base64EncodedString()):\(key.generation):\(deviceCallRouter.route(for: key)?.systemUUID.uuidString ?? "")"
    }

    /// Preserve the pushed UUID, backend ID and generation. A local registry
    /// key has its own serial and must never replace that primary identity.
    @discardableResult
    private func finishPushedCallIfNeeded(_ event: DeviceCallEvent, key: DeviceCallKey) -> Bool {
        let session = IPhoneCloudCallSession.shared
        guard let call = pushedCallIdentity ?? session.call,
              callLifecycleSnapshot.callID == call.callID,
              callLifecycleSnapshot.callUUID == call.uuid,
              callLifecycleSnapshot.generation == call.generation,
              callKit.currentSystemCallUUID == nil || callKit.currentSystemCallUUID == call.uuid,
              !ownsLocalCallPresentation,
              deviceCalls.active == nil || deviceCalls.active == key,
              deviceCallContext.media.owner == nil || deviceCallContext.media.owner == key,
              let latest = deviceCalls.latestEvent(for: key),
              latest.callID == event.callID, latest.state == event.state,
              latest.transport == event.transport, latest.transportEpoch == event.transportEpoch,
              latest.backendGeneration == event.backendGeneration,
              let action = PushedCallTerminationPolicy.action(
                event: event, call: call, state: callLifecycleSnapshot.state,
                answered: session.answered, systemAnswered: callKit.currentCallIsAnswered
              ) else { return false }

        // Invalidate queued answer/audio work before closing media or invoking
        // CallKit's synchronous callback. No backend hangup is sent here.
        let state: CallLifecycleState = event.state.isTerminal ? event.state : .ended
        if action == .answeredElsewhere { observeWatchCall(key, id: call.callID, uuid: call.uuid) }
        guard applyCallLifecycle(.init(
            callID: call.callID, callUUID: call.uuid, generation: call.generation,
            state: state, source: .agent, timestamp: Date(), traceID: nil,
            failure: state == .failed ? "Agent reports call failure" : nil
        ), watchPhaseOverride: action == .answeredElsewhere ? .active : nil) else { return false }
        beginCallTransitionProtection()
        if audio.active || audio.sessionOwner != nil { audio.deactivate() }
        if session.call?.uuid == call.uuid { session.stop() }
        if action == .ended { deviceCallRouter.finished(key) }
        if callKit.currentSystemCallUUID == call.uuid {
            callKit.reportCurrentCallEnded(reason: action == .answeredElsewhere ? .answeredElsewhere
                : (state == .failed ? .failed : .remoteEnded))
        }
        presentedDeviceCall = nil
        remoteCall = nil
        activeCall = nil
        pendingOutgoingCall = nil
        callPresentationSurface = nil
        updateOwnedPrimaryAlerts(nil)
        clearLockedTransport()
        backgroundStandby.resumeAfterCall()
        return true
    }
    func ownedWatchTarget(uuid: UUID, agentID: String?, presentationID: String? = nil)
        -> (route: LockedDeviceCallRoute, api: iTamasAPI, backendID: String)? {
        guard let target = deviceCallRouter.wlanTarget(for: uuid, agentID: agentID),
              presentationID == nil || presentationID == localPresentationID(target.route.key)
                || presentationID == target.backendID
                || presentationID == deviceCalls.latestEvent(for: target.route.key)?.callID else { return nil }
        return target
    }
    func matchesOwnedCallReference(uuid: UUID, presentationID: String) -> Bool {
        guard let route = deviceCallRouter.retainedRoute(for: uuid) else { return false }
        return presentationID == localPresentationID(route.key)
            || deviceCalls.latestEvent(for: route.key)?.callID == presentationID
    }
    func watchCanonicalCallID(uuid: UUID, agentID: String?) -> String? {
        guard let route = deviceCallRouter.retainedRoute(for: uuid), route.key.agentID == agentID else { return nil }
        return deviceCalls.latestEvent(for: route.key)?.callID
    }

    func resumeAfterWatchHandoffFailure(uuid: UUID) async {
        guard callLifecycleSnapshot.callUUID == uuid else { return }
        await startCallAudioIfReady()
    }

    static func pcmRouteForWatch(_ route: LocalAgentRoute) -> PCMRoute { pcmRoute(for: route) }
    func ownedCallUUID(for presentationID: String?) -> UUID? {
        guard let key = presentedDeviceCall, presentationID == localPresentationID(key) else { return nil }
        return deviceCallRouter.route(for: key)?.systemUUID
    }
    func beginOwnedWatchDial(number: String, requestID: UUID, bound: String?) async throws
        -> (route: LockedDeviceCallRoute, api: iTamasAPI, backendID: String, presentationID: String)? {
        guard !ownsLocalCallPresentation, !cloudCallOwnsPrimaryPresentation else { return nil }
        guard ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected()).startsVoWLAN else { return nil }
        await refreshLocalDeviceDirectory()
        let ids = localDevices.agentIDs
        guard let target = bound ?? (ids.count == 1 ? ids.first : nil),
              localDevices.api(for: target) != nil,
              localDevices.metadata(for: target)?.canonicalCallIDs == true else { return nil }
        let uuid = UUID()
        deviceCallRouter.systemUUID = { uuid }
        let route = try await deviceCallRouter.dial(agentID: target, number: number, mode: .vowlan,
            reservationID: requestID, simAccount: selectedSIMSlotID(for: target), operationID: requestID.uuidString.lowercased())
        guard let target = deviceCallRouter.wlanTarget(for: route.systemUUID, agentID: target) else { throw DeviceCallRoutingError.stale }
        return (target.route, target.api, target.backendID, localPresentationID(route.key))
    }

    private func reconcileOwnedWLANAvailability() {
        guard let key = deviceCalls.active, currentCallTransport == .vowlan,
              let epoch = ownedWLANEpoch else { return }
        let recovered = localDevices.api(for: key.agentID) != nil
            && localDevices.transportEpoch(for: key.agentID) == epoch
        if recovered {
            ownedWLANLossTask?.cancel(); ownedWLANLossTask = nil
            return
        }
        guard ownedWLANLossTask == nil else { return }
        ownedWLANLossTask = Task { @MainActor [weak self] in
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
            guard let self, self.deviceCalls.active == key, self.currentCallTransport == .vowlan,
                  self.ownedWLANEpoch == epoch,
                  self.localDevices.api(for: key.agentID) == nil
                    || self.localDevices.transportEpoch(for: key.agentID) != epoch,
                  self.deviceCallRouter.route(for: key) != nil else { return }
            try? await self.deviceCallRouter.end(key, rejectIfRinging: false)
            self.errorMessage = "Current Android VoWLAN link is disconnected; Ben Pass has not switched devices or audio links, please dial back"
        }
    }

    /// Captures the pre-answer lifecycle so a rejected direct answer can
    /// restore the ringing page instead of leaving a false "connecting" call.
    private func answerOwnedCall(_ key: DeviceCallKey, source: String = "app") async throws {
        if deviceCalls.active == key, let state = deviceCalls.latestEvent(for: key)?.state,
           state == .connecting || state == .active {
            try await deviceCallRouter.answer(key, source: source)
            return
        }
        let previous = callLifecycleSnapshot
        answerSnapshot = previous
        defer { answerSnapshot = nil }
        try await deviceCallRouter.answer(key, source: source)
        if deviceCalls.active == key, deviceCalls.latestEvent(for: key)?.state == .active {
            presentOwnedCall(key, state: .active)
        }
    }

    private func restoreRingingAfterAnswerFailure(_ key: DeviceCallKey) {
        // CallKit-managed failures are finalized by callKitDidFail/finishCurrentCall.
        // Only the app-audio/direct path needs the ringing page restored.
        guard callKit.currentSystemCallUUID == nil,
              presentedDeviceCall == key,
              deviceCalls.latestEvent(for: key)?.state == .ringing,
              let previous = answerSnapshot else { return }
        callLifecycleStore.restore(previous)
        callLifecycleSnapshot = callLifecycleStore.snapshot
        presentOwnedCall(key, state: .ringing)
    }

    func answerOwnedCallFromWatch(_ key: DeviceCallKey) async throws {
        try await answerOwnedCall(key, source: "watch")
    }
    func performOwnedIncomingNotificationAction(_ action: String, callID: String) async throws -> Bool {
        guard callID.hasPrefix("local:") else { return false }
        guard let key = presentedDeviceCall, callID == localPresentationID(key),
              deviceCalls.latestEvent(for: key)?.state == .ringing else { throw DeviceCallRoutingError.stale }
        if action == IncomingCallNotification.answerActionIdentifier { try await answerOwnedCall(key, source: "notification") }
        else { try await deviceCallRouter.end(key, rejectIfRinging: true) }
        return true
    }

    @discardableResult
    private func presentOwnedCall(_ key: DeviceCallKey, state: CallLifecycleState,
                                  source: CallLifecycleSource = .agent) -> Bool {
        guard let route = deviceCallRouter.route(for: key),
              let event = deviceCalls.latestEvent(for: key),
              presentedDeviceCall == key else { return false }
        let id = localPresentationID(key)
        let previous = remoteCall
        var record = CallRecord(id: id, index: 0, direction: event.direction,
            state: state.callRecordState, number: event.number,
            startedAt: previous?.id == id ? previous!.startedAt : Date(), updatedAt: Date(),
            endedAt: state.isTerminal ? Date() : nil, missed: false)
        record.slotIndex = event.slotIndex ?? (previous?.id == id ? previous?.slotIndex : nil)
        record.sourceAgentID = key.agentID
        record.connectedAt = ownedRecords[key]?.connectedAt ?? (state == .active ? (callConnectedAt ?? Date()) : nil)
        let lifecycleApplied = applyCallLifecycle(.init(callID: id, callUUID: route.systemUUID, generation: route.presentationGeneration ?? key.generation,
            state: state, source: source, timestamp: Date(), traceID: nil, failure: nil,
            disconnectCode: event.disconnectCode, disconnectReason: event.disconnectReason))
        guard lifecycleApplied || state.isTerminal else { return false }
        if state.isTerminal {
            if source != .app || event.callID != key.callID {
                persistOwnedTerminal(key, event: event, previous: ownedRecords[key] ?? previous)
            } else {
                // An unconfirmed operation is not a backend call history record.
                ownedRecords.removeValue(forKey: key)
            }
            ownedWLANLossTask?.cancel(); ownedWLANLossTask = nil; ownedWLANEpoch = nil
            remoteCall = nil; activeCall = nil; pendingOutgoingCall = nil
            presentedDeviceCall = nil
            reportCallKitEndedOrDefer(uuid: route.systemUUID, reason: .remoteEnded)
            if route.transport == .vowlan, audio.active || audio.sessionOwner != nil { audio.deactivate() }
            else { audio.stopCallTone() }
            updateOwnedPrimaryAlerts(nil)
            clearLockedTransport()
            let policy = ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected())
            releaseInactiveLocalTransports()
            callKit.setEnabled(policy.usesCallKit)
            backgroundStandby.resumeAfterCall()
            traceTerminalProcessing("presentation_cleared", fields: [
                "lifecycle_terminal": String(callLifecycleSnapshot.state.isTerminal),
                "system_call_remaining": String(callKit.currentSystemCallUUID == route.systemUUID),
                "audio_active": String(audio.active)
            ])
        } else {
            remoteCall = record
            ownedRecords[key] = record
            let resolvedCallerName = contacts.resolvedCallerName(for: event.number)
            callKit.synchronizeOwnedCall(record, uuid: route.systemUUID, agentID: key.agentID, callerName: resolvedCallerName)
            if state == .ringing, callKit.currentSystemCallUUID == nil,
               ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected()).usesCallKit {
                let incoming = IncomingVoIPCall(bluetoothCallID: id, uuid: route.systemUUID,
                    generation: key.generation, number: event.number,
                    callerName: resolvedCallerName, agentID: key.agentID,
                    slotIndex: event.slotIndex ?? record.physicalSIMIndex)
                callKit.reportIncomingPush(incoming) { [weak self] error in
                    guard let self, self.presentedDeviceCall == key, let error else { return }
                    self.errorMessage = error.localizedDescription
                    self.updateOwnedPrimaryAlerts(self.remoteCall)
                }
            }
            updateOwnedPrimaryAlerts(record)
            callPresentationSurface = callPresentationSurface ?? (appIsActive ? .app : .system)
            if state == .active {
                callKit.reportCurrentOutgoingConnected()
                if route.transport == .vowlan, deviceCallContext.media.owner == key {
                    Task { @MainActor [weak self] in await self?.startCallAudioIfReady() }
                }
            }
        }
        WatchCallCoordinator.shared.publish(call: state.isTerminal ? nil : record,
            previous: state.isTerminal ? record : nil, callerName: event.number.map { contacts.displayName(for: $0) },
            transport: route.transport == .bluetooth ? "bluetooth" : "vowlan")
        refreshVoBLELiveActivity()
        otherCallReminders.consume([])
        objectWillChange.send()
        return true
    }

    private func updateOwnedPrimaryAlerts(_ call: CallRecord?) {
        let suppressed = (call?.direction == "incoming" && callKit.suppressesInAppIncomingRingtone)
            || carrierEarlyMediaAudible
        incomingNotifier.update(call: call,
            callerName: call.map { contacts.displayName(for: $0.number) }, appIsActive: appIsActive, presentIncoming: !suppressed)
        if suppressed || WatchCallCoordinator.shared.ownsMedia(callID: call?.id) { audio.stopCallTone() }
        else { audio.updateCallTone(for: call) }
    }

    private func markCallLocallyEnded(key: DeviceCallKey? = nil, callID: String? = nil, backendID: String? = nil, uuid: UUID? = nil) {
        if let uuid { localEndUUID = uuid }
        if let key {
            locallyEndedCallKeys.insert(key)
            locallyEndedCallIDs.insert(key.callID)
            if locallyEndedCallKeys.count > 128 { locallyEndedCallKeys = [key] }
        }
        if let callID, !callID.isEmpty { locallyEndedCallIDs.insert(callID) }
        if let backendID, !backendID.isEmpty { locallyEndedCallIDs.insert(backendID) }
        if locallyEndedCallIDs.count > 256 {
            locallyEndedCallIDs = Set([callID, backendID, key?.callID].compactMap { $0 }.filter { !$0.isEmpty })
        }
    }

    private func wasCallLocallyEnded(key: DeviceCallKey?, callID: String, backendID: String? = nil) -> Bool {
        if let key, locallyEndedCallKeys.contains(key) { return true }
        if !callID.isEmpty, locallyEndedCallIDs.contains(callID) { return true }
        if let backendID, !backendID.isEmpty, locallyEndedCallIDs.contains(backendID) { return true }
        if let key, let uuid = localEndUUID, deviceCallRouter.route(for: key)?.systemUUID == uuid { return true }
        return false
    }

    private func persistOwnedTerminal(_ key: DeviceCallKey, event: DeviceCallEvent, previous: CallRecord?) {
        guard ownedHistoryFinished.insert(key).inserted else { return }
        let userEndedOnPhone = wasCallLocallyEnded(key: key, callID: event.callID, backendID: event.backendCallID)
        let handledByVoicemail = event.direction == "incoming"
            && SmartVoicemailController.shared.wasHandledByVoicemail(callIDs: [
                event.callID, event.backendCallID, key.callID,
                localPresentationID(key), previous?.id, previous?.androidID
            ])
        let wasAnswered = previous?.connectedAt != nil || previous?.state == "active" || previous?.state == "held"
            || callKit.currentCallIsAnswered
        var record = CallRecord(id: event.backendCallID ?? event.callID, index: 0, direction: event.direction,
            state: "ended", number: event.number, startedAt: previous?.startedAt ?? Date(), updatedAt: Date(),
            endedAt: Date(), missed: handledByVoicemail || (event.direction == "incoming" && !wasAnswered && !userEndedOnPhone),
            androidID: event.callID)
        record.connectedAt = handledByVoicemail ? nil : previous?.connectedAt
        record.slotIndex = event.slotIndex.flatMap { $0 >= 0 ? $0 : nil } ?? previous?.slotIndex
        record.slotID = previous?.slotID
        record.historyEstimated = true
        _ = persistDeviceHistory([record], agentID: key.agentID)
        ownedRecords.removeValue(forKey: key)
        if ownedHistoryFinished.count > 256 { ownedHistoryFinished = [key] }
    }

    @discardableResult
    private func persistDeviceHistory(_ records: [CallRecord], agentID: String) -> Bool {
        var byID = Dictionary(callHistory.map { ($0.id, $0) }, uniquingKeysWith: { a, b in a.updatedAt > b.updatedAt ? a : b })
        let scopedIncoming = records.map { $0.scopedHistory(to: agentID) }
        let reconciledIncoming = LocalHistoryStore.absorbImportedCallDuplicates(byID: &byID, incoming: scopedIncoming)
        for var record in reconciledIncoming {
            if record.direction == "incoming", record.isTerminal,
               SmartVoicemailController.shared.wasHandledByVoicemail(callIDs: [
                   record.id, record.androidID, record.sourceCallID
               ]) {
                record.missed = true
                record.connectedAt = nil
            }
            if let old = byID[record.id] {
                record = record.preservingHistoryEvidence(from: old)
                if old.historyEstimated != true && record.historyEstimated == true {
                    var preserved = old.preservingHistoryEvidence(from: record)
                    preserved.connectedAt = old.connectedAt ?? record.connectedAt
                    byID[record.id] = preserved
                    continue
                }
                if old.historyEstimated == record.historyEstimated && old.updatedAt > record.updatedAt {
                    byID[record.id] = old.preservingHistoryEvidence(from: record)
                    continue
                }
            }
            byID[record.id] = record
        }
        callHistory = normalizedCallHistory(Array(byID.values))
        return historyStore.saveCallHistory(callHistory)
    }
    private var appIsActive = true
    private let initialPermissionCoordinator = InitialPermissionCoordinator()
    private var initialPermissionTask: Task<Void, Never>?
    private var eventRevision: UInt64 = AgentEventCursor.initial
    private var smsRevision: UInt64 = 0
    private var eventStreamSupported: Bool?
    private var pollingGeneration = 0
    private var hasStarted = false
    private var consecutivePollFailures = 0
    private var callTransitionProtectedUntil = Date.distantPast
    private var nextAudioDiagnosticRefresh = Date.distantPast
    private var nextModuleMetadataRefresh = Date.distantPast
    private var lastCloudStatusRefresh = Date.distantPast
    // Query scheduling can be rearmed/cancelled without invalidating a received
    // Relay result. Never use the query sentinel as connectivity evidence.
    private var lastCloudStatusReceivedAt = Date.distantPast
    private let cloudStatusFetcher: @MainActor () async throws -> CloudAgentStatus
    private let cloudOutgoingStarter: @MainActor (String, CloudCommandTarget, UUID, String?) async throws -> IncomingVoIPCall
    private let cloudStatusNow: () -> Date
    private var cloudStatusRefreshTask: Task<Void, Never>?
    private var cloudStatusRefreshGeneration = 0
    private var audioWarmupCallID: String?
    private var lowPowerModeEnabled = true
    private let backgroundStandbyKey = BackgroundStandbyPreference.key
    private let lowPowerModeKey = "itamas.low-power-mode-enabled"
    private let maxCallHistoryCount = 500
    private let maxMessageCount = 2_000

    var inAppPresentedCall: CallRecord? {
        if remoteRelay.hasActiveCall, let rc = remoteCall,
           rc.endedAt == nil, !["ending", "ended", "failed"].contains(rc.state),
           (callPresentationSurface == .app || appIsActive) {
            return lifecycleRecord(from: rc) ?? rc
        }
        return CallPresentationPolicy.inAppCall(
            surface: callPresentationSurface,
            local: lifecycleRecord(from: activeCall),
            remote: lifecycleRecord(from: remoteCall),
            pending: pendingOutgoingCall
        )
    }

    private var carrierEarlyMediaAudible: Bool {
        (currentCallTransport == .vowlan && audio.receiveOnly && audio.hasReceivedEarlyMedia)
            || (currentCallTransport == .bluetooth && vobleCalls.earlyMediaAudible)
            || (currentCallTransport == .cloud && IPhoneCloudCallSession.shared.earlyMediaAudible)
    }

    var callAudioIsActive: Bool {
        (audio.active && audio.transportReady && !audio.receiveOnly) || bluetoothPCMConnected
            || remoteRelay.isAudioRunning
            || (cloudCallAudioState.isConnected && callLifecycleSnapshot.state == .active) || VirtualCallTTSController.shared.isPrepared
    }

    /// The actual BLE PCM path, not just the selected session. The engine and
    /// media transport live on the call-owned session; looking only at
    /// vobleAudio.running can read a different session and leave the call page
    /// stuck at "establishing" after PCM is already flowing.
    private var bluetoothPCMConnected: Bool {
        guard currentCallTransport == .bluetooth, callLifecycleSnapshot.state == .active else { return false }
        if let agent = deviceCalls.active?.agentID ?? presentedDeviceCall?.agentID,
           let bundle = vobleHub.retainedBundle(for: agent) {
            return bundle.audio.running || bundle.media.isRunning
        }
        return vobleAudio.running || vobleMedia.isRunning
            || vobleHub.sessions.values.contains { $0.audio.running || $0.media.isRunning }
    }

    /// Explicit diagnostics read only; never fall back to Relay or an unrelated phone.
    var verboseDiagnosticsAPI: iTamasAPI? {
        guard ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected()).startsVoWLAN else { return nil }
        return verifiedVoWLANAPI()
    }

    var connectionModePresentation: ConnectionModePresentation {
        ConnectionModePresentation.make(
            selectedMode: ConnectionModePreference.selected(),
            vowlanOnline: verifiedVoWLANAPI() != nil,
            bluetoothReady: boundBluetoothReady,
            cloudModeEnabled: CloudModePreference.isEnabled(),
            cloudOnline: boundCloudReady
        )
    }

    var vobleDiagnostics: VoBLEDiagnosticsSnapshot {
        VoBLEDiagnosticsSnapshot(
            selectedMode: ConnectionModePreference.selected().title,
            connection: String(describing: vobleHub.pairingState),
            peerAuthenticated: voble.authenticatedIdentity != nil,
            agentType: "Android VoBLE Agent",
            pcmReady: vobleMedia.isRunning,
            codec: "G.711 μ-law / 8 kHz mono",
            queuedFrames: vobleMedia.queuedFrameCount,
            droppedFrames: vobleMedia.droppedFrameCount,
            jitterFrames: vobleMedia.jitterTargetFrames,
            lastError: .classify(voble.errorMessage ?? vobleAudio.errorMessage))
    }

    var pairedAndroidAgents: [AndroidAgentPresentation] {
        androidAgentPresentations(discoveredAgents: vowlan.discoveredAgents)
    }

    func androidAgentPresentations(discoveredAgents: [VoWLANDiscoveredAgent]) -> [AndroidAgentPresentation] {
        let cloudStatus = cloudStatusForPresentation
        let cloudStatusIsFresh = cloudStatus != nil
        var values: [String: AndroidAgentPresentation] = [:]

        for agent in cloudStatus?.agents ?? [] {
            guard PairedAndroidDeviceStore.permits(agent.id) else { continue }
            let name = agent.deviceName?.isEmpty == false
                ? agent.deviceName!
                : [agent.manufacturer, agent.model].compactMap { $0 }.joined(separator: " ")
            values[agent.id] = AndroidAgentPresentation(
                id: agent.id,
                deviceName: name.isEmpty ? "Android Phone" : name,
                phoneNumber: cloudStatusIsFresh && agent.cloudOnline && agent.phoneNumber?.isEmpty == false
                    ? agent.phoneNumber : nil,
                agentKind: agent.agentKind,
                cloudOnline: cloudStatusIsFresh && agent.cloudOnline,
                vowlanOnline: false,
                bluetoothOnline: false,
                isCurrent: false
            )
        }

        let recordedDevices = Dictionary(uniqueKeysWithValues: pairedDeviceRecords.map { ($0.id, $0) })
        for local in discoveredAgents {
            let previous = values[local.id]
            let recorded = recordedDevices[local.id]
            // Bonjour/manual candidates locate a peer; they do not prove pairing
            // or authenticate TXT metadata, even when they claim a known Agent ID.
            guard PairedAndroidDeviceStore.permits(local.id), previous != nil || recorded != nil else { continue }
            values[local.id] = AndroidAgentPresentation(
                id: local.id,
                deviceName: previous?.deviceName ?? recorded?.deviceName ?? "Android Phone",
                phoneNumber: previous?.phoneNumber,
                agentKind: previous?.agentKind ?? recorded?.agentKind,
                cloudOnline: previous?.cloudOnline ?? false,
                vowlanOnline: localDevices.routes(for: local.id)?.vowlan == local.endpoint,
                bluetoothOnline: previous?.bluetoothOnline ?? false,
                isCurrent: false
            )
        }

        let bluetoothReady = boundBluetoothReady
        for bundle in vobleHub.sessions.values {
            let central = bundle.central
            guard central.state == .ready, let bluetoothID = central.authenticatedIdentity,
                  PairedAndroidDeviceStore.permits(bluetoothID) else { continue }
            let previous = values[bluetoothID]
            let information = central.deviceInformation
            values[bluetoothID] = AndroidAgentPresentation(
                id: bluetoothID,
                deviceName: information?.deviceName ?? PairedAndroidDeviceStore.records().first(where: { $0.id == bluetoothID })?.deviceName ?? central.currentDeviceName ?? "Android Bluetooth Agent",
                // A fresh device_info is authoritative even when the new SIM
                // cannot expose its number. Falling back would retain the old
                // number after a SIM swap.
                phoneNumber: information == nil
                    ? previous?.phoneNumber
                    : Self.agentPhoneNumber(information?.phoneNumber, slots: information?.simSlots),
                agentKind: information?.agentKind ?? previous?.agentKind,
                cloudOnline: previous?.cloudOnline ?? false,
                vowlanOnline: previous?.vowlanOnline ?? false,
                bluetoothOnline: true,
                isCurrent: false
            )
        }

        for id in localDevices.agentIDs {
            guard let health = localDevices.metadata(for: id), PairedAndroidDeviceStore.permits(id) else { continue }
            let previous = values[id]
            values[id] = .init(id: id, deviceName: health.deviceName ?? previous?.deviceName ?? "Android Phone",
                phoneNumber: Self.agentPhoneNumber(health.phoneNumber, slots: health.simSlots),
                agentKind: health.agentKind ?? previous?.agentKind,
                cloudOnline: previous?.cloudOnline ?? false, vowlanOnline: true,
                bluetoothOnline: previous?.bluetoothOnline ?? false, isCurrent: false)
        }

        if remoteRelay.isReadyForCommands, let info = remoteRelay.deviceInformation {
            let previous = values[info.agentID]
            values[info.agentID] = AndroidAgentPresentation(
                id: info.agentID,
                deviceName: !info.deviceName.isEmpty ? info.deviceName : (previous?.deviceName ?? "Android Phone"),
                phoneNumber: Self.agentPhoneNumber(info.phoneNumber, slots: info.simSlots) ?? previous?.phoneNumber,
                agentKind: info.agentKind ?? previous?.agentKind,
                cloudOnline: true,
                vowlanOnline: previous?.vowlanOnline ?? false,
                bluetoothOnline: previous?.bluetoothOnline ?? false,
                isCurrent: false
            )
        }

        if values.isEmpty, let cloudStatus, cloudStatusIsFresh, cloudStatus.cloudOnline,
           cloudStatus.activeAgentID.map({ PairedAndroidDeviceStore.permits($0) }) != false {
            let fallbackID = cloudStatus.activeAgentID ?? "cloud-agent"
            values[fallbackID] = AndroidAgentPresentation(
                id: fallbackID,
                deviceName: "Android Phone",
                phoneNumber: nil,
                agentKind: nil,
                cloudOnline: true,
                vowlanOnline: false,
                bluetoothOnline: false,
                isCurrent: false
            )
        }

        let currentID: String? = {
            // A bound device that is currently unreachable must not make the
            // dial pad present a different phone as current while callKitStart
            // still routes to the binding. Show no current device instead so
            // the user explicitly rebinds/selects an online phone.
            if let bound = AndroidAgentBindingPreference.selected() {
                return values[bound] != nil ? bound : nil
            }
            if values.count > 1 { return nil }
            if let api = selectedDirectoryAPI, case let .vowlan(endpoint, _) = api.route {
                return localDevices.agentIDs.first { localDevices.routes(for: $0)?.vowlan == endpoint }
            }
            let route = DialRouteSelector.preferred(
                mode: ConnectionModePreference.selected(),
                vowlanReady: vowlan.availability.isOnlineForDisplay,
                bluetoothReady: bluetoothReady,
                cloudReady: CloudModePreference.isEnabled()
                    && cloudStatusIsFresh && cloudStatus?.cloudOnline == true
            )
            if route == .vowlan, let endpoint = vowlan.availability.endpoint {
                return discoveredAgents.first(where: { $0.endpoint == endpoint })?.id
            }
            if route == .bluetooth { return voble.authenticatedIdentity }
            if route == .cloud {
                return cloudStatus?.activeAgentID
                    ?? cloudStatus?.agents.first(where: \.cloudOnline)?.id
                    ?? (remoteRelay.isReadyForCommands ? remoteRelay.deviceInformation?.agentID : nil)
            }
            if remoteRelay.isReadyForCommands, let relayID = remoteRelay.deviceInformation?.agentID, values[relayID] != nil {
                return relayID
            }
            return nil
        }()

        return values.values.map { item in
            AndroidAgentPresentation(
                id: item.id,
                deviceName: item.deviceName,
                phoneNumber: item.phoneNumber,
                agentKind: item.agentKind,
                cloudOnline: item.cloudOnline,
                vowlanOnline: item.vowlanOnline,
                bluetoothOnline: item.bluetoothOnline,
                isCurrent: item.id == currentID
            )
        }.sorted {
            if $0.isCurrent != $1.isCurrent { return $0.isCurrent }
            let leftOnline = $0.vowlanOnline || $0.bluetoothOnline || $0.cloudOnline
            let rightOnline = $1.vowlanOnline || $1.bluetoothOnline || $1.cloudOnline
            if leftOnline != rightOnline { return leftOnline }
            return $0.deviceName.localizedCaseInsensitiveCompare($1.deviceName) == .orderedAscending
        }
    }

    var currentAndroidAgent: AndroidAgentPresentation? {
        pairedAndroidAgents.first(where: \.isCurrent)
    }

    /// The Agent identity number can arrive via BLE metadata or VoWLAN health;
    /// one transport may omit it while SIM slots still carry a display number.
    /// Prefer the authoritative current SIM slot; empty means the SIM exists
    /// but its number is unavailable, not "keep the previous number".
    static func agentPhoneNumber(_ direct: String?, slots: [AndroidSIMSlot]?) -> String? {
        if let value = direct?.trimmingCharacters(in: .whitespacesAndNewlines), !value.isEmpty {
            return value
        }
        let slots = slots ?? []
        return slots.first(where: { $0.isDefault == true })?.displayNumber
            ?? slots.compactMap(\.displayNumber).first
    }

    // MARK: - SIM / PhoneAccount selection

    private var pendingSeen = Set(UserDefaults.standard.stringArray(forKey: "itamas.pending-seen") ?? [])
    private var sendingSeen = false
    private var simSlotOverrides: [String: [AndroidSIMSlot]] = [:]

    private func simSlotPreferenceKey(_ agentID: String) -> String {
        "itamas.sim-account.\(agentID)"
    }

    /// SIM metadata is scoped to its authenticated Agent. Cloud mode uses only
    /// its Relay snapshot, including an authoritative empty list after removal.
    func simSlots(for agentID: String) -> [AndroidSIMSlot] {
        let cloudSlots = (cloudAgentDirectory ?? cloudAgentStatus)?.agents
            .first { $0.agentID == agentID }?.simSlots
        if ConnectionModePreference.selected() == .cloud, cloudSlots?.isEmpty == false { return cloudSlots ?? [] }
        // 1. Live Bluetooth (.ready) has highest priority
        if let liveBLE = vobleHub.session(for: agentID)?.deviceInformation?.simSlots, !liveBLE.isEmpty {
            return liveBLE
        }
        // 2. Live Remote Server takes priority over stale/disconnected Bluetooth cache
        if remoteRelay.isReadyForCommands,
           remoteRelay.deviceInformation?.agentID == agentID,
           let liveRemote = remoteRelay.deviceInformation?.simSlots, !liveRemote.isEmpty {
            return liveRemote
        }
        if let bundle = vobleHub.retainedBundle(for: agentID),
           let slots = bundle.central.deviceInformation?.simSlots, !slots.isEmpty {
            return slots
        }
        if let slots = simSlotOverrides[agentID], !slots.isEmpty { return slots }
        if let slots = localDevices.metadata(for: agentID)?.simSlots, !slots.isEmpty {
            return slots
        }
        if vobleHub.selected.central.authenticatedIdentity == agentID,
           let slots = vobleHub.selected.central.deviceInformation?.simSlots, !slots.isEmpty {
            return slots
        }
        if remoteRelay.deviceInformation?.agentID == agentID,
           let slots = remoteRelay.deviceInformation?.simSlots, !slots.isEmpty {
            return slots
        }
        return cloudSlots ?? []
    }

    func radioSlots(for agentID: String) -> [AndroidSIMSlot] {
        // 0. Respect explicit Prefer-Remote-Only when Remote Server is live
        if prefersRemoteRelay,
           remoteRelay.deviceInformation?.agentID == agentID,
           let liveRemote = remoteRelay.deviceInformation?.radioSlots, !liveRemote.isEmpty {
            return liveRemote
        }
        // 1. Live Bluetooth (.ready)
        if let liveBLE = vobleHub.session(for: agentID)?.deviceInformation?.radioSlots, !liveBLE.isEmpty {
            return liveBLE
        }
        // 2. Live Remote Server (never shadowed by stale disconnected Bluetooth cache!)
        if remoteRelay.isReadyForCommands,
           remoteRelay.deviceInformation?.agentID == agentID,
           let liveRemote = remoteRelay.deviceInformation?.radioSlots, !liveRemote.isEmpty {
            return liveRemote
        }
        // 3. Cached Bluetooth or cached Remote fallback
        if let slots = vobleHub.retainedBundle(for: agentID)?.central.deviceInformation?.radioSlots,
           !slots.isEmpty { return slots }
        if remoteRelay.deviceInformation?.agentID == agentID,
           let slots = remoteRelay.deviceInformation?.radioSlots, !slots.isEmpty { return slots }
        return simSlots(for: agentID)
    }

    func selectedSIMSlotID(for agentID: String) -> String? {
        let slots = simSlots(for: agentID)
        guard !slots.isEmpty else { return nil }
        if let override = oneTimeCallSIMOverride,
           override.agentID == agentID,
           override.expiresAt > Date(),
           slots.contains(where: { $0.id == override.slotID }) {
            return override.slotID
        }
        let key = simSlotPreferenceKey(agentID)
        if let saved = UserDefaults.standard.string(forKey: key),
           saved != SIMSelectionMode.askEveryTimeID,
           slots.contains(where: { $0.id == saved }) { return saved }
        return slots.first(where: { $0.isDefault == true })?.id ?? slots.first?.id
    }

    func isCallSIMAskMode(for agentID: String) -> Bool {
        UserDefaults.standard.string(forKey: simSlotPreferenceKey(agentID)) == SIMSelectionMode.askEveryTimeID
    }

    func selectCallSIMAskMode(for agentID: String) {
        UserDefaults.standard.set(SIMSelectionMode.askEveryTimeID, forKey: simSlotPreferenceKey(agentID))
        objectWillChange.send()
    }

    func isSMSSIMAskMode(for agentID: String) -> Bool {
        SMSSIMPreference.isAskEveryTime(agentID: agentID)
    }

    func selectSMSSIMAskMode(for agentID: String) {
        SMSSIMPreference.selectAskEveryTime(agentID: agentID)
        objectWillChange.send()
    }

    func selectedSIMSlot(for agentID: String) -> AndroidSIMSlot? {
        let id = selectedSIMSlotID(for: agentID)
        return simSlots(for: agentID).first { $0.id == id }
    }

    func selectSIMSlot(_ id: String, for agentID: String) {
        guard simSlots(for: agentID).contains(where: { $0.id == id }) else { return }
        UserDefaults.standard.set(id, forKey: simSlotPreferenceKey(agentID))
        objectWillChange.send()
    }

    func selectedSMSSlotID(for agentID: String, recipient: String? = nil) -> String? {
        let slots = smsSIMSlots(for: agentID)
        let lastLine = recipient.flatMap { recipient in
            messages.filter { $0.sourceAgentID == agentID && $0.sender == recipient && $0.simSlot?.isEmpty == false }
                .max { $0.timestamp < $1.timestamp }?.simSlot
        }
        let suggested = slots.first { slot in
            guard let lastLine else { return false }
            return slot.label == lastLine || slot.slotIndex.map { "SIM \($0 + 1)" == lastLine } == true
        }?.id
        return SMSSIMPreference.selectedID(agentID: agentID, slots: slots, recipient: recipient, suggestedID: suggested)
    }

    func smsSIMSlots(for agentID: String) -> [AndroidSIMSlot] {
        if ConnectionModePreference.selected() == .cloud,
           let slots = (cloudAgentDirectory ?? cloudAgentStatus)?.agents
                .first(where: { $0.agentID == agentID })?.simSlots {
            SMSSIMPreference.remember(agentID: agentID, slots: slots)
            return slots
        }
        let live = simSlots(for: agentID)
        if !live.isEmpty {
            SMSSIMPreference.remember(agentID: agentID, slots: live)
            return live
        }
        return SMSSIMPreference.rememberedSlots(agentID: agentID)
    }

    func selectSMSSlot(_ id: String, for agentID: String, recipient: String? = nil) {
        guard smsSIMSlots(for: agentID).contains(where: { $0.id == id }) else { return }
        SMSSIMPreference.select(id, agentID: agentID, recipient: recipient)
        objectWillChange.send()
    }

    /// History retains identity/name only; numbers and online state come from the live session.
    var pairedDeviceHistory: [AndroidAgentPresentation] {
        var values = Dictionary(uniqueKeysWithValues: pairedDeviceRecords.map {
            ($0.id, AndroidAgentPresentation(id: $0.id, deviceName: $0.deviceName, phoneNumber: nil,
                agentKind: $0.agentKind, cloudOnline: false, vowlanOnline: false, isCurrent: false))
        })
        let registeredCloudIDs = Set((cloudAgentDirectory ?? cloudAgentStatus)?.agents.map(\.id) ?? [])
        for agent in pairedAndroidAgents where values[agent.id] != nil || registeredCloudIDs.contains(agent.id)
                || agent.cloudOnline || agent.bluetoothOnline || agent.vowlanOnline {
            values[agent.id] = agent
        }
        return values.values.filter { PairedAndroidDeviceStore.permits($0.id) }
            .sorted { $0.deviceName.localizedCaseInsensitiveCompare($1.deviceName) == .orderedAscending }
    }

    private func rememberVerifiedDevices() {
        let registeredCloudIDs = Set((cloudAgentDirectory ?? cloudAgentStatus)?.agents.map(\.id) ?? [])
        for agent in pairedAndroidAgents where registeredCloudIDs.contains(agent.id)
                || agent.cloudOnline || agent.bluetoothOnline
                || (agent.vowlanOnline && vowlan.availability.isOnlineForDisplay
                    && vowlan.discoveredAgents.contains { $0.id == agent.id && $0.endpoint == vowlan.availability.endpoint }) {
            PairedAndroidDeviceStore.remember(.init(id: agent.id, deviceName: agent.deviceName, agentKind: agent.agentKind))
        }
        let records = PairedAndroidDeviceStore.records()
        if records != pairedDeviceRecords { pairedDeviceRecords = records }
    }

    func forgetAndroidDevice(_ agentID: String) async throws {
        guard !callLifecycleSnapshot.state.representsCall else {
            throw NSError(domain: "iTamas.Pairing", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "Please end the current call before deleting the pairing device"])
        }
        // Block before awaiting unpair, so delayed discovery/status callbacks cannot restore it.
        PairedAndroidDeviceStore.forget(agentID)
        SMSSIMPreference.forget(agentID: agentID)
        if CloudAgentTargetStore.last() == agentID {
            CloudAgentTargetStore.forget()
        }
        // A stale Agent target is enough for cloud dialing. Clear the last-known
        // target when the user removes the final paired device, otherwise a
        // removed phone can still produce a cloud call page.
        if PairedAndroidDeviceStore.records().isEmpty {
            AndroidAgentBindingPreference.set(nil)
            CloudAgentTargetStore.forget()
        }
        pairedDeviceRecords = PairedAndroidDeviceStore.records()
        vowlan.forget(agentID)
        try await localDevices.forget(agentID: agentID)
        try await vobleHub.forget(agentID: agentID)
        objectWillChange.send()
        if hasStarted { restartPolling() }
    }

    func configureRemoteDirect(agentID: String, route: VoWLANManualRoute?) async throws {
        try await vowlan.configureRemoteRoute(agentID: agentID, route: route)
        localDevices.invalidateRemoteRoute(agentID: agentID)
        if ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected()).startsVoWLAN {
            await refreshLocalDeviceDirectory()
        }
        objectWillChange.send()
    }

    func refreshPairedDeviceInformation() async {
        if ConnectionModePreference.selected() != .bluetooth { await vowlan.probeNow() }
        if voble.state == .ready { await voble.refreshDeviceInformation() }
        // This is a user-triggered one-shot refresh, never a new Relay polling loop.
        if CloudModePreference.isEnabled() { _ = await refreshCloudStatusForDiagnostics() }
        rememberVerifiedDevices()
    }

    func bindAndroidAgent(_ agentID: String) {
        guard PairedAndroidDeviceStore.permits(agentID) else { return }
        AndroidAgentBindingPreference.set(agentID)
        CloudAgentTargetStore.remember(agentID)
        liveActivityAgentPage = 0
        if let peer = PairedAndroidDeviceStore.peripheralID(for: agentID) { vobleHub.select(peripheralID: peer) }
        vobleHub.ensureConnected(agentID: agentID)
        vowlan.bind(to: agentID)
        objectWillChange.send()
        if hasStarted, deviceCalls.active == nil { restartPolling() }
    }

    private var boundAgentID: String? { AndroidAgentBindingPreference.selected() }

    func completeLocalPairing(agentID: String, registration: AgentPushRegistration,
                              endpoint: VoWLANEndpoint? = nil,
                              clockOffset: TimeInterval = 0,
                              e2e: E2EPairingKeyChange? = nil) async throws {
        guard let encoded = registration.vowlanSecret else { throw VoWLANAuthError.invalidSecret }
        let credential = try VoWLANCredential(encodedSecret: encoded, clockOffset: clockOffset)
        localDevices.stagePairing(agentID: agentID, credential: credential, e2e: e2e)
        if let endpoint, endpoint.usesTLS {
            // The claim authenticates the device/key and its internal ports,
            // not the user's external TLS mapping. Keep the key for retry, but
            // configureRemoteDirect must verify the mapping before using it.
            try await localDevices.persistPairing(agentID: agentID, credential: credential,
                endpoint: endpoint, deviceName: nil)
            // Keep a selectable retry entry even when the public control gateway
            // is misconfigured; a saved identity does not claim online status.
            if !PairedAndroidDeviceStore.records().contains(where: { $0.id == agentID }) {
                PairedAndroidDeviceStore.remember(.init(id: agentID, deviceName: "Android Phone", agentKind: nil))
            }
            pairedDeviceRecords = PairedAndroidDeviceStore.records()
            return
        }
        if let endpoint {
            // The claim's route proof already authenticated this endpoint and
            // secret. Save it before the optional health probe so a slow
            // Tailscale/VPN round trip does not throw away a valid pairing.
            try? await localDevices.persistPairing(
                agentID: agentID, credential: credential, endpoint: endpoint,
                deviceName: nil)
            try? await localDevices.verifyPairing(
                agentID: agentID, endpoint: endpoint, credential: credential)
        }
        await vowlan.refreshAfterPairing()
        await refreshLocalDeviceDirectory()
    }

    private var localDirectoryRefreshRevision: UInt64 = 0
    private func refreshLocalDeviceDirectory() async {
        localDirectoryRefreshPending = true
        // A new Bonjour address must not queue behind an old address's timeout.
        localDirectoryRefresh?.cancel()
        localDirectoryRefreshRevision &+= 1
        let revision = localDirectoryRefreshRevision
        let task = Task { [weak self] in
            guard let self else { return }
            while self.localDirectoryRefreshPending, !Task.isCancelled {
              self.localDirectoryRefreshPending = false
              // Keep an established call's endpoint pinned while retaining
              // parallel verification for unrelated devices.
              let candidates = self.vowlan.discoveredAgents.filter {
                  !self.callLifecycleSnapshot.state.representsCall
                    || self.localDevices.routes(for: $0.id)?.vowlan == nil
                    || self.localDevices.routes(for: $0.id)?.vowlan == $0.endpoint
              }
              await self.localDevices.verifyCandidates(candidates)
              guard !Task.isCancelled else { return }
              for candidate in candidates { self.rememberVerifiedLocalDevice(candidate) }
            }
            self.pairedDeviceRecords = PairedAndroidDeviceStore.records()
        }
        localDirectoryRefresh = task
        await task.value
        if revision == localDirectoryRefreshRevision { localDirectoryRefresh = nil }
    }

    func rememberVerifiedLocalDevice(_ candidate: VoWLANDiscoveredAgent) {
        guard PairedAndroidDeviceStore.permits(candidate.id),
              let identity = localDevices.metadata(for: candidate.id) else { return }
        let recorded = PairedAndroidDeviceStore.records().first { $0.id == candidate.id }
        let name = identity.deviceName.flatMap { $0.isEmpty ? nil : $0 }
        PairedAndroidDeviceStore.remember(.init(id: candidate.id,
            deviceName: name ?? recorded?.deviceName ?? "Android Phone",
            agentKind: identity.agentKind ?? recorded?.agentKind))
    }

    private var boundVoWLANAgent: VoWLANDiscoveredAgent? {
        guard let boundAgentID else {
            return vowlan.availability.endpoint.flatMap { endpoint in
                vowlan.discoveredAgents.first(where: { $0.endpoint == endpoint })
            }
        }
        return vowlan.discoveredAgents.first(where: { $0.id == boundAgentID })
    }

    private func permitsVoWLANEndpoint(_ endpoint: VoWLANEndpoint?) -> Bool {
        guard let endpoint else { return false }
        if let agent = vowlan.discoveredAgents.first(where: { $0.endpoint == endpoint }),
           !PairedAndroidDeviceStore.permits(agent.id) { return false }
        guard boundAgentID != nil else { return true }
        return boundVoWLANAgent?.endpoint == endpoint
    }

    private var readyBluetoothCentral: VoBLECentralController? {
        if let id = boundAgentID,
           let central = vobleHub.bundle(for: id)?.central,
           central.state == .ready {
            return central
        }
        if voble.state == .ready { return voble }
        return vobleHub.sessions.values.first(where: {
            $0.central.state == .ready && $0.central.authenticatedIdentity != nil
        })?.central
    }

    private var boundBluetoothReady: Bool {
        if let id = boundAgentID { return vobleHub.bundle(for: id) != nil && PairedAndroidDeviceStore.permits(id) }
        guard voble.state == .ready else { return false }
        guard let id = voble.authenticatedIdentity, PairedAndroidDeviceStore.permits(id) else { return false }
        return AndroidAgentBindingPreference.permits(voble.authenticatedIdentity)
    }

    /// Dialing needs a target, not a fresh heartbeat. The bound agent or the last
    /// known agent remains valid while Relay status is stale/unavailable.
    private var boundCloudReady: Bool { cloudDialTarget() != nil }

    private func cloudDialTarget(bound: String? = nil) -> CloudCommandTarget? {
        guard CloudModePreference.isEnabled() else { return nil }
        for candidate in [bound ?? boundAgentID, CloudAgentTargetStore.last()] {
            guard let candidate, CloudAgentRouting.validID(candidate),
                  PairedAndroidDeviceStore.permits(candidate) else { continue }
            return CloudCommandTarget(agentID: candidate, routingVersion: 1)
        }
        guard let status = cloudAgentDirectory ?? cloudAgentStatus else { return nil }
        return try? cloudTarget(status: status, bound: bound, requireOnline: false)
    }

    private func startCloudDial(number: String, target: CloudCommandTarget, operationID: UUID,
                                simAccount: String?) async throws -> IncomingVoIPCall {
        if let simAccount {
            let confirmed = (cloudAgentDirectory ?? cloudAgentStatus)?.agents
                .first { $0.agentID == target.agentID }?.simSlots
            guard confirmed?.contains(where: { $0.id == simAccount }) == true else {
                throw CloudCommandError.failed("Cloud has not confirmed the selected SIM, Please update Android with Relay and run cloud self-test and retry")
            }
        }
        return try await cloudOutgoingStarter(number, target, operationID, simAccount)
    }

    private var cloudStatusForPresentation: CloudAgentStatus? {
        guard CloudModePreference.isEnabled(),
              lastCloudStatusReceivedAt != .distantPast else { return nil }
        // Idle foreground/background do not poll Relay. Keep the last confirmed snapshot
        // instead of turning missing observations into an invented offline result.
        // Foreground entry/dial/explicit diagnostics still obtain fresh status;
        // this presentation cache never authorizes a carrier command by itself.
        return cloudAgentDirectory ?? cloudAgentStatus
    }

    private func cloudTarget(status: CloudAgentStatus, bound: String?,
                             requireOnline: Bool = true) throws -> CloudCommandTarget {
        try CloudAgentRouting.select(boundAgentID: bound,
            agents: status.agents.filter { PairedAndroidDeviceStore.permits($0.agentID) },
            relayRoutingVersion: status.commandRoutingVersion,
            requireOnline: requireOnline)
    }

    private func startCloudStatusQueryIfNeeded(beforeBackgroundCall: Bool = false) {
        let isForeground = appIsActive
        guard AppRefreshPolicy.shouldQueryCloudStatus(
                cloudModeEnabled: CloudModePreference.isEnabled(),
                lastAttempt: lastCloudStatusRefresh,
                appIsForeground: isForeground,
                beforeLiveActivityCall: beforeBackgroundCall
              ) else { return }
        lastCloudStatusRefresh = cloudStatusNow()
        // Keep the last known snapshot while refreshing. Clearing it here made a
        // transient /devices/status failure disable cloud dialing entirely.
        let generation = cloudStatusRefreshGeneration
        cloudStatusRefreshTask = Task { [weak self] in
            guard let self else { return }
            do {
                let status = try await self.cloudStatusFetcher()
                guard !Task.isCancelled,
                      generation == self.cloudStatusRefreshGeneration else { return }
                self.cloudAgentDirectory = status
                self.cloudAgentStatus = status
                self.cloudStatusError = nil
                self.lastCloudStatusReceivedAt = self.cloudStatusNow()
                Task { await self.refreshLiveActivityIdle(force: false) }
                if let target = try? self.cloudTarget(
                    status: status, bound: self.boundAgentID, requireOnline: false) {
                    CloudAgentTargetStore.remember(target.agentID)
                }
                self.rememberVerifiedDevices()
                if !self.isOnline && !self.vowlan.availability.isOnlineForDisplay {
                    self.connectionSummary = ModuleConnectionPolicy.summary(
                        localControlReachable: false,
                        cloudHeartbeatFresh: status.cloudOnline,
                        cellularState: status.cellularState
                    )
                }
            } catch {
                guard !Task.isCancelled,
                      generation == self.cloudStatusRefreshGeneration else { return }
                self.cloudStatusError = error.localizedDescription
                // Retain cloudAgentStatus / cloudAgentDirectory. A failed probe is
                // not proof that the previously known Agent disappeared.
            }
        }
    }

    private func awaitCloudStatusForLiveActivity(call: CallRecord?) async {
        // An incoming call can update an existing Live Activity while the App is backgrounded.
        // Query once before that update, but never poll Relay for idle background updates.
        startCloudStatusQueryIfNeeded(beforeBackgroundCall: call != nil)
        await cloudStatusRefreshTask?.value
    }

    @discardableResult
    func refreshCloudStatusForDiagnostics() async -> CloudAgentStatus? {
        guard CloudModePreference.isEnabled() else {
            cloudAgentStatus = nil
            cloudAgentDirectory = nil
            lastCloudStatusReceivedAt = .distantPast
            return nil
        }
        do {
            let status = try await cloudStatusFetcher()
            cloudAgentStatus = status
            cloudAgentDirectory = status
            cloudStatusError = nil
            lastCloudStatusReceivedAt = cloudStatusNow()
            Task { await self.refreshLiveActivityIdle(force: false) }
            if let target = try? cloudTarget(status: status, bound: boundAgentID,
                                             requireOnline: false) {
                CloudAgentTargetStore.remember(target.agentID)
            }
            rememberVerifiedDevices()
            lastCloudStatusRefresh = cloudStatusNow()
            if !vowlan.availability.isOnlineForDisplay {
                connectionSummary = ModuleConnectionPolicy.summary(
                    localControlReachable: false,
                    cloudHeartbeatFresh: status.cloudOnline,
                    cellularState: status.cellularState
                )
            }
            return status
        } catch {
            // Diagnostics must not destroy the last valid target. Keep the
            // snapshot and let enqueue decide whether cloud dialing is possible.
            cloudStatusError = error.localizedDescription
            return nil
        }
    }

    var callUsesVoWLAN: Bool { currentCallTransport == .vowlan }

    /// An incoming call belongs to its pushed/locked device, not necessarily
    /// the device selected on the dial pad. Relay heartbeat cannot prove BLE ready.
    var callUsesBluetooth: Bool {
        currentCallTransport == .bluetooth || (currentCallTransport == nil
            && ConnectionModePreference.selected() == .bluetooth)
    }
    var callConnectionIsReady: Bool {
        if callUsesBluetooth {
            guard let agent = presentedDeviceCall?.agentID
                ?? callKit.currentIncomingPush?.agentID ?? pushedCallIdentity?.agentID ?? boundAgentID else {
                return boundBluetoothReady
            }
            return PairedAndroidDeviceStore.permits(agent) && vobleHub.bundle(for: agent) != nil
        }
        return isOnline || cloudAgentStatus?.cloudOnline == true
    }

    private var prefersRemoteRelay: Bool {
        remoteRelay.preferRemoteOnly && remoteRelay.isReadyForCommands
    }

    private var bluetoothBypassedByRemoteOnly: Bool {
        remoteRelay.enabled && remoteRelay.preferRemoteOnly
    }

    var dialPadTransportPresentation: DialPadTransportPresentation? {
        if prefersRemoteRelay {
            return DialPadTransportPresentation(
                title: dashboardText("Remote Server", "سرور از راه دور"),
                detail: dashboardText("Remote-only active: bypassing Bluetooth", "حالت اختصاصی ریموت فعال: جدا از بلوتوث"),
                systemImage: "globe",
                transport: .cloud
            )
        }
        if boundBluetoothReady && !BridgeUserConnection.paused && remoteRelay.isReadyForCommands {
            return DialPadTransportPresentation(
                title: dashboardText("Bluetooth + Remote", "بلوتوث + ریموت"),
                detail: dashboardText("Dual-path active: automatic failover between Bluetooth and Remote Server", "اتصال همزمان فعال: جابه‌جایی خودکار بین بلوتوث و سرور از راه دور"),
                systemImage: "wave.3.right",
                transport: .bluetooth
            )
        }
        if !BridgeUserConnection.paused,
           let primary = DialPadTransportPresentation.make(
            mode: ConnectionModePreference.selected(),
            vowlanOnline: verifiedVoWLANAPI() != nil,
            cloudOnline: boundCloudReady,
            bluetoothReady: boundBluetoothReady
        ) {
            return primary
        }
        if remoteRelay.isReadyForCommands {
            return DialPadTransportPresentation(
                title: dashboardText("Remote Server", "سرور از راه دور"),
                detail: dashboardText("Encrypted voice & SMS via your Remote Server", "تماس صوتی دوطرفه و پیامک رمزنگاری‌شده روی سرور از راه دور"),
                systemImage: "globe",
                transport: .cloud
            )
        }
        return nil
    }

    /// Dial-up pages cannot rely on ’isOnline’ only: this field represents a VoWLAN local control link, Android only via
    /// Relay is deliberately false when keeping the heartbeat. The cloud mode is on and the heartbeat is fresh.
    /// The user initiates the dial, and the actual execution will still be re-authorized and confirmed in the CallKit action.
    var canStartOutgoingCommand: Bool {
        OutgoingCommandAvailability.isAvailable(
            mode: ConnectionModePreference.selected(),
            localControlReachable: verifiedVoWLANAPI() != nil,
            bluetoothReady: boundBluetoothReady,
            cloudModeEnabled: CloudModePreference.isEnabled(),
            cloudHeartbeatFresh: boundCloudReady
        ) || remoteRelay.isReadyForCommands
    }

    var callAudioStatusText: String {
        if bluetoothIncomingRecoveryPending { return "Bluetooth connection is being restored, please wait…" }
        if callLifecycleSnapshot.state == .connecting, !carrierEarlyMediaEnabled,
           (remoteCall ?? activeCall ?? pendingOutgoingCall)?.direction == "outgoing" {
            return "Waiting to get on · Local Waiting Tone"
        }
        if callLifecycleSnapshot.state == .connecting, !carrierEarlyMediaAudible,
           let carrierEarlyMediaNotice { return carrierEarlyMediaNotice }
        if callLifecycleSnapshot.state == .connecting,
           (currentCallTransport == .bluetooth && vobleCalls.earlyMediaUnavailable)
            || (currentCallTransport == .cloud && IPhoneCloudCallSession.shared.earlyMediaUnavailable) {
            return "Waiting to get on · No carrier voice available"
        }
        if callLifecycleSnapshot.state == .connecting, carrierEarlyMediaAudible {
            return "Operator Voice · Not connected yet"
        }
        if callLifecycleSnapshot.state == .connecting, audio.receiveOnly {
            return audio.hasReceivedEarlyMedia ? "Operator Voice · Not connected yet" : "Connecting carrier voice · Not connected yet"
        }
        if currentCallTransport == .vowlan,
           !audio.transportReady, let error = audio.errorMessage { return error }
        return CallAudioStatusPresentation.text(
            transport: currentCallTransport, bluetoothRunning: bluetoothPCMConnected,
            bluetoothError: vobleAudio.errorMessage, localAudioActive: audio.active && audio.transportReady,
            cloudState: cloudCallAudioState)
    }

    init(audioController: AudioSessionController? = nil,
         contactStore: ContactStore? = nil,
         deviceBackend: ((String, CallTransport) -> (any DeviceCallBackend)?)? = nil,
         localDirectory: LocalDeviceDirectory? = nil,
         bluetoothHub: VoBLEDeviceHub? = nil,
         callKitController: CallKitController? = nil,
         historyStore: LocalHistoryStore? = nil,
         pairedDeviceDefaults: UserDefaults = .standard,
         cloudStatusFetcher: @escaping @MainActor () async throws -> CloudAgentStatus = {
             try await VoIPPushController.shared.fetchCloudAgentStatus()
         },
         cloudOutgoingStarter: @escaping @MainActor (String, CloudCommandTarget, UUID, String?) async throws -> IncomingVoIPCall = { number, target, operationID, simAccount in
             try await VoIPPushController.shared.startCloudOutgoingCall(number: number, target: target, operationID: operationID, simAccount: simAccount)
         },
         cloudStatusNow: @escaping () -> Date = Date.init) {
        self.contacts = contactStore ?? ContactStore()
        self.cloudStatusFetcher = cloudStatusFetcher
        self.cloudOutgoingStarter = cloudOutgoingStarter
        self.cloudStatusNow = cloudStatusNow
        self.audio = audioController ?? AudioSessionController()
        self.historyStore = historyStore ?? LocalHistoryStore()
        self.pairedDeviceDefaults = pairedDeviceDefaults
        self.callKit = callKitController ?? .shared
        (UIApplication.shared.delegate as? iTamasNotificationDelegate)?
            .releaseColdLaunchHandler()
        self.vobleHub = bluetoothHub ?? VoBLEDeviceHub()
        self.deviceBackendOverride = deviceBackend
        if let localDirectory { self.localDevices = localDirectory }
        audio.objectWillChange.sink { [weak self] _ in self?.notifyObjectWillChangeOnMain() }
            .store(in: &cancellables)
        contacts.$contacts
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshHistoryAttention() }
            .store(in: &cancellables)
        UnknownSendersPreference.syncSpamConfigToSharedDefaults()
        let runtimePolicy = ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected())
        VoIPPushController.shared.callInProgress = { [weak self] in
            self?.callLifecycleSnapshot.state.representsCall == true
        }
        VoIPPushController.shared.registrationAPIs = { [weak self] in
            guard let self else { return [] }
            var apis = self.localDevices.agentIDs.filter { PairedAndroidDeviceStore.permits($0) }
                .compactMap { self.localDevices.api(for: $0) }
            if let legacy = self.verifiedVoWLANAPI(), !apis.contains(where: { $0.route == legacy.route }) {
                apis.append(legacy)
            }
            return apis
        }
        localDevices.onVerified = { api in
            Task { await VoIPPushController.shared.syncRegistration(with: api) }
        }
        localDevices.onCallEvent = { [weak self] event in _ = self?.receiveOwnedCallEvent(event) }
        objectWillChange.throttle(for: .milliseconds(500), scheduler: RunLoop.main, latest: true)
            .sink { [weak self] _ in
                Task { @MainActor [weak self] in self?.publishWidgetSnapshot() }
            }.store(in: &cancellables)
        localDevices.onHistory = { [weak self] records, source in self?.persistDeviceHistory(records, agentID: source) ?? false }
        localDevices.objectWillChange.sink { [weak self] _ in
            self?.notifyObjectWillChangeOnMain()
            Task { @MainActor [weak self] in
                self?.reconcileOwnedWLANAvailability()
                await self?.refreshLiveActivityIdle(force: false)
            }
        }
            .store(in: &cancellables)
        if runtimePolicy.startsVoWLAN { localDevices.start() }
        callKit.handler = self
        callKit.setEnabled(runtimePolicy.usesCallKit)
        WatchCallCoordinator.shared.configure(model: self)
        WatchCallCoordinator.shared.start()
        IPhoneCloudCallSession.shared.onAudioEngineStarted = { [weak self] in
            self?.audio.retryRequestedSpeakerRoute()
        }
        IPhoneCloudCallSession.shared.onAudioStateChange = { [weak self] state in
            self?.cloudCallAudioState = state
            if state.isConnected { self?.audio.retryRequestedSpeakerRoute() }
        }
        IPhoneCloudCallSession.shared.onLifecycleEvent = { [weak self] event in
            guard let self else { return }
            guard self.deviceCalls.active == nil else { return }
            let applied = self.applyCallLifecycle(event)
            if event.state.isTerminal {
                self.callPresentationSurface = nil
                if event.state == .failed { self.errorMessage = event.failure }
                // End even when applyCallLifecycle rejected a duplicate/reordered ended
                // event; otherwise the island keeps counting with a dead hangup button.
                Task { @MainActor [weak self] in
                    await self?.refreshLiveActivityIdle()
                }
            }
            guard applied else { return }
            if event.state == .active {
                self.callKit.reportCurrentOutgoingConnected()
                self.updateRemoteCallState("active")
                Task { @MainActor [weak self] in await self?.startCallAudioIfReady() }
            }
        }
        LiveActivityActionBridge.handler = { [weak self] action, callID in
            guard let self else { return false }
            return await self.performLiveActivityAction(action, callID: callID)
        }
        LiveActivityActionBridge.agentSelectionHandler = { [weak self] agentID in
            guard let self else { return false }
            return await self.selectAndroidAgent(agentID)
        }
        iTamasWidgetControlBridge.handler = { [weak self] action, expected, target in
            guard let self, UIApplication.shared.isProtectedDataAvailable else { return false }
            let isDeviceOrModeSwitch = (action == "mode" || action == "device")
            if isDeviceOrModeSwitch && self.widgetSwitchBlocked { return false }
            // Widget / Control Center execution can launch the process with no visible scene.
            // start(false) restores state without requesting foreground permissions.
            if !self.hasStarted { self.start(sceneIsActive: false) }
            return await self.performWidgetControl(action: action, expected: expected, target: target)
        }
        let darwinCenter = CFNotificationCenterGetDarwinNotifyCenter()
        let observerPtr = Unmanaged.passUnretained(self).toOpaque()
        let controlObserverCallback: CFNotificationCallback = { _, observer, name, _, _ in
            guard let observer else { return }
            let notifName = (name?.rawValue as String?) ?? ""
            let model = Unmanaged<AppModel>.fromOpaque(observer).takeUnretainedValue()
            Task { @MainActor in
                await model.processControlCenterDarwinNotification(name: notifName)
            }
        }
        for notif in [
            iTamasControlIPC.darwinNotificationName,
            iTamasControlIPC.cmdAirplaneToggle,
            iTamasControlIPC.cmdAirplaneOn,
            iTamasControlIPC.cmdAirplaneOff,
            iTamasControlIPC.cmdMobileDataToggle,
            iTamasControlIPC.cmdMobileDataOn,
            iTamasControlIPC.cmdMobileDataOff,
            iTamasControlIPC.cmdDataSIMNext,
            iTamasControlIPC.cmdHotspotToggle,
            iTamasControlIPC.cmdHotspotOn,
            iTamasControlIPC.cmdHotspotOff,
            OTPBridge.event,
            SMSNotificationReadBridge.darwinNotificationName,
        ] {
            CFNotificationCenterAddObserver(
                darwinCenter,
                observerPtr,
                controlObserverCallback,
                notif as CFString,
                nil,
                .deliverImmediately
            )
        }
        vowlan.onAvailabilityChange = { [weak self] availability in
            guard let self else { return }
            self.objectWillChange.send()
            Task { @MainActor [weak self] in await self?.refreshLiveActivityIdle(force: false) }
            if availability.isOnlineForDisplay {
                Task { @MainActor in self.rememberVerifiedDevices() }
            }
            if case let .verified(endpoint, _) = availability,
               let credential = self.credentialForVoWLANEndpoint(endpoint),
               CloudSignalingPreference.isEnabled() {
                let vowlanAPI = iTamasAPI(route: .vowlan(
                    endpoint: endpoint,
                    credential: credential
                ))
                Task {
                    await VoIPPushController.shared.syncRegistration(with: vowlanAPI)
                }
            }
            guard self.currentCallTransport == .vowlan,
                  self.deviceCalls.active == nil,
                  case .unavailable = availability,
                  self.callLifecycleSnapshot.state.representsCall else { return }
            Task { @MainActor [weak self] in await self?.endVoWLANCallAfterPathLoss() }
        }
        vowlan.onDiscoveredAgentsChange = { [weak self] in
            self?.objectWillChange.send()
            Task { @MainActor [weak self] in await self?.refreshLocalDeviceDirectory() }
        }
        vowlan.callInProgress = { [weak self] in
            guard let self else { return false }
            return VoWLANNetworkChangePolicy.preservesCallRoute(
                state: self.callLifecycleSnapshot.state,
                transportLocked: self.currentCallTransport != nil,
                cloudCallActive: IPhoneCloudCallSession.shared.hasActiveCall)
        }
        vowlan.onNetworkRecoveryVerified = { [weak self] in
            guard let self, self.hasStarted,
                  !self.callLifecycleSnapshot.state.representsCall,
                  !IPhoneCloudCallSession.shared.hasActiveCall else { return }
            self.localDevices.refreshAfterNetworkRecovery()
            self.restartPolling()
        }
        vobleHub.objectWillChange.sink { [weak self] _ in self?.notifyObjectWillChangeOnMain() }
            .store(in: &cancellables)
        remoteRelay.objectWillChange.sink { [weak self] _ in self?.notifyObjectWillChangeOnMain() }
            .store(in: &cancellables)
        remoteRelay.onSMS = { [weak self] sms, agentID in
            self?.receiveVoBLESMS(sms, agentID: agentID)
        }
        remoteRelay.onCallState = { [weak self] event in
            self?.handleRemoteRelayCallState(event)
        }
        SmartVoicemailController.shared.onRequestAutoAnswer = { [weak self] callID in
            guard let self else { return }
            guard self.callLifecycleSnapshot.state == .ringing,
                  self.callLifecycleSnapshot.callID == callID else { return }
            SmartVoicemailController.shared.registerCallIDs([
                callID,
                self.presentedDeviceCall?.callID,
                self.presentedDeviceCall.map { self.localPresentationID($0) },
                self.remoteCall?.id,
                self.remoteCall?.androidID,
                self.vobleCalls.currentIdentity?.callID,
                self.remoteRelay.activeCallID
            ])
            await self.answer()
        }
        SmartVoicemailController.shared.onRequestHangup = { [weak self] in
            await self?.hangup()
        }
        remoteRelay.onMetricsUpdated = { [weak self] in
            guard let self else { return }
            self.notifyObjectWillChangeOnMain()
            self.syncControlValues(verify: true)
            self.publishWidgetSnapshot()
            // Force immediate Dynamic Island update when Android pushes Airplane Mode, signal, or battery over Remote Server!
            self.refreshVoBLELiveActivity(force: true, allowGraceBypass: true)
        }
        remoteRelay.onPingHeartbeat = { [weak self] in
            guard let self, self.remoteRelay.isReadyForCommands else { return }
            guard self.remoteRelay.liveActivityPeerID != nil else { return }
            self.refreshVoBLELiveActivity(allowGraceBypass: true)
        }
        remoteRelay.onConnectionChanged = { [weak self] in
            guard let self else { return }
            self.syncBackgroundStandby()
            let remoteReady = self.remoteRelay.isReadyForCommands
            if remoteReady {
                // Cancel any pending/delivered Bluetooth left-behind alert while Remote Server is online!
                let center = UNUserNotificationCenter.current()
                center.removePendingNotificationRequests(withIdentifiers: ["itamas.alert.left_behind"])
                center.removeDeliveredNotifications(withIdentifiers: ["itamas.alert.left_behind"])
                Task { await self.remoteRelay.refreshDeviceInformation() }
            }
            // Only trigger a global AppModel UI refresh when Remote state is actually relevant
            // (or when Bluetooth is not already ready), preventing Settings page refresh jitter!
            if remoteReady || self.voble.state != .ready || self.remoteRelay.preferRemoteOnly {
                self.notifyObjectWillChangeOnMain()
            }
            self.publishWidgetSnapshot()
            if !remoteReady && UIApplication.shared.applicationState != .active {
                self.vobleHub.radio.extendBackgroundWake(seconds: 5.0)
            }
            let bypassGraceForRemoteLoss = self.bluetoothBypassedByRemoteOnly
                || (!remoteReady && Date() >= self.coldLaunchGraceUntil && !self.voble.liveActivityLinkReady)
            self.refreshVoBLELiveActivity(force: true, allowGraceBypass: bypassGraceForRemoteLoss)
        }
        vobleHub.radio.onLinkLost = { [weak self] id in
            guard let self, !self.bluetoothBypassedByRemoteOnly else { return }
            if let selected = self.vobleHub.selectedPeripheralID {
                guard selected == id else { return }
            } else {
                let records = PairedAndroidDeviceStore.records()
                let bound = AndroidAgentBindingPreference.selected() ?? (records.count == 1 ? records.first?.id : nil)
                guard let bound, PairedAndroidDeviceStore.peripheralID(for: bound) == id else { return }
            }
            guard self.vobleHub.sessions[id]?.central.liveActivityLinkReady != true else { return }
            self.publishBLELoss(id)
        }
        vobleHub.onSessionCreated = { [weak self] bundle in self?.configureVoBLESession(bundle) }
        configureVoBLESession(vobleHub.placeholder)
        // PushKit may have reported the call to the cold-launch handler before
        // this model existed. Adopt that exact surviving call before an answer
        // captures lifecycle validity; never replay an ended/replaced UUID.
        if let incoming = callKit.currentIncomingPush,
           callKit.matchesCurrentCall(callID: incoming.callID, uuid: incoming.uuid,
                agentID: incoming.agentID, generation: incoming.generation) {
            callKitDidReceiveIncoming(incoming)
            let session = IPhoneCloudCallSession.shared
            if (ConnectionModePreference.selected() != .bluetooth || incoming.isVirtual),
               callLifecycleSnapshot.callUUID == incoming.uuid,
               session.call?.uuid == incoming.uuid, session.lifecycleState.representsCall {
                _ = applyCallLifecycle(.init(callID: incoming.callID, callUUID: incoming.uuid,
                    generation: incoming.generation, state: session.lifecycleState, source: .relay,
                    timestamp: Date(), traceID: nil, failure: nil))
            } else if (ConnectionModePreference.selected() != .bluetooth || incoming.isVirtual),
                      callLifecycleSnapshot.callUUID == incoming.uuid, callKit.currentCallIsAnswered {
                // CallKit accepting the answer UI does not establish a BLE call.
                // Keep BLE ringing until authenticated Telecom state arrives.
                applyCurrentCallIntent(.active, source: .callKit)
                updateRemoteCallState("active")
            }
        }
    }

    private func publishBLELoss(_ id: UUID?) {
        bleOfflineLiveActivityTask?.cancel()
        bleOfflineLiveActivityTask = nil
        if UIApplication.shared.applicationState != .active {
            vobleHub.radio.extendBackgroundWake(seconds: 6.0)
        }
        if let id, confirmedBLELoss == id {
            // Re-push offline in background in case a prior wake suspended before IPC completed.
            if UIApplication.shared.applicationState != .active {
                refreshVoBLELiveActivity(force: true, allowGraceBypass: true)
            }
            return
        }
        confirmedBLELoss = id
        refreshVoBLELiveActivity(force: true, allowGraceBypass: true)
    }

    private func configureVoBLESession(_ bundle: VoBLEDeviceSession) {
        let central = bundle.central
        central.onSMS = { [weak self, weak central] sms in
            guard let self, let central else { return }
            self.receiveVoBLESMS(sms, agentID: central.authenticatedIdentity)
        }
        central.onFreshRadioSnapshot = { [weak self, weak central] in
            guard let self, let central, central.hasCurrentRadioMetrics else { return }
            // Only the first live reading after a gap bypasses signal coalescing.
            self.refreshVoBLELiveActivity(force: true)
        }
        central.onKeepalive = { [weak self, weak central] in
            guard let self, central?.liveActivityLinkReady == true else { return }
            self.refreshVoBLELiveActivity()
        }
        central.onPeerDisconnecting = { [weak self, weak central] in
            guard let self, let central else { return }
            if self.voble === central {
                self.publishBLELoss(self.vobleHub.selectedPeripheralID)
            } else {
                self.refreshVoBLELiveActivity(force: true)
            }
        }
        central.$state
            .dropFirst()
            .removeDuplicates()
            // @Published emits before mutation; consume on the next main turn.
            .receive(on: DispatchQueue.main)
            .sink { [weak self, weak central] state in
                guard let self, let central, central.state == state else { return }
                self.objectWillChange.send()
                if state == .ready {
                    self.confirmedBLELoss = nil
                    self.handleVoBLEConnectionAlert(connected: true)
                    Task {
                        self.rememberVerifiedDevices()
                        let fallbackTask = Task { @MainActor [weak self, weak central] in
                            try? await Task.sleep(for: .milliseconds(1200))
                            guard !Task.isCancelled, let self, let central,
                                  central.state == .ready, !central.hasCurrentRadioMetrics else { return }
                            self.refreshVoBLELiveActivity(force: true)
                        }
                        await central.refreshDeviceInformation()
                        fallbackTask.cancel()
                        self.refreshVoBLELiveActivity(force: true)
                        await self.flushSeen()
                    }
                } else if state == .scanning || state == .stopped || state == .bluetoothUnavailable
                            || { if case .failed = state { return true }; return false }() {
                    self.handleVoBLEConnectionAlert(connected: false)
                }
                if ConnectionModePreference.selected() == .bluetooth {
                    self.updateBluetoothConnectionPresentation()
                } else if self.hasStarted, self.deviceCalls.active == nil { self.restartPolling() }
                // When BLE just became .ready without fresh radio metrics yet, wait for
                // refreshDeviceInformation() above (up to 1.2s) instead of pushing cells=0,0.
                if state != .ready || central.hasCurrentRadioMetrics {
                    self.refreshVoBLELiveActivity(force: state == .ready)
                }
            }
            .store(in: &cancellables)
        central.$bluetoothSignalLevel
            .dropFirst()
            .removeDuplicates()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refreshVoBLELiveActivity() }
            .store(in: &cancellables)
        central.$deviceInformation
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] information in
                guard let self else { return }
                if let information {
                    PairedAndroidDeviceStore.remember(.init(id: information.agentID,
                        deviceName: information.deviceName, agentKind: information.agentKind))
                    self.pairedDeviceRecords = PairedAndroidDeviceStore.records()
                }
                self.objectWillChange.send()
                self.refreshVoBLELiveActivity()
                self.syncControlValues(verify: true)
                self.publishWidgetSnapshot()
                self.evaluateAndroidBatteryAlert(information?.battery)
                self.evaluateAndroidSignalAlert(slots: information?.radioSlots ?? information?.simSlots,
                                                airplaneMode: information?.airplaneMode)
            }
            .store(in: &cancellables)
        bundle.audio.objectWillChange
            .sink { [weak self] _ in self?.notifyObjectWillChangeOnMain() }
            .store(in: &cancellables)
        configureVoBLECallCoordinator(bundle)
    }

    private func configureVoBLECallCoordinator(_ bundle: VoBLEDeviceSession) {
        let calls = bundle.calls
        let central = bundle.central
        calls.onEarlyPlayback = { [weak self, weak calls] in
            guard let self, let calls, let identity = calls.currentIdentity,
                  calls.mediaPermission(identity), calls.earlyMediaAudible else { return }
            self.audio.stopCallTone(deactivateSession: false)
        }
        calls.onEarlyMediaEnded = { [weak self] in
            guard let self, self.callLifecycleSnapshot.state == .connecting,
                  !self.carrierEarlyMediaAudible else { return }
            self.updateOwnedPrimaryAlerts(self.remoteCall ?? self.pendingOutgoingCall)
        }
        calls.onOutgoingIntent = { [weak self, weak central] identity in
            self?.vobleHub.setCallActive(true)
            self?.applyVoBLEState(identity: identity, state: .connecting, agentID: central?.authenticatedIdentity)
        }
        calls.mediaPermission = { [weak self, weak central] identity in
            guard let self, let agentID = central?.authenticatedIdentity,
                  let key = self.deviceCalls.key(agentID: agentID, callID: identity.callID) else { return false }
            return self.deviceCalls.active == key && self.deviceCallContext.media.owner == key
                && self.lockedCallTransport?.transport == .bluetooth
        }
        calls.audioSessionContext = { [weak self] in
            guard let self else { return (true, false) }
            return (self.callKit.managesCurrentCall, self.callKit.audioSessionIsActive)
        }
        calls.onIncoming = { [weak self, weak central] call in
            guard let self, let agentID = central?.authenticatedIdentity else { return }
            self.vobleHub.setCallActive(true)
            _ = self.receiveOwnedCallEvent(DeviceCallEvent(agentID: agentID, callID: call.callID,
                state: .ringing, transport: .bluetooth, transportEpoch: central?.transportEpoch ?? 0,
                backendGeneration: call.generation, number: call.number))
        }
        calls.onState = { [weak self, weak central] identity, state in
            self?.vobleHub.setCallActive(!(state.isTerminal || state == .ending))
            // A session that is still re-authenticating has no ready backend.
            // Only terminal/ending handoffs may use recoverableIdentity; a
            // ringing/active event there would create a sticky presentation
            // with no route to answer it.
            let authenticated = central?.authenticatedIdentity
            let recoverable = (state == .ending || state.isTerminal) ? central?.recoverableIdentity : nil
            self?.applyVoBLEState(identity: identity, state: state, agentID: authenticated ?? recoverable)
        }
        calls.onDisplacedEnded = { [weak self, weak central] identity in
            self?.finishVoBLECall(identity, agentID: central?.authenticatedIdentity ?? central?.recoverableIdentity)
        }
        calls.onEnded = { [weak self, weak central] identity in
            self?.vobleHub.setCallActive(false)
            self?.finishVoBLECall(identity, agentID: central?.authenticatedIdentity ?? central?.recoverableIdentity)
        }
        calls.onError = { [weak self] message in
            self?.vobleHub.setCallActive(false)
            self?.errorMessage = message
        }
    }

    private func applyVoBLEState(identity: VoBLECallIdentity, state: CallLifecycleState, agentID: String?) {
        guard let agentID else { return }
        let owned = deviceCallRouter.route(for: identity.uuid)
        let provisional = owned.flatMap { route -> String? in
            guard route.key.agentID == agentID, let previous = deviceCalls.latestEvent(for: route.key),
                  previous.callID != identity.callID, previous.state == .connecting else { return nil }
            return previous.callID
        }
        let epoch = vobleHub.retainedBundle(for: agentID)?.central.transportEpoch ?? 0
        _ = receiveOwnedCallEvent(.init(agentID: agentID, callID: identity.callID,
            replacesCallID: provisional, state: state, transport: .bluetooth, transportEpoch: epoch,
            backendGeneration: identity.generation, number: identity.number, direction: identity.direction,
            slotIndex: identity.slotIndex))
        let key = deviceCalls.key(agentID: agentID, callID: identity.callID)
        let adopted = key != nil && deviceCalls.latestEvent(for: key!)?.state == state
        Task { await AgentVerboseTraceRecorder.shared.recordEvent(source: "ios", category: "voble",
            phase: "call_state", title: "Bluetooth Call Identity Link",
            fields: ["state": state.rawValue, "generation": String(identity.generation),
                     "epoch": String(epoch), "alias": String(provisional != nil),
                     "adopted": String(adopted), "provisional": String(identity.isProvisional)],
            isFailure: !adopted) }
    }

    private func applyLegacyVoBLEState(identity: VoBLECallIdentity, state: CallLifecycleState, agentID: String?) {
        guard let agentID else { return }
        let provisionalID = !identity.isProvisional
            && callLifecycleSnapshot.callID != identity.callID
            && callLifecycleSnapshot.callUUID == identity.uuid
            ? callLifecycleSnapshot.callID : nil
        let event = DeviceCallEvent(agentID: agentID, callID: identity.callID,
            replacesCallID: provisionalID, state: state, transport: .bluetooth,
            transportEpoch: 1, backendGeneration: identity.generation,
            number: identity.number, direction: identity.direction)
        _ = receiveDeviceCallEvent(event, presentation: CallLifecycleEvent(
            callID: identity.callID, callUUID: identity.uuid,
            generation: identity.generation, state: state, source: .agent,
            timestamp: Date(), traceID: "voble-\(identity.generation)-\(state.rawValue)",
            failure: nil))
        guard let key = deviceCalls.key(agentID: agentID, callID: identity.callID),
              deviceCallCanPresent(key), callLifecycleSnapshot.callUUID == identity.uuid else { return }
        if let lockedCallTransport, lockedCallTransport.transport != .bluetooth { return }
        if identity.isProvisional, identity.direction == "outgoing" { _ = activateDeviceCall(key) }
        currentCallTransport = .bluetooth
        lockedCallTransport = LockedCallTransport(
            transport: .bluetooth, generation: identity.generation)
        let record = CallRecord(
            id: identity.callID, index: 0, direction: identity.direction,
            state: state.callRecordState, number: identity.number,
            startedAt: Date(), updatedAt: Date(), endedAt: nil, missed: false)
        remoteCall = record
        // CallKit must only bind Android's authoritative Telecom ID. Binding
        // iOS's temporary dial ID makes the subsequent adoption end the call.
        if !identity.isProvisional {
            callKit.synchronize(
                call: record, previous: nil,
                callerName: identity.number.map { contacts.displayName(for: $0) })
            if state == .active { callKit.reportCurrentOutgoingConnected() }
        }
        WatchCallCoordinator.shared.publish(
            call: record, previous: nil,
            callerName: identity.number.map { contacts.displayName(for: $0) },
            transport: "bluetooth")
        refreshVoBLELiveActivity()
    }

    private func finishVoBLECall(_ identity: VoBLECallIdentity, agentID: String?) {
        guard let agentID else { return }
        _ = receiveOwnedCallEvent(.init(agentID: agentID, callID: identity.callID, state: .ended,
            transport: .bluetooth, transportEpoch: vobleHub.retainedBundle(for: agentID)?.central.transportEpoch ?? 0,
            backendGeneration: identity.generation, number: identity.number, direction: identity.direction,
            slotIndex: identity.slotIndex, disconnectCode: identity.disconnectCode,
            disconnectReason: identity.disconnectReason))
    }

    private func finishLegacyVoBLECall(_ identity: VoBLECallIdentity, agentID: String?) {
        guard let agentID,
              let key = deviceCalls.key(agentID: agentID, callID: identity.callID) else { return }
        let mayFinishPresentation = deviceCallCanPresent(key)
        deviceCalls.finish(key)
        guard mayFinishPresentation else { return }
        guard callLifecycleSnapshot.callUUID == identity.uuid,
              callLifecycleSnapshot.generation == identity.generation else { return }
        let provisionalID = callLifecycleSnapshot.callID != identity.callID
            ? callLifecycleSnapshot.callID : nil
        let previous = remoteCall ?? CallRecord(
            id: identity.callID, index: 0, direction: identity.direction,
            state: callLifecycleSnapshot.state.callRecordState, number: identity.number,
            startedAt: Date(), updatedAt: Date(), endedAt: Date(), missed: false)
        let userEndedOnPhone = wasCallLocallyEnded(key: key, callID: identity.callID, backendID: previous.androidID)
        let handledByVoicemail = previous.direction == "incoming"
            && SmartVoicemailController.shared.wasHandledByVoicemail(callIDs: [
                identity.callID, key.callID, localPresentationID(key),
                previous.id, previous.androidID, provisionalID
            ])
        let wasMissed = previous.direction == "incoming" && previous.connectedAt == nil
            && previous.state != "active" && previous.state != "held" && !userEndedOnPhone
        let ended = CallRecord(
            id: identity.callID, index: previous.index, direction: previous.direction,
            state: "ended", number: previous.number, startedAt: previous.startedAt,
            updatedAt: Date(), endedAt: Date(),
            missed: handledByVoicemail || (!userEndedOnPhone && (previous.missed || wasMissed)),
            connectedAt: handledByVoicemail ? nil : previous.connectedAt, androidID: identity.callID,
            sourceAgentID: agentID, slotIndex: identity.slotIndex)
        _ = persistDeviceHistory([ended], agentID: agentID)
        guard applyCallLifecycle(CallLifecycleEvent(
            callID: identity.callID, callUUID: identity.uuid,
            generation: identity.generation, state: .ended, source: .agent,
            timestamp: Date(), traceID: "voble-\(identity.generation)-ended", failure: nil),
            replacingProvisionalCallID: provisionalID) else { return }
        deviceCalls.finish(key)
        if presentedDeviceCall == key { presentedDeviceCall = nil }
        remoteCall = nil
        callKit.synchronize(call: nil, previous: ended, callerName: nil)
        WatchCallCoordinator.shared.publish(
            call: nil, previous: ended, callerName: nil, transport: "bluetooth")
        refreshVoBLELiveActivity()
        clearLockedTransport()
        backgroundStandby.resumeAfterCall()
    }

    private func refreshVoBLELiveActivity(force: Bool = false, allowGraceBypass: Bool = false) {
        final class DisconnectBGToken: @unchecked Sendable {
            var id: UIBackgroundTaskIdentifier = .invalid
            @MainActor func endIfNeeded() {
                if id != .invalid {
                    UIApplication.shared.endBackgroundTask(id)
                    id = .invalid
                }
            }
        }
        let bgToken = DisconnectBGToken()
        if allowGraceBypass && UIApplication.shared.applicationState != .active {
            bgToken.id = UIApplication.shared.beginBackgroundTask(withName: "iTamas.LiveActivityDisconnect") {
                Task { @MainActor in bgToken.endIfNeeded() }
            }
        }
        Task { [weak self] in
            defer { bgToken.endIfNeeded() }
            guard let self else { return }
            // Resolve NOW, not when this task was queued. A captured active
            // record must never overwrite a later hangup or replacement call.
            let call = self.lifecycleRecord(from: self.remoteCall)
                ?? self.lifecycleRecord(from: self.activeCall)
            let bleState = self.voble.state
            let bluetoothReady = !self.bluetoothBypassedByRemoteOnly && self.voble.liveActivityLinkReady
            let remoteReady = self.remoteRelay.isReadyForCommands
            if bluetoothReady { self.confirmedBLELoss = nil }
            let lossKnown = self.confirmedBLELoss != nil
                && (self.vobleHub.selectedPeripheralID == nil || self.confirmedBLELoss == self.vobleHub.selectedPeripheralID)
            if bluetoothReady || remoteReady || call != nil || lossKnown {
                self.bleOfflineLiveActivityTask?.cancel()
                self.bleOfflineLiveActivityTask = nil
            } else if !allowGraceBypass && !self.bluetoothBypassedByRemoteOnly {
                let inColdLaunchGrace = Date() < self.coldLaunchGraceUntil
                    && !PairedAndroidDeviceStore.records().isEmpty
                    && !BridgeUserConnection.paused
                switch bleState {
                case .connecting, .connected, .authenticating, .scanning:
                    // Background BLE relaunches (~1.1s) and self-healing GATT reconnects (~1.8s)
                    // must never flash Offline on Dynamic Island.
                    if self.bleOfflineLiveActivityTask == nil {
                        let isActivelyHandshaking = bleState != .scanning
                        let graceSeconds: Double = isActivelyHandshaking
                            ? (self.appIsActive ? 1.5 : 2.5)
                            : (self.appIsActive ? 1.0 : 2.0)
                        if !self.appIsActive {
                            self.vobleHub.radio.extendBackgroundWake(seconds: graceSeconds + 1.5)
                        }
                        self.bleOfflineLiveActivityTask = Task { @MainActor [weak self] in
                            try? await Task.sleep(for: .seconds(graceSeconds))
                            guard !Task.isCancelled, let self else { return }
                            self.bleOfflineLiveActivityTask = nil
                            let bleStillReady = !self.bluetoothBypassedByRemoteOnly && self.voble.liveActivityLinkReady
                            if !bleStillReady && !self.remoteRelay.isReadyForCommands {
                                self.refreshVoBLELiveActivity(force: true, allowGraceBypass: true)
                            }
                        }
                    }
                    return
                case .stopped where inColdLaunchGrace,
                     .bluetoothUnavailable where inColdLaunchGrace:
                    // During the first moments after iOS relaunches the app in the background
                    // following a Recents swipe, CBCentralManager may briefly report .stopped
                    // or .bluetoothUnavailable before willRestoreState fires. Hold cleanly!
                    if self.bleOfflineLiveActivityTask == nil {
                        let remaining = min(3.5, max(1.5, self.coldLaunchGraceUntil.timeIntervalSinceNow))
                        self.vobleHub.radio.extendBackgroundWake(seconds: remaining + 1.5)
                        self.bleOfflineLiveActivityTask = Task { @MainActor [weak self] in
                            try? await Task.sleep(for: .seconds(remaining))
                            guard !Task.isCancelled, let self else { return }
                            self.bleOfflineLiveActivityTask = nil
                            let bleStillReady = !self.bluetoothBypassedByRemoteOnly && self.voble.liveActivityLinkReady
                            if !bleStillReady && !self.remoteRelay.isReadyForCommands {
                                self.refreshVoBLELiveActivity(force: true, allowGraceBypass: true)
                            }
                        }
                    }
                    return
                case .stopped, .bluetoothUnavailable, .failed, .ready:
                    self.bleOfflineLiveActivityTask?.cancel()
                    self.bleOfflineLiveActivityTask = nil
                }
            }
            // A BLE state notification may arrive while another transport owns the
            // call. Never relabel an already locked VoWLAN/cloud call as VoBLE.
            let activeTransport: iTamasCallActivityAttributes.ContentState.Transport? = {
                guard let callTransport = self.lockedCallTransport?.transport
                    ?? self.currentCallTransport else { return nil }
                switch callTransport {
                case .vowlan: return .vowlan
                case .bluetooth: return .bluetooth
                case .cloud: return .cloud
                }
            }()
            let transport = call == nil
                ? self.liveActivityTransport
                : (activeTransport ?? self.liveActivityTransport)
            let localRouteReady: Bool
            switch transport {
            case .bluetooth:
                localRouteReady = bluetoothReady
            case .vowlan:
                localRouteReady = self.vowlan.availability.isOnlineForDisplay
            case .cloud, nil:
                localRouteReady = false
            }
            let cloudReady = self.remoteRelay.enabled ? self.remoteRelay.liveActivityPeerID != nil
                : (transport == .cloud && CloudModePreference.isEnabled()
                    && (self.cloudAgentStatus?.cloudOnline == true || call != nil))
            await self.liveActivity.update(
                call: call,
                callerName: call?.number.map { self.contacts.displayName(for: $0) },
                moduleOnline: localRouteReady,
                cloudOnline: cloudReady,
                transport: transport,
                radio: nil,
                agent: self.liveActivityAgentSnapshot,
                appIsActive: self.appIsActive,
                force: force)
        }
    }

    func start(sceneIsActive: Bool) {
        guard !hasStarted else { return }
        hasStarted = true
        appIsActive = sceneIsActive
        let storedLowPowerValue = UserDefaults.standard.object(forKey: lowPowerModeKey) as? Bool
        lowPowerModeEnabled = storedLowPowerValue ?? true
        liveActivity.setEnabled(LiveActivityVisibilityPreference.isEnabled())
        syncBackgroundStandby()
        if sceneIsActive {
            requestMicrophoneOnForegroundIfNeeded()
            startCloudStatusQueryIfNeeded()
            // Full history & contact-photo hydration runs ONLY on foreground launch;
            // running CNContactThumbnailImageData enumeration in cold background wakes
            // spikes RAM past iOS's strict background Jetsam limit and causes crash loops!
            restoreLocalHistory()
            OTPBridge.publishMessages(Array(messages.prefix { $0.timestamp > Date().addingTimeInterval(-300) }))
            updateApplicationIconBadge()
            ensureBadgeAuthorizationIfNeeded()
            Task { await flushSeen() }
            Task { await contacts.loadIfAuthorized() }
            if IncomingCallPresentationRequest.isPending() { presentCurrentCallInApp() }
            presentManagedCallAfterForegroundTransition()
            refreshVoBLELiveActivity()
            publishWidgetSnapshot()
        } else {
            // Lean cold-background path: restore minimal history off the critical BLE launch tick
            // without loading contact thumbnails or hammering WidgetKit/Cloud endpoints.
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(450)) { [weak self] in
                guard let self, self.messages.isEmpty, self.callHistory.isEmpty else { return }
                self.restoreLocalHistory()
            }
        }
        let startPolicy = ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected())
        if !sceneIsActive && startPolicy.startsBluetooth && !BridgeUserConnection.paused {
            coldLaunchGraceUntil = Date().addingTimeInterval(3.5)
        }
        if startPolicy.startsBluetooth && !BridgeUserConnection.paused {
            vobleHub.setApplicationIsBackground(!sceneIsActive)
            vobleHub.start()
        }
        remoteRelay.startIfEnabled()
        restartPolling()
    }

    /// Drop the old connection every time you come back from the lock screen or background, avoiding the pre-dormant timeout overwriting the new state.
    func didBecomeActive() {
        appIsActive = true
        if messages.isEmpty && callHistory.isEmpty {
            restoreLocalHistory()
        }
        if #available(iOS 18, *) {
            reconcileAutoFillReads()
            OTPBridge.clean()
            OTPBridge.publishMessages(Array(messages.prefix { $0.timestamp > Date().addingTimeInterval(-300) }))
        }
        if LiveActivityVisibilityPreference.isEnabled() {
            liveActivity.setEnabled(true)
            VoIPPushController.shared.setLiveActivityEnabled(true)
            refreshVoBLELiveActivity(force: true)
        }
        vobleHub.setApplicationIsBackground(false)
        ensureBadgeAuthorizationIfNeeded()
        consumePendingNotificationReads()
        refreshHistoryAttention()
        if voble.state == .ready { Task { await voble.refreshDeviceInformation() } }
        syncBackgroundStandby()
        remoteRelay.startIfEnabled()
        if remoteRelay.isConnected { remoteRelay.measurePingNow() }
        if remoteRelay.isReadyForCommands { Task { await remoteRelay.refreshDeviceInformation() } }
        if #available(iOS 18.0, *) {
            syncControlValues(force: true)
            ControlCenter.shared.reloadAllControls()
        }
        let discoveryWasAlreadyStarted = initialPermissionCoordinator.didStartDiscovery
        let callWasActive = callLifecycleSnapshot.state.representsCall
            || IPhoneCloudCallSession.shared.hasActiveCall
            || vobleCalls.currentIdentity != nil
        let selectedMode = ConnectionModePreference.selected()
        requestMicrophoneOnForegroundIfNeeded()
        startCloudStatusQueryIfNeeded()
        if discoveryWasAlreadyStarted {
            VoIPPushController.shared.resumeRegistrationAfterForeground()
            if AppForegroundRecoveryPolicy.shouldRestartVoWLAN(
                mode: selectedMode, callActive: callWasActive
            ) {
                Task { await vowlan.refreshAfterForeground() }
            }
            // VoBLE is the persistent standby/control link; keep it alive even
            // when the selected mode is VoWLAN or cloud.
            vobleHub.start()
        }
        Task {
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "ios", category: "lifecycle", phase: "foreground",
                title: "App Back to Front Desk",
                fields: [
                    "call_active": callWasActive ? "true" : "false",
                    "mode": selectedMode.rawValue,
                    "vowlan": voWLANAvailabilityLabel,
                    "discovery_started": discoveryWasAlreadyStarted ? "true" : "false",
                ]
            )
        }
        eventStreamSupported = nil
        eventRevision = AgentEventCursor.initial
        localDevices.refreshAfterForeground()
        consecutivePollFailures = 0
        isReconnecting = false
        backgroundStandby.setApplicationIsBackground(false)
        guard hasStarted else {
            start(sceneIsActive: true)
            return
        }
        // Apps may be awakened by PushKit/Backstage tasks before they are unlocked for the first time, when protected files will temporarily read empty.
        // Go back to the front desk and reassemble, can’t let the early empty read override the persistent record in the phone.
        restoreLocalHistory()
        consumePendingNotificationReads()
        Task { await flushSeen() }
        Task { await contacts.loadIfAuthorized() }
        if IncomingCallPresentationRequest.isPending() { presentCurrentCallInApp() }
        presentManagedCallAfterForegroundTransition()
        // Card expiry is presentation-only; never change connectivity or the
        // PushKit/CallKit lifecycle to restore the foreground presentation.
        refreshVoBLELiveActivity(force: true)
        publishWidgetSnapshot()
        restartPolling()
    }

    var usesVoBLEStandby: Bool {
        VoBLEStandbyPolicy.usesBluetooth(mode: ConnectionModePreference.selected(),
            remoteOnly: bluetoothBypassedByRemoteOnly)
    }

    private func syncBackgroundStandby() {
        let relayConfigured = remoteRelay.enabled
            && !remoteRelay.serverURL.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let native = usesVoBLEStandby
        // Apply both reasons in one pass so a stale preference cannot start the player
        // between reading the user's mode and reading the relay configuration.
        backgroundStandby.setEnabled(hasStarted && VoBLEStandbyPolicy.needsPlayback(
            native: native, manual: BackgroundStandbyPreference.isEnabled(), relay: relayConfigured))
        vobleHub.setEventDrivenStandby(native)
    }

    func willResignActive() {
        syncBackgroundStandby()
        backgroundStandby.prepareForBackground()
    }

    func didEnterBackground() {
        appIsActive = false
        updateApplicationIconBadge()
        Task {
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "ios", category: "lifecycle", phase: "background",
                title: "App in the background",
                fields: ["vowlan": voWLANAvailabilityLabel,
                         "cloud": CloudModePreference.isEnabled() ? "enabled" : "disabled"]
            )
        }
        vobleHub.setApplicationIsBackground(true)
        cloudStatusRefreshTask?.cancel()
        cloudStatusRefreshTask = nil
        cloudStatusRefreshGeneration &+= 1
        lastCloudStatusRefresh = .distantPast
        syncBackgroundStandby()
        backgroundStandby.setApplicationIsBackground(true)
        moduleMetadataTask?.cancel()
        moduleMetadataTask = nil
        restartPolling()
    }

    private var voWLANAvailabilityLabel: String {
        switch vowlan.availability {
        case .unpaired: return "unpaired"
        case .discovering: return "discovering"
        case .discovered: return "discovered"
        case .verified: return "verified"
        case .unavailable: return "unavailable"
        }
    }

    private func requestMicrophoneOnForegroundIfNeeded() {
        guard initialPermissionTask == nil,
              appIsActive else { return }
        initialPermissionTask = Task { [weak self] in
            guard let self else { return }
            await self.initialPermissionCoordinator.requestIfNeeded(
                isForeground: { self.appIsActive },
                microphoneIsUndetermined: { self.audio.microphonePermissionIsUndetermined },
                requestMicrophone: { _ = await self.audio.requestMicrophonePermission() },
                startDiscovery: {
                    let policy = ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected())
                    if policy.startsVoWLAN { self.vowlan.startBrowsing() }
                    // Pairing/standby keeps BLE independent of the selected mode.
                    self.vobleHub.start()
                },
                requestNotifications: { self.incomingNotifier.requestAuthorization() }
            )
            self.initialPermissionTask = nil
        }
    }

    func setBackgroundStandbyEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: backgroundStandbyKey)
        syncBackgroundStandby()
    }

    func setLowPowerModeEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: lowPowerModeKey)
        lowPowerModeEnabled = enabled
        // Instantly rebuild polling tasks, leaving users without waiting for the old sleep cycle to end after switching.
        if hasStarted { restartPolling() }
    }

    func setLiveActivityEnabled(_ enabled: Bool) {
        UserDefaults.standard.set(enabled, forKey: LiveActivityVisibilityPreference.key)
        liveActivity.setEnabled(enabled)
        VoIPPushController.shared.setLiveActivityEnabled(enabled)
        if enabled {
            cloudStatusRefreshTask?.cancel()
            cloudStatusRefreshTask = nil
            cloudStatusRefreshGeneration &+= 1
            lastCloudStatusRefresh = .distantPast
            startCloudStatusQueryIfNeeded()
            if ConnectionModePreference.selected() == .bluetooth {
                refreshVoBLELiveActivity(force: true)
            } else {
                Task { [weak self] in
                    guard let self else { return }
                    await self.cloudStatusRefreshTask?.value
                    guard LiveActivityVisibilityPreference.isEnabled() else { return }
                    let call = self.lifecycleRecord(from: self.activeCall ?? self.remoteCall)
                    await self.liveActivity.update(
                        call: call,
                        callerName: call.map { self.contacts.displayName(for: $0.number) },
                        moduleOnline: self.isOnline,
                        cloudOnline: CloudModePreference.isEnabled()
                            && self.cloudAgentStatus?.cloudOnline == true,
                        transport: self.liveActivityTransport,
                        radio: self.modemStatus,
                        agent: self.liveActivityAgentSnapshot,
                        appIsActive: self.appIsActive,
                        force: true
                    )
                }
            }
        }
    }

    func setLocalModeEnabled(_ enabled: Bool) {
        setCloudSignalingEnabled(!enabled)
    }

    func setCloudSignalingEnabled(_ enabled: Bool) {
        CloudSignalingPreference.set(enabled)
        VoIPPushController.shared.setSignalingEnabled(enabled)
        if enabled {
            UIApplication.shared.registerForRemoteNotifications()
            Task { [weak self] in
                guard let self else { return }
                if let (api, _) = await self.readyVoWLANRoute() {
                    await VoIPPushController.shared.syncRegistration(with: api)
                } else {
                    await VoIPPushController.shared.syncRegistration()
                }
            }
        }
        Task { [weak self] in
            guard let self, let (api, _) = await self.readyVoWLANRoute() else { return }
            try? await api.setPushCloudEnabled(enabled)
        }
    }

    private func releaseInactiveLocalTransports() {
        guard !deviceCallRouter.hasPendingTermination else { return }
        // Do not tear down VoBLE here: the BLE link is kept across mode changes
        // and reconnects independently of the active VoWLAN/cloud route.
        let policy = ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected())
        if !policy.startsVoWLAN, !(deviceCalls.active != nil && currentCallTransport == .vowlan) {
            localDevices.stop()
        }
    }

    func disconnectBluetoothOnly() {
        BridgeUserConnection.paused = true
        vobleHub.stop()
        refreshVoBLELiveActivity(force: true, allowGraceBypass: true)
        publishWidgetSnapshot()
        objectWillChange.send()
    }

    func forceForgetAllBluetoothDevices() async {
        guard !callLifecycleSnapshot.state.representsCall else { return }
        let knownIDs = PairedAndroidDeviceStore.records().map(\.id)
        for id in knownIDs {
            PairedAndroidDeviceStore.forget(id)
            SMSSIMPreference.forget(agentID: id)
            vowlan.forget(id)
        }
        AndroidAgentBindingPreference.set(nil)
        CloudAgentTargetStore.forget()
        pairedDeviceRecords = PairedAndroidDeviceStore.records()
        BridgeUserConnection.paused = false
        await vobleHub.forceForgetAllBluetooth()
        refreshVoBLELiveActivity(force: true, allowGraceBypass: true)
        publishWidgetSnapshot()
        objectWillChange.send()
    }

    func disconnectBridgeConnection() {
        if callLifecycleSnapshot.state.representsCall {
            Task { await hangup(); finishBridgeDisconnect() }
        } else { finishBridgeDisconnect() }
    }
    private func finishBridgeDisconnect() {
        BridgeUserConnection.paused = true
        pollingGeneration &+= 1; pollingTask?.cancel(); pollingTask = nil
        callUpdateWork.cancel()
        audio.deactivate()
        localDevices.stop()
        vobleHub.stop()
        vowlan.disconnectByUser()
        isOnline = false; isReconnecting = false
        connectionMessage = L10n.t("Disconnected")
        objectWillChange.send()
    }
    func resumeBridgeConnection(_ mode: iTamasConnectionMode) {
        BridgeUserConnection.paused = false
        setConnectionMode(mode)
    }

    func setConnectionMode(_ mode: iTamasConnectionMode) {
        ConnectionModePreference.set(mode)
        syncBackgroundStandby()
        // Explicit cloud/automatic media needs Relay signaling; VoWLAN keeps
        // whatever notification choice the user made.
        if mode == .cloud || mode == .automatic {
            CloudSignalingPreference.set(true)
        }
        eventStreamSupported = nil
        let policy = ConnectionModeRuntimePolicy(mode: mode)
        if policy.startsVoWLAN { localDevices.start() }
        else if !deviceCallRouter.hasPendingTermination {
            localDevices.stop(except: currentCallTransport == .vowlan ? deviceCalls.active?.agentID : nil)
        }
        _ = vobleMode.activate(mode)
        cloudStatusRefreshTask?.cancel()
        cloudStatusRefreshTask = nil
        cloudStatusRefreshGeneration &+= 1
        lastCloudStatusRefresh = .distantPast
        if !CloudSignalingPreference.isEnabled() {
            cloudAgentStatus = nil
            cloudAgentDirectory = nil
            lastCloudStatusReceivedAt = .distantPast
        }
        callKit.setEnabled(policy.usesCallKit || deviceCalls.active != nil)
        // Media mode never turns APNs/PushKit off. Signaling is independent.
        VoIPPushController.shared.setSignalingEnabled(CloudSignalingPreference.isEnabled())
        WatchCallCoordinator.shared.refreshMediaPolicy()
        if CloudSignalingPreference.isEnabled() {
            Task { [weak self] in
                guard let self, let (api, _) = await self.readyVoWLANRoute() else { return }
                try? await api.setPushCloudEnabled(true)
            }
        }
        if policy.startsVoWLAN {
            vowlan.restartBrowsing()
            Task { await vowlan.probeNow() }
        } else {
            vowlan.stopBrowsing()
        }
        if policy.startsCloud { startCloudStatusQueryIfNeeded() }
        objectWillChange.send()
        refreshVoBLELiveActivity()
        if hasStarted { restartPolling() }
    }

    private func updateBluetoothConnectionPresentation() {
        if BridgeUserConnection.paused {
            isOnline = false; isReconnecting = false; connectionMessage = L10n.t("Disconnected"); return
        }
        let ready = voble.state == .ready
        if isOnline { isOnline = false }
        if isReconnecting != !ready { isReconnecting = !ready }
        let message = ready ? "Bluetooth Agent is connected" : "Connecting to Bluetooth Agent"
        if connectionMessage != message { connectionMessage = message }
        consecutivePollFailures = 0
        eventStreamSupported = nil
    }

    func restartPolling() {
        callUpdateWork.cancel()
        pollingGeneration &+= 1
        let generation = pollingGeneration
        pollingTask?.cancel()
        pollingTask = nil
        guard !BridgeUserConnection.paused else { return }
        guard AppRefreshPolicy.shouldRunAgentPolling(mode: ConnectionModePreference.selected()) else {
            updateBluetoothConnectionPresentation()
            return
        }
        pollingTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll(generation: generation)
                guard let delay = self?.nextPollingDelay else { return }
                try? await Task.sleep(for: .seconds(delay))
            }
        }
    }

    /// Agent aligns with its 1-second AT poll while online; retreats offline to avoid continuously waking up phone and network stack when disconnected.
    private var nextPollingDelay: TimeInterval {
        if !isOnline, boundBluetoothReady { return appIsActive ? 1 : (lowPowerModeEnabled ? 10 : 2) }
        if consecutivePollFailures > 0 {
            let maximumDelay: TimeInterval = appIsActive ? 3 : 30
            return min(maximumDelay, pow(2, Double(consecutivePollFailures - 1)))
        }
        if !appIsActive {
            // The long poll itself waits for up to 15 seconds; only a short time to give out execution.
            if eventStreamSupported == true { return 0.1 }
            return lowPowerModeEnabled ? 10 : 2
        }
        if eventStreamSupported == true { return 0.1 }
        return 1
    }

    func stop() {
        cancelDisconnectCue()
        for job in pushResolutionJobs.values { job.cancel() }
        pushResolutionJobs.removeAll()
        pushResolutionAttempts.removeAll()
        earlyMediaTask?.cancel(); earlyMediaTask = nil
        localDirectoryRefresh?.cancel()
        localDevices.stop()
        callUpdateWork.cancel()
        localAudioStartup.cancel()
        pollingGeneration &+= 1
        pollingTask?.cancel()
        pollingTask = nil
        moduleMetadataTask?.cancel()
        moduleMetadataTask = nil
        audio.deactivate()
        backgroundStandby.setEnabled(false)
        Task { await liveActivity.stop() }
        if let samsungAPI = verifiedVoWLANAPI() {
            Task { try? await samsungAPI.setAudioHostEnabled(false) }
        }
        vobleHub.stop()
    }

    private func poll(generation: Int) async {
        guard !BridgeUserConnection.paused else { return }
        let selectedMode = ConnectionModePreference.selected()
        let preferredRoute = (callLifecycleSnapshot.state.representsCall ? currentCallTransport : nil) ?? DialRouteSelector.preferred(
            mode: selectedMode,
            vowlanReady: verifiedVoWLANAPI() != nil,
            bluetoothReady: boundBluetoothReady,
            cloudReady: boundCloudReady
        )
        if selectedMode == .bluetooth || (preferredRoute == .bluetooth && selectedMode != .localDual) {
            // isOnline refers to the HTTP Agent link, cannot be disguised with BLE ready, otherwise it will reuse the invalid
            // VoWLAN caches and sends the next autodialing incorrectly back to the old IP.
            updateBluetoothConnectionPresentation()
            return
        }
        do {
            let result = try await nextAgentEvent()
            let status = result.call
            guard !Task.isCancelled, generation == pollingGeneration else { return }
            let canonicalSource = result.agentID.flatMap { source in
                localDevices.metadata(for: source)?.canonicalCallIDs == true ? source : nil
            }
            if ownsLocalCallPresentation || canonicalSource != nil {
                // The per-device subscription owns call presentation. Unified
                // polling remains for SMS/metadata, not a second global call path.
                // A health revalidation may temporarily hide canonical metadata.
                // A receipt-bound terminal still owns its cleanup; do not discard
                // it merely because discovery is currently unavailable.
                if let source = result.agentID {
                    for call in status.history ?? [] where call.isTerminal {
                        _ = applyAgentCallRecord(call, forcedState: .ended, agentID: source)
                    }
                    if let call = status.active, canonicalSource != nil || call.isTerminal {
                        _ = applyAgentCallRecord(call, agentID: source)
                    }
                }
                // Directory delivers history for every authenticated peer and
                // acknowledges it only on the API that produced the snapshot.
                isOnline = true; isReconnecting = false; consecutivePollFailures = 0
                lastSuccessfulLocalAPI = result.api
                if result.smsChanged {
                    await synchronizeSMS(from: result)
                }
                if AppRefreshPolicy.shouldRefreshSupplementalState(appIsActive: appIsActive) {
                    scheduleModuleMetadataRefresh(generation: generation, api: result.api)
                }
                return
            }
            let previousCall = activeCall
            let confirmedEndedCall = previousCall.flatMap { previous in
                status.history?.first { $0.id == previous.id && ($0.endedAt != nil || $0.state == "ended" || $0.state == "failed") }
            }
            let acceptedActiveLifecycle: Bool
            if let ended = confirmedEndedCall {
                acceptedActiveLifecycle = false
                _ = applyAgentCallRecord(ended, forcedState: .ended, agentID: result.agentID)
            } else if let active = status.active {
                acceptedActiveLifecycle = applyAgentCallRecord(active, agentID: result.agentID)
            } else {
                acceptedActiveLifecycle = false
            }
            if let active = status.active, acceptedActiveLifecycle,
               !callLifecycleSnapshot.state.isTerminal {
                observedCallLocalAPI = (callID: active.id, service: result.api)
                // The agent state and the unified lifecycle really converge to remove the temporary callout page.
                // Otherwise, the late arrival of the previous ending will cause users to drop back to the dial page after a few seconds.
                if acceptedActiveLifecycle || callLifecycleSnapshot.callID == active.id {
                    pendingOutgoingCall = nil
                }
                if activeCall != active { activeCall = active }
            } else if confirmedEndedCall != nil, activeCall != nil {
                activeCall = nil
                observedCallLocalAPI = nil
            }
            if let active = status.active {
                if remoteCall?.id == active.id { remoteCall = nil }
                if callPresentationSurface == nil,
                   !callLifecycleStore.suppressesPresentation(callID: active.id) {
                    callPresentationSurface = appIsActive ? .app : .system
                }
            } else if previousCall != nil,
                      callLifecycleSnapshot.state.isTerminal,
                      !IPhoneCloudCallSession.shared.hasActiveCall {
                callPresentationSurface = nil
                remoteCall = nil
            }
            let appliedSnapshot = callLifecycleSnapshot
            let history = await mergeCallHistory(status.history ?? [], agentID: result.agentID, source: result.api)
            guard !Task.isCancelled, generation == pollingGeneration,
                  callLifecycleSnapshot == appliedSnapshot else { return }
            if callHistory != history { callHistory = history }
            consecutivePollFailures = 0
            if isReconnecting { isReconnecting = false }
            lastSuccessfulLocalAPI = result.api

            if let call = status.active,
               ["dialing", "alerting", "incoming", "waiting"].contains(call.state),
               audioWarmupCallID != call.id {
                audioWarmupCallID = call.id
                // Preheat only loads drive and calibration, putting the slowest cold start ahead of the turn-on.
                Task { [weak self] in
                    guard let self else { return }
                    try? await AgentPollingRouteSelector.select(
                        primary: result.api,
                        lockedLocal: self.currentLocalAPI,
                        transport: self.currentCallTransport
                    ).warmAudioHost()
                }
            } else if status.active == nil, previousCall != nil {
                audioWarmupCallID = nil
            }
            // HTTP has been successfully returned to indicate that the Android Agent is online. last_poll_error is just an agent internal AT+CLCC
            // Recent polling results that the call may not be empty during the build-up period, so the entire VoWLAN link cannot be judged offline.
            if !isOnline { isOnline = true }
            cloudAgentStatus = nil
            updateLocalConnectionSummary(cellularState: modemStatus?.cellularState)
            let callSyncSnapshot = callLifecycleSnapshot
            let callSyncAttempt = outgoingAttemptID
            // No push registration, cloud query or ActivityKit await may precede
            // connected-state synchronization, ringback stop and local PCM startup.
            await callUpdateWork.process(isCurrent: { [weak self] in
                guard let self else { return false }
                return generation == self.pollingGeneration
                    && self.callLifecycleSnapshot.callID == callSyncSnapshot.callID
                    && self.callLifecycleSnapshot.callUUID == callSyncSnapshot.callUUID
                    && self.callLifecycleSnapshot.generation == callSyncSnapshot.generation
                    && self.callLifecycleSnapshot.state == callSyncSnapshot.state
                    && self.outgoingAttemptID == callSyncAttempt
            }, synchronizeCall: {
                let lifecycleCall = lifecycleRecord(from: status.active ?? previousCall)
                let systemCall = acceptedActiveLifecycle ? lifecycleCall : nil
                let callerName = (systemCall ?? lifecycleCall).map { contacts.displayName(for: $0.number) }
                // CallKit must be requested before you decide whether to send local notifications. Otherwise, background calls will appear
                // System call interface and a notification with an answer button; CallKit automatically downgrades the next round if it fails.
                if !WatchCallCoordinator.shared.ownsMedia(callID: systemCall?.id) {
                    callKit.synchronize(
                        // Preserve real Agent state except for identities explicitly
                        // ending/ended locally; a late poll must not create a new CXCall.
                        call: systemCall,
                        previous: confirmedEndedCall ?? previousCall,
                        callerName: callerName
                    )
                }
                WatchCallCoordinator.shared.publish(
                    call: lifecycleCall,
                    previous: confirmedEndedCall ?? previousCall,
                    callerName: callerName ?? previousCall.map { contacts.displayName(for: $0.number) }
                )
                // CallKit After success, the system is responsible for the lock screen caller interface; only CallKit Unavailable or unreported when sent.
                incomingNotifier.update(call: lifecycleCall, callerName: callerName,
                    appIsActive: appIsActive, presentIncoming: !callKit.suppressesInAppIncomingRingtone)
                if carrierEarlyMediaAudible || (lifecycleCall?.direction == "incoming" && callKit.suppressesInAppIncomingRingtone) {
                    // CallKit Has been responsible for system ringtones and can no longer superimpose in-app ringtones.
                    audio.stopCallTone()
                } else {
                    audio.updateCallTone(for: lifecycleCall)
                }

            }, updateAudio: {
                // Continuously confirm that local audio is still working during the on-off. After CallKit or system audio service resets,
                // Even if the module state does not change, the next round must be able to rebuild the network PCM.
                if status.active?.state == "active" {
                    await startCallAudioIfReady()
                } else if status.active == nil, previousCall != nil,
                          !callLifecycleSnapshot.state.isTerminal {
                    // Remote hang-ups don’t go through the app’s hang-up button; switch protection is also enabled to avoid media routing
                    // The brief network/AT jitter on exit is misquoted as the entire Agent is offline.
                    beginCallTransitionProtection()
                    // Cloud fallback calls may still work after local module state disappears; no local polling
                    // Clears speaker overlays or interrupts public PCMs that share AVAudioSession.
                    if currentCallTransport != .cloud,
                       !IPhoneCloudCallSession.shared.hasActiveCall {
                        audio.deactivate()
                    }
                    guard !Task.isCancelled, generation == pollingGeneration else { return }
                    backgroundStandby.resumeAfterCall()
                    isMuted = false
                    isRecording = false
                }
            }, updateSupplemental: { [weak self] canApply in
                guard let self, canApply() else { return }
                // Keep existing registration fingerprint/backoff and one-shot cloud
                // query policies; only remove them from the call's critical path.
                await VoIPPushController.shared.syncRegistration(with: result.api)
                guard canApply() else { return }
                if AppRefreshPolicy.shouldRefreshSupplementalState(appIsActive: self.appIsActive) {
                    self.scheduleModuleMetadataRefresh(generation: generation, api: result.api)
                }
                let call = self.lifecycleRecord(from: self.activeCall ?? self.remoteCall)
                await self.awaitCloudStatusForLiveActivity(call: call)
                guard canApply() else { return }
                let current = self.lifecycleRecord(from: self.activeCall ?? self.remoteCall)
                await self.liveActivity.update(
                    call: current,
                    callerName: current.map { self.contacts.displayName(for: $0.number) },
                    moduleOnline: true,
                    transport: self.liveActivityTransport,
                    radio: self.modemStatus,
                    agent: self.liveActivityAgentSnapshot,
                    appIsActive: self.appIsActive
                )
            })
            guard !Task.isCancelled, generation == pollingGeneration,
                  callLifecycleSnapshot == callSyncSnapshot, outgoingAttemptID == callSyncAttempt else { return }
            if appIsActive, status.active?.state == "active",
               Date().timeIntervalSinceReferenceDate >= nextAudioDiagnosticRefresh.timeIntervalSinceReferenceDate,
               let audioConfig = try? await AgentPollingRouteSelector.select(
                   primary: result.api,
                   lockedLocal: currentLocalAPI,
                   transport: currentCallTransport
               ).audioHostConfig() {
                // Diagnosing statistics eliminates the need to follow each call poll, reducing additional TCP connections and JSON decoding frequencies.
                nextAudioDiagnosticRefresh = Date().addingTimeInterval(3)
                audio.updateModuleDiagnostics(audioConfig)
            }
            if result.smsChanged {
                await synchronizeSMS(from: result)
            }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError),
                  (error as? URLError)?.code != .cancelled, generation == pollingGeneration else { return }
            if deviceCalls.active != nil { return }
#if DEBUG
            print(String(describing: "[iTamas Poll] module status failed: \(error.localizedDescription)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
            consecutivePollFailures += 1
            isReconnecting = true
            let failedRouteName: String = {
                guard let route = lastSuccessfulLocalAPI?.route else { return "Local Control Link" }
                if case .vowlan = route { return "VoWLAN" }
                return "Module Local Link"
            }()
            connectionMessage = "It’s reconnecting \(failedRouteName): \(error.localizedDescription)"

            // A long polling outage does not mean that VoWLAN is offline. 8 seconds protection after call action
            // Keep the last online status; then it must fail three times in a row and have the independent health request fail.
            guard ModuleConnectivityPolicy.shouldConfirmOffline(
                consecutiveFailures: consecutivePollFailures,
                now: Date(),
                protectedUntil: callTransitionProtectedUntil
            ) else { return }

            // Review health status with the last actual successful local route. When VoWLAN long polling is disconnected,
            // You can no longer turn to detect non-current addresses and judge the Samsung Agent offline.
            let mayPollLocal = AgentPollingRouteSelector.shouldPollLocal(mode: selectedMode,
                activeTransport: callLifecycleSnapshot.state.representsCall ? currentCallTransport : nil)
            let healthAPI = mayPollLocal ? (lastSuccessfulLocalAPI ?? verifiedVoWLANAPI()) : nil
            let health = try? await healthAPI?.health()
            guard ModuleConnectivityPolicy.shouldMarkOffline(
                consecutiveFailures: consecutivePollFailures,
                healthRequestSucceeded: health != nil,
                now: Date(),
                protectedUntil: callTransitionProtectedUntil
            ) else {
                guard !Task.isCancelled, generation == pollingGeneration else { return }
                consecutivePollFailures = 0
                isReconnecting = health?.ok == false
                if !isOnline { isOnline = true }
                cloudAgentStatus = nil
                updateLocalConnectionSummary(cellularState: health?.cellularState)
                if health?.ok == false {
                    connectionMessage = health?.cellularRecovery?.isEmpty == false
                        ? "The module is connected,AT The channel is restored. \(health!.cellularRecovery!)"
                        : "Module is connected and AT channel is being automatically restored"
                }
                return
            }

            guard !Task.isCancelled, generation == pollingGeneration else { return }
            if IPhoneCloudCallSession.shared.hasActiveCall || IPhoneCloudCallSession.shared.isRecovering {
                // An established public media session is self-contained, cloud-based online evidence.
                // Routing ephemeral jitter does not mark the entire module offline or end Spirit Island status.
                consecutivePollFailures = 0
                if isOnline { isOnline = false }
                isReconnecting = true
                connectionSummary = ModuleConnectionPolicy.summary(
                    localControlReachable: false,
                    cloudHeartbeatFresh: true,
                    cellularState: cloudAgentStatus?.cellularState ?? modemStatus?.cellularState
                )
                connectionMessage = IPhoneCloudCallSession.shared.isRecovering
                    ? "Cloud call online, public Audio Bridge is reconnecting"
                    : "Cloud Calls Online, Local Networks Are Reconnecting"
                var lifecycleCall = lifecycleRecord(from: activeCall ?? remoteCall)
                await awaitCloudStatusForLiveActivity(call: lifecycleCall)
                lifecycleCall = lifecycleRecord(from: activeCall ?? remoteCall)
                await liveActivity.update(
                    call: lifecycleCall,
                    callerName: lifecycleCall.map { contacts.displayName(for: $0.number) },
                    moduleOnline: false,
                    cloudOnline: true,
                    transport: .cloud,
                    radio: modemStatus,
                    agent: liveActivityAgentSnapshot,
                    appIsActive: appIsActive
                )
                return
            }
            if isOnline { isOnline = false }
            lastSuccessfulLocalAPI = nil
            audio.stopCallTone()
            await awaitCloudStatusForLiveActivity(call: nil)
            let cloudStatus = cloudStatusForPresentation
            guard !Task.isCancelled, generation == pollingGeneration else { return }
            cloudAgentStatus = cloudStatus
            connectionSummary = ModuleConnectionPolicy.summary(
                localControlReachable: false,
                cloudHeartbeatFresh: cloudStatus?.cloudOnline == true,
                cellularState: cloudStatus?.cellularState
            )
            if cloudStatus?.cloudOnline == true {
                isReconnecting = true
                if let version = cloudStatus?.agentVersion, !version.isEmpty { agentVersion = version }
                connectionMessage = cloudConnectionMessage(for: cloudStatus!)
                // VoWLAN local control is not equal to Agent offline.Relay keeps the Spirit Island on standby when the heart beats fresh,
                // Calls can still be awakened by PushKit and walk the public PCM.
                let lifecycleCall = lifecycleRecord(from: activeCall ?? remoteCall)
                await liveActivity.update(
                    call: lifecycleCall,
                    callerName: lifecycleCall.map { contacts.displayName(for: $0.number) },
                    moduleOnline: false,
                    cloudOnline: true,
                    transport: .cloud,
                    radio: modemStatus,
                    agent: liveActivityAgentSnapshot,
                    appIsActive: appIsActive
                )
            } else {
                isReconnecting = false
                connectionMessage = "Modules are not available locally or in the cloud:\(error.localizedDescription)"
                await liveActivity.markOffline(
                    agent: liveActivityAgentSnapshot,
                    appIsActive: appIsActive
                )
            }
        }

    }

    struct AgentPollResult {
        let call: CallStatus
        let smsChanged: Bool
        let api: iTamasAPI
        let agentID: String?
    }

    func synchronizeSMS(from result: AgentPollResult) async {
        await loadMessagesFromAgent(
            silently: true, notifyIfBackground: true,
            agentID: result.agentID, reportingAgent: result.api
        )
    }

    private func resolvedSourceAgentID(for api: iTamasAPI) -> String? {
        if let ownedSource = deviceCallRouter.ownedAgentID(for: api) { return ownedSource }
        guard case let .vowlan(endpoint, _) = api.route else { return nil }
        return localDevices.agentIDs.first { localDevices.api(for: $0)?.route == api.route }
            ?? localDevices.agentIDs.first { localDevices.routes(for: $0)?.vowlan == endpoint }
            ?? vowlan.discoveredAgents.first { $0.endpoint == endpoint }?.id
    }

    private func nextAgentEvent() async throws -> AgentPollResult {
        guard AgentPollingRouteSelector.shouldPollLocal(mode: ConnectionModePreference.selected(),
            activeTransport: callLifecycleSnapshot.state.representsCall ? currentCallTransport : nil) else {
            throw CallKitBridgeError.noReachableTransport
        }
        if verifiedVoWLANAPI() == nil {
            await vowlan.recoverIfNeeded()
        }
        guard let samsungAPI = verifiedVoWLANAPI() else {
            throw CallKitBridgeError.noReachableTransport
        }
        let pollingAPI = AgentPollingRouteSelector.select(
            primary: samsungAPI,
            lockedLocal: currentLocalAPI,
            transport: currentCallTransport
        )
        let sourceAgentID = resolvedSourceAgentID(for: pollingAPI)
        if eventStreamSupported != false {
            do {
                let event = try await pollingAPI.waitForAgentEvent(
                    after: eventRevision,
                    timeout: AgentEventPollingPolicy.timeout(hasActiveCall: callLifecycleSnapshot.state.representsCall)
                )
                eventStreamSupported = true
                if let slots = event.simSlots, let sourceAgentID, !slots.isEmpty {
                    simSlotOverrides[sourceAgentID] = slots
                    objectWillChange.send()
                }
                eventRevision = AgentEventCursor.advanced(from: eventRevision, to: event.revision)
                let shouldFetchSMS = AgentEventPollingPolicy.shouldFetchSMS(
                    pending: event.smsPending,
                    eventRevision: event.smsRevision,
                    observedSMSRevision: smsRevision
                )
                smsRevision = event.smsRevision
                return AgentPollResult(
                    call: event.call,
                    smsChanged: shouldFetchSMS,
                    api: pollingAPI,
                    agentID: sourceAgentID
                )
            } catch APIError.http(404, _) {
                // Older Agents such as 0.3.18 do not have a unified event interface; compatibility polling is retained until module upgrades.
                eventStreamSupported = false
            }
        }
        let legacy = try await LegacyAgentPoller.next(pollingAPI)
        return AgentPollResult(call: legacy.call, smsChanged: legacy.smsChanged, api: pollingAPI,
            agentID: sourceAgentID)
    }

    private func verifiedVoWLANAPI() -> iTamasAPI? {
        if let directoryAPI = selectedDirectoryAPI { return directoryAPI }
        guard vowlan.availability.isOnlineForDisplay,
              let endpoint = vowlan.availability.endpoint,
              permitsVoWLANEndpoint(endpoint),
              let credential = credentialForVoWLANEndpoint(endpoint) else { return nil }
        return iTamasAPI(route: .vowlan(endpoint: endpoint, credential: credential))
    }

    private var selectedDirectoryAPI: iTamasAPI? {
        if let bound = boundAgentID { return localDevices.api(for: bound) }
        let ready = localDevices.agentIDs.filter { localDevices.api(for: $0) != nil && PairedAndroidDeviceStore.permits($0) }
        // Never turn discovery order into an implicit choice between phones.
        guard ready.count == 1, let id = ready.first else { return nil }
        return localDevices.api(for: id)
    }

    private func credentialForVoWLANEndpoint(_ endpoint: VoWLANEndpoint) -> VoWLANCredential? {
        if let id = vowlan.discoveredAgents.first(where: { $0.endpoint == endpoint })?.id,
           let credential = VoWLANCredentialStore.load(agentID: id) { return credential }
        return VoWLANCredentialStore.load()
    }

    private var reachableLocalAPI: iTamasAPI? {
        if let currentLocalAPI, iTamasRoutePolicy.permits(currentLocalAPI.route) {
            return currentLocalAPI
        }
        guard isOnline, !isReconnecting else { return nil }
        guard let lastSuccessfulLocalAPI,
              iTamasRoutePolicy.permits(lastSuccessfulLocalAPI.route) else { return nil }
        return lastSuccessfulLocalAPI
    }

    private var localCallControlAPI: iTamasAPI? {
        LocalCallControlTarget.select(
            locked: currentLocalAPI,
            observed: observedCallLocalAPI,
            fallback: reachableLocalAPI,
            targetCallID: activeCall?.id
        )
    }

    private var liveActivityTransport: iTamasCallActivityAttributes.ContentState.Transport? {
        switch currentCallTransport {
        case .vowlan: return .vowlan
        case .bluetooth: return .bluetooth
        case .cloud: return .cloud
        case nil: break
        }
        if bluetoothBypassedByRemoteOnly {
            return remoteRelay.isReadyForCommands ? .cloud : nil
        }
        switch DialRouteSelector.preferred(
            mode: ConnectionModePreference.selected(),
            vowlanReady: verifiedVoWLANAPI() != nil,
            bluetoothReady: boundBluetoothReady,
            cloudReady: boundCloudReady || remoteRelay.isReadyForCommands
        ) {
        case .vowlan: return .vowlan
        case .bluetooth: return .bluetooth
        case .cloud: return .cloud
        case nil: return remoteRelay.isReadyForCommands ? .cloud : nil
        }
    }

    private var liveActivityAgentSnapshot: LiveActivityAgentSnapshot? {
        let bypassBLE = bluetoothBypassedByRemoteOnly
        let bluetoothOnly = !bypassBLE && ConnectionModePreference.selected() == .bluetooth
        let relayID = remoteRelay.liveActivityPeerID
        let cachedID = remoteRelay.deviceInformation?.agentID
        var rawAgents = LiveActivityAgentOrder.ordered(pairedAndroidAgents).map { item in
            let ready = !bypassBLE && vobleHub.session(for: item.id)?.liveActivityLinkReady == true
            let usesRelay = bypassBLE || (remoteRelay.enabled && (cachedID == nil || item.id == cachedID))
            let cloudReady = usesRelay ? item.id == relayID : (!bluetoothOnly && item.cloudOnline)
            return AndroidAgentPresentation(
                id: item.id, deviceName: item.deviceName, phoneNumber: item.phoneNumber,
                agentKind: item.agentKind,
                cloudOnline: cloudReady,
                vowlanOnline: !bypassBLE && !bluetoothOnly && item.vowlanOnline,
                bluetoothOnline: ready, isCurrent: item.isCurrent
            )
        }
        if bypassBLE, let cachedID {
            rawAgents.removeAll { $0.id != cachedID }
        }
        let boundID = AndroidAgentBindingPreference.selected()
        if bluetoothOnly, let boundID, !rawAgents.contains(where: { $0.id == boundID }),
           let device = pairedDeviceRecords.first(where: { $0.id == boundID }) {
            rawAgents.append(AndroidAgentPresentation(
                id: boundID, deviceName: device.deviceName, phoneNumber: nil, agentKind: device.agentKind,
                cloudOnline: false, vowlanOnline: false, bluetoothOnline: false, isCurrent: true
            ))
        }
        let lastEvent: iTamasCallActivityAttributes.ContentState.BridgeEvent?
        switch (latestUnreadIslandSMS?.timestamp, unseenMissedCallIDs.isEmpty ? nil : latestBridgeMissed) {
        case let (sms?, missed?): lastEvent = sms >= missed ? .sms : .missedCall
        case (_?, nil): lastEvent = .sms
        case (nil, _?): lastEvent = .missedCall
        case (nil, nil): lastEvent = nil
        }
        let latestUnreadSMS = latestUnreadIslandSMS
        let latestSMSName = latestUnreadSMS.map { contacts.displayName(for: $0.sender) }
        let latestSMSSnippet: String? = nil
        let missedNames = callHistory
            .filter { $0.missed && unseenMissedCallIDs.contains($0.id) }
            .sorted { $0.startedAt > $1.startedAt }
            .prefix(3)
            .map { contacts.displayName(for: $0.number) }

        let agents: [AndroidAgentPresentation]
        if !rawAgents.isEmpty {
            agents = rawAgents
        } else if let cachedRemote = remoteRelay.deviceInformation {
            // Preserve Android device name, battery, and dual-SIM structure (with 0 bars)
            // when Remote Server goes offline instead of returning nil!
            agents = [
                AndroidAgentPresentation(
                    id: cachedRemote.agentID,
                    deviceName: cachedRemote.deviceName.isEmpty ? "Android Phone" : cachedRemote.deviceName,
                    phoneNumber: Self.agentPhoneNumber(cachedRemote.phoneNumber, slots: cachedRemote.simSlots),
                    agentKind: cachedRemote.agentKind,
                    cloudOnline: false,
                    vowlanOnline: false,
                    bluetoothOnline: false,
                    isCurrent: true
                )
            ]
        } else if let remembered = pairedDeviceRecords.first {
            agents = [
                AndroidAgentPresentation(
                    id: remembered.id,
                    deviceName: remembered.deviceName.isEmpty ? "Android Phone" : remembered.deviceName,
                    phoneNumber: nil,
                    agentKind: remembered.agentKind,
                    cloudOnline: false,
                    vowlanOnline: false,
                    bluetoothOnline: false,
                    isCurrent: true
                )
            ]
        } else if bypassBLE {
            return LiveActivityAgentSnapshot(agent: nil, pairedAgentCount: 0)
        } else {
            return nil
        }

        let current = deviceCalls.active.flatMap { owner in
            agents.first { $0.id == owner.agentID }
        } ?? agents.first(where: \.isCurrent) ?? agents.first
        let bluetoothSession = current.flatMap { agent in
            agent.bluetoothOnline ? vobleHub.session(for: agent.id) : nil
        }
        let bluetoothSignalLevel = bluetoothSession?.bluetoothSignalLevel
        let bluetoothRSSI = bluetoothSession?.bluetoothRSSI
        // Cached slots preserve SIM names and order while waiting for the new session.
        typealias ActivitySIM = iTamasCallActivityAttributes.ContentState.CellularSIM
        let sims = current.map { agent -> [ActivitySIM] in
            let remote = agent.id == relayID ? remoteRelay.liveActivityRadio : nil
            let local = bluetoothSession?.hasCurrentRadioMetrics == true ? bluetoothSession?.deviceInformation : nil
            let info = prefersRemoteRelay ? (remote ?? local) : (local ?? remote)
            let wifiSlots = agent.vowlanOnline ? localDevices.metadata(for: agent.id)?.simSlots : nil
            let liveSlots = info?.radioSlots ?? info?.simSlots ?? wifiSlots
            let slots = liveSlots ?? radioSlots(for: agent.id)
            return slots.sorted { ($0.slotIndex ?? 99) < ($1.slotIndex ?? 99) }.prefix(2).map { slot in
                let custom = SIMCustomNameStore.customName(for: slot)
                let name = !custom.isEmpty ? custom : (slot.carrierName?.isEmpty == false ? slot.carrierName! : slot.label)
                guard liveSlots != nil else { return .init(name: name, mode: "", dbm: nil, level: 0) }
                let airplane = info?.airplaneMode
                let mode = slot.isNoService(airplaneMode: airplane)
                    ? L10n.t("No Service") : SIMPreferredNetworkStore.resolvedNetworkMode(for: slot)
                return .init(name: name, mode: mode, dbm: slot.effectiveSignalDBM(airplaneMode: airplane),
                             level: slot.effectiveSignalLevel(airplaneMode: airplane))
            }
        } ?? []
        return LiveActivityAgentSnapshot(
            agent: current,
            pairedAgentCount: agents.count,
            agents: agents,
            currentID: current?.id,
            bluetoothSignalLevel: bluetoothSignalLevel,
            bluetoothRSSI: bluetoothRSSI,
            cellLevels: sims.map { $0.level ?? 0 },
            cellularSIMs: sims,
            batteryPercentByAgentID: agents.reduce(into: [String: Int]()) { result, value in
                if let reading = androidBattery(for: value.id) { result[value.id] = reading.percent }
            },
            batteryChargingByAgentID: agents.reduce(into: [String: Bool]()) { result, value in
                if let reading = androidBattery(for: value.id) { result[value.id] = reading.charging }
            },
            page: liveActivityAgentPage,
            missedCallCount: unseenMissedCallIDs.count,
            latestSMSName: latestSMSName,
            latestSMSSnippet: latestSMSSnippet,
            missedCallNames: missedNames,
            lastEvent: lastEvent
        )
    }

    var liveActivityOrderedAgents: [AndroidAgentPresentation] {
        LiveActivityAgentOrder.ordered(pairedAndroidAgents)
    }

    func toggleLiveActivityAgentPin(_ agentID: String) {
        LiveActivityAgentOrder.togglePin(agentID)
        liveActivityAgentPage = 0
        objectWillChange.send()
        Task { await refreshLiveActivityIdle() }
    }

    func moveLiveActivityAgent(_ agentID: String, by delta: Int) {
        LiveActivityAgentOrder.move(agentID, by: delta,
            agents: pairedAndroidAgents)
        liveActivityAgentPage = 0
        objectWillChange.send()
        Task { await refreshLiveActivityIdle() }
    }

    func refreshAfterPreferredNetworkChange() {
        lastSyncedMobileDataSignature = nil
        objectWillChange.send()
        publishWidgetSnapshot()
        Task { @MainActor [weak self] in
            await self?.refreshLiveActivityIdle(force: true)
        }
    }

    private var liveActivityPageCount: Int {
        LiveActivityAgentPaging.pageCount(for: liveActivityOrderedAgents.count)
    }

    private func advanceLiveActivityAgentPage() {
        liveActivityAgentPage = (LiveActivityAgentPaging.pageIndex(
            liveActivityAgentPage, for: liveActivityOrderedAgents.count) + 1) % liveActivityPageCount
    }

    private static func pcmRoute(for route: LocalAgentRoute) -> PCMRoute {
        switch route {
        case let .vowlan(endpoint, credential):
            return .vowlan(endpoint: endpoint, credential: credential)
        }
    }

    /// Cellular status and version do not have to follow call polling per second; independent refresh avoids slow AT status interface dragging down incoming detection.
    private func scheduleModuleMetadataRefresh(generation: Int, api: iTamasAPI) {
        guard moduleMetadataTask == nil, Date().timeIntervalSinceReferenceDate >= nextModuleMetadataRefresh.timeIntervalSinceReferenceDate else { return }
        nextModuleMetadataRefresh = Date().addingTimeInterval(10)
        moduleMetadataTask = Task { [weak self] in
            await self?.refreshModuleMetadata(generation: generation, api: api)
        }
    }

    private func refreshModuleMetadata(generation: Int, api: iTamasAPI) async {
        defer { moduleMetadataTask = nil }
        async let radioRequest = try? api.modemStatus()
        let radio = await radioRequest
        guard !Task.isCancelled, generation == pollingGeneration, isOnline, appIsActive else { return }
        if let radio, modemStatus != radio { modemStatus = radio }
        updateLocalConnectionSummary(cellularState: radio?.cellularState ?? modemStatus?.cellularState)
        var lifecycleCall = lifecycleRecord(from: activeCall ?? remoteCall)
        await awaitCloudStatusForLiveActivity(call: lifecycleCall)
        lifecycleCall = lifecycleRecord(from: activeCall ?? remoteCall)
        await liveActivity.update(
            call: lifecycleCall,
            callerName: lifecycleCall.map { contacts.displayName(for: $0.number) },
            moduleOnline: true,
            transport: liveActivityTransport,
            radio: modemStatus,
            agent: liveActivityAgentSnapshot,
            appIsActive: appIsActive
        )
    }

    private func updateLocalConnectionSummary(cellularState: String?) {
        connectionSummary = ModuleConnectionPolicy.summary(
            localControlReachable: true,
            cloudHeartbeatFresh: false,
            cellularState: cellularState
        )
        switch connectionSummary {
        case .localOnline:
            connectionMessage = nil
        case .localOnlineNoService:
            let detail = modemStatus?.cellularRecovery ?? modemStatus?.registrationText
            connectionMessage = detail?.isEmpty == false
                ? "Local network is connected · \(detail!)"
                : "Local network is connected and cellular network is being restored"
        case .cloudOnly, .offline:
            break
        }
    }

    private func cloudConnectionMessage(for status: CloudAgentStatus) -> String {
        let local = "Local network outage, Android cloud online"
        if status.cellularState == "registered" {
            return local + "Calls will be received in the cloud"
        }
        let detail = status.cellularRecovery?.isEmpty == false
            ? status.cellularRecovery!
            : (status.cellularRegistration?.isEmpty == false ? status.cellularRegistration! : "Cellular network recovery in")
        return local + " · " + detail
    }

    private static func normalizeUSSDCode(_ raw: String) -> String {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        var out = ""
        out.reserveCapacity(trimmed.count)
        for scalar in trimmed.unicodeScalars {
            if scalar.value >= 0x06F0 && scalar.value <= 0x06F9 {
                out.append(Character(UnicodeScalar(0x30 + (scalar.value - 0x06F0))!))
            } else if scalar.value >= 0x0660 && scalar.value <= 0x0669 {
                out.append(Character(UnicodeScalar(0x30 + (scalar.value - 0x0660))!))
            } else {
                out.append(Character(scalar))
            }
        }
        return out
    }

    func sendUSSDCode(_ rawCode: String) async {
        guard !ussdBusy else { return }
        let code = Self.normalizeUSSDCode(rawCode)
        guard let agent = currentAndroidAgent else {
            ussdResponseMessage = dashboardText("Connect the Android phone via Bluetooth or Remote Server",
                                                "گوشی اندروید را از طریق بلوتوث یا سرور ریموت متصل کنید")
            return
        }
        let rSlots = radioSlots(for: agent.id)
        let sSlots = simSlots(for: agent.id)
        let selectedID = selectedSIMSlotID(for: agent.id)
        let selectedCallSIM = sSlots.first(where: { $0.id == selectedID })
        let slot: AndroidSIMSlot? = rSlots.first(where: { r in
            if let sub = selectedCallSIM?.subID, r.subID == sub { return true }
            if let idx = selectedCallSIM?.slotIndex, r.slotIndex == idx { return true }
            return r.id == selectedID
        }) ?? selectedCallSIM ?? rSlots.first ?? sSlots.first
        guard let slot else {
            ussdResponseMessage = dashboardText("No active SIM found on Android", "سیم‌کارت فعالی روی اندروید یافت نشد")
            return
        }
        ussdBusy = true
        ussdSessionActive = true
        defer { ussdBusy = false }
        do {
            let raw = try await androidNetworkCommand("ussd", slot: slot, value: code)
            applyUSSDRawResponse(raw)
        } catch {
            ussdInteractive = false
            ussdResponseMessage = error.localizedDescription
        }
    }

    private func applyUSSDRawResponse(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if let data = trimmed.data(using: .utf8),
           let parsed = try? JSONDecoder().decode(AndroidUSSDResult.self, from: data) {
            ussdInteractive = parsed.interactive
            ussdResponseMessage = parsed.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? dashboardText("USSD request sent", "درخواست USSD ارسال شد")
                : parsed.text
        } else {
            ussdInteractive = false
            ussdResponseMessage = trimmed.isEmpty
                ? dashboardText("USSD request sent", "درخواست USSD ارسال شد")
                : trimmed
        }
    }

    func replyToUSSD(_ rawInput: String) async {
        let input = Self.normalizeUSSDCode(rawInput)
        guard !input.isEmpty, !ussdBusy else { return }
        guard let agent = currentAndroidAgent else { return }
        ussdBusy = true
        defer { ussdBusy = false }
        do {
            var resolvedReply: String?
            if let central = activeOrRecoveringBluetoothCentral(for: agent.id) {
                do {
                    resolvedReply = try await central.androidNetworkCommand("ussd_reply", fields: ["value": input])
                } catch {
                    if !remoteRelay.isReadyForCommands { throw error }
                }
            }
            if resolvedReply == nil {
                if remoteRelay.isReadyForCommands {
                    let r = try await remoteRelay.sendCommand("ussd_reply", body: ["value": input], timeout: 35)
                    guard r.ok else { throw RemoteRelayError.serverError(r.detail) }
                    resolvedReply = r.detail
                } else {
                    throw NSError(domain: "AndroidNetwork", code: 1,
                                  userInfo: [NSLocalizedDescriptionKey: dashboardText(
                                    "Connect via Bluetooth or Remote Server",
                                    "از طریق بلوتوث یا سرور از راه دور متصل شوید"
                                  )])
                }
            }
            let reply = resolvedReply ?? ""
            applyUSSDRawResponse(reply)
        } catch {
            ussdInteractive = false
            ussdResponseMessage = error.localizedDescription
        }
    }

    func cancelUSSDSession() async {
        let shouldNotifyAndroid = ussdInteractive || ussdSessionActive
        ussdInteractive = false
        ussdSessionActive = false
        ussdResponseMessage = nil
        guard shouldNotifyAndroid, let agent = currentAndroidAgent else { return }
        var cancelledViaBLE = false
        if let central = activeOrRecoveringBluetoothCentral(for: agent.id) {
            if (try? await central.androidNetworkCommand("ussd_cancel", fields: [:])) != nil {
                cancelledViaBLE = true
            }
        }
        if !cancelledViaBLE && remoteRelay.isReadyForCommands {
            _ = try? await remoteRelay.sendCommand("ussd_cancel", body: [:], timeout: 10)
        }
    }

    func refreshLiveSIMManagerNow() async {
        // Never poll device_metrics in the background: Android pushes instant metrics_update on real
        // changes + 45s keepalives, and background 4s polling exhausts iOS CPU/energy budget (Jetsam).
        guard UIApplication.shared.applicationState == .active else { return }
        if voble.state == .ready {
            let useLight = voble.deviceInformation != nil
            await voble.refreshDeviceInformation(preserveCachedUntilResponse: true, lightweight: useLight)
        }
        if remoteRelay.isReadyForCommands {
            await remoteRelay.refreshDeviceInformation()
        }
        objectWillChange.send()
    }

    func dial(explicitNumber: String? = nil, simSlotIDOverride: String? = nil) async {
        if let simSlotIDOverride,
           let targetAgent = AndroidAgentBindingPreference.selected() ?? currentAndroidAgent?.id {
            oneTimeCallSIMOverride = (targetAgent, simSlotIDOverride, Date().addingTimeInterval(12))
        }
        let rawInput = explicitNumber ?? numberInput
        let rawTrimmed = Self.normalizeUSSDCode(rawInput)
        if (rawTrimmed.hasPrefix("*") || rawTrimmed.hasPrefix("#")),
           rawTrimmed.hasSuffix("#"), rawTrimmed.count >= 3 {
            await sendUSSDCode(rawTrimmed)
            oneTimeCallSIMOverride = nil
            return
        }
        let number = Self.validatedNumber(rawInput)
        guard !number.isEmpty, !dialSubmissionInFlight,
              pendingOutgoingCall == nil, !callLifecycleSnapshot.state.representsCall else { return }
        dialSubmissionInFlight = true
        let intentID = UUID()
        directDialIntentID = intentID
        defer { dialSubmissionInFlight = false; directDialIntentID = nil }
        callPresentationSurface = .app
        let now = Date()
        pendingOutgoingCall = CallRecord(
            id: "pending-\(UUID().uuidString.lowercased())",
            index: 0,
            direction: "outgoing",
            state: "dialing",
            number: number,
            startedAt: now,
            updatedAt: now,
            endedAt: nil,
            missed: false
        )
        debugDialLog(LocalModePreference.isEnabled() ? "Local Mode Call Out Direct" : "Start submitting CallKit system callouts")
        await perform {
            if LocalModePreference.isEnabled() {
                try await self.callKitStart(number: number)
                return
            }
            do {
                try await self.callKit.startOutgoingCall(number: number, intentID: intentID)
                debugDialLog("CallKit callout transaction has been submitted")
            } catch CallKitBridgeError.unavailable {
                // Restricted signatures or when CallKit is disabled by the system still allows the user to dial out, but does not falsify the system UUID.
                // Still reuse standard routing to ensure that both VoWLAN control and PCM are locked to hotspots while on-line.
                try await self.callKitStart(number: number)
                debugDialLog("CallKit not available, direct dialed as current transport route")
            }
        }
    }

    func answer() async {
        // CallKit may have already fulfilled the system answer while the app was
        // coming to foreground. Do not send a second answer transaction.
        if callKit.currentCallIsAnswered || IPhoneCloudCallSession.shared.answered {
            presentCurrentCallInApp()
            return
        }
        beginCallTransitionProtection()
        audio.stopCallTone(deactivateSession: false)
        callPresentationSurface = .app
        // Do not publish .connecting until the transport accepts the answer.
        // The authoritative store cannot move back to .ringing, so an
        // optimistic transition here would strand the call on failure.
        if callKit.managesCurrentCall {
            await perform {
                do {
                    try await self.callKit.answerCurrentCall(presentInApp: true)
                } catch CallKitBridgeError.staleSystemCall {
                    // Standard route selection is still reused during system interface reconstruction and cannot fall back to unauthorised addresses.
                    try await self.callKitAnswer(origin: .app)
                }
            }
        } else {
            await perform { try await self.callKitAnswer(origin: .app) }
        }
    }

    func presentCurrentCallInApp() {
        if remoteCall == nil, let incoming = callKit.currentIncomingPush {
            let answered = callKit.currentCallIsAnswered || IPhoneCloudCallSession.shared.answered
            remoteCall = Self.remoteCallRecord(from: incoming, state: answered ? "active" : "incoming")
        }
        guard callLifecycleSnapshot.state.representsCall || (remoteRelay.hasActiveCall && remoteCall != nil) else { return }
        _ = IncomingCallPresentationRequest.consume()
        callPresentationSurface = .app
    }

    /// Normally, the system will stay in CallKit. If iOS, normal APNs or user gestures actually put
    /// When the iTamas pulls to the foreground, you have to show the same call instead of letting the user drop back on the dial/settings page.
    private func presentManagedCallAfterForegroundTransition() {
        guard appIsActive,
              CallPresentationPolicy.shouldPresentWhenAppBecomesActive(
                  managesSystemCall: callKit.managesCurrentCall,
                  hasLocalCall: lifecycleRecord(from: activeCall) != nil,
                  hasRemoteCall: lifecycleRecord(from: remoteCall) != nil || (remoteRelay.hasActiveCall && remoteCall != nil)
              ) else { return }
        let answered = callKit.currentCallIsAnswered || IPhoneCloudCallSession.shared.answered
        if remoteCall == nil, let incoming = callKit.currentIncomingPush {
            remoteCall = Self.remoteCallRecord(
                from: incoming,
                state: answered ? "active" : "incoming"
            )
        } else if answered {
            updateRemoteCallState("active")
        }
        callPresentationSurface = .app
    }

    func reject() async {
        localEndUUID = callLifecycleSnapshot.callUUID
        if let key = presentedDeviceCall, let route = deviceCallRouter.route(for: key) {
            await perform(allowWhileBusy: true) {
                try await self.deviceCallRouter.end(key, rejectIfRinging: self.deviceCalls.latestEvent(for: key)?.state == .ringing, source: "app")
            }
            return
        }
        outgoingAttemptID = UUID()
        beginCallTransitionProtection()
        audio.stopCallTone()
        if callKit.managesCurrentCall {
            await perform(allowWhileBusy: true) {
                do {
                    try await self.callKit.endCurrentCall()
                } catch CallKitBridgeError.staleSystemCall {
                    try await self.rejectUsingAvailableTransport()
                }
            }
        } else {
            await perform(allowWhileBusy: true) { try await self.rejectUsingAvailableTransport() }
        }
    }

    func hangup() async {
        localEndUUID = callLifecycleSnapshot.callUUID
        if let key = presentedDeviceCall, let route = deviceCallRouter.route(for: key) {
            await perform(allowWhileBusy: true) {
                try await self.deviceCallRouter.end(key, rejectIfRinging: self.deviceCalls.latestEvent(for: key)?.state == .ringing, source: "app")
            }
            return
        }
        outgoingAttemptID = UUID()
        beginCallTransitionProtection()
        audio.stopCallTone()
        if callKit.managesCurrentCall {
            await perform(allowWhileBusy: true) {
                do {
                    try await self.callKit.endCurrentCall()
                } catch CallKitBridgeError.staleSystemCall {
                    try await self.hangupUsingAvailableTransport()
                }
            }
        } else {
            await perform(allowWhileBusy: true) { try await self.hangupUsingAvailableTransport() }
        }
    }

    /// Unified entry point for Live Activity buttons. Matches the same call by any
    /// transport, then reuses the normal answer/reject/hangup paths.
    @MainActor
    func performLiveActivityAction(_ action: iTamasLiveActivityAction, callID: String) async -> Bool {
        if action == .switchAgent {
            // The top-right island control pages through the Agent list; it does
            // not move media/control ownership during a call.
            guard !callLifecycleSnapshot.state.representsCall,
                  !IPhoneCloudCallSession.shared.hasActiveCall else { return true }
            advanceLiveActivityAgentPage()
            await refreshLiveActivityIdle()
            return true
        }
        let matchesLifecycle = callLifecycleSnapshot.callID == callID
        let matchesPush = callKit.currentIncomingPush?.callID == callID
        let matchesCloud = IPhoneCloudCallSession.shared.call?.callID == callID
        let matchesVoBLE = vobleCalls.currentIdentity?.callID == callID
        let matchesDevice = presentedDeviceCall.map { localPresentationID($0) == callID } ?? false
        guard matchesLifecycle || matchesPush || matchesCloud || matchesVoBLE || matchesDevice else {
            // Stale island: keep the persistent standby activity, but stop showing a call.
            await refreshLiveActivityIdle()
            return true
        }
        if callLifecycleSnapshot.state.isTerminal || callLifecycleSnapshot.state == .ending {
            await refreshLiveActivityIdle()
            return true
        }
        switch action {
        case .answer: await answer()
        case .reject: await reject()
        case .hangup: await hangup()
        case .switchAgent: break // handled above
        }
        return true
    }

    /// Cycle to the next known Android Agent, preferring an online phone with a
    /// known number. Binding updates VoBLE/VoWLAN ownership and the standby card.
    private func switchToNextAndroidAgent() {
        let agents = pairedAndroidAgents
        guard agents.count > 1 else { return }
        // Cycle in a stable order. The displayed list puts the current Agent
        // first, so filtering "first online candidate" would alternate between
        // the first two devices and never reach a third one.
        let currentID = agents.first(where: \.isCurrent)?.id ?? boundAgentID
        guard let nextID = AndroidAgentCycle.nextID(in: agents, currentID: currentID) else { return }
        bindAndroidAgent(nextID)
    }

    /// Selects one specific row from the lock-screen/expanded list. The Live
    /// Activity intent only opens the app process; binding still goes through the
    /// same paired-Agent path as the in-app switcher.
    @MainActor
    private func selectAndroidAgent(_ agentID: String) async -> Bool {
        guard !callLifecycleSnapshot.state.representsCall,
              !IPhoneCloudCallSession.shared.hasActiveCall else { return true }
        guard pairedAndroidAgents.contains(where: { $0.id == agentID }) else { return false }
        bindAndroidAgent(agentID)
        await refreshLiveActivityIdle()
        return true
    }

    /// Returns the island to standby without ending the persistent activity.
    @MainActor
    private func refreshLiveActivityIdle(force: Bool = true) async {
        await liveActivity.update(
            call: nil,
            callerName: nil,
            moduleOnline: isOnline || (!bluetoothBypassedByRemoteOnly && boundBluetoothReady),
            cloudOnline: remoteRelay.enabled ? remoteRelay.liveActivityPeerID != nil : (CloudModePreference.isEnabled() && cloudAgentStatus?.cloudOnline == true),
            transport: liveActivityTransport,
            radio: modemStatus,
            agent: liveActivityAgentSnapshot,
            appIsActive: appIsActive,
            force: force
        )
    }

    func performVoBLELiveActivityAction(
        _ action: iTamasLiveActivityAction,
        callID: String
    ) async {
        if let key = presentedDeviceCall, deviceCallRouter.route(for: key) != nil {
            guard callID == localPresentationID(key), deviceCalls.latestEvent(for: key)?.state.isTerminal == false else {
                errorMessage = "This local call has ended or been replaced by another call"; return
            }
            switch action {
            case .answer: await answer()
            case .reject: await reject()
            case .hangup: await hangup()
            case .switchAgent: return
            }
            return
        }
        guard let identity = vobleCalls.currentIdentity,
              identity.callID == callID else {
            errorMessage = "This Bluetooth call has ended or been replaced by another phone"
            return
        }
        switch action {
        case .answer:
            await answer()
        case .reject:
            await reject()
        case .hangup:
            await hangup()
        case .switchAgent:
            return
        }
    }

    private func rejectUsingAvailableTransport() async throws {
        if remoteRelay.hasActiveCall {
            let callID = remoteRelay.activeCallID ?? ""
            remoteRelay.clearActiveCall()
            remoteRelayCallUUID = nil
            if currentCallTransport == .cloud { clearLockedTransport() }
            remoteCall = nil
            pendingOutgoingCall = nil
            _ = try? await remoteRelay.sendCommand("reject", callID: callID, timeout: 8)
            _ = try? await remoteRelay.sendCommand("stop_media", callID: callID, timeout: 6)
            backgroundStandby.resumeAfterCall()
            return
        }
        if currentCallTransport == .bluetooth || vobleCalls.currentIdentity != nil {
            if vobleCalls.currentIdentity != nil {
                try await vobleCalls.end(rejectIfRinging: true)
            } else if let key = presentedDeviceCall ?? deviceCalls.active,
                      deviceCallRouter.route(for: key) != nil {
                try await deviceCallRouter.end(key, rejectIfRinging: true, source: "app")
            }
            return
        }
        if ConnectionModePreference.selected() == .cloud {
            await IPhoneCloudCallSession.shared.end()
            return
        }
        if currentCallTransport == .cloud || IPhoneCloudCallSession.shared.isPrepared {
            await IPhoneCloudCallSession.shared.end()
            return
        }
        if let localAPI = reachableLocalAPI {
            _ = try await localAPI.rejectCall(callID: localAPICallID)
            return
        }
        if let pushedCall = callKit.currentIncomingPush,
           pushedCall.authenticatedMediaURL != nil {
            try await IPhoneCloudCallSession.shared.reject(pushedCall)
            return
        }
        throw CallKitBridgeError.noReachableTransport
    }

    /// The local agent validates its published record ID before resolving the Telecom ID.
    private var localAPICallID: String? { activeCall?.id }

    private func hangupUsingAvailableTransport() async throws {
        if remoteRelay.hasActiveCall {
            let callID = remoteRelay.activeCallID ?? ""
            let endedSnapshot = callLifecycleSnapshot
            remoteRelay.clearActiveCall()
            remoteRelayCallUUID = nil
            if currentCallTransport == .cloud { clearLockedTransport() }
            // Clearing the relay removes the identity that a later end event needs.
            // Retire this connected presentation while its exact UUID is still available.
            if let uuid = endedSnapshot.callUUID, let id = endedSnapshot.callID,
               localEndUUID == uuid, endedSnapshot.state == .active || endedSnapshot.state == .ending {
                _ = applyCallLifecycle(.init(callID: id, callUUID: uuid,
                    generation: endedSnapshot.generation, state: .ended, source: .app,
                    timestamp: Date(), traceID: "relay-local-hangup", failure: nil))
            }
            remoteCall = nil
            pendingOutgoingCall = nil
            _ = try? await remoteRelay.sendCommand("end", callID: callID, timeout: 8)
            _ = try? await remoteRelay.sendCommand("stop_media", callID: callID, timeout: 6)
            backgroundStandby.resumeAfterCall()
            return
        }
        if currentCallTransport == .bluetooth || vobleCalls.currentIdentity != nil {
            if vobleCalls.currentIdentity != nil {
                try await vobleCalls.end(rejectIfRinging: false)
            } else if let key = presentedDeviceCall ?? deviceCalls.active,
                      deviceCallRouter.route(for: key) != nil {
                try await deviceCallRouter.end(key, rejectIfRinging: false, source: "app")
            }
            return
        }
        if ConnectionModePreference.selected() == .cloud {
            await IPhoneCloudCallSession.shared.end()
            return
        }
        if currentCallTransport == .cloud || IPhoneCloudCallSession.shared.isPrepared {
            await IPhoneCloudCallSession.shared.end()
            return
        }
        guard let localAPI = reachableLocalAPI else {
            throw CallKitBridgeError.noReachableTransport
        }
        try await localAPI.hangupCall(callID: localAPICallID)
    }

    private func beginCallTransitionProtection() {
        callTransitionProtectedUntil = Date().addingTimeInterval(
            ModuleConnectivityPolicy.callTransitionGraceInterval
        )
    }
    func sendDTMF(_ digit: String) async {
        await perform {
            if self.callKit.managesCurrentCall {
                do {
                    // The in-app keyboard shares CallKit transactions with the system call page to avoid inconsistent DTMF order on both sides.
                    try await self.callKit.playDTMF(digit)
                } catch CallKitBridgeError.staleSystemCall {
                    try await self.sendDTMFUsingAvailableTransport(digit)
                }
            } else {
                try await self.sendDTMFUsingAvailableTransport(digit)
            }
        }
    }

    private func sendDTMFUsingAvailableTransport(_ digit: String) async throws {
        if remoteRelay.hasActiveCall, remoteRelay.isReadyForCommands {
            let callID = remoteRelay.activeCallID ?? ""
            _ = try await remoteRelay.sendCommand("dtmf", callID: callID, body: ["number": digit], timeout: 8)
            return
        }
        if let key = deviceCalls.active, deviceCallRouter.route(for: key) != nil {
            try await deviceCallRouter.sendDTMF(digit, for: key); return
        }
        if currentCallTransport == .bluetooth || vobleCalls.currentIdentity != nil {
            if vobleCalls.currentIdentity != nil {
                try await vobleCalls.sendDTMF(digit)
                return
            }
        }
        if currentCallTransport == .cloud {
            guard let call = IPhoneCloudCallSession.shared.call else { throw CloudCommandError.unavailable }
            try await VoIPPushController.shared.sendCloudDTMF(digit, call: call)
            return
        }
        guard let localAPI = reachableLocalAPI else {
            throw CallKitBridgeError.noReachableTransport
        }
        try await localAPI.sendDTMF(digit)
    }

    func toggleMute() async {
        let target = !isMuted
        if let key = deviceCalls.active, let route = deviceCallRouter.route(for: key) {
            await callKitSetMuted(target, uuid: route.systemUUID); return
        }
        if callKit.managesCurrentCall {
            do {
                try await callKit.setMuted(target)
                errorMessage = nil
            } catch {
                // CallKit UUIDs may fail briefly due to system reset; local PCMs still reliably control microphones.
                if case CallKitBridgeError.staleSystemCall = error {
                    isMuted = target
                    audio.setMuted(target)
                    errorMessage = nil
                } else {
                    errorMessage = "System Mute Switching Failed:\(error.localizedDescription)"
                }
            }
            return
        }
        // Mobile uplink voice is generated by the local PCM pipeline and must be locally muted first, and cannot rely on module AT commands to succeed.
        isMuted = target
        audio.setMuted(target)
        remoteRelay.setMuted(target)
        // Some Android firmware does not implement AT+CMUT; the local PCM is already an authoritative mute state on mobile.
        // Background sync failure cannot block calls or pop up misleading ”mic has been muted” errors.
        if let localAPI = reachableLocalAPI {
            Task { try? await localAPI.setAudioMuted(target) }
        }
        errorMessage = nil
    }

    func toggleSpeaker() {
        // Speaker switching only acts on the current system audio session; if CallKit has not completed activation,
        // The AudioSessionController will keep the request and retry briefly without popping up OSStatus -50.
        audio.toggleSpeakerRoute()
        errorMessage = nil
    }

    func selectAudioRoute(_ route: CallAudioRouteKind) {
        audio.selectAudioRoute(route)
        errorMessage = nil
    }

    func toggleRecording() async {
        if CallRecordingEngine.shared.isRecording {
            _ = CallRecordingEngine.shared.stopRecording()
            isRecording = false
            errorMessage = nil
            return
        }
        let call = remoteCall ?? activeCall ?? pendingOutgoingCall
        let number = call?.number ?? ""
        let caller = number.isEmpty ? dashboardText("Unknown", "ناشناس") : contacts.displayName(for: number)
        let dir = call?.direction ?? "incoming"
        let simLabel: String? = call?.slotIndex.flatMap { idx in
            idx >= 0 ? dashboardText("SIM \(idx + 1)", "سیم‌کارت \(idx + 1)") : nil
        }
        let started = CallRecordingEngine.shared.startRecording(
            kind: .callRecording,
            callerName: caller,
            phoneNumber: number,
            direction: dir,
            simLabel: simLabel
        )
        isRecording = started
        if !started {
            errorMessage = dashboardText("Could not start call recording.", "شروع ضبط مکالمه ممکن نشد.")
        } else {
            errorMessage = nil
        }
    }

    private func voicemailNumber(for id: String) -> String {
        var candidates: [String?] = []
        if let key = presentedDeviceCall, localPresentationID(key) == id || key.callID == id {
            candidates.append(deviceCalls.latestEvent(for: key)?.number)
            candidates.append(ownedRecords[key]?.number)
        }
        if let identity = vobleCalls.currentIdentity, identity.callID == id {
            candidates.append(identity.number)
        }
        for record in [remoteCall, activeCall].compactMap({ $0 }) where record.id == id {
            candidates.append(record.number)
        }
        return candidates.compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .first { $0.contains(where: { $0.isNumber }) } ?? ""
    }

    func answerWithVoicemail() async {
        let call = remoteCall ?? activeCall ?? pendingOutgoingCall
        let callID = callLifecycleSnapshot.callID ?? call?.id ?? remoteRelay.activeCallID ?? ""
        let number = voicemailNumber(for: callID)
        let caller = number.isEmpty ? dashboardText("Unknown", "ناشناس") : (contacts.resolvedCallerName(for: number) ?? number)
        let simLabel: String? = call?.slotIndex.flatMap { idx in
            idx >= 0 ? dashboardText("SIM \(idx + 1)", "سیم‌کارت \(idx + 1)") : nil
        }
        SmartVoicemailController.shared.armForCall(
            callID: callID,
            callerName: caller,
            phoneNumber: number,
            simLabel: simLabel,
            additionalIDs: [
                call?.id,
                call?.androidID,
                presentedDeviceCall?.callID,
                presentedDeviceCall.map { localPresentationID($0) },
                vobleCalls.currentIdentity?.callID,
                remoteRelay.activeCallID
            ]
        )
        await answer()
    }

    func takeOverFromVoicemail() {
        SmartVoicemailController.shared.takeOverCall()
        isRecording = CallRecordingEngine.shared.isRecording
        // Re-open the iPhone microphone cleanly now that the user took over the call!
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.remoteRelay.hasActiveCall && self.currentCallTransport != .bluetooth {
                await self.remoteRelay.restartAudioForVoicemailTakeOver()
            } else if self.currentCallTransport == .bluetooth || self.vobleAudio.voicemailNoMicMode {
                await self.vobleAudio.restartForVoicemailTakeOver()
            } else if self.audio.active && self.audio.voicemailNoMicMode {
                self.audio.deactivate(preservingSharedSession: self.callKit.managesCurrentCall)
                await self.startCallAudioIfReady()
            }
        }
    }

    /// The on-device intercom stage outputs a dial link, does not record phone numbers; Release builds are removed completely.
    private func debugDialLog(_ message: String) {
#if DEBUG
        print(String(describing: "[iTamas Dial] \(message)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
    }

    func sendSMS(to phone: String, content: String, simSlotIDOverride: String? = nil) async -> Bool {
        let boundAtStart = boundAgentID
        let target = Self.validatedNumber(phone)
        let body = content.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty, !body.isEmpty, body.count <= 2_000 else { return false }
        var smsRoute = "none"
        var smsSlotLabel = "-"
        do {
            // The outgoing SMS selection is independent of the current call's
            // immutable PCM route and of the legacy default browser's status.
            let localAPI: iTamasAPI?
            if let boundAtStart {
                localAPI = localDevices.api(for: boundAtStart) ?? verifiedVoWLANAPI()
            } else {
                localAPI = verifiedVoWLANAPI()
            }
            // A signed VoWLAN health check is the reachability authority. The global
            // polling flags can briefly lag during route switches and must not disable SMS.
            let localReachable = localAPI != nil
            let preferRemote = prefersRemoteRelay
            let smsAgentID = preferRemote
                ? (remoteRelay.deviceInformation?.agentID ?? boundAtStart ?? currentAndroidAgent?.id)
                : (boundAtStart ?? currentAndroidAgent?.id)
            let smsSlot = simSlotIDOverride ?? smsAgentID.flatMap { selectedSMSSlotID(for: $0, recipient: target) }
            let voBLEReady = voble.state == .ready
                && (boundAtStart == nil || voble.authenticatedIdentity == boundAtStart)
            if preferRemote {
                smsRoute = "remote_relay"
            } else if localReachable {
                smsRoute = "vowlan"
            } else if voBLEReady {
                smsRoute = "voble"
            } else if remoteRelay.isReadyForCommands {
                smsRoute = "remote_relay"
            } else {
                smsRoute = CloudModePreference.isEnabled() ? "cloud" : "none"
            }
            smsSlotLabel = smsSlot ?? "-"
            let startRoute = smsRoute
            let startSlot = smsSlotLabel
            let startChars = body.count
            let startBound = boundAtStart != nil
            let slotLabel: String? = smsAgentID.flatMap { id in
                let slots = smsSIMSlots(for: id)
                let chosen = slots.first { $0.id == smsSlot }
                    ?? slots.first(where: { $0.isDefaultSMS == true || $0.isDefault == true })
                    ?? slots.first
                    ?? radioSlots(for: id).first
                return chosen.map { slot in
                    if let idx = slot.slotIndex, idx >= 0 { return "SIM \(idx + 1)" }
                    return slot.label
                }
            }
            // Show outgoing bubble IMMEDIATELY (optimistic UI) instead of waiting 3-10s for carrier/remote round-trip.
            let optimisticDeliveryID = "out-\(UUID().uuidString.lowercased())"
            let optimisticMessage = SMSMessage(
                sender: target,
                content: body,
                code: nil,
                timestamp: Date(),
                deliveryID: optimisticDeliveryID,
                direction: .outgoing,
                sourceAgentID: smsAgentID,
                simSlot: slotLabel
            )
            let canSendAnyRoute = localReachable || voBLEReady || remoteRelay.isReadyForCommands || CloudModePreference.isEnabled()
            if canSendAnyRoute {
                messages = normalizedMessages(messages + [optimisticMessage])
            }
            Task {
                await AgentVerboseTraceRecorder.shared.recordEvent(
                    source: "ios", category: "sms", phase: "send_start",
                    title: "Send a text",
                    fields: ["route": startRoute, "slot": startSlot,
                             "chars": String(startChars),
                             "bound": String(startBound)]
                )
            }
            let result: SMSSendResult
            if preferRemote {
                var fields: [String: Any] = ["number": target, "message": body]
                if let smsSlot { fields["sim_account"] = smsSlot }
                let response = try await remoteRelay.sendCommand("sms_send", body: fields, timeout: 50)
                guard response.ok else {
                    throw RemoteRelayError.serverError(response.detail.isEmpty ? response.code : response.detail)
                }
                result = SMSSendResult(sent: true, segments: Int(response.detail) ?? 1)
            } else if localReachable {
                result = try await localAPI!.sendSMS(to: target, message: body, simAccount: smsSlot)
            } else if voBLEReady {
                do {
                    let response = try await voble.sendSMS(
                        to: target, message: body, simAccount: smsSlot)
                    guard response.success else {
                        throw VoBLECentralError.bluetooth(
                            response.detail.isEmpty ? response.code : response.detail)
                    }
                    result = SMSSendResult(sent: true, segments: Int(response.detail) ?? 1)
                } catch {
                    // Seamless failover to Remote Server if Bluetooth just dropped out of range
                    if remoteRelay.isReadyForCommands {
                        smsRoute = "remote_relay_failover"
                        var fields: [String: Any] = ["number": target, "message": body]
                        if let smsSlot { fields["sim_account"] = smsSlot }
                        let response = try await remoteRelay.sendCommand("sms_send", body: fields, timeout: 50)
                        guard response.ok else {
                            throw RemoteRelayError.serverError(response.detail.isEmpty ? response.code : response.detail)
                        }
                        result = SMSSendResult(sent: true, segments: Int(response.detail) ?? 1)
                    } else {
                        throw error
                    }
                }
            } else if remoteRelay.isReadyForCommands {
                var fields: [String: Any] = ["number": target, "message": body]
                if let smsSlot { fields["sim_account"] = smsSlot }
                let response = try await remoteRelay.sendCommand("sms_send", body: fields, timeout: 50)
                guard response.ok else {
                    throw RemoteRelayError.serverError(response.detail.isEmpty ? response.code : response.detail)
                }
                result = SMSSendResult(sent: true, segments: Int(response.detail) ?? 1)
            } else if CloudModePreference.isEnabled() {
                let route: CloudCommandTarget
                if let cached = cloudDialTarget(bound: boundAtStart) {
                    route = cached
                    CloudAgentTargetStore.remember(route.agentID)
                } else {
                    let status = try await VoIPPushController.shared.fetchCloudAgentStatus()
                    route = try cloudTarget(status: status, bound: boundAtStart,
                                            requireOnline: false)
                    CloudAgentTargetStore.remember(route.agentID)
                }
                if smsSlot != nil, route.agentID != smsAgentID {
                    throw CloudCommandError.failed("SMS sending device has changed, please re-select card")
                }
                result = try await VoIPPushController.shared.sendCloudSMS(to: target, message: body, target: route, simAccount: smsSlot)
            } else {
                throw CloudCommandError.cloudModeDisabled
            }
            let sentPhase = result.sent ? "sent" : "not_sent"
            let sentTitle = result.sent ? "Text message has been sent" : "Text message not sent"
            let sentSegments = result.segments ?? 0
            let sentRoute = smsRoute
            let sentSlot = smsSlotLabel
            let sent = result.sent
            Task {
                await AgentVerboseTraceRecorder.shared.recordEvent(
                    source: "ios", category: "sms",
                    phase: sentPhase, title: sentTitle,
                    fields: ["route": sentRoute, "slot": sentSlot,
                             "segments": String(sentSegments)],
                    isFailure: !sent
                )
            }
            if result.sent {
                if let smsAgentID, let smsSlot {
                    SMSSIMPreference.select(smsSlot, agentID: smsAgentID, recipient: target)
                }
                if !historyStore.saveMessages([optimisticMessage]) {
                    errorMessage = "SMS sent but saved to this machine failed, please refresh confirmation later"
                } else if let latest = historyStore.messageSnapshot() {
                    messages = normalizedMessages(latest)
                }
            } else {
                messages.removeAll { $0.deliveryID == optimisticDeliveryID }
            }
            if localReachable { await refreshMessages(silently: true) }
            return result.sent
        } catch {
            messages.removeAll { $0.deliveryID?.hasPrefix("out-") == true && $0.sender == target && $0.content == body && Date().timeIntervalSince($0.timestamp) < 60 }
            let failureDetail = error.localizedDescription
            let failureType = String(describing: type(of: error))
            let failureRoute = smsRoute
            let failureSlot = smsSlotLabel
            Task {
                await AgentVerboseTraceRecorder.shared.recordEvent(
                    source: "ios", category: "sms", phase: "send_failed",
                    title: "SMS sending failed",
                    detail: failureDetail,
                    fields: ["route": failureRoute, "slot": failureSlot,
                             "error_type": failureType],
                    isFailure: true
                )
            }
            errorMessage = error.localizedDescription
            return false
        }
    }

    func sendWatchSMSReply(recipient: String, body: String, agentID: String, slotID: String) async -> WatchSMSReplyOutcome {
        guard !callLifecycleSnapshot.state.representsCall else { return .failed("Send text after the call") }
        guard PairedAndroidDeviceStore.records().contains(where: { $0.id == agentID }),
              let api = localDevices.api(for: agentID) else { return .failed("Android device is not VoWLAN Connect") }
        guard let slot = localDevices.metadata(for: agentID)?.simSlots?.first(where: { $0.id == slotID }) else {
            return .failed("Send card has changed, please re-select")
        }
        do {
            let result = try await api.sendSMS(to: recipient, message: body, simAccount: slot.id)
            guard result.sent else { return .failed("Android Report Text Message Not Sent") }
            let label = slot.slotIndex.map { "SIM \($0 + 1)" } ?? slot.label
            saveSentMessage(recipient: recipient, content: body, agentID: agentID, simSlot: label)
            return .sent
        } catch {
            // The write may have reached Android before transport failed.
            return .uncertain
        }
    }

    private func receiveVoBLESMS(_ sms: VoBLEAndroidSMS, agentID: String?) {
        guard !sms.content.isEmpty else { return }
        let dedupKey = sms.deliveryID.isEmpty
            ? "\(sms.sender)|\(sms.content)|\(sms.timestamp)"
            : "id:\(sms.deliveryID)"
        if !sms.deliveryID.isEmpty && remoteRelay.isReadyForCommands {
            remoteRelay.acknowledgeSMS(deliveryID: sms.deliveryID)
        }
        if recentIncomingSMSKeys.contains(dedupKey) { return }
        recentIncomingSMSKeys.append(dedupKey)
        if recentIncomingSMSKeys.count > 64 { recentIncomingSMSKeys.removeFirst(16) }
        let started = ProcessInfo.processInfo.systemUptime
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        let timestamp = formatter.date(from: sms.timestamp)
            ?? ISO8601DateFormatter().date(from: sms.timestamp)
            ?? Date()
        var message = SMSMessage(
            sender: sms.sender.isEmpty ? "Unknown number" : sms.sender,
            content: sms.content,
            code: nil,
            timestamp: timestamp,
            deliveryID: sms.deliveryID.isEmpty ? nil : sms.deliveryID,
            direction: .incoming,
            sourceAgentID: agentID,
            simSlot: sms.simSlot.isEmpty ? nil : sms.simSlot
        )
        if let agentID, !agentID.isEmpty { message.sourceAgentID = agentID }
        let hasVerificationCode = SMSVerificationCodeExtractor.extract(from: message.content) != nil
        let isKnownContact = contacts.contact(for: message.sender) != nil
        let isSpamSMS = UnknownSendersPreference.isSpamMessage(
            content: message.content,
            sender: message.sender,
            isKnownContact: isKnownContact,
            hasVerificationCode: hasVerificationCode
        )
        let silenceUnknown = isSpamSMS
            || (!hasVerificationCode
                && UnknownSendersPreference.isFilterEnabled()
                && UnknownSendersPreference.isSilenceNotificationsEnabled()
                && !isKnownContact)
        if !silenceUnknown && historyStore.canNotifyBeforeIngestion(message) {
            incomingSMSNotifier.notify(
                message: message,
                displayName: contacts.displayName(for: message.sender)
            )
        }
        let saved = PairedAndroidDeviceStore.withSMSIdentitySnapshot(
            localAgentIDs: localDevices.agentIDs, defaults: pairedDeviceDefaults
        ) { current in historyStore.ingestMessages([message], legacySourceAgentID: current.uniqueAgentID) }
        let storageMS = Int((ProcessInfo.processInfo.systemUptime - started) * 1_000)
        guard let saved else { return }
        if let incoming = saved.newMessages.first {
            if !silenceUnknown {
                incomingSMSNotifier.notify(
                    message: incoming,
                    displayName: contacts.displayName(for: incoming.sender)
                )
            }
            let elapsedMS = Int((ProcessInfo.processInfo.systemUptime - started) * 1_000)
            Task {
                await AgentVerboseTraceRecorder.shared.recordEvent(
                    source: "ios", category: "sms", phase: "received_voble",
                    title: "VoBLE SMS saved and passed to notifier",
                    fields: ["slot": incoming.simSlot ?? "-", "processing_ms": String(elapsedMS),
                             "storage_ms": String(storageMS)]
                )
            }
            SMSVerificationCodeClipboard.handle([incoming])
        }
        messages = normalizedMessages(saved.messages)
    }

    func refreshMessages(silently: Bool = false) async {
        do {
            if let samsungAPI = verifiedVoWLANAPI() {
                try await samsungAPI.refreshSMS()
                await loadMessagesFromAgent(silently: silently, reportingAgent: samsungAPI)
                if !silently { errorMessage = nil }
                return
            }
            if let central = readyBluetoothCentral {
                _ = try? await central.send(command: "sms_refresh")
                reloadMessagesFromLocalStore()
                if !silently { errorMessage = nil }
                return
            }
            if remoteRelay.isReadyForCommands {
                await remoteRelay.requestSMSRefresh()
                reloadMessagesFromLocalStore()
                if !silently { errorMessage = nil }
                return
            }
            throw CallKitBridgeError.noReachableTransport
        } catch {
            if !silently { errorMessage = error.localizedDescription }
        }
    }

    /// The URC has had the Agent read a single text message; the event path takes only the delivery queue and no longer triggers full CMGL.
    func loadMessagesFromAgent(
        silently: Bool = false,
        notifyIfBackground: Bool = true,
        agentID: String? = nil,
        reportingAgent: iTamasAPI? = nil
    ) async {
        do {
            guard let currentAgent = verifiedVoWLANAPI() ?? reportingAgent else {
                if readyBluetoothCentral != nil || remoteRelay.isReadyForCommands {
                    reloadMessagesFromLocalStore()
                    if !silently { errorMessage = nil }
                    return
                }
                throw CallKitBridgeError.noReachableTransport
            }
            let producer = reportingAgent ?? currentAgent
            // Snapshot a verified producer before suspension; never trust an
            // inbox-supplied device label or the selection after the await.
            let producerID = agentID ?? resolvedSourceAgentID(for: producer)
            let identitySnapshot = PairedAndroidDeviceStore.smsIdentitySnapshot(
                localAgentIDs: localDevices.agentIDs, defaults: pairedDeviceDefaults)
            let fetched = try await AgentSMSInboxFetch.fetch(
                reportingAgent: reportingAgent, discoveredAgent: currentAgent
            )
            let remoteMessages = fetched.messages.map { original in
                var message = original
                message.sourceAgentID = producerID
                return message
            }
            let saved = PairedAndroidDeviceStore.withSMSIdentitySnapshot(
                localAgentIDs: localDevices.agentIDs, defaults: pairedDeviceDefaults
            ) { current in
                historyStore.ingestMessages(remoteMessages, legacySourceAgentID: identitySnapshot.legacySource(comparedTo: current))
            }
            guard let saved else { throw CocoaError(.fileWriteUnknown) }
            setMessagesIfChanged(saved.messages)
            let newlyReceived = saved.newMessages.sorted { $0.timestamp < $1.timestamp }
            SMSVerificationCodeClipboard.handle(newlyReceived)
            // Persist first, then schedule the user-facing alert before waiting on
            // Android's delivery acknowledgment. The Messages screen can update
            // immediately, so the notification must not be held behind that RTT.
            if notifyIfBackground {
                let candidates = historyStore.visibleMessages(newlyReceived).filter { !$0.isOutgoing && $0.importedFromAndroid != true }
                for message in candidates.suffix(3) {
                    let hasOTP = SMSVerificationCodeExtractor.extract(from: message.content) != nil
                    let known = contacts.contact(for: message.sender) != nil
                    let isSpam = UnknownSendersPreference.isSpamMessage(
                        content: message.content,
                        sender: message.sender,
                        isKnownContact: known,
                        hasVerificationCode: hasOTP
                    )
                    let silence = isSpam
                        || (!hasOTP
                            && UnknownSendersPreference.isFilterEnabled()
                            && UnknownSendersPreference.isSilenceNotificationsEnabled()
                            && !known)
                    guard !silence else { continue }
                    incomingSMSNotifier.notify(
                        message: message,
                        displayName: contacts.displayName(for: message.sender)
                    )
                }
            }
            // ACK the original wire delivery, only after durable save/tombstone migration.
            let acknowledged = remoteMessages.filter { saved.acceptedMessageIDs.contains($0.id) }.compactMap(\.deliveryID)
            if !acknowledged.isEmpty { try? await fetched.agent.acknowledgeMessages(ids: acknowledged) }
            // Another ingress or deletion may occur during ACK; disk remains authoritative.
            if let latest = historyStore.messageSnapshot() { setMessagesIfChanged(latest) }
            if !silently { errorMessage = nil }
        } catch {
            if !silently { errorMessage = error.localizedDescription }
        }
    }

    func clearLocalMessages() {
        deleteMessages(ids: Set(messages.map(\.id)))
    }

    func deleteMessages(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        guard historyStore.deleteMessages(ids: ids, from: messages) else {
            errorMessage = "Please try again later."
            return
        }
        if let committed = historyStore.messageSnapshot() {
            messages = normalizedMessages(committed)
        } else {
            messages = historyStore.visibleMessages(messages.filter { !ids.contains($0.id) })
        }
        errorMessage = nil
    }

    func deleteCallHistory(ids: Set<String>) {
        guard !ids.isEmpty else { return }
        let remaining = callHistory.filter { !ids.contains($0.id) }
        guard historyStore.saveCallHistory(remaining) else {
            errorMessage = "Unable to delete native call log, please try again later"
            return
        }
        callHistory = remaining
        errorMessage = nil
    }

    func reloadMessagesFromLocalStore() {
        restoreLocalHistory()
    }

    /// Merge disk copies into current memory, only increase or update records, never clear interface data with empty reads.
    private func restoreLocalHistory() {
        let storedCalls = historyStore.loadCallHistory()
        if !storedCalls.isEmpty {
            var callsByID: [String: CallRecord] = [:]
            for record in callHistory { callsByID[record.id] = record }
            for record in storedCalls {
                if let existing = callsByID[record.id], existing.updatedAt.timeIntervalSinceReferenceDate >= record.updatedAt.timeIntervalSinceReferenceDate {
                    continue
                }
                callsByID[record.id] = record
            }
            callHistory = normalizedCallHistory(Array(callsByID.values))
        }

        if let storedMessages = historyStore.messageSnapshot() {
            // Store transactions already union deliveries. Re-unioning stale UI
            // snapshots here would resurrect the unscoped side of a migration.
            setMessagesIfChanged(storedMessages)
        }
        consumePendingNotificationReads()
    }

    /// The remote list may be shorter due to module restart, automatic cleanup or offline, so only do and set, no phone copy is deleted.
    private func mergeCallHistory(_ remote: [CallRecord], agentID: String?, source: iTamasAPI) async -> [CallRecord] {
        if let agentID {
            if persistDeviceHistory(remote, agentID: agentID) {
                try? await source.acknowledgeCallHistory(ids: remote.map(\.id))
            }
            return callHistory
        }
        var byID: [String: CallRecord] = [:]
        for record in callHistory {
            if let existing = byID[record.id], existing.updatedAt.timeIntervalSinceReferenceDate >= record.updatedAt.timeIntervalSinceReferenceDate { continue }
            byID[record.id] = record
        }
        let reconciledRemote = LocalHistoryStore.absorbImportedCallDuplicates(byID: &byID, incoming: remote)
        for record in reconciledRemote {
            if let local = byID[record.id], local.updatedAt > record.updatedAt {
                continue
            }
            byID[record.id] = record
        }
        let merged = normalizedCallHistory(Array(byID.values))
        if !remote.isEmpty, historyStore.saveCallHistory(merged) {
            // Only the cell phone copy is written successfully to confirm the module, and the module will still remain undelivered queue when disconnected.
            let persistedIDs = Set(merged.map(\.id))
            let acknowledgedIDs = remote.map(\.id).filter { persistedIDs.contains($0) }
            try? await source.acknowledgeCallHistory(ids: acknowledgedIDs)
        }
        return merged
    }

    /// The module does not call back the sent SMS message at the Inbox interface, so the phone local history is written immediately after the send is successful.
    private func saveSentMessage(recipient: String, content: String, agentID: String?, simSlot: String?) {
        let updatedMessages = SMSHistoryPolicy.appendingSentMessage(
            recipient: recipient,
            content: content,
            at: .now,
            to: [],
            limit: maxMessageCount,
            sourceAgentID: agentID,
            simSlot: simSlot
        )
        if !historyStore.saveMessages(updatedMessages) {
            errorMessage = "SMS sent but saved to this machine failed, please refresh confirmation later"
        } else if let latest = historyStore.messageSnapshot() { messages = normalizedMessages(latest) }
    }

    private func normalizedCallHistory(_ records: [CallRecord]) -> [CallRecord] {
        let sorted = records.sorted { $0.updatedAt > $1.updatedAt }
        let retained = Set(sorted.prefix(maxCallHistoryCount).map(\.id))
        return sorted.filter { $0.importedFromAndroid == true || retained.contains($0.id) }
    }

    private func setMessagesIfChanged(_ records: [SMSMessage]) {
        let updated = normalizedMessages(records)
        if updated != messages {
            messages = updated
        }
    }

    private func normalizedMessages(_ records: [SMSMessage]) -> [SMSMessage] {
        let sorted = SMSHistoryPolicy.deduplicated(records.filter { !Self.isSystemSMSStatus($0) })
            .sorted { $0.timestamp == $1.timestamp ? $0.id > $1.id : $0.timestamp > $1.timestamp }
        let retained = Set(sorted.prefix(maxMessageCount).map(\.id))
        return sorted.filter { $0.importedFromAndroid == true || retained.contains($0.id) }
    }

    private static func isSystemSMSStatus(_ message: SMSMessage) -> Bool {
        // MIUI Messages posts a service-status notification with this text;
        // it is not an SMS and must not appear in the conversation list.
        (message.sender.contains("\u{77ed}\u{4fe1}") && message.sender.contains("\u{6b63}\u{5728}\u{8fd0}\u{884c}"))
            || message.content.contains("\u{70b9}\u{6309}\u{5373}\u{53ef}\u{4e86}\u{89e3}\u{8be6}\u{60c5}\u{6216}\u{505c}\u{6b62}\u{5e94}\u{7528}")
    }

    private func perform(
        allowWhileBusy: Bool = false,
        _ operation: () async throws -> Void
    ) async {
        guard allowWhileBusy || !isBusy else { return }
        activeOperationCount += 1
        isBusy = true
        defer {
            activeOperationCount -= 1
            isBusy = activeOperationCount > 0
        }
        let feedbackRevision = callEndFeedbackRevision
        do {
            try await operation()
            // A late dial acknowledgement must not erase a newer terminal notice.
            if callEndFeedbackRevision == feedbackRevision { errorMessage = nil }
        } catch {
            errorMessage = error.localizedDescription
        }
    }

    func makeLocalAudioStartupInvalidationCheck() -> () -> LocalCallAudioRollbackReason? {
        let startupTransport = currentCallTransport
        let startupPCMRoute = currentPCMRoute
        if let key = presentedDeviceCall, let route = deviceCallRouter.route(for: key) {
            return { [weak self] in
                guard let self else { return .callChanged }
                guard !Task.isCancelled else { return .taskCancelled }
                guard self.presentedDeviceCall == key, self.deviceCalls.active == key else { return .callChanged }
                guard self.deviceCallContext.media.owner == key else { return .mediaOwnerChanged }
                guard self.deviceCallRouter.route(for: key) == route,
                      self.currentCallTransport == startupTransport,
                      self.currentPCMRoute == startupPCMRoute else { return .routeChanged }
                guard self.deviceCalls.latestEvent(for: key)?.state == .active else { return .callNotActive }
                return nil
            }
        }
        let startupCall = callLifecycleSnapshot
        let startupAttempt = outgoingAttemptID
        return { [weak self] in
            guard let self else { return .callChanged }
            guard !Task.isCancelled else { return .taskCancelled }
            let current = self.callLifecycleSnapshot
            guard current.callID == startupCall.callID, current.callUUID == startupCall.callUUID,
                  current.generation == startupCall.generation else { return .callChanged }
            guard current.state == .active else { return .callNotActive }
            guard self.outgoingAttemptID == startupAttempt else { return .callChanged }
            guard !WatchCallCoordinator.shared.ownsMedia(callID: current.callID),
                  self.deviceCallContext.media.owner == nil else { return .mediaOwnerChanged }
            guard self.currentCallTransport == startupTransport,
                  self.currentPCMRoute == startupPCMRoute else { return .routeChanged }
            return nil
        }
    }

    /// Only a canonical, paired WLAN call can negotiate early media. No relay,
    /// unscoped legacy PCM, URL supplied by the peer, or microphone is used here.
    private func startEarlyMediaIfEligible() {
        guard carrierEarlyMediaEnabled else { return }
        guard callLifecycleSnapshot.state == .connecting,
              let key = presentedDeviceCall,
              let route = deviceCallRouter.route(for: key), route.transport == .vowlan,
              deviceCallContext.media.owner == key,
              deviceCalls.latestEvent(for: key)?.direction == "outgoing",
              deviceCallRouter.hasDialReceipt(for: key),
              let target = deviceCallRouter.wlanTarget(for: route.systemUUID, agentID: key.agentID),
              !callKit.managesCurrentCall || callKit.audioSessionIsActive,
              earlyMediaAttempted.insert(route.systemUUID).inserted else { return }
        earlyMediaTask?.cancel()
        carrierEarlyMediaNotice = "Waiting for carrier voice · Not connected yet"
        let snapshot = callLifecycleSnapshot
        earlyMediaTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let current = { !Task.isCancelled && self.callLifecycleSnapshot.callUUID == snapshot.callUUID
                && self.callLifecycleSnapshot.state == .connecting
                && self.presentedDeviceCall == key && self.deviceCallContext.media.owner == key }
            if current(), !self.audio.active { self.audio.updateCallTone(for: self.remoteCall) }
            let offset = target.api.route.credential?.clockOffset ?? 0
            var owner: UUID?
            var sessionID: String?
            var leaseTask: Task<Void, Never>?
            @MainActor func stopPlayback() {
                guard let owner, self.audio.sessionOwner == owner, self.audio.receiveOnly else { return }
                self.audio.deactivate(preservingSharedSession: self.callKit.managesCurrentCall)
                if current() { self.audio.updateCallTone(for: self.remoteCall) }
            }
            defer { leaseTask?.cancel(); stopPlayback() }
            let outcome = await EarlyMediaNegotiator.run(clockOffset: offset, isCurrent: current,
                onPending: { leaseTask?.cancel(); stopPlayback() },
                probe: { try await target.api.probeEarlyMedia(agentID: key.agentID, callID: target.backendID) },
                accept: { grant in
                    guard current() else { return false }
                    if sessionID != grant.sessionID || !self.audio.active || !self.audio.receiveOnly
                        || self.audio.sessionOwner != owner || self.audio.errorMessage != nil {
                        stopPlayback()
                        let nextOwner = UUID()
                        owner = nextOwner
                        guard await self.audio.activateForCall(route: Self.pcmRoute(for: target.api.route),
                            sessionAlreadyActive: self.callKit.managesCurrentCall, owner: nextOwner,
                            earlyMedia: grant, isCurrent: current), current(),
                            self.audio.sessionOwner == nextOwner, self.audio.receiveOnly else { return false }
                        sessionID = grant.sessionID
                    }
                    guard let owner, self.audio.renewEarlyMedia(grant, owner: owner) else { return false }
                    // Independent deadline: even a slow renewal GET must never
                    // extend playback beyond the last authenticated lease.
                    leaseTask?.cancel()
                    let leaseOwner = owner
                    let seconds = max(0, Double(grant.expiresAt) - Date().timeIntervalSince1970 - offset)
                    leaseTask = Task { @MainActor in
                        do { try await Task.sleep(for: .seconds(seconds)) } catch { return }
                        guard current(), self.audio.sessionOwner == leaseOwner,
                              self.audio.receiveOnly else { return }
                        stopPlayback()
                    }
                    return true
                })
            if current() {
                switch outcome {
                case .unsupported: self.carrierEarlyMediaNotice = "Device does not provide access to front audio · Use Local Waiting Tone"
                case .unavailable, .timedOut, .revoked: self.carrierEarlyMediaNotice = "Operator voice is not available · Use Local Waiting Tone"
                case .cancelled: break
                }
            }
            await AgentVerboseTraceRecorder.shared.recordEvent(source: "APP", category: "early-media",
                phase: "negotiation_finished", title: "End of Voice Consultation before Connecting", fields: ["outcome": outcome.rawValue])
        }
    }

    private func startCallAudioIfReady() async {
        guard !Task.isCancelled else { return }
        if remoteRelay.hasActiveCall && currentCallTransport != .bluetooth {
            backgroundStandby.suspendForCall()
            if callLifecycleSnapshot.state == .active || remoteRelay.activeCallState == "active" {
                await remoteRelay.ensureRemoteAudioStarted(
                    managedByCallKit: callKit.managesCurrentCall,
                    callKitAudioActive: callKit.audioSessionIsActive
                )
            }
            return
        }
        if callLifecycleSnapshot.state == .connecting { startEarlyMediaIfEligible() }
        let cloudSession = IPhoneCloudCallSession.shared
        cloudSession.onEarlyPlayback = { [weak self, weak cloudSession] in
            guard let self, let cloudSession, self.currentCallTransport == .cloud,
                  cloudSession.earlyMediaAudible,
                  self.callLifecycleSnapshot.callUUID == cloudSession.call?.uuid else { return }
            self.audio.stopCallTone()
        }
        if cloudSession.call != nil, cloudSession.answered {
            await performCallAudioStartup()
            return
        }
        guard callLifecycleSnapshot.state == .active, !audio.active else { return }
        await localAudioStartup.run { [weak self] in
            await self?.performCallAudioStartup()
        }
    }

    private func performCallAudioStartup() async {
        guard !Task.isCancelled else { return }
        if remoteRelay.hasActiveCall && currentCallTransport != .bluetooth {
            backgroundStandby.suspendForCall()
            await remoteRelay.ensureRemoteAudioStarted(
                managedByCallKit: callKit.managesCurrentCall,
                callKitAudioActive: callKit.audioSessionIsActive
            )
            return
        }
        if let key = presentedDeviceCall, deviceCallRouter.route(for: key) != nil {
            guard deviceCallContext.media.owner == key, currentCallTransport == .vowlan else { return }
        }
        if WatchCallCoordinator.shared.ownsMedia(callID: activeCall?.id)
            || WatchCallCoordinator.shared.ownsMedia(callID: remoteCall?.id)
            || WatchCallCoordinator.shared.ownsMedia(callID: callLifecycleSnapshot.callID) {
            return
        }
        let managedByCallKit = callKit.managesCurrentCall
        let cloudSession = IPhoneCloudCallSession.shared
        cloudSession.onEarlyPlayback = { [weak self, weak cloudSession] in
            guard let self, let cloudSession, self.currentCallTransport == .cloud,
                  cloudSession.earlyMediaAudible,
                  self.callLifecycleSnapshot.callUUID == cloudSession.call?.uuid else { return }
            self.audio.stopCallTone()
        }
        if cloudSession.call != nil, cloudSession.answered {
            if CloudCallAudioStartupPolicy.shouldStart(
                answered: true,
                mediaPrepared: cloudSession.isPrepared,
                lifecycleState: cloudSession.lifecycleState,
                isOutgoing: cloudSession.call?.isOutgoing == true,
                managedByCallKit: managedByCallKit,
                callKitAudioSessionActive: callKit.audioSessionIsActive
            ) {
                backgroundStandby.suspendForCall()
                currentCallTransport = .cloud
                cloudSession.startAudioWithRetry()
            }
            return
        }
        guard !managedByCallKit || callKit.audioSessionIsActive else { return }
        guard !Task.isCancelled, callLifecycleSnapshot.state == .active, !audio.active else { return }
        let owner = UUID()
        let invalidationReason = makeLocalAudioStartupInvalidationCheck()
        let isCurrent = { invalidationReason() == nil }
        backgroundStandby.suspendForCall()

        do {
            guard let localAPI = reachableLocalAPI else {
                backgroundStandby.resumeAfterCall()
                errorMessage = "Local voice routing is not locked yet"
                return
            }
            let pcmRoute = currentPCMRoute ?? Self.pcmRoute(for: localAPI.route)
            // Complete the microphone authorization and AVAudioEngine boot before the Agent starts waiting for the PCM
            // Client. Otherwise, the first authorization stay exceeds the agent’s waiting window, the helper is killed early.
            let outcome = try await LocalCallAudioStartupCoordinator.start(
                invalidationReason: invalidationReason,
                activatePhoneAudio: { [audio] in
                    await audio.activateForCall(route: pcmRoute, sessionAlreadyActive: managedByCallKit,
                                                owner: owner, isCurrent: isCurrent)
                },
                registerAgentAudio: {
                    let started = ProcessInfo.processInfo.systemUptime
                    Task { await AgentVerboseTraceRecorder.shared.recordAudioStartup(phase: "agent_register") }
                    let outcome: CallAudioRegistrationOutcome
                    do { outcome = try await CallAudioRegistrationCoordinator.register(service: localAPI) }
                    catch {
                        Task { await AgentVerboseTraceRecorder.shared.recordAudioStartup(phase: "failed") }
                        throw error
                    }
                    let elapsed = Int((ProcessInfo.processInfo.systemUptime - started) * 1_000)
                    Task { await AgentVerboseTraceRecorder.shared.recordAudioStartup(
                        phase: outcome == .registered ? "agent_ready" : "failed", elapsedMilliseconds: elapsed
                    ) }
                    return outcome
                },
                rollbackPhoneAudio: { [audio] reason in
                    Task { await AgentVerboseTraceRecorder.shared.recordAudioStartup(
                        phase: "rollback", rollbackReason: reason) }
                    guard audio.sessionOwner == owner else { return }
                    // A replaced BLE/cloud call may already own AVAudioSession.
                    audio.deactivate(preservingSharedSession: !isCurrent())
                    if isCurrent() { try? await localAPI.setAudioHostEnabled(false) }
                }
            )
            guard outcome == .started else {
                if isCurrent() || !callLifecycleSnapshot.state.representsCall {
                    backgroundStandby.resumeAfterCall()
                }
                return
            }
            if currentCallTransport == nil {
                let transport: CallTransport
                switch localAPI.route {
                case .vowlan: transport = .vowlan
                }
                lockLocalTransport(transport, api: localAPI, pcmRoute: pcmRoute)
            }
        } catch {
            // The coordinator already rolled back only this startup's resources.
            guard isCurrent() else { return }
            backgroundStandby.resumeAfterCall()
            errorMessage = "Unable to register call audio:\(error.localizedDescription)"
            return
        }
    }

    private func waitForLocalIncomingRoute() async -> (iTamasAPI, PCMRoute)? {
        // Cold launch from CallKit can answer before Bonjour/VoWLAN discovery has
        // completed. Retry briefly instead of failing the call immediately.
        for attempt in 0..<20 {
            if let route = await readyVoWLANRoute(waitForProbe: false) { return route }
            // A cloud media URL in the APNs payload does not mean the local
            // route is ready. Keep waiting unless another call already owns
            // the local presentation.
            if activeCall != nil { return nil }
            if attempt < 19 { try? await Task.sleep(for: .milliseconds(400)) }
        }
        return nil
    }

    func readyVoWLANRoute(waitForProbe: Bool = true) async -> (iTamasAPI, PCMRoute)? {
        guard !BridgeUserConnection.paused else { return nil }
        if let api = selectedDirectoryAPI { return (api, Self.pcmRoute(for: api.route)) }
        vowlan.startBrowsing()
        if vowlan.availability.isReady(),
           let endpoint = vowlan.availability.endpoint,
           permitsVoWLANEndpoint(endpoint),
           let credential = credentialForVoWLANEndpoint(endpoint) {
            return (
                iTamasAPI(route: .vowlan(endpoint: endpoint, credential: credential)),
                .vowlan(endpoint: endpoint, credential: credential)
            )
        }
        if waitForProbe { await vowlan.probeNow() } else { vowlan.probeInBackground() }
        if vowlan.availability.isReady(), let endpoint = vowlan.availability.endpoint,
           permitsVoWLANEndpoint(endpoint), let credential = credentialForVoWLANEndpoint(endpoint) {
            return (iTamasAPI(route: .vowlan(endpoint: endpoint, credential: credential)),
                .vowlan(endpoint: endpoint, credential: credential))
        }
        // PushKit Available in the background before Bonjour Browser recovery. Last successful poll if clear from
        // VoWLAN, Reuse the same auth endpoint; never put the generic isOnline Mistaking it VoWLAN Reachable.
        guard isOnline, !isReconnecting, let cached = lastSuccessfulLocalAPI,
              case let .vowlan(endpoint, credential) = cached.route,
              permitsVoWLANEndpoint(endpoint) else { return nil }
        return (cached, .vowlan(endpoint: endpoint, credential: credential))
    }

    private func lockLocalTransport(
        _ transport: CallTransport,
        api: iTamasAPI,
        pcmRoute: PCMRoute
    ) {
        currentCallTransport = transport
        currentLocalAPI = api
        currentPCMRoute = pcmRoute
        lockedCallTransport = LockedCallTransport(
            transport: transport,
            generation: callLifecycleSnapshot.generation
        )
        // Cancel long polling that still binds the old local route and let the active state immediately return from VoWLAN.
        restartPolling()
        Task {
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "ios", category: "call_transport", phase: "locked",
                title: transport == .vowlan ? "This pass is locked in VoWLAN" : "Local link for locked module",
                fields: ["generation": String(callLifecycleSnapshot.generation)]
            )
        }
    }

    private func clearLockedTransport() {
        currentCallTransport = nil
        currentLocalAPI = nil
        currentPCMRoute = nil
        lockedCallTransport = nil
    }

    private func endVoWLANCallAfterPathLoss() async {
        guard currentCallTransport == .vowlan else { return }
        let localAPI = currentLocalAPI
        let ending = callLifecycleSnapshot
        audio.deactivate()
        try? await localAPI?.hangupCall(callID: localAPICallID)
        guard callLifecycleSnapshot.callID == ending.callID,
              callLifecycleSnapshot.callUUID == ending.callUUID,
              callLifecycleSnapshot.generation == ending.generation else { return }
        errorMessage = "VoWLAN LAN is disconnected; the current call is over, the next call will automatically select the cloud"
        await AgentVerboseTraceRecorder.shared.recordEvent(
            source: "ios", category: "call_transport", phase: "ended",
            title: "hotspot_lost_no_midcall_handover",
            detail: "VoWLAN LAN path lost, end current call; not migrated to cloud",
            fields: ["generation": String(ending.generation), "end_source": "vowlan_path_loss",
                     "call_uuid": ending.callUUID?.uuidString ?? "none"],
            isFailure: true
        )
        try? await callKit.endCurrentCall()
    }

    /// Allow only common characters on the telephone network to prevent accidental AT control characters from passing into the module agent.
    private static func validatedNumber(_ input: String) -> String {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        let allowed = CharacterSet(charactersIn: "+*#0123456789")
        guard trimmed.count <= 82,
              trimmed.unicodeScalars.allSatisfy({ allowed.contains($0) }) else { return "" }
        return trimmed
    }

    private static func remoteCallRecord(
        from incoming: IncomingVoIPCall,
        state: String,
        startedAt: Date = Date()
    ) -> CallRecord {
        CallRecord(
            id: incoming.callID,
            index: 0,
            direction: "incoming",
            state: state,
            number: incoming.number,
            startedAt: startedAt,
            updatedAt: Date(),
            endedAt: nil,
            missed: false
        )
    }

    private func updateRemoteCallState(_ state: String) {
        guard let incoming = callKit.currentIncomingPush else { return }
        remoteCall = Self.remoteCallRecord(
            from: incoming,
            state: state,
            startedAt: remoteCall?.startedAt ?? Date()
        )
    }
    private func publishWatchLifecycle(
        _ event: CallLifecycleEvent, phase: WatchCallPhase,
        previous: CallLifecycleSnapshot
    ) {
        if let incoming = callKit.currentIncomingPush {
            let continuesPushedCall = incoming.uuid == event.callUUID
                || incoming.callID == event.callID
                || (previous.callID == incoming.callID
                    && previous.callUUID == incoming.uuid
                    && previous.generation == event.generation)
            if continuesPushedCall {
                let aliases = event.callID == incoming.callID ? [] : [event.callID]
                WatchCallCoordinator.shared.publish(
                    callID: incoming.callID, callUUID: incoming.uuid, aliases: aliases, phase: phase,
                    number: incoming.number, callerName: incoming.callerName,
                    transport: currentCallTransport == .bluetooth ? "bluetooth" : "vowlan"
                )
                return
            }
        }
        let record = activeCall ?? remoteCall
        WatchCallCoordinator.shared.publish(
            callID: event.callID, callUUID: event.callUUID, phase: phase,
            number: record?.number, callerName: record.map { contacts.displayName(for: $0.number) },
            transport: currentCallTransport == .bluetooth ? "bluetooth" : "vowlan"
        )
    }


    private func traceTerminalProcessing(_ phase: String, fields: [String: String]) {
        // Only state/boolean/counter fields: no phone numbers, raw call IDs,
        // pairing identities, endpoints or authentication material.
        Task {
            await AgentVerboseTraceRecorder.shared.recordEvent(source: "APP", category: "call-terminal",
                phase: phase, title: "Final call handling", fields: fields)
        }
    }

    private func reportCallKitEndedOrDefer(uuid: UUID, reason: CXCallEndedReason) {
        guard callKit.currentSystemCallUUID == uuid else { return }
        if disconnectCueID == uuid && callKit.audioSessionIsActive {
            if !callKit.isFulfillingEndAction(for: uuid) {
                deferredCallKitEnd = (uuid, reason)
            }
            return
        }
        callKit.reportCurrentCallEnded(reason: reason)
    }

    private func flushDeferredCallKitEnd(for uuid: UUID?) {
        guard let deferred = deferredCallKitEnd else { return }
        if let uuid, deferred.uuid != uuid { return }
        deferredCallKitEnd = nil
        if callKit.currentSystemCallUUID == deferred.uuid, !callKit.isFulfillingEndAction(for: deferred.uuid) {
            callKit.reportCurrentCallEnded(reason: deferred.reason)
        }
    }

    private func cancelDisconnectCue() {
        let hadCue = disconnectCueID != nil || deferredCallKitEnd != nil
        guard hadCue else { return }
        disconnectCueID = nil
        disconnectCueTask?.cancel()
        disconnectCueTask = nil
        audio.finishDisconnectCue(releasingSession: false)
        flushDeferredCallKitEnd(for: nil)
        backgroundStandby.setDisconnectCuePending(false)
    }

    private func scheduleDisconnectCue(uuid: UUID, locallyEnded: Bool) {
        cancelDisconnectCue()
        disconnectCueID = uuid
        backgroundStandby.setDisconnectCuePending(true)
        let backgroundID = UIApplication.shared.beginBackgroundTask(withName: "iTamas.DisconnectCue") {
            Task { @MainActor [weak self] in
                if self?.disconnectCueID == uuid { self?.cancelDisconnectCue() }
            }
        }
        // Fast path for Lock Screen / active CallKit audio session:
        // Play the synthesized disconnect tone IMMEDIATELY on CallKit's STILL-ACTIVE audio session
        // (before CallKit deactivates it, because iOS blocks activating a fresh AVAudioSession
        // in background on the Lock Screen!). Calling `reportCallKitEndedOrDefer` keeps CallKit's
        // session alive for the exact tone duration (~320ms local / ~680ms remote) and then ends cleanly.
        var startedOnLiveCallKit = false
        if CallEndBeepPreference.isEnabled(), callKit.audioSessionIsActive {
            vobleAudio.stop()
            remoteRelay.stopAudio()
            if audio.active { audio.deactivate(preservingSharedSession: true) }
            callEndNoticeIsLocal = locallyEnded
            callEndNoticeIsRejection = !locallyEnded
            callEndNotice = dashboardText("Call Ended", "تماس قطع شد")
            callEndFeedbackRevision &+= 1
            startedOnLiveCallKit = audio.playCallEndedTone(locallyEnded: locallyEnded, allowSystemSoundFallback: false)
        }
        let playedOnLiveSessionInitially = startedOnLiveCallKit
        disconnectCueTask = Task { @MainActor [weak self] in
            defer {
                if backgroundID != .invalid { UIApplication.shared.endBackgroundTask(backgroundID) }
            }
            guard let self else { return }
            var attemptedOutsideCallKit = false
            defer {
                if self.disconnectCueID == uuid {
                    self.disconnectCueID = nil
                    self.disconnectCueTask = nil
                    self.audio.finishDisconnectCue(releasingSession: attemptedOutsideCallKit)
                    self.flushDeferredCallKitEnd(for: uuid)
                    self.backgroundStandby.setDisconnectCuePending(false)
                }
            }
            // The UUID is checked after every suspension. A new call always wins.
            let stillEnded = {
                !Task.isCancelled && self.disconnectCueID == uuid
                    && self.callLifecycleSnapshot.callUUID == uuid
                    && self.callLifecycleSnapshot.state.isTerminal
                    && self.pendingOutgoingCall == nil
                    && (self.callKit.currentSystemCallUUID == nil || self.callKit.currentSystemCallUUID == uuid)
            }
            let targetDurationMs = locallyEnded ? 340 : 700
            let minAudibleMs = locallyEnded ? 180 : 380
            if playedOnLiveSessionInitially {
                var elapsedMs = 0
                var interruptedEarly = false
                while elapsedMs < targetDurationMs {
                    let stepMs = min(60, targetDurationMs - elapsedMs)
                    do { try await Task.sleep(for: .milliseconds(stepMs)) } catch { return }
                    guard stillEnded() else { return }
                    elapsedMs += stepMs
                    if !self.audio.disconnectCuePlaying {
                        if elapsedMs < minAudibleMs {
                            interruptedEarly = true
                        }
                        break
                    }
                }
                if !interruptedEarly {
                    self.traceTerminalProcessing("disconnect_cue_started", fields: [
                        "origin": locallyEnded ? "local" : "remote",
                        "mode": "live_callkit",
                        "elapsed_ms": String(elapsedMs)
                    ])
                    return
                }
                // Live session was deactivated unexpectedly early; flush CallKit end and fall through to retry.
                self.flushDeferredCallKitEnd(for: uuid)
            }
            await Task.yield()
            guard stillEnded() else { return }
            self.callEndNoticeIsLocal = locallyEnded
            self.callEndNoticeIsRejection = !locallyEnded
            self.callEndNotice = dashboardText("Call Ended", "تماس قطع شد")
            self.callEndFeedbackRevision &+= 1
            guard CallEndBeepPreference.isEnabled() else { return }
            if self.callKit.audioSessionIsActive {
                for _ in 0..<14 {
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                    guard stillEnded() else { return }
                    if !self.callKit.audioSessionIsActive {
                        do { try await Task.sleep(for: .milliseconds(40)) } catch { return }
                        break
                    }
                }
            }
            guard stillEnded() else { return }
            var attempts = 0
            for iteration in 0..<32 {
                if iteration > 0 {
                    do { try await Task.sleep(for: .milliseconds(50)) } catch { return }
                }
                guard stillEnded() else { return }
                if self.audio.active { continue }
                attemptedOutsideCallKit = !self.callKit.audioSessionIsActive
                attempts += 1
                let allowFallback = attempts >= 7
                if self.audio.playCallEndedTone(locallyEnded: locallyEnded, allowSystemSoundFallback: allowFallback) {
                    var elapsedMs = 0
                    var interruptedEarly = false
                    while elapsedMs < targetDurationMs {
                        let stepMs = min(80, targetDurationMs - elapsedMs)
                        do { try await Task.sleep(for: .milliseconds(stepMs)) } catch { return }
                        guard stillEnded() else { return }
                        elapsedMs += stepMs
                        if !self.audio.disconnectCuePlaying {
                            if elapsedMs < minAudibleMs {
                                interruptedEarly = true
                            }
                            break
                        }
                    }
                    if !interruptedEarly {
                        self.traceTerminalProcessing("disconnect_cue_started", fields: [
                            "origin": locallyEnded ? "local" : "remote",
                            "attempts": String(attempts),
                            "callkit_active": String(self.callKit.audioSessionIsActive)
                        ])
                        return
                    }
                }
                if attempts >= 8 { break }
            }
            self.traceTerminalProcessing("disconnect_cue_unavailable", fields: [
                "attempts": String(attempts), "callkit_active": String(self.callKit.audioSessionIsActive)])
        }
    }

    @discardableResult
    private func applyCallLifecycle(_ event: CallLifecycleEvent,
                                    replacingProvisionalCallID: String? = nil,
                                    watchPhaseOverride: WatchCallPhase? = nil) -> Bool {
        let previous = callLifecycleSnapshot
        let accepted = callLifecycleStore.apply(event, replacingProvisionalCallID: replacingProvisionalCallID)
        if event.state.isTerminal {
            traceTerminalProcessing("lifecycle_terminal", fields: [
                "accepted": String(accepted),
                "previous_state": previous.state.rawValue,
                "incoming_state": event.state.rawValue,
                "same_id": String(previous.callID == event.callID),
                "same_uuid": String(previous.callUUID == event.callUUID),
                "same_generation": String(previous.generation == event.generation)
            ])
        }
        guard accepted else { return false }
        if event.state.representsCall && disconnectCueID != nil {
            backgroundStandby.suspendForCall()
            cancelDisconnectCue()
        }
        callLifecycleSnapshot = callLifecycleStore.snapshot
        if let watchPhaseOverride {
            // Publish before local CallKit cleanup erases the pushed alias.
            publishWatchLifecycle(event, phase: watchPhaseOverride, previous: previous)
        }
        if previous.callUUID != event.callUUID || previous.generation != event.generation {
            carrierEarlyMediaEnabled = CarrierRingbackPreference.isEnabled()
            carrierEarlyMediaNotice = nil
        }
        if event.state == .active || event.state.isTerminal { carrierEarlyMediaNotice = nil }
        let hadConnectedTimestamp = callConnectedAt != nil && previous.callUUID == event.callUUID
        if previous.callUUID != event.callUUID || event.state.isTerminal { callConnectedAt = nil }
        if event.state == .active, callConnectedAt == nil { callConnectedAt = Date() }
        if let call = pushedCallIdentity,
           event.state.isTerminal || call.uuid != event.callUUID || call.generation != event.generation {
            pushedCallIdentity = nil
        }
        if previous.callID != callLifecycleSnapshot.callID
            || previous.callUUID != callLifecycleSnapshot.callUUID
            || previous.generation != callLifecycleSnapshot.generation
            || previous.state != callLifecycleSnapshot.state {
            callUpdateWork.cancel()
            // Poll refreshes leave this task alone; a changed call revokes it.
            if previous.callID != callLifecycleSnapshot.callID
                || previous.callUUID != callLifecycleSnapshot.callUUID
                || previous.generation != callLifecycleSnapshot.generation
                || callLifecycleSnapshot.state != .active {
                localAudioStartup.cancel()
            }
        }
        if event.state == .ringing && previous.state != .ringing {
            let incomingRecord = remoteCall ?? activeCall
            let number = voicemailNumber(for: event.callID)
            let resolved = contacts.resolvedCallerName(for: number)
            let knownContact = resolved != nil
            let caller = resolved ?? (number.isEmpty ? dashboardText("Unknown", "ناشناس") : number)
            let simLabel: String? = incomingRecord?.slotIndex.flatMap { idx in
                idx >= 0 ? dashboardText("SIM \(idx + 1)", "سیم‌کارت \(idx + 1)") : nil
            }
            SmartVoicemailController.shared.handleIncomingCallRinging(
                callID: event.callID,
                callerName: caller,
                phoneNumber: number,
                isKnownContact: knownContact,
                simLabel: simLabel
            )
        }
        if event.state == .active {
            earlyMediaTask?.cancel(); earlyMediaTask = nil
            if audio.receiveOnly { audio.deactivate(preservingSharedSession: callKit.managesCurrentCall) }
            // Publish the authoritative answer state before any audio or UI await.
            publishWatchLifecycle(event, phase: .active, previous: previous)
            audio.stopCallTone(deactivateSession: false)
            if previous.state != .active {
                Task { await AgentVerboseTraceRecorder.shared.recordAudioStartup(phase: "answer_observed") }
                // CallKit audio activation can arrive before the lifecycle store
                // reaches .active. Retry here so local/cloud audio starts even when
                // the earlier didActivate callback was too early.
                Task { @MainActor [weak self] in await self?.startCallAudioIfReady() }
                let voicemail = SmartVoicemailController.shared
                if voicemail.isArmed(for: event.callID) {
                    let number = voicemailNumber(for: event.callID)
                    voicemail.updateCaller(number: number, name: contacts.resolvedCallerName(for: number))
                }
                let screenedByVoicemail = voicemail.beginScreeningIfArmed(
                    callID: event.callID,
                    additionalIDs: [
                        presentedDeviceCall?.callID,
                        presentedDeviceCall.map { localPresentationID($0) },
                        remoteCall?.id,
                        remoteCall?.androidID,
                        vobleCalls.currentIdentity?.callID,
                        remoteRelay.activeCallID
                    ]
                )
                if !screenedByVoicemail {
                    let activeRec = remoteCall ?? activeCall ?? pendingOutgoingCall
                    let number = activeRec?.number ?? ""
                    let knownContact = !number.isEmpty && contacts.contact(for: number) != nil
                    if CallRecordingPreferences.shouldAutoRecord(isKnownContact: knownContact),
                       !CallRecordingEngine.shared.isRecording {
                        let caller = number.isEmpty ? dashboardText("Unknown", "ناشناس") : contacts.displayName(for: number)
                        let simLabel: String? = activeRec?.slotIndex.flatMap { idx in
                            idx >= 0 ? dashboardText("SIM \(idx + 1)", "سیم‌کارت \(idx + 1)") : nil
                        }
                        if CallRecordingEngine.shared.startRecording(
                            kind: .callRecording,
                            callerName: caller,
                            phoneNumber: number,
                            direction: activeRec?.direction ?? "incoming",
                            simLabel: simLabel
                        ) {
                            isRecording = true
                        }
                    }
                }
            }
        }
        if event.state.isTerminal, !previous.state.isTerminal,
           previous.callUUID == event.callUUID {
            let direction = (remoteCall ?? activeCall ?? pendingOutgoingCall)?.direction
            let locallyEndedCall = localEndUUID == event.callUUID
                || event.source == .app
                || event.source == .callKit
                || wasCallLocallyEnded(key: presentedDeviceCall, callID: event.callID)
            let wasConnectedCall = previous.state == .active || hadConnectedTimestamp
            let shouldNotify = endFeedback.consume(uuid: event.callUUID,
                previousState: previous.state, outgoing: direction == "outgoing",
                locallyEnded: locallyEndedCall,
                authoritative: event.source == .agent || event.source == .relay)
            let shouldPlayConnectedEndCue = !shouldNotify
                && wasConnectedCall
                && connectedEndFeedbackUUIDs.insert(event.callUUID).inserted
            if connectedEndFeedbackUUIDs.count > 128 {
                connectedEndFeedbackUUIDs = [event.callUUID]
            }
            outgoingIntentGate.finish(event.callUUID)
            outgoingAttemptID = UUID() // invalidate late dial success/error, including direct app calls
            localAudioStartup.cancel()
            earlyMediaTask?.cancel(); earlyMediaTask = nil
            audio.deactivate(preservingSharedSession: callKit.audioSessionIsActive && (shouldPlayConnectedEndCue || disconnectCueID == event.callUUID))
            if IPhoneCloudCallSession.shared.call?.uuid == event.callUUID {
                IPhoneCloudCallSession.shared.stop()
            }
            if shouldPlayConnectedEndCue {
                scheduleDisconnectCue(uuid: event.callUUID, locallyEnded: locallyEndedCall)
            }
            // Owned routes clear their presentation key before reporting to
            // CallKit. Reporting here would re-enter Router.finished via its
            // synchronous call-ended callback while that key is still live.
            if !ownsLocalCallPresentation {
                reportCallKitEndedOrDefer(uuid: event.callUUID, reason: .remoteEnded)
            }
            SmartVoicemailController.shared.handleCallEnded()
            if CallRecordingEngine.shared.isRecording {
                _ = CallRecordingEngine.shared.stopRecording()
            }
            isMuted = false; isRecording = false
            backgroundStandby.resumeAfterCall()
            if shouldNotify {
                // Defer past synchronous CallKit/router cleanup, then re-check the
                // exact identity. A late terminal may never sound over a new call.
                Task { @MainActor [weak self] in
                    guard let self, self.callLifecycleSnapshot.callUUID == event.callUUID,
                          self.callLifecycleSnapshot.state.isTerminal,
                          self.pendingOutgoingCall == nil else { return }
                    let classification = OutgoingCallEndClassification.classify(
                        disconnectCode: event.disconnectCode,
                        disconnectReason: event.disconnectReason
                    )
                    self.callEndNoticeIsLocal = false
                    self.callEndNoticeIsRejection = classification == .rejected
                    self.callEndNotice = classification == .rejected
                        ? dashboardText("Call Rejected", "تماس رد شد")
                        : dashboardText("Call Not Connected", "تماس برقرار نشد")
                    self.callEndFeedbackRevision &+= 1
                    self.audio.playOutgoingEndedTone()
                }
            }
        }
        if event.state == .ending || event.state.isTerminal {
            // Stop local ringing on the accepted end intent, before any backend
            // or system callback. PCM ownership/teardown remains unchanged.
            audio.stopCallTone(deactivateSession: false)
            incomingNotifier.update(call: nil, callerName: nil, appIsActive: appIsActive)
            for job in pushResolutionJobs.values { job.cancel() }
            pushResolutionJobs.removeAll()
            pushResolutionAttempts.removeAll()
            callPresentationSurface = nil
            pendingOutgoingCall = nil
            if event.state.isTerminal {
                // A remote end must not leave .bluetooth/.cloud behind for the next
                // incoming call: callKitAnswer used to answer a cloud push over a
                // stale VoBLE transport, showing a "Bluetooth link ended" status.
                clearLockedTransport()
            }
            if watchPhaseOverride == nil { publishWatchLifecycle(event, phase: .ended, previous: previous) }
            // Return to the persistent standby activity (the island must remain visible
            // in the background); force the update so a stale call timer cannot linger.
            Task { @MainActor [weak self] in
                await self?.refreshLiveActivityIdle()
            }
        }
        return true
    }

    private func applyCurrentCallIntent(_ state: CallLifecycleState, source: CallLifecycleSource) {
        if let key = presentedDeviceCall {
            if state == .connecting { _ = activateDeviceCall(key) }
            if state == .ending || state.isTerminal { deviceCallRouter.finished(key) }
        }
        guard let callID = callLifecycleSnapshot.callID,
              let callUUID = callLifecycleSnapshot.callUUID,
              callLifecycleSnapshot.generation > 0 else { return }
        _ = applyCallLifecycle(CallLifecycleEvent(
            callID: callID,
            callUUID: callUUID,
            generation: callLifecycleSnapshot.generation,
            state: state,
            source: source,
            timestamp: Date(),
            traceID: "app-\(UUID().uuidString.lowercased())",
            failure: nil
        ))
    }

    @discardableResult
    func applyAgentCallRecord(
        _ call: CallRecord,
        forcedState: CallLifecycleState? = nil,
        agentID: String? = nil
    ) -> Bool {
        if call.isTerminal, let agentID,
           let key = deviceCalls.key(agentID: agentID, callID: call.androidID ?? call.id),
           deviceCalls.latestEvent(for: key)?.state.isTerminal == true,
           callLifecycleSnapshot.state.isTerminal,
           deviceCallRouter.route(for: key)?.systemUUID == callLifecycleSnapshot.callUUID {
            return true // This exact session has already completed and persisted.
        }
        if call.isTerminal, let agentID,
           deviceCallRouter.ingestOwnedWLANClosure(call, agentID: agentID,
               mode: ConnectionModePreference.selected()) {
            traceTerminalProcessing("receipt_terminal", fields: [
                "lifecycle_terminal": String(callLifecycleSnapshot.state.isTerminal),
                "presentation_remaining": String(ownsLocalCallPresentation),
                "media_remaining": String(deviceCallContext.media.owner != nil)
            ])
            return true
        }
        // A poll issued before a BLE dial can return after ownership is locked.
        // Legacy snapshots do not prove operation→Telecom aliases and must not
        // insert a second registry identity or replace the native presentation.
        if ownsLocalCallPresentation, agentID.flatMap({ localDevices.metadata(for: $0)?.canonicalCallIDs }) != true {
            return false
        }
        if let agentID, localDevices.metadata(for: agentID)?.canonicalCallIDs == true {
            let state = forcedState ?? Self.lifecycleState(for: call.state)
            _ = receiveOwnedCallEvent(.init(agentID: agentID, callID: call.androidID ?? call.id,
                state: state, transport: .vowlan, transportEpoch: localDevices.transportEpoch(for: agentID),
                number: call.number, direction: call.direction, backendCallID: call.id,
                slotIndex: call.physicalSIMIndex))
            return presentedDeviceCall?.agentID == agentID && deviceCalls.active == presentedDeviceCall
        }
        let incoming = callKit.currentIncomingPush
        let sameSnapshot = callLifecycleSnapshot.callID == call.id
        let callUUID = (incoming?.callID == call.id ? incoming?.uuid : nil)
            ?? (sameSnapshot ? callLifecycleSnapshot.callUUID : nil)
            ?? callKit.watchCallUUID(for: call.id)
            ?? UUID()
        let generation = (incoming?.callID == call.id ? incoming?.generation : nil)
            ?? (sameSnapshot ? callLifecycleSnapshot.generation : nil)
            ?? max(1, callLifecycleSnapshot.generation &+ 1)
        let state = forcedState ?? Self.lifecycleState(for: call.state)
        let presentation = CallLifecycleEvent(
            callID: call.id,
            callUUID: callUUID,
            generation: generation,
            state: state,
            source: .agent,
            timestamp: call.updatedAt,
            traceID: "agent-poll-\(call.id)-\(generation)",
            failure: state == .failed ? "Agent reports call failure" : nil
        )
        if let agentID {
            let effects = receiveDeviceCallEvent(DeviceCallEvent(agentID: agentID, callID: call.id,
                state: state, transport: .vowlan, transportEpoch: UInt64(max(0, pollingGeneration)),
                number: call.number, direction: call.direction), presentation: presentation)
            guard let key = deviceCalls.key(agentID: agentID, callID: call.id),
                  deviceCallCanPresent(key) || (state.isTerminal && effects.contains(.ended(key))) else { return false }
            return callLifecycleSnapshot.callUUID == callUUID && callLifecycleSnapshot.state == state
        }
        return applyCallLifecycle(presentation)
    }

    private func lifecycleRecord(from record: CallRecord?) -> CallRecord? {
        callLifecycleStore.presentationRecord(from: record)
    }

    private static func lifecycleState(for agentState: String) -> CallLifecycleState {
        switch agentState {
        case "incoming", "waiting": return .ringing
        case "dialing", "alerting": return .connecting
        case "active", "held": return .active
        case "ending": return .ending
        case "ended": return .ended
        case "failed": return .failed
        default: return .connecting
        }
    }
}

protocol OutgoingCallServicing: Sendable {
    func warmAudioHost() async throws
    func setAudioHostEnabled(_ enabled: Bool) async throws
    func dial(number: String) async throws
}

extension iTamasAPI: OutgoingCallServicing {}

protocol CallAudioRegistrationServicing: Sendable {
    func setAudioHostEnabled(_ enabled: Bool) async throws
    func callStatus() async throws -> CallStatus
}

extension iTamasAPI: CallAudioRegistrationServicing {}

enum CallAudioRegistrationOutcome: Equatable, Sendable {
    case registered
    case callNoLongerActive
    case temporarilyUnavailable
}

enum CallAudioRegistrationCoordinator {
    static func register(
        service: any CallAudioRegistrationServicing,
        retryDelay: Duration = .milliseconds(250)
    ) async throws -> CallAudioRegistrationOutcome {
        // Enabling the audio host is idempotent. A locked/backgrounded iPhone can
        // report "wiredPathUnavailable" while Wi-Fi is waking up; retrying avoids
        // a false audio-start failure and the subsequent automatic hangup.
        for attempt in 0..<4 {
            do {
                try await service.setAudioHostEnabled(true)
                return .registered
            } catch APIError.http(409, _) {
                // Call events and media registration are two requests. When the old agent completes a CLCC refresh in between,
                // Re-read the state to avoid short competition as a fatal dialing error.
                let latest = try await service.callStatus()
                guard latest.active?.state == "active" else {
                    return .callNoLongerActive
                }
                if retryDelay > .zero {
                    try await Task.sleep(for: retryDelay)
                }
                do {
                    try await service.setAudioHostEnabled(true)
                    return .registered
                } catch APIError.http(409, _) {
                    // The DSCI and CLCC of 0.3.39 interleave briefly at the connection moment.
                    // CallKit calls and hands the next event to retry, cannot show media not ready as dial-up failed.
                    return .temporarilyUnavailable
                }
            } catch {
                guard attempt < 3, WiredHTTPTransport.isRetryableTransportFailure(error) else {
                    throw error
                }
                try await Task.sleep(for: .milliseconds(400))
            }
        }
        return .temporarilyUnavailable
    }
}

enum LocalCallAudioStartupOutcome: Equatable, Sendable {
    case started
    case phoneAudioUnavailable
    case callNoLongerActive
    case temporarilyUnavailable
}

enum LocalCallAudioRollbackReason: String, Sendable {
    case taskCancelled = "task_cancelled"
    case callChanged = "call_changed"
    case callNotActive = "call_not_active"
    case mediaOwnerChanged = "media_owner_changed"
    case routeChanged = "route_changed"
    case agentCallInactive = "agent_call_inactive"
    case registrationUnavailable = "registration_unavailable"
    case registrationFailed = "registration_failed"
}

@MainActor
final class LocalCallAudioStartupCoordinator {
    private var task: Task<Void, Never>?

    func run(_ operation: @escaping @MainActor () async -> Void) async {
        while let existing = task {
            guard !Task.isCancelled else { return }
            await existing.value
            guard !Task.isCancelled else { return }
            // A cancelled flight cannot satisfy a new startup request. Wait for
            // its owner-scoped rollback before retrying, then re-check the slot:
            // another observer may already have started the replacement.
            if existing.isCancelled { continue }
            return
        }
        guard !Task.isCancelled else { return }
        // Unstructured on purpose: polling and CallKit are observers, not owners.
        let startup = Task { @MainActor in
            defer { self.task = nil }
            await operation()
        }
        task = startup
        await startup.value
    }

    func cancel() { task?.cancel() }

    static func start(
        invalidationReason: () -> LocalCallAudioRollbackReason? = { nil },
        activatePhoneAudio: () async -> Bool,
        registerAgentAudio: () async throws -> CallAudioRegistrationOutcome,
        rollbackPhoneAudio: (LocalCallAudioRollbackReason) async -> Void
    ) async rethrows -> LocalCallAudioStartupOutcome {
        func invalidation() -> LocalCallAudioRollbackReason? {
            Task.isCancelled ? .taskCancelled : invalidationReason()
        }
        guard invalidation() == nil else { return .callNoLongerActive }
        let activated = await activatePhoneAudio()
        if let reason = invalidation() {
            if activated { await rollbackPhoneAudio(reason) }
            return .callNoLongerActive
        }
        guard activated else { return .phoneAudioUnavailable }
        do {
            let outcome = try await registerAgentAudio()
            if let reason = invalidation() {
                await rollbackPhoneAudio(reason)
                return .callNoLongerActive
            }
            switch outcome {
            case .registered:
                return .started
            case .callNoLongerActive:
                await rollbackPhoneAudio(.agentCallInactive)
                return .callNoLongerActive
            case .temporarilyUnavailable:
                await rollbackPhoneAudio(.registrationUnavailable)
                return .temporarilyUnavailable
            }
        } catch {
            await rollbackPhoneAudio(invalidation() ?? .registrationFailed)
            throw error
        }
    }
}

enum OutgoingCommandAvailability {
    static func isAvailable(
        mode: iTamasConnectionMode = .automatic,
        localControlReachable: Bool,
        bluetoothReady: Bool = false,
        cloudModeEnabled: Bool,
        cloudHeartbeatFresh: Bool
    ) -> Bool {
        DialRouteSelector.preferred(
            mode: mode,
            vowlanReady: localControlReachable,
            bluetoothReady: bluetoothReady,
            cloudReady: cloudModeEnabled && cloudHeartbeatFresh
        ) != nil
    }
}

@MainActor
enum OutgoingCallCoordinator {
    static func start(number: String, service: any OutgoingCallServicing,
                      isCurrent: () -> Bool = { true }) async throws {
        try? await service.warmAudioHost()
        guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
        try await service.dial(number: number)
    }
}

enum OutgoingCallRouteResult<CloudResult: Sendable>: Sendable {
    case vowlan
    case cloud(CloudResult)
}

extension OutgoingCallRouteResult: Equatable where CloudResult: Equatable {}

enum OutgoingCallFallbackPolicy {
    static func permitsCloudFallback(after error: Error, cloudModeEnabled: Bool) -> Bool {
        // Once dial() has been invoked, even a transport error is ambiguous.
        // Selecting cloud is allowed only BEFORE sending any local command.
        return false
    }
}

@MainActor
enum OutgoingCallRouteCoordinator {
    static func start<CloudResult: Sendable>(
        number: String,
        vowlanService: (any OutgoingCallServicing)?,
        cloudModeEnabled: Bool,
        isCurrent: () -> Bool = { true },
        discardCloud: (CloudResult) async -> Void = { _ in },
        startCloud: () async throws -> CloudResult
    ) async throws -> OutgoingCallRouteResult<CloudResult> {
        guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
        if let vowlanService {
            do {
                try await OutgoingCallCoordinator.start(number: number, service: vowlanService, isCurrent: isCurrent)
                guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
                return .vowlan
            } catch {
                guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
                guard OutgoingCallFallbackPolicy.permitsCloudFallback(
                    after: error,
                    cloudModeEnabled: cloudModeEnabled
                ) else {
                    throw error
                }
            }
        } else if !cloudModeEnabled {
            throw CloudCommandError.cloudModeDisabled
        }

        guard !Task.isCancelled, isCurrent() else { throw CancellationError() }
        let cloud = try await startCloud()
        guard !Task.isCancelled, isCurrent() else {
            await discardCloud(cloud)
            throw CancellationError()
        }
        return .cloud(cloud)
    }
}

enum AgentPollingRouteSelector {
    static func shouldPollLocal(mode: iTamasConnectionMode, activeTransport: CallTransport?) -> Bool {
        if let activeTransport {
            if activeTransport == .vowlan { return true }
            // In dual mode, VoWLAN remains the event/SMS control path even when
            // a live call is currently using VoBLE.
            return mode == .localDual && activeTransport == .bluetooth
        }
        return ConnectionModeRuntimePolicy(mode: mode).startsVoWLAN
    }
    static func select<Service>(
        primary: Service,
        lockedLocal: Service?,
        transport: CallTransport?
    ) -> Service {
        if transport == .vowlan, let lockedLocal { return lockedLocal }
        return primary
    }
}

@MainActor
enum CallKitAudioPreparationCoordinator {
    static func prepare(
        suspendStandby: () -> Void,
        configureCallAudio: () throws -> Void,
        resumeStandby: () -> Void
    ) throws {
        suspendStandby()
        do {
            try configureCallAudio()
        } catch {
            resumeStandby()
            throw error
        }
    }
}

extension AppModel: CallKitActionHandling {
    func callKitAnswer(uuid: UUID, origin: CallAnswerOrigin) async throws {
        if let route = deviceCallRouter.route(for: uuid) {
            audio.stopCallTone(deactivateSession: false)
            backgroundStandby.suspendForCall()
            callPresentationSurface = origin == .app ? .app : .system
            try await answerOwnedCall(route.key, source: origin == .system ? "callkit" : "app")
            return
        }
        guard !deviceCallRouter.contains(uuid: uuid), callKit.currentSystemCallUUID == uuid else {
            throw DeviceCallRoutingError.stale
        }
        try await callKitAnswer(origin: origin)
    }

    func callKitPlayLocalDisconnectCueBeforeFulfill(uuid: UUID) async {
        guard CallEndBeepPreference.isEnabled(), callKit.audioSessionIsActive else { return }
        let wasConnected = callLifecycleSnapshot.state == .active
            || callConnectedAt != nil
            || remoteCall?.connectedAt != nil
            || activeCall?.connectedAt != nil
            || (presentedDeviceCall.flatMap { ownedRecords[$0]?.connectedAt } != nil)
        guard wasConnected else { return }
        guard connectedEndFeedbackUUIDs.insert(uuid).inserted else { return }
        if connectedEndFeedbackUUIDs.count > 128 {
            connectedEndFeedbackUUIDs = [uuid]
        }
        cancelDisconnectCue()
        disconnectCueID = uuid
        backgroundStandby.setDisconnectCuePending(true)
        defer {
            if disconnectCueID == uuid {
                disconnectCueID = nil
                audio.finishDisconnectCue(releasingSession: false)
                backgroundStandby.setDisconnectCuePending(false)
            }
        }
        vobleAudio.stop()
        remoteRelay.stopAudio()
        if audio.active {
            audio.deactivate(preservingSharedSession: true)
        }
        callEndNoticeIsLocal = true
        callEndNoticeIsRejection = false
        callEndNotice = dashboardText("Call Ended", "تماس قطع شد")
        callEndFeedbackRevision &+= 1
        guard audio.playCallEndedTone(locallyEnded: true, allowSystemSoundFallback: false) else { return }
        var elapsedMs = 0
        while elapsedMs < 330 {
            let stepMs = min(55, 330 - elapsedMs)
            do { try await Task.sleep(for: .milliseconds(stepMs)) } catch { return }
            guard disconnectCueID == uuid, callKit.audioSessionIsActive else { return }
            elapsedMs += stepMs
            if !audio.disconnectCuePlaying { break }
        }
        traceTerminalProcessing("disconnect_cue_started", fields: [
            "origin": "local",
            "mode": "callkit_before_fulfill",
            "elapsed_ms": String(elapsedMs)
        ])
    }

    func callKitEnd(uuid: UUID) async throws {
        markCallLocallyEnded(callID: callLifecycleSnapshot.callID, uuid: uuid)
        if let route = deviceCallRouter.route(for: uuid) {
            markCallLocallyEnded(key: route.key, callID: route.key.callID,
                                 backendID: deviceCalls.latestEvent(for: route.key)?.backendCallID, uuid: uuid)
            let ringing = deviceCalls.latestEvent(for: route.key)?.state == .ringing
            // Retire UI before the asynchronous backend reply; target is held by Router.
            try await deviceCallRouter.end(route.key, rejectIfRinging: ringing, source: "callkit")
            return
        }
        if deviceCallRouter.contains(uuid: uuid) { return }
        guard callKit.currentSystemCallUUID == uuid else { throw DeviceCallRoutingError.stale }
        try await callKitEnd()
    }

    func callKitSetMuted(_ muted: Bool, uuid: UUID) async {
        if let route = deviceCallRouter.route(for: uuid) {
            guard deviceCallContext.media.owner == route.key else { return }
            isMuted = muted
            if route.transport == .bluetooth { vobleHub.retainedBundle(for: route.key.agentID)?.calls.setMuted(muted) }
            else { audio.setMuted(muted) }
            return
        }
        guard !deviceCallRouter.contains(uuid: uuid), callKit.currentSystemCallUUID == uuid else { return }
        await callKitSetMuted(muted)
    }

    func callKitPlayDTMF(_ digits: String, uuid: UUID) async throws {
        if let route = deviceCallRouter.route(for: uuid) { try await deviceCallRouter.sendDTMF(digits, for: route.key); return }
        guard !deviceCallRouter.contains(uuid: uuid), callKit.currentSystemCallUUID == uuid else { throw DeviceCallRoutingError.stale }
        try await callKitPlayDTMF(digits)
    }

    func callKitPrepareAudioSession() throws {
        if disconnectCueID != nil {
            backgroundStandby.suspendForCall()
            cancelDisconnectCue()
        }
        try CallKitAudioPreparationCoordinator.prepare(
            suspendStandby: { backgroundStandby.suspendForCall() },
            configureCallAudio: {
                // Cloud, BLE and WLAN share the system session and tone controller.
                // Mark its CallKit ownership even when a different engine plays PCM.
                try audio.prepareForCallKit()
            },
            resumeStandby: { backgroundStandby.resumeAfterCall() }
        )
    }

    func callKitStart(number: String) async throws {
        // CXCall UUID is the stable identity for repeated system callbacks. Direct
        // app calls are admitted once per explicit tap, before any suspension.
        let intentID = callKit.currentSystemCallUUID ?? directDialIntentID ?? UUID()
        guard outgoingIntentGate.claim(intentID) else { throw DeviceCallRoutingError.busy }
        defer { outgoingIntentGate.finish(intentID) }
        guard deviceCalls.active == nil, deviceCallContext.media.owner == nil,
              deviceCallContext.admissionReservation == nil,
              !ownsLocalCallPresentation, !cloudCallOwnsPrimaryPresentation else {
            throw DeviceCallRoutingError.busy
        }
        let boundAtStart = boundAgentID
        let cloudSIMAgent = cloudDialTarget(bound: boundAtStart)?.agentID
        let cloudSIMAccount = cloudSIMAgent.flatMap { selectedSIMSlotID(for: $0) }
        let attempt = intentID
        outgoingAttemptID = attempt
        let submittedInput = numberInput
        var routedCallUUID: UUID?
        // Consume only the accepted dial's unchanged draft. A CallKit request
        // being queued is not success, and edits made during an await must survive.
        func consumeDialedInput() {
            guard outgoingAttemptID == attempt, !Task.isCancelled,
                  !number.isEmpty, Self.validatedNumber(submittedInput) == number,
                  numberInput == submittedInput else { return }
            numberInput = ""
        }
        beginCallTransitionProtection()
        if callPresentationSurface == nil { callPresentationSurface = .system }
        if callKit.audioSessionIsActive, let pending = pendingOutgoingCall, !carrierEarlyMediaAudible {
            audio.updateCallTone(for: pending)
        } else {
            audio.stopCallTone(deactivateSession: false)
        }
        backgroundStandby.suspendForCall()
        do {
            let selectedMode = ConnectionModePreference.selected()
            let runtimePolicy = ConnectionModeRuntimePolicy(mode: selectedMode)
            let preferRemote = prefersRemoteRelay
            if !preferRemote && selectedMode != .cloud {
                let hasReadyBLE = vobleHub.sessions.values.contains { $0.central.state == .ready }
                let shouldProbeWLAN = runtimePolicy.startsVoWLAN
                    && (!hasReadyBLE || selectedMode == .vowlan || !vowlan.discoveredAgents.isEmpty)
                if shouldProbeWLAN && !vowlan.discoveredAgents.isEmpty {
                    await refreshLocalDeviceDirectory()
                }
                // Only verified local peers count. A stale peer whose poll failed
                // remains in LocalDeviceDirectory.agentIDs but is not dialable and
                // must not force a false "multiple devices" refusal.
                let verifiedWLAN = localDevices.agentIDs.filter { localDevices.api(for: $0) != nil }
                let known = Set(verifiedWLAN
                    + vobleHub.sessions.values.compactMap { $0.central.authenticatedIdentity })
                if boundAtStart == nil, known.count > 1 { throw DeviceCallRoutingError.noSelection }
                let target = boundAtStart ?? (known.count == 1 ? known.first : nil)
                if let target {
                    let targetBLEReady = vobleHub.bundle(for: target) != nil
                    if runtimePolicy.startsVoWLAN,
                       (!targetBLEReady || selectedMode == .vowlan),
                       let endpoint = localDevices.routes(for: target)?.vowlan {
                        try? await localDevices.verify(agentID: target, endpoint: endpoint)
                    }
                    guard outgoingAttemptID == attempt, !Task.isCancelled else { throw CancellationError() }
                    let canWLAN = localDevices.api(for: target) != nil && localDevices.metadata(for: target)?.canonicalCallIDs == true
                    let canBLE = vobleHub.bundle(for: target) != nil
                    if DialRouteSelector.preferred(mode: selectedMode, vowlanReady: canWLAN,
                        bluetoothReady: canBLE, cloudReady: false) != nil {
                        let uuid = callKit.currentSystemCallUUID ?? UUID()
                        deviceCallRouter.systemUUID = { uuid }
                        routedCallUUID = uuid
                        let route = try await deviceCallRouter.dial(agentID: target, number: number,
                            mode: selectedMode, simAccount: selectedSIMSlotID(for: target), operationID: attempt.uuidString.lowercased())
                        if deviceCalls.active == route.key { presentOwnedCall(route.key, state: deviceCalls.latestEvent(for: route.key)?.state ?? .connecting) }
                        consumeDialedInput()
                        startEarlyMediaIfEligible()
                        return
                    }
                }
                if !runtimePolicy.startsCloud && !remoteRelay.isReadyForCommands { throw DeviceCallRoutingError.unavailable }
            }
            if preferRemote || (!boundBluetoothReady && verifiedVoWLANAPI() == nil && remoteRelay.isReadyForCommands) {
                let agentID = remoteRelay.deviceInformation?.agentID ?? boundAtStart
                let simAccount = agentID.flatMap { selectedSIMSlotID(for: $0) }
                var body: [String: Any] = ["number": number]
                if let simAccount, !simAccount.isEmpty { body["sim_account"] = simAccount }
                let reply = try await remoteRelay.sendCommand("dial", body: body, timeout: 15)
                guard reply.ok else {
                    throw RemoteRelayError.serverError(reply.detail.isEmpty ? reply.code : reply.detail)
                }
                currentCallTransport = .cloud
                let now = Date()
                let callUUID = callKit.currentSystemCallUUID ?? UUID()
                let provisionalID = "pending-remote-\(callUUID.uuidString.lowercased())"
                retireStaleRemoteLifecycleIfNeeded(beforeNewCallID: provisionalID, at: now)
                remoteRelayCallUUID = callUUID
                remoteRelay.beginCall(callID: provisionalID, direction: "outgoing", number: number, state: "dialing")
                let record = CallRecord(
                    id: provisionalID, index: 0, direction: "outgoing", state: "dialing",
                    number: number, startedAt: now, updatedAt: now, endedAt: nil, missed: false,
                    sourceAgentID: agentID
                )
                let nextGen = max(1, callLifecycleSnapshot.generation + 1)
                _ = applyCallLifecycle(CallLifecycleEvent(
                    callID: provisionalID, callUUID: callUUID, generation: nextGen,
                    state: .connecting, source: .relay, timestamp: now,
                    traceID: "remote-dial", failure: nil
                ))
                pendingOutgoingCall = record
                remoteCall = record
                callPresentationSurface = .app
                consumeDialedInput()
                notifyObjectWillChangeOnMain()
                return
            }
            // Local commands above have an immutable source. Cloud fallback is
            // selected only before dialing, never after an uncertain local reply.
            let vowlanRoute: (iTamasAPI, PCMRoute)? = nil
            guard outgoingAttemptID == attempt, !Task.isCancelled else { return }
            if selectedMode == .bluetooth
                || (selectedMode == .automatic && vowlanRoute == nil && boundBluetoothReady) {
                guard boundBluetoothReady else { throw VoBLECentralError.notReady }
                let legacyTarget = boundAtStart ?? voble.authenticatedIdentity
                let identity = try await vobleCalls.startOutgoing(
                    number: number, operationID: attempt.uuidString.lowercased(), simAccount: legacyTarget.flatMap { selectedSIMSlotID(for: $0) })
                currentCallTransport = .bluetooth
                lockedCallTransport = LockedCallTransport(
                    transport: .bluetooth, generation: identity.generation)
                pendingOutgoingCall = CallRecord(
                    id: identity.callID, index: 0, direction: "outgoing", state: "dialing",
                    number: number, startedAt: Date(), updatedAt: Date(), endedAt: nil, missed: false)
                consumeDialedInput()
                return
            }
            let cloudModeEnabled = CloudModePreference.isEnabled()
            let routeResult = try await OutgoingCallRouteCoordinator.start(
                number: number,
                vowlanService: vowlanRoute?.0,
                cloudModeEnabled: cloudModeEnabled,
                isCurrent: { self.outgoingAttemptID == attempt },
                discardCloud: { (outgoing: IncomingVoIPCall) in
                    self.callLifecycleStore.retire(callID: outgoing.callID, uuid: outgoing.uuid)
                    IPhoneCloudCallSession.shared.endUnadoptedOutgoing(outgoing)
                }
            ) {
                // A bound/last-known Agent is enough to attempt dialing. Do not
                // make the command wait for a fresh /devices/status observation.
                if let target = self.cloudDialTarget(bound: boundAtStart) {
                    CloudAgentTargetStore.remember(target.agentID)
                    return try await self.startCloudDial(number: number, target: target, operationID: attempt, simAccount: target.agentID == cloudSIMAgent ? cloudSIMAccount : nil)
                }
                let queryGeneration = self.cloudStatusRefreshGeneration
                let status: CloudAgentStatus
                do {
                    status = try await self.cloudStatusFetcher()
                } catch {
                    if self.outgoingAttemptID == attempt, !Task.isCancelled,
                       queryGeneration == self.cloudStatusRefreshGeneration {
                        self.cloudStatusError = error.localizedDescription
                        // Keep the previous snapshot; only the attempt itself may
                        // report that the selected target is unreachable.
                    }
                    throw error
                }
                guard self.outgoingAttemptID == attempt, !Task.isCancelled else { throw CancellationError() }
                self.cloudAgentStatus = status
                self.cloudAgentDirectory = status
                self.cloudStatusError = nil
                self.lastCloudStatusReceivedAt = self.cloudStatusNow()
                self.lastCloudStatusRefresh = self.cloudStatusNow()
                guard let target = self.cloudDialTarget(bound: boundAtStart)
                    ?? (try? self.cloudTarget(status: status, bound: boundAtStart,
                                             requireOnline: false)) else {
                    throw CloudAgentRoutingError.unavailable
                }
                CloudAgentTargetStore.remember(target.agentID)
                return try await self.startCloudDial(number: number, target: target, operationID: attempt, simAccount: target.agentID == cloudSIMAgent ? cloudSIMAccount : nil)
            }

            switch routeResult {
            case .vowlan:
                guard let (vowlanAPI, pcmRoute) = vowlanRoute else {
                    throw CloudCommandError.unavailable
                }
                lockLocalTransport(.vowlan, api: vowlanAPI, pcmRoute: pcmRoute)
                consumeDialedInput()
            case let .cloud(outgoing):
                guard applyCallLifecycle(CallLifecycleEvent(
                    callID: outgoing.callID, callUUID: outgoing.uuid,
                    generation: outgoing.generation, state: .connecting, source: .callKit,
                    timestamp: Date(), traceID: "callkit-start-\(outgoing.uuid.uuidString.lowercased())",
                    failure: nil
                )) else {
                    IPhoneCloudCallSession.shared.endUnadoptedOutgoing(outgoing)
                    return
                }
                try await IPhoneCloudCallSession.shared.answer(outgoing)
                guard outgoingAttemptID == attempt, !Task.isCancelled,
                      !callLifecycleStore.suppressesPresentation(callID: outgoing.callID) else {
                    if IPhoneCloudCallSession.shared.call?.uuid == outgoing.uuid {
                        await IPhoneCloudCallSession.shared.end()
                    }
                    return
                }
                currentCallTransport = .cloud
                lockedCallTransport = LockedCallTransport(
                    transport: .cloud, generation: callLifecycleSnapshot.generation
                )
                remoteCall = CallRecord(
                    id: outgoing.callID, index: 0, direction: "outgoing", state: "dialing",
                    number: number, startedAt: Date(), updatedAt: Date(), endedAt: nil, missed: false
                )
                pendingOutgoingCall = nil
                consumeDialedInput()
                await startCallAudioIfReady()
            }
        } catch {
            if outgoingAttemptID != attempt {
                // Router cleanup invalidates the attempt before rethrowing a
                // rejected dial. Preserve that error for its caller, but never
                // report a late failure over a new/authoritatively ended call.
                if let uuid = routedCallUUID, callLifecycleSnapshot.callUUID == uuid,
                   callLifecycleSnapshot.state.isTerminal, callLifecycleSnapshot.source == .app,
                   localEndUUID != uuid, !Task.isCancelled {
                    throw error
                }
                return
            }
            // A direct (CallKit-less) dial failure must not leave the in-app
            // pending call page or the system presentation behind.
            pendingOutgoingCall = nil
            if presentedDeviceCall == nil { callPresentationSurface = nil }
            backgroundStandby.resumeAfterCall()
            throw error
        }
    }

    func callKitAnswer(origin: CallAnswerOrigin) async throws {
        // CallKit can deliver an answer action while the cloud early-answer path
        // is still completing. A second local answer races the successful cloud
        // answer, gets HTTP 502, and makes CallKit finish the call.
        guard !callAnswerInFlight else { return }
        callAnswerInFlight = true
        defer { callAnswerInFlight = false }
        if remoteRelay.hasActiveCall && currentCallTransport != .bluetooth {
            let callID = remoteRelay.activeCallID ?? ""
            let callUUID = callKit.currentSystemCallUUID ?? remoteRelayCallUUID ?? UUID()
            remoteRelayCallUUID = callUUID
            audio.stopCallTone(deactivateSession: false)
            backgroundStandby.suspendForCall()
            callPresentationSurface = .app
            let reply = try await remoteRelay.sendCommand("answer", callID: callID, timeout: 12)
            guard reply.ok else {
                throw RemoteRelayError.serverError(reply.detail.isEmpty ? reply.code : reply.detail)
            }
            currentCallTransport = .cloud
            remoteRelay.updateCallState(callID: callID, state: "active")
            _ = applyCallLifecycle(CallLifecycleEvent(
                callID: callID, callUUID: callUUID, generation: max(1, callLifecycleSnapshot.generation),
                state: .active, source: .relay, timestamp: Date(),
                traceID: "remote-answer", failure: nil
            ))
            updateRemoteCallState("active")
            // Never block CXAnswerCallAction.fulfill() on start_media retries;
            // start remote audio in parallel so CallKit never times out and drops the call!
            let managed = callKit.managesCurrentCall
            let ckActive = callKit.audioSessionIsActive
            Task { @MainActor [weak self] in
                await self?.remoteRelay.ensureRemoteAudioStarted(
                    managedByCallKit: managed,
                    callKitAudioActive: ckActive
                )
            }
            return
        }
        let selectedMode = ConnectionModePreference.selected()
        if currentCallTransport == .cloud || (selectedMode != .bluetooth &&
            (IPhoneCloudCallSession.shared.answered || IPhoneCloudCallSession.shared.isPrepared)) {
            currentCallTransport = .cloud
            updateRemoteCallState("active")
            callPresentationSurface = origin == .app ? .app : .system
            return
        }
        if let key = presentedDeviceCall, let route = deviceCallRouter.route(for: key),
           deviceCalls.latestEvent(for: key)?.state.isTerminal == false {
            try await callKitAnswer(uuid: route.systemUUID, origin: origin); return
        }
        let answeringCall = callLifecycleSnapshot
        let isCurrent = { [self] in
            let current = callLifecycleSnapshot
            return current.callID == answeringCall.callID && current.callUUID == answeringCall.callUUID
                && current.generation == answeringCall.generation
                && current.state.representsCall && current.state != .ending
        }
        beginCallTransitionProtection()
        // CallKit may already own the shared session at this point. Stopping the
        // ringtone must not setActive(false) or iOS deactivates CallKit audio
        // immediately after answer.
        audio.stopCallTone(deactivateSession: false)
        backgroundStandby.suspendForCall()
        audio.resetSpeakerPreferenceForNewCall()
        callPresentationSurface = origin == .app ? .app : .system
        if origin == .system { _ = IncomingCallPresentationRequest.consume() }
        do {
            if currentCallTransport == .bluetooth || vobleCalls.currentIdentity != nil {
                try await vobleCalls.answer()
                guard isCurrent() else { throw CancellationError() }
                currentCallTransport = .bluetooth
                return
            }
            // In-app caller pages do not necessarily go through CallKit push callback; pure cloud mode
            // authoritative call is already in the IPhoneCloudCallSession. fall back to
            // currentIncomingPush will cause the internal page to miss VoWLAN/local.
            let pushedCall = callKit.currentIncomingPush
                ?? IPhoneCloudCallSession.shared.call
            if let pushedCall, pushedCall.isVirtual {
                try VirtualCallTTSController.shared.prepare(pushedCall)
                clearLockedTransport()
                updateRemoteCallState("active")
                return
            }
            let cloudMediaEnabled = CloudModePreference.isEnabled()
            if selectedMode == .bluetooth {
                guard let pushedCall else { throw CallKitBridgeError.bluetoothUnavailable }
                try await answerBluetoothPush(pushedCall, origin: origin, isCurrent: isCurrent)
                return
            }
            // Do not probe VoWLAN from an explicit cloud answer. A local probe
            // timeout used to consume the answer path before any cloud request.
            var vowlanRoute: (iTamasAPI, PCMRoute)? =
                selectedMode == .cloud ? nil : await readyVoWLANRoute(waitForProbe: false)
            // APNs normally carries a cloud media URL. That must not make the
            // CallKit answer skip VoWLAN discovery: answering from the system
            // UI can happen before Bonjour/Tailscale has restored the route,
            // while the in-app answer button is pressed later. Wait for the
            // local route in every non-cloud mode before choosing media.
            if vowlanRoute == nil, selectedMode != .cloud {
                vowlanRoute = await waitForLocalIncomingRoute()
            }
            guard isCurrent() else { throw CancellationError() }
            let transport = CallTransportPolicy.preferred(
                mode: selectedMode,
                vowlanReady: vowlanRoute != nil,
                cloudMediaAvailable: pushedCall?.authenticatedMediaURL != nil,
                cloudMediaEnabled: cloudMediaEnabled
            )
            switch transport {
            case .vowlan:
                guard let (vowlanAPI, pcmRoute) = vowlanRoute else {
                    throw CallKitBridgeError.noReachableTransport
                }
                // Resolve the authenticated backend call before adopting a PushKit-first
                // presentation. Never identify a call by its phone number or timing.
                var status = try await vowlanAPI.callStatus()
                var resolvedPushIdentity = false
                if let pushedCall,
                   ![status.active?.id, status.active?.androidID].compactMap({ $0 }).contains(pushedCall.callID) {
                    status = try await vowlanAPI.resolvePushedCall(pushedCall)
                    resolvedPushIdentity = true
                }
                guard isCurrent() else { throw CancellationError() }
                guard status.lastPollError.isEmpty, let incoming = status.active,
                      !incoming.isTerminal, let uuid = answeringCall.callUUID,
                      case let .vowlan(endpoint, _) = vowlanAPI.route,
                      let agentID = localDevices.agentIDs.first(where: { localDevices.api(for: $0)?.route == vowlanAPI.route })
                        ?? vowlan.authenticatedAgentID(for: endpoint)
                else { throw DeviceCallRoutingError.stale }
                guard isCurrent() else { throw CancellationError() }
                guard incoming.state == "incoming" || incoming.state == "waiting",
                      resolvedPushIdentity || [incoming.id, incoming.androidID].compactMap({ $0 }).contains(answeringCall.callID ?? ""),
                      pushedCall?.agentID == nil || pushedCall?.agentID == agentID else { throw DeviceCallRoutingError.stale }
                await AgentVerboseTraceRecorder.shared.recordEvent(source: "ios", category: "call", phase: "answer_resolved",
                    title: "Caller ID resolved", fields: ["call_id": incoming.androidID ?? incoming.id,
                        "call_uuid": uuid.uuidString, "device_id": agentID,
                        "generation": String(answeringCall.generation), "status_revision": String(status.revision ?? 0),
                        "answer_source": origin == .system ? "callkit" : "app", "previous_state": answeringCall.state.rawValue,
                        "next_state": "connecting"])
                guard isCurrent() else { throw CancellationError() }
                let route = try deviceCallRouter.adoptIncoming(.init(agentID: agentID,
                    callID: incoming.androidID ?? incoming.id, state: .ringing, transport: .vowlan,
                    transportEpoch: localDevices.transportEpoch(for: agentID),
                    number: incoming.number, direction: incoming.direction, backendCallID: incoming.id, slotIndex: incoming.slotIndex),
                    systemUUID: uuid, service: WLANDeviceCallBackend(api: vowlanAPI,
                        epoch: localDevices.transportEpoch(for: agentID), agentID: agentID),
                    presentationCallID: answeringCall.callID, presentationGeneration: answeringCall.generation)
                lockLocalTransport(.vowlan, api: vowlanAPI, pcmRoute: pcmRoute)
                try await answerOwnedCall(route.key, source: origin == .system ? "callkit" : "app")
                if deviceCalls.latestEvent(for: route.key)?.state == .active {
                    presentOwnedCall(route.key, state: .active)
                }
                await startCallAudioIfReady()
                return
            case .bluetooth:
                guard vobleCalls.currentIdentity != nil else {
                    throw CallKitBridgeError.noReachableTransport
                }
                try await vobleCalls.answer()
                guard isCurrent() else { throw CancellationError() }
                currentCallTransport = .bluetooth
            case .cloud:
                guard let pushedCall else { throw CallKitBridgeError.noReachableTransport }
                try await IPhoneCloudCallSession.shared.answer(pushedCall)
                guard isCurrent() else { throw CancellationError() }
                currentLocalAPI = nil
                currentPCMRoute = nil
                currentCallTransport = .cloud
                lockedCallTransport = LockedCallTransport(
                    transport: .cloud, generation: callLifecycleSnapshot.generation
                )
                await startCallAudioIfReady()
            case nil:
                if !cloudMediaEnabled,
                   pushedCall?.authenticatedMediaURL != nil {
                    throw CallKitBridgeError.cloudMediaDisabled
                }
                throw CallKitBridgeError.noReachableTransport
            }
            guard isCurrent() else { throw CancellationError() }
            await CallAnswerCompletionCoordinator.complete(
                transport: currentCallTransport,
                confirmActive: {
                    self.applyCurrentCallIntent(
                        .active,
                        source: origin == .app ? .app : .callKit
                    )
                    self.updateRemoteCallState("active")
                },
                startAudio: { await self.startCallAudioIfReady() }
            )
        } catch {
            if isCurrent() || !callLifecycleSnapshot.state.representsCall { backgroundStandby.resumeAfterCall() }
            throw error
        }
    }

    func callKitEnd() async throws {
        markCallLocallyEnded(key: presentedDeviceCall, callID: callLifecycleSnapshot.callID,
                             backendID: remoteCall?.androidID, uuid: callLifecycleSnapshot.callUUID)
        if let key = presentedDeviceCall, let route = deviceCallRouter.route(for: key) {
            try await callKitEnd(uuid: route.systemUUID); return
        }
        outgoingAttemptID = UUID()
        beginCallTransitionProtection()
        audio.stopCallTone()
        let wasRinging = callLifecycleSnapshot.state == .ringing
        let pushedCall = callKit.currentIncomingPush
        let endRoute = CallKitEndDecision.route(
            transport: currentCallTransport,
            cloudSessionPrepared: IPhoneCloudCallSession.shared.isPrepared,
            hasIncomingPush: pushedCall != nil,
            systemCallAnswered: callKit.currentCallIsAnswered,
            activeIncomingRinging: activeCall?.direction == "incoming"
                && ["incoming", "waiting"].contains(activeCall?.state ?? "")
        )
        if remoteRelay.hasActiveCall {
            let callID = remoteRelay.activeCallID ?? ""
            let callUUID = callLifecycleSnapshot.callUUID ?? remoteRelayCallUUID ?? callKit.currentSystemCallUUID ?? UUID()
            let cmd = (remoteRelay.activeCallState == "incoming" || wasRinging) ? "reject" : "end"
            remoteRelay.clearActiveCall()
            remoteRelayCallUUID = nil
            if currentCallTransport == .cloud { clearLockedTransport() }
            _ = applyCallLifecycle(CallLifecycleEvent(
                callID: callID.isEmpty ? "pending-remote" : callID, callUUID: callUUID,
                generation: max(1, callLifecycleSnapshot.generation),
                state: .ended, source: .callKit, timestamp: Date(),
                traceID: "remote-end", failure: nil
            ))
            remoteCall = nil
            pendingOutgoingCall = nil
            callPresentationSurface = nil
            _ = try? await remoteRelay.sendCommand(cmd, callID: callID, timeout: 8)
            _ = try? await remoteRelay.sendCommand("stop_media", callID: callID, timeout: 6)
            backgroundStandby.resumeAfterCall()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                self?.backgroundStandby.resumeAfterCall()
            }
            return
        }
        if currentCallTransport == .bluetooth || vobleCalls.currentIdentity != nil {
            if vobleCalls.currentIdentity != nil {
                try await vobleCalls.end(rejectIfRinging: wasRinging)
            } else {
                clearLockedTransport()
                backgroundStandby.resumeAfterCall()
            }
            return
        }
        if VirtualCallTTSController.shared.isPrepared || callKit.currentIncomingPush?.isVirtual == true {
            VirtualCallTTSController.shared.stop()
            clearLockedTransport()
            backgroundStandby.resumeAfterCall()
            return
        }
        if endRoute == .cloudReject, let pushedCall {
            try await IPhoneCloudCallSession.shared.reject(pushedCall)
            clearLockedTransport()
            backgroundStandby.resumeAfterCall()
            return
        }
        if endRoute == .cloudEnd {
            await IPhoneCloudCallSession.shared.end()
            clearLockedTransport()
            backgroundStandby.resumeAfterCall()
            return
        }
        if currentCallTransport == .vowlan,
           case .unavailable = vowlan.availability {
            // Samsung ends the call directly through Telecom when the hotspot interface disappears; here let
            // CallKit transactions succeed immediately to avoid jamming the system interface due to disconnected control sockets.
            clearLockedTransport()
            backgroundStandby.resumeAfterCall()
            return
        }
        if endRoute == .localReject {
            do {
                guard let localAPI = localCallControlAPI else {
                    throw CallKitBridgeError.noReachableTransport
                }
                _ = try await localAPI.rejectCall(callID: localAPICallID)
            } catch {
                guard let pushedCall else { throw error }
                try await IPhoneCloudCallSession.shared.reject(pushedCall)
            }
        } else {
            guard let localAPI = localCallControlAPI else {
                throw CallKitBridgeError.noReachableTransport
            }
            try await localAPI.hangupCall(callID: localAPICallID)
        }
    }

    func callKitSetMuted(_ muted: Bool) async {
        isMuted = muted
        if VirtualCallTTSController.shared.isPrepared {
            VirtualCallTTSController.shared.setMuted(muted)
            errorMessage = nil
            return
        }
        audio.setMuted(muted)
        remoteRelay.setMuted(muted)
        IPhoneCloudCallSession.shared.setMuted(muted)
        if currentCallTransport == .bluetooth {
            vobleCalls.setMuted(muted)
            errorMessage = nil
            return
        }
        // CallKit’s silent action acts directly on the local PCM encoder; module AT+CMUT failure should not affect bidirectional audio.
        if currentCallTransport != .cloud {
            if let localAPI = reachableLocalAPI {
                Task { try? await localAPI.setAudioMuted(muted) }
            }
        }
        errorMessage = nil
    }

    func callKitPlayDTMF(_ digits: String) async throws {
        if VirtualCallTTSController.shared.isPrepared { return }
        if remoteRelay.hasActiveCall, remoteRelay.isReadyForCommands {
            let callID = remoteRelay.activeCallID ?? ""
            for digit in digits where "0123456789*#".contains(digit) {
                _ = try await remoteRelay.sendCommand("dtmf", callID: callID, body: ["number": String(digit)], timeout: 8)
            }
            return
        }
        if currentCallTransport == .bluetooth {
            try await vobleCalls.sendDTMF(digits)
            return
        }
        for digit in digits where "0123456789*#".contains(digit) {
            if currentCallTransport == .cloud {
                guard let call = IPhoneCloudCallSession.shared.call else { throw CloudCommandError.unavailable }
                try await VoIPPushController.shared.sendCloudDTMF(String(digit), call: call)
            } else {
                guard let localAPI = reachableLocalAPI else {
                    throw CallKitBridgeError.noReachableTransport
                }
                try await localAPI.sendDTMF(String(digit))
            }
        }
    }

    func callKitAudioSessionDidActivate() async {
        audio.callKitDidActivate()
        if VirtualCallTTSController.shared.isPrepared {
            VirtualCallTTSController.shared.start()
            return
        }
        if remoteRelay.hasActiveCall {
            backgroundStandby.suspendForCall()
            remoteRelay.setCallKitAudioActive(true)
            if remoteRelay.activeCallState == "active" || callLifecycleSnapshot.state == .active {
                Task {
                    await remoteRelay.ensureRemoteAudioStarted(managedByCallKit: true, callKitAudioActive: true)
                }
            }
            return
        }
        if currentCallTransport == .bluetooth {
            vobleCalls.setCallKitAudioActive(true)
            if callLifecycleSnapshot.state == .connecting || pendingOutgoingCall != nil, !carrierEarlyMediaAudible {
                updateOwnedPrimaryAlerts(remoteCall ?? pendingOutgoingCall)
            }
            return
        }
        if currentCallTransport == nil, let pending = pendingOutgoingCall, !carrierEarlyMediaAudible {
            updateOwnedPrimaryAlerts(pending)
        }
        await startCallAudioIfReady()
    }

    func callKitAudioSessionDidDeactivate() {
        localAudioStartup.cancel()
        earlyMediaTask?.cancel(); earlyMediaTask = nil
        if callLifecycleSnapshot.state == .connecting, let uuid = callLifecycleSnapshot.callUUID {
            // A later system audio activation may retry control negotiation for
            // this same call, but must never submit a new dial operation.
            earlyMediaAttempted.remove(uuid)
        }
        beginCallTransitionProtection()
        if VirtualCallTTSController.shared.isPrepared {
            VirtualCallTTSController.shared.stop()
            backgroundStandby.resumeAfterCall()
            return
        }
        if remoteRelay.hasActiveCall || remoteRelay.isAudioRunning {
            audio.callKitDidDeactivate()
            remoteRelay.setCallKitAudioActive(false)
            backgroundStandby.resumeAfterCall()
            return
        }
        if currentCallTransport == .bluetooth {
            audio.callKitDidDeactivate()
            vobleCalls.setCallKitAudioActive(false)
            backgroundStandby.resumeAfterCall()
            return
        }
        if currentCallTransport == .cloud || IPhoneCloudCallSession.shared.isPrepared {
            audio.callKitDidDeactivate()
            IPhoneCloudCallSession.shared.stopAudio()
            backgroundStandby.resumeAfterCall()
            return
        }
        if disconnectCueID != nil && callLifecycleSnapshot.state.isTerminal && !audio.active {
            audio.callKitDidDeactivate()
        } else {
            audio.deactivate()
        }
        audioWarmupCallID = nil
        backgroundStandby.resumeAfterCall()
    }

    func callKitProviderDidReset() async {
        localAudioStartup.cancel()
        earlyMediaTask?.cancel(); earlyMediaTask = nil
        beginCallTransitionProtection()
        if vobleCalls.currentIdentity != nil {
            vobleCalls.setCallKitAudioActive(false)
        }
        if remoteRelay.hasActiveCall {
            remoteRelay.setCallKitAudioActive(false)
        }
        // CXProvider reset only represents the system call interface failure, in no way equal to the user hanging up the real module call.
        // Clean the local audio and hand over to the next round of state syncing to automatically resume in-app call mode.
        let wasVirtual = VirtualCallTTSController.shared.isPrepared
        if wasVirtual {
            VirtualCallTTSController.shared.stop()
        } else if currentCallTransport == .cloud || IPhoneCloudCallSession.shared.isPrepared {
            IPhoneCloudCallSession.shared.stopAudio()
        } else {
            audio.deactivate()
        }
        if !callLifecycleSnapshot.state.representsCall { backgroundStandby.resumeAfterCall() }
    }

    func callKitDidFail(_ message: String) {
        outgoingAttemptID = UUID()
        errorMessage = message
        pendingOutgoingCall = nil
        guard callLifecycleSnapshot.state == .ending,
              let callID = callLifecycleSnapshot.callID,
              let callUUID = callLifecycleSnapshot.callUUID else { return }
        _ = applyCallLifecycle(CallLifecycleEvent(
            callID: callID, callUUID: callUUID,
            generation: callLifecycleSnapshot.generation,
            state: .failed, source: .callKit, timestamp: Date(),
            traceID: "callkit-failure-\(UUID().uuidString.lowercased())",
            failure: message
        ))
    }

    func ownsSystemPresentation(for call: IncomingVoIPCall) -> Bool {
        guard let key = presentedDeviceCall, let event = deviceCalls.latestEvent(for: key),
              !event.state.isTerminal, key.agentID == call.agentID,
              let route = deviceCallRouter.route(for: key),
              callKit.currentSystemCallUUID == route.systemUUID else { return false }
        return call.callID == event.callID || call.callID == event.backendCallID
    }

    func callKitDidReceiveIncoming(_ call: IncomingVoIPCall) {
        if deviceCallRouter.contains(uuid: call.uuid) { return }
        guard deviceCalls.active == nil, deviceCallContext.admissionReservation == nil,
              !ownsLocalCallPresentation else { return }
        guard !callLifecycleStore.suppressesPresentation(callID: call.callID) else { return }
        if ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected()).startsVoWLAN {
            vowlan.startBrowsing()
            Task { await vowlan.probeNow() }
        }
        guard applyCallLifecycle(CallLifecycleEvent(
            callID: call.callID, callUUID: call.uuid, generation: call.generation,
            state: .ringing, source: .relay, timestamp: Date(),
            traceID: "pushkit-\(call.uuid.uuidString.lowercased())", failure: nil
        )) else { return }
        pushedCallIdentity = call
        if ConnectionModePreference.selected() == .bluetooth, let agent = call.agentID {
            if vobleHub.bundle(for: agent) == nil { vobleHub.ensureConnected(agentID: agent) }
            Task { @MainActor [weak self] in
                guard let self, self.callLifecycleSnapshot.callUUID == call.uuid,
                      self.callLifecycleSnapshot.state == .ringing else { return }
                await self.vobleHub.bundle(for: agent)?.central.refreshDeviceInformation(preserveCachedUntilResponse: true)
            }
        }
        remoteCall = Self.remoteCallRecord(from: call, state: "incoming")
        // Backstage PushKit calls are taken over by the system interface; only when the app is in the foreground, prepares in-app calls.
        callPresentationSurface = appIsActive ? .app : .system
    }

    func callKitCallDidEnd() {
        audio.stopCallTone(deactivateSession: false)
        // Watch has taken this exact call's PCM, not a different default phone.
        // Keep source ownership for B-call reminders and scoped Watch end actions.
        if WatchCallCoordinator.shared.ownsMedia(callID: callLifecycleSnapshot.callID),
           deviceCalls.active != nil {
            audio.deactivate()
            return
        }
        outgoingAttemptID = UUID()
        // Remote hang-ups, system call page hang-ups, and provider active end all go here.
        // Agent already has sole end-of-call media cleanup rights; the App no longer repeatedly closes Audio Host.
        beginCallTransitionProtection()
        if vobleCalls.currentIdentity != nil {
            vobleCalls.setCallKitAudioActive(false)
        }
        if remoteRelay.hasActiveCall {
            remoteRelay.setCallKitAudioActive(false)
        }
        // The end of the CallKit local UI is not equal to the module being suspended; the final end/failed can only be advanced by the Agent/Relay receipt.
        applyCurrentCallIntent(.ending, source: .callKit)
        remoteCall = nil
        pendingOutgoingCall = nil
        callPresentationSurface = nil
        clearLockedTransport()
        cloudCallAudioState = .idle
        IPhoneCloudCallSession.shared.stop()
        VirtualCallTTSController.shared.stop()
        backgroundStandby.resumeAfterCall()
    }
}

extension AppModel {
    /// Guarantees SwiftUI ObservableObject invalidation never executes synchronously on a small
    /// cooperative pool thread (preventing SIGBUS stack overflows in AttributeGraph).
    nonisolated func notifyObjectWillChangeOnMain() {
        if Thread.isMainThread {
            MainActor.assumeIsolated { self.objectWillChange.send() }
        } else {
            DispatchQueue.main.async { [weak self] in
                MainActor.assumeIsolated { self?.objectWillChange.send() }
            }
        }
    }

    private func scheduleIslandAttentionRefresh() {
        guard islandAttentionRefreshTask == nil else { return }
        islandAttentionRefreshTask = Task { @MainActor [weak self] in
            await Task.yield()
            guard let self else { return }
            self.islandAttentionRefreshTask = nil
            if self.activeCall != nil || self.remoteCall != nil {
                self.refreshVoBLELiveActivity(force: true)
            } else {
                await self.refreshLiveActivityIdle(force: true)
            }
        }
    }

    func currentSpamConversationKeys(in records: [SMSMessage]) -> Set<String> {
        Self.spamKeys(in: records, known: { contacts.contact(for: $0) != nil })
    }

    static func spamKeys(in records: [SMSMessage], known: (String) -> Bool) -> Set<String> {
        let manualSpamKeys = SMSNotificationReadBridge.manualSpamSenders(in: .standard)
        let keywordFilterActive = UnknownSendersPreference.isSpamFilterEnabled()
        let matcher = keywordFilterActive
            ? UnknownSendersPreference.compiledSpamMatcher()
            : UnknownSendersPreference.CompiledSpamMatcher(keywords: [])
        let hasKeywordMatcher = !matcher.isEmpty
        guard !manualSpamKeys.isEmpty || hasKeywordMatcher else { return [] }
        var spamKeys: Set<String> = []
        var latestByKey: [String: SMSMessage] = [:]
        for msg in records {
            let key = SMSConversationPresentation.conversationKey(msg.sender)
            if manualSpamKeys.contains(key) {
                spamKeys.insert(key)
                continue
            }
            guard !msg.isOutgoing, hasKeywordMatcher else { continue }
            if let existing = latestByKey[key] {
                if msg.timestamp > existing.timestamp || (msg.timestamp == existing.timestamp && msg.id > existing.id) {
                    latestByKey[key] = msg
                }
            } else {
                latestByKey[key] = msg
            }
        }
        if hasKeywordMatcher {
            for (key, latestIncoming) in latestByKey where !spamKeys.contains(key) {
                guard !known(latestIncoming.sender) else { continue }
                guard matcher.matches(content: latestIncoming.content, sender: latestIncoming.sender) else { continue }
                guard SMSVerificationCodeExtractor.extract(from: latestIncoming.content) == nil else { continue }
                spamKeys.insert(key)
            }
        }
        return spamKeys
    }

    static func visibleUnread(in records: [SMSMessage], raw: Set<String>, known: (String) -> Bool) -> Set<String> {
        guard !raw.isEmpty else { return [] }
        let spam = spamKeys(in: records, known: known)
        guard !spam.isEmpty else { return raw }
        return Set(records.lazy.filter {
            raw.contains($0.id) && !spam.contains(SMSConversationPresentation.conversationKey($0.sender))
        }.map(\.id))
    }

    func refreshAttentionForSpamFilterChange() {
        UnknownSendersPreference.syncSpamConfigToSharedDefaults()
        refreshHistoryAttention()
        publishWidgetSnapshot()
        scheduleIslandAttentionRefresh()
    }

    private func refreshHistoryAttention() {
        UnknownSendersPreference.syncSpamConfigToSharedDefaults()
        let rawUnread = historyStore.unreadMessageIDs(in: messages)
        let visibleUnread = Self.visibleUnread(in: messages, raw: rawUnread) { contacts.contact(for: $0) != nil }
        let missed = historyStore.unseenMissedCallIDs(in: callHistory)
        let previousSMS = latestUnreadIslandSMS?.id
        latestUnreadIslandSMS = visibleUnread.isEmpty ? nil : messages.lazy
            .filter { !$0.isOutgoing && visibleUnread.contains($0.id) }
            .max { $0.timestamp < $1.timestamp }
        let missedChanged = unseenMissedCallIDs != missed
        if allUnreadMessageIDs != rawUnread { allUnreadMessageIDs = rawUnread }
        if unreadMessageIDs != visibleUnread { unreadMessageIDs = visibleUnread }
        if missedChanged { unseenMissedCallIDs = missed }
        if previousSMS != latestUnreadIslandSMS?.id || missedChanged { scheduleIslandAttentionRefresh() }
        updateApplicationIconBadge()
    }

    private func ensureBadgeAuthorizationIfNeeded() {
        let key = "itamas.notifications.badge_auth_requested.v1"
        guard !UserDefaults.standard.bool(forKey: key) else { return }
        let center = UNUserNotificationCenter.current()
        center.getNotificationSettings { [weak self] settings in
            guard settings.authorizationStatus != .denied else { return }
            if settings.badgeSetting == .enabled {
                UserDefaults.standard.set(true, forKey: key)
                Task { @MainActor [weak self] in
                    self?.updateApplicationIconBadge()
                }
                return
            }
            center.requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in
                UserDefaults.standard.set(true, forKey: key)
                Task { @MainActor [weak self] in
                    self?.updateApplicationIconBadge()
                }
            }
        }
    }

    func updateApplicationIconBadge() {
        AttentionBadge.publish(messages: messages, unread: unreadMessageIDs, missed: unseenMissedCallIDs.count)
    }

    func markNotificationSMSRead(sender: String?, deliveryID: String?, agentID: String?, expandedAt: TimeInterval? = nil) {
        let senderKey = sender.flatMap {
            let clean = $0.trimmingCharacters(in: .whitespacesAndNewlines)
            return clean.isEmpty ? nil : SMSConversationPresentation.conversationKey(clean)
        }
        let cleanDelivery = deliveryID?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard senderKey != nil || (cleanDelivery?.isEmpty == false) else { return }
        let pool = messages.isEmpty ? (historyStore.messageSnapshot() ?? []) : messages
        let matching = pool.filter { msg in
            guard !msg.isOutgoing else { return false }
            if let agentID, !agentID.isEmpty, let source = msg.sourceAgentID, source != agentID { return false }
            if let cleanDelivery, !cleanDelivery.isEmpty, msg.deliveryID == cleanDelivery {
                return agentID == nil || msg.sourceAgentID == nil || msg.sourceAgentID == agentID
            }
            if let expandedAt, msg.timestamp.timeIntervalSince1970 > expandedAt { return false }
            if let senderKey, SMSConversationPresentation.conversationKey(msg.sender) == senderKey {
                return true
            }
            return false
        }
        if !matching.isEmpty {
            markMessagesRead(matching)
        } else {
            refreshHistoryAttention()
        }
    }

    // A receipt belongs to one source-scoped SMS, even if a bank reuses a code.
    // Leave it pending if the push arrived before the local history transaction.
    private func reconcileAutoFillReads() {
        guard #available(iOS 18, *) else { return }
        let receipts = OTPBridge.files("used")
        guard !receipts.isEmpty else { return }
        let keys = Set(receipts.map { $0.deletingPathExtension().lastPathComponent })
        let cutoff = Date().addingTimeInterval(-7 * 86400)
        let targets = messages.filter {
            !$0.isOutgoing && $0.timestamp >= cutoff && keys.contains(OTPBridge.key($0.id))
        }
        if !targets.isEmpty { markMessagesRead(targets) }
        let remaining = historyStore.unreadMessageIDs(in: targets)
        let done = Set(targets.filter { !remaining.contains($0.id) }.map { OTPBridge.key($0.id) })
        for url in receipts {
            let base = url.deletingPathExtension()
            if done.contains(base.lastPathComponent) {
                try? FileManager.default.moveItem(at: url, to: base.appendingPathExtension("ack"))
            } else if let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate,
                      date < cutoff {
                try? FileManager.default.removeItem(at: url)
            }
        }
    }

    func consumePendingNotificationReads() {
        reconcileAutoFillReads()
        // An APNs preview may be expanded before the encrypted SMS enters local history.
        let pending = SMSNotificationReadBridge.consumePendingReads { item in
            guard let delivery = item.deliveryID, !delivery.isEmpty else { return true }
            return self.messages.contains { message in
                !message.isOutgoing && message.deliveryID == delivery &&
                (item.agentID == nil || item.agentID == "" || message.sourceAgentID == nil || message.sourceAgentID == item.agentID)
            }
        }
        guard !pending.isEmpty else { return }
        for item in pending {
            markNotificationSMSRead(
                sender: item.sender,
                deliveryID: item.deliveryID,
                agentID: item.agentID,
                expandedAt: item.timestamp
            )
        }
    }

    func refreshLiveActivityForLanguageChange() async {
        await refreshLiveActivityIdle(force: true)
    }

    func refreshLiveActivityForSIMLabelChange() async {
        publishWidgetSnapshot()
        await refreshLiveActivityIdle(force: true)
    }

    private func handleRemoteRelayCallState(_ event: RemoteRelayCallEvent) {
        // Dual VoBLE + Remote priority: ONLY skip Remote call events when Bluetooth is ALREADY
        // authenticated & ready (.ready) right now. During a cold launch (e.g. tapping a Bark wake
        // notification), BLE takes several seconds to reconnect so Remote MUST handle the ringing call immediately!
        let bleActuallyReadyNow = voble.state == .ready && !BridgeUserConnection.paused
        if !remoteRelay.preferRemoteOnly && bleActuallyReadyNow && !remoteRelay.hasActiveCall {
            return
        }
        if !remoteRelay.preferRemoteOnly && boundBluetoothReady && (currentCallTransport == .bluetooth || deviceCalls.active != nil) {
            return
        }
        let now = Date()
        let normalizedState = event.state.lowercased()
        let displayNum = event.number.isEmpty ? (remoteRelay.activeCallNumber ?? "") : event.number
        let slotIdx: Int? = event.slotIndex >= 0 ? event.slotIndex : nil
        let agentID = remoteRelay.deviceInformation?.agentID

        let gen = max(1, max(event.generation, callLifecycleSnapshot.generation))

        if normalizedState == "ended" || normalizedState == "failed" {
            let isTrackedRemoteCall = remoteRelay.hasActiveCall || remoteCall?.id == event.callID
            let endedNum = displayNum.isEmpty ? remoteCall?.number : displayNum
            let wasRinging = remoteRelay.activeCallState == "incoming"
                || remoteCall?.state == "incoming"
                || (!isTrackedRemoteCall && event.direction == "incoming")
            let dir = remoteRelay.activeCallDirection ?? event.direction
            let endedCallID = event.callID.isEmpty ? (remoteRelay.activeCallID ?? UUID().uuidString) : event.callID
            let handledByVoicemail = dir == "incoming"
                && SmartVoicemailController.shared.wasHandledByVoicemail(callIDs: [
                    endedCallID, event.callID, remoteRelay.activeCallID,
                    remoteCall?.id, remoteCall?.androidID, callLifecycleSnapshot.callID
                ])
            let endedRecord = CallRecord(
                id: endedCallID,
                index: 0,
                direction: dir,
                state: "ended",
                number: endedNum,
                startedAt: remoteCall?.startedAt ?? now,
                updatedAt: now,
                endedAt: now,
                missed: handledByVoicemail
                    || (wasRinging && dir == "incoming" && remoteCall?.connectedAt == nil
                        && !wasCallLocallyEnded(key: nil, callID: endedCallID, backendID: remoteCall?.androidID)),
                connectedAt: handledByVoicemail ? nil : remoteCall?.connectedAt,
                androidID: endedCallID,
                sourceAgentID: agentID,
                slotIndex: slotIdx
            )
            _ = persistDeviceHistory([endedRecord], agentID: agentID ?? "remote-agent")
            guard isTrackedRemoteCall else { return }
            let callUUID = (callLifecycleSnapshot.callID == endedCallID ? callLifecycleSnapshot.callUUID : nil)
                ?? remoteRelayCallUUID ?? callKit.currentSystemCallUUID ?? UUID()
            remoteRelay.clearActiveCall()
            remoteRelayCallUUID = nil
            if currentCallTransport == .cloud { clearLockedTransport() }
            audio.stopCallTone()
            _ = applyCallLifecycle(CallLifecycleEvent(
                callID: endedCallID, callUUID: callUUID, generation: gen,
                state: .ended, source: .relay, timestamp: now,
                traceID: "remote-ended", failure: nil,
                disconnectCode: event.disconnectCode,
                disconnectReason: event.disconnectReason
            ))
            // Keep CallKit's active audio session alive if a Lock Screen disconnect cue just started playing.
            reportCallKitEndedOrDefer(uuid: callUUID, reason: wasRinging && dir == "incoming" ? .unanswered : .remoteEnded)
            remoteCall = nil
            pendingOutgoingCall = nil
            callPresentationSurface = nil
            backgroundStandby.resumeAfterCall()
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(400))
                self?.backgroundStandby.resumeAfterCall()
                await self?.refreshLiveActivityIdle(force: true)
            }
            return
        }

        if normalizedState == "incoming" || normalizedState == "waiting" {
            retireStaleRemoteLifecycleIfNeeded(beforeNewCallID: event.callID, at: now)
            let requestedUUID = (remoteRelay.activeCallID == event.callID ? remoteRelayCallUUID : nil)
                ?? callKit.currentSystemCallUUID ?? UUID()
            let record = CallRecord(
                id: event.callID,
                index: 0,
                direction: "incoming",
                state: "incoming",
                number: displayNum.isEmpty ? nil : displayNum,
                startedAt: now,
                updatedAt: now,
                endedAt: nil,
                missed: false,
                sourceAgentID: agentID,
                slotIndex: slotIdx
            )
            currentCallTransport = .cloud
            remoteRelay.beginCall(callID: event.callID, direction: "incoming", number: displayNum, state: "incoming")
            remoteCall = record
            callPresentationSurface = .app
            IncomingCallPresentationRequest.markPending()
            let callerName = contacts.displayName(for: record.number)
            // Synchronize CallKit with `preferredUUID` FIRST so CallKit, `remoteRelayCallUUID`,
            // and `callLifecycleSnapshot.callUUID` share the EXACT same UUID (critical for Lock Screen
            // Call End Beep `stillEnded()` check)!
            callKit.synchronize(call: record, previous: nil, callerName: callerName, preferredUUID: requestedUUID)
            let callUUID = callKit.currentSystemCallUUID ?? requestedUUID
            remoteRelayCallUUID = callUUID
            let incomingGen = callLifecycleSnapshot.callID == event.callID ? gen : max(gen, callLifecycleSnapshot.generation + 1)
            _ = applyCallLifecycle(CallLifecycleEvent(
                callID: event.callID, callUUID: callUUID, generation: incomingGen,
                state: .ringing, source: .relay, timestamp: now,
                traceID: "remote-incoming", failure: nil
            ))
            presentManagedCallAfterForegroundTransition()
            notifyObjectWillChangeOnMain()
            return
        }

        if normalizedState == "dialing" || normalizedState == "connecting" {
            let dir = remoteRelay.activeCallDirection ?? event.direction
            let provisionalID = (callLifecycleSnapshot.callID?.hasPrefix("pending-remote") == true)
                ? callLifecycleSnapshot.callID : nil
            if provisionalID == nil {
                retireStaleRemoteLifecycleIfNeeded(beforeNewCallID: event.callID, at: now)
            }
            let callUUID = (provisionalID != nil ? callLifecycleSnapshot.callUUID : nil)
                ?? remoteRelayCallUUID ?? callKit.currentSystemCallUUID ?? UUID()
            remoteRelayCallUUID = callUUID
            let record = CallRecord(
                id: event.callID,
                index: 0,
                direction: dir,
                state: "dialing",
                number: displayNum.isEmpty ? nil : displayNum,
                startedAt: remoteCall?.startedAt ?? now,
                updatedAt: now,
                endedAt: nil,
                missed: false,
                sourceAgentID: agentID,
                slotIndex: slotIdx
            )
            currentCallTransport = .cloud
            remoteRelay.beginCall(callID: event.callID, direction: dir, number: displayNum, state: "dialing")
            let dialGen = provisionalID != nil ? callLifecycleSnapshot.generation : max(gen, callLifecycleSnapshot.generation + 1)
            _ = applyCallLifecycle(CallLifecycleEvent(
                callID: event.callID, callUUID: callUUID, generation: dialGen,
                state: .connecting, source: .relay, timestamp: now,
                traceID: "remote-dialing", failure: nil
            ), replacingProvisionalCallID: provisionalID)
            pendingOutgoingCall = record
            remoteCall = record
            callPresentationSurface = .app
            callKit.synchronize(call: record, previous: nil, callerName: contacts.displayName(for: record.number), preferredUUID: callUUID)
            notifyObjectWillChangeOnMain()
            // Wait for STATE_ACTIVE before opening full-duplex MODE_CALL_REDIRECT PCM on Android
            // (opening full-duplex PSTN redirection during dialing stalls MediaTek Android 15 HALs).
            return
        }

        if normalizedState == "active" {
            let dir = remoteRelay.activeCallDirection ?? event.direction
            let provisionalID = (callLifecycleSnapshot.callID?.hasPrefix("pending-remote") == true)
                ? callLifecycleSnapshot.callID : nil
            let callUUID = (provisionalID != nil ? callLifecycleSnapshot.callUUID : nil)
                ?? remoteRelayCallUUID ?? callKit.currentSystemCallUUID ?? UUID()
            remoteRelayCallUUID = callUUID
            let record = CallRecord(
                id: event.callID,
                index: 0,
                direction: dir,
                state: "active",
                number: displayNum.isEmpty ? nil : displayNum,
                startedAt: remoteCall?.startedAt ?? now,
                updatedAt: now,
                endedAt: nil,
                missed: false,
                connectedAt: remoteCall?.connectedAt ?? now,
                sourceAgentID: agentID,
                slotIndex: slotIdx
            )
            currentCallTransport = .cloud
            remoteRelay.updateCallState(callID: event.callID, state: "active", number: displayNum)
            let activeGen = (provisionalID != nil || callLifecycleSnapshot.callID == event.callID)
                ? callLifecycleSnapshot.generation : max(gen, callLifecycleSnapshot.generation + 1)
            _ = applyCallLifecycle(CallLifecycleEvent(
                callID: event.callID, callUUID: callUUID, generation: activeGen,
                state: .active, source: .relay, timestamp: now,
                traceID: "remote-active", failure: nil
            ), replacingProvisionalCallID: provisionalID)
            pendingOutgoingCall = nil
            remoteCall = record
            callPresentationSurface = .app
            audio.stopCallTone(deactivateSession: false)
            if dir == "outgoing" {
                callKit.reportCurrentOutgoingConnected()
            }
            notifyObjectWillChangeOnMain()
            backgroundStandby.suspendForCall()
            Task {
                // Force start_media on `active` so an earlier `dialing` PCM attempt that stalled
                // before STATE_ACTIVE never leaves Android's microphone live and iPhone silent!
                await remoteRelay.ensureRemoteAudioStarted(
                    managedByCallKit: callKit.managesCurrentCall,
                    callKitAudioActive: callKit.audioSessionIsActive,
                    forceMediaStart: true
                )
            }
        }
    }

    private func retireStaleRemoteLifecycleIfNeeded(beforeNewCallID newID: String, at now: Date) {
        let snap = callLifecycleSnapshot
        guard snap.source == .relay,
              snap.state.representsCall,
              let oldID = snap.callID, oldID != newID,
              let oldUUID = snap.callUUID else { return }
        _ = applyCallLifecycle(CallLifecycleEvent(
            callID: oldID, callUUID: oldUUID, generation: max(1, snap.generation),
            state: .ended, source: .relay, timestamp: now,
            traceID: "remote-stale-cleanup", failure: nil
        ))
    }

    private func activeOrRecoveringBluetoothCentral(for agentID: String) -> VoBLECentralController? {
        // Respect explicit Remote-Only preference when Remote Server is online.
        if prefersRemoteRelay { return nil }
        if let ready = vobleHub.session(for: agentID),
           ready.state == .ready, ready.authenticatedIdentity == agentID {
            return ready
        }
        // CRITICAL: When Bluetooth is disconnected/recovering while Remote Server is ALREADY
        // connected and ready, NEVER return the disconnected BLE central (which would fail
        // with "Bluetooth disconnected" instead of routing seamlessly over Remote Server!).
        if remoteRelay.isReadyForCommands {
            return nil
        }
        guard !BridgeUserConnection.paused else { return nil }
        if let retained = vobleHub.retainedBundle(for: agentID)?.central,
           retained.state != .stopped, retained.state != .bluetoothUnavailable {
            return retained
        }
        return nil
    }

    private func preferredAndroidDeviceInfo(for agentID: String?) -> AndroidAgentMetadata? {
        let remoteInfo = remoteRelay.deviceInformation
        let remoteMatches = remoteInfo != nil && (agentID == nil || remoteInfo?.agentID == agentID)
        if prefersRemoteRelay, remoteMatches {
            return remoteInfo
        }
        if let agentID, let liveBLE = vobleHub.session(for: agentID)?.deviceInformation {
            return liveBLE
        }
        if remoteRelay.isReadyForCommands, remoteMatches {
            return remoteInfo
        }
        if let agentID, let cachedBLE = vobleHub.retainedBundle(for: agentID)?.central.deviceInformation {
            return cachedBLE
        }
        return remoteMatches ? remoteInfo : nil
    }

    private var flightModeCentral: VoBLECentralController? {
        guard let id = currentAndroidAgent?.id else { return nil }
        return activeOrRecoveringBluetoothCentral(for: id)
    }

    var canChangeAndroidAirplaneMode: Bool {
        flightModeCentral != nil || remoteRelay.isReadyForCommands
    }

    var androidAirplaneMode: Bool? {
        preferredAndroidDeviceInfo(for: currentAndroidAgent?.id)?.airplaneMode
            ?? remoteRelay.deviceInformation?.airplaneMode
    }

    func canChangeAndroidHotspot(for agentID: String) -> Bool {
        if activeOrRecoveringBluetoothCentral(for: agentID) != nil {
            return true
        }
        if remoteRelay.isReadyForCommands {
            let remoteID = remoteRelay.deviceInformation?.agentID
            return remoteID == nil || remoteID == agentID
        }
        return false
    }

    func androidHotspotEnabled(for agentID: String) -> Bool? {
        preferredAndroidDeviceInfo(for: agentID)?.hotspotEnabled
    }

    func androidHotspotSSID(for agentID: String) -> String? {
        if let inMemory = cachedHotspotSSIDs[agentID]?.trimmingCharacters(in: .whitespacesAndNewlines),
           !inMemory.isEmpty {
            return inMemory
        }
        if let perAgent = UserDefaults.standard.string(forKey: "itamas.android_hotspot_ssid.\(agentID)")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !perAgent.isEmpty {
            return perAgent
        }
        if let legacy = UserDefaults.standard.string(forKey: "itamas.last_android_hotspot_ssid")?
            .trimmingCharacters(in: .whitespacesAndNewlines),
           !legacy.isEmpty {
            return legacy
        }
        return nil
    }

    private func cacheAndroidHotspotSSID(_ raw: String?, for agentID: String) {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return }
        if cachedHotspotSSIDs[agentID] != trimmed {
            cachedHotspotSSIDs[agentID] = trimmed
        }
        UserDefaults.standard.set(trimmed, forKey: "itamas.android_hotspot_ssid.\(agentID)")
        UserDefaults.standard.set(trimmed, forKey: "itamas.last_android_hotspot_ssid")
    }

    func refreshAndroidHotspotSSIDIfNeeded(agentID: String) async {
        guard androidHotspotEnabled(for: agentID) == true,
              androidHotspotSSID(for: agentID) == nil,
              canChangeAndroidHotspot(for: agentID),
              hotspotSSIDFetchInFlight.insert(agentID).inserted else { return }
        defer { hotspotSSIDFetchInFlight.remove(agentID) }
        if let config = try? await fetchAndroidHotspotConfig(agentID: agentID) {
            cacheAndroidHotspotSSID(config.ssid, for: agentID)
        }
    }

    func fetchAndroidHotspotConfig(agentID: String) async throws -> AndroidHotspotConfig {
        if let central = activeOrRecoveringBluetoothCentral(for: agentID) {
            do {
                let reply = try await central.androidNetworkCommand("hotspot_config_get", fields: [:])
                let config = try JSONDecoder().decode(AndroidHotspotConfig.self, from: Data(reply.utf8))
                cacheAndroidHotspotSSID(config.ssid, for: agentID)
                return config
            } catch {
                if !remoteRelay.isReadyForCommands { throw error }
            }
        }
        if remoteRelay.isReadyForCommands {
            let reply = try await remoteRelay.sendCommand("hotspot_config_get", timeout: 15)
            guard reply.ok else { throw RemoteRelayError.serverError(reply.detail) }
            let config = try JSONDecoder().decode(AndroidHotspotConfig.self, from: Data(reply.detail.utf8))
            cacheAndroidHotspotSSID(config.ssid, for: agentID)
            return config
        }
        throw NSError(domain: "AndroidNetwork", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: dashboardText(
                        "Connect via Bluetooth or Remote Server",
                        "از طریق بلوتوث یا سرور از راه دور متصل شوید"
                      )])
    }

    func saveAndroidHotspotConfig(_ config: AndroidHotspotConfig, agentID: String) async throws -> AndroidHotspotConfig {
        let encoded = try JSONEncoder().encode(config)
        guard let json = String(data: encoded, encoding: .utf8) else {
            throw VoBLECentralError.invalidResponse
        }
        if let central = activeOrRecoveringBluetoothCentral(for: agentID) {
            do {
                let reply = try await central.androidNetworkCommand("hotspot_config_set", fields: ["config": json])
                let saved = try JSONDecoder().decode(AndroidHotspotConfig.self, from: Data(reply.utf8))
                cacheAndroidHotspotSSID(saved.ssid.isEmpty ? config.ssid : saved.ssid, for: agentID)
                return saved
            } catch {
                if !remoteRelay.isReadyForCommands { throw error }
            }
        }
        if remoteRelay.isReadyForCommands {
            let reply = try await remoteRelay.sendCommand("hotspot_config_set", body: ["config": json], timeout: 15)
            guard reply.ok else { throw RemoteRelayError.serverError(reply.detail) }
            let saved = try JSONDecoder().decode(AndroidHotspotConfig.self, from: Data(reply.detail.utf8))
            cacheAndroidHotspotSSID(saved.ssid.isEmpty ? config.ssid : saved.ssid, for: agentID)
            return saved
        }
        throw NSError(domain: "AndroidNetwork", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: dashboardText(
                        "Connect via Bluetooth or Remote Server",
                        "از طریق بلوتوث یا سرور از راه دور متصل شوید"
                      )])
    }

    func androidWifiEnabled(for agentID: String) -> Bool? {
        preferredAndroidDeviceInfo(for: agentID)?.wifiEnabled
    }

    func androidWifiSSID(for agentID: String) -> String? {
        let raw = preferredAndroidDeviceInfo(for: agentID)?.wifiSSID
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    func changeAndroidWifi(_ enabled: Bool, agentID: String) async -> Bool {
        if let central = activeOrRecoveringBluetoothCentral(for: agentID) {
            do {
                let result = try await central.androidNetworkCommand("wifi_set", fields: ["enabled": enabled])
                guard result == "ok" else { return false }
                await central.refreshDeviceInformation(preserveCachedUntilResponse: true)
                objectWillChange.send()
                return true
            } catch {
                if !remoteRelay.isReadyForCommands {
                    errorMessage = error.localizedDescription
                    return false
                }
                // Seamless failover to Remote Server when BLE drops mid-command
            }
        }
        if remoteRelay.isReadyForCommands {
            do {
                let reply = try await remoteRelay.sendCommand("wifi_set", body: ["enabled": enabled], timeout: 15)
                guard reply.ok else { errorMessage = reply.detail; return false }
                await remoteRelay.refreshDeviceInformation()
                objectWillChange.send()
                return true
            } catch {
                errorMessage = error.localizedDescription
                return false
            }
        }
        errorMessage = dashboardText(
            "Connect via Bluetooth or Remote Server",
            "از طریق بلوتوث یا سرور از راه دور متصل شوید"
        )
        return false
    }

    func scanAndroidWifi(agentID: String) async throws -> AndroidWiFiScanResult {
        if let central = activeOrRecoveringBluetoothCentral(for: agentID) {
            do {
                let reply = try await central.androidNetworkCommand("wifi_scan", fields: [:])
                return try JSONDecoder().decode(AndroidWiFiScanResult.self, from: Data(reply.utf8))
            } catch {
                if !remoteRelay.isReadyForCommands { throw error }
            }
        }
        if remoteRelay.isReadyForCommands {
            let reply = try await remoteRelay.sendCommand("wifi_scan", body: [:], timeout: 22)
            guard reply.ok else { throw RemoteRelayError.serverError(reply.detail) }
            return try JSONDecoder().decode(AndroidWiFiScanResult.self, from: Data(reply.detail.utf8))
        }
        throw NSError(domain: "AndroidNetwork", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: dashboardText(
                        "Connect via Bluetooth or Remote Server",
                        "از طریق بلوتوث یا سرور از راه دور متصل شوید"
                      )])
    }

    func connectAndroidWifi(ssid: String, password: String, security: String, secured: Bool, networkID: Int, agentID: String) async throws -> String {
        let cfgObj: [String: Any] = [
            "ssid": ssid,
            "password": password,
            "security": security,
            "secured": secured,
            "network_id": networkID
        ]
        let cfgData = try JSONSerialization.data(withJSONObject: cfgObj)
        let cfgStr = String(data: cfgData, encoding: .utf8) ?? "{}"
        if let central = activeOrRecoveringBluetoothCentral(for: agentID) {
            do {
                let reply = try await central.androidNetworkCommand("wifi_connect", fields: ["config": cfgStr])
                await central.refreshDeviceInformation(preserveCachedUntilResponse: true)
                objectWillChange.send()
                return reply
            } catch {
                if !remoteRelay.isReadyForCommands { throw error }
            }
        }
        if remoteRelay.isReadyForCommands {
            let reply = try await remoteRelay.sendCommand("wifi_connect", body: ["config": cfgStr], timeout: 32)
            guard reply.ok else { throw RemoteRelayError.serverError(reply.detail) }
            await remoteRelay.refreshDeviceInformation()
            objectWillChange.send()
            return reply.detail
        }
        throw NSError(domain: "AndroidNetwork", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: dashboardText(
                        "Connect via Bluetooth or Remote Server",
                        "از طریق بلوتوث یا سرور از راه دور متصل شوید"
                      )])
    }

    func forgetAndroidWifi(networkID: Int, agentID: String) async throws {
        if let central = activeOrRecoveringBluetoothCentral(for: agentID) {
            do {
                _ = try await central.androidNetworkCommand("wifi_forget", fields: ["network_id": networkID])
                await central.refreshDeviceInformation(preserveCachedUntilResponse: true)
                objectWillChange.send()
                return
            } catch {
                if !remoteRelay.isReadyForCommands { throw error }
            }
        }
        if remoteRelay.isReadyForCommands {
            let reply = try await remoteRelay.sendCommand("wifi_forget", body: ["network_id": networkID], timeout: 15)
            guard reply.ok else { throw RemoteRelayError.serverError(reply.detail) }
            await remoteRelay.refreshDeviceInformation()
            objectWillChange.send()
            return
        }
        throw NSError(domain: "AndroidNetwork", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: dashboardText(
                        "Connect via Bluetooth or Remote Server",
                        "از طریق بلوتوث یا سرور از راه دور متصل شوید"
                      )])
    }


    func androidMobileDataEnabled(for agentID: String) -> Bool? {
        preferredAndroidDeviceInfo(for: agentID)?.mobileDataEnabled
    }

    func changeAndroidMobileData(_ enabled: Bool, agentID: String) async -> Bool {
        if let central = activeOrRecoveringBluetoothCentral(for: agentID) {
            do {
                let result = try await central.androidNetworkCommand("mobile_data_set", fields: ["enabled": enabled])
                guard result == "ok" else { return false }
                await central.refreshDeviceInformation(preserveCachedUntilResponse: true)
                syncMobileDataControlCenterState(explicitEnabled: enabled)
                objectWillChange.send()
                return true
            } catch {
                if !remoteRelay.isReadyForCommands {
                    errorMessage = error.localizedDescription
                    return false
                }
            }
        }
        if remoteRelay.isReadyForCommands {
            do {
                let reply = try await remoteRelay.sendCommand("mobile_data_set", body: ["enabled": enabled], timeout: 15)
                guard reply.ok else { errorMessage = reply.detail; return false }
                await remoteRelay.refreshDeviceInformation()
                syncMobileDataControlCenterState(explicitEnabled: enabled)
                objectWillChange.send()
                return true
            } catch {
                errorMessage = error.localizedDescription
                return false
            }
        }
        errorMessage = dashboardText(
            "Connect via Bluetooth or Remote Server",
            "از طریق بلوتوث یا سرور از راه دور متصل شوید"
        )
        return false
    }

    func changeAndroidHotspot(_ enabled: Bool, agentID: String) async -> Bool {
        let central = activeOrRecoveringBluetoothCentral(for: agentID)
        var usedBLE = central != nil
        guard usedBLE || remoteRelay.isReadyForCommands else {
            errorMessage = dashboardText(
                "Connect via Bluetooth or Remote Server",
                "از طریق بلوتوث یا سرور از راه دور متصل شوید"
            )
            return false
        }
        do {
            var result: String?
            if usedBLE, let central {
                do {
                    result = try await central.androidNetworkCommand("hotspot_set", fields: ["enabled": enabled])
                } catch {
                    if !remoteRelay.isReadyForCommands { throw error }
                    usedBLE = false
                }
            }
            if result == nil {
                let reply = try await remoteRelay.sendCommand("hotspot_set", body: ["enabled": enabled], timeout: 28)
                guard reply.ok else { errorMessage = reply.detail; return false }
                result = reply.detail
            }
            let trimmed = (result ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            var parsedSSID: String?
            var parsedPassword: String?
            var confirmedState: Bool?

            if trimmed == "ok" {
                confirmedState = enabled
            } else if let data = trimmed.data(using: .utf8),
                      let payload = try? JSONDecoder().decode(AndroidHotspotCommandResult.self, from: data) {
                confirmedState = payload.enabled
                parsedSSID = payload.ssid?.trimmingCharacters(in: .whitespacesAndNewlines)
                parsedPassword = payload.password
            } else {
                return false
            }

            if let ssid = parsedSSID, !ssid.isEmpty {
                cacheAndroidHotspotSSID(ssid, for: agentID)
            }
            if enabled, let ssid = parsedSSID, !ssid.isEmpty {
                // Auto-join via NEHotspotConfigurationManager is best-effort: sideloaded /
                // free-account builds without the HotspotConfiguration entitlement return
                // NEHotspotConfigurationErrorInternal ("internal error."), which must not
                // fail the already-succeeded Android hotspot toggle.
                try? await applyHotspotConfiguration(ssid: ssid, password: parsedPassword)
            } else if !enabled,
                      let lastSSID = UserDefaults.standard.string(forKey: "itamas.last_android_hotspot_ssid"),
                      !lastSSID.isEmpty {
                NEHotspotConfigurationManager.shared.removeConfiguration(forSSID: lastSSID)
            }

            if usedBLE, let central {
                await central.refreshDeviceInformation(preserveCachedUntilResponse: true)
                let ok = central.deviceInformation?.hotspotEnabled == enabled || confirmedState == enabled
                if ok { syncHotspotControlCenterState(explicit: enabled) }
                objectWillChange.send()
                return ok
            } else {
                await remoteRelay.refreshDeviceInformation()
                let ok = remoteRelay.deviceInformation?.hotspotEnabled == enabled || confirmedState == enabled
                if ok { syncHotspotControlCenterState(explicit: enabled) }
                objectWillChange.send()
                return ok
            }
        } catch {
            errorMessage = error.localizedDescription
            return false
        }
    }

    private func applyHotspotConfiguration(ssid: String, password: String?) async throws {
        let config: NEHotspotConfiguration
        if let password, !password.isEmpty {
            config = NEHotspotConfiguration(ssid: ssid, passphrase: password, isWEP: false)
        } else {
            config = NEHotspotConfiguration(ssid: ssid)
        }
        config.joinOnce = false
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            NEHotspotConfigurationManager.shared.apply(config) { error in
                if let error {
                    let nsError = error as NSError
                    // NEHotspotConfigurationErrorAlreadyAssociated (code 13) means iPhone is already connected
                    if nsError.domain == NEHotspotConfigurationErrorDomain && nsError.code == 13 {
                        continuation.resume()
                    } else {
                        continuation.resume(throwing: error)
                    }
                } else {
                    continuation.resume()
                }
            }
        }
    }

    func androidNetworkCommand(_ command: String, slot: AndroidSIMSlot, value: String) async throws -> String {
        guard let sub = slot.subID, sub >= 0 else {
            throw NSError(domain: "AndroidNetwork", code: 1,
                          userInfo: [NSLocalizedDescriptionKey: "SIM subscription unavailable"])
        }
        let field = command == "network_set" ? "mode" : "value"
        if let agent = currentAndroidAgent,
           let central = activeOrRecoveringBluetoothCentral(for: agent.id) {
            do {
                let result = try await central.androidNetworkCommand(command,
                    fields: ["subscription": sub, field: value])
                if !(command == "apn" && value == ":list") {
                    await central.refreshDeviceInformation(preserveCachedUntilResponse: true)
                }
                return result
            } catch {
                if !remoteRelay.isReadyForCommands { throw error }
                // Fall through seamlessly to Remote Server below
            }
        }
        if remoteRelay.isReadyForCommands {
            let reply = try await remoteRelay.sendCommand(command, body: ["subscription": sub, field: value], timeout: 28)
            guard reply.ok else {
                throw RemoteRelayError.serverError(reply.detail.isEmpty ? reply.code : reply.detail)
            }
            if !(command == "apn" && value == ":list") {
                await remoteRelay.refreshDeviceInformation()
            }
            return reply.detail
        }
        throw NSError(domain: "AndroidNetwork", code: 1,
                      userInfo: [NSLocalizedDescriptionKey: "Connect the Android phone via Bluetooth or Remote Server"])
    }

    var androidKeepScreenOffInCalls: Bool {
        preferredAndroidDeviceInfo(for: currentAndroidAgent?.id)?.keepScreenOffInCalls ?? false
    }

    var canToggleAndroidKeepScreenOffInCalls: Bool {
        flightModeCentral?.state == .ready || remoteRelay.isReadyForCommands
    }

    func setAndroidKeepScreenOffInCalls(_ enabled: Bool) async -> Bool {
        if let central = flightModeCentral, central.state == .ready {
            do {
                try await central.updateAndroidRecord("keep_screen_off_set", fields: ["enabled": enabled])
                await central.refreshDeviceInformation(preserveCachedUntilResponse: true)
                objectWillChange.send()
                return true
            } catch {
                if !remoteRelay.isReadyForCommands {
                    errorMessage = error.localizedDescription
                    return false
                }
            }
        }
        if remoteRelay.isReadyForCommands {
            do {
                let reply = try await remoteRelay.sendCommand("keep_screen_off_set", body: ["enabled": enabled], timeout: 15)
                guard reply.ok else { errorMessage = reply.detail; return false }
                await remoteRelay.refreshDeviceInformation()
                objectWillChange.send()
                return true
            } catch {
                errorMessage = error.localizedDescription
                return false
            }
        }
        return false
    }

    func changeAndroidAirplaneMode(_ enabled: Bool) async -> Bool {
        if let central = flightModeCentral {
            let identity = central.authenticatedIdentity ?? central.recoverableIdentity ?? currentAndroidAgent?.id
            do {
                try await central.updateAndroidRecord("airplane_set", fields: ["enabled": enabled])
                for attempt in 0..<6 {
                    if central.state != .ready || central.authenticatedIdentity != identity { break }
                    if attempt > 0 { try? await Task.sleep(for: .milliseconds(360)) }
                    await central.refreshDeviceInformation(preserveCachedUntilResponse: true)
                    if central.deviceInformation?.airplaneMode == enabled {
                        syncAirplaneControlCenterState(explicit: enabled)
                        objectWillChange.send()
                        return true
                    }
                }
                // Android acknowledged `airplane_set`; keep the confirmed state even if radio telemetry lags slightly.
                syncAirplaneControlCenterState(explicit: enabled)
                objectWillChange.send()
                return true
            } catch {
                if !remoteRelay.isReadyForCommands {
                    errorMessage = error.localizedDescription
                    return false
                }
            }
        }
        if remoteRelay.isReadyForCommands {
            do {
                let reply = try await remoteRelay.sendCommand("airplane_set", body: ["enabled": enabled], timeout: 15)
                guard reply.ok else { errorMessage = reply.detail; return false }
                await remoteRelay.refreshDeviceInformation()
                syncAirplaneControlCenterState(explicit: enabled)
                objectWillChange.send()
                return true
            } catch {
                errorMessage = error.localizedDescription
                return false
            }
        }
        return false
    }

    func selectDataSIM(_ slot: AndroidSIMSlot, agentID: String) async {
        guard let subscription = slot.subID else { return }
        if let central = activeOrRecoveringBluetoothCentral(for: agentID) {
            do {
                try await central.updateAndroidRecord("data_sim", fields: ["subscription": subscription])
                await central.refreshDeviceInformation(preserveCachedUntilResponse: true)
                syncMobileDataControlCenterState(explicitSubID: subscription)
                objectWillChange.send()
                return
            } catch {
                if !remoteRelay.isReadyForCommands {
                    errorMessage = error.localizedDescription
                    return
                }
            }
        }
        if remoteRelay.isReadyForCommands {
            do {
                let reply = try await remoteRelay.sendCommand("data_sim", body: ["subscription": subscription], timeout: 15)
                if !reply.ok { errorMessage = reply.detail }
                await remoteRelay.refreshDeviceInformation()
                if reply.ok { syncMobileDataControlCenterState(explicitSubID: subscription) }
                objectWillChange.send()
            } catch { errorMessage = error.localizedDescription }
            return
        }
        errorMessage = dashboardText(
            "Connect via Bluetooth or Remote Server",
            "از طریق بلوتوث یا سرور از راه دور متصل شوید"
        )
    }

    private func queueSeen(_ ids: [String]) {
        pendingSeen.formUnion(ids)
        UserDefaults.standard.set(Array(pendingSeen), forKey: "itamas.pending-seen")
        Task { await flushSeen() }
    }

    private func flushSeen() async {
        guard !sendingSeen, !pendingSeen.isEmpty else { return }
        sendingSeen = true
        defer { sendingSeen = false }
        var attempted = Set<String>()
        while let key = pendingSeen.subtracting(attempted).first {
            attempted.insert(key)
            let agent: String?
            let fields: [String: Any]
            if key.hasPrefix("sms:"), let message = messages.first(where: { "sms:" + $0.id == key }) {
                agent = message.sourceAgentID
                fields = ["sms": true, "number": message.sender, "text": message.content,
                          "time": Int64(message.timestamp.timeIntervalSince1970 * 1000)]
            } else if let call = callHistory.first(where: { "call:" + $0.id == key }) {
                agent = call.sourceAgentID
                fields = ["sms": false, "number": call.number ?? "", "time": Int64(call.startedAt.timeIntervalSince1970 * 1000)]
            } else {
                pendingSeen.remove(key)
                UserDefaults.standard.set(Array(pendingSeen), forKey: "itamas.pending-seen")
                continue
            }
            guard let agent, let central = vobleHub.sessions.values.first(where: {
                $0.central.state == .ready && $0.central.authenticatedIdentity == agent
            })?.central else { continue }
            do {
                try await central.updateAndroidRecord("record_seen", fields: fields)
                pendingSeen.remove(key)
                UserDefaults.standard.set(Array(pendingSeen), forKey: "itamas.pending-seen")
            } catch {
                // If Android explicitly rejected `record_seen` (non-default SMS app / no matching row),
                // drop the key instead of flooding the BLE control queue with 20+ retries every foreground!
                let nsErr = error as NSError
                if nsErr.domain == "Android" {
                    pendingSeen.remove(key)
                    UserDefaults.standard.set(Array(pendingSeen), forKey: "itamas.pending-seen")
                }
                continue
            }
        }
    }

    func markMessagesRead(_ records: [SMSMessage]) {
        let incoming = records.filter { !$0.isOutgoing }
        guard !incoming.isEmpty else { return }
        let storeUnread = historyStore.unreadMessageIDs(in: incoming)
        let changed = incoming.filter {
            unreadMessageIDs.contains($0.id)
                || allUnreadMessageIDs.contains($0.id)
                || storeUnread.contains($0.id)
        }
        guard !changed.isEmpty else { return }
        guard historyStore.markMessagesRead(changed) else {
            refreshHistoryAttention()
            return
        }
        queueSeen(changed.filter { $0.sourceAgentID != nil }.map { "sms:" + $0.id })
        refreshHistoryAttention()
        publishWidgetSnapshot()
        scheduleIslandAttentionRefresh()
    }

    func markMessagesUnread(_ records: [SMSMessage]) {
        guard records.contains(where: { !$0.isOutgoing }),
              historyStore.markMessagesUnread(records) else { return }
        refreshHistoryAttention()
        publishWidgetSnapshot()
        scheduleIslandAttentionRefresh()
    }

    func markMissedCallsSeen(_ records: [CallRecord]? = nil) {
        let targets = records ?? callHistory
        let changed = targets.filter { unseenMissedCallIDs.contains($0.id) }
        guard !changed.isEmpty,
              historyStore.markMissedCallsSeen(targets) else { return }
        queueSeen(changed.filter { $0.sourceAgentID != nil }.map { "call:" + $0.id })
        refreshHistoryAttention()
        publishWidgetSnapshot()
        scheduleIslandAttentionRefresh()
    }

    /// Widgets observe the app's verified state; they never open their own
    /// Coalesces rapid burst calls (BLE connect + metrics + SMS) without delaying data refresh.
    private func publishWidgetSnapshot() {
        guard hasStarted else { return }
        guard widgetSnapshotTask == nil else { return }
        widgetSnapshotTask = Task { @MainActor [weak self] in
            // Coalesce widget history scans only. Live Activity and transports run independently.
            let delay = self?.appIsActive == false ? 3000 : 160
            try? await Task.sleep(for: .milliseconds(delay), tolerance: .milliseconds(delay / 10))
            guard let self, !Task.isCancelled else { return }
            self.widgetSnapshotTask = nil
            self.publishWidgetSnapshotNow()
        }
    }

    /// socket or Relay session. System timeline expiry handles suspended apps.
    private func publishWidgetSnapshotNow() {
        guard hasStarted else { return }
        let now = Date()
        let agents = pairedAndroidAgents.sorted { a, b in
            if a.isCurrent != b.isCurrent { return a.isCurrent }
            return a.deviceName.localizedStandardCompare(b.deviceName) == .orderedAscending
        }
        var unreadCounts: [String: Int] = [:]
        var missedCounts: [String: Int] = [:]
        if !unreadMessageIDs.isEmpty {
            for message in messages where unreadMessageIDs.contains(message.id) {
                if let id = message.sourceAgentID { unreadCounts[id, default: 0] += 1 }
            }
        }
        if !unseenMissedCallIDs.isEmpty {
            for call in callHistory where unseenMissedCallIDs.contains(call.id) {
                if let id = call.sourceAgentID { missedCounts[id, default: 0] += 1 }
            }
        }
        let devices = agents.prefix(12).map { agent -> iTamasWidgetSnapshot.Device in
            let local = agent.vowlanOnline || agent.bluetoothOnline
            let reachable = local || agent.cloudOnline
            let observed: Date?
            if agent.vowlanOnline { observed = localDevices.lastObservation(for: agent.id) ?? now }
            else if agent.bluetoothOnline { observed = now }
            else if agent.cloudOnline { observed = lastCloudStatusReceivedAt == .distantPast ? nil : lastCloudStatusReceivedAt }
            else { observed = nil }
            return .init(id: agent.id, name: agent.deviceName,
                         transport: agent.vowlanOnline ? "VoWLAN" : agent.bluetoothOnline ? "VoBLE" : agent.cloudOnline ? "Cloud" : "",
                         recentlyReachable: reachable, observedAt: observed,
                         battery: androidBattery(for: agent.id, at: now),
                         unreadMessages: unreadCounts[agent.id, default: 0],
                         unseenMissedCalls: missedCounts[agent.id, default: 0])
        }
        let completedCalls = callHistory.filter { $0.endedAt != nil }
        let calls = devices.flatMap { device in
            iTamasWidgetSnapshot.recentRecords(completedCalls, for: device.id,
                agent: \.sourceAgentID, date: \.startedAt).map { call in
                iTamasWidgetSnapshot.RecentCall(id: call.id, agentID: call.sourceAgentID,
                    maskedNumber: iTamasWidgetSnapshot.mask(call.number), date: call.startedAt,
                    incoming: call.direction == "incoming", missed: call.missed,
                    unseen: unseenMissedCallIDs.contains(call.id))
            }
        }
        let recentMessages = devices.flatMap { device in
            iTamasWidgetSnapshot.recentRecords(messages, for: device.id,
                agent: \.sourceAgentID, date: \.timestamp).map { message in
                // Legacy IDs may contain sender/body; export only the bounded preview.
                iTamasWidgetSnapshot.RecentMessage(agentID: message.sourceAgentID,
                    date: message.timestamp, incoming: !message.isOutgoing,
                    contentPreview: iTamasWidgetSnapshot.messagePreview(message.content),
                    unread: unreadMessageIDs.contains(message.id))
            }
        }
        let mode = ConnectionModePreference.selected()
        let nextMode = WidgetConnectionModeCycle.next(after: mode, pureLocal: widgetPureLocalEnabled)
        let currentID = agents.first(where: \.isCurrent)?.id ?? boundAgentID ?? agents.first?.id ?? ""
        let nextID = agents.count > 1 ? AndroidAgentCycle.nextID(in: agents, currentID: currentID) : nil
        let controls = iTamasWidgetSnapshot.Controls(mode: mode.rawValue, modeTitle: mode.title,
            nextMode: nextMode.rawValue, nextModeTitle: nextMode.title, currentAgentID: currentID,
            nextAgentID: nextID, nextAgentName: agents.first(where: { $0.id == nextID })?.deviceName,
            blockedByCall: widgetSwitchBlocked)
        let snapshot = iTamasWidgetSnapshot(generatedAt: now, devices: devices, calls: calls,
                                           messages: recentMessages, controls: controls)
        let stateChanged = lastWidgetSnapshot?.devices.map { "\($0.id)|\($0.name)|\($0.transport)|\($0.recentlyReachable)" }
            != devices.map { "\($0.id)|\($0.name)|\($0.transport)|\($0.recentlyReachable)" }
            || lastWidgetSnapshot?.calls != calls
            || lastWidgetSnapshot?.messages != recentMessages
            || lastWidgetSnapshot?.controls != controls
            || lastWidgetSnapshot?.devices.map { [$0.battery?.percent ?? -1, $0.battery?.charging == true ? 1 : 0] }
                != devices.map { [$0.battery?.percent ?? -1, $0.battery?.charging == true ? 1 : 0] }
            || lastWidgetSnapshot?.devices.map { [$0.unreadMessages ?? 0, $0.unseenMissedCalls ?? 0] }
                != devices.map { [$0.unreadMessages ?? 0, $0.unseenMissedCalls ?? 0] }
        syncControlValues()
        if !appIsActive {
            let linkOrCountChanged = lastWidgetSnapshot?.devices.map { "\($0.id)|\($0.transport)|\($0.recentlyReachable)|\($0.unreadMessages ?? 0)|\($0.unseenMissedCalls ?? 0)" }
                != devices.map { "\($0.id)|\($0.transport)|\($0.recentlyReachable)|\($0.unreadMessages ?? 0)|\($0.unseenMissedCalls ?? 0)" }
            guard linkOrCountChanged || (stateChanged && now.timeIntervalSince(lastWidgetReloadAt) >= 15) else { return }
        } else {
            guard stateChanged || now.timeIntervalSince(lastWidgetReloadAt) >= 60 else { return }
        }
        lastWidgetSnapshot = snapshot
        lastWidgetReloadAt = now
        let deviceCount = devices.count
        let batteryCount = devices.filter { $0.battery != nil }.count
        let selectedPercent = devices.first?.battery?.percent ?? -1
        Task.detached(priority: .utility) {
            let saved = iTamasWidgetStore().save(snapshot)
            guard saved else { return }
            await AgentVerboseTraceRecorder.shared.recordEvent(source: "APP", category: "widget", phase: "battery_snapshot",
                title: "Small Component Power Snapshot", fields: [
                    "devices": String(deviceCount),
                    "battery_count": String(batteryCount),
                    "selected_percent": String(selectedPercent)])
            WidgetCenter.shared.reloadTimelines(ofKind: iTamasWidgetSnapshot.kind)
        }
    }

    // Called after BLE/relay metadata is committed. Never wait for history
    // scans or the background widget debounce to publish a control change.
    private func syncControlValues(force: Bool = false, verify: Bool = false) {
        let id = currentAndroidAgent?.id ?? boundAgentID ?? pairedAndroidAgents.first?.id
        if id != controlAgentID || force {
            if id != controlAgentID { lastKnownMobileData = nil }
            controlAgentID = id
            lastSyncedAirplaneCC = nil
            lastSyncedHotspotCC = nil
            lastSyncedMobileDataSignature = nil
        }
        if verify && Date().timeIntervalSince(lastControlRepair) >= 15 {
            // notifyd can lose the shared register when the processes are restarted.
            // Re-publish missing bits on a real device update, without polling.
            let shared = iTamasDarwinStateBridge.read()
            if !shared.valid { lastControlRepair = Date() }
            if !shared.airplaneKnown || shared.airplane != lastSyncedAirplaneCC {
                lastSyncedAirplaneCC = nil
            }
            if !shared.hotspotKnown || shared.hotspot != lastSyncedHotspotCC {
                lastSyncedHotspotCC = nil
            }
            if !shared.mobileDataKnown || shared.mobileData != lastKnownMobileData {
                lastSyncedMobileDataSignature = nil
            }
        }
        syncAirplaneControlCenterState()
        syncMobileDataControlCenterState()
        syncHotspotControlCenterState()
    }

    @available(iOS 18.0, *)
    private func reloadControl(_ kind: String) {
        ControlCenter.shared.reloadControls(ofKind: kind)
        pendingControlKinds.insert(kind)
        guard controlRecheck == nil else { return }
        controlRecheck = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(850))
            guard let self else { return }
            // Re-read the same source as the UI after the intent has finished.
            // Keep the task set during reconciliation to avoid a reload loop.
            self.syncControlValues(verify: true)
            let kinds = self.pendingControlKinds
            self.pendingControlKinds.removeAll()
            self.controlRecheck = nil
            for key in kinds { ControlCenter.shared.reloadControls(ofKind: key) }
        }
    }

    private func syncHotspotControlCenterState(explicit: Bool? = nil) {
        let now = Date()
        let agentID = currentAndroidAgent?.id ?? boundAgentID ?? pairedAndroidAgents.first?.id
        let observed = agentID.flatMap { androidHotspotEnabled(for: $0) }
        guard let current = observed ?? explicit else { return }
        guard explicit != nil || lastSyncedHotspotCC != current else { return }
        lastSyncedHotspotCC = current
        let nextState = iTamasHotspotControlState(enabled: current, updatedAt: now)
        // Update atomic Darwin state & store synchronously BEFORE intent completion so
        // iOS Control Center currentValue() immediately reads the confirmed ON/OFF state.
        let store = iTamasHotspotControlStore()
        if !store.save(nextState) && store.fileURL != nil { lastSyncedHotspotCC = nil }
        iTamasDarwinStateBridge.update {
            $0.hotspot = current
            $0.hotspotKnown = true
        }
        iTamasDarwinStateBridge.publishState(feature: "hotspot", enabled: current)
        if #available(iOS 18.0, *) {
            reloadControl(iTamasHotspotControlState.kind)
        }
    }

    private func syncMobileDataControlCenterState(explicitEnabled: Bool? = nil, explicitSubID: Int? = nil) {
        let now = Date()
        let agentID = currentAndroidAgent?.id ?? boundAgentID ?? pairedAndroidAgents.first?.id
        guard let agentID, !agentID.isEmpty else { return }
        let slots = radioSlots(for: agentID).sorted { ($0.slotIndex ?? 99) < ($1.slotIndex ?? 99) }
        let observed = androidMobileDataEnabled(for: agentID)
        // A SIM-only update is not evidence that mobile data has turned off.
        guard let resolvedEnabled = observed ?? explicitEnabled ?? lastKnownMobileData else { return }
        lastKnownMobileData = resolvedEnabled
        let options: [iTamasMobileDataControlState.SIMOption] = slots.compactMap { slot in
            guard let sub = slot.subID, sub >= 0 else { return nil }
            let idx = slot.slotIndex ?? 0
            let customOrLabel = SIMCustomNameStore.displayName(for: slot)
            let isDefault = explicitSubID != nil ? (sub == explicitSubID) : (slot.defaultData == true)
            return iTamasMobileDataControlState.SIMOption(
                id: String(sub),
                subID: sub,
                slotIndex: idx,
                label: customOrLabel,
                carrier: slot.carrierName ?? "",
                networkMode: SIMPreferredNetworkStore.resolvedNetworkMode(for: slot),
                isDefaultData: isDefault
            )
        }
        let activeSIM = options.first(where: \.isDefaultData) ?? options.first
        let next = iTamasMobileDataControlState(
            enabled: resolvedEnabled,
            activeSubID: explicitSubID ?? activeSIM?.subID,
            activeSIMLabel: activeSIM?.label ?? "",
            activeNetworkMode: activeSIM?.networkMode ?? "",
            sims: options,
            updatedAt: now
        )
        let signature = next.visualSignature
        guard explicitEnabled != nil || explicitSubID != nil || lastSyncedMobileDataSignature != signature else { return }
        lastSyncedMobileDataSignature = signature
        let simSlotNum = (activeSIM?.slotIndex ?? -1) + 1
        let netCode = iTamasDarwinStateBridge.Snapshot.encodeNetworkMode(next.activeNetworkMode)
        let store = iTamasMobileDataControlStore()
        if !store.save(next) && store.fileURL != nil { lastSyncedMobileDataSignature = nil }
        iTamasDarwinStateBridge.update { snap in
            snap.mobileData = next.enabled
            snap.mobileDataKnown = true
            snap.dataSimSlot = simSlotNum
            snap.networkCode = netCode
        }
        iTamasDarwinStateBridge.publishState(feature: "mobile_data", enabled: next.enabled)
        if #available(iOS 18.0, *) {
            reloadControl(iTamasMobileDataControlState.kind)
            reloadControl(iTamasMobileDataControlState.simSwitchKind)
        }
    }

    private func syncAirplaneControlCenterState(explicit: Bool? = nil) {
        let now = Date()
        let observed = androidAirplaneMode
        guard let current = observed ?? explicit else { return }
        guard explicit != nil || lastSyncedAirplaneCC != current else { return }
        lastSyncedAirplaneCC = current
        let nextState = iTamasAirplaneControlState(enabled: current, updatedAt: now)
        let store = iTamasAirplaneControlStore()
        if !store.save(nextState) && store.fileURL != nil { lastSyncedAirplaneCC = nil }
        iTamasDarwinStateBridge.update {
            $0.airplane = current
            $0.airplaneKnown = true
        }
        iTamasDarwinStateBridge.publishState(feature: "airplane", enabled: current)
        if #available(iOS 18.0, *) {
            reloadControl(iTamasAirplaneControlState.kind)
        }
    }

    private var widgetPureLocalEnabled: Bool {
        RelayEgressGate.shared.isBlocked || UserDefaults.standard.bool(forKey: RelayEgressGate.persistenceKey)
    }

    func androidBattery(for agentID: String, at now: Date = Date()) -> AndroidBatteryReading? {
        var samples = [localDevices.metadata(for: agentID)?.battery]
        var liveBluetoothReadings: [AndroidBatteryReading] = []
        for session in vobleHub.sessions.values where session.central.state == .ready
            && session.central.authenticatedIdentity == agentID {
            if let battery = session.central.deviceInformation?.battery {
                samples.append(battery)
                if (0...100).contains(battery.percent) {
                    liveBluetoothReadings.append(battery)
                }
            }
        }
        if !widgetPureLocalEnabled {
            samples.append(cloudStatusForPresentation?.agents.first(where: { $0.id == agentID })?.battery)
        }
        if remoteRelay.deviceInformation?.agentID == agentID,
           let relayBattery = remoteRelay.deviceInformation?.battery {
            samples.append(relayBattery)
            if remoteRelay.isReadyForCommands, (0...100).contains(relayBattery.percent) {
                liveBluetoothReadings.append(relayBattery)
            }
        }
        if let fresh = samples.compactMap({ $0 }).filter({ $0.isFresh(at: now) })
            .max(by: { $0.observedAtMS < $1.observedAtMS }) {
            return fresh
        }
        // Keep displaying the last valid battery percentage while the BLE link is actively
        // connected (.ready), even when Android Doze pauses periodic heartbeats > 5 minutes.
        return liveBluetoothReadings.max { $0.observedAtMS < $1.observedAtMS }
    }

    private var widgetSwitchBlocked: Bool {
        callKit.managesCurrentCall || callLifecycleSnapshot.state.representsCall || activeCall != nil || deviceCalls.active != nil
            || IPhoneCloudCallSession.shared.hasActiveCall || vobleCalls.currentIdentity != nil
            || deviceCallRouter.hasPendingTermination
    }

    private func processControlCenterDarwinNotification(name: String) async {
        if name == OTPBridge.event {
            reconcileAutoFillReads()
            return
        }
        if name == SMSNotificationReadBridge.darwinNotificationName {
            consumePendingNotificationReads()
            return
        }
        let directAction: (String, String)?
        switch name {
        case iTamasControlIPC.cmdAirplaneToggle: directAction = ("airplane", "toggle")
        case iTamasControlIPC.cmdAirplaneOn: directAction = ("airplane", "on")
        case iTamasControlIPC.cmdAirplaneOff: directAction = ("airplane", "off")
        case iTamasControlIPC.cmdMobileDataToggle: directAction = ("mobile_data", "toggle")
        case iTamasControlIPC.cmdMobileDataOn: directAction = ("mobile_data", "on")
        case iTamasControlIPC.cmdMobileDataOff: directAction = ("mobile_data", "off")
        case iTamasControlIPC.cmdDataSIMNext: directAction = ("data_sim", "next")
        case iTamasControlIPC.cmdHotspotToggle: directAction = ("hotspot", "toggle")
        case iTamasControlIPC.cmdHotspotOn: directAction = ("hotspot", "on")
        case iTamasControlIPC.cmdHotspotOff: directAction = ("hotspot", "off")
        default: directAction = nil
        }
        let pendingReq = iTamasControlIPC.consumePendingRequest()
        let action: String
        let expected: String
        let target: String
        if let pendingReq {
            action = pendingReq.action
            expected = pendingReq.expected
            target = pendingReq.target
        } else if let directAction {
            action = directAction.0
            expected = ""
            target = directAction.1
        } else {
            return
        }
        if !hasStarted { start(sceneIsActive: UIApplication.shared.applicationState == .active) }
        vobleHub.radio.extendBackgroundWake(seconds: 10.0)
        let ok = await performWidgetControl(action: action, expected: expected, target: target)
        iTamasDarwinStateBridge.writeAck(ok: ok)
        if let pendingReq {
            iTamasControlIPC.writeResponse(id: pendingReq.id, ok: ok)
        }
    }

    func performWidgetControl(action: String, expected: String, target: String) async -> Bool {
        guard hasStarted else { publishWidgetSnapshot(); return false }
        if (action == "mode" || action == "device") && widgetSwitchBlocked {
            publishWidgetSnapshot()
            return false
        }
        switch action {
        case "mode":
            let current = ConnectionModePreference.selected()
            // Reject stale snapshots/repeated taps instead of advancing twice.
            guard current.rawValue == expected,
                  let mode = iTamasConnectionMode(rawValue: target),
                  mode == WidgetConnectionModeCycle.next(after: current, pureLocal: widgetPureLocalEnabled)
            else { publishWidgetSnapshot(); return false }
            setConnectionMode(mode)
        case "device":
            let agents = pairedAndroidAgents
            let current = agents.first(where: \.isCurrent)?.id ?? boundAgentID ?? agents.first?.id ?? ""
            guard current == expected, agents.count > 1,
                  AndroidAgentCycle.nextID(in: agents, currentID: current) == target,
                  PairedAndroidDeviceStore.permits(target)
            else { publishWidgetSnapshot(); return false }
            bindAndroidAgent(target)
        case "airplane":
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "ios", category: "control_center", phase: "trigger",
                title: "Control Center action", fields: ["action": action, "target": target]
            )
            // Allow up to 5s for Bluetooth/Remote Server to finish connecting on a Control Center launch.
            if !canChangeAndroidAirplaneMode {
                for _ in 0..<25 {
                    guard !Task.isCancelled else { return false }
                    try? await Task.sleep(for: .milliseconds(200))
                    if canChangeAndroidAirplaneMode { break }
                }
            }
            guard canChangeAndroidAirplaneMode else {
                syncAirplaneControlCenterState()
                return false
            }
            let desired: Bool = (target == "toggle")
                ? !(androidAirplaneMode ?? false)
                : (target == "on" || target == "true" || target == "1")
            let ok = await changeAndroidAirplaneMode(desired)
            syncAirplaneControlCenterState(explicit: ok ? desired : androidAirplaneMode)
            if ok {
                publishWidgetSnapshot()
                await refreshLiveActivityIdle()
            }
            if #available(iOS 18.0, *) { ControlCenter.shared.reloadAllControls() }
            return ok
        case "mobile_data":
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "ios", category: "control_center", phase: "trigger",
                title: "Control Center action", fields: ["action": action, "target": target]
            )
            let requestedSubID = Int(expected)
            if !canChangeAndroidAirplaneMode {
                for _ in 0..<25 {
                    guard !Task.isCancelled else { return false }
                    try? await Task.sleep(for: .milliseconds(200))
                    if canChangeAndroidAirplaneMode { break }
                }
            }
            guard let agentID = currentAndroidAgent?.id ?? boundAgentID ?? pairedAndroidAgents.first?.id,
                  canChangeAndroidHotspot(for: agentID) else {
                syncMobileDataControlCenterState()
                return false
            }
            let desired: Bool = (target == "toggle")
                ? !(androidMobileDataEnabled(for: agentID) ?? false)
                : (target == "on" || target == "true" || target == "1")
            if desired, let requestedSubID {
                let slots = radioSlots(for: agentID)
                if let targetSlot = slots.first(where: { $0.subID == requestedSubID }),
                   targetSlot.defaultData != true {
                    await selectDataSIM(targetSlot, agentID: agentID)
                }
            }
            let ok = await changeAndroidMobileData(desired, agentID: agentID)
            syncMobileDataControlCenterState(
                explicitEnabled: ok ? desired : androidMobileDataEnabled(for: agentID),
                explicitSubID: (ok && desired) ? requestedSubID : nil
            )
            if ok {
                publishWidgetSnapshot()
                await refreshLiveActivityIdle()
            }
            if #available(iOS 18.0, *) { ControlCenter.shared.reloadAllControls() }
            return ok
        case "data_sim":
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "ios", category: "control_center", phase: "trigger",
                title: "Control Center action", fields: ["action": action, "target": target]
            )
            if !canChangeAndroidAirplaneMode {
                for _ in 0..<20 {
                    guard !Task.isCancelled else { return false }
                    try? await Task.sleep(for: .milliseconds(200))
                    if canChangeAndroidAirplaneMode { break }
                }
            }
            guard let agentID = currentAndroidAgent?.id ?? boundAgentID ?? pairedAndroidAgents.first?.id,
                  canChangeAndroidHotspot(for: agentID) else {
                syncMobileDataControlCenterState()
                return false
            }
            let slots = radioSlots(for: agentID)
                .filter { ($0.subID ?? -1) >= 0 }
                .sorted { ($0.slotIndex ?? 99) < ($1.slotIndex ?? 99) }
            guard !slots.isEmpty else { return false }
            let chosenSlot: AndroidSIMSlot
            if let explicitSub = Int(target), let matched = slots.first(where: { $0.subID == explicitSub }) {
                chosenSlot = matched
            } else if slots.count >= 2, let currentIdx = slots.firstIndex(where: { $0.defaultData == true }) {
                chosenSlot = slots[(currentIdx + 1) % slots.count]
            } else {
                chosenSlot = slots[0]
            }
            await selectDataSIM(chosenSlot, agentID: agentID)
            syncMobileDataControlCenterState(explicitSubID: chosenSlot.subID)
            publishWidgetSnapshot()
            await refreshLiveActivityIdle()
            if #available(iOS 18.0, *) { ControlCenter.shared.reloadAllControls() }
            return true
        case "hotspot":
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "ios", category: "control_center", phase: "trigger",
                title: "Control Center action", fields: ["action": action, "target": target]
            )
            if !canChangeAndroidAirplaneMode {
                for _ in 0..<25 {
                    guard !Task.isCancelled else { return false }
                    try? await Task.sleep(for: .milliseconds(200))
                    if canChangeAndroidAirplaneMode { break }
                }
            }
            guard let agentID = currentAndroidAgent?.id ?? boundAgentID ?? pairedAndroidAgents.first?.id,
                  canChangeAndroidHotspot(for: agentID) else {
                syncHotspotControlCenterState()
                return false
            }
            let desired: Bool = (target == "toggle")
                ? !(androidHotspotEnabled(for: agentID) ?? false)
                : (target == "on" || target == "true" || target == "1")
            let ok = await changeAndroidHotspot(desired, agentID: agentID)
            syncHotspotControlCenterState(explicit: ok ? desired : androidHotspotEnabled(for: agentID))
            if ok {
                publishWidgetSnapshot()
                await refreshLiveActivityIdle()
            }
            if #available(iOS 18.0, *) { ControlCenter.shared.reloadAllControls() }
            return ok
        case "find_phone":
            return await triggerFindAndroidPhone(stop: target == "stop")
        default: return false
        }
        publishWidgetSnapshot()
        await refreshLiveActivityIdle()
        return true
    }
}


extension AppModel {
    func beginAndroidHistoryTransfer(sms: Bool) {
        guard historyTransferKind == nil else { return }
        let kind = sms ? "sms" : "calls"
        historyTransferKind = kind
        historyTransferProgress = 0
        historyTransferStatus[kind] = nil
        historyTransferTask = Task { [weak self] in
            guard let self else { return }
            defer {
                self.historyTransferKind = nil
                self.historyTransferTask = nil
            }
            do {
                let resolvedCentral = self.currentAndroidAgent.flatMap { self.vobleHub.bundle(for: $0.id)?.central }
                    ?? self.vobleHub.sessions.values.first(where: {
                        $0.central.state == .ready && $0.central.authenticatedIdentity != nil
                    })?.central
                guard !self.callLifecycleSnapshot.state.representsCall,
                      let central = resolvedCentral,
                      central.state == .ready,
                      let agentID = central.authenticatedIdentity,
                      PairedAndroidDeviceStore.permits(agentID) else {
                    throw AndroidHistoryTransferError.localConnectionRequired
                }
                if sms {
                    let records: [SMSMessage] = try await self.downloadAndroidHistory(kind: kind, central: central)
                    try Task.checkCancellation()
                    guard PairedAndroidDeviceStore.permits(agentID) else { throw CancellationError() }
                    let scoped = records.map { row in
                        var copy = row
                        copy.sourceAgentID = agentID
                        copy.importedFromAndroid = true
                        return copy
                    }
                    self.historyTransferProgress = 0.99
                    guard let summary = self.historyStore.importMessagesWithSummary(scoped) else {
                        throw AndroidHistoryTransferError.saveFailed
                    }
                    self.messages = self.normalizedMessages(summary.messages)
                    let isPersian = PresentationLocalizer.selectedLanguage == "fa"
                    if summary.addedCount > 0 {
                        let base = isPersian
                            ? "پیامک‌ها بروزرسانی شد · \(summary.addedCount) پیامک جدید"
                            : "SMS updated · \(summary.addedCount) new"
                        if summary.duplicatesRemoved > 0 {
                            self.historyTransferStatus[kind] = base + (isPersian
                                ? " · \(summary.duplicatesRemoved) تکراری حذف شد"
                                : " · \(summary.duplicatesRemoved) duplicates cleaned")
                        } else {
                            self.historyTransferStatus[kind] = base
                        }
                    } else if summary.duplicatesRemoved > 0 {
                        self.historyTransferStatus[kind] = isPersian
                            ? "پیامک‌ها بروزرسانی شد · \(summary.duplicatesRemoved) پیامک تکراری حذف شد"
                            : "SMS updated · \(summary.duplicatesRemoved) duplicates cleaned"
                    } else if summary.updatedCount > 0 {
                        self.historyTransferStatus[kind] = isPersian
                            ? "پیامک‌ها بروزرسانی شد · بدون پیام تکراری"
                            : "SMS updated · No duplicates"
                    } else {
                        self.historyTransferStatus[kind] = isPersian
                            ? "پیامک‌ها به‌روز هستند · پیامک جدیدی نبود"
                            : "Up to date · No new SMS"
                    }
                } else {
                    let records: [CallRecord] = try await self.downloadAndroidHistory(kind: kind, central: central)
                    try Task.checkCancellation()
                    guard PairedAndroidDeviceStore.permits(agentID) else { throw CancellationError() }
                    let scoped = records.map { row in
                        var copy = row.scopedHistory(to: agentID)
                        copy.importedFromAndroid = true
                        return copy
                    }
                    self.historyTransferProgress = 0.99
                    guard let summary = self.historyStore.importCallHistoryWithSummary(
                        scoped, maxLiveRecords: self.maxCallHistoryCount
                    ) else {
                        throw AndroidHistoryTransferError.saveFailed
                    }
                    self.callHistory = self.normalizedCallHistory(summary.records)
                    let isPersian = PresentationLocalizer.selectedLanguage == "fa"
                    if summary.addedCount > 0 {
                        let base = isPersian
                            ? "تماس‌ها بروزرسانی شد · \(summary.addedCount) تماس جدید"
                            : "Calls updated · \(summary.addedCount) new"
                        if summary.duplicatesRemoved > 0 {
                            self.historyTransferStatus[kind] = base + (isPersian
                                ? " · \(summary.duplicatesRemoved) تکراری حذف شد"
                                : " · \(summary.duplicatesRemoved) duplicates cleaned")
                        } else {
                            self.historyTransferStatus[kind] = base
                        }
                    } else if summary.duplicatesRemoved > 0 {
                        self.historyTransferStatus[kind] = isPersian
                            ? "تماس‌ها بروزرسانی شد · \(summary.duplicatesRemoved) تماس تکراری حذف شد"
                            : "Calls updated · \(summary.duplicatesRemoved) duplicates cleaned"
                    } else if summary.updatedCount > 0 {
                        self.historyTransferStatus[kind] = isPersian
                            ? "تماس‌ها بروزرسانی شد · بدون تماس تکراری"
                            : "Calls updated · No duplicates"
                    } else {
                        self.historyTransferStatus[kind] = isPersian
                            ? "تماس‌ها به‌روز هستند · تماس جدیدی نبود"
                            : "Up to date · No new calls"
                    }
                }
                self.historyTransferProgress = 1
            } catch is CancellationError {
                self.historyTransferStatus[kind] = L10n.t("Transfer cancelled")
            } catch {
                self.historyTransferStatus[kind] = L10n.t(error.localizedDescription)
            }
        }
    }

    func cancelAndroidHistoryTransfer() { historyTransferTask?.cancel() }

    private struct AndroidHistoryManifest: Decodable {
        let token: String
        let total_bytes: Int
        let count: Int
    }
    private struct AndroidHistoryChunk: Decodable {
        let offset: Int
        let data: String
    }

    private func downloadAndroidHistory<Record: Decodable & Sendable>(
        kind: String, central: VoBLECentralController
    ) async throws -> [Record] {
        let manifestData = try await central.historyCommand("history_begin", fields: ["kind": kind])
        let manifest = try JSONDecoder().decode(AndroidHistoryManifest.self, from: manifestData)
        guard manifest.total_bytes >= 2, manifest.count >= 0, !manifest.token.isEmpty else {
            throw AndroidHistoryTransferError.invalidPage
        }
        if manifest.count == 0 {
            return []
        }
        defer {
            Task {
                _ = try? await central.historyCommand("history_end", fields: ["token": manifest.token])
            }
        }
        var payload = Data()
        while payload.count < manifest.total_bytes {
            try Task.checkCancellation()
            guard !callLifecycleSnapshot.state.representsCall else {
                throw AndroidHistoryTransferError.callInProgress
            }
            let response = try await central.historyCommand("history_chunk",
                fields: ["token": manifest.token, "offset": String(payload.count)])
            let chunk = try JSONDecoder().decode(AndroidHistoryChunk.self, from: response)
            guard chunk.offset == payload.count, let bytes = Data(base64Encoded: chunk.data),
                  !bytes.isEmpty, payload.count + bytes.count <= manifest.total_bytes else {
                throw AndroidHistoryTransferError.invalidPage
            }
            payload.append(bytes)
            historyTransferProgress = Double(payload.count) / Double(manifest.total_bytes) * 0.95
        }
        let records = try iTamasAPI.makeDecoder().decode([Record].self, from: payload)
        guard records.count == manifest.count else { throw AndroidHistoryTransferError.invalidPage }
        return records
    }

    func removeImportedAndroidHistory(sms: Bool) {
        guard historyTransferKind == nil else { return }
        let kind = sms ? "sms" : "calls"
        if sms {
            guard let remaining = historyStore.removeImportedMessages() else {
                historyTransferStatus[kind] = AndroidHistoryTransferError.saveFailed.localizedDescription
                return
            }
            messages = normalizedMessages(remaining)
        } else {
            let remaining = callHistory.filter { $0.importedFromAndroid != true }
            guard historyStore.saveCallHistory(remaining) else {
                historyTransferStatus[kind] = AndroidHistoryTransferError.saveFailed.localizedDescription
                return
            }
            callHistory = remaining
        }
        historyTransferStatus[kind] = L10n.t("Imported history deleted")
    }
}

private enum AndroidHistoryTransferError: LocalizedError {
    case localConnectionRequired, saveFailed, invalidPage, callInProgress
    var errorDescription: String? {
        switch self {
        case .localConnectionRequired:
            return L10n.t("Connect the paired Android phone over Bluetooth while no call is active.")
        case .callInProgress:
            return L10n.t("Transfer paused by a call. Start the transfer again after the call ends.")
        case .saveFailed:
            return L10n.t("Could not save history. Please try again.")
        case .invalidPage:
            return L10n.t("Invalid history response. Update Android iTamas and try again.")
        }
    }
}


private enum AndroidAlertCooldown {
    static var lastLowBatteryAlertAt: Date?
    static var lowBatteryAlertArmed = true
    static var lastFullBatteryAlertAt: Date?
    static var fullBatteryAlertArmed = true
    static var lastNoServiceAlertAt: Date?
    static var noServiceAlertArmed = true
    static var hasEverConnectedThisSession = false
    static var disconnectedAt: Date?
}

extension AppModel {
    var canFindAndroidPhone: Bool {
        (flightModeCentral?.state == .ready)
            || (readyBluetoothCentral != nil)
            || remoteRelay.isReadyForCommands
    }

    @discardableResult
    func triggerFindAndroidPhone(stop: Bool = false) async -> Bool {
        let command = stop ? "find_phone_stop" : "find_phone"
        var succeeded = false
        let liveCentral: VoBLECentralController? = {
            if prefersRemoteRelay { return nil }
            if let central = flightModeCentral, central.state == .ready { return central }
            return readyBluetoothCentral
        }()
        if let central = liveCentral {
            do {
                try await central.updateAndroidRecord(command, fields: [:])
                succeeded = true
            } catch {
                if !remoteRelay.isReadyForCommands {
                    errorMessage = error.localizedDescription
                }
            }
        }
        if !succeeded, remoteRelay.isReadyForCommands {
            do {
                let reply = try await remoteRelay.sendCommand(command, body: [:], timeout: 12)
                succeeded = reply.ok
                if !reply.ok { errorMessage = reply.detail.isEmpty ? reply.code : reply.detail }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
        guard succeeded else { return false }
        findPhoneResetTask?.cancel()
        findPhoneResetTask = nil
        if stop {
            isFindingAndroidPhone = false
        } else {
            isFindingAndroidPhone = true
            findPhoneResetTask = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(1_700))
                guard !Task.isCancelled else { return }
                self?.isFindingAndroidPhone = false
                self?.findPhoneResetTask = nil
            }
        }
        return true
    }

    func resetAndroidAlertCooldowns() {
        AndroidAlertCooldown.lowBatteryAlertArmed = true
        AndroidAlertCooldown.lastLowBatteryAlertAt = nil
        AndroidAlertCooldown.fullBatteryAlertArmed = true
        AndroidAlertCooldown.lastFullBatteryAlertAt = nil
        AndroidAlertCooldown.noServiceAlertArmed = true
        AndroidAlertCooldown.lastNoServiceAlertAt = nil
        if !AlertsAndShortcutsPreferences.leftBehindEnabled {
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ["itamas.alert.left_behind"])
        }
        if let agent = currentAndroidAgent,
           let info = vobleHub.session(for: agent.id)?.deviceInformation {
            evaluateAndroidBatteryAlert(info.battery)
            evaluateAndroidSignalAlert(slots: info.radioSlots ?? info.simSlots, airplaneMode: info.airplaneMode)
        }
    }

    func evaluateAndroidBatteryAlert(_ battery: AndroidBatteryReading?) {
        guard let battery else { return }
        let now = Date()

        // 1. Low battery alert
        if AlertsAndShortcutsPreferences.lowBatteryEnabled {
            let threshold = AlertsAndShortcutsPreferences.lowBatteryThreshold
            if battery.charging == true || battery.percent > threshold + 5 {
                AndroidAlertCooldown.lowBatteryAlertArmed = true
            } else if battery.percent <= threshold, AndroidAlertCooldown.lowBatteryAlertArmed,
                      AndroidAlertCooldown.lastLowBatteryAlertAt.map({ now.timeIntervalSince($0) >= 1800 }) ?? true {
                AndroidAlertCooldown.lowBatteryAlertArmed = false
                AndroidAlertCooldown.lastLowBatteryAlertAt = now
                postAndroidAlertNotification(
                    identifier: "itamas.alert.low_battery",
                    title: dashboardText("Android Battery Low", "شارژ گوشی اندروید کم است"),
                    body: dashboardText(
                        "Your Android phone battery is at \(battery.percent)%.",
                        "شارژ گوشی اندروید شما به \(battery.percent)٪ رسیده است."
                    ),
                    delaySeconds: nil
                )
            }
        }

        // 2. Full battery (100%) alert
        if AlertsAndShortcutsPreferences.fullBatteryEnabled {
            if battery.percent <= 95 {
                AndroidAlertCooldown.fullBatteryAlertArmed = true
            } else if battery.percent >= 100, battery.charging == true,
                      AndroidAlertCooldown.fullBatteryAlertArmed,
                      AndroidAlertCooldown.lastFullBatteryAlertAt.map({ now.timeIntervalSince($0) >= 3600 }) ?? true {
                AndroidAlertCooldown.fullBatteryAlertArmed = false
                AndroidAlertCooldown.lastFullBatteryAlertAt = now
                postAndroidAlertNotification(
                    identifier: "itamas.alert.full_battery",
                    title: dashboardText("Android Battery Full", "شارژ گوشی اندروید کامل شد"),
                    body: dashboardText(
                        "Your Android phone is charged to 100%. You can unplug it now.",
                        "شارژ گوشی اندروید به ۱۰۰٪ رسید. می‌توانید آن را از شارژر جدا کنید."
                    ),
                    delaySeconds: nil
                )
            }
        }
    }

    func evaluateAndroidSignalAlert(slots: [AndroidSIMSlot]?, airplaneMode: Bool?) {
        guard AlertsAndShortcutsPreferences.noServiceEnabled,
              airplaneMode != true,
              let slots, !slots.isEmpty else { return }
        let anyHasService = slots.contains { !$0.isNoService(airplaneMode: airplaneMode) }
        if anyHasService {
            AndroidAlertCooldown.noServiceAlertArmed = true
            return
        }
        let now = Date()
        guard AndroidAlertCooldown.noServiceAlertArmed,
              AndroidAlertCooldown.lastNoServiceAlertAt.map({ now.timeIntervalSince($0) >= 900 }) ?? true else {
            return
        }
        AndroidAlertCooldown.noServiceAlertArmed = false
        AndroidAlertCooldown.lastNoServiceAlertAt = now
        postAndroidAlertNotification(
            identifier: "itamas.alert.no_service",
            title: dashboardText("Android SIM No Service", "آنتن سیم‌کارت اندروید قطع شد"),
            body: dashboardText(
                "Your Android phone currently has no cellular signal. Calls and SMS may not arrive.",
                "گوشی اندروید در حال حاضر آنتن شبکه ندارد و ممکن است تماس‌ها و پیامک‌ها دریافت نشوند."
            ),
            delaySeconds: nil
        )
    }

    func handleVoBLEConnectionAlert(connected: Bool) {
        let center = UNUserNotificationCenter.current()
        let delay = TimeInterval(AlertsAndShortcutsPreferences.leftBehindDelaySeconds)
        if connected {
            let droppedAt = AndroidAlertCooldown.disconnectedAt
            AndroidAlertCooldown.disconnectedAt = nil
            AndroidAlertCooldown.hasEverConnectedThisSession = true
            center.removePendingNotificationRequests(withIdentifiers: ["itamas.alert.left_behind"])
            center.removeDeliveredNotifications(withIdentifiers: ["itamas.alert.left_behind"])
            if AlertsAndShortcutsPreferences.reconnectedEnabled,
               let droppedAt,
               Date().timeIntervalSince(droppedAt) >= delay {
                postAndroidAlertNotification(
                    identifier: "itamas.alert.reconnected",
                    title: dashboardText("Android Phone Reconnected", "گوشی اندروید دوباره متصل شد"),
                    body: dashboardText(
                        "Your Android phone is back in range over Bluetooth.",
                        "ارتباط بلوتوث با گوشی اندروید دوباره برقرار شد."
                    ),
                    delaySeconds: nil
                )
            }
            return
        }
        // Never trigger "Android Phone Disconnected" while connected via Remote Server!
        if remoteRelay.isReadyForCommands {
            center.removePendingNotificationRequests(withIdentifiers: ["itamas.alert.left_behind"])
            center.removeDeliveredNotifications(withIdentifiers: ["itamas.alert.left_behind"])
            return
        }
        guard AndroidAlertCooldown.hasEverConnectedThisSession,
              !BridgeUserConnection.paused else { return }
        if AndroidAlertCooldown.disconnectedAt == nil {
            AndroidAlertCooldown.disconnectedAt = Date()
        }
        guard AlertsAndShortcutsPreferences.leftBehindEnabled else { return }
        center.removePendingNotificationRequests(withIdentifiers: ["itamas.alert.left_behind"])
        postAndroidAlertNotification(
            identifier: "itamas.alert.left_behind",
            title: dashboardText("Android Phone Disconnected", "اتصال گوشی اندروید قطع شد"),
            body: dashboardText(
                "Did you leave it behind? A little farther and calls won't ring on this iPhone.",
                "آیا گوشی اندروید جا مانده است؟ اگر دورتر شوید تماس‌ها روی این آیفون زنگ نمی‌خورند."
            ),
            delaySeconds: max(5, delay)
        )
    }

    private func postAndroidAlertNotification(
        identifier: String,
        title: String,
        body: String,
        delaySeconds: TimeInterval?
    ) {
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        if #available(iOS 15.0, *) {
            content.interruptionLevel = .active
        }
        let trigger: UNNotificationTrigger? = delaySeconds.map {
            UNTimeIntervalNotificationTrigger(timeInterval: $0, repeats: false)
        }
        let request = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request)
    }
}

extension AppModel {
    func recordIPhoneSMSImportError(_ message: String) {
        historyTransferStatus["iphone_sms"] = message
    }

    func beginIPhoneSMSFileImport(from url: URL) {
        guard historyTransferKind == nil else { return }
        let kind = "iphone_sms"
        historyTransferKind = kind
        historyTransferProgress = 0.05
        historyTransferStatus[kind] = nil
        let targetAgentID = currentAndroidAgent?.id
        historyTransferTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.historyTransferKind = nil
                self.historyTransferTask = nil
            }
            let accessed = url.startAccessingSecurityScopedResource()
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("itamas-iphone-sms-\(UUID().uuidString)")
            defer {
                try? FileManager.default.removeItem(at: tempURL)
                if accessed { url.stopAccessingSecurityScopedResource() }
            }
            do {
                try FileManager.default.copyItem(at: url, to: tempURL)
                try Task.checkCancellation()
                self.historyTransferProgress = 0.30
                let parsed = try await Task.detached(priority: .userInitiated) {
                    try IPhoneMessagesFileParser.parse(fileURL: tempURL, sourceAgentID: targetAgentID)
                }.value
                try Task.checkCancellation()
                guard !parsed.isEmpty else {
                    let isPersian = PresentationLocalizer.selectedLanguage == "fa"
                    self.historyTransferStatus[kind] = isPersian
                        ? "هیچ پیامک معتبری در این فایل یافت نشد."
                        : "No valid SMS messages were found in this file."
                    self.historyTransferProgress = 1
                    return
                }
                self.historyTransferProgress = 0.85
                guard let summary = self.historyStore.importMessagesWithSummary(parsed) else {
                    throw AndroidHistoryTransferError.saveFailed
                }
                self.messages = self.normalizedMessages(summary.messages)
                self.historyTransferProgress = 1
                let skippedCount = max(0, parsed.count - summary.addedCount)
                let isPersian = PresentationLocalizer.selectedLanguage == "fa"
                if summary.addedCount > 0 {
                    if skippedCount > 0 {
                        self.historyTransferStatus[kind] = isPersian
                            ? "پیامک‌های آیفون منتقل شد · \(summary.addedCount) پیامک جدید (\(skippedCount) تکراری رد شد)"
                            : "iPhone SMS imported · \(summary.addedCount) new (\(skippedCount) duplicates skipped)"
                    } else {
                        self.historyTransferStatus[kind] = isPersian
                            ? "پیامک‌های آیفون منتقل شد · \(summary.addedCount) پیامک جدید"
                            : "iPhone SMS imported · \(summary.addedCount) new"
                    }
                } else if summary.duplicatesRemoved > 0 {
                    self.historyTransferStatus[kind] = isPersian
                        ? "پیامک‌ها بروزرسانی شد · \(summary.duplicatesRemoved) پیامک تکراری حذف شد"
                        : "SMS updated · \(summary.duplicatesRemoved) duplicates cleaned"
                } else {
                    self.historyTransferStatus[kind] = isPersian
                        ? "همه \(parsed.count) پیامک قبلاً موجود بودند · پیامک جدیدی نبود"
                        : "Up to date · All \(parsed.count) messages already exist"
                }
            } catch is CancellationError {
                self.historyTransferStatus[kind] = L10n.t("Transfer cancelled")
            } catch {
                self.historyTransferStatus[kind] = error.localizedDescription
            }
        }
    }
}

enum IPhoneMessagesFileParserError: LocalizedError {
    case unreadableFile
    case unsupportedFormat
    case sqliteOpenFailed

    var errorDescription: String? {
        let fa = PresentationLocalizer.selectedLanguage == "fa"
        switch self {
        case .unreadableFile:
            return fa ? "خواندن فایل انتخاب‌شده ممکن نشد." : "Could not read the selected file."
        case .unsupportedFormat:
            return fa
                ? "فرمت فایل پشتیبانی نمی‌شود. لطفاً فایل sms.db (بکاپ آیفون)، CSV، JSON یا XML انتخاب کنید."
                : "Unsupported file format. Please select an iPhone sms.db backup, CSV, JSON, or XML file."
        case .sqliteOpenFailed:
            return fa
                ? "باز کردن دیتابیس پیامک آیفون (sms.db) ناموفق بود. اگر بکاپ رمزگذاری شده، ابتدا بکاپ بدون رمز بگیرید."
                : "Could not open iPhone sms.db. If your iPhone backup is encrypted, create an unencrypted backup first."
        }
    }
}

enum IPhoneMessagesFileParser {
    private static let sqliteMagic = Data("SQLite format 3\0".utf8)
    private static let maxImportRecords = 20_000

    static func parse(fileURL: URL, sourceAgentID: String?) throws -> [SMSMessage] {
        guard let handle = try? FileHandle(forReadingFrom: fileURL) else {
            throw IPhoneMessagesFileParserError.unreadableFile
        }
        let header = (try? handle.read(upToCount: 64)) ?? Data()
        try? handle.close()
        if header.count >= sqliteMagic.count && header.prefix(sqliteMagic.count) == sqliteMagic {
            return try parseAppleSMSDatabase(at: fileURL, sourceAgentID: sourceAgentID)
        }
        guard let data = try? Data(contentsOf: fileURL), !data.isEmpty else {
            throw IPhoneMessagesFileParserError.unreadableFile
        }
        return try parseTextData(data, sourceAgentID: sourceAgentID)
    }

    static func parseTextData(_ data: Data, sourceAgentID: String?) throws -> [SMSMessage] {
        guard let rawText = String(data: data, encoding: .utf8) ?? String(data: data, encoding: .utf16) else {
            throw IPhoneMessagesFileParserError.unsupportedFormat
        }
        let text = rawText.hasPrefix("\u{FEFF}") ? String(rawText.dropFirst()) : rawText
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return [] }
        if trimmed.hasPrefix("[") || trimmed.hasPrefix("{") {
            return try parseJSON(data: Data(trimmed.utf8), sourceAgentID: sourceAgentID)
        }
        if trimmed.hasPrefix("<") {
            return parseXML(data: Data(trimmed.utf8), sourceAgentID: sourceAgentID)
        }
        return parseCSV(trimmed, sourceAgentID: sourceAgentID)
    }

    private static func parseAppleSMSDatabase(at url: URL, sourceAgentID: String?) throws -> [SMSMessage] {
        var db: OpaquePointer?
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK, let db else {
            if let db { sqlite3_close_v2(db) }
            throw IPhoneMessagesFileParserError.sqliteOpenFailed
        }
        defer { sqlite3_close_v2(db) }

        let messageColumns = tableColumns(db: db, table: "message")
        guard messageColumns.contains("date"), messageColumns.contains("is_from_me") else {
            throw IPhoneMessagesFileParserError.unsupportedFormat
        }
        let hasAttributedBody = messageColumns.contains("attributedBody")
        let hasAssociatedType = messageColumns.contains("associated_message_type")
        let hasChatJoin = tableExists(db: db, table: "chat_message_join") && tableExists(db: db, table: "chat")

        let attrSelect = hasAttributedBody ? "m.attributedBody" : "NULL"
        let assocWhere = hasAssociatedType ? "COALESCE(m.associated_message_type, 0) = 0 AND " : ""
        let textWhere = hasAttributedBody
            ? "((m.text IS NOT NULL AND length(trim(m.text)) > 0) OR m.attributedBody IS NOT NULL)"
            : "(m.text IS NOT NULL AND length(trim(m.text)) > 0)"
        let query: String
        if hasChatJoin {
            query = """
            SELECT m.ROWID, m.text, \(attrSelect), m.is_from_me, m.date,
                   COALESCE(NULLIF(h.id, ''), c.chat_identifier, '') AS peer
            FROM message m
            LEFT JOIN handle h ON m.handle_id = h.ROWID
            LEFT JOIN chat_message_join cmj ON m.ROWID = cmj.message_id
            LEFT JOIN chat c ON cmj.chat_id = c.ROWID
            WHERE \(assocWhere)\(textWhere)
            GROUP BY m.ROWID
            ORDER BY m.date DESC
            LIMIT \(maxImportRecords)
            """
        } else {
            query = """
            SELECT m.ROWID, m.text, \(attrSelect), m.is_from_me, m.date,
                   COALESCE(h.id, '') AS peer
            FROM message m
            LEFT JOIN handle h ON m.handle_id = h.ROWID
            WHERE \(assocWhere)\(textWhere)
            ORDER BY m.date DESC
            LIMIT \(maxImportRecords)
            """
        }

        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, query, -1, &stmt, nil) == SQLITE_OK, let stmt else {
            throw IPhoneMessagesFileParserError.unsupportedFormat
        }
        defer { sqlite3_finalize(stmt) }

        var results: [SMSMessage] = []
        while sqlite3_step(stmt) == SQLITE_ROW {
            let rowID = sqlite3_column_int64(stmt, 0)
            var body = columnString(stmt, index: 1)?.replacingOccurrences(of: "\u{FFFC}", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            if body.isEmpty, let blob = columnData(stmt, index: 2) {
                body = extractTextFromAttributedBody(blob)
            }
            guard !body.isEmpty else { continue }
            if body.count > 4_000 { body = String(body.prefix(4_000)) }

            let isFromMe = sqlite3_column_int(stmt, 3) != 0
            let rawDate = sqlite3_column_int64(stmt, 4)
            let peer = columnString(stmt, index: 5)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            guard !peer.isEmpty else { continue }

            let timestamp = appleDateToFoundationDate(rawDate)
            results.append(SMSMessage(
                sender: peer,
                content: body,
                code: nil,
                timestamp: timestamp,
                deliveryID: "iphone-history-sms:\(rowID)",
                direction: isFromMe ? .outgoing : .incoming,
                sourceAgentID: sourceAgentID,
                simSlot: nil,
                importedFromAndroid: true
            ))
        }
        return results
    }

    private static func tableExists(db: OpaquePointer, table: String) -> Bool {
        var stmt: OpaquePointer?
        let sql = "SELECT 1 FROM sqlite_master WHERE type='table' AND name='\(table)' LIMIT 1"
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { return false }
        defer { sqlite3_finalize(stmt) }
        return sqlite3_step(stmt) == SQLITE_ROW
    }

    private static func tableColumns(db: OpaquePointer, table: String) -> Set<String> {
        var stmt: OpaquePointer?
        var cols = Set<String>()
        guard sqlite3_prepare_v2(db, "PRAGMA table_info(\(table))", -1, &stmt, nil) == SQLITE_OK, let stmt else {
            return cols
        }
        defer { sqlite3_finalize(stmt) }
        while sqlite3_step(stmt) == SQLITE_ROW {
            if let name = columnString(stmt, index: 1) { cols.insert(name) }
        }
        return cols
    }

    private static func columnString(_ stmt: OpaquePointer, index: Int32) -> String? {
        guard let cStr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cStr)
    }

    private static func columnData(_ stmt: OpaquePointer, index: Int32) -> Data? {
        guard let bytes = sqlite3_column_blob(stmt, index) else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, index))
        guard count > 0 else { return nil }
        return Data(bytes: bytes, count: count)
    }

    private static func appleDateToFoundationDate(_ raw: Int64) -> Date {
        guard raw > 0 else { return Date(timeIntervalSince1970: 0) }
        if raw > 1_000_000_000_000 {
            return Date(timeIntervalSinceReferenceDate: Double(raw) / 1_000_000_000.0)
        }
        return Date(timeIntervalSinceReferenceDate: Double(raw))
    }

    static func extractTextFromAttributedBody(_ blob: Data) -> String {
        if let attributed = try? NSKeyedUnarchiver.unarchivedObject(ofClass: NSAttributedString.self, from: blob) {
            let cleaned = attributed.string
                .replacingOccurrences(of: "\u{FFFC}", with: "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !cleaned.isEmpty { return cleaned }
        }
        // Parse Apple's legacy NeXT typedstream (`streamtyped`) blob used in iOS 16-26 sms.db.
        let bytes = [UInt8](blob)
        let marker = Array("NSString".utf8)
        guard bytes.count > marker.count + 4 else { return "" }
        var markerEnd: Int?
        for i in 0...(bytes.count - marker.count) {
            var match = true
            for j in 0..<marker.count where bytes[i + j] != marker[j] {
                match = false
                break
            }
            if match {
                markerEnd = i + marker.count
                break
            }
        }
        guard let startSearch = markerEnd else { return "" }
        let endSearch = min(bytes.count, startSearch + 16)
        guard startSearch < endSearch else { return "" }
        var plusIndex: Int?
        for idx in startSearch..<endSearch where bytes[idx] == 0x2B {
            plusIndex = idx
            break
        }
        guard let plus = plusIndex, plus + 1 < bytes.count else { return "" }
        let lenPos = plus + 1
        let first = bytes[lenPos]
        let length: Int
        let strStart: Int
        if first < 0x80 {
            length = Int(first)
            strStart = lenPos + 1
        } else if first == 0x81, lenPos + 2 < bytes.count {
            length = Int(bytes[lenPos + 1]) | (Int(bytes[lenPos + 2]) << 8)
            strStart = lenPos + 3
        } else if first == 0x82, lenPos + 4 < bytes.count {
            length = Int(bytes[lenPos + 1])
                | (Int(bytes[lenPos + 2]) << 8)
                | (Int(bytes[lenPos + 3]) << 16)
                | (Int(bytes[lenPos + 4]) << 24)
            strStart = lenPos + 5
        } else {
            return ""
        }
        guard length > 0, strStart + length <= bytes.count else { return "" }
        let slice = Data(bytes[strStart..<(strStart + length)])
        guard let text = String(data: slice, encoding: .utf8) else { return "" }
        return text
            .replacingOccurrences(of: "\u{FFFC}", with: "")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func parseJSON(data: Data, sourceAgentID: String?) throws -> [SMSMessage] {
        let json = try JSONSerialization.jsonObject(with: data)
        let rows: [[String: Any]]
        if let arr = json as? [[String: Any]] {
            rows = arr
        } else if let dict = json as? [String: Any] {
            if let arr = dict["messages"] as? [[String: Any]] { rows = arr }
            else if let arr = dict["sms"] as? [[String: Any]] { rows = arr }
            else if let arr = dict["records"] as? [[String: Any]] { rows = arr }
            else { throw IPhoneMessagesFileParserError.unsupportedFormat }
        } else {
            throw IPhoneMessagesFileParserError.unsupportedFormat
        }
        var results: [SMSMessage] = []
        results.reserveCapacity(min(rows.count, maxImportRecords))
        for row in rows.prefix(maxImportRecords) {
            let lowered = Dictionary(uniqueKeysWithValues: row.map { ($0.key.lowercased(), $0.value) })
            let sender = stringValue(lowered, keys: ["sender", "address", "phone", "number", "contact", "chat_session", "sender_id", "شماره", "فرستنده"])
            let body = stringValue(lowered, keys: ["content", "text", "body", "message", "متن", "پیام"])
            guard !sender.isEmpty, !body.isEmpty else { continue }
            let timestamp = parseFlexibleDate(
                lowered["timestamp"] ?? lowered["date"] ?? lowered["message_date"] ?? lowered["time"] ?? lowered["sent_date"]
            ) ?? Date()
            let outgoing: Bool = {
                if let fm = lowered["is_from_me"] ?? lowered["is_outgoing"] {
                    if let b = fm as? Bool { return b }
                    if let n = fm as? NSNumber { return n.intValue != 0 }
                    let s = String(describing: fm).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                    return s == "1" || s == "true" || s == "yes"
                }
                return parseDirectionIsOutgoing(lowered["direction"] ?? lowered["type"] ?? lowered["status"])
            }()
            let existingID = stringValue(lowered, keys: ["delivery_id", "id", "rowid", "guid"])
            let deliveryID = existingID.isEmpty
                ? deterministicImportID(sender: sender, content: body, timestamp: timestamp, outgoing: outgoing)
                : (existingID.hasPrefix("iphone-history-sms:") ? existingID : "iphone-history-sms:json:\(existingID)")
            results.append(SMSMessage(
                sender: sender,
                content: body.count > 4_000 ? String(body.prefix(4_000)) : body,
                code: nil,
                timestamp: timestamp,
                deliveryID: deliveryID,
                direction: outgoing ? .outgoing : .incoming,
                sourceAgentID: sourceAgentID,
                simSlot: nil,
                importedFromAndroid: true
            ))
        }
        return results
    }

    private static func parseCSV(_ text: String, sourceAgentID: String?) -> [SMSMessage] {
        let firstLine = text.components(separatedBy: .newlines).first ?? ""
        let delimiter: Character = firstLine.filter({ $0 == ";" }).count > firstLine.filter({ $0 == "," }).count ? ";" : ","
        let rows = parseCSVRows(text, delimiter: delimiter)
        guard rows.count >= 2 else { return [] }
        let headers = rows[0].map { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() }

        func findCol(_ candidates: [String]) -> Int? {
            for candidate in candidates {
                if let exact = headers.firstIndex(of: candidate) { return exact }
            }
            for candidate in candidates {
                if let partial = headers.firstIndex(where: { $0.contains(candidate) }) { return partial }
            }
            return nil
        }

        let senderCol = findCol(["sender id", "sender", "address", "phone", "number", "chat session", "contact", "شماره", "فرستنده"])
        let bodyCol = findCol(["text", "body", "message", "content", "متن", "پیام"])
        let dateCol = findCol(["message date", "date", "timestamp", "sent date", "time", "تاریخ"])
        let dirCol = findCol(["type", "direction", "is_from_me", "status", "نوع", "جهت"])
        guard let senderCol, let bodyCol else { return [] }

        var results: [SMSMessage] = []
        for row in rows.dropFirst().prefix(maxImportRecords) {
            guard senderCol < row.count, bodyCol < row.count else { continue }
            let sender = row[senderCol].trimmingCharacters(in: .whitespacesAndNewlines)
            let body = row[bodyCol].trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sender.isEmpty, !body.isEmpty else { continue }
            let dateVal = (dateCol != nil && dateCol! < row.count) ? row[dateCol!] : ""
            let timestamp = parseFlexibleDate(dateVal) ?? Date()
            let dirVal = (dirCol != nil && dirCol! < row.count) ? row[dirCol!] : ""
            let outgoing = parseDirectionIsOutgoing(dirVal)
            let deliveryID = deterministicImportID(sender: sender, content: body, timestamp: timestamp, outgoing: outgoing)
            results.append(SMSMessage(
                sender: sender,
                content: body.count > 4_000 ? String(body.prefix(4_000)) : body,
                code: nil,
                timestamp: timestamp,
                deliveryID: deliveryID,
                direction: outgoing ? .outgoing : .incoming,
                sourceAgentID: sourceAgentID,
                simSlot: nil,
                importedFromAndroid: true
            ))
        }
        return results
    }

    private static func parseCSVRows(_ text: String, delimiter: Character) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var field = ""
        var inQuotes = false
        let chars = Array(text)
        var i = 0
        while i < chars.count {
            let c = chars[i]
            if inQuotes {
                if c == "\"" {
                    if i + 1 < chars.count, chars[i + 1] == "\"" {
                        field.append("\"")
                        i += 2
                        continue
                    }
                    inQuotes = false
                } else {
                    field.append(c)
                }
            } else if c == "\"" {
                inQuotes = true
            } else if c == delimiter {
                row.append(field)
                field = ""
            } else if c == "\r" || c == "\n" {
                if c == "\r", i + 1 < chars.count, chars[i + 1] == "\n" { i += 1 }
                row.append(field)
                field = ""
                if row.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
                    rows.append(row)
                }
                row = []
            } else {
                field.append(c)
            }
            i += 1
        }
        row.append(field)
        if row.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            rows.append(row)
        }
        return rows
    }

    private final class SMSBackupXMLDelegate: NSObject, XMLParserDelegate {
        let sourceAgentID: String?
        var messages: [SMSMessage] = []
        init(sourceAgentID: String?) { self.sourceAgentID = sourceAgentID }

        func parser(_ parser: XMLParser, didStartElement elementName: String,
                    namespaceURI: String?, qualifiedName qName: String?,
                    attributes attributeDict: [String: String] = [:]) {
            guard elementName.lowercased() == "sms", messages.count < IPhoneMessagesFileParser.maxImportRecords else { return }
            let sender = (attributeDict["address"] ?? attributeDict["sender"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            let body = (attributeDict["body"] ?? attributeDict["text"] ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
            guard !sender.isEmpty, !body.isEmpty else { return }
            let timestamp = IPhoneMessagesFileParser.parseFlexibleDate(attributeDict["date"] ?? attributeDict["timestamp"]) ?? Date()
            let outgoing = IPhoneMessagesFileParser.parseDirectionIsOutgoing(attributeDict["type"] ?? attributeDict["direction"])
            let deliveryID = IPhoneMessagesFileParser.deterministicImportID(
                sender: sender, content: body, timestamp: timestamp, outgoing: outgoing
            )
            messages.append(SMSMessage(
                sender: sender,
                content: body.count > 4_000 ? String(body.prefix(4_000)) : body,
                code: nil,
                timestamp: timestamp,
                deliveryID: deliveryID,
                direction: outgoing ? .outgoing : .incoming,
                sourceAgentID: sourceAgentID,
                simSlot: nil,
                importedFromAndroid: true
            ))
        }
    }

    private static func parseXML(data: Data, sourceAgentID: String?) -> [SMSMessage] {
        let delegate = SMSBackupXMLDelegate(sourceAgentID: sourceAgentID)
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.parse()
        return delegate.messages
    }

    private static func stringValue(_ dict: [String: Any], keys: [String]) -> String {
        for k in keys {
            if let v = dict[k] as? String {
                let t = v.trimmingCharacters(in: .whitespacesAndNewlines)
                if !t.isEmpty { return t }
            } else if let n = dict[k] as? NSNumber {
                return n.stringValue
            }
        }
        return ""
    }

    fileprivate static func parseDirectionIsOutgoing(_ value: Any?) -> Bool {
        if let b = value as? Bool { return b }
        if let n = value as? NSNumber { return n.intValue == 2 }
        let s = String(describing: value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        if s.isEmpty { return false }
        return s == "outgoing" || s == "sent" || s == "true" || s == "me" || s == "2"
            || s.contains("outgoing") || s.contains("sent") || s.contains("ارسال")
    }

    fileprivate static func parseFlexibleDate(_ value: Any?) -> Date? {
        if let n = value as? NSNumber {
            let d = n.doubleValue
            if d > 10_000_000_000 { return Date(timeIntervalSince1970: d / 1_000.0) }
            if d > 100_000_000 { return Date(timeIntervalSince1970: d) }
        }
        guard let raw = (value as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return nil
        }
        if let numeric = Double(raw) {
            if numeric > 10_000_000_000 { return Date(timeIntervalSince1970: numeric / 1_000.0) }
            if numeric > 100_000_000 { return Date(timeIntervalSince1970: numeric) }
        }
        let isoFrac = ISO8601DateFormatter()
        isoFrac.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = isoFrac.date(from: raw) { return d }
        if let d = ISO8601DateFormatter().date(from: raw) { return d }
        let patterns = [
            "yyyy-MM-dd HH:mm:ss",
            "yyyy/MM/dd HH:mm:ss",
            "yyyy-MM-dd'T'HH:mm:ss",
            "MM/dd/yyyy HH:mm:ss",
            "dd/MM/yyyy HH:mm:ss",
            "yyyy-MM-dd HH:mm",
            "MMM d, yyyy h:mm:ss a",
            "MMM d, yyyy HH:mm:ss"
        ]
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        for fmt in patterns {
            formatter.dateFormat = fmt
            if let d = formatter.date(from: raw) { return d }
        }
        return nil
    }

    fileprivate static func deterministicImportID(sender: String, content: String, timestamp: Date, outgoing: Bool) -> String {
        let sec = Int64(timestamp.timeIntervalSince1970.rounded(.down))
        let material = "\(sender.trimmingCharacters(in: .whitespacesAndNewlines))\u{0}\(sec)\u{0}\(content)\u{0}\(outgoing ? "out" : "in")"
        let digest = SHA256.hash(data: Data(material.utf8))
        let hex = digest.prefix(12).map { String(format: "%02x", $0) }.joined()
        return "iphone-history-sms:file:\(hex)"
    }
}

