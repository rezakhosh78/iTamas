import Combine
import Foundation
import CoreBluetooth
import UIKit

@MainActor
final class VoBLEDeviceSession {
    let central: VoBLECentralController
    let media: VoBLEGATTMediaTransport
    let audio: VoBLEAudioEngine
    let calls: VoBLECallCoordinator

    init(central: VoBLECentralController) {
        self.central = central
        media = VoBLEGATTMediaTransport(writer: central)
        audio = VoBLEAudioEngine(transport: media)
        calls = VoBLECallCoordinator(central: central, media: media, audio: audio)
    }
}

enum VoBLEAutoReconnectPolicy {
    static func delay(forAttempt attempt: Int) -> TimeInterval {
        switch attempt {
        case ...1: return 0.45
        case 2: return 0.9
        case 3: return 1.6
        case 4: return 2.8
        default: return 4.5
        }
    }

    static func shouldReconnect(
        enabled: Bool, known: Bool, selected: Bool,
        state: VoBLEConnectionState
    ) -> Bool {
        guard enabled, known, selected else { return false }
        switch state {
        // A normal Bluetooth power cycle returns the controller to scanning,
        // not failed. Keep a retry alive as well as the shared discovery scan;
        // the selected, already paired identity remains the only target.
        case .stopped, .bluetoothUnavailable, .scanning, .failed: return true
        default: return false
        }
    }
}

@MainActor
final class VoBLEDeviceHub: ObservableObject, VoBLECentralControlling {
    let radio: VoBLERadioController
    let placeholder: VoBLEDeviceSession
    @Published private(set) var selectedPeripheralID: UUID?
    private(set) var sessions: [UUID: VoBLEDeviceSession] = [:]
    var onSessionCreated: ((VoBLEDeviceSession) -> Void)?
    var onCallEvent: ((DeviceCallEvent) -> Void)?
    private let pairingStore: any VoBLEPairingStoring
    private let knownPeripheral: (UUID) -> Bool
    private let knownRecoveryAgent: (String) -> Bool
    private var observations: [UUID: Set<AnyCancellable>] = [:]
    private var radioObservation: AnyCancellable?
    @Published private var enabled = false
    private var handshake: UUID?
    private var pending: [VoBLEDiscoveredPeer] = []
    private var reconnectTasks: [UUID: Task<Void, Never>] = [:]
    private var reconnectAttempts: [UUID: Int] = [:]
    private var isAppBackground = false
    private var eventDrivenStandby = false

    func setEventDrivenStandby(_ active: Bool) {
        guard eventDrivenStandby != active else { return }
        eventDrivenStandby = active
        for session in sessions.values { session.central.setEventDrivenStandby(active) }
    }
    private var foregroundScanWatcherTask: Task<Void, Never>?
    private var callActive = false
    private var recoveryAgentID: String?
    private var recoveryCandidates: [UUID: String] = [:]
    private var authorizedAccessoryIDs: Set<UUID> = []
    private var pendingAuthorizedConnectIDs: Set<UUID> = []
    var hasPendingAuthorizedConnect: Bool { !pendingAuthorizedConnectIDs.isEmpty }
    private var interactivePairingDeadline: Date?
    private var interactivePairingQR: iTamasPairingQR?
    private var lastDiscoveryTraceByPeer: [UUID: Date] = [:]

