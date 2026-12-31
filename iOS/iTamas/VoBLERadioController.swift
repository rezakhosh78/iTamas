import Combine
import CoreBluetooth
import Foundation
import UIKit
#if canImport(AccessorySetupKit)
import AccessorySetupKit
#endif

/// The OS boundary is injectable; connection/authentication state remains in
/// the real per-peripheral controller, not in a mock central manager.
@MainActor
protocol VoBLERadioIO: AnyObject {
    var manager: CBCentralManager? { get }
    var poweredOn: Bool { get }
    func start(delegate: any CBCentralManagerDelegate)
    func scan()
    func stopScan()
    func connect(_ id: UUID)
    // Requirements dispatch to the real adapter even through "any VoBLERadioIO".
    func connect(_ id: UUID, enableAutoReconnect: Bool)
    func connectedPeripherals() -> [CBPeripheral]
    func cancel(_ id: UUID)
    func peripheral(_ id: UUID) -> CBPeripheral?
    func observe(_ peripheral: CBPeripheral)
    func clearObserved()
}

extension VoBLERadioIO {
    var bluetoothState: CBManagerState {
        if let manager { return manager.state }
        return poweredOn ? .poweredOn : .unknown
    }
    func observe(_ peripheral: CBPeripheral) {}
    func clearObserved() {}
    func connect(_ id: UUID, enableAutoReconnect: Bool) { connect(id) }
    func connectedPeripherals() -> [CBPeripheral] { [] }
    func cancelAllConnectedPeripherals() {}
}

@MainActor
final class VoBLESystemRadioIO: VoBLERadioIO {
    private(set) var manager: CBCentralManager?
    private var observed: [UUID: CBPeripheral] = [:]
    var poweredOn: Bool { manager?.state == .poweredOn }
    func start(delegate: any CBCentralManagerDelegate) {
        guard manager == nil else { return }
        manager = CBCentralManager(delegate: delegate, queue: .main, options: [
            CBCentralManagerOptionRestoreIdentifierKey: "com.eric3u.itamas.voble.central",
            CBCentralManagerOptionShowPowerAlertKey: true,
        ])
    }
    func scan() {
        manager?.scanForPeripherals(withServices: [VoBLECentralController.serviceUUID],
            options: [CBCentralManagerScanOptionAllowDuplicatesKey: false])
    }
    func stopScan() { manager?.stopScan() }
    func observe(_ peripheral: CBPeripheral) { observed[peripheral.identifier] = peripheral }
    func clearObserved() { observed.removeAll() }
    func peripheral(_ id: UUID) -> CBPeripheral? {
        if let existing = observed[id] { return existing }
        if let retrieved = manager?.retrievePeripherals(withIdentifiers: [id]).first {
            observed[retrieved.identifier] = retrieved
            return retrieved
        }
        return nil
    }
    func connectedPeripherals() -> [CBPeripheral] {
        guard let manager, manager.state == .poweredOn else { return [] }
        let list = manager.retrieveConnectedPeripherals(withServices: [VoBLECentralController.serviceUUID])
        for p in list { observed[p.identifier] = p }
        return list
    }
    func connect(_ id: UUID) {
        connect(id, enableAutoReconnect: true)
    }
    func connect(_ id: UUID, enableAutoReconnect: Bool) {
        guard let value = peripheral(id) else { return }
        var options: [String: Any] = [
            CBConnectPeripheralOptionNotifyOnConnectionKey: true,
            CBConnectPeripheralOptionNotifyOnDisconnectionKey: true,
            CBConnectPeripheralOptionNotifyOnNotificationKey: true,
        ]
        if enableAutoReconnect, #available(iOS 17.0, *) {
            options[CBConnectPeripheralOptionEnableAutoReconnect] = true
        }
        manager?.connect(value, options: options)
    }
    func cancel(_ id: UUID) {
        guard let value = peripheral(id) else { return }
        manager?.cancelPeripheralConnection(value)
    }
    func cancelAllConnectedPeripherals() {
        guard let manager else { return }
        for p in observed.values {
            manager.cancelPeripheralConnection(p)
        }
        let connected = manager.retrieveConnectedPeripherals(withServices: [VoBLECentralController.serviceUUID])
        for p in connected {
            manager.cancelPeripheralConnection(p)
        }
        observed.removeAll()
    }
}

