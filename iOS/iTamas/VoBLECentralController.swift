import Combine
import CoreBluetooth
import CryptoKit
import Foundation
import Security
import UIKit

enum VoBLEConnectionState: Equatable, Sendable {
    case stopped, bluetoothUnavailable, scanning, connecting, connected, authenticating, ready
    case failed(String)
}

struct VoBLEReconnectBarrier {
    private(set) var disconnectingID: UUID?
    var permitsConnection: Bool { disconnectingID == nil }
    mutating func begin(_ id: UUID) { disconnectingID = id }
    mutating func finish(_ id: UUID) -> Bool {
        guard disconnectingID == id else { return false }
        disconnectingID = nil
        return true
    }

    mutating func finishIfDisconnected(_ id: UUID, state: CBPeripheralState) -> Bool {
        guard state == .disconnected else { return false }
        return finish(id)
    }
}

enum VoBLEDiscoveryRecovery {
    static func stale(_ error: NSError) -> Bool {
        if error.domain == CBErrorDomain { return error.code == 8 } // UUID not allowed
        return error.domain == CBATTErrorDomain &&
            [CBATTError.Code.invalidHandle.rawValue, CBATTError.Code.attributeNotFound.rawValue,
             CBATTError.Code.writeNotPermitted.rawValue, 18].contains(error.code)
    }

    static func needsHandshakeDeadline(_ state: VoBLEConnectionState) -> Bool {
        state == .connected || state == .authenticating
    }
}

enum VoBLEConnectionTimeoutPolicy {
    static let timeout: TimeInterval = 8

    static func deadline(state: VoBLEConnectionState, isBackground: Bool,
                         systemReconnecting: Bool, awaitingConfirmation: Bool) -> TimeInterval? {
        guard !awaitingConfirmation else { return nil }
        switch state {
        // Preserve the OS wake-up request in background. Foreground connections
        // must eventually rediscover the device if CoreBluetooth stalls.
        case .connecting: return isBackground ? nil : timeout
        // Active handshakes complete in ~1.2s; expire stalled half-open handshakes quickly
        // even in background so rapid Android Bluetooth toggles never stall auto-reconnect.
        case .connected, .authenticating: return isBackground ? 8 : 6
        default: return nil
        }
    }

    static func shouldExpire(state: VoBLEConnectionState, enabled: Bool,
                             elapsed: TimeInterval, isBackground: Bool = false,
                             systemReconnecting: Bool = false,
                             awaitingConfirmation: Bool = false) -> Bool {
        guard enabled, let deadline = deadline(state: state, isBackground: isBackground,
            systemReconnecting: systemReconnecting, awaitingConfirmation: awaitingConfirmation) else { return false }
        return elapsed >= deadline
    }
}

enum VoBLEConnectionEvent: Equatable, Sendable {
    case bluetoothPoweredOn, bluetoothUnavailable, connected, characteristicsReady, stopped, servicesInvalidated
    case discovered(UUID), restored(UUID), controlSubscription(Bool)
    case authenticated(identity: String), authenticationFailed(String)
    case disconnected(String?)
}

struct VoBLEConnectionReducer: Sendable {
    private(set) var state: VoBLEConnectionState = .stopped
    private(set) var peripheralID: UUID?
    private(set) var authenticatedIdentity: String?
    private var characteristicsReady = false
    private var controlSubscribed = false

    mutating func apply(_ event: VoBLEConnectionEvent) {
        switch event {
        case .bluetoothPoweredOn:
            // CBCentralManager may repeat poweredOn as the app returns to the
            // foreground. Do not demote a live authenticated connection.
            switch state {
            case .stopped, .bluetoothUnavailable, .failed:
                state = .scanning
            default:
                break
            }
        case .bluetoothUnavailable: reset(); state = .bluetoothUnavailable
        case let .discovered(id): peripheralID = id; state = .connecting
        case .connected: state = .connected
        case .servicesInvalidated: reset(); state = .connected
        case let .restored(id): reset(); peripheralID = id; state = .connecting
        case .characteristicsReady:
            characteristicsReady = true; state = authenticatedIdentity == nil ? .authenticating : state
            publishReady()
        case let .controlSubscription(value): controlSubscribed = value; publishReady()
        case let .authenticated(identity): authenticatedIdentity = identity; state = .authenticating; publishReady()
        case let .authenticationFailed(message): authenticatedIdentity = nil; state = .failed(message)
        case let .disconnected(message): reset(); state = message.map(Self.failed) ?? .scanning
        case .stopped: reset(); peripheralID = nil; state = .stopped
        }
    }

    private mutating func publishReady() {
        if characteristicsReady, controlSubscribed, authenticatedIdentity != nil { state = .ready }
    }
    private mutating func reset() {
        characteristicsReady = false; controlSubscribed = false; authenticatedIdentity = nil
    }
    private static func failed(_ message: String) -> VoBLEConnectionState { .failed(message) }
}

enum VoBLECharacteristicCallbackPolicy {
    static func accepts(_ value: CBCharacteristic, current: [CBCharacteristic?]) -> Bool {
        current.contains { $0 === value }
    }
}

struct VoBLEDiscoveredPeer: Identifiable, Equatable, Sendable {
    let id: UUID
    let name: String
    let signal: Int
    var identityHint: String? = nil
}

struct VoBLEControlResponse: Equatable, Sendable {
    let requestID: String
    let generation: UInt64
    let success: Bool
    let code: String
    let detail: String
}

struct VoBLEAndroidEvent: Equatable, Sendable {
    let callID: String
    let generation: UInt64
    let direction: String
    let state: String
    let number: String
    var slotIndex: Int? = nil
    var disconnectCode: Int? = nil
    var disconnectReason: String? = nil
}

struct VoBLEAndroidSMS: Equatable, Sendable {
    let sender: String
    let content: String
    let timestamp: String
    let deliveryID: String
    let simSlot: String
}

enum VoBLECentralError: LocalizedError, Equatable {
    case notReady, invalidResponse, authenticationFailed, commandTimedOut, disconnected
    case bluetooth(String)
    var errorDescription: String? {
        switch self {
        case .notReady: L10n.t("Bluetooth Agent has not yet completed certification")
        case .invalidResponse: L10n.t("Bluetooth Agent response is invalid")
        case .authenticationFailed: L10n.t("Bluetooth Message Authentication Failed")
        case .commandTimedOut: L10n.t("Bluetooth Command Response Timeout")
        case .disconnected: L10n.t("Bluetooth connection is disconnected")
        case let .bluetooth(message): message
        }
    }
}

enum VoBLEPairingRecovery {
    static func userMessage(for message: String) -> String {
        let normalized = message.lowercased()
        if normalized.contains("already paired") {
            return "Android still saves the old VoBLE credentials. Clear the old pair in Android iTamas → Settings → VoBLE authentication and re-pair."
        }
        if normalized.contains("reconnect authentication failed") {
            return "VoBLE keys are inconsistent on both ends. Clear the old pair in Android iTamas → Settings → VoBLE authentication and re-pair."
        }
        if normalized.contains("peer is not paired") {
            return "Android has no corresponding VoBLE credentials. Clear the old ones and then recheck the security code."
        }
        return message
    }
}

/// Owns expensive pairing crypto and blocking Keychain I/O, never CB objects.
actor VoBLEPairingWorker {
    struct Prepared: Sendable {
        let publicKey: Data
        let nonce: Data
        let transcript: VoBLEPairingTranscript
        let material: VoBLEPairingMaterial
        let reconnectTag: Data?
    }
    private let store: any VoBLEPairingStoring
    init(store: any VoBLEPairingStoring) { self.store = store }

    func prepare(identity: String, androidPublic: Data, androidNonce: Data,
                 recoveryIdentity: String? = nil, challengeID: String = "", recoveryProof: Data? = nil) throws -> Prepared {
        let stored = try store.load(identity: identity)
        if let recoveryIdentity {
            guard identity == recoveryIdentity, let stored, let recoveryProof,
                  VoBLESessionAuthenticator.authenticate(message: try VoBLESessionAuthenticator.addressRecoveryMessage(
                    challengeID: challengeID, identity: identity, androidPublic: androidPublic, androidNonce: androidNonce),
                    tag: recoveryProof, key: stored.pairingKey) else { throw VoBLECentralError.authenticationFailed }
        }
        let privateKey = Curve25519.KeyAgreement.PrivateKey()
        var nonce = Data(count: 32)
        let status = nonce.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 32, $0.baseAddress!) }
        guard status == errSecSuccess else { throw VoBLECentralError.authenticationFailed }
        let publicKey = privateKey.publicKey.rawRepresentation
        let transcript = VoBLEPairingTranscript(androidIdentity: identity,
            androidPublicKey: androidPublic, iphonePublicKey: publicKey,
            androidNonce: androidNonce, iphoneNonce: nonce)
        let material = try VoBLESessionAuthenticator.derivePairing(
            privateKey: privateKey.rawRepresentation, peerPublicKey: androidPublic, transcript: transcript)
        let tag = try stored.map {
            try VoBLESessionAuthenticator.reconnectTag(pairingKey: $0.pairingKey, transcript: transcript)
        }
        return Prepared(publicKey: publicKey, nonce: nonce, transcript: transcript,
                        material: material, reconnectTag: tag)
    }

    func save(_ peer: VoBLEStoredPeer) throws { try store.save(peer) }
    func hasCredential(identity: String) throws -> Bool { try store.load(identity: identity) != nil }
    func revoke(identity: String) throws { try store.revoke(identity: identity) }
}

@MainActor
final class VoBLECommandMailbox {
    private struct Pending {
        let generation: UInt64
        let command: String
        let continuation: CheckedContinuation<VoBLEControlResponse, Error>
        let timeout: Task<Void, Never>
    }
    private var pending: [String: Pending] = [:]
    func perform(requestID: String, generation: UInt64, command: String = "",
                 timeout: Duration = .seconds(8),
                 write: () throws -> Void) async throws -> VoBLEControlResponse {
        try await withTaskCancellationHandler {
            try Task.checkCancellation()
            return try await withCheckedThrowingContinuation { continuation in
                let timeout = Task { [weak self] in
                    do { try await Task.sleep(for: timeout) } catch { return }
                    self?.fail(requestID, with: VoBLECentralError.commandTimedOut)
                }
                pending[requestID] = Pending(generation: generation, command: command, continuation: continuation, timeout: timeout)
                do { try write() } catch { fail(requestID, with: error) }
            }
        } onCancel: {
            Task { @MainActor [weak self] in self?.fail(requestID, with: CancellationError()) }
        }
    }
    func confirmDial(requestID: String, generation: UInt64) {
        guard pending[requestID]?.command == "dial" else { return }
        resolve(VoBLEControlResponse(requestID: requestID, generation: generation,
            success: true, code: "ok", detail: "telecom_confirmed"))
    }
    func resolve(_ response: VoBLEControlResponse) {
        guard let entry = pending[response.requestID], entry.generation == response.generation else { return }
        pending.removeValue(forKey: response.requestID)
        entry.timeout.cancel()
        entry.continuation.resume(returning: response)
    }
    func cancelAll(with error: Error) {
        for id in Array(pending.keys) { fail(id, with: error) }
    }
    private func fail(_ id: String, with error: Error) {
        guard let entry = pending.removeValue(forKey: id) else { return }
        entry.timeout.cancel()
        entry.continuation.resume(throwing: error)
    }
}

@MainActor
final class VoBLECentralController: NSObject, ObservableObject, VoBLECentralControlling, VoBLEMediaWriting {
    static let serviceUUID = CBUUID(string: "7e57a000-7a17-4d9f-9a3c-41a17b1e0001")
    static let capabilityUUID = CBUUID(string: "7e57a001-7a17-4d9f-9a3c-41a17b1e0001")
    static let pairingUUID = CBUUID(string: "7e57a002-7a17-4d9f-9a3c-41a17b1e0001")
    static let controlRXUUID = CBUUID(string: "7e57a003-7a17-4d9f-9a3c-41a17b1e0001")
    static let controlTXUUID = CBUUID(string: "7e57a004-7a17-4d9f-9a3c-41a17b1e0001")
    static let audioUplinkUUID = CBUUID(string: "7e57a005-7a17-4d9f-9a3c-41a17b1e0001")
    static let audioDownlinkUUID = CBUUID(string: "7e57a006-7a17-4d9f-9a3c-41a17b1e0001")
    static let diagnosticsUUID = CBUUID(string: "7e57a007-7a17-4d9f-9a3c-41a17b1e0001")

    @Published private(set) var state: VoBLEConnectionState = .stopped
    @Published private(set) var discoveredPeers: [VoBLEDiscoveredPeer] = []
    @Published private(set) var pendingSAS: String?
    @Published private(set) var authenticatedIdentity: String?
    @Published private(set) var recoverableIdentity: String?
    @Published private(set) var errorMessage: String?
    @Published private(set) var deviceInformation: AndroidAgentMetadata?
    @Published private(set) var bluetoothSignalLevel: Int?
    @Published private(set) var bluetoothRSSI: Int?
    private var lastDiscoveredRSSI: [UUID: Int] = [:]
    var currentDeviceName: String? { peripheral?.name }
    var onEvent: ((VoBLEAndroidEvent) -> Void)?
    var onSMS: ((VoBLEAndroidSMS) -> Void)?
    var onKeepalive: (() -> Void)?
    var onFreshRadioSnapshot: (() -> Void)?
    var onPeerDisconnecting: (() -> Void)?
    var onAudioDownlinkFragment: ((Data) -> Void)?
    var onReadyToSendAudio: (() -> Void)?
    var onDisconnected: (() -> Void)?
    var onReady: (() -> Void)?
    /// Synchronous transport lifecycle notification, not a delayed UI-state subscription.
    var onHandshakeSettled: (() -> Void)?

    private struct PairingAttempt {
        let challengeID: String, androidIdentity: String
        let iphonePublic: Data, iphoneNonce: Data
        let transcript: VoBLEPairingTranscript
        let material: VoBLEPairingMaterial
    }
    private struct WriteBatch { let characteristic: CBCharacteristic; let fragments: [Data]; var index: Int }

