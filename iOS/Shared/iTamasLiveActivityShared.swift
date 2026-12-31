import ActivityKit
import AppIntents
import Foundation
import SwiftUI
import WidgetKit

/// The active data that the main app shares with the Spirit Island extension, fields must remain streamlined and codeable.
struct iTamasCallActivityAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Transport: String, Codable, Hashable {
            case vowlan
            case bluetooth
            case cloud

            var title: String {
                switch self {
                case .vowlan: return "VoWLAN"
                case .bluetooth: return "Bluetooth"
                case .cloud: return "Cloud"
                }
            }

            var systemImage: String {
                switch self {
                case .vowlan: return "wifi"
                case .bluetooth: return "wave.3.right"
                case .cloud: return "icloud.fill"
                }
            }
        }

        let callID: String
        let number: String
        let displayName: String
        let phase: Phase
        let startedAt: Date
        let transport: Transport?
        /// Proximity tier from the active Android Bluetooth connection, from 0 to 4.
        let bluetoothSignalLevel: Int?
        /// Numeric Bluetooth RSSI in dBm (e.g. -52) when connected over VoBLE.
        let bluetoothRSSI: Int?
        /// Cellular status of module SIM; only shows in standby, offline vs. call status does not carry old snapshots.
        let signalDBM: Int?
        let operatorName: String?
        let networkMode: String?
        let radioBand: String?
        let downloadBytesPerSecond: Double?
        let uploadBytesPerSecond: Double?
        /// Current Android Agent for dial-up and media routing. Fields remain optional for compatibility with legacy Relay
        /// Pushed ContentState and avoid failed decoding of existing Live Activity when upgrading.
        let agentDeviceName: String?
        let agentPhoneNumber: String?
        let agentBatteryPercent: Int?
        let agentBatteryCharging: Bool?
        let agentKind: String?
        let pairedAgentCount: Int?
        let vowlanOnline: Bool?
        let bluetoothOnline: Bool?
        let cloudOnline: Bool?
        /// Complete standby list after sorting; page numbers maintained by master app. Optionally compatible with legacy ContentState.
        let agents: [AgentSummary]?
        /// 0-based current page; up to 5 units per page. Press page 1 when the old version did not have this field.
        let agentPage: Int?
        let cellLevels: [Int]?
        let cellularSIMs: [CellularSIM]?
        let missedCallCount: Int?
        let latestSMSName: String?
        let latestSMSSnippet: String?
        let missedCallNames: [String]?
        let lastEvent: BridgeEvent?
        let languageCode: String?

        enum BridgeEvent: String, Codable, Hashable {
            case sms
            case missedCall
        }

        struct CellularSIM: Codable, Hashable {
            let name: String
            let mode: String
            let dbm: Int?
            let level: Int?
        }

        struct AgentSummary: Codable, Hashable, Identifiable {
            let id: String
            let name: String
            let phoneNumber: String?
            var batteryPercent: Int? = nil
            var batteryCharging: Bool? = nil
            var bluetoothSignalLevel: Int? = nil
            let agentKind: String?
            let vowlanOnline: Bool
            let bluetoothOnline: Bool
            let cloudOnline: Bool
            let isCurrent: Bool

            var transport: Transport? {
                if vowlanOnline { return .vowlan }
                if bluetoothOnline { return .bluetooth }
                if cloudOnline { return .cloud }
                return nil
            }
        }

        init(
            callID: String,
            number: String,
            displayName: String,
            phase: Phase,
            startedAt: Date,
            transport: Transport? = nil,
            bluetoothSignalLevel: Int? = nil,
            bluetoothRSSI: Int? = nil,
            signalDBM: Int? = nil,
            operatorName: String? = nil,
            networkMode: String? = nil,
            radioBand: String? = nil,
            downloadBytesPerSecond: Double? = nil,
            uploadBytesPerSecond: Double? = nil,
            agentDeviceName: String? = nil,
            agentPhoneNumber: String? = nil,
            agentBatteryPercent: Int? = nil,
            agentBatteryCharging: Bool? = nil,
            agentKind: String? = nil,
            pairedAgentCount: Int? = nil,
            vowlanOnline: Bool? = nil,
            bluetoothOnline: Bool? = nil,
            cloudOnline: Bool? = nil,
            agents: [AgentSummary]? = nil,
            agentPage: Int? = nil,
            cellLevels: [Int]? = nil,
            cellularSIMs: [CellularSIM]? = nil,
            missedCallCount: Int? = nil,
            latestSMSName: String? = nil,
            latestSMSSnippet: String? = nil,
            missedCallNames: [String]? = nil,
            lastEvent: BridgeEvent? = nil,
            languageCode: String? = nil
        ) {
            self.cellLevels = cellLevels
            self.cellularSIMs = cellularSIMs
            self.callID = callID
            self.number = number
            self.displayName = displayName
            self.phase = phase
            self.startedAt = startedAt
            self.transport = transport
            self.bluetoothSignalLevel = bluetoothSignalLevel
            self.bluetoothRSSI = bluetoothRSSI
            self.signalDBM = signalDBM
            self.operatorName = operatorName
            self.networkMode = networkMode
            self.radioBand = radioBand
            self.downloadBytesPerSecond = downloadBytesPerSecond
            self.uploadBytesPerSecond = uploadBytesPerSecond
            self.agentDeviceName = agentDeviceName
            self.agentPhoneNumber = agentPhoneNumber
            self.agentBatteryPercent = agentBatteryPercent
            self.agentBatteryCharging = agentBatteryCharging
            self.agentKind = agentKind
            self.pairedAgentCount = pairedAgentCount
            self.vowlanOnline = vowlanOnline
            self.bluetoothOnline = bluetoothOnline
            self.cloudOnline = cloudOnline
            self.agents = agents
            self.agentPage = agentPage
            self.missedCallCount = missedCallCount
            self.latestSMSName = latestSMSName
            self.latestSMSSnippet = latestSMSSnippet
            self.missedCallNames = missedCallNames
            self.lastEvent = lastEvent
            self.languageCode = languageCode
        }

        enum Phase: String, Codable, Hashable {
            case standby
            case cloudStandby = "cloud_standby"
            case incoming
            case active
            case held
            case offline

            var title: String {
                switch self {
                case .standby: return "Agent Standby"
                case .cloudStandby: return "Cloud Online"
                case .incoming: return "The Agent Caller"
                case .active: return "On Call"
                case .held: return "Call Hold"
                case .offline: return "Agent is offline"
                }
            }
        }
    }

    let moduleName: String
}