/// One manager and one scan for the whole app. Cancellation is always scoped
/// to an OS peripheral; a session never owns or stops the shared scanner.
@MainActor
final class VoBLERadioController: NSObject, ObservableObject {
    @Published private(set) var discoveredPeers: [VoBLEDiscoveredPeer] = []
    var onDiscovered: ((VoBLEDiscoveredPeer) -> Void)?
    var onRestored: ((UUID) -> Void)?
    var onLinkLost: ((UUID) -> Void)?
    var onPoweredOn: (() -> Void)?
    var onAccessoryAuthorized: ((UUID, Bool) -> Void)?
    private let io: any VoBLERadioIO
    private var accessorySetupStorage: AnyObject?
    private final class WeakSession {
        weak var value: VoBLECentralController?
        init(_ value: VoBLECentralController) { self.value = value }
    }
    private var sessions: [UUID: WeakSession] = [:]
    private var enabled = false
    private var recoveryScan: Task<Void, Never>?
    private var lastRecoveryScan = Date.distantPast
    private var lastScanRestart = Date.distantPast
    private var mediaPaused = false
    private var backgroundWakeTaskID: UIBackgroundTaskIdentifier = .invalid
    private var backgroundWakeDeadline: TimeInterval = 0
    private var backgroundWakeReleaseTask: Task<Void, Never>?
    @Published private(set) var scanning = false
    @Published private(set) var bluetoothState: CBManagerState = .unknown
    var poweredOn: Bool { io.poweredOn }
    /// True ONLY when iPhone's Bluetooth radio is explicitly powered off (.poweredOff).
    /// Never treats .unknown, .resetting, or an uninitialized manager as "Bluetooth Off".
    var isBluetoothPoweredOff: Bool {
        if let liveState = io.manager?.state {
            return liveState == .poweredOff
        }
        return bluetoothState == .poweredOff
    }
    var manager: CBCentralManager? { io.manager }

    init(io: (any VoBLERadioIO)? = nil) { self.io = io ?? VoBLESystemRadioIO(); super.init() }

    func attach(_ session: VoBLECentralController, peripheralID: UUID) {
        sessions[peripheralID] = WeakSession(session)
    }
    func start() {
        enabled = true
        activateAccessorySetupIfAvailable()
        io.start(delegate: self)
        let currentState = io.bluetoothState
        if bluetoothState != currentState {
            bluetoothState = currentState
        }
        // iOS may stop a scan without a state callback while the app is
        // suspended. Re-arm once per foreground transition instead of trusting
        // the in-memory flag; otherwise the UI can sit at "discovering" forever.
        if Date().timeIntervalSince(lastScanRestart) >= 10 { rearmScan() }
        scanIfNeeded()
    }

    /// Re-issue the shared scan even when the in-memory scanning flag still
    /// reads true. The timestamp bound keeps repeated session starts in one
    /// render pass from churning the OS scanner.
    func rearmScan() {
        guard enabled, poweredOn, !mediaPaused else { return }
        if scanning { io.stopScan() }
        scanning = false
        lastScanRestart = Date()
        trace("scan_rearmed", fields: ["powered": "true"])
        scanIfNeeded()
    }
    func scanIfNeeded() {
        guard enabled, poweredOn, !scanning, !mediaPaused else { return }
        scanning = true
        io.scan()
        trace("scan_started", fields: ["powered": "true"])
    }

    /// Scanning competes with the BLE connection for radio time. The old
    /// single-device controller stopped scanning on connect; the shared radio
    /// must do the same while a call is actually carrying audio.
    func pauseScanForMedia() {
        guard !mediaPaused else { return }
        mediaPaused = true
        if scanning { io.stopScan() }
        scanning = false
        trace("scan_paused_media")
    }

    func resumeScanAfterMedia() {
        guard mediaPaused else { return }
        mediaPaused = false
        lastScanRestart = Date()
        trace("scan_resumed_media")
        scanIfNeeded()
    }

    func stop() {
        recoveryScan?.cancel(); recoveryScan = nil
        enabled = false
        mediaPaused = false
        if scanning { io.stopScan() }
        scanning = false
        var allIDs = Set(sessions.keys)
        allIDs.formUnion(discoveredPeers.map(\.id))
        allIDs.formUnion(authorizedAccessoryIDs)
        for id in allIDs { cancel(peripheralID: id) }
        io.cancelAllConnectedPeripherals()
        trace("scan_stopped")
    }