    private var reducer = VoBLEConnectionReducer()
    let radio: VoBLERadioController
    private let ownsRadio: Bool
    private(set) var targetPeripheralID: UUID?
    private(set) var addressRecoveryIdentity: String?
    private var central: CBCentralManager? { radio.manager }
    private var radioObservation: AnyCancellable?
    private var enabled = false
    private var reconnectBarrier = VoBLEReconnectBarrier()
    private var queuedPeer: (CBPeripheral, Bool)?
    private var peripheral: CBPeripheral?
    private var capability: CBCharacteristic?
    private var pairing: CBCharacteristic?
    private var controlRX: CBCharacteristic?
    private var controlTX: CBCharacteristic?
    private(set) var audioUplink: CBCharacteristic?
    private(set) var audioDownlink: CBCharacteristic?
    private var diagnostics: CBCharacteristic?
    // CoreBluetooth can retain the old CCCD state when the Android adapter
    // drops and recreates its GATT server. Keep the old characteristic objects
    // long enough to explicitly clear those subscriptions on the next link.
    private var staleNotifiableCharacteristics: [(UUID, CBCharacteristic)] = []
    private var pendingStaleUnsubscriptions: [(UUID, CBCharacteristic)] = []
    private var staleUnsubscriptionPeripheralID: UUID?
    private var staleUnsubscriptionTimeout: DispatchWorkItem?
    private var discoveryRetries = 0
    private var bondSubscribeRetries = 0
    private var audioSubscribeRetries = 0
    private var currentService: CBService?
    private var serviceDiscoveryRetries = 0
    private var discoveredRequiredCharacteristics = false
    private var pairingSubscribed = false
    private var pairingStarted = false
    private var pairingAttempt: PairingAttempt?
    private var pairingReassembler = VoBLEMessageReassembler()
    private var controlReassembler = VoBLEMessageReassembler()
    private var replayWindow = VoBLEReplayWindow()
    private var writeBatches: [WriteBatch] = []
    private var messageID: UInt16 = 0
    private var sessionID = Data()
    private var generationSyncedSessionID = Data()
    private var syncedCallGenerationFloor: UInt64 = 0
    private var activePeer: VoBLEStoredPeer?
    let commandMailbox = VoBLECommandMailbox()
    private var connectionTimeoutTask: Task<Void, Never>?
    private var cancellationObservationTask: Task<Void, Never>?
    private let pairingWorker: VoBLEPairingWorker
    private var pairingTask: Task<Void, Never>?
    private var queuedPairingMessages = 0
    private var connectionRevision: UInt64 = 0
    var transportEpoch: UInt64 { connectionRevision }
    private let peripheralPreferenceKey = "itamas.voble.peripheral-id"
    private var explicitPairingPeripheral: UUID?
    private var deviceInformationRevision: UInt64 = 0
    private var deviceInformationRequestInFlight = false
    private var deviceInformationInFlightTask: Task<Void, Never>?
    private var metricsReceivedSessionID = Data()
    private var consecutiveMetadataFailures = 0
    private var consecutiveCommandTimeouts = 0
    private var consecutiveEncryptionFailures = 0
    private var connectCooldownUntil: Date = .distantPast
    private var staleHandleCooldownUntil: Date = .distantPast
    private var staleHandleErrorCount = 0
    private var lastConnectAttemptAt: Date = .distantPast
    private var rapidDisconnectCount = 0
    var isInConnectCooldown: Bool { Date() < connectCooldownUntil || Date() < staleHandleCooldownUntil }
    var isInStaleHandleCooldown: Bool { Date() < staleHandleCooldownUntil }
    var isSystemReconnecting: Bool { systemReconnecting }
    func clearConnectCooldown(includeStaleHandle: Bool = true) {
        connectCooldownUntil = .distantPast
        if includeStaleHandle {
            staleHandleCooldownUntil = .distantPast
        }
        consecutiveEncryptionFailures = 0
        rapidDisconnectCount = 0
        deferredConnectTask?.cancel()
        deferredConnectTask = nil
        cancellationObservationTask?.cancel()
        cancellationObservationTask = nil
        reconnectBarrier = VoBLEReconnectBarrier()
        queuedPeer = nil
    }
    var staleConnectingDuration: TimeInterval? {
        guard state == .connecting, pendingSAS == nil else { return nil }
        return Date().timeIntervalSince(lastConnectAttemptAt)
    }
    private var deferredConnectTask: Task<Void, Never>?
    private var deviceInformationRefreshTask: Task<Void, Never>?
    private var lastMetricsUpdateAt: Date = .distantPast
    var liveActivityLinkReady: Bool {
        !peerRadioStopping && isControlChannelReady && peripheral?.state == .connected
    }

    var hasCurrentRadioMetrics: Bool {
        liveActivityLinkReady && !sessionID.isEmpty && metricsReceivedSessionID == sessionID
    }
    private var rssiSamplingTask: Task<Void, Never>?
    private var applicationIsBackground = UIApplication.shared.applicationState == .background
    private var systemReconnecting = false
    private var peerRadioStopping = false
    private var peerRadioStoppingRecoveryTask: Task<Void, Never>?
    var isPeerRadioStopping: Bool { peerRadioStopping }
    /// Set only when this side asks CoreBluetooth to cancel. It is diagnostic,
    /// never used to infer the remote disconnect reason.
    private var localCancelRequested = false

    init(radio: VoBLERadioController? = nil, peripheralID: UUID? = nil,
         pairingStore: any VoBLEPairingStoring = VoBLEPairingStore()) {
        self.radio = radio ?? VoBLERadioController()
        self.ownsRadio = radio == nil
        self.targetPeripheralID = peripheralID
        self.pairingWorker = VoBLEPairingWorker(store: pairingStore)
        super.init()
        if let peripheralID { self.radio.attach(self, peripheralID: peripheralID) }
        radioObservation = self.radio.$discoveredPeers.sink { [weak self] peers in
            self?.discoveredPeers = peers
        }
        if ownsRadio {
            self.radio.onDiscovered = { [weak self] peer in
                guard let self, self.enabled, self.peripheral == nil,
                      let value = self.radio.peripheral(peer.id) else { return }
                self.connect(value, restored: false)
            }
        }
    }

    // Restoration already supplies the peripheral. Do not start a competing
    // retrieve/connect operation before CoreBluetooth hands it to our delegate.
    func prepareForRadioRestore() {
        guard !BridgeUserConnection.paused else { return }
        enabled = true
    }

    func armPairedConnection(_ value: CBPeripheral) {
        guard !BridgeUserConnection.paused, targetPeripheralID == value.identifier,
              PairedAndroidDeviceStore.permitsPeripheral(value.identifier.uuidString),
              radio.poweredOn, reconnectBarrier.permitsConnection, pendingSAS == nil,
              state != .ready, state != .connected, state != .authenticating,
              value.state != .disconnecting else { return }
        enabled = true
        if isInStaleHandleCooldown { restoreOrScan(); return }
        if value.state == .connected {
            // An already connected peripheral need not produce another didConnect.
            if let bound = peripheral {
                guard bound === value, state == .connecting else { return }
                systemReconnecting = false
                apply(.connected)
                value.discoverServices([Self.serviceUUID])
            } else {
                connect(value, restored: true)
            }
            return
        }
        guard peripheral == nil else { return }
        // Bind before issuing the OS request. didConnect rejects unowned handles.
        peripheral = value
        value.delegate = self
        radio.attach(self, peripheralID: value.identifier)
        apply(.restored(value.identifier))
        lastConnectAttemptAt = Date()
        if value.state != .connecting {
            radio.connect(peripheralID: value.identifier, enableAutoReconnect: true)
        }
    }

    func start() {
        guard !BridgeUserConnection.paused else { return }
#if DEBUG
        print(String(describing: "[iTamas VoBLE Connection] start enabled=\(enabled) waitingDisconnect=\(!reconnectBarrier.permitsConnection)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
        guard !enabled else { return }
        enabled = true
        radio.start()
        if radio.poweredOn { restoreOrScan() }
    }

    // Recreate the restoration manager on a background launch without showing
    // first-use permission prompts. Fresh authentication is still mandatory.
    func restoreInBackgroundIfAuthorized() {
        guard UIApplication.shared.applicationState == .background,
              CBManager.authorization == .allowedAlways else { return }
        setApplicationIsBackground(true)
        start()
    }

    private var eventDrivenStandby = false
    private var lastProximitySample: TimeInterval = -.infinity
    func setEventDrivenStandby(_ active: Bool) {
        guard eventDrivenStandby != active else { return }
        eventDrivenStandby = active
        if applicationIsBackground { restartTelemetryTasks() }
    }

    private func restartTelemetryTasks() {
        rssiSamplingTask?.cancel()
        rssiSamplingTask = nil
        deviceInformationRefreshTask?.cancel()
        deviceInformationRefreshTask = nil
        // RSSI measures the iPhone-to-Android link, not cellular bars. Android pushes
        // radio_slots on controlTX; keep its subscription and connection intact.
        guard state == .ready else { return }
        if !(applicationIsBackground && eventDrivenStandby) {
            rssiSamplingTask = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    guard let self, self.state == .ready, let peripheral = self.peripheral else { return }
                    let foreground = UIApplication.shared.applicationState == .active
                    if foreground || self.bluetoothRSSI == nil {
                        peripheral.readRSSI()
                    }
                    do { try await Task.sleep(for: .seconds(foreground ? 3 : 45)) } catch { return }
                    if !foreground, self.state == .ready, let current = self.peripheral {
                        current.readRSSI()
                    }
                }
            }
        }
        // Keep the stale-link safety net on an existing wake. Task.sleep does not
        // request background runtime or wake a process suspended by iOS.
        deviceInformationRefreshTask = Task { [weak self] in
            while !Task.isCancelled {
                let foreground = UIApplication.shared.applicationState == .active
                do { try await Task.sleep(for: .seconds(foreground ? 10 : 30)) } catch { return }
                guard let self, self.state == .ready else { return }
                // Android runs a 3-tier event-driven delta push (0ms critical, 1.5s signal, 25s heartbeat).
                // Only probe from iOS as a dead-link safety net when a push was missed (no polling storm!).
                let sinceLastPush = Date().timeIntervalSince(self.lastMetricsUpdateAt)
                if sinceLastPush < (foreground ? 16.0 : 90.0) { continue }
                if !CallKitController.shared.managesCurrentCall {
                    await self.refreshDeviceInformation(preserveCachedUntilResponse: true,
                        lightweight: self.deviceInformation != nil)
                }
            }
        }
    }

    func setApplicationIsBackground(_ value: Bool) {
        let changed = applicationIsBackground != value
        applicationIsBackground = value
        if changed && eventDrivenStandby { restartTelemetryTasks() }
        // A transition to background must not cancel an in-flight handshake or
        // the one-shot OS reconnect check. Only pending background connects are timeless.
        if changed, let peripheral, !systemReconnecting {
            scheduleConnectionTimeout(for: peripheral)
        }
        if !value && state == .ready {
            if peripheral == nil || peripheral?.state != .connected {
                recoverFromStaleReadyConnection(reason: "Bluetooth disconnected in background")
            } else {
                peripheral?.readRSSI()
                Task { [weak self] in
                    await self?.refreshDeviceInformation(preserveCachedUntilResponse: true, lightweight: true)
                }
            }
        } else if !value && (state == .connected || state == .authenticating) && pendingSAS == nil {
            if peripheral == nil || peripheral?.state != .connected {
                cancelCurrentConnection()
                failPending(with: VoBLECentralError.disconnected)
                resetConnection()
                apply(.stopped)
                if reconnectBarrier.permitsConnection { continueAfterCancellation() }
            }
        } else if !value && state == .connecting && pendingSAS == nil {
            let stalledSeconds = Date().timeIntervalSince(lastConnectAttemptAt)
            if (peripheral == nil || peripheral?.state != .connected) && stalledSeconds >= 10 {
                traceConnectionEvent(
                    phase: "stale_connecting_reset",
                    title: "Resetting stalled Bluetooth connecting state on foreground",
                    fields: ["stalled_s": String(Int(stalledSeconds))]
                )
                cancelCurrentConnection()
                failPending(with: VoBLECentralError.disconnected)
                resetConnection()
                apply(.stopped)
                if reconnectBarrier.permitsConnection { continueAfterCancellation() }
            }
        }
    }