extension iTamasCallActivityAttributes.ContentState {
    /// Produces a clean offline snapshot preserving device identity and unread badges
    /// while clearing all live channel flags, SIM bars, BLE RSSI, and every agent row's
    /// online indicators. Shared by `liveActivityDisplayState(isStale:)` and
    /// `LiveActivityController.prepareForTermination(bluetoothReady:)`.
    func offlineSnapshot() -> Self {
        let zeroedCellLevels = cellLevels?.map { _ in 0 }
        let zeroedSIMs = cellularSIMs?.map { sim in
            CellularSIM(name: sim.name, mode: "", dbm: nil, level: 0)
        }
        let offlineAgents = agents?.map { agent in
            AgentSummary(
                id: agent.id,
                name: agent.name,
                phoneNumber: agent.phoneNumber,
                batteryPercent: agent.batteryPercent,
                batteryCharging: agent.batteryCharging,
                bluetoothSignalLevel: nil,
                agentKind: agent.agentKind,
                vowlanOnline: false,
                bluetoothOnline: false,
                cloudOnline: false,
                isCurrent: agent.isCurrent
            )
        }
        return Self(
            callID: "",
            number: "",
            displayName: "Agent is offline",
            phase: .offline,
            startedAt: startedAt,
            transport: transport,
            bluetoothSignalLevel: nil,
            bluetoothRSSI: nil,
            agentDeviceName: agentDeviceName,
            agentPhoneNumber: agentPhoneNumber,
            agentBatteryPercent: agentBatteryPercent,
            agentBatteryCharging: agentBatteryCharging,
            agentKind: agentKind,
            pairedAgentCount: pairedAgentCount,
            vowlanOnline: false,
            bluetoothOnline: false,
            cloudOnline: false,
            agents: offlineAgents,
            agentPage: agentPage,
            cellLevels: zeroedCellLevels,
            cellularSIMs: zeroedSIMs,
            missedCallCount: missedCallCount,
            latestSMSName: latestSMSName,
            latestSMSSnippet: latestSMSSnippet,
            missedCallNames: missedCallNames,
            lastEvent: lastEvent,
            languageCode: languageCode
        )
    }

