import Foundation

/// The user explicitly chooses the connection method. Only automatic can fall back across transmissions.
enum iTamasConnectionMode: String, CaseIterable, Codable, Identifiable, Sendable {
    case vowlan
    case bluetooth
    case cloud
    case automatic
    case localDual

    /// User selectable modes while VoWLAN is disabled in iTamas.
    static let availableModes: [iTamasConnectionMode] = [.bluetooth, .cloud, .automatic]

    var id: String { rawValue }

    var title: String {
        switch self {
        case .vowlan: return "VoWLAN"
        case .bluetooth: return "Bluetooth"
        case .cloud: return "Cloud"
        case .automatic: return "Auto"
        case .localDual: return "VoWLAN+VoBLE"
        }
    }

    var detail: String {
        switch self {
        case .vowlan: return "Calls are connected directly using Wi-Fi, mobile hotspot or manual VPN address; manual self-test Relay when purely local shutdown"
        case .bluetooth: return "Bluetooth control and audio for calls; manual self-test Relay when purely local shutdown"
        case .cloud: return "Use Relay, PushKit and CallKit only"
        case .automatic: return "Automatic selection by VoWLAN, Bluetooth, cloud availability"
        case .localDual: return "Call-first Wi-Fi, second Bluetooth, no audio link switching; manual self-test Relay when pure local shutdown"
        }
    }
}

enum CloudRelayStatusCopy {
    static func text(pureLocal: Bool, cloudOnline: Bool?, usesCloudCalls: Bool) -> String {
        if pureLocal { return "Pure local mode is blocked" }
        guard let cloudOnline else { return "Not checked yet, can be self-tested manually" }
        let status = cloudOnline ? "Agent on line" : "Agent has no effective heartbeat"
        return usesCloudCalls ? status : "Recent self-test:\(status)"
    }
}

enum CloudSignalingPreference {
    static let key = "airsim.cloud-signaling-enabled"

    /// Relay/APNs is a notification channel, independent from call media.
    /// It defaults off for a fresh install and is enabled when cloud pairing is
    /// written or the user turns on "Cloud Notification".
    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        if defaults.bool(forKey: RelayEgressGate.persistenceKey) { return false }
        if let stored = defaults.object(forKey: key) as? Bool { return stored }
        // Existing automatic/cloud installations already rely on Relay.
        let mode = ConnectionModePreference.selected(defaults: defaults)
        return mode == .automatic || mode == .cloud
    }

    static func set(_ enabled: Bool, defaults: UserDefaults = .standard) {
        defaults.set(enabled, forKey: key)
    }
}

enum ConnectionModePreference {
    static let key = "airsim.connection-mode"

    /// Kept for source compatibility with older call sites. Local/cloud
    /// notification is now an independent preference and never rewrites the
    /// selected media mode.
    static func selectingLocalOnly(_ enabled: Bool, from mode: iTamasConnectionMode) -> iTamasConnectionMode {
        mode
    }

    static func selected(defaults: UserDefaults = .standard) -> iTamasConnectionMode {
        if let rawValue = defaults.string(forKey: key),
           let mode = iTamasConnectionMode(rawValue: rawValue) {
            switch mode {
            case .vowlan: return .automatic
            case .localDual: return .bluetooth
            default: return mode
            }
        }
        // Compatible with two Boolean switches before upgrade; not rewrite while reading, avoid test suite and extension process side effects.
        if defaults.bool(forKey: LocalModePreference.key) { return .automatic }
        if defaults.object(forKey: CloudModePreference.key) != nil,
           !defaults.bool(forKey: CloudModePreference.key) {
            return .automatic
        }
        return .automatic
    }

    static func set(
        _ mode: iTamasConnectionMode,
        defaults: UserDefaults = .standard
    ) {
        let supportedMode: iTamasConnectionMode = mode == .vowlan ? .automatic
            : (mode == .localDual ? .bluetooth : mode)
        defaults.set(supportedMode.rawValue, forKey: key)
        defaults.set(false, forKey: LocalModePreference.key)
        defaults.set(
            supportedMode == .cloud || supportedMode == .automatic,
            forKey: CloudModePreference.key
        )
    }
}