    func cancelAllConnectionsAndClearPeers() {
        var allIDs = Set(sessions.keys)
        allIDs.formUnion(discoveredPeers.map(\.id))
        allIDs.formUnion(authorizedAccessoryIDs)
        for id in allIDs { cancel(peripheralID: id) }
        io.cancelAllConnectedPeripherals()
        discoveredPeers.removeAll()
    }
    func connect(peripheralID: UUID, enableAutoReconnect: Bool = true) {
        guard enabled, poweredOn else { return }
        io.connect(peripheralID, enableAutoReconnect: enableAutoReconnect)
    }
    func cancel(peripheralID: UUID) { io.cancel(peripheralID) }
    func peripheral(_ id: UUID) -> CBPeripheral? { io.peripheral(id) }
    func connectedPeripherals() -> [CBPeripheral] { io.connectedPeripherals() }
    func rescan() {
        guard enabled, !mediaPaused else {
            if mediaPaused { trace("scan_reset_ignored_media") }
            return
        }
        if scanning { io.stopScan() }
        scanning = false
        lastScanRestart = Date()
        discoveredPeers.removeAll()
        trace("scan_reset")
        scanIfNeeded()
    }
    func restartDiscoveryAfterDisconnect() {
        guard enabled, poweredOn, !mediaPaused else { return }
        let remaining = 0.5 - Date().timeIntervalSince(lastRecoveryScan)
        if remaining > 0 {
            guard recoveryScan == nil else { return }
            recoveryScan = Task { @MainActor [weak self] in
                do { try await Task.sleep(for: .seconds(remaining)) } catch { return }
                self?.recoveryScan = nil; self?.restartDiscoveryAfterDisconnect()
            }
            return
        }
        lastRecoveryScan = Date()
        if scanning { io.stopScan() }
        scanning = false
        scanIfNeeded() // Clear OS duplicate suppression, without cancelling another peer.
    }
    func restore(peripheralIDs: [UUID]) {
        for id in Set(peripheralIDs) where PairedAndroidDeviceStore.permitsPeripheral(id.uuidString) {
            onRestored?(id)
        }
    }

    /// Holds a short UIBackgroundTask so CoreBluetooth background wakes always have enough
    /// runtime to finish GATT handshake / disconnect handling and commit Live Activity updates.
    func extendBackgroundWake(seconds: Double = 4.0) {
        guard UIApplication.shared.applicationState != .active else { return }
        let until = ProcessInfo.processInfo.systemUptime + seconds
        // A bars update must never cut short an in-flight call or SMS wake.
        guard backgroundWakeTaskID == .invalid || until > backgroundWakeDeadline else { return }
        backgroundWakeDeadline = until
        backgroundWakeReleaseTask?.cancel()
        if backgroundWakeTaskID == .invalid {
            backgroundWakeTaskID = UIApplication.shared.beginBackgroundTask(withName: "iTamas.BLEBackgroundWake") { [weak self] in
                Task { @MainActor [weak self] in
                    self?.endBackgroundWake()
                }
            }
        }
        backgroundWakeReleaseTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(seconds))
            guard !Task.isCancelled else { return }
            self?.endBackgroundWake()
        }
    }

    private func endBackgroundWake() {
        backgroundWakeDeadline = 0
        backgroundWakeReleaseTask?.cancel()
        backgroundWakeReleaseTask = nil
        if backgroundWakeTaskID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundWakeTaskID)
            backgroundWakeTaskID = .invalid
        }
    }

    private func trace(_ phase: String, detail: String = "", fields: [String: String] = [:]) {
        Task { await AgentVerboseTraceRecorder.shared.recordEvent(
            source: "ios", category: "voble-radio", phase: phase,
            title: "Bluetooth Shared Scan", detail: detail, fields: fields) }
    }

    private func adoptRestored(_ value: CBPeripheral, central: CBCentralManager) {
        guard PairedAndroidDeviceStore.permitsPeripheral(value.identifier.uuidString) else { return }
        sessions[value.identifier]?.value?.centralManager(central,
            willRestoreState: [CBCentralManagerRestoredStatePeripheralsKey: [value]])
    }
}