    /// Preserves live Bluetooth standby and current SIM signal bars across an
    /// AccessorySetupKit / CoreBluetooth background relaunch while immediately clearing
    /// process-bound VoWLAN and Cloud/Relay flags.
    func bluetoothTerminationSnapshot() -> Self {
        let bleAgents = agents?.map { agent in
            AgentSummary(
                id: agent.id,
                name: agent.name,
                phoneNumber: agent.phoneNumber,
                batteryPercent: agent.batteryPercent,
                batteryCharging: agent.batteryCharging,
                bluetoothSignalLevel: agent.bluetoothOnline ? agent.bluetoothSignalLevel : nil,
                agentKind: agent.agentKind,
                vowlanOnline: false,
                bluetoothOnline: agent.bluetoothOnline,
                cloudOnline: false,
                isCurrent: agent.isCurrent
            )
        }
        return Self(
            callID: "",
            number: "",
            displayName: "Wait for the agent to call.",
            phase: .standby,
            startedAt: startedAt,
            transport: .bluetooth,
            bluetoothSignalLevel: bluetoothSignalLevel,
            bluetoothRSSI: bluetoothRSSI,
            signalDBM: signalDBM,
            operatorName: operatorName,
            networkMode: networkMode,
            radioBand: radioBand,
            downloadBytesPerSecond: nil,
            uploadBytesPerSecond: nil,
            agentDeviceName: agentDeviceName,
            agentPhoneNumber: agentPhoneNumber,
            agentBatteryPercent: agentBatteryPercent,
            agentBatteryCharging: agentBatteryCharging,
            agentKind: agentKind,
            pairedAgentCount: pairedAgentCount,
            vowlanOnline: false,
            bluetoothOnline: true,
            cloudOnline: false,
            agents: bleAgents,
            agentPage: agentPage,
            cellLevels: cellLevels,
            cellularSIMs: cellularSIMs,
            missedCallCount: missedCallCount,
            latestSMSName: latestSMSName,
            latestSMSSnippet: latestSMSSnippet,
            missedCallNames: missedCallNames,
            lastEvent: lastEvent,
            languageCode: languageCode
        )
    }

    func liveActivityDisplayState(isStale: Bool) -> Self {
        let expiredLocal = phase == .standby
            && (bluetoothOnline == true || vowlanOnline == true
                || transport == .bluetooth || transport == .vowlan)
        let expiredRelay = phase == .cloudStandby
            && (cloudOnline == true || transport == .cloud || bluetoothOnline != true)
        if isStale, expiredLocal || expiredRelay {
            return offlineSnapshot()
        }
        // CallKit exclusively owns in-call UI. Even an activity created by an older
        // build must never render a call phase, timer or hangup button.
        guard phase == .incoming || phase == .active || phase == .held else { return self }
        return Self(
            callID: "",
            number: "",
            displayName: "Wait for the agent to call.",
            phase: .standby,
            startedAt: startedAt,
            transport: transport,
            bluetoothSignalLevel: bluetoothSignalLevel,
            bluetoothRSSI: bluetoothRSSI,
            agentDeviceName: agentDeviceName,
            agentPhoneNumber: agentPhoneNumber,
            agentBatteryPercent: agentBatteryPercent,
            agentBatteryCharging: agentBatteryCharging,
            agentKind: agentKind,
            pairedAgentCount: pairedAgentCount,
            vowlanOnline: vowlanOnline,
            bluetoothOnline: bluetoothOnline,
            cloudOnline: cloudOnline,
            agents: agents,
            agentPage: agentPage,
            cellLevels: cellLevels,
            cellularSIMs: cellularSIMs,
            missedCallCount: missedCallCount,
            latestSMSName: latestSMSName,
            latestSMSSnippet: latestSMSSnippet,
            missedCallNames: missedCallNames,
            lastEvent: lastEvent
        )
    }
}

enum BluetoothProximitySignal {
    static func level(forRSSI rssi: Int) -> Int {
        guard rssi < 0 && rssi != 127 else { return 0 }
        if rssi >= -60 { return 4 }
        if rssi >= -72 { return 3 }
        if rssi >= -84 { return 2 }
        if rssi >= -95 { return 1 }
        return 0
    }
}

enum LiveActivityAgentPaging {
    static let pageSize = 3

    static func pageCount(for total: Int) -> Int {
        max(1, (max(0, total) + pageSize - 1) / pageSize)
    }

    static func pageIndex(_ requested: Int?, for total: Int) -> Int {
        min(max(0, requested ?? 0), pageCount(for: total) - 1)
    }

    static func slice<T>(_ values: [T], requestedPage: Int?) -> [T] {
        let page = pageIndex(requestedPage, for: values.count)
        let start = page * pageSize
        guard start < values.count else { return [] }
        return Array(values[start..<min(values.count, start + pageSize)])
    }
}

enum LiveActivityVisualPolicy {
    static func usesGlass(
        for phase: iTamasCallActivityAttributes.ContentState.Phase
    ) -> Bool {
        switch phase {
        case .standby, .cloudStandby, .incoming, .active, .held, .offline:
            return true
        }
    }
}

enum LiveActivityVisibilityPreference {
    static let key = "itamas.live-activity-enabled"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }

    static func registrationToken(
        _ storedToken: String,
        defaults: UserDefaults = .standard
    ) -> String {
        isEnabled(defaults: defaults) ? storedToken : ""
    }
}

enum IslandActionLayout {
    static let buttonSide: CGFloat = 44
    static let buttonSpacing: CGFloat = 8

    static func reservedWidth(for phase: iTamasCallActivityAttributes.ContentState.Phase) -> CGFloat {
        switch phase {
        case .incoming: return buttonSide * 2 + buttonSpacing
        case .active, .held: return buttonSide
        case .standby, .cloudStandby, .offline: return 0
        }
    }
}