    init(radio: VoBLERadioController? = nil, pairingStore: any VoBLEPairingStoring = VoBLEPairingStore(),
         knownPeripheral: ((UUID) -> Bool)? = nil,
         knownRecoveryAgent: @escaping (String) -> Bool = { id in
             PairedAndroidDeviceStore.records().contains { $0.id == id }
         }) {
        self.radio = radio ?? VoBLERadioController()
        self.pairingStore = pairingStore
        self.knownRecoveryAgent = knownRecoveryAgent
        self.knownPeripheral = knownPeripheral ?? { id in
            PairedAndroidDeviceStore.records().contains { PairedAndroidDeviceStore.peripheralID(for: $0.id) == id }
        }
        placeholder = VoBLEDeviceSession(central: VoBLECentralController(radio: self.radio, pairingStore: pairingStore))
        radioObservation = self.radio.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
        self.radio.onDiscovered = { [weak self] peer in self?.discover(peer) }
        self.radio.onPoweredOn = { [weak self] in
            guard let self, self.enabled, !BridgeUserConnection.paused else { return }
            // Clear any wedged handshake/backoff state left over from before Bluetooth
            // was toggled off so auto-reconnect starts immediately on power-on.
            self.handshake = nil
            self.pending.removeAll()
            self.recoveryCandidates.removeAll()
            self.reconnectAttempts.removeAll()
            for task in self.reconnectTasks.values { task.cancel() }
            self.reconnectTasks.removeAll()
            if self.recoveryAgentID == nil {
                let paired = PairedAndroidDeviceStore.records()
                self.recoveryAgentID = AndroidAgentBindingPreference.selected() ?? paired.first?.id
            }
            let storedID = self.recoveryAgentID.flatMap {
                PairedAndroidDeviceStore.peripheralID(for: $0)
            } ?? PairedAndroidDeviceStore.records().first.flatMap {
                PairedAndroidDeviceStore.peripheralID(for: $0.id)
            }
            // Re-arm scan cleanly so OS duplicate suppression never hides the re-appearing host
            // after N consecutive iPhone Bluetooth off/on cycles.
            self.radio.rearmScan()
            if self.adoptOSConnectedPeripherals() {
                return
            }
            if let pendingAuthID = self.authorizedAccessoryIDs.first {
                self.connectAuthorizedAccessory(pendingAuthID)
                return
            }
            guard let id = self.selectedPeripheralID ?? storedID ?? self.radio.authorizedAccessoryIDs.first else {
                return
            }
            if self.selectedPeripheralID == nil { self.selectedPeripheralID = id }
            // Preserve a restored in-flight connection on the first poweredOn callback.
            self.attemptReconnect(id, force: self.sessions[id]?.central.state != .connecting)
            // Keep a follow-up check in case the peripheral advertisement arrives right after iPhone BT power-on.
            self.scheduleReconnect(id)
        }
        self.radio.onAccessoryAuthorized = { [weak self] id, fromPicker in
            guard let self else { return }
            // Never initiate pairing/connection to a stale, unpaired AccessorySetupKit
            // entry fired on session activation (whose Bluetooth may currently be OFF!).
            if !fromPicker && !self.isKnown(id) {
                return
            }
            self.enabled = true
            // Ignore redundant ASK_ACTIVATED/ASK_ADDED events if this peripheral is already
            // connected, restoring, authenticating, or ready — prevents tearing down restored links.
            if let existing = self.sessions[id] {
                switch existing.central.state {
                case .ready, .connecting, .connected, .authenticating:
                    return
                default:
                    break
                }
            }
            self.authorizedAccessoryIDs.insert(id)
            self.connectAuthorizedAccessory(id)
        }
        self.radio.onRestored = { [weak self] id in
            guard let self, !BridgeUserConnection.paused else { return }
            self.enabled = true
            if self.selectedPeripheralID == nil { self.selectedPeripheralID = id }
            // Prepare and start the session so VoBLERadioController.adoptRestored()
            // can hand the live OS-restored CBPeripheral straight to willRestoreState
            // without a competing connect() cancelling the restored link.
            let session = self.prepare(peripheralID: id)
            session.central.prepareForRadioRestore()
        }
    }
    var selected: VoBLEDeviceSession { selectedPeripheralID.flatMap { sessions[$0] } ?? placeholder }
    /// Discovery UI only: the placeholder is not an authenticated peer/session.
    var pairingState: VoBLEConnectionState {
        if selectedPeripheralID != nil, selected.central.state != .stopped { return selected.central.state }
        guard enabled else { return .stopped }
        return radio.poweredOn ? .scanning : .bluetoothUnavailable
    }
    func start() {
        guard !BridgeUserConnection.paused else { return }
        if !enabled { enabled = true }
        if recoveryAgentID == nil {
            let paired = PairedAndroidDeviceStore.records()
            recoveryAgentID = AndroidAgentBindingPreference.selected() ?? (paired.count == 1 ? paired.first?.id : nil)
        }
        if selectedPeripheralID == nil,
           let agentID = recoveryAgentID,
           let storedID = PairedAndroidDeviceStore.peripheralID(for: agentID) {
            selectedPeripheralID = storedID
        }
        // A user/mode/foreground transition resets the delay after any wait;
        // automatic retries continue while this paired target remains selected.
        reconnectTasks.values.forEach { $0.cancel() }
        reconnectTasks.removeAll()
        reconnectAttempts.removeAll()
        for value in sessions.values { value.central.start() }
        radio.start()
        _ = adoptOSConnectedPeripherals()
        if let selectedPeripheralID {
            let central = sessions[selectedPeripheralID]?.central
            let stalledConnecting = (central?.staleConnectingDuration ?? 0) >= 6
            if stalledConnecting {
                central?.clearConnectCooldown()
                radio.rearmScan()
            }
            attemptReconnect(selectedPeripheralID, force: stalledConnecting)
        } else if let authID = radio.authorizedAccessoryIDs.first,
                  PairedAndroidDeviceStore.permitsPeripheral(authID.uuidString) {
            selectedPeripheralID = authID
            attemptReconnect(authID, force: false)
        }
        syncMediaScanPolicy()
        if !isAppBackground {
            startForegroundRecoveryWatcher()
        }
        // Existing scan entries may precede the PushKit target selection.
        for peer in radio.discoveredPeers.suffix(3).reversed() { discover(peer) }
    }