extension VoBLERadioController: @preconcurrency CBCentralManagerDelegate {
    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        if bluetoothState != central.state {
            bluetoothState = central.state
        }
        let radioUnavailable = central.state == .poweredOff
            || central.state == .unauthorized
            || central.state == .unsupported
        if radioUnavailable {
            extendBackgroundWake(seconds: 6.0)
        }
        if central.state != .poweredOn {
            scanning = false
            io.clearObserved()
            discoveredPeers.removeAll()
        }
        trace("radio_state", fields: ["state": String(central.state.rawValue),
                                      "authorization": String(CBManager.authorization.rawValue)])
        for slot in Array(sessions.values) { slot.value?.centralManagerDidUpdateState(central) }
        if radioUnavailable {
            var lostIDs = Set(sessions.keys)
            for record in PairedAndroidDeviceStore.records() {
                if let pid = PairedAndroidDeviceStore.peripheralID(for: record.id) {
                    lostIDs.insert(pid)
                }
            }
            for id in lostIDs { onLinkLost?(id) }
        }
        if central.state == .poweredOn {
            _ = io.connectedPeripherals()
        }
        scanIfNeeded()
        if central.state == .poweredOn { onPoweredOn?() }
    }
    func centralManager(_ central: CBCentralManager, willRestoreState dict: [String: Any]) {
        extendBackgroundWake(seconds: 6.0)
        enabled = true
        let peripherals = dict[CBCentralManagerRestoredStatePeripheralsKey] as? [CBPeripheral] ?? []
        let summary = peripherals.map { "\($0.identifier.uuidString):state=\($0.state.rawValue)" }.joined(separator: ";")
        Task {
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "ios", category: "ble_lifecycle", phase: "restore",
                title: "CBCentralManager willRestoreState",
                fields: ["count": String(peripherals.count), "peripherals": summary]
            )
        }
        for peripheral in peripherals {
            io.observe(peripheral)
        }
        // Snapshot the state before restoration can start a new connect request.
        // A restored pending connection has no live link to display.
        let unavailable = peripherals.filter { $0.state != .connected }.map(\.identifier)
        restore(peripheralIDs: peripherals.map(\.identifier))
        for id in unavailable { onLinkLost?(id) }
        for peripheral in peripherals {
            adoptRestored(peripheral, central: central)
        }
    }
    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard enabled else { return }
        io.observe(peripheral)
        let advertisedHint = (advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data])?[VoBLECentralController.serviceUUID]
        let peer = VoBLEDiscoveredPeer(id: peripheral.identifier,
            name: advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name ?? "iTamas Android",
            signal: RSSI.intValue,
            identityHint: advertisedHint.map { bytes in bytes.map { String(format: "%02x", $0) }.joined() })
        if let index = discoveredPeers.firstIndex(where: { $0.id == peer.id }) {
            if discoveredPeers[index] != peer { discoveredPeers[index] = peer }
        } else {
            discoveredPeers.append(peer)
            trace("peer_discovered", fields: ["peers": String(discoveredPeers.count),
                                              "rssi": String(peer.signal)])
        }
        onDiscovered?(peer)
        sessions[peer.id]?.value?.centralManager(central, didDiscover: peripheral,
            advertisementData: advertisementData, rssi: RSSI)
    }
    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        extendBackgroundWake(seconds: 6.0)
        let pid = peripheral.identifier.uuidString
        Task {
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "ios", category: "ble_lifecycle", phase: "connected",
                title: "BLE didConnect",
                fields: ["peripheral": pid]
            )
        }
        io.observe(peripheral)
        if sessions[peripheral.identifier]?.value == nil, enabled, !BridgeUserConnection.paused,
           PairedAndroidDeviceStore.permitsPeripheral(peripheral.identifier.uuidString) {
            // A pending connection can complete before the UI creates any sessions.
            onRestored?(peripheral.identifier)
            adoptRestored(peripheral, central: central)
            return
        }
        sessions[peripheral.identifier]?.value?.centralManager(central, didConnect: peripheral)
    }
    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        let pid = peripheral.identifier.uuidString
        let err = error?.localizedDescription ?? "none"
        Task {
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "ios", category: "ble_lifecycle", phase: "fail_connect",
                title: "BLE didFailToConnect",
                fields: ["peripheral": pid, "error": err]
            )
        }
        onLinkLost?(peripheral.identifier)
        sessions[peripheral.identifier]?.value?.centralManager(central, didFailToConnect: peripheral, error: error)
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        extendBackgroundWake(seconds: 6.0)
        let pid = peripheral.identifier.uuidString
        let err = error?.localizedDescription ?? "none"
        Task {
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "ios", category: "ble_lifecycle", phase: "disconnected",
                title: "BLE didDisconnect",
                fields: ["peripheral": pid, "error": err]
            )
        }
        // Update session state first so liveActivityLinkReady clears before publishing loss.
        sessions[peripheral.identifier]?.value?.centralManager(central, didDisconnectPeripheral: peripheral, error: error)
        if sessions[peripheral.identifier]?.value?.liveActivityLinkReady != true {
            onLinkLost?(peripheral.identifier)
        }
    }
    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral,
                        timestamp: CFAbsoluteTime, isReconnecting: Bool, error: Error?) {
        extendBackgroundWake(seconds: 6.0)
        let pid = peripheral.identifier.uuidString
        let err = error?.localizedDescription ?? "none"
        Task {
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "ios", category: "ble_lifecycle", phase: "disconnected",
                title: "BLE didDisconnect",
                fields: ["peripheral": pid, "is_reconnecting": isReconnecting ? "true" : "false", "error": err]
            )
        }
        // Update session state first so liveActivityLinkReady clears before publishing loss,
        // even when CoreBluetooth immediately arms OS auto-reconnect (isReconnecting == true).
        sessions[peripheral.identifier]?.value?.centralManager(central, didDisconnectPeripheral: peripheral,
            timestamp: timestamp, isReconnecting: isReconnecting, error: error)
        if sessions[peripheral.identifier]?.value?.liveActivityLinkReady != true {
            onLinkLost?(peripheral.identifier)
        }
    }
}