enum iTamasLiveActivityAction: String, Equatable, Sendable {
    case answer
    case reject
    case hangup
    case switchAgent
}

enum iTamasLiveActivityActionRouting {
    static func opensApp(for transport: iTamasCallActivityAttributes.ContentState.Transport?) -> Bool {
        transport == .bluetooth || transport == .vowlan
    }
}

enum iTamasLiveActivityActionURL {
    static func make(action: iTamasLiveActivityAction, callID: String) -> URL? {
        guard !callID.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "itamas"
        components.host = "call"
        components.path = "/\(action.rawValue)"
        components.queryItems = [URLQueryItem(name: "call_id", value: callID)]
        return components.url
    }

    static func parse(_ url: URL) -> (action: iTamasLiveActivityAction, callID: String)? {
        guard url.scheme?.lowercased() == "itamas",
              url.host?.lowercased() == "call",
              let action = iTamasLiveActivityAction(
                rawValue: url.path.trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
              ),
              let components = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let callID = components.queryItems?.first(where: { $0.name == "call_id" })?.value,
              !callID.isEmpty else { return nil }
        return (action, callID)
    }
}

/// The Live Activity intent runs in the app process. AppModel installs this
/// handler so cloud/VoBLE/VoWLAN calls use the same authoritative path as the
/// in-app buttons instead of a hard-coded module address.
@MainActor
enum LiveActivityActionBridge {
    static var handler: ((iTamasLiveActivityAction, String) async -> Bool)?
    static var agentSelectionHandler: ((String) async -> Bool)?

    static func perform(_ action: iTamasLiveActivityAction, callID: String) async -> Bool {
        // A cold launch may still be initializing AppModel; give it a short window.
        for _ in 0..<20 {
            if let handler { return await handler(action, callID) }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }

    static func selectAgent(_ agentID: String) async -> Bool {
        guard !agentID.isEmpty else { return false }
        for _ in 0..<20 {
            if let agentSelectionHandler { return await agentSelectionHandler(agentID) }
            try? await Task.sleep(for: .milliseconds(100))
        }
        return false
    }
}

/// The action only takes in-app unified processing, no longer saves or guesses the Android control address.

@available(iOS 17.0, *)
struct AnsweriTamasCallIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Answer module call"
    static var openAppWhenRun = false

    @Parameter(title: "Call ID") var callID: String

    init() { callID = "" }
    init(callID: String) { self.callID = callID }

    func perform() async throws -> some IntentResult {
        guard await LiveActivityActionBridge.perform(.answer, callID: callID) else {
            throw LiveActivityActionError.appUnavailable
        }
        return .result()
    }
}

@available(iOS 17.0, *)
struct RejectiTamasCallIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Deny module call"
    static var openAppWhenRun = false

    @Parameter(title: "Call ID") var callID: String

    init() { callID = "" }
    init(callID: String) { self.callID = callID }

    func perform() async throws -> some IntentResult {
        guard await LiveActivityActionBridge.perform(.reject, callID: callID) else {
            throw LiveActivityActionError.appUnavailable
        }
        return .result()
    }
}

/// Standby flip to next page Android Agent; do not turn pages during calls, avoid media/control sessions
/// Drift across devices. Single devices can still be selected by in-line clicks.
@available(iOS 17.0, *)
struct SwitchiTamasAgentIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Next Next post: Android Agent"
    static var openAppWhenRun = false

    init() {}

    func perform() async throws -> some IntentResult {
        guard await LiveActivityActionBridge.perform(.switchAgent, callID: "") else {
            throw LiveActivityActionError.appUnavailable
        }
        return .result()
    }
}

@available(iOS 17.0, *)
struct SelectiTamasAgentIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Switch to the Android Agent"
    static var openAppWhenRun = false

    @Parameter(title: "Agent ID") var agentID: String

    init() { agentID = "" }
    init(agentID: String) { self.agentID = agentID }

    func perform() async throws -> some IntentResult {
        guard await LiveActivityActionBridge.selectAgent(agentID) else {
            throw LiveActivityActionError.appUnavailable
        }
        return .result()
    }
}

@available(iOS 17.0, *)
struct HangUpiTamasCallIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Hang up module calls"
    static var openAppWhenRun = false

    @Parameter(title: "Call ID") var callID: String

    init() { callID = "" }
    init(callID: String) { self.callID = callID }

    func perform() async throws -> some IntentResult {
        guard await LiveActivityActionBridge.perform(.hangup, callID: callID) else {
            throw LiveActivityActionError.appUnavailable
        }
        return .result()
    }
}