enum WidgetConnectionModeCycle {
    static func next(after mode: iTamasConnectionMode, pureLocal: Bool) -> iTamasConnectionMode {
        let modes: [iTamasConnectionMode] = pureLocal
            ? [.vowlan, .bluetooth, .localDual]
            : [.vowlan, .bluetooth, .localDual, .cloud, .automatic]
        guard let index = modes.firstIndex(of: mode) else { return modes[0] }
        return modes[(index + 1) % modes.count]
    }
}

/// The user-selected Android agent is a routing constraint, not just UI state.
/// Keeping it independent from the connection mode lets automatic mode choose
/// VoWLAN/VoBLE/cloud for one phone without silently jumping to another phone.
enum AndroidAgentBindingPreference {
    static let key = "airsim.bound-android-agent-id"

    static func selected(defaults: UserDefaults = .standard) -> String? {
        guard let value = defaults.string(forKey: key)?.trimmingCharacters(in: .whitespacesAndNewlines),
              !value.isEmpty else { return nil }
        return value
    }

    static func set(_ agentID: String?, defaults: UserDefaults = .standard) {
        let value = agentID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if value.isEmpty { defaults.removeObject(forKey: key) }
        else { defaults.set(value, forKey: key) }
    }

    static func permits(_ candidate: String?, defaults: UserDefaults = .standard) -> Bool {
        guard let selected = selected(defaults: defaults) else { return true }
        return candidate == selected
    }
}

struct PairedAndroidDeviceRecord: Codable, Equatable, Identifiable, Sendable {
    let id: String
    let deviceName: String
    let agentKind: String?
}

enum PairedAndroidDeviceStore {
    private static let recordsKey = "airsim.paired-android-devices.v1"
    private static let forgottenKey = "airsim.forgotten-android-devices.v1"
    private static let peripheralsKey = "airsim.android-device-peripherals.v1"

    private static let identityLock = NSRecursiveLock()
    private static let identityRevisionKey = "airsim.sms-pairing-revision.v1"
    static func withSMSIdentitySnapshot<T>(localAgentIDs: [String] = [], defaults: UserDefaults = .standard,
                                          _ body: (SMSIdentitySnapshot) -> T) -> T {
        identityLock.lock(); defer { identityLock.unlock() }
        let data = defaults.data(forKey: recordsKey)
        let recordsValid = data.map { (try? JSONDecoder().decode([PairedAndroidDeviceRecord].self, from: $0)) != nil } ?? (defaults.object(forKey: recordsKey) == nil)
        let forgottenValid = defaults.object(forKey: forgottenKey) == nil || defaults.stringArray(forKey: forgottenKey) != nil
        let valid = recordsValid && forgottenValid
        return body(SMSIdentitySnapshot(knownAgentIDs: Set(records(defaults: defaults).map(\.id) + localAgentIDs),
            hasForgottenDevices: hasForgottenDevices(defaults: defaults),
            revision: defaults.string(forKey: identityRevisionKey) ?? "", valid: valid))
    }
    static func smsIdentitySnapshot(localAgentIDs: [String] = [], defaults: UserDefaults = .standard) -> SMSIdentitySnapshot {
        withSMSIdentitySnapshot(localAgentIDs: localAgentIDs, defaults: defaults) { $0 }
    }