extension VoBLERadioController {
    func activateAccessorySetupIfAvailable() {
#if canImport(AccessorySetupKit)
        if #available(iOS 18.0, *) {
            if accessorySetupStorage == nil {
                let manager = VoBLEAccessorySetupManager()
                manager.onAuthorizedPeripheral = { [weak self] id, fromPicker in
                    guard let self else { return }
                    self.enabled = true
                    self.io.start(delegate: self)
                    if let handler = self.onAccessoryAuthorized {
                        handler(id, fromPicker)
                    } else if fromPicker && self.io.poweredOn {
                        self.io.connect(id)
                    }
                }
                accessorySetupStorage = manager
            }
            (accessorySetupStorage as? VoBLEAccessorySetupManager)?.activate()
        }
#endif
    }

    func presentAccessorySetupPicker(completion: ((Error?) -> Void)? = nil) {
#if canImport(AccessorySetupKit)
        if #available(iOS 18.0, *) {
            activateAccessorySetupIfAvailable()
            (accessorySetupStorage as? VoBLEAccessorySetupManager)?.showPicker(completion: completion)
            return
        }
#endif
        start()
        rearmScan()
        completion?(nil)
    }

    var authorizedAccessoryIDs: [UUID] {
#if canImport(AccessorySetupKit)
        if #available(iOS 18.0, *) {
            return (accessorySetupStorage as? VoBLEAccessorySetupManager)?.authorizedIDs ?? []
        }
#endif
        return []
    }

    func hasAuthorizedAccessory(_ id: UUID) -> Bool {
        authorizedAccessoryIDs.contains(id)
    }

    func removeAuthorizedAccessories() {
#if canImport(AccessorySetupKit)
        if #available(iOS 18.0, *) {
            (accessorySetupStorage as? VoBLEAccessorySetupManager)?.removeAllAccessories()
        }
#endif
    }

    func removeUnauthorizedOrStaleAccessories(keeping permittedUUIDs: Set<String>) {
#if canImport(AccessorySetupKit)
        if #available(iOS 18.0, *) {
            (accessorySetupStorage as? VoBLEAccessorySetupManager)?.removeAccessories(notIn: permittedUUIDs)
        }
#endif
    }
}

#if canImport(AccessorySetupKit)
@available(iOS 18.0, *)
@MainActor
private final class VoBLEAccessorySetupManager {
    private var session = ASAccessorySession()
    private var activationStarted = false
    private var isActivated = false
    private var invalidationRecoveryAttempts = 0
    private var pendingPickerCompletions: [((Error?) -> Void)?] = []
    var onAuthorizedPeripheral: ((UUID, Bool) -> Void)?

    func activate() {
        guard !activationStarted else { return }
        activationStarted = true
        session.activate(on: .main) { [weak self] event in
            Task { @MainActor [weak self] in
                self?.handle(event)
            }
        }
    }

    func showPicker(completion: ((Error?) -> Void)? = nil) {
        activate()
        guard isActivated else {
            pendingPickerCompletions.append(completion)
            return
        }
        presentPickerNow(completion: completion)
    }