    func stop() {
#if DEBUG
        print(String(describing: "[iTamas VoBLE Connection] stop").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
        enabled = false; explicitPairingPeripheral = nil
        deferredConnectTask?.cancel(); deferredConnectTask = nil
        consecutiveEncryptionFailures = 0; rapidDisconnectCount = 0; connectCooldownUntil = .distantPast; staleHandleCooldownUntil = .distantPast; staleHandleErrorCount = 0
        if ownsRadio { radio.stop() }
        queuedPeer = nil
        cancelCurrentConnection()
        failPending(with: VoBLECentralError.disconnected)
        onDisconnected?()
        resetConnection(); apply(.stopped)
    }

    func connectRecovered(_ peer: VoBLEDiscoveredPeer, expectedIdentity: String) {
        guard enabled, targetPeripheralID == peer.id, let selected = radio.peripheral(peer.id) else { return }
        addressRecoveryIdentity = expectedIdentity
        explicitPairingPeripheral = nil
        connect(selected, restored: false)
    }

    func connect(_ peer: VoBLEDiscoveredPeer, forceReconnect: Bool = false) {
        addressRecoveryIdentity = nil
        guard enabled, targetPeripheralID == nil || targetPeripheralID == peer.id,
              let selected = radio.peripheral(peer.id) else { return }
        explicitPairingPeripheral = peer.id
        connect(selected, restored: false, forceReconnect: forceReconnect)
    }

    func refreshDeviceInformation(preserveCachedUntilResponse: Bool = true, lightweight: Bool = false) async {
        guard state == .ready, let identity = authenticatedIdentity else { return }
        if lightweight, (deviceInformation == nil || CallKitController.shared.managesCurrentCall) { return }
        if deviceInformationRequestInFlight {
            if let existingTask = deviceInformationInFlightTask {
                await existingTask.value
            }
            return
        }
        deviceInformationRequestInFlight = true
        let session = sessionID
        deviceInformationRevision &+= 1
        let revision = deviceInformationRevision
        let task = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                if self.deviceInformationRevision == revision {
                    self.deviceInformationRequestInFlight = false
                    self.deviceInformationInFlightTask = nil
                }
            }
            if !preserveCachedUntilResponse { self.deviceInformation = nil }
            do {
                let response = try await self.send(command: lightweight ? "device_metrics" : "device_info", callID: "", generation: 0,
                                              fields: ["number": ""], timeout: lightweight ? .seconds(3) : .seconds(5))
                guard response.success, self.state == .ready, self.authenticatedIdentity == identity, self.sessionID == session,
                      self.deviceInformationRevision == revision else { return }
                self.consecutiveMetadataFailures = 0
                let payload = Data(response.detail.utf8)
                let firstReading = !self.hasCurrentRadioMetrics
                self.lastMetricsUpdateAt = Date()
                self.metricsReceivedSessionID = session
                if lightweight, let current = self.deviceInformation {
                    let merged = try AndroidAgentMetadata.mergingMetrics(payload, expectedID: identity, into: current)
                    if !merged.isVisuallyEquivalent(to: current)
                        || Self.needsBatteryTimestampRefresh(from: current, to: merged) {
                        self.deviceInformation = merged
                        Self.saveCachedDeviceInformation(merged)
                    }
                } else {
                    let decoded = try AndroidAgentMetadata.decode(payload, expectedID: identity)
                    if let gen = decoded.callGeneration, gen < UInt64(Int.max) {
                        self.generationSyncedSessionID = session
                        self.syncedCallGenerationFloor = max(self.syncedCallGenerationFloor, gen)
                    }
                    if decoded != self.deviceInformation {
                        self.deviceInformation = decoded
                        Self.saveCachedDeviceInformation(decoded)
                    }
                }
                if firstReading { self.onFreshRadioSnapshot?() } else { self.onKeepalive?() }
                await AgentVerboseTraceRecorder.shared.recordEvent(source: "APP", category: "voble", phase: "battery_metadata",
                    title: "Bluetooth Power Metadata", fields: [
                        "percent": String(self.deviceInformation?.battery?.percent ?? -1),
                        "fresh": String(self.deviceInformation?.battery?.isFresh(at: Date()) == true)])
            } catch {
                await AgentVerboseTraceRecorder.shared.recordEvent(source: "APP", category: "voble", phase: "metadata_failed",
                    title: "Bluetooth Device Information Reading Failed", fields: ["error_type": String(describing: type(of: error))])
                // Older Android APKs may not support metadata. Never substitute a cached SIM number.
                if !preserveCachedUntilResponse, self.sessionID == session, self.deviceInformationRevision == revision {
                    self.deviceInformation = nil
                }
                if self.state == .ready, self.sessionID == session, self.deviceInformationRevision == revision {
                    self.consecutiveMetadataFailures += 1
                    let linkLost = self.peripheral == nil || self.peripheral?.state != .connected
                    let idleAndSilent = !CallKitController.shared.managesCurrentCall
                        && Date().timeIntervalSince(self.lastMetricsUpdateAt) >= 75
                    if linkLost || (idleAndSilent && self.consecutiveMetadataFailures >= 3) {
                        self.recoverFromStaleReadyConnection(reason: "Bluetooth connection lost. Reconnecting…")
                    }
                }
            }
        }
        deviceInformationInFlightTask = task
        await task.value
    }

    func synchronizeCallGeneration() async throws -> UInt64 {
        if !isControlChannelReady {
            await awaitControlChannelReady(maxSeconds: 4.0)
        }
        guard state == .ready, let identity = authenticatedIdentity else { throw VoBLECentralError.notReady }
        let session = sessionID
        // Fast path: if we already synced callGeneration during this exact authenticated BLE session,
        // avoid blocking outgoing dial on a full multi-packet `device_info` BLE round-trip!
        if !session.isEmpty, generationSyncedSessionID == session,
           deviceInformation?.agentID == identity {
            return syncedCallGenerationFloor
        }
        let response = try await send(command: "device_info", callID: "", generation: 0,
                                      fields: ["number": "", "generation_only_v1": true], timeout: .seconds(7))
        guard state == .ready, authenticatedIdentity == identity, sessionID == session else {
            throw VoBLECentralError.disconnected
        }
        guard response.success else {
            throw VoBLECentralError.bluetooth(response.detail.isEmpty ? response.code : response.detail)
        }
        let metadata = try AndroidAgentMetadata.decode(Data(response.detail.utf8), expectedID: identity)
        // Older peers omit the additive field; keep compatibility without
        // using another device's cached metadata or changing any credentials.
        let floor = metadata.callGeneration ?? 0
        guard floor < UInt64(Int.max) else { throw VoBLECentralError.invalidResponse }
        generationSyncedSessionID = session
        syncedCallGenerationFloor = max(syncedCallGenerationFloor, floor)
        return floor
    }

    func forgetDevice(_ identity: String) async throws {
        if authenticatedIdentity == identity || recoverableIdentity == identity {
            if let peripheral {
                PairedAndroidDeviceStore.rememberPeripheral(peripheral.identifier.uuidString, for: identity)
            }
            if state == .ready, authenticatedIdentity == identity {
                // Best effort remote revocation; local deletion also works when the Android is offline.
                _ = try? await send(command: "unpair")
            }
            let resumeScanning = enabled
            stop()
            let revision = connectionRevision
            try await pairingWorker.revoke(identity: identity)
            guard connectionRevision == revision else { return }
            UserDefaults.standard.removeObject(forKey: peripheralPreferenceKey)
            recoverableIdentity = nil
            if resumeScanning { start() }
        } else {
            try await pairingWorker.revoke(identity: identity)
        }
    }

    private var scannedQR: (identity: String, peripheralID: UUID, token: Data, expires: Double)?

    func authorizeScannedQR(_ qr: iTamasPairingQR?, peripheralID: UUID) {
        scannedQR = nil
        guard let qr, qr.mode == "voble", let identity = qr.agent,
              let token = qr.token, token.count == 64,
              qr.expires > Date().timeIntervalSince1970 else { return }
        let characters = Array(token)
        var bytes = Data()
        for index in stride(from: 0, to: characters.count, by: 2) {
            guard let byte = UInt8(String(characters[index...index + 1]), radix: 16) else { return }
            bytes.append(byte)
        }
        guard bytes.count == 32 else { return }
        scannedQR = (identity, peripheralID, bytes, qr.expires)
    }

    var pendingPairingIdentity: String? { pairingAttempt?.androidIdentity }

    func confirmPairing() {
        guard let attempt = pairingAttempt, pendingSAS == attempt.material.sas else { return }
        sendPairingConfirmation(attempt: attempt, reconnectTag: nil)
    }

    func cancelPairing() {
        pairingAttempt = nil; pendingSAS = nil
        VoBLEPairingConnectionReset.perform(on: self, resumeScanning: enabled)
    }

    func revokeCurrentPeer() {
        guard let identity = activePeer?.identity ?? pairingAttempt?.androidIdentity else { return }
        clearCredentialAndRetry(identity: identity)
    }

    func clearLocalCredentialAndRetry() {
        guard let identity = activePeer?.identity
                ?? pairingAttempt?.androidIdentity
                ?? recoverableIdentity else { return }
        clearCredentialAndRetry(identity: identity)
    }

    private func clearCredentialAndRetry(identity: String) {
        let resumeScanning = enabled
        stop()
        recoverableIdentity = nil
        UserDefaults.standard.removeObject(forKey: peripheralPreferenceKey)
        let revision = connectionRevision
        Task { [weak self] in
            guard let self else { return }
            do {
                // Serial with any in-flight save; deletion must win over it.
                try await self.pairingWorker.revoke(identity: identity)
                guard self.connectionRevision == revision else { return }
                if resumeScanning { self.start() }
            } catch {
                if self.connectionRevision == revision { self.errorMessage = error.localizedDescription }
            }
        }
    }

    func unpairCurrentPeer() async throws {
        do {
            guard let identity = authenticatedIdentity ?? recoverableIdentity ?? activePeer?.identity else {
                throw VoBLECentralError.notReady
            }
            try await forgetDevice(identity)
        } catch {
            errorMessage = error.localizedDescription
            throw error
        }
    }

    func send(command: String, callID: String = "", generation: UInt64 = 0, number: String = "") async throws -> VoBLEControlResponse {
        try await send(command: command, callID: callID, generation: generation,
                       number: number, simAccount: nil)
    }

    func send(command: String, callID: String, generation: UInt64,
              number: String, simAccount: String?) async throws -> VoBLEControlResponse {
        var fields: [String: Any] = ["number": number]
        if let simAccount, !simAccount.isEmpty { fields["sim_account"] = simAccount }
        let cmdTimeout: Duration = (command == "dial" || command == "answer" || command == "end" || command == "reject")
            ? .seconds(12) : .seconds(8)
        return try await send(command: command, callID: callID,
                              generation: generation, fields: fields, timeout: cmdTimeout)
    }

    /// SMS over the authenticated BLE control channel. Used by local-only
    /// modes where no VoWLAN HTTP endpoint exists but VoBLE is ready.
    func sendSMS(to number: String, message: String, simAccount: String?) async throws -> VoBLEControlResponse {
        var fields: [String: Any] = ["number": number, "message": message]
        if let simAccount, !simAccount.isEmpty { fields["sim_account"] = simAccount }
        return try await send(command: "sms_send", callID: "",
                              generation: 0, fields: fields,
                              timeout: .seconds(60))
    }


    func playbackAge(callID: String, generation: UInt64, sequence: UInt32) async -> String? {
        guard isControlChannelReady, let reply = try? await send(command: "playback_age",
            callID: callID, generation: generation, fields: ["sequence": Int64(sequence)],
            timeout: .seconds(2)), reply.success else { return nil }
        return reply.detail
    }

    func reportPlayback(callID: String, generation: UInt64, sequence: UInt32, milliseconds: Int) async {
        guard isControlChannelReady else { return }
        _ = try? await send(command: "playback_result", callID: callID, generation: generation,
            fields: ["sequence": Int64(sequence), "elapsed": milliseconds], timeout: .seconds(2))
    }

    func sendAudioProfile(callID: String, generation: UInt64, bluetoothHFP: Bool) async {
        _ = try? await send(
            command: "audio_profile",
            callID: callID,
            generation: generation,
            fields: ["bluetooth_hfp": bluetoothHFP],
            timeout: .seconds(5)
        )
    }

    func updateAndroidRecord(_ command: String, fields: [String: Any]) async throws {
        let reply = try await send(command: command, callID: "", generation: 0, fields: fields, timeout: .seconds(12))
        if !reply.success { throw NSError(domain: "Android", code: 1, userInfo: [NSLocalizedDescriptionKey: reply.detail]) }
    }

    func androidNetworkCommand(_ command: String, fields: [String: Any]) async throws -> String {
        let operation = ["hotspot_set": "hotspot", "mobile_data_set": "mobile_data", "apn": "apn", "network_set": "preferred_network"][command] ?? "network"
        let safeFields = ["operation": operation, "subscription": fields["subscription"].map { String(describing: $0) } ?? "none"]
        await AgentVerboseTraceRecorder.shared.recordEvent(source: "ios", category: "network", phase: "request",
            title: "Android network command", fields: safeFields)
        do {
            let timeoutSec: Int = switch command {
            case "ussd", "ussd_reply": 42
            case "wifi_connect": 40
            case "hotspot_set": 30
            case "apn": 28
            case "wifi_scan": 25
            default: 15
            }
            let reply = try await send(command: command, callID: "", generation: 0, fields: fields,
                timeout: .seconds(timeoutSec))
            guard reply.success else {
                let bridgeState = reply.detail.contains("Direct ADB bridge disconnected") ? "adb_disconnected"
                    : reply.detail.contains("SecurityException") ? "permission_denied" : "android_rejected"
                await AgentVerboseTraceRecorder.shared.recordEvent(source: "android", category: "network", phase: "rejected",
                    title: "Android network command failed", fields: safeFields.merging([
                        "code": reply.code, "bridge_state": bridgeState,
                        "detail": String(reply.detail.prefix(180))
                    ]) { _, new in new },
                    isFailure: true)
                throw NSError(domain: "AndroidNetwork", code: 1,
                    userInfo: [NSLocalizedDescriptionKey: reply.detail])
            }
            await AgentVerboseTraceRecorder.shared.recordEvent(source: "android", category: "network", phase: "accepted",
                title: "Android network command completed", fields: safeFields)
            return reply.detail
        } catch {
            let nsError = error as NSError
            await AgentVerboseTraceRecorder.shared.recordEvent(source: "ios", category: "network", phase: "failure",
                title: "Android network command error", fields: safeFields.merging([
                    "error_domain": nsError.domain, "error_code": String(nsError.code)
                ]) { _, new in new }, isFailure: true)
            throw error
        }
    }

    func historyCommand(_ command: String, fields: [String: String]) async throws -> Data {
        let response = try await send(command: command, callID: "", generation: 0,
            fields: fields, timeout: .seconds(60))
        guard response.success else {
            throw NSError(domain: "iTamasHistory", code: 1,
                userInfo: [NSLocalizedDescriptionKey: response.detail.isEmpty ? response.code : response.detail])
        }
        return Data(response.detail.utf8)
    }

    private var isControlChannelReady: Bool {
        state == .ready && activePeer != nil && !sessionID.isEmpty && controlRX != nil
    }

    private func awaitControlChannelReady(maxSeconds: Double = 4.5) async {
        if isControlChannelReady { return }
        guard enabled, !BridgeUserConnection.paused,
              state != .stopped, state != .bluetoothUnavailable else { return }
        if case .failed = state, reconnectBarrier.permitsConnection {
            restoreOrScan()
        } else if state == .scanning, reconnectBarrier.permitsConnection {
            restoreOrScan()
        }
        let deadline = Date().addingTimeInterval(maxSeconds)
        while !isControlChannelReady && Date() < deadline {
            if !enabled || BridgeUserConnection.paused || state == .stopped || state == .bluetoothUnavailable {
                return
            }
            if Task.isCancelled { return }
            try? await Task.sleep(for: .milliseconds(100))
        }
    }

    private func send(command: String, callID: String, generation: UInt64,
                      fields: [String: Any],
                      timeout: Duration = .seconds(8)) async throws -> VoBLEControlResponse {
        if !isControlChannelReady && command != "device_metrics" {
            await awaitControlChannelReady(maxSeconds: 4.5)
        }
        guard state == .ready, let peer = activePeer, !sessionID.isEmpty,
              let controlRX else { throw VoBLECentralError.notReady }
        let requestID = UUID().uuidString
        let timestamp = Int64(Date().timeIntervalSince1970 * 1_000)
        let nonce = try randomData(count: 12)
        var body = fields
        body["request_id"] = requestID
        body["timestamp_ms"] = timestamp
        if command == "start_media" || command == "start_early_media" {
            // Authenticated opt-in; old Android peers ignore this additive field.
            body["audio_notification_batch_v1"] = true
        }
        if command == "start_media" {
            body["audio_hfp_codec_v1"] = true
            if body["bluetooth_hfp"] == nil {
                body["bluetooth_hfp"] = VoBLEAudioEngine.isBluetoothHFPRouteActive()
            }
        }
        if command == "start_early_media" { body["early_media_keepalive_v1"] = true }
        let payload = try JSONSerialization.data(withJSONObject: body)
        let keys = try VoBLESessionAuthenticator.deriveSessionKeys(
            pairingKey: peer.pairingKey, sessionID: sessionID, callID: callID, generation: generation)
        let aad = controlGCMAAD(sessionID: sessionID, command: command, callID: callID,
                                generation: generation, nonce: nonce)
        let sealed = try AES.GCM.seal(
            payload,
            using: SymmetricKey(data: keys.control),
            nonce: AES.GCM.Nonce(data: nonce),
            authenticating: aad)
        var wireCiphertext = Data(Self.controlGCMPrefix)
        wireCiphertext.append(sealed.ciphertext)
        let encoded = try VoBLEControlEnvelope(
            command: command, callID: callID, generation: generation,
            sessionID: sessionID, nonce: nonce, ciphertext: wireCiphertext,
            authenticationTag: sealed.tag).encoded()

        let sendingSession = sessionID
        do {
            let reply = try await commandMailbox.perform(
                requestID: requestID, generation: generation, command: command, timeout: timeout
            ) {
                try enqueueMessage(encoded, type: .control, characteristic: controlRX)
            }
            consecutiveCommandTimeouts = 0
            return reply
        } catch VoBLECentralError.commandTimedOut {
            guard sendingSession == sessionID else { throw VoBLECentralError.disconnected }
            // A missing telemetry response must not tear down a working call or SMS session.
            if command == "device_info" || command == "device_metrics" {
                throw VoBLECentralError.commandTimedOut
            }
            consecutiveCommandTimeouts += 1
            traceConnectionEvent(phase: "command_timeout", title: "VoBLE command timed out",
                fields: ["command": command, "count": String(consecutiveCommandTimeouts)], isFailure: true)
            if state == .ready, (peripheral?.state != .connected || command == "dial" || consecutiveCommandTimeouts >= 2) {
                recoverFromStaleReadyConnection(reason: "Bluetooth command timed out. Reconnecting…")
            }
            throw VoBLECentralError.commandTimedOut
        }
    }

    func mediaKey(callID: String, generation: UInt64) throws -> Data {
        guard state == .ready, let peer = activePeer, !sessionID.isEmpty else {
            throw VoBLECentralError.notReady
        }
        return try VoBLESessionAuthenticator.deriveSessionKeys(
            pairingKey: peer.pairingKey, sessionID: sessionID,
            callID: callID, generation: generation).media
    }

    var canSendWriteWithoutResponse: Bool {
        peripheral?.canSendWriteWithoutResponse == true && audioUplink != nil
    }

    var maximumWriteLength: Int {
        peripheral?.maximumWriteValueLength(for: .withoutResponse) ?? 20
    }

    func ensureAudioSubscribed() {
        guard let peripheral, peripheral.state == .connected, let audioDownlink else { return }
        if !audioDownlink.isNotifying {
            peripheral.setNotifyValue(true, for: audioDownlink)
            traceConnectionEvent(phase: "audio_subscribe_reasserted", title: "Re-subscribed VoBLE downlink audio")
        }
    }

    private static func metadataCacheKey(for agentID: String) -> String {
        "itamas.voble.cached-metadata.\(agentID)"
    }

    private static func needsBatteryTimestampRefresh(
        from current: AndroidAgentMetadata,
        to merged: AndroidAgentMetadata
    ) -> Bool {
        guard let oldBattery = current.battery, let newBattery = merged.battery,
              newBattery.observedAtMS > oldBattery.observedAtMS else { return false }
        return !oldBattery.isFresh(at: Date()) || (newBattery.observedAtMS - oldBattery.observedAtMS) >= 120_000
    }

    private static func saveCachedDeviceInformation(_ metadata: AndroidAgentMetadata) {
        let key = metadataCacheKey(for: metadata.agentID)
        DispatchQueue.global(qos: .utility).async {
            if let data = try? JSONEncoder().encode(metadata) {
                UserDefaults.standard.set(data, forKey: key)
            }
        }
    }

    private static func loadCachedDeviceInformation(for agentID: String) -> AndroidAgentMetadata? {
        guard let data = UserDefaults.standard.data(forKey: metadataCacheKey(for: agentID)) else { return nil }
        return try? JSONDecoder().decode(AndroidAgentMetadata.self, from: data)
    }

    func writeWithoutResponse(_ data: Data) {
        guard let peripheral, let audioUplink else { return }
        peripheral.writeValue(data, for: audioUplink, type: .withoutResponse)
    }

    private func restoreOrScan() {
        guard enabled, reconnectBarrier.permitsConnection,
              radio.poweredOn else { return }
        if let peripheral, peripheral.state == .connected || peripheral.state == .connecting || systemReconnecting {
            if peripheral.state == .connected, state == .connecting {
                serviceDiscoveryRetries = 0
                systemReconnecting = false
                apply(.connected)
                peripheral.discoverServices([Self.serviceUUID])
            }
            return
        }
        // Scan current advertisements, and when backgrounded also arm an OS-level pending
        // auto-reconnect on the paired peripheral so iOS bluetoothd can wake the app for an
        // incoming call even if iOS suspends or terminates the process while disconnected.
        apply(.bluetoothPoweredOn)
        radio.scanIfNeeded()
        let now = Date()
        let staleBlocked = now < staleHandleCooldownUntil
        if !BridgeUserConnection.paused,
           !staleBlocked,
           let targetID = targetPeripheralID,
           PairedAndroidDeviceStore.permitsPeripheral(targetID.uuidString),
           (applicationIsBackground || now >= connectCooldownUntil),
           let cached = radio.peripheral(targetID),
           cached.state != .disconnecting {
            if cached.state == .connecting {
                armPairedConnection(cached)
            } else {
                connect(cached, restored: false, forceReconnect: applicationIsBackground)
            }
        } else if staleBlocked, let targetID = targetPeripheralID,
                  let cached = radio.peripheral(targetID),
                  deferredConnectTask == nil {
            let wait = max(0.25, staleHandleCooldownUntil.timeIntervalSinceNow)
            if applicationIsBackground {
                radio.extendBackgroundWake(seconds: wait + 8.0)
            }
            deferredConnectTask = Task { @MainActor [weak self, cached] in
                try? await Task.sleep(for: .seconds(wait))
                guard !Task.isCancelled, let self, self.enabled, !BridgeUserConnection.paused else { return }
                self.deferredConnectTask = nil
                self.staleHandleCooldownUntil = .distantPast
                if self.peripheral == nil, self.targetPeripheralID == cached.identifier, self.radio.poweredOn {
                    self.connect(cached, restored: false, forceReconnect: self.applicationIsBackground)
                }
            }
        }
    }

    private func connect(_ value: CBPeripheral, restored: Bool, forceReconnect: Bool = false) {
        guard !BridgeUserConnection.paused else { return }
        guard enabled else { return }
        if forceReconnect && !reconnectBarrier.permitsConnection {
            cancellationObservationTask?.cancel()
            cancellationObservationTask = nil
            reconnectBarrier = VoBLEReconnectBarrier()
        }
        guard reconnectBarrier.permitsConnection else { queuedPeer = (value, restored); return }
        if let current = peripheral {
            if current === value, state == .ready || (!forceReconnect && (state == .connecting
                    || state == .connected || state == .authenticating)) {
                return
            }
            queuedPeer = (value, restored)
            cancelCurrentConnection()
            failPending(with: VoBLECentralError.disconnected)
            onDisconnected?()
            resetConnection()
            apply(.stopped)
            if reconnectBarrier.permitsConnection { continueAfterCancellation() }
            return
        }
        let activeCooldown = max(connectCooldownUntil, staleHandleCooldownUntil)
        let blockedByStale = !restored && Date() < staleHandleCooldownUntil
        if (!forceReconnect || blockedByStale), !restored, Date() < activeCooldown {
            let wait = activeCooldown.timeIntervalSinceNow
            if wait > 0.05 {
                // Keep any existing cooldown timer running instead of resetting it on every ad,
                // and release the hub's handshake lock so discovery is never wedged.
                if deferredConnectTask == nil {
                    if applicationIsBackground {
                        radio.extendBackgroundWake(seconds: wait + 8.0)
                    }
                    deferredConnectTask = Task { @MainActor [weak self, value] in
                        try? await Task.sleep(for: .seconds(wait))
                        guard !Task.isCancelled, let self, self.enabled else { return }
                        self.deferredConnectTask = nil
                        self.staleHandleCooldownUntil = .distantPast
                        if self.peripheral == nil, self.radio.poweredOn {
                            self.connect(value, restored: false, forceReconnect: self.applicationIsBackground)
                        }
                    }
                }
                onHandshakeSettled?()
                return
            }
        }
        deferredConnectTask?.cancel(); deferredConnectTask = nil
        resetConnection(keepingPeripheral: true)
        targetPeripheralID = value.identifier
        radio.attach(self, peripheralID: value.identifier)
        peripheral = value; value.delegate = self
        apply(restored ? .restored(value.identifier) : .discovered(value.identifier))
        lastConnectAttemptAt = Date()
        if value.state == .connected {
            apply(.connected)
            value.discoverServices([Self.serviceUUID])
        } else {
            // Always keep OS-level CBConnectPeripheralOptionEnableAutoReconnect armed for
            // paired devices (iTell-aligned) so Bluetooth off/on cycles and range returns
            // auto-reconnect at the OS bluetoothd level without reopening the app.
            let isPermittedPaired = PairedAndroidDeviceStore.permitsPeripheral(value.identifier.uuidString)
                || radio.hasAuthorizedAccessory(value.identifier)
            let useAutoReconnect = isPermittedPaired || consecutiveEncryptionFailures < 3
            radio.connect(peripheralID: value.identifier, enableAutoReconnect: useAutoReconnect)
            scheduleConnectionTimeout(for: value)
        }
    }

    private func scheduleConnectionTimeout(for value: CBPeripheral) {
        connectionTimeoutTask?.cancel()
        guard let deadline = VoBLEConnectionTimeoutPolicy.deadline(state: state,
            isBackground: applicationIsBackground && addressRecoveryIdentity == nil, systemReconnecting: systemReconnecting,
            awaitingConfirmation: pendingSAS != nil) else { return }
        if VoBLEDiscoveryRecovery.needsHandshakeDeadline(state) {
            radio.extendBackgroundWake(seconds: deadline + 3)
        }
        let revision = connectionRevision
        let phase = state
        let started = ContinuousClock.now
        connectionTimeoutTask = Task { [weak self, weak value] in
            do { try await Task.sleep(for: .seconds(deadline)) }
            catch { return }
            guard !Task.isCancelled, let self, let value, self.peripheral === value,
                  self.connectionRevision == revision, self.state == phase else { return }
            let duration = started.duration(to: .now).components
            let elapsed = Double(duration.seconds) + Double(duration.attoseconds) / 1e18
            guard VoBLEConnectionTimeoutPolicy.shouldExpire(state: self.state,
                      enabled: self.enabled, elapsed: elapsed,
                      isBackground: self.applicationIsBackground && self.addressRecoveryIdentity == nil,
                      systemReconnecting: self.systemReconnecting, awaitingConfirmation: self.pendingSAS != nil) else { return }
#if DEBUG
            print(String(describing: "[iTamas VoBLE Connection] connect_timeout; falling back to scan").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
            self.traceConnectionEvent(phase: "handshake_timeout", title: "VoBLE Handshake timeout, rediscovered",
                fields: ["state": String(describing: phase), "revision": String(revision)], isFailure: true)
            // Cancel stalled connection/discovery/authentication before scanning.
            // Never overlap a replacement with the old CoreBluetooth connection.
            self.queuedPeer = nil
            self.radio.rearmScan()
            self.cancelCurrentConnection()
            self.failPending(with: VoBLECentralError.disconnected)
            self.onDisconnected?()
            self.resetConnection()
            self.apply(.stopped)
            if self.reconnectBarrier.permitsConnection { self.continueAfterCancellation() }
        }
    }

    private func cancelCurrentConnection() {
        guard let peripheral else { return }
        peripheral.delegate = nil
        if peripheral.state != .disconnected {
            localCancelRequested = true
            reconnectBarrier.begin(peripheral.identifier)
            radio.cancel(peripheralID: peripheral.identifier)
            observeCancellation(of: peripheral)
        }
    }

    private func observeCancellation(of value: CBPeripheral) {
        cancellationObservationTask?.cancel()
        cancellationObservationTask = Task { [weak self] in
            // Wait up to 2.5s for CoreBluetooth to confirm peripheral disconnection;
            // if the OS silently dropped the cancel callback (e.g. out-of-range),
            // unlock the barrier cleanly so auto/manual reconnect is NEVER permanently locked!
            for attempt in 0..<25 {
                do { try await Task.sleep(for: .milliseconds(100)) }
                catch { return }
                guard let self, self.reconnectBarrier.disconnectingID == value.identifier else { return }
#if DEBUG
                if attempt == 0 {
                    print(String(describing: "[iTamas VoBLE Connection] cancellation_observed peripheralState=\(value.state.rawValue)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
                }
#endif
                if self.reconnectBarrier.finishIfDisconnected(value.identifier, state: value.state) {
                    self.continueAfterCancellation()
                    return
                }
            }
            guard let self, self.reconnectBarrier.disconnectingID == value.identifier else { return }
            self.reconnectBarrier = VoBLEReconnectBarrier()
            self.continueAfterCancellation()
        }
    }

    private func continueAfterCancellation() {
        cancellationObservationTask?.cancel(); cancellationObservationTask = nil
#if DEBUG
        print(String(describing: "[iTamas VoBLE Connection] cancellation_finished enabled=\(enabled) waitingDisconnect=\(!reconnectBarrier.permitsConnection)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
        guard enabled, reconnectBarrier.permitsConnection else { return }
        if let (peer, restored) = queuedPeer {
            queuedPeer = nil
            connect(peer, restored: restored)
        } else { restoreOrScan() }
    }

    func recoverFromPeerRadioRestart(reason: String = "Android Bluetooth restarted") {
        guard peerRadioStopping else { return }
        peerRadioStoppingRecoveryTask?.cancel()
        peerRadioStoppingRecoveryTask = nil
        let failingID = peripheral?.identifier
        traceConnectionEvent(
            phase: "peer_radio_restart_recovered",
            title: "Resetting link after Android Bluetooth toggle",
            fields: ["reason": reason]
        )
        failPending(with: VoBLECentralError.disconnected)
        cancelCurrentConnection()
        resetConnection(saveStaleHandles: false)
        if let failingID {
            staleNotifiableCharacteristics.removeAll { $0.0 == failingID }
        }
        onDisconnected?()
        apply(.disconnected(reason))
        if enabled && !BridgeUserConnection.paused {
            radio.rearmScan()
            if reconnectBarrier.permitsConnection { restoreOrScan() }
        }
    }

    private func recoverFromStaleReadyConnection(reason: String) {
        guard state == .ready else { return }
        traceConnectionEvent(phase: "stale_ready_connection_recovered",
            title: "Resetting unresponsive Bluetooth link",
            fields: ["failures": String(consecutiveMetadataFailures)], isFailure: true)
        consecutiveMetadataFailures = 0
        let failingID = peripheral?.identifier
        failPending(with: VoBLECentralError.disconnected)
        cancelCurrentConnection()
        // Never save broken/shifted handles from an expired/errored `.ready` link into RECONNECT_CCCD_RESET!
        resetConnection(saveStaleHandles: false)
        if let failingID {
            staleNotifiableCharacteristics.removeAll { $0.0 == failingID }
        }
        onDisconnected?()
        apply(.disconnected(reason))
        if enabled, reconnectBarrier.permitsConnection { restoreOrScan() }
    }

    private func resetConnection(keepingPeripheral: Bool = false, saveStaleHandles: Bool = true) {
        peerRadioStopping = false
        peerRadioStoppingRecoveryTask?.cancel()
        peerRadioStoppingRecoveryTask = nil
        deviceInformationRevision &+= 1
        deviceInformationRequestInFlight = false
        deviceInformationInFlightTask?.cancel()
        deviceInformationInFlightTask = nil
        metricsReceivedSessionID.removeAll()
        consecutiveMetadataFailures = 0
        consecutiveCommandTimeouts = 0
        bondSubscribeRetries = 0
        audioSubscribeRetries = 0
        rssiSamplingTask?.cancel(); rssiSamplingTask = nil
        bluetoothSignalLevel = nil
        bluetoothRSSI = nil
        staleUnsubscriptionTimeout?.cancel(); staleUnsubscriptionTimeout = nil
        pendingStaleUnsubscriptions.removeAll()
        staleUnsubscriptionPeripheralID = nil
        deviceInformationRefreshTask?.cancel(); deviceInformationRefreshTask = nil
        lastMetricsUpdateAt = .distantPast
        connectionRevision &+= 1
        pairingTask?.cancel(); pairingTask = nil; queuedPairingMessages = 0
        systemReconnecting = false
        connectionTimeoutTask?.cancel(); connectionTimeoutTask = nil
        // Only record previously subscribed characteristics when tearing down a healthy authenticated
        // `.ready` link — never save broken/shifted handles from a failed handshake or peer radio restart!
        if saveStaleHandles, state == .ready, let peripheral {
            for characteristic in [pairing, controlTX, audioDownlink].compactMap({ $0 }) {
                if !staleNotifiableCharacteristics.contains(where: {
                    $0.0 == peripheral.identifier && $0.1 === characteristic
                }) {
                    staleNotifiableCharacteristics.append((peripheral.identifier, characteristic))
                }
            }
        }
        pairing = nil; controlRX = nil; controlTX = nil; audioUplink = nil; audioDownlink = nil
        diagnostics = nil; capability = nil; pairingSubscribed = false; pairingStarted = false
        pairingAttempt = nil; pendingSAS = nil; authenticatedIdentity = nil; activePeer = nil
        deviceInformation = nil
        sessionID.removeAll(); pairingReassembler = VoBLEMessageReassembler()
        controlReassembler = VoBLEMessageReassembler(); replayWindow = VoBLEReplayWindow()
        writeBatches.removeAll(); if !keepingPeripheral { peripheral = nil }
        discoveryRetries = 0; currentService = nil; discoveredRequiredCharacteristics = false
    }

    private func invalidateServices() {
        failPending(with: VoBLECentralError.disconnected)
        onDisconnected?()
        // Invalidated characteristics must never be reused for CCCD cleanup.
        resetConnection(keepingPeripheral: true, saveStaleHandles: false)
        apply(.servicesInvalidated)
    }

    func apply(_ event: VoBLEConnectionEvent) {
        let previous = state
        reducer.apply(event)
        if authenticatedIdentity != reducer.authenticatedIdentity {
            authenticatedIdentity = reducer.authenticatedIdentity
        }
        if state != reducer.state { state = reducer.state }
#if DEBUG
        let label: String
        if case .failed = state { label = "failed" } else { label = String(describing: state) }
        print(String(describing: "[iTamas VoBLE Connection] state=\(label) enabled=\(enabled) waitingDisconnect=\(!reconnectBarrier.permitsConnection)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
        if case let .authenticationFailed(reason) = event {
            traceConnectionEvent(phase: "auth_failed", title: "VoBLE authentication failed",
                fields: ["detail": String(reason.prefix(120))], isFailure: true)
        }
        let message: String?
        if case let .failed(value) = state { message = value } else { message = nil }
        if errorMessage != message { errorMessage = message }
        let restartedPhase: Bool
        switch event {
        case .connected, .restored, .servicesInvalidated: restartedPhase = true
        default: restartedPhase = false
        }
        if previous != state || restartedPhase, let peripheral { scheduleConnectionTimeout(for: peripheral) }
        if state != .ready, previous == .ready {
            restartTelemetryTasks()
            bluetoothSignalLevel = nil
            bluetoothRSSI = nil
            // A real loss of readiness must reach ActivityKit before iOS suspends us.
            radio.extendBackgroundWake(seconds: 5.0)
            onPeerDisconnecting?()
        }
        // Release handshake ownership immediately, before failed -> scanning can
        // coalesce in a UI subscriber. A normal poweredOn/scan is not a completion.
        let settled: Bool
        switch event {
        case .disconnected, .authenticationFailed, .stopped, .bluetoothUnavailable: settled = true
        default: settled = state == .ready && previous != .ready
        }
        if settled { onHandshakeSettled?() }
        if state == .ready, previous != .ready {
            rapidDisconnectCount = 0
            consecutiveEncryptionFailures = 0
            connectCooldownUntil = .distantPast
            staleHandleCooldownUntil = .distantPast
            staleHandleErrorCount = 0
            if deviceInformation == nil, let id = authenticatedIdentity,
               let cached = Self.loadCachedDeviceInformation(for: id) {
                deviceInformation = cached
            }
            if let pid = peripheral?.identifier, let observed = lastDiscoveredRSSI[pid] {
                recordRSSI(observed)
            }
            if applicationIsBackground && eventDrivenStandby {
                lastProximitySample = -.infinity
                radio.extendBackgroundWake(seconds: 6)
            } else {
                peripheral?.readRSSI()
            }
            onReady?()
            Task { [weak self] in
                await self?.refreshDeviceInformation(preserveCachedUntilResponse: true)
            }
            restartTelemetryTasks()
        }
        if case .disconnected = event, enabled, reconnectBarrier.permitsConnection {
            radio.restartDiscoveryAfterDisconnect()
        }
    }

    private func acceptsCallback(from value: CBPeripheral) -> Bool {
        enabled && reconnectBarrier.permitsConnection && peripheral === value
    }

    private func beginPairingIfPossible() {
        guard discoveredRequiredCharacteristics, pairingSubscribed, !pairingStarted, let pairing else { return }
        pairingStarted = true
        do {
            try enqueueMessage(JSONSerialization.data(withJSONObject: ["op": "begin"]),
                               type: .pairing, characteristic: pairing)
        } catch { failAuthentication(error.localizedDescription) }
    }

    private func enqueuePairingMessage(_ data: Data) {
        guard queuedPairingMessages < 16 else {
            failAuthentication("Too many Bluetooth pairing messages, please reconnect")
            return
        }
        queuedPairingMessages += 1
        let previous = pairingTask
        let revision = connectionRevision
        pairingTask = Task { [weak self] in
            await previous?.value
            guard let self, !Task.isCancelled, self.connectionRevision == revision else { return }
            await self.handlePairingMessage(data, revision: revision)
            if self.connectionRevision == revision { self.queuedPairingMessages -= 1 }
        }
    }

    private func handlePairingMessage(_ data: Data, revision: UInt64) async {
        do {
            guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw VoBLECentralError.invalidResponse }
            if object["ready"] as? Bool == true {
                guard let attempt = pairingAttempt,
                      let confirmation = decodeBase64(object["confirmation_tag"] as? String),
                      VoBLESessionAuthenticator.authenticate(
                        message: Data("iTamas/VoBLE/v1/ready\(attempt.challengeID)".utf8),
                        tag: confirmation, key: attempt.material.pairingKey
                      ) else { throw VoBLECentralError.authenticationFailed }
                try await finishPairing(revision: revision)
                return
            }
            if object["ok"] as? Bool == false {
                let raw = object["error"] as? String ?? "Bluetooth pairing fails"
                let lowered = raw.lowercased()
                if (lowered.contains("peer is not paired")
                    || lowered.contains("reconnect authentication failed")
                    || lowered.contains("unknown pairing challenge")),
                   let attempt = pairingAttempt {
                    // Android removes challengeId when confirmReconnect() rejects a stale key.
                    // Revoke any orphaned Keychain key and immediately send a FRESH `op=begin`
                    // on this live connection so the 6-digit security code opens automatically!
                    if (try? await pairingWorker.hasCredential(identity: attempt.androidIdentity)) == true {
                        try? await pairingWorker.revoke(identity: attempt.androidIdentity)
                    }
                    guard !Task.isCancelled, connectionRevision == revision, enabled else { return }
                    if let peripheral, peripheral.state == .connected, pairing != nil {
                        explicitPairingPeripheral = peripheral.identifier
                        pairingAttempt = nil
                        pairingStarted = false
                        beginPairingIfPossible()
                        return
                    }
                    clearCredentialAndRetry(identity: attempt.androidIdentity)
                    return
                }
                throw VoBLECentralError.bluetooth(VoBLEPairingRecovery.userMessage(for: raw))
            }
            if object["op"] as? String == "prepare" {
                guard addressRecoveryIdentity == nil else { throw VoBLECentralError.authenticationFailed }
                guard let attempt = pairingAttempt,
                      let remoteSAS = object["sas"] as? String,
                      remoteSAS == attempt.material.sas else {
                    throw VoBLECentralError.authenticationFailed
                }
                if let trust = scannedQR {
                    guard trust.expires > Date().timeIntervalSince1970,
                          trust.identity == attempt.androidIdentity,
                          trust.peripheralID == peripheral?.identifier,
                          let proof = decodeBase64(object["qr_proof"] as? String),
                          VoBLESessionAuthenticator.authenticate(
                            message: Data(("iTamas/VoBLE/v1/qr/" + attempt.challengeID).utf8)
                                + Data([0]) + attempt.material.pairingKey,
                            tag: proof, key: trust.token) else {
                        scannedQR = nil
                        throw VoBLECentralError.authenticationFailed
                    }
                    scannedQR = nil
                    sendPairingConfirmation(attempt: attempt, reconnectTag: nil)
                } else {
                    pendingSAS = remoteSAS
                    connectionTimeoutTask?.cancel(); connectionTimeoutTask = nil
                }
                return
            }
            guard object["op"] as? String == "begin",
                  let challengeID = object["challenge_id"] as? String,
                  let identity = object["android_identity"] as? String,
                  let androidPublic = decodeBase64(object["android_public"] as? String),
                  let androidNonce = decodeBase64(object["android_nonce"] as? String),
                  androidPublic.count == 32, androidNonce.count == 32 else { throw VoBLECentralError.invalidResponse }
            if let trust = scannedQR {
                guard trust.identity == identity, trust.peripheralID == peripheral?.identifier,
                      trust.expires > Date().timeIntervalSince1970 else {
                    scannedQR = nil
                    throw VoBLECentralError.authenticationFailed
                }
            }
            if let expected = addressRecoveryIdentity {
                guard identity == expected, PairedAndroidDeviceStore.permits(identity) else {
                    throw VoBLECentralError.authenticationFailed
                }
            }
            if !PairedAndroidDeviceStore.permits(identity), explicitPairingPeripheral != peripheral?.identifier {
                if let peripheral {
                    PairedAndroidDeviceStore.rememberPeripheral(peripheral.identifier.uuidString, for: identity)
                }
                cancelCurrentConnection()
                resetConnection()
                apply(.disconnected(nil))
                return
            }
            // iOS Keychain persists across app uninstall/reinstall while UserDefaults resets.
            // On a fresh interactive first-time pairing (identity not yet in PairedAndroidDeviceStore),
            // clear any orphaned Keychain key so we go straight to the 6-digit security code!
            if explicitPairingPeripheral == peripheral?.identifier,
               addressRecoveryIdentity == nil,
               !PairedAndroidDeviceStore.records().contains(where: { $0.id == identity }),
               (try? await pairingWorker.hasCredential(identity: identity)) == true {
                try? await pairingWorker.revoke(identity: identity)
                guard !Task.isCancelled, connectionRevision == revision, enabled else { return }
            }
            let prepared = try await pairingWorker.prepare(
                identity: identity, androidPublic: androidPublic, androidNonce: androidNonce,
                recoveryIdentity: addressRecoveryIdentity, challengeID: challengeID,
                recoveryProof: decodeBase64(object["address_recovery_proof"] as? String))
            guard !Task.isCancelled, connectionRevision == revision, enabled else { return }
            let attempt = PairingAttempt(
                challengeID: challengeID, androidIdentity: identity, iphonePublic: prepared.publicKey,
                iphoneNonce: prepared.nonce, transcript: prepared.transcript, material: prepared.material)
            pairingAttempt = attempt
            recoverableIdentity = identity
            if let tag = prepared.reconnectTag {
                sendPairingConfirmation(attempt: attempt, reconnectTag: tag)
            } else { try sendPairingPreparation(attempt) }
        } catch {
            if !Task.isCancelled, connectionRevision == revision { failAuthentication(error.localizedDescription) }
        }
    }

    private func sendPairingPreparation(_ attempt: PairingAttempt) throws {
        guard let pairing else { throw VoBLECentralError.disconnected }
        try enqueueMessage(JSONSerialization.data(withJSONObject: [
            "op": "prepare", "challenge_id": attempt.challengeID,
            "iphone_public": encodeBase64(attempt.iphonePublic),
            "iphone_nonce": encodeBase64(attempt.iphoneNonce),
        ]), type: .pairing, characteristic: pairing)
    }

    private func sendPairingConfirmation(attempt: PairingAttempt, reconnectTag: Data?) {
        guard let pairing else { return }
        do {
            var object: [String: Any] = [
                "op": "confirm", "challenge_id": attempt.challengeID,
                "iphone_public": encodeBase64(attempt.iphonePublic),
                "iphone_nonce": encodeBase64(attempt.iphoneNonce),
                "iphone_device_name": UIDevice.current.name,
            ]
            if let reconnectTag { object["reconnect_tag"] = encodeBase64(reconnectTag) }
            else { object["sas"] = attempt.material.sas }
            try enqueueMessage(JSONSerialization.data(withJSONObject: object), type: .pairing, characteristic: pairing)
            pendingSAS = nil
            if let peripheral { scheduleConnectionTimeout(for: peripheral) }
        } catch { failAuthentication(error.localizedDescription) }
    }

    private func finishPairing(revision: UInt64) async throws {
        guard let attempt = pairingAttempt, let peripheral else { throw VoBLECentralError.invalidResponse }
        if !PairedAndroidDeviceStore.permits(attempt.androidIdentity) {
            guard explicitPairingPeripheral == peripheral.identifier else { throw VoBLECentralError.authenticationFailed }
            PairedAndroidDeviceStore.allowPairing(attempt.androidIdentity)
        }
        let peer = VoBLEStoredPeer(identity: attempt.androidIdentity, pairingKey: attempt.material.pairingKey, createdAt: Date())
        try await pairingWorker.save(peer)
        guard !Task.isCancelled, connectionRevision == revision, enabled else { return }
        activePeer = peer; authenticatedIdentity = peer.identity
        recoverableIdentity = peer.identity
        sessionID = try randomData(count: 16); generationSyncedSessionID = Data(); replayWindow = VoBLEReplayWindow()
        UserDefaults.standard.removeObject(forKey: peripheralPreferenceKey)
        PairedAndroidDeviceStore.rememberPeripheral(peripheral.identifier.uuidString, for: peer.identity)
        explicitPairingPeripheral = nil
        pairingAttempt = nil; pendingSAS = nil; apply(.authenticated(identity: peer.identity))
    }

    private func failAuthentication(_ message: String) {
        scannedQR = nil
        if addressRecoveryIdentity != nil {
            // A rejected candidate must not hold GATT or open a new SAS pairing.
            cancelCurrentConnection()
            resetConnection()
        }
        pairingAttempt = nil; pendingSAS = nil; apply(.authenticationFailed(message))
    }

    private func enqueueMessage(_ data: Data, type: VoBLEMessageType, characteristic: CBCharacteristic) throws {
        guard let peripheral else { throw VoBLECentralError.disconnected }
        messageID &+= 1
        let fragments = try VoBLEMessageFragmenter.encode(
            data, type: type, messageID: messageID,
            maximumPacketLength: max(20, peripheral.maximumWriteValueLength(for: .withResponse)))
        writeBatches.append(WriteBatch(characteristic: characteristic, fragments: fragments, index: 0))
        if writeBatches.count == 1 { writeNext() }
    }

    private func writeNext() {
        guard let peripheral, let batch = writeBatches.first, batch.index < batch.fragments.count else { return }
        guard batch.characteristic.properties.contains(.write) else {
            recoverFromWritePermissionError(characteristic: batch.characteristic)
            return
        }
        peripheral.writeValue(batch.fragments[batch.index], for: batch.characteristic, type: .withResponse)
    }

    private func recoverFromWritePermissionError(characteristic: CBCharacteristic, error: Error? = nil) {
        let retry = discoveryRetries + 1
        var fields: [String: String] = [
            "channel": characteristic.uuid == Self.pairingUUID ? "pairing" : "control",
            "attempt": String(retry)
        ]
        if let error {
            for (k, v) in errorFields(error) { fields[k] = v }
        }
        traceConnectionEvent(phase: "write_not_permitted", title: "VoBLE GATT write rejected",
            fields: fields, isFailure: true)
        if let peripheral {
            staleNotifiableCharacteristics.removeAll { $0.0 == peripheral.identifier }
        }
        radio.extendBackgroundWake(seconds: 12)
        // Keep the live BLE link open across 2 retries (~1.05s total) aligned with
        // Android's 150ms/800ms Services Nudge, using wildcard discoverServices(nil)
        // so CoreBluetooth refreshes the live remote GATT handle table instead of
        // returning stale cached characteristic handles!
        guard retry <= 2, let peripheral else {
            recycleInvalidDatabase()
            return
        }
        invalidateServices()
        discoveryRetries = retry
        let retryRev = connectionRevision
        let delayMs: Int = retry == 1 ? 300 : 750
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(delayMs)) { [weak self, weak peripheral] in
            guard let self, let peripheral,
                  self.connectionRevision == retryRev,
                  self.acceptsCallback(from: peripheral),
                  peripheral.state == .connected else { return }
            peripheral.discoverServices(nil)
        }
    }

    private func recycleInvalidDatabase() {
        radio.extendBackgroundWake(seconds: 15)
        failPending(with: VoBLECentralError.disconnected)
        queuedPeer = nil
        writeBatches.removeAll()
        staleHandleErrorCount = min(6, staleHandleErrorCount + 1)
        // Compact progressive ACL teardown cooldown so iOS bluetoothd flushes its
        // stale ATT handle cache quickly while staying well inside the background wake budget.
        let cooldownSec: TimeInterval
        switch staleHandleErrorCount {
        case 1: cooldownSec = 1.2
        case 2: cooldownSec = 1.8
        case 3: cooldownSec = 2.2
        default: cooldownSec = 3.0
        }
        let until = Date().addingTimeInterval(cooldownSec)
        connectCooldownUntil = until
        staleHandleCooldownUntil = until
        let failingID = peripheral?.identifier
        cancelCurrentConnection()
        resetConnection(saveStaleHandles: false)
        if let failingID {
            staleNotifiableCharacteristics.removeAll { $0.0 == failingID }
        }
        apply(.disconnected("Refreshing Bluetooth connection…"))
        onDisconnected?()
        if enabled && !BridgeUserConnection.paused {
            radio.rearmScan()
            restoreOrScan()
        }
    }

    private static let controlGCMPrefix = Data("GCM1".utf8)
    private static let controlGCMAADPrefix = Data("voble-ctrl-v1".utf8)

    private func controlGCMAAD(
        sessionID: Data, command: String, callID: String, generation: UInt64, nonce: Data
    ) -> Data {
        let cmdData = Data(command.utf8)
        let callData = Data(callID.utf8)
        var out = Data()
        out.reserveCapacity(Self.controlGCMAADPrefix.count + sessionID.count + cmdData.count + callData.count + 26)
        out.append(Self.controlGCMAADPrefix)
        for field in [sessionID, cmdData, callData] {
            var len = UInt16(field.count).bigEndian
            withUnsafeBytes(of: &len) { out.append(contentsOf: $0) }
            out.append(field)
        }
        var gen = generation.bigEndian
        withUnsafeBytes(of: &gen) { out.append(contentsOf: $0) }
        out.append(nonce)
        return out
    }

    private func handleControlMessage(_ data: Data) {
        do {
            let envelope = try VoBLEControlEnvelope.decode(data)
            guard let peer = activePeer else { throw VoBLECentralError.invalidResponse }
            let keys = try VoBLESessionAuthenticator.deriveSessionKeys(
                pairingKey: peer.pairingKey, sessionID: envelope.sessionID,
                callID: envelope.callID, generation: envelope.generation)
            let body: [String: Any]
            let timestamp: Int64
            if envelope.ciphertext.starts(with: Self.controlGCMPrefix) {
                guard envelope.nonce.count == 12, envelope.authenticationTag.count == 16 else {
                    throw VoBLECentralError.authenticationFailed
                }
                let aad = controlGCMAAD(
                    sessionID: envelope.sessionID, command: envelope.command,
                    callID: envelope.callID, generation: envelope.generation, nonce: envelope.nonce)
                let box = try AES.GCM.SealedBox(
                    nonce: AES.GCM.Nonce(data: envelope.nonce),
                    ciphertext: Data(envelope.ciphertext.dropFirst(Self.controlGCMPrefix.count)),
                    tag: envelope.authenticationTag)
                let plaintext = try AES.GCM.open(box, using: SymmetricKey(data: keys.control), authenticating: aad)
                guard let decoded = try JSONSerialization.jsonObject(with: plaintext) as? [String: Any],
                      let timestampValue = decoded["timestamp_ms"] as? NSNumber else {
                    throw VoBLECentralError.invalidResponse
                }
                timestamp = timestampValue.int64Value
                guard replayWindow.accept(
                    nonce: envelope.nonce,
                    timestamp: Date(timeIntervalSince1970: Double(timestamp) / 1_000)
                ) else { throw VoBLECentralError.authenticationFailed }
                body = decoded
            } else {
                guard let decoded = try JSONSerialization.jsonObject(with: envelope.ciphertext) as? [String: Any],
                      let timestampValue = decoded["timestamp_ms"] as? NSNumber else {
                    throw VoBLECentralError.invalidResponse
                }
                timestamp = timestampValue.int64Value
                guard VoBLESessionAuthenticator.authenticate(
                    message: authenticationMessage(nonce: envelope.nonce, timestampMillis: timestamp, payload: Data(data.dropLast(16))),
                    tag: envelope.authenticationTag, key: keys.control),
                      replayWindow.accept(nonce: envelope.nonce,
                        timestamp: Date(timeIntervalSince1970: Double(timestamp) / 1_000)) else {
                    throw VoBLECentralError.authenticationFailed
                }
                body = decoded
            }
            consecutiveMetadataFailures = 0
            if envelope.command == "response", let requestID = body["request_id"] as? String {
                commandMailbox.resolve(VoBLEControlResponse(
                    requestID: requestID, generation: envelope.generation,
                    success: body["ok"] as? Bool ?? false,
                    code: body["code"] as? String ?? "invalid_response",
                    detail: body["detail"] as? String ?? ""))
            } else if envelope.command == "early_media_stopped" {
                onEvent?(VoBLEAndroidEvent(callID: envelope.callID, generation: envelope.generation,
                    direction: "", state: "early_media_stopped", number: ""))
            } else if envelope.command == "call_state" {
                radio.extendBackgroundWake(seconds: 6.0)
                let stateStr = body["state"] as? String ?? ""
                // A waiting call can advance Android's generation while the BLE link stays up.
                if stateStr == "ended" { generationSyncedSessionID = Data() }
                if let requestID = body["dial_request_id"] as? String, !requestID.isEmpty,
                   !envelope.callID.isEmpty, body["direction"] as? String == "outgoing",
                   ["dialing", "connecting", "active"].contains(stateStr) {
                    commandMailbox.confirmDial(requestID: requestID, generation: envelope.generation)
                }
                if stateStr == "ended" {
                    var fields: [String: String] = [
                        "generation": String(envelope.generation),
                        "direction": body["direction"] as? String ?? ""
                    ]
                    if let code = body["disconnect_code"] as? Int {
                        fields["disconnect_code"] = String(code)
                    }
                    if let reason = body["disconnect_reason"] as? String, !reason.isEmpty {
                        fields["disconnect_reason"] = String(reason.prefix(64))
                    }
                    traceConnectionEvent(
                        phase: "call_ended_detail",
                        title: "Android Telecom call disconnect cause",
                        fields: fields
                    )
                }
                let dcCode = (body["disconnect_code"] as? NSNumber)?.intValue
                let dcReason = (body["disconnect_reason"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
                onEvent?(VoBLEAndroidEvent(
                    callID: envelope.callID, generation: envelope.generation,
                    direction: body["direction"] as? String ?? "", state: stateStr,
                    number: body["number"] as? String ?? "",
                    slotIndex: (body["slot_index"] as? Int).flatMap { $0 >= 0 ? $0 : nil },
                    disconnectCode: dcCode,
                    disconnectReason: dcReason?.isEmpty == false ? dcReason : nil))
            } else if envelope.command == "peer_disconnecting" {
                radio.extendBackgroundWake(seconds: 6.5)
                traceConnectionEvent(phase: "peer_disconnecting", title: "Android Bluetooth turning off")
                // Invalidate presentation immediately, and arm a 2.5s safety watchdog:
                // if Android's radio powers off silently without firing didDisconnect/didModifyServices,
                // cleanly exit stale `.ready` (without saving broken handles) and re-arm OS auto-reconnect + scan!
                peerRadioStopping = true
                radio.extendBackgroundWake(seconds: 7)
                onPeerDisconnecting?()
                if enabled && !BridgeUserConnection.paused { radio.rearmScan() }
                peerRadioStoppingRecoveryTask?.cancel()
                let stoppingRev = connectionRevision
                peerRadioStoppingRecoveryTask = Task { @MainActor [weak self] in
                    do { try await Task.sleep(for: .milliseconds(2_500)) } catch { return }
                    guard !Task.isCancelled, let self,
                          self.peerRadioStopping,
                          self.connectionRevision == stoppingRev else { return }
                    self.peerRadioStoppingRecoveryTask = nil
                    self.recoverFromPeerRadioRestart(reason: "Android Bluetooth off timeout")
                }
            } else if envelope.command == "metrics_update" {
                // Piggyback proximity sampling on Android pushes, never a separate
                // repeating wake. The cellular SIM levels are in the push itself.
                if applicationIsBackground && eventDrivenStandby,
                   !CallKitController.shared.managesCurrentCall,
                   ProcessInfo.processInfo.systemUptime - lastProximitySample >= 45 {
                    lastProximitySample = ProcessInfo.processInfo.systemUptime
                    peripheral?.readRSSI()
                }
                consecutiveMetadataFailures = 0
                var updated = false
                let firstReading = !hasCurrentRadioMetrics
                if let identity = authenticatedIdentity,
                   let data = try? JSONSerialization.data(withJSONObject: body) {
                    if let current = deviceInformation,
                       let merged = try? AndroidAgentMetadata.mergingMetrics(data, expectedID: identity, into: current) {
                        lastMetricsUpdateAt = Date()
                        metricsReceivedSessionID = sessionID
                        if firstReading || !merged.isVisuallyEquivalent(to: current)
                            || Self.needsBatteryTimestampRefresh(from: current, to: merged) {
                            deviceInformation = merged
                            Self.saveCachedDeviceInformation(merged)
                            updated = true
                        }
                    } else if let decoded = try? AndroidAgentMetadata.decode(data, expectedID: identity) {
                        lastMetricsUpdateAt = Date()
                        metricsReceivedSessionID = sessionID
                        if firstReading || decoded != deviceInformation {
                            deviceInformation = decoded
                            Self.saveCachedDeviceInformation(decoded)
                            updated = true
                        }
                    }
                }
                if applicationIsBackground && eventDrivenStandby && (updated || hasCurrentRadioMetrics) {
                    // Cover Combine delivery and ActivityKit staleDate sliding before iOS suspends.
                    radio.extendBackgroundWake(seconds: updated ? 1.8 : 1.2)
                }
                if firstReading && hasCurrentRadioMetrics { onFreshRadioSnapshot?() }
                else if !updated && hasCurrentRadioMetrics { onKeepalive?() }
            } else if envelope.command == "sms_event" {
                radio.extendBackgroundWake(seconds: 6.0)
                let sentAt = Date(timeIntervalSince1970: Double(timestamp) / 1_000)
                let transportMS = Int(Date().timeIntervalSince(sentAt) * 1_000)
                let deliveryID = body["delivery_id"] as? String ?? ""
                traceConnectionEvent(phase: "sms_gatt_received", title: "Authenticated VoBLE SMS received",
                    fields: ["transport_ms": String(transportMS)])
                onSMS?(VoBLEAndroidSMS(
                    sender: body["sender"] as? String ?? "",
                    content: body["content"] as? String ?? "",
                    timestamp: body["timestamp"] as? String ?? "",
                    deliveryID: deliveryID,
                    simSlot: body["sim_slot"] as? String ?? ""))
                if !deliveryID.isEmpty {
                    Task { @MainActor [weak self] in
                        guard let self, self.state == .ready else { return }
                        _ = try? await self.send(
                            command: "sms_ack", callID: "", generation: 0,
                            fields: ["number": deliveryID, "delivery_id": deliveryID],
                            timeout: .seconds(4)
                        )
                    }
                }
            }
        } catch { errorMessage = error.localizedDescription }
    }

    private func failPending(with error: Error) {
        commandMailbox.cancelAll(with: error)
    }
    private func authenticationMessage(nonce: Data, timestampMillis: Int64, payload: Data) -> Data {
        var result = Data([UInt8(truncatingIfNeeded: nonce.count >> 8), UInt8(truncatingIfNeeded: nonce.count)])
        result.append(nonce); var timestamp = UInt64(bitPattern: timestampMillis).bigEndian
        withUnsafeBytes(of: &timestamp) { result.append(contentsOf: $0) }; result.append(payload); return result
    }
    private func randomData(count: Int) throws -> Data {
        var data = Data(count: count)
        let status = data.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, count, $0.baseAddress!) }
        guard status == errSecSuccess else { throw VoBLECentralError.authenticationFailed }; return data
    }
    private func encodeBase64(_ data: Data) -> String {
        data.base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    private func decodeBase64(_ input: String?) -> Data? {
        guard var value = input else { return nil }
        value = value.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        value += String(repeating: "=", count: (4 - value.count % 4) % 4); return Data(base64Encoded: value)
    }
}

extension VoBLECentralController: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        // Restoration can arrive before the manager finishes leaving .unknown.
        if central.state == .unknown || central.state == .resetting { return }
        deferredConnectTask?.cancel(); deferredConnectTask = nil
        consecutiveEncryptionFailures = 0
        connectCooldownUntil = .distantPast
        staleHandleCooldownUntil = .distantPast
        staleHandleErrorCount = 0
        if central.state != .poweredOn {
            cancellationObservationTask?.cancel(); cancellationObservationTask = nil
            reconnectBarrier = VoBLEReconnectBarrier()
            queuedPeer = nil
            rapidDisconnectCount = 0
            if peripheral != nil { failPending(with: VoBLECentralError.disconnected); onDisconnected?() }
            resetConnection()
            staleNotifiableCharacteristics.removeAll()
        } else if peripheral == nil {
            rapidDisconnectCount = 0
            reconnectBarrier = VoBLEReconnectBarrier()
            staleNotifiableCharacteristics.removeAll()
        }
        guard enabled else { return }
        central.state == .poweredOn ? restoreOrScan() : apply(.bluetoothUnavailable)
    }
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        guard enabled else { return }
        let restored = (dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? [])
            .filter { PairedAndroidDeviceStore.permitsPeripheral($0.identifier.uuidString) }
        if let value = restored.first(where: { $0.state == .connected })
            ?? restored.first(where: { $0.state == .connecting }) {
            // Adopt the OS object, not a separately retrieved/cached instance.
            // It remains unavailable for dialing until fresh GATT authentication.
            resetConnection()
            peripheral = value; value.delegate = self
            lastConnectAttemptAt = Date()
            apply(.restored(value.identifier))
        } else if let disconnected = restored.first {
            // Restored peripheral dropped before wake; re-arm OS auto-reconnect immediately.
            targetPeripheralID = disconnected.identifier
            radio.attach(self, peripheralID: disconnected.identifier)
            if radio.poweredOn && !BridgeUserConnection.paused {
                connect(disconnected, restored: true)
            }
        }
        restoreOrScan()
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard enabled, reconnectBarrier.permitsConnection,
              targetPeripheralID == nil || targetPeripheralID == peripheral.identifier else { return }
        let rssiValue = RSSI.intValue
        if rssiValue < 0 && rssiValue != 127 {
            lastDiscoveredRSSI[peripheral.identifier] = rssiValue
            if self.peripheral === peripheral && state == .ready {
                recordRSSI(rssiValue)
            }
        }
        let peer = VoBLEDiscoveredPeer(id: peripheral.identifier,
            name: (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? peripheral.name ?? "iTamas Android",
            signal: rssiValue)
        if let index = discoveredPeers.firstIndex(where: { $0.id == peer.id }) {
            if discoveredPeers[index] != peer { discoveredPeers[index] = peer }
        }
        else { discoveredPeers.append(peer) }
        if ownsRadio, self.peripheral == nil,
           (PairedAndroidDeviceStore.permitsPeripheral(peer.id.uuidString) || explicitPairingPeripheral == peer.id) {
            connect(peripheral, restored: false)
        }
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        // The hub may have been recreated before the pending connection callback.
        if enabled, !BridgeUserConnection.paused, reconnectBarrier.permitsConnection,
           self.peripheral == nil, targetPeripheralID == peripheral.identifier,
           PairedAndroidDeviceStore.permitsPeripheral(peripheral.identifier.uuidString) {
            self.peripheral = peripheral
            peripheral.delegate = self
            apply(.restored(peripheral.identifier))
        }
        if enabled, self.peripheral === peripheral, state == .connected || state == .authenticating || state == .ready {
            return // Already adopted by willRestoreState.
        }
        guard enabled, reconnectBarrier.permitsConnection, self.peripheral === peripheral else {
            localCancelRequested = true
            central.cancelPeripheralConnection(peripheral)
            traceConnectionEvent(phase: "connect_guard_cancelled", title: "VoBLE connection is locally cancelled")
            return
        }
        connectionTimeoutTask?.cancel(); connectionTimeoutTask = nil
        deferredConnectTask?.cancel(); deferredConnectTask = nil
        consecutiveEncryptionFailures = 0
        connectCooldownUntil = .distantPast
        systemReconnecting = false
        traceConnectionEvent(phase: "connected", title: "VoBLE is connected")
        apply(.connected)
        let staleSubscriptions = staleNotifiableCharacteristics
            .filter { $0.0 == peripheral.identifier }
            .map { $0.1 }
        staleNotifiableCharacteristics.removeAll { $0.0 == peripheral.identifier }
        if staleSubscriptions.isEmpty {
            peripheral.discoverServices([Self.serviceUUID])
            return
        }
        // After Android Bluetooth is toggled, iOS may believe the old CCCDs
        // are still enabled and skip writing them to the new GATT server.
        // Clear those subscriptions, then rediscover before beginning the
        // saved-key authentication handshake.
        traceConnectionEvent(phase: "reconnect_cccd_reset", title: "Reset Bluetooth notification subscriptions",
            fields: ["count": String(staleSubscriptions.count)])
        pendingStaleUnsubscriptions = staleSubscriptions.map { (peripheral.identifier, $0) }
        staleUnsubscriptionPeripheralID = peripheral.identifier
        let resetRevision = connectionRevision
        for characteristic in staleSubscriptions {
            peripheral.setNotifyValue(false, for: characteristic)
        }
        let timeout = DispatchWorkItem { [weak self, weak peripheral] in
            guard let self, let peripheral,
                  self.connectionRevision == resetRevision,
                  self.staleUnsubscriptionPeripheralID == peripheral.identifier,
                  self.acceptsCallback(from: peripheral) else { return }
            let pendingCount = self.pendingStaleUnsubscriptions.count
            if pendingCount > 0 {
                self.traceConnectionEvent(phase: "reconnect_cccd_reset_timeout",
                    title: "Continuing GATT discovery after notification reset timeout",
                    fields: ["pending": String(pendingCount)], isFailure: true)
                self.pendingStaleUnsubscriptions.removeAll()
            }
            self.finishStaleUnsubscriptionReset(for: peripheral, timedOut: true)
        }
        staleUnsubscriptionTimeout = timeout
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250), execute: timeout)
    }

    private func finishStaleUnsubscriptionReset(for peripheral: CBPeripheral, timedOut: Bool = false) {
        guard staleUnsubscriptionPeripheralID == peripheral.identifier,
              pendingStaleUnsubscriptions.isEmpty,
              acceptsCallback(from: peripheral) else { return }
        staleUnsubscriptionTimeout?.cancel(); staleUnsubscriptionTimeout = nil
        staleUnsubscriptionPeripheralID = nil
        // On CCCD reset timeout, perform wildcard service discovery (`nil`) so CoreBluetooth
        // refreshes its GATT table instead of reading stale cached handles for `[Self.serviceUUID]`.
        peripheral.discoverServices(timedOut ? nil : [Self.serviceUUID])
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        if reconnectBarrier.finish(peripheral.identifier) { continueAfterCancellation(); return }
        guard self.peripheral === peripheral else { return }
        if let nsError = error as NSError?, nsError.domain == CBErrorDomain,
           nsError.code == 15 || nsError.code == 14 {
            consecutiveEncryptionFailures += 1
            let backoff: TimeInterval = consecutiveEncryptionFailures == 1 ? 1.5
                : (consecutiveEncryptionFailures == 2 ? 3.0
                : (consecutiveEncryptionFailures == 3 ? 5.0 : 8.0))
            connectCooldownUntil = Date().addingTimeInterval(backoff)
            radio.cancel(peripheralID: peripheral.identifier)
        }
        traceConnectionEvent(
            phase: "connect_failed",
            title: "VoBLE Connection Failed",
            fields: errorFields(error),
            isFailure: true
        )
        resetConnection()
        apply(.disconnected(error?.localizedDescription ?? "Bluetooth Connection Failed")); if enabled { restoreOrScan() }
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        error: Error?) {
        handleDisconnect(peripheral: peripheral, error: error, isReconnecting: false)
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        timestamp: CFAbsoluteTime, isReconnecting: Bool, error: Error?) {
        handleDisconnect(peripheral: peripheral, error: error, isReconnecting: isReconnecting)
    }
    private func handleDisconnect(peripheral: CBPeripheral, error: Error?, isReconnecting: Bool) {
        if reconnectBarrier.finish(peripheral.identifier) { continueAfterCancellation(); return }
        guard self.peripheral === peripheral else { return }
        let wasConnecting = state == .connecting
        let localCancel = localCancelRequested
        localCancelRequested = false
        let quickDrop = Date().timeIntervalSince(lastConnectAttemptAt) < 2.2
        let isActiveExplicitPairing = explicitPairingPeripheral == peripheral.identifier && state != .ready
        if (wasConnecting || (quickDrop && state != .ready)) && !isReconnecting && !localCancel {
            rapidDisconnectCount = min(5, rapidDisconnectCount + 1)
            consecutiveEncryptionFailures = min(4, consecutiveEncryptionFailures + 1)
            let backoff: TimeInterval
            if isActiveExplicitPairing && rapidDisconnectCount <= 3 {
                backoff = 0.55
            } else if applicationIsBackground {
                // In background, arm timeless OS auto-reconnect immediately without waiting behind
                // a long timer that would freeze when iOS suspends the app.
                backoff = 0.0
            } else {
                backoff = rapidDisconnectCount == 1 ? 0.65 : 1.5
            }
            connectCooldownUntil = backoff > 0 ? Date().addingTimeInterval(backoff) : .distantPast
            if peripheral.state != .disconnected {
                radio.cancel(peripheralID: peripheral.identifier)
            }
        }
        traceConnectionEvent(
            phase: "disconnected",
            title: "VoBLE connection disconnected",
            fields: [
                "is_reconnecting": isReconnecting ? "true" : "false",
                "local_cancel": localCancel ? "true" : "false"
            ].merging(errorFields(error)) { _, new in new },
            isFailure: error != nil
        )
        failPending(with: VoBLECentralError.disconnected)
        // Native automatic reconnect still targets this same peripheral. Keep
        // its reference so didConnect can rediscover and authenticate it.
        let discardOldHandles = peerRadioStopping
        resetConnection(keepingPeripheral: isReconnecting, saveStaleHandles: !discardOldHandles)
        if discardOldHandles { staleNotifiableCharacteristics.removeAll() }
        onDisconnected?()
        if isReconnecting {
            systemReconnecting = true
            lastConnectAttemptAt = Date()
            apply(.restored(peripheral.identifier))
            // Keep shared scanning active even during OS auto-reconnect so rotated BLE
            // addresses (e.g. after Android Bluetooth toggle) are immediately discovered.
            if enabled && !BridgeUserConnection.paused {
                radio.extendBackgroundWake(seconds: 10)
                if !discardOldHandles { radio.rearmScan() }
                // A stale OS reconnect can survive an Android radio reset without
                // another discovery callback. Repair once, then leave BLE armed.
                let revision = connectionRevision
                connectionTimeoutTask = Task { @MainActor [weak self, weak peripheral] in
                    do { try await Task.sleep(for: .seconds(7)) } catch { return }
                    guard let self, let peripheral, !Task.isCancelled, self.enabled,
                          self.connectionRevision == revision, self.systemReconnecting,
                          self.peripheral === peripheral, self.state == .connecting,
                          self.radio.poweredOn, !BridgeUserConnection.paused,
                          self.pendingSAS == nil, self.addressRecoveryIdentity == nil,
                          PairedAndroidDeviceStore.permitsPeripheral(peripheral.identifier.uuidString)
                    else { return }
                    self.radio.rearmScan()
                    if peripheral.state == .connected {
                        self.restoreOrScan()
                    } else if peripheral.state == .disconnected {
                        self.connect(peripheral, restored: false, forceReconnect: true)
                    } else if !self.applicationIsBackground {
                        self.scheduleConnectionTimeout(for: peripheral)
                    }
                }
            }
        }
        else {
            apply(.disconnected(error?.localizedDescription))
            if enabled {
                if applicationIsBackground {
                    radio.extendBackgroundWake(seconds: 4.5)
                }
                if isActiveExplicitPairing, !localCancel, rapidDisconnectCount <= 3,
                   !BridgeUserConnection.paused {
                    let retryID = peripheral.identifier
                    deferredConnectTask?.cancel()
                    deferredConnectTask = Task { @MainActor [weak self] in
                        try? await Task.sleep(for: .milliseconds(700))
                        guard !Task.isCancelled, let self, self.enabled, !BridgeUserConnection.paused,
                              self.explicitPairingPeripheral == retryID,
                              self.peripheral == nil,
                              let target = self.radio.peripheral(retryID) else { return }
                        self.deferredConnectTask = nil
                        self.connect(target, restored: false, forceReconnect: true)
                    }
                }
                restoreOrScan()
            }
        }
    }

    private func traceConnectionEvent(
        phase: String,
        title: String,
        fields: [String: String] = [:],
        isFailure: Bool = false
    ) {
        Task { await AgentVerboseTraceRecorder.shared.recordEvent(
            source: "ios", category: "voble", phase: phase,
            title: title, fields: fields, isFailure: isFailure) }
    }

    /// Keep only stable error domains and numeric codes. Never include a
    /// peripheral UUID, address, pairing material or free-form CB error text.
    private func errorFields(_ error: Error?) -> [String: String] {
        guard let error else { return ["error_domain": "none", "error_code": "0"] }
        let value = error as NSError
        let allowed: Set<String> = [
            "CBErrorDomain", "CBATTErrorDomain", "NSOSStatusErrorDomain",
            "NSPOSIXErrorDomain", "NSCocoaErrorDomain"
        ]
        return [
            "error_domain": allowed.contains(value.domain) ? value.domain : "other",
            "error_code": String(value.code)
        ]
    }
}

extension VoBLECentralController: @preconcurrency CBPeripheralDelegate {
    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        guard acceptsCallback(from: peripheral) else { return }
        if peerRadioStopping {
            recoverFromPeerRadioRestart(reason: "Service changed during Android radio shutdown")
            return
        }
        if state == .ready, !invalidatedServices.isEmpty,
           !invalidatedServices.contains(where: { $0.uuid == Self.serviceUUID }) { return }
        traceConnectionEvent(phase: "services_invalidated", title: "VoBLE GATT cache invalidated — refreshing")
        staleNotifiableCharacteristics.removeAll { $0.0 == peripheral.identifier }
        pendingStaleUnsubscriptions.removeAll()
        staleUnsubscriptionTimeout?.cancel(); staleUnsubscriptionTimeout = nil
        staleUnsubscriptionPeripheralID = nil
        discoveryRetries = 0
        serviceDiscoveryRetries = 0
        // Only a completed handshake clears the stale database backoff.
        audioSubscribeRetries = 0
        bondSubscribeRetries = 0
        invalidateServices()
        let refreshRev = connectionRevision
        // Give Android's synchronous removeService + addService 200ms to finish committing
        // on the native GATT thread before rediscovering so characteristics are 100% present.
        DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(200)) { [weak self, weak peripheral] in
            guard let self, let peripheral,
                  self.connectionRevision == refreshRev,
                  self.acceptsCallback(from: peripheral),
                  peripheral.state == .connected else { return }
            peripheral.discoverServices([Self.serviceUUID])
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard acceptsCallback(from: peripheral), state == .connected else { return }
        if let error {
            if VoBLEDiscoveryRecovery.stale(error as NSError) {
                traceConnectionEvent(phase: "gatt_database_stale", title: "Discarding invalid Bluetooth service",
                                     fields: errorFields(error), isFailure: true)
                recycleInvalidDatabase()
                return
            }
            if explicitPairingPeripheral == peripheral.identifier,
               serviceDiscoveryRetries < 4, enabled, !BridgeUserConnection.paused {
                serviceDiscoveryRetries += 1
                let retryRev = connectionRevision
                let delayMs = min(800, 300 + serviceDiscoveryRetries * 150)
                traceConnectionEvent(phase: "pairing_service_discovery_retry",
                    title: "Retrying service discovery while initial OS bonding completes",
                    fields: ["attempt": String(serviceDiscoveryRetries)].merging(errorFields(error)) { _, new in new })
                Task { @MainActor [weak self, weak peripheral] in
                    try? await Task.sleep(for: .milliseconds(delayMs))
                    guard let self, let peripheral, self.enabled, !BridgeUserConnection.paused,
                          self.connectionRevision == retryRev,
                          self.acceptsCallback(from: peripheral),
                          peripheral.state == .connected else { return }
                    peripheral.discoverServices([Self.serviceUUID])
                }
                return
            }
            apply(.authenticationFailed(error.localizedDescription)); return
        }
        guard let service = peripheral.services?.first(where: { $0.uuid == Self.serviceUUID }) else {
            // When Android Bluetooth toggles back ON, iOS can reconnect ~50-200ms before
            // Android finishes registering the GATT service. Retry discovery instead of
            // tearing down the link in an infinite reconnect loop.
            if enabled && !BridgeUserConnection.paused {
                guard serviceDiscoveryRetries < 5 else {
                    recycleInvalidDatabase()
                    return
                }
                let revision = connectionRevision
                serviceDiscoveryRetries += 1
                let delayMs = min(600, 200 + serviceDiscoveryRetries * 100)
                Task { @MainActor [weak self, weak peripheral] in
                    try? await Task.sleep(for: .milliseconds(delayMs))
                    guard let self, let peripheral, self.enabled, !BridgeUserConnection.paused,
                          self.connectionRevision == revision, self.state == .connected,
                          self.currentService == nil,
                          self.acceptsCallback(from: peripheral),
                          peripheral.state == .connected else { return }
                    peripheral.discoverServices([Self.serviceUUID])
                }
                return
            }
            apply(.authenticationFailed("No iTamas Bluetooth service found")); return
        }
        serviceDiscoveryRetries = 0
        currentService = service
        peripheral.discoverCharacteristics([Self.capabilityUUID, Self.pairingUUID, Self.controlRXUUID,
                Self.controlTXUUID, Self.audioUplinkUUID, Self.audioDownlinkUUID, Self.diagnosticsUUID], for: service)
    }
    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard acceptsCallback(from: peripheral), state == .connected, currentService === service else { return }
        if let error {
            if VoBLEDiscoveryRecovery.stale(error as NSError) {
                traceConnectionEvent(phase: "gatt_database_stale", title: "Discarding invalid Bluetooth service",
                                     fields: errorFields(error), isFailure: true)
                recycleInvalidDatabase()
                return
            }
            if explicitPairingPeripheral == peripheral.identifier,
               bondSubscribeRetries < 4, enabled, !BridgeUserConnection.paused {
                bondSubscribeRetries += 1
                let retryRev = connectionRevision
                traceConnectionEvent(phase: "pairing_char_discovery_retry",
                    title: "Retrying characteristic discovery while initial OS bonding completes",
                    fields: ["attempt": String(bondSubscribeRetries)].merging(errorFields(error)) { _, new in new })
                Task { @MainActor [weak self, weak peripheral, weak service] in
                    try? await Task.sleep(for: .milliseconds(400))
                    guard let self, let peripheral, let service, self.enabled, !BridgeUserConnection.paused,
                          self.connectionRevision == retryRev,
                          self.acceptsCallback(from: peripheral),
                          peripheral.state == .connected else { return }
                    peripheral.discoverCharacteristics([Self.capabilityUUID, Self.pairingUUID, Self.controlRXUUID,
                Self.controlTXUUID, Self.audioUplinkUUID, Self.audioDownlinkUUID, Self.diagnosticsUUID], for: service)
                }
                return
            }
            apply(.authenticationFailed(error.localizedDescription)); return
        }
        pairing = nil; controlRX = nil; controlTX = nil; audioUplink = nil; audioDownlink = nil
        let required: [(CBUUID, CBCharacteristicProperties, String)] = [
            (Self.pairingUUID, [.write, .indicate], "Pair"),
            (Self.controlRXUUID, .write, "Control the reception"),
            (Self.controlTXUUID, .indicate, "Control Notice"),
            (Self.audioUplinkUUID, .writeWithoutResponse, "Audio upside"),
            (Self.audioDownlinkUUID, .notify, "Audio Downside")
        ]
        let values = service.characteristics ?? []
        let missing = required.compactMap { uuid, properties, name in
            values.contains(where: { $0.uuid == uuid && $0.properties.contains(properties) }) ? nil : name
        }
        guard missing.isEmpty else {
            let attempt = discoveryRetries + 1
            let foundCount = values.count
            Task { await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "APP", category: "bluetooth", phase: "service_discovery",
                title: "VoBLE Service Discovery",
                fields: ["attempt": String(attempt), "found_count": String(foundCount), "missing": missing.joined(separator: ",")],
                isFailure: true
            ) }
            if discoveryRetries < 2 {
                let retries = discoveryRetries + 1
                invalidateServices()
                discoveryRetries = retries
                // Wildcard nil service discovery bypasses CoreBluetooth's single-UUID cached empty service.
                Task { [weak self, weak peripheral] in
                    try? await Task.sleep(nanoseconds: UInt64(retries) * 300_000_000)
                    guard let self, let peripheral, self.acceptsCallback(from: peripheral),
                          self.discoveryRetries == retries, self.currentService == nil,
                          peripheral.state == .connected else { return }
                    peripheral.discoverServices(nil)
                }
            } else {
                recycleInvalidDatabase()
            }
            return
        }
        discoveredRequiredCharacteristics = true
        for value in service.characteristics ?? [] {
            switch value.uuid {
            case Self.capabilityUUID: capability = value
            case Self.pairingUUID: pairing = value
            case Self.controlRXUUID: controlRX = value
            case Self.controlTXUUID: controlTX = value
            case Self.audioUplinkUUID: audioUplink = value
            case Self.audioDownlinkUUID: audioDownlink = value
            case Self.diagnosticsUUID: diagnostics = value
            default: break
            }
        }
        guard let pairingChar = pairing, controlRX != nil, controlTX != nil, audioUplink != nil, audioDownlink != nil else {
            apply(.authenticationFailed("iTamas Bluetooth feature is incomplete")); return
        }
        // Subscribe to pairing FIRST so stale handles fail cleanly once, AND handle restored
        // background peripherals where CoreBluetooth preserved `isNotifying == true` across relaunch!
        peripheral.setNotifyValue(true, for: pairingChar)
        apply(.characteristicsReady)
        if pairingChar.isNotifying {
            let rev = connectionRevision
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(150)) { [weak self, weak peripheral, weak pairingChar] in
                guard let self, let peripheral, let pairingChar,
                      self.connectionRevision == rev,
                      self.acceptsCallback(from: peripheral),
                      peripheral.state == .connected,
                      !self.pairingSubscribed,
                      pairingChar.isNotifying else { return }
                self.pairingSubscribed = true
                if let controlTX = self.controlTX {
                    if controlTX.isNotifying { self.apply(.controlSubscription(true)) }
                    peripheral.setNotifyValue(true, for: controlTX)
                }
                if let audioDownlink = self.audioDownlink {
                    peripheral.setNotifyValue(true, for: audioDownlink)
                }
                if let capability = self.capability { peripheral.readValue(for: capability) }
                self.beginPairingIfPossible()
            }
        }
        beginPairingIfPossible()
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        if staleUnsubscriptionPeripheralID == peripheral.identifier,
           let index = pendingStaleUnsubscriptions.firstIndex(where: {
               $0.0 == peripheral.identifier && $0.1 === characteristic
           }) {
            if let error {
                traceConnectionEvent(phase: "reconnect_cccd_reset_failed",
                    title: "Could not clear stale Bluetooth notification subscription",
                    fields: errorFields(error), isFailure: true)
                // If ATT handles are already invalid after an Android BT toggle, abort the
                // remaining stale unsubscriptions immediately instead of stalling for 250ms.
                pendingStaleUnsubscriptions.removeAll()
                finishStaleUnsubscriptionReset(for: peripheral)
                return
            }
            pendingStaleUnsubscriptions.remove(at: index)
            finishStaleUnsubscriptionReset(for: peripheral)
            return
        }
        guard acceptsCallback(from: peripheral) else { return }
        guard VoBLECharacteristicCallbackPolicy.accepts(characteristic,
            current: [pairing, controlTX, audioDownlink, diagnostics]) else { return }
        if let error {
            // Non-essential characteristics (e.g. diagnostics or audio during idle setup)
            // must never tear down authentication if iOS had a stale handle after an Android BT toggle.
            guard characteristic === pairing || characteristic === controlTX else {
                if characteristic === audioDownlink, audioSubscribeRetries < 3 {
                    audioSubscribeRetries += 1
                    let retryRev = connectionRevision
                    traceConnectionEvent(phase: "audio_subscribe_retry",
                        title: "Retrying VoBLE downlink audio subscription",
                        fields: ["attempt": String(audioSubscribeRetries)].merging(errorFields(error)) { _, new in new })
                    DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(250)) { [weak self, weak peripheral, weak characteristic] in
                        guard let self, let peripheral, let characteristic,
                              self.connectionRevision == retryRev,
                              self.acceptsCallback(from: peripheral),
                              peripheral.state == .connected else { return }
                        peripheral.setNotifyValue(true, for: characteristic)
                    }
                    return
                }
                traceConnectionEvent(phase: "optional_subscribe_ignored",
                    title: "Ignored optional characteristic subscription error",
                    fields: errorFields(error))
                return
            }
            let value = error as NSError
            if VoBLEDiscoveryRecovery.stale(value) || (value.domain == CBATTErrorDomain && value.code == CBATTError.Code.unlikelyError.rawValue) {
                recoverFromWritePermissionError(characteristic: characteristic, error: error)
            } else if ((value.domain == CBATTErrorDomain
                        && (value.code == CBATTError.Code.insufficientAuthentication.rawValue
                            || value.code == CBATTError.Code.insufficientEncryption.rawValue))
                        || explicitPairingPeripheral == peripheral.identifier),
                      bondSubscribeRetries < 4 {
                bondSubscribeRetries += 1
                let retryRev = connectionRevision
                traceConnectionEvent(phase: "bond_subscribe_retry",
                    title: "Retrying GATT subscription while OS bonding completes",
                    fields: ["attempt": String(bondSubscribeRetries)].merging(errorFields(error)) { _, new in new })
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(400)) { [weak self, weak peripheral, weak characteristic] in
                    guard let self, let peripheral, let characteristic,
                          self.connectionRevision == retryRev,
                          self.acceptsCallback(from: peripheral),
                          peripheral.state == .connected else { return }
                    peripheral.setNotifyValue(true, for: characteristic)
                }
            } else { apply(.authenticationFailed(error.localizedDescription)) }
            return
        }
        if characteristic === pairing {
            bondSubscribeRetries = 0
            pairingSubscribed = characteristic.isNotifying
            if pairingSubscribed {
                // ALWAYS subscribe controlTX & audioDownlink unconditionally — on a restored
                // background peripheral (`willRestoreState`), `controlTX.isNotifying` is already true;
                // skipping setNotifyValue prevented `apply(.controlSubscription(true))` and caused HANDSHAKE_TIMEOUT!
                if let controlTX {
                    if controlTX.isNotifying { apply(.controlSubscription(true)) }
                    peripheral.setNotifyValue(true, for: controlTX)
                }
                if let audioDownlink {
                    peripheral.setNotifyValue(true, for: audioDownlink)
                }
                if let capability { peripheral.readValue(for: capability) }
            }
            beginPairingIfPossible()
        }
        else if characteristic === controlTX { apply(.controlSubscription(characteristic.isNotifying)) }
    }
    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard acceptsCallback(from: peripheral) else { return }
        guard error == nil, let value = characteristic.value else { return }
        if characteristic === pairing {
            radio.extendBackgroundWake(seconds: 6.0)
        }
        do {
            if characteristic === pairing, let message = try pairingReassembler.append(value) {
                guard message.type == .pairing else { throw VoBLECentralError.invalidResponse }; enqueuePairingMessage(message.payload)
            } else if characteristic === controlTX, let message = try controlReassembler.append(value) {
                guard message.type == .control else { throw VoBLECentralError.invalidResponse }; handleControlMessage(message.payload)
            } else if characteristic === audioDownlink {
                onAudioDownlinkFragment?(value)
            }
        } catch { errorMessage = error.localizedDescription }
    }
    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard acceptsCallback(from: peripheral) else { return }
        guard !writeBatches.isEmpty else { return }
        guard writeBatches.first?.characteristic === characteristic else { return }
        if let error {
            let nsError = error as NSError
            if state == .ready {
                traceConnectionEvent(phase: "write_failed_reconnecting", title: "VoBLE active link write rejected",
                    fields: errorFields(error), isFailure: true)
                writeBatches.removeAll()
                if VoBLEDiscoveryRecovery.stale(nsError) {
                    recoverFromWritePermissionError(characteristic: characteristic, error: error)
                } else {
                    recoverFromStaleReadyConnection(reason: "Bluetooth session expired. Reconnecting…")
                }
            } else if VoBLEDiscoveryRecovery.stale(nsError) {
                recoverFromWritePermissionError(characteristic: characteristic, error: error)
            } else if explicitPairingPeripheral == peripheral.identifier,
                      characteristic === pairing, bondSubscribeRetries < 3 {
                bondSubscribeRetries += 1
                let retryRev = connectionRevision
                traceConnectionEvent(phase: "pairing_write_retry",
                    title: "Retrying initial pairing write while OS bonding settles",
                    fields: ["attempt": String(bondSubscribeRetries)].merging(errorFields(error)) { _, new in new })
                DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(400)) { [weak self, weak peripheral] in
                    guard let self, let peripheral,
                          self.connectionRevision == retryRev,
                          self.acceptsCallback(from: peripheral),
                          peripheral.state == .connected else { return }
                    self.writeNext()
                }
            } else {
                traceConnectionEvent(phase: "write_failed", title: "VoBLE GATT write failed",
                    fields: errorFields(error), isFailure: true)
                writeBatches.removeAll()
                failAuthentication(error.localizedDescription)
            }
            return
        }
        writeBatches[0].index += 1
        if writeBatches[0].index >= writeBatches[0].fragments.count { writeBatches.removeFirst() }
        writeNext()
    }
    func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        guard acceptsCallback(from: peripheral) else { return }
        onReadyToSendAudio?()
    }

    private func recordRSSI(_ rssiValue: Int) {
        guard rssiValue < 0 && rssiValue != 127 else { return }
        lastProximitySample = ProcessInfo.processInfo.systemUptime
        let level = BluetoothProximitySignal.level(forRSSI: rssiValue)
        let levelChanged = bluetoothSignalLevel != level
        if levelChanged { bluetoothSignalLevel = level }
        // Only publish raw dBm when signal bars change or delta >= 5 dBm to stop 3-second full-app UI churn!
        if bluetoothRSSI == nil || levelChanged || abs((bluetoothRSSI ?? rssiValue) - rssiValue) >= 5 {
            bluetoothRSSI = rssiValue
        }
    }

    func peripheral(_ peripheral: CBPeripheral, didReadRSSI RSSI: NSNumber, error: Error?) {
        guard acceptsCallback(from: peripheral), error == nil else { return }
        recordRSSI(RSSI.intValue)
    }
}