/// Background intents use the host's existing connection/binding paths. The
/// extension never changes preferences or establishes a transport on its own.
/// Cross-process Control Center IPC fallback (Extension <-> Host App via App Group + Darwin Notify).
enum iTamasControlIPC {
    static let darwinNotificationName = "com.itamas.control.command"
    static let cmdAirplaneToggle = "com.itamas.cc.cmd.airplane.toggle"
    static let cmdAirplaneOn = "com.itamas.cc.cmd.airplane.on"
    static let cmdAirplaneOff = "com.itamas.cc.cmd.airplane.off"
    static let cmdMobileDataToggle = "com.itamas.cc.cmd.mobile_data.toggle"
    static let cmdMobileDataOn = "com.itamas.cc.cmd.mobile_data.on"
    static let cmdMobileDataOff = "com.itamas.cc.cmd.mobile_data.off"
    static let cmdDataSIMNext = "com.itamas.cc.cmd.data_sim.next"
    static let cmdHotspotToggle = "com.itamas.cc.cmd.hotspot.toggle"
    static let cmdHotspotOn = "com.itamas.cc.cmd.hotspot.on"
    static let cmdHotspotOff = "com.itamas.cc.cmd.hotspot.off"

    static func directDarwinName(action: String, target: String = "toggle") -> String? {
        switch (action, target) {
        case ("airplane", "on"), ("airplane", "true"), ("airplane", "1"): return cmdAirplaneOn
        case ("airplane", "off"), ("airplane", "false"), ("airplane", "0"): return cmdAirplaneOff
        case ("airplane", _): return cmdAirplaneToggle
        case ("mobile_data", "on"), ("mobile_data", "true"), ("mobile_data", "1"): return cmdMobileDataOn
        case ("mobile_data", "off"), ("mobile_data", "false"), ("mobile_data", "0"): return cmdMobileDataOff
        case ("mobile_data", _): return cmdMobileDataToggle
        case ("data_sim", _): return cmdDataSIMNext
        case ("hotspot", "on"), ("hotspot", "true"), ("hotspot", "1"): return cmdHotspotOn
        case ("hotspot", "off"), ("hotspot", "false"), ("hotspot", "0"): return cmdHotspotOff
        case ("hotspot", _): return cmdHotspotToggle
        default: return nil
        }
    }

    struct Request: Codable, Sendable {
        let id: String
        let action: String
        let expected: String
        let target: String
        let createdAt: Date
    }

    struct Response: Codable, Sendable {
        let id: String
        let ok: Bool
        let finishedAt: Date
    }

    private static var containerURL: URL? {
        iTamasSharedGroupContainer.containerURL()
    }

    private static var reqURL: URL? { containerURL?.appendingPathComponent("control-ipc-req.json") }
    private static var resURL: URL? { containerURL?.appendingPathComponent("control-ipc-res.json") }

    static func sendAndWait(action: String, expected: String, target: String) async -> Bool {
        iTamasDarwinStateBridge.ensureStateObserverInstalled()
        let beforeAck = iTamasDarwinStateBridge.read().ackSeq
        let beforeLocalAck = iTamasDarwinStateBridge.localAckSnapshot().seq
        let reqID = UUID().uuidString
        var wroteAppGroup = false
        if let reqURL,
           let data = try? JSONEncoder().encode(Request(id: reqID, action: action, expected: expected, target: target, createdAt: Date())) {
            if (try? data.write(to: reqURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])) != nil {
                wroteAppGroup = true
            }
        }
        // Always post the action+state-specific Darwin notification — works with ZERO App Group on sideloaded IPAs!
        if let directName = directDarwinName(action: action, target: target) {
            iTamasDarwinStateBridge.postNotification(directName)
        } else if wroteAppGroup {
            iTamasDarwinStateBridge.postNotification(darwinNotificationName)
        }
        for _ in 0..<55 {
            guard !Task.isCancelled else { return false }
            try? await Task.sleep(for: .milliseconds(150))
            let afterSnap = iTamasDarwinStateBridge.read()
            if afterSnap.valid && afterSnap.ackSeq != beforeAck {
                return afterSnap.ackOK
            }
            let localAck = iTamasDarwinStateBridge.localAckSnapshot()
            if localAck.seq != beforeLocalAck {
                return localAck.ok
            }
            if wroteAppGroup, let resURL,
               let resData = try? Data(contentsOf: resURL),
               let res = try? JSONDecoder().decode(Response.self, from: resData),
               res.id == reqID {
                return res.ok
            }
        }
        return false
    }

    static func consumePendingRequest() -> Request? {
        guard let reqURL, let data = try? Data(contentsOf: reqURL),
              let req = try? JSONDecoder().decode(Request.self, from: data),
              Date().timeIntervalSince(req.createdAt) < 15 else { return nil }
        try? FileManager.default.removeItem(at: reqURL)
        return req
    }

    static func writeResponse(id: String, ok: Bool) {
        guard let resURL,
              let data = try? JSONEncoder().encode(Response(id: id, ok: ok, finishedAt: Date())) else { return }
        try? data.write(to: resURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }
}