    private func presentPickerNow(completion: ((Error?) -> Void)?) {
        let descriptor = ASDiscoveryDescriptor()
        descriptor.bluetoothServiceUUID = VoBLECentralController.serviceUUID
        descriptor.supportedOptions = .bluetoothPairingLE
        let image = Self.renderedPickerImage()
        let item = ASPickerDisplayItem(name: "iTamas", productImage: image, descriptor: descriptor)
        session.showPicker(for: [item]) { error in
            Task { @MainActor in
                completion?(error)
            }
        }
    }

    private static func renderedPickerImage() -> UIImage {
        if let asset = UIImage(named: "BridgeAndroid") { return asset }
        let size = CGSize(width: 120, height: 120)
        let renderer = UIGraphicsImageRenderer(size: size)
        return renderer.image { _ in
            let config = UIImage.SymbolConfiguration(pointSize: 56, weight: .medium)
            if let sym = UIImage(systemName: "iphone.radiowaves.left.and.right", withConfiguration: config)?
                .withTintColor(.systemBlue, renderingMode: .alwaysOriginal) {
                let rect = CGRect(
                    x: (size.width - sym.size.width) / 2,
                    y: (size.height - sym.size.height) / 2,
                    width: sym.size.width,
                    height: sym.size.height
                )
                sym.draw(in: rect)
            }
        }
    }

    var authorizedIDs: [UUID] {
        session.accessories.compactMap(\.bluetoothIdentifier)
    }

    func removeAllAccessories() {
        for accessory in session.accessories {
            session.removeAccessory(accessory) { _ in }
        }
    }

    func removeAccessories(notIn permittedUUIDs: Set<String>) {
        for accessory in session.accessories {
            if let id = accessory.bluetoothIdentifier?.uuidString,
               permittedUUIDs.contains(id) {
                continue
            }
            session.removeAccessory(accessory) { _ in }
        }
    }

    private func handle(_ event: ASAccessoryEvent) {
        switch event.eventType {
        case .activated:
            isActivated = true
            invalidationRecoveryAttempts = 0
            let accCount = session.accessories.count
            let accIDs = session.accessories.compactMap { $0.bluetoothIdentifier?.uuidString }.joined(separator: ",")
            Task {
                await AgentVerboseTraceRecorder.shared.recordEvent(
                    source: "ios", category: "ble_lifecycle", phase: "ask_activated",
                    title: "AccessorySetupKit activated",
                    fields: ["count": String(accCount), "ids": accIDs]
                )
            }
            for accessory in session.accessories {
                if let id = accessory.bluetoothIdentifier {
                    onAuthorizedPeripheral?(id, false)
                }
            }
            if !pendingPickerCompletions.isEmpty {
                let queued = pendingPickerCompletions
                pendingPickerCompletions.removeAll()
                presentPickerNow { error in
                    for cb in queued { cb?(error) }
                }
            }
        case .accessoryAdded, .accessoryChanged:
            let addedID = event.accessory?.bluetoothIdentifier?.uuidString ?? "nil"
            Task {
                await AgentVerboseTraceRecorder.shared.recordEvent(
                    source: "ios", category: "ble_lifecycle", phase: "ask_added",
                    title: "AccessorySetupKit accessoryAdded/Changed",
                    fields: ["id": addedID]
                )
            }
            if let id = event.accessory?.bluetoothIdentifier {
                onAuthorizedPeripheral?(id, true)
            }
        case .accessoryRemoved:
            let removedID = event.accessory?.bluetoothIdentifier?.uuidString ?? "nil"
            Task {
                await AgentVerboseTraceRecorder.shared.recordEvent(
                    source: "ios", category: "ble_lifecycle", phase: "ask_removed",
                    title: "AccessorySetupKit accessoryRemoved",
                    fields: ["id": removedID],
                    isFailure: true
                )
            }
        case .invalidated:
            isActivated = false
            activationStarted = false
            invalidationRecoveryAttempts += 1
            let attempt = invalidationRecoveryAttempts
            Task {
                await AgentVerboseTraceRecorder.shared.recordEvent(
                    source: "ios", category: "ble_lifecycle", phase: "ask_invalidated",
                    title: "AccessorySetupKit session invalidated — reactivating",
                    fields: ["attempt": String(attempt)],
                    isFailure: true
                )
            }
            if attempt <= 3 {
                session = ASAccessorySession()
                Task { @MainActor [weak self] in
                    try? await Task.sleep(for: .milliseconds(500 * attempt))
                    guard let self, !self.activationStarted else { return }
                    self.activate()
                }
            }
        default:
            break
        }
    }
}
#endif