    /// Pause the shared scanner only during a BLE call. An idle authenticated
    /// link must remain discoverable/reconnectable; pausing merely because a
    /// session is ready breaks multi-Agent discovery and existing tests.
    private func syncMediaScanPolicy() {
        if callActive || sessions.values.contains(where: { $0.audio.running }) {
            radio.pauseScanForMedia()
        } else {
            radio.resumeScanAfterMedia()
        }
    }

    func setCallActive(_ active: Bool) {
        guard callActive != active else { return }
        callActive = active
        syncMediaScanPolicy()
    }
    func restoreInBackgroundIfAuthorized() {
        guard UIApplication.shared.applicationState == .background,
              CBManager.authorization == .allowedAlways else { return }
        setApplicationIsBackground(true)
        start()
    }
    func setApplicationIsBackground(_ value: Bool) {
        isAppBackground = value
        for session in sessions.values { session.central.setApplicationIsBackground(value) }
        if value {
            stopForegroundRecoveryWatcher()
            // Ensure timeless OS pending-connect + background service-UUID scan are both armed
            // before iOS suspends the process, so returning into range even hours later reconnects!
            armTimelessBackgroundAutoReconnect()
        } else if enabled && !BridgeUserConnection.paused {
            for session in sessions.values where session.central.state != .ready {
                session.central.clearConnectCooldown(includeStaleHandle: false)
            }
            if !adoptOSConnectedPeripherals() {
                startForegroundRecoveryWatcher()
            }
        }
    }

    private func armTimelessBackgroundAutoReconnect() {
        guard !BridgeUserConnection.paused, enabled, radio.poweredOn else { return }
        let storedID = recoveryAgentID.flatMap { PairedAndroidDeviceStore.peripheralID(for: $0) }
            ?? PairedAndroidDeviceStore.records().first.flatMap { PairedAndroidDeviceStore.peripheralID(for: $0.id) }
        guard let targetID = selectedPeripheralID ?? storedID ?? radio.authorizedAccessoryIDs.first,
              isKnown(targetID) || radio.hasAuthorizedAccessory(targetID) else { return }
        radio.scanIfNeeded()
        if let existing = sessions[targetID]?.central, existing.state == .ready { return }
        if let p = radio.peripheral(targetID), p.state == .disconnected || p.state == .connecting {
            prepare(peripheralID: targetID).central.armPairedConnection(p)
        }
    }