@MainActor
enum iTamasWidgetControlBridge {
    static var handler: ((String, String, String) async -> Bool)?
    /// Installed by the app entry point, without requiring a visible scene.
    static var bootstrap: (() -> Void)?

    static func perform(action: String, expected: String, target: String) async -> Bool {
        // Fast path when executed in the host app process (LiveActivityIntent).
        if handler == nil { bootstrap?() }
        if handler != nil || bootstrap != nil {
            for _ in 0..<50 {
                guard !Task.isCancelled else { return false }
                if handler == nil { bootstrap?() }
                if let handler { return await handler(action, expected, target) }
                try? await Task.sleep(for: .milliseconds(100))
            }
            return false
        }
        // Fallback when iOS executes the Control Center intent inside the Widget Extension process.
        return await iTamasControlIPC.sendAndWait(action: action, expected: expected, target: target)
    }
}

@available(iOS 17.0, *)
struct iTamasWidgetSwitchIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Switch iTamas connection"
    static var openAppWhenRun = false
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }
    @Parameter(title: "Operation") var action: String
    @Parameter(title: "Current Value") var expected: String
    @Parameter(title: "Target Value") var target: String

    init() { action = ""; expected = ""; target = "" }
    init(action: String, expected: String, target: String) {
        self.action = action; self.expected = expected; self.target = target
    }
    func perform() async throws -> some IntentResult {
        guard await iTamasWidgetControlBridge.perform(action: action, expected: expected, target: target) else {
            throw iTamasWidgetSwitchError.unavailable
        }
        return .result()
    }
}

/// Control Center & Shortcuts Airplane Mode toggle (iOS 18+).
/// Conforms to LiveActivityIntent so iOS executes directly in the Host App in background,
/// with automatic Zero-AppGroup Darwin IPC fallback when sideloaded.
@available(iOS 18.0, *)
struct ToggleAndroidAirplaneModeIntent: SetValueIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "Airplane Mode"
    static var openAppWhenRun: Bool = false
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }

    @Parameter(title: "Airplane Mode")
    var value: Bool

    init() {
        self.value = false
    }

    init(value: Bool) {
        self.value = value
    }

    func perform() async throws -> some IntentResult {
        let desired = value
        _ = await iTamasWidgetControlBridge.perform(
            action: "airplane",
            expected: "",
            target: desired ? "on" : "off"
        )
        // Only the host publishes confirmed state. A late intent completion
        // must never overwrite a newer Android update with the requested value.
        ControlCenter.shared.reloadControls(ofKind: iTamasAirplaneControlState.kind)
        try? await Task.sleep(for: .milliseconds(80))
        return .result()
    }
}

/// Synced Android SIM entity exposed to the Control Center Mobile Data configuration picker (iOS 18+).
@available(iOS 18.0, *)
struct iTamasDataSIMEntity: AppEntity, Hashable, Sendable {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Data SIM"
    static let defaultQuery = iTamasDataSIMQuery()

    let id: String
    let label: String
    let subID: Int?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: LocalizedStringResource(stringLiteral: label))
    }

    static var activeDefault: iTamasDataSIMEntity {
        let isFa = PresentationLocalizer.selectedLanguage == "fa"
        return iTamasDataSIMEntity(
            id: "auto",
            label: isFa ? "سیم‌کارت فعال (خودکار)" : "Active SIM (Auto)",
            subID: nil
        )
    }
}

@available(iOS 18.0, *)
struct iTamasDataSIMQuery: EntityQuery, Sendable {
    init() {}
    func entities(for identifiers: [String]) async throws -> [iTamasDataSIMEntity] {
        let all = allEntities()
        return identifiers.compactMap { id in all.first(where: { $0.id == id }) }
    }

    func suggestedEntities() async throws -> [iTamasDataSIMEntity] {
        allEntities()
    }

    func defaultResult() async -> iTamasDataSIMEntity? {
        .activeDefault
    }

    private func allEntities() -> [iTamasDataSIMEntity] {
        let state = iTamasMobileDataControlStore().load()
        var items: [iTamasDataSIMEntity] = [.activeDefault]
        for sim in state.sims {
            items.append(iTamasDataSIMEntity(id: sim.id, label: sim.displayTitle, subID: sim.subID))
        }
        return items
    }
}

/// Control Center configuration intent allowing the user to pick/switch Data SIM on the widget (iOS 18+).
@available(iOS 18.0, *)
struct iTamasMobileDataConfigurationIntent: ControlConfigurationIntent {
    static var title: LocalizedStringResource = "Mobile Data SIM"
    static var isDiscoverable: Bool = false

    @Parameter(title: "Data SIM")
    var sim: iTamasDataSIMEntity?

    init() {}
    init(sim: iTamasDataSIMEntity?) { self.sim = sim }
}