    static func records(defaults: UserDefaults = .standard) -> [PairedAndroidDeviceRecord] {
        guard let data = defaults.data(forKey: recordsKey),
              let values = try? JSONDecoder().decode([PairedAndroidDeviceRecord].self, from: data) else { return [] }
        return values.filter { permits($0.id, defaults: defaults) }
    }
    static func remember(_ record: PairedAndroidDeviceRecord, defaults: UserDefaults = .standard) {
        identityLock.lock(); defer { identityLock.unlock() }
        guard !record.id.isEmpty, permits(record.id, defaults: defaults) else { return }
        if !records(defaults: defaults).contains(where: { $0.id == record.id }) {
            defaults.set(UUID().uuidString, forKey: identityRevisionKey)
        }
        var values = records(defaults: defaults).filter { $0.id != record.id }
        values.append(record)
        defaults.set(try? JSONEncoder().encode(values), forKey: recordsKey)
    }
    static func forget(_ id: String, defaults: UserDefaults = .standard) {
        identityLock.lock(); defer { identityLock.unlock() }
        defaults.set(UUID().uuidString, forKey: identityRevisionKey)
        var forgotten = Set(defaults.stringArray(forKey: forgottenKey) ?? [])
        forgotten.insert(id)
        defaults.set(Array(forgotten), forKey: forgottenKey)
        defaults.set(try? JSONEncoder().encode(records(defaults: defaults)), forKey: recordsKey)
        if AndroidAgentBindingPreference.selected(defaults: defaults) == id {
            AndroidAgentBindingPreference.set(nil, defaults: defaults)
        }
    }
    static func permits(_ id: String, defaults: UserDefaults = .standard) -> Bool {
        !(defaults.stringArray(forKey: forgottenKey) ?? []).contains(id)
    }
    static func hasForgottenDevices(defaults: UserDefaults = .standard) -> Bool {
        !(defaults.stringArray(forKey: forgottenKey) ?? []).isEmpty
    }
    static func allowPairing(_ id: String, defaults: UserDefaults = .standard) {
        identityLock.lock(); defer { identityLock.unlock() }
        defaults.set(UUID().uuidString, forKey: identityRevisionKey)
        defaults.set((defaults.stringArray(forKey: forgottenKey) ?? []).filter { $0 != id }, forKey: forgottenKey)
    }
    static func rememberPeripheral(_ peripheralID: String, for id: String, defaults: UserDefaults = .standard) {
        var values = defaults.dictionary(forKey: peripheralsKey) as? [String: String] ?? [:]
        values[id] = peripheralID
        defaults.set(values, forKey: peripheralsKey)
    }
    static func permitsPeripheral(_ peripheralID: String, defaults: UserDefaults = .standard) -> Bool {
        let values = defaults.dictionary(forKey: peripheralsKey) as? [String: String] ?? [:]
        return !values.contains { $0.value == peripheralID && !permits($0.key, defaults: defaults) }
    }
    static func peripheralID(for id: String, defaults: UserDefaults = .standard) -> UUID? {
        guard permits(id, defaults: defaults),
              let value = (defaults.dictionary(forKey: peripheralsKey) as? [String: String])?[id] else { return nil }
        return UUID(uuidString: value)
    }
}

struct ConnectionModeRuntimePolicy: Equatable, Sendable {
    let mode: iTamasConnectionMode

    var startsVoWLAN: Bool { false }
    var startsBluetooth: Bool { mode == .bluetooth || mode == .automatic || mode == .localDual }
    var startsCloud: Bool { mode == .cloud || mode == .automatic }
    var allowsCrossModeFallback: Bool { mode == .automatic }

    /// CallKit is a legitimate native presentation for every real transport:
    /// VoWLAN, VoBLE, and cloud. Do not disable it merely because the media is
    /// local; system call UI and audio ownership must stay consistent.
    var usesCallKit: Bool { true }
}

/// Unified dial-up routing. Explicit mode never borrows other links; auto mode only before the call is established
/// Select by VoWLAN, VoBLE, Cloud order, and it is still fixed by LockedCallTransport after creation.
enum DialRouteSelector {
    static func preferred(
        mode: iTamasConnectionMode,
        vowlanReady: Bool,
        bluetoothReady: Bool,
        cloudReady: Bool
    ) -> CallTransport? {
        switch mode {
        case .vowlan:
            return nil
        case .bluetooth:
            return bluetoothReady ? .bluetooth : nil
        case .cloud:
            return cloudReady ? .cloud : nil
        case .localDual:
            return bluetoothReady ? .bluetooth : nil
        case .automatic:
            if bluetoothReady { return .bluetooth }
            if cloudReady { return .cloud }
            return nil
        }
    }
}

/// Explicit disconnect survives foreground recovery and app relaunch.
enum BridgeUserConnection {
    static var paused: Bool {
        get { UserDefaults.standard.bool(forKey: "airsim.bridge-user-disconnected") }
        set { UserDefaults.standard.set(newValue, forKey: "airsim.bridge-user-disconnected") }
    }
}