    private func startForegroundRecoveryWatcher() {
        guard !isAppBackground, enabled, !BridgeUserConnection.paused else { return }
        if foregroundScanWatcherTask != nil { return }
        foregroundScanWatcherTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(12))
                guard !Task.isCancelled, let self else { return }
                guard self.enabled, !BridgeUserConnection.paused, !self.isAppBackground else {
                    self.foregroundScanWatcherTask = nil
                    return
                }
                if self.sessions.values.contains(where: { $0.central.state == .ready }) {
                    continue
                }
                guard self.radio.poweredOn else { continue }
                if self.adoptOSConnectedPeripherals() { continue }
                // Clear iOS AllowDuplicatesKey=false suppression periodically so returning into range
                // after ANY amount of time (minutes or hours) is detected immediately!
                self.radio.rearmScan()
                let storedID = self.recoveryAgentID.flatMap { PairedAndroidDeviceStore.peripheralID(for: $0) }
                    ?? PairedAndroidDeviceStore.records().first.flatMap { PairedAndroidDeviceStore.peripheralID(for: $0.id) }
                if let id = self.selectedPeripheralID ?? storedID, self.isKnown(id) {
                    if self.selectedPeripheralID == nil { self.selectedPeripheralID = id }
                    let central = self.sessions[id]?.central
                    let stalePending = (central?.staleConnectingDuration ?? 0) >= 12
                    if stalePending {
                        central?.clearConnectCooldown(includeStaleHandle: false)
                    }
                    self.attemptReconnect(id, force: stalePending)
                }
            }
        }
    }

    private func stopForegroundRecoveryWatcher() {
        foregroundScanWatcherTask?.cancel()
        foregroundScanWatcherTask = nil
    }

    /// Immediately adopt a paired Android peripheral that iOS bluetoothd already
    /// connected in the background (e.g., after Bluetooth toggle or OS relaunch),
    /// even when Android has stopped advertising because the ACL link is already up.
    @discardableResult
    func adoptOSConnectedPeripherals() -> Bool {
        guard !BridgeUserConnection.paused, enabled, radio.poweredOn else { return false }
        let connected = radio.connectedPeripherals()
        guard !connected.isEmpty else { return false }
        var adoptedAny = false
        for p in connected {
            let id = p.identifier
            let allowed = PairedAndroidDeviceStore.permitsPeripheral(id.uuidString)
                && (selectedPeripheralID == nil || selectedPeripheralID == id || sessions[id] != nil)
            guard allowed else { continue }
            if selectedPeripheralID == nil { selectedPeripheralID = id }
            let session = prepare(peripheralID: id)
            switch session.central.state {
            case .ready where session.central.isPeerRadioStopping:
                session.central.recoverFromPeerRadioRestart(reason: "OS reconnected after Android Bluetooth toggle")
            case .connected, .authenticating, .ready:
                adoptedAny = true
                continue
            default:
                break
            }
            session.central.armPairedConnection(p)
            adoptedAny = true
        }
        return adoptedAny
    }

    /// Ensures the OS-level auto-reconnect registration stays armed for the paired
    /// Finding Accessory / Android peripheral right before app termination.
    func armAutoReconnectForTermination() {
        armTimelessBackgroundAutoReconnect()
    }
    func stop() { stop(except: nil) }
    func stop(except agentID: String?) {
        if enabled { enabled = false }
        stopForegroundRecoveryWatcher()
        disarmInteractivePairing()
        authorizedAccessoryIDs.removeAll()
        pendingAuthorizedConnectIDs.removeAll()
        pending.removeAll(); handshake = nil
        recoveryCandidates.removeAll(); recoveryAgentID = nil
        reconnectTasks.values.forEach { $0.cancel() }
        reconnectTasks.removeAll()
        reconnectAttempts.removeAll()
        for (id, value) in sessions where value.central.authenticatedIdentity != agentID || agentID == nil {
            value.central.stop()
            radio.cancel(peripheralID: id)
        }
        if agentID == nil { radio.stop() }
        objectWillChange.send()
    }

    /// Cleanly tears down any stuck/half-connected session before starting a fresh New Device pairing
    /// so tapping "New Device" never gets stuck reconnecting to the broken previous peripheral.
    func prepareForNewDevicePairing() {
        disarmInteractivePairing()
        authorizedAccessoryIDs.removeAll()
        pendingAuthorizedConnectIDs.removeAll()
        pending.removeAll()
        handshake = nil
        recoveryCandidates.removeAll()
        recoveryAgentID = nil
        reconnectTasks.values.forEach { $0.cancel() }
        reconnectTasks.removeAll()
        reconnectAttempts.removeAll()
        for (id, value) in sessions {
            value.central.stop()
            radio.cancel(peripheralID: id)
        }
        sessions.removeAll()
        observations.removeAll()
        selectedPeripheralID = nil
        enabled = true
        let knownPeripheralIDs = Set(
            PairedAndroidDeviceStore.records().compactMap {
                PairedAndroidDeviceStore.peripheralID(for: $0.id)?.uuidString
            }
        )
        radio.removeUnauthorizedOrStaleAccessories(keeping: knownPeripheralIDs)
        radio.cancelAllConnectionsAndClearPeers()
        radio.start()
        radio.rescan()
        syncMediaScanPolicy()
        objectWillChange.send()
    }

    /// Force-forgets ALL Bluetooth sessions, AccessorySetupKit authorizations, and Keychain VoBLE keys —
    /// even when the link is half-connected, stuck in CBError 14, or has nil authenticatedIdentity.
    func forceForgetAllBluetooth() async {
        for value in sessions.values where value.central.state == .ready {
            _ = try? await value.central.send(command: "unpair")
        }
        var identities = Set<String>()
        for value in sessions.values {
            if let id = value.central.authenticatedIdentity { identities.insert(id) }
            if let id = value.central.recoverableIdentity { identities.insert(id) }
        }
        for rec in PairedAndroidDeviceStore.records() { identities.insert(rec.id) }

        disarmInteractivePairing()
        authorizedAccessoryIDs.removeAll()
        pendingAuthorizedConnectIDs.removeAll()
        pending.removeAll()
        handshake = nil
        recoveryCandidates.removeAll()
        recoveryAgentID = nil
        reconnectTasks.values.forEach { $0.cancel() }
        reconnectTasks.removeAll()
        reconnectAttempts.removeAll()

        for (id, value) in sessions {
            value.central.stop()
            radio.cancel(peripheralID: id)
        }
        sessions.removeAll()
        observations.removeAll()
        selectedPeripheralID = nil

        radio.removeAuthorizedAccessories()
        radio.cancelAllConnectionsAndClearPeers()

        let worker = VoBLEPairingWorker(store: pairingStore)
        for id in identities {
            try? await worker.revoke(identity: id)
        }
        if let store = pairingStore as? VoBLEPairingStore {
            store.revokeAll()
        }
        UserDefaults.standard.removeObject(forKey: "airsim.voble.peripheral")
        syncMediaScanPolicy()
        objectWillChange.send()
    }
    func select(peripheralID: UUID) {
        guard sessions[peripheralID] != nil else { return }
        selectedPeripheralID = peripheralID
    }

    /// Called when the user switches Android Agent. Selecting a session is not
    /// enough: a stopped/never-connected session must be started and reconnected.
    func ensureConnected(agentID: String) {
        guard let peripheralID = PairedAndroidDeviceStore.peripheralID(for: agentID) else { return }
        recoveryAgentID = agentID
        selectedPeripheralID = peripheralID
        start()
    }
    func session(for agentID: String) -> VoBLECentralController? { bundle(for: agentID)?.central }
    func bundle(for agentID: String) -> VoBLEDeviceSession? {
        sessions.values.first { $0.central.state == .ready && $0.central.authenticatedIdentity == agentID }
    }
    func retainedBundle(for agentID: String) -> VoBLEDeviceSession? {
        sessions.values.first { $0.central.authenticatedIdentity == agentID || $0.central.recoverableIdentity == agentID }
    }
    func armInteractivePairing(qr: iTamasPairingQR? = nil, duration: TimeInterval = 20) {
        interactivePairingQR = qr
        interactivePairingDeadline = Date().addingTimeInterval(duration)
    }

    func disarmInteractivePairing() {
        interactivePairingDeadline = nil
        interactivePairingQR = nil
    }

    private func hasActiveInteractivePairing(matching peer: VoBLEDiscoveredPeer) -> Bool {
        guard let deadline = interactivePairingDeadline, Date() <= deadline else {
            interactivePairingDeadline = nil
            interactivePairingQR = nil
            return false
        }
        if let hint = interactivePairingQR?.hint?.lowercased() {
            return peer.identityHint?.lowercased() == hint
        }
        return true
    }

    func cancelInteractiveCode() {
        disarmInteractivePairing()
        if let id = selectedPeripheralID {
            authorizedAccessoryIDs.remove(id)
            pendingAuthorizedConnectIDs.remove(id)
            pending.removeAll { $0.id == id }
            if handshake == id { handshake = nil }
        }
        if selected.central.pendingSAS != nil { selected.central.cancelPairing() }
    }

    private func connectAuthorizedAccessory(_ id: UUID) {
        guard !BridgeUserConnection.paused else { return }
        guard !pendingAuthorizedConnectIDs.contains(id) else { return }
        if let existing = sessions[id]?.central {
            if existing.pendingSAS != nil { return }
            switch existing.state {
            case .connecting, .connected, .authenticating, .ready:
                authorizedAccessoryIDs.remove(id)
                disarmInteractivePairing()
                return
            default:
                break
            }
        }
        selectedPeripheralID = id
        let session = prepare(peripheralID: id)
        session.central.start()
        if let qr = interactivePairingQR {
            session.central.authorizeScannedQR(qr, peripheralID: id)
        }
        guard radio.poweredOn else { return }
        let isFirstTimePairing = !isKnown(id)
        authorizedAccessoryIDs.remove(id)
        disarmInteractivePairing()

        let startConnect: () -> Void = { [weak self] in
            guard let self, !BridgeUserConnection.paused, self.radio.poweredOn else { return }
            if let current = self.sessions[id]?.central {
                if current.pendingSAS != nil { return }
                switch current.state {
                case .connecting, .connected, .authenticating, .ready: return
                default: break
                }
            }
            let osConnected = self.radio.connectedPeripherals().first(where: { $0.identifier == id })
            if let peer = self.radio.discoveredPeers.first(where: { $0.id == id }) {
                session.central.connect(peer, forceReconnect: false)
            } else if let connectedPeripheral = osConnected {
                let livePeer = VoBLEDiscoveredPeer(
                    id: id,
                    name: connectedPeripheral.name ?? "iTamas",
                    signal: 0
                )
                session.central.connect(livePeer, forceReconnect: false)
            } else if !isFirstTimePairing, let peripheral = self.radio.peripheral(id) {
                // Known paired device reconnect: safe to arm OS auto-reconnect.
                let fallbackPeer = VoBLEDiscoveredPeer(
                    id: id,
                    name: peripheral.name ?? "iTamas",
                    signal: 0
                )
                session.central.connect(fallbackPeer, forceReconnect: false)
            } else {
                // First-time Accessory pairing: never connect to a cached offline peripheral
                // whose Bluetooth may be OFF; wait for an actual live scan hit.
                self.authorizedAccessoryIDs.insert(id)
                self.radio.rearmScan()
            }
        }

        if isFirstTimePairing {
            // Give iOS AccessorySetupKit (.bluetoothPairingLE) 350ms to finish initial OS bonding
            // before opening GATT discovery & pairing subscriptions so the first handshake succeeds cleanly.
            pendingAuthorizedConnectIDs.insert(id)
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(350))
                guard let self, self.pendingAuthorizedConnectIDs.remove(id) != nil,
                      self.enabled, self.selectedPeripheralID == id else { return }
                startConnect()
            }
        } else {
            startConnect()
        }
    }

    /// User-triggered hard reconnect: clears all cooldowns/backoffs, tears down any
    /// wedged `.connecting` / `systemReconnecting` handle, re-arms BLE scan, and
    /// immediately reconnects to a live or remembered paired Android peripheral.
    func manualReconnect(qr: iTamasPairingQR? = nil) {
        BridgeUserConnection.paused = false
        enabled = true
        handshake = nil
        pending.removeAll()
        recoveryCandidates.removeAll()
        reconnectTasks.values.forEach { $0.cancel() }
        reconnectTasks.removeAll()
        reconnectAttempts.removeAll()
        for value in sessions.values {
            value.central.clearConnectCooldown()
        }
        radio.start()
        radio.rearmScan()
        if adoptOSConnectedPeripherals() {
            return
        }
        if let peer = radio.discoveredPeers.first(where: { isKnown($0.id) || selectedPeripheralID == $0.id }) {
            selectedPeripheralID = peer.id
            let session = prepare(peripheralID: peer.id)
            if let qr { session.central.authorizeScannedQR(qr, peripheralID: peer.id) }
            session.central.start()
            session.central.connect(peer, forceReconnect: true)
            return
        }
        let storedID = recoveryAgentID.flatMap { PairedAndroidDeviceStore.peripheralID(for: $0) }
            ?? PairedAndroidDeviceStore.records().first.flatMap { PairedAndroidDeviceStore.peripheralID(for: $0.id) }
        if let targetID = selectedPeripheralID ?? storedID ?? radio.authorizedAccessoryIDs.first {
            selectedPeripheralID = targetID
            let session = prepare(peripheralID: targetID)
            if let qr { session.central.authorizeScannedQR(qr, peripheralID: targetID) }
            session.central.clearConnectCooldown()
            attemptReconnect(targetID, force: true)
            scheduleReconnect(targetID)
        } else {
            radio.rescan()
        }
    }

    func connect(_ peer: VoBLEDiscoveredPeer, qr: iTamasPairingQR? = nil) {
        guard !BridgeUserConnection.paused else { return }
        disarmInteractivePairing()
        authorizedAccessoryIDs.remove(peer.id)
        if let existing = sessions[peer.id]?.central {
            if existing.pendingSAS != nil || existing.state == .authenticating {
                selectedPeripheralID = peer.id
                return
            }
        }
        start()
        let value = prepare(peripheralID: peer.id)
        selectedPeripheralID = peer.id
        value.central.start()
        value.central.authorizeScannedQR(qr, peripheralID: peer.id)
        let shouldForce: Bool
        switch value.central.state {
        case .connecting, .connected, .authenticating: shouldForce = false
        default: shouldForce = true
        }
        value.central.connect(peer, forceReconnect: shouldForce)
    }
    func forget(agentID: String) async throws {
        guard let pair = sessions.first(where: {
            $0.value.central.authenticatedIdentity == agentID || $0.value.central.recoverableIdentity == agentID
        }) else {
            try await VoBLEPairingWorker(store: pairingStore).revoke(identity: agentID)
            return
        }
        let (id, value) = pair
        try await value.central.forgetDevice(agentID)
        value.central.stop()
        radio.cancel(peripheralID: id)
        sessions.removeValue(forKey: id)
        observations.removeValue(forKey: id)
        pending.removeAll { $0.id == id }
        reconnectTasks.removeValue(forKey: id)?.cancel()
        reconnectAttempts.removeValue(forKey: id)
        if selectedPeripheralID == id { selectedPeripheralID = nil }
        if handshake == id { handshake = nil; nextHandshake() }
        syncMediaScanPolicy()
        objectWillChange.send()
    }
    @discardableResult
    func prepare(peripheralID: UUID) -> VoBLEDeviceSession {
        if let existing = sessions[peripheralID] { return existing }
        let value = VoBLEDeviceSession(central: VoBLECentralController(radio: radio,
            peripheralID: peripheralID, pairingStore: pairingStore))
        sessions[peripheralID] = value
        value.central.setEventDrivenStandby(eventDrivenStandby)
        if isAppBackground { value.central.setApplicationIsBackground(true) }
        value.calls.mediaPermission = { _ in false }
        onSessionCreated?(value)
        value.central.onHandshakeSettled = { [weak self] in
            guard let self, self.handshake == peripheralID else { return }
            self.handshake = nil
            // Do not start another central reentrantly from a disconnect callback.
            // The delayed task only drains the queue; it never clears ownership.
            Task { @MainActor [weak self] in self?.nextHandshake() }
        }
        var subscriptions = Set<AnyCancellable>()
        value.central.$state.dropFirst().receive(on: DispatchQueue.main).sink { [weak self, weak value] state in
            guard let self, let value, value.central.state == state else { return }
            self.objectWillChange.send()
            if state == .ready, let expected = self.recoveryCandidates[peripheralID],
               self.recoveryAgentID == expected,
               value.central.authenticatedIdentity == expected {
                let oldID = self.selectedPeripheralID
                self.selectedPeripheralID = peripheralID
                if let oldID, oldID != peripheralID {
                    self.reconnectTasks.removeValue(forKey: oldID)?.cancel()
                    self.sessions[oldID]?.central.stop()
                }
                self.pending.removeAll { self.recoveryCandidates[$0.id] == expected }
                self.recoveryCandidates.removeAll()
                Task { await AgentVerboseTraceRecorder.shared.recordEvent(source: "ios", category: "voble",
                    phase: "address_recovery_authenticated", title: "Bluetooth new address has been verified with original pairing key") }
            }
            if state == .bluetoothUnavailable || state == .stopped {
                if self.handshake == peripheralID { self.handshake = nil }
                self.pending.removeAll { $0.id == peripheralID }
            }
            if state == .ready {
                self.recoveryAgentID = self.recoveryAgentID ?? value.central.authenticatedIdentity
                self.reconnectAttempts[peripheralID] = 0
                self.reconnectTasks.removeValue(forKey: peripheralID)?.cancel()
            }
            if state == .ready, self.selectedPeripheralID == nil { self.selectedPeripheralID = peripheralID }
            if VoBLEAutoReconnectPolicy.shouldReconnect(
                enabled: self.enabled,
                known: self.isKnown(peripheralID),
                selected: self.isReconnectTarget(peripheralID),
                state: state
            ) {
                self.scheduleReconnect(peripheralID)
            }
        }.store(in: &subscriptions)
        // Forward central's @Published changes (state, deviceInformation, pendingSAS, errorMessage)
        // once without duplicating $deviceInformation invalidations on every refresh tick.
        value.central.objectWillChange.sink { [weak self] _ in self?.objectWillChange.send() }
            .store(in: &subscriptions)
        value.audio.objectWillChange.sink { [weak self] _ in
            self?.objectWillChange.send()
            self?.syncMediaScanPolicy()
        }.store(in: &subscriptions)
        observations[peripheralID] = subscriptions
        return value
    }

    private func isKnown(_ id: UUID) -> Bool {
        knownPeripheral(id)
    }

    private func isReconnectTarget(_ id: UUID) -> Bool {
        if let handshake, recoveryCandidates[handshake] != nil, handshake != id { return false }
        if selectedPeripheralID == id { return true }
        return selectedPeripheralID == nil && sessions.count == 1
    }

    private func scheduleReconnect(_ id: UUID) {
        guard !BridgeUserConnection.paused, enabled, isKnown(id), isReconnectTarget(id) else { return }
        let attempt = (reconnectAttempts[id] ?? 0) + 1
        reconnectAttempts[id] = attempt
        reconnectTasks[id]?.cancel()
        let delay = VoBLEAutoReconnectPolicy.delay(forAttempt: attempt)
        reconnectTasks[id] = Task { [weak self] in
            try? await Task.sleep(for: .seconds(delay))
            guard !Task.isCancelled, let self else { return }
            self.attemptReconnect(id)
        }
    }

    private func attemptReconnect(_ id: UUID, force: Bool = false) {
        guard !BridgeUserConnection.paused, enabled, isKnown(id), isReconnectTarget(id) else { return }
        let value = prepare(peripheralID: id)
        switch value.central.state {
        case .connected, .authenticating, .ready:
            reconnectTasks.removeValue(forKey: id)?.cancel()
            return
        case .connecting:
            if force || (value.central.isSystemReconnecting && (value.central.staleConnectingDuration ?? 0) >= 6) {
                break
            }
            reconnectTasks.removeValue(forKey: id)?.cancel()
            return
        case .stopped, .bluetoothUnavailable, .scanning, .failed:
            break
        }
        if !force && value.central.isInConnectCooldown {
            scheduleReconnect(id)
            return
        }
        value.central.start()
        radio.start()
        guard radio.poweredOn else { return }
        reconnectTasks.removeValue(forKey: id)?.cancel()
        // Periodically re-arm BLE scan while disconnected (e.g. phone was 15+ minutes out of range)
        // so iOS never misses the Android peripheral once it comes back into range!
        let attempts = reconnectAttempts[id] ?? 0
        if attempts > 0 && attempts % 4 == 0 {
            radio.rearmScan()
        } else {
            radio.scanIfNeeded()
        }
        if let peer = radio.discoveredPeers.first(where: { $0.id == id }) {
            value.central.connect(peer, forceReconnect: force)
        } else if let peripheral = radio.peripheral(id) {
            value.central.connect(VoBLEDiscoveredPeer(
                id: id,
                name: peripheral.name ?? "iTamas Android",
                signal: 0
            ), forceReconnect: force)
        }
        // If connect() did not transition into connecting/connected/ready (for example while
        // the Android phone is out of range for 15 minutes or cooling down), keep scheduling
        // automatic retries forever until connected or manually paused by the user!
        switch value.central.state {
        case .connecting, .connected, .authenticating, .ready:
            break
        default:
            scheduleReconnect(id)
        }
    }
    private func discover(_ peer: VoBLEDiscoveredPeer) {
        let known = isKnown(peer.id), selected = selectedPeripheralID == peer.id
        if let existingCentral = sessions[peer.id]?.central {
            if existingCentral.pendingSAS != nil || existingCentral.isInConnectCooldown {
                return
            }
            switch existingCentral.state {
            case .ready where existingCentral.isPeerRadioStopping:
                if handshake == peer.id { handshake = nil }
                existingCentral.clearConnectCooldown()
                existingCentral.recoverFromPeerRadioRestart(reason: "Android re-advertised after toggle")
                existingCentral.connect(peer, forceReconnect: false)
                return
            case .connected, .authenticating, .ready:
                return
            case .connecting:
                // When returning from out-of-range, OS auto-reconnect (`systemReconnecting`) can stay
                // wedged in `.connecting` even while Android is actively advertising right next to us!
                // Allow a fresh system request to complete before replacing it.
                if (known || selected),
                   (existingCentral.staleConnectingDuration ?? 0) >= 3.0 {
                    if handshake == peer.id { handshake = nil }
                    existingCentral.clearConnectCooldown()
                    existingCentral.connect(peer, forceReconnect: true)
                }
                return
            default:
                break
            }
        }
        let now = Date()
        if now.timeIntervalSince(lastDiscoveryTraceByPeer[peer.id] ?? .distantPast) >= 3.0 {
            lastDiscoveryTraceByPeer[peer.id] = now
            Task { await AgentVerboseTraceRecorder.shared.recordEvent(source: "ios", category: "voble",
                phase: "discovered_peer_routing", title: "Bluetooth Discovery Target Match",
                fields: ["known_peer": String(known), "selected_peer": String(selected)]) }
        }
        // Never allow a stale handshake lock to block rediscovery if its session is no longer active.
        if let activeHandshake = handshake,
           let hsState = sessions[activeHandshake]?.central.state {
            switch hsState {
            case .connecting, .connected, .authenticating:
                break
            default:
                handshake = nil
            }
        }
        guard enabled, !pendingAuthorizedConnectIDs.contains(peer.id),
              !pending.contains(where: { $0.id == peer.id }),
              handshake != peer.id else { return }
        if !known {
            // If the user just authorized this peripheral via AccessorySetupKit,
            // connect directly via session.central (never via self.connect, which
            // calls start() -> discover() recursively).
            if authorizedAccessoryIDs.contains(peer.id) || hasActiveInteractivePairing(matching: peer) {
                let qr = interactivePairingQR
                authorizedAccessoryIDs.remove(peer.id)
                disarmInteractivePairing()
                let session = prepare(peripheralID: peer.id)
                selectedPeripheralID = peer.id
                session.central.start()
                session.central.authorizeScannedQR(qr, peripheralID: peer.id)
                session.central.connect(peer, forceReconnect: false)
                return
            }
            // Names/RSSI are discovery hints, never identities. Probe newly rotated AdvertisingSet
            // RPAs after Android Bluetooth toggles using saved VoBLE keys — zero manual re-pairing!
            if recoveryAgentID == nil {
                let paired = PairedAndroidDeviceStore.records()
                recoveryAgentID = AndroidAgentBindingPreference.selected() ?? paired.first?.id
            }
            if recoveryCandidates.count >= 12 { recoveryCandidates.removeAll() }
            guard !callActive, !sessions.values.contains(where: { $0.audio.running }),
                  let agent = recoveryAgentID, bundle(for: agent) == nil,
                  knownRecoveryAgent(agent) else { return }
            if recoveryCandidates[peer.id] == nil {
                recoveryCandidates[peer.id] = agent
            }
        }
        pending.append(peer)
        nextHandshake()
    }
    private func nextHandshake() {
        guard enabled, handshake == nil, !pending.isEmpty else { return }
        let peer = pending.removeFirst()
        if let expected = recoveryCandidates[peer.id],
           expected != recoveryAgentID || bundle(for: expected) != nil {
            // Ready arrives before the deferred selection sink. Never start
            // another probe in that gap and displace the authenticated link.
            nextHandshake()
            return
        }
        let value = prepare(peripheralID: peer.id)
        switch value.central.state {
        case .connecting, .connected, .authenticating, .ready:
            nextHandshake()
            return
        default:
            break
        }
        handshake = peer.id
        value.central.start()
        if let expected = recoveryCandidates[peer.id] {
            guard expected == recoveryAgentID else {
                handshake = nil
                nextHandshake()
                return
            }
            if let old = selectedPeripheralID, old != peer.id, sessions[old]?.central.state != .ready {
                reconnectTasks.removeValue(forKey: old)?.cancel()
                sessions[old]?.central.stop()
            }
            value.central.connectRecovered(peer, expectedIdentity: expected)
        } else {
            value.central.connect(peer)
        }
    }
}