/// Control Center & Shortcuts Mobile Data toggle (iOS 18+).
@available(iOS 18.0, *)
struct ToggleAndroidMobileDataIntent: SetValueIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "Mobile Data"
    static var openAppWhenRun: Bool = false
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }

    @Parameter(title: "Mobile Data")
    var value: Bool

    init() {
        self.value = false
    }

    init(value: Bool) {
        self.value = value
    }

    func perform() async throws -> some IntentResult {
        let desired = value
        _ = await iTamasWidgetControlBridge.perform(
            action: "mobile_data",
            expected: "",
            target: desired ? "on" : "off"
        )
        // Only the host publishes confirmed state. A late intent completion
        // must never overwrite a newer Android update with the requested value.
        ControlCenter.shared.reloadControls(ofKind: iTamasMobileDataControlState.kind)
        try? await Task.sleep(for: .milliseconds(80))
        return .result()
    }
}

/// Control Center & Shortcuts Data SIM switch (iOS 18+).
@available(iOS 18.0, *)
struct SwitchAndroidDataSIMIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "Switch Data SIM"
    static var openAppWhenRun: Bool = false
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }

    init() {}

    func perform() async throws -> some IntentResult {
        _ = await iTamasWidgetControlBridge.perform(action: "data_sim", expected: "", target: "next")
        return .result()
    }
}

/// Control Center & Shortcuts Hotspot toggle (iOS 18+).
@available(iOS 18.0, *)
struct ToggleAndroidHotspotIntent: SetValueIntent, LiveActivityIntent {
    static var title: LocalizedStringResource = "Hotspot"
    static var openAppWhenRun: Bool = false
    @available(iOS 26.0, *)
    static var supportedModes: IntentModes { .background }

    @Parameter(title: "Hotspot")
    var value: Bool

    init() {
        self.value = false
    }

    init(value: Bool) {
        self.value = value
    }

    func perform() async throws -> some IntentResult {
        let desired = value
        _ = await iTamasWidgetControlBridge.perform(
            action: "hotspot",
            expected: "",
            target: desired ? "on" : "off"
        )
        // Only the host publishes confirmed state. A late intent completion
        // must never overwrite a newer Android update with the requested value.
        ControlCenter.shared.reloadControls(ofKind: iTamasHotspotControlState.kind)
        try? await Task.sleep(for: .milliseconds(80))
        return .result()
    }
}

private enum iTamasWidgetSwitchError: LocalizedError {
    case unavailable
    var errorDescription: String? { "Can’t switch at the moment. Please end the call or try again after the widget refreshes." }
}

private enum LiveActivityActionError: LocalizedError {
    case appUnavailable

    var errorDescription: String? {
        switch self {
        case .appUnavailable: return "Please process the call within the iTamas App"
        }
    }
}

enum LiveActivityNumberFormatter {
    private static let twoDigitCountryCodes: Set<String> = [
        "20", "27", "30", "31", "32", "33", "34", "36", "39", "40", "41", "43", "44", "45", "46", "47", "48", "49",
        "51", "52", "53", "54", "55", "56", "57", "58", "60", "61", "62", "63", "64", "65", "66", "81", "82", "84",
        "86", "90", "91", "92", "93", "94", "95", "98",
    ]
    private static let threeDigitCountryCodes: Set<String> = [
        "211", "212", "213", "216", "218", "220", "221", "222", "223", "224", "225", "226", "227", "228", "229",
        "230", "231", "232", "233", "234", "235", "236", "237", "238", "239", "240", "241", "242", "243", "244",
        "245", "246", "247", "248", "249", "250", "251", "252", "253", "254", "255", "256", "257", "258", "260",
        "261", "262", "263", "264", "265", "266", "267", "268", "269", "290", "291", "297", "298", "299",
        "350", "351", "352", "353", "354", "355", "356", "357", "358", "359", "370", "371", "372", "373", "374",
        "375", "376", "377", "378", "379", "380", "381", "382", "383", "385", "386", "387", "389",
        "420", "421", "423", "500", "501", "502", "503", "504", "505", "506", "507", "508", "509",
        "590", "591", "592", "593", "594", "595", "596", "597", "598", "599",
        "670", "672", "673", "674", "675", "676", "677", "678", "679", "680", "681", "682", "683", "685",
        "686", "687", "688", "689", "690", "691", "692", "850", "852", "853", "855", "856", "880", "886", "960",
        "961", "962", "963", "964", "965", "966", "967", "968", "970", "971", "972", "973", "974", "975", "976",
        "977", "992", "993", "994", "995", "996", "998",
    ]

    /// Show the full synced phone number. The Live Activity is the user's own
    /// active-call surface, so a masked suffix is not useful and caused wrong
    /// country-code/last-four displays.
    static func display(_ raw: String?) -> String {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        guard !trimmed.isEmpty else { return "Not Configured" }
        var digits = String(trimmed.filter(\.isNumber))
        guard digits.count >= 7 else { return trimmed }
        if trimmed.hasPrefix("00"), digits.hasPrefix("00") { digits.removeFirst(2) }
        return trimmed.hasPrefix("+") || trimmed.hasPrefix("00") ? "+\(digits)" : digits
    }

    private static func countryCode(_ digits: String) -> String {
        if digits.hasPrefix("1") || digits.hasPrefix("7") { return String(digits.prefix(1)) }
        let two = String(digits.prefix(2))
        if twoDigitCountryCodes.contains(two) { return two }
        let three = String(digits.prefix(3))
        if threeDigitCountryCodes.contains(three) { return three }
        return two
    }
}


// Presentation only: these cases are never encoded into an ActivityKit/APNs payload.
// “Dual local” means both local links are available, not simultaneous audio routing.
enum LiveActivityConnectionMark: CaseIterable {
    case vowlan, bluetooth, dualLocal, cloud, offline, unknown

    var title: String {
        switch self {
        case .vowlan: return "VoWLAN"
        case .bluetooth: return "Bluetooth"
        case .dualLocal: return "VoWLAN + Bluetooth"
        case .cloud: return "Cloud"
        case .offline: return "Offline"
        case .unknown: return "Connection method unknown"
        }
    }

    var color: Color {
        switch self {
        case .vowlan, .dualLocal: return .green
        case .bluetooth: return Color(red: 0.30, green: 0.66, blue: 1)
        case .cloud: return .cyan
        case .offline, .unknown: return .gray
        }
    }

    static func resolve(_ state: iTamasCallActivityAttributes.ContentState) -> Self {
        if state.phase == .offline { return .offline }
        if state.phase == .cloudStandby || state.transport == .cloud { return .cloud }
        if state.vowlanOnline == true && state.bluetoothOnline == true { return .dualLocal }
        // The selected transport remains authoritative; optional flags may be absent
        // in older pushes. Never infer a selected cloud route from availability alone.
        switch state.transport {
        case .vowlan: return .vowlan
        case .bluetooth: return .bluetooth
        case .cloud: return .cloud
        case nil:
            if state.vowlanOnline == true { return .vowlan }
            if state.bluetoothOnline == true { return .bluetooth }
            if state.cloudOnline == true { return .cloud }
            return .unknown
        }
    }

    static func resolve(_ agent: iTamasCallActivityAttributes.ContentState.AgentSummary) -> Self {
        if agent.vowlanOnline && agent.bluetoothOnline { return .dualLocal }
        if agent.vowlanOnline { return .vowlan }
        if agent.bluetoothOnline { return .bluetooth }
        if agent.cloudOnline { return .cloud }
        return .offline
    }
}

/// Shared by compact/minimal islands, the expanded badge and the device list.
/// Fixed optical bounds avoid layout jumps; shape and accessibility labels also
/// distinguish modes when color is unavailable. No animation or extra glass layer.
struct LiveActivityConnectionIcon: View {
    let mark: LiveActivityConnectionMark
    var size: CGFloat = 18

    var body: some View {
        Group {
            switch mark {
            case .vowlan:
                symbol("wifi")
            case .bluetooth:
                bluetooth(height: size)
            case .dualLocal:
                HStack(spacing: size * 0.13) {
                    Image(systemName: "wifi")
                        .font(.system(size: size * 0.72, weight: .semibold))
                    bluetooth(height: size * 0.88)
                }
            case .cloud:
                symbol("cloud")
            case .offline:
                symbol("wifi.slash")
            case .unknown:
                symbol("antenna.radiowaves.left.and.right")
            }
        }
        .foregroundStyle(mark.color)
        .frame(width: size * (mark == .dualLocal ? 1.55 : 1.25), height: size * 1.15)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(mark == .dualLocal ? "VoWLAN Both on line with Bluetooth" : mark.title)
    }

    private func symbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: size, weight: .semibold))
    }

    private func bluetooth(height: CGFloat) -> some View {
        BluetoothConnectionShape()
            .stroke(style: StrokeStyle(lineWidth: max(1, height * 0.115), lineCap: .round, lineJoin: .round))
            .frame(width: height * 0.52, height: height)
    }
}

/// Bluetooth rune, drawn rather than using an unrelated radio/speaker SF Symbol.
private struct BluetoothConnectionShape: Shape {
    func path(in rect: CGRect) -> Path {
        var path = Path()
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * y)
        }
        path.move(to: point(0.08, 0.25))
        path.addLine(to: point(0.92, 0.75))
        path.addLine(to: point(0.44, 0.98))
        path.addLine(to: point(0.44, 0.02))
        path.addLine(to: point(0.92, 0.25))
        path.addLine(to: point(0.08, 0.75))
        return path
    }
}
