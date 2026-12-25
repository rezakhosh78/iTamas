import Foundation

struct AndroidBatteryReading: Codable, Equatable, Sendable {
    let percent: Int
    let charging: Bool
    let observedAtMS: Double
    enum CodingKeys: String, CodingKey { case percent, charging; case observedAtMS = "observed_at_ms" }
    init(percent: Int, charging: Bool, observedAtMS: Double) {
        self.percent = percent; self.charging = charging; self.observedAtMS = observedAtMS
    }
    init(from decoder: Decoder) throws {
        let values = try? decoder.container(keyedBy: CodingKeys.self)
        percent = (try? values?.decode(Int.self, forKey: .percent)) ?? -1
        charging = (try? values?.decode(Bool.self, forKey: .charging)) ?? false
        observedAtMS = (try? values?.decode(Double.self, forKey: .observedAtMS)) ?? 0
    }
    var observedAt: Date { Date(timeIntervalSince1970: observedAtMS / 1000) }
    func isFresh(at now: Date) -> Bool {
        let age = now.timeIntervalSince(observedAt)
        return (0...100).contains(percent) && observedAtMS.isFinite && observedAtMS > 0
            && age >= -60 && age < iTamasWidgetSnapshot.freshness
    }
    var symbol: String {
        if charging { return "battery.100percent.bolt" }
        if percent <= 10 { return "battery.0percent" }
        if percent <= 35 { return "battery.25percent" }
        if percent <= 60 { return "battery.50percent" }
        if percent <= 85 { return "battery.75percent" }
        return "battery.100percent"
    }
}

/// A display snapshot with masked call numbers and bounded SMS previews.
/// Never contains pairing secrets or endpoints, or authorizes a carrier command.
struct iTamasWidgetSnapshot: Codable, Equatable, Sendable {
    static let kind = "iTamasDeviceWidget"
    static let freshness: TimeInterval = 300
    static let recentRecordLimit = 5
    static func badgeText(_ count: Int) -> String? {
        count > 0 ? (count > 99 ? "99+" : String(count)) : nil
    }
    var version = 1
    var generatedAt: Date
    var devices: [Device]
    var calls: [RecentCall]
    // Optional for compatibility with snapshots saved before SMS summaries.
    var messages: [RecentMessage]? = nil
    var controls: Controls? = nil

    struct Controls: Codable, Equatable, Sendable {
        let mode: String
        let modeTitle: String
        let nextMode: String
        let nextModeTitle: String
        let currentAgentID: String
        let nextAgentID: String?
        let nextAgentName: String?
        let blockedByCall: Bool
    }

    struct RecentMessage: Codable, Equatable, Sendable {
        let agentID: String?
        let date: Date
        let incoming: Bool
        var contentPreview: String? = nil
        var unread: Bool? = nil

        var displayText: String { contentPreview ?? "Open to view text message content" }
    }

    static func messagePreview(_ content: String) -> String {
        let singleLine = content.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
        return singleLine.isEmpty ? "(empty text message)" : String(singleLine.prefix(120))
    }

    func latestCall(for agentID: String) -> RecentCall? {
        recentCalls(for: agentID).first
    }
    func latestMessage(for agentID: String) -> RecentMessage? {
        recentMessages(for: agentID).first
    }

    /// Limit per paired device, not globally: one busy phone must not evict another's history.
    static func recentRecords<T>(_ records: [T], for agentID: String,
                                 agent: KeyPath<T, String?>, date: KeyPath<T, Date>) -> [T] {
        records.enumerated().filter { $0.element[keyPath: agent] == agentID }
            .sorted {
                let left = $0.element[keyPath: date], right = $1.element[keyPath: date]
                return left == right ? $0.offset < $1.offset : left > right
            }.prefix(recentRecordLimit).map(\.element)
    }
    func recentCalls(for agentID: String) -> [RecentCall] {
        Self.recentRecords(calls, for: agentID, agent: \.agentID, date: \.date)
    }
    func recentMessages(for agentID: String) -> [RecentMessage] {
        Self.recentRecords(messages ?? [], for: agentID, agent: \.agentID, date: \.date)
    }

    struct Device: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let name: String
        let transport: String
        let recentlyReachable: Bool
        let observedAt: Date?
        var batteryPercent: Int? = nil
        var battery: AndroidBatteryReading? = nil
        var unreadMessages: Int? = nil
        var unseenMissedCalls: Int? = nil

        func isFresh(at date: Date) -> Bool {
            guard let observedAt else { return false }
            return date.timeIntervalSince(observedAt) >= -60
                && date.timeIntervalSince(observedAt) < iTamasWidgetSnapshot.freshness
        }
        func status(at date: Date) -> String {
            guard isFresh(at: date) else { return "Status to be refreshed" }
            return recentlyReachable ? "Recently Online" : "Disconnected"
        }
    }
    struct RecentCall: Codable, Equatable, Identifiable, Sendable {
        let id: String
        let agentID: String?
        let maskedNumber: String
        let date: Date
        let incoming: Bool
        let missed: Bool
        var unseen: Bool? = nil
    }
    static var empty: Self { .init(generatedAt: .distantPast, devices: [], calls: []) }
    static func mask(_ number: String?) -> String {
        let digits = (number ?? "").filter(\.isNumber)
        guard digits.count >= 7 else { return "The number is hidden" }
        return "\(digits.prefix(3)) •••• \(digits.suffix(4))"
    }
    /// Future entries turn old observations neutral even when the app sleeps.
    func expirationDates(after now: Date) -> [Date] {
        Array(Set((devices.compactMap { $0.observedAt?.addingTimeInterval(Self.freshness) }
                   + devices.compactMap { $0.battery?.observedAt.addingTimeInterval(Self.freshness) })
            .filter { $0 > now })).sorted()
    }
    static func preview(at now: Date = Date()) -> Self {
        .init(generatedAt: now, devices: [
            .init(id: "preview-galaxy", name: "Galaxy", transport: "VoWLAN", recentlyReachable: true,
                  observedAt: now, batteryPercent: 82,
                  battery: .init(percent: 82, charging: false, observedAtMS: now.timeIntervalSince1970 * 1000)),
            .init(id: "preview-redmi", name: "Redmi", transport: "VoBLE", recentlyReachable: true,
                  observedAt: now.addingTimeInterval(-36000))
        ], calls: [
            .init(id: "example-1", agentID: "preview-galaxy", maskedNumber: "138 •••• 6028",
                  date: now.addingTimeInterval(-1500), incoming: false, missed: false),
            .init(id: "example-2", agentID: "preview-redmi", maskedNumber: "186 •••• 7720",
                  date: now.addingTimeInterval(-3600), incoming: true, missed: true)
        ], messages: [
            .init(agentID: "preview-galaxy", date: now.addingTimeInterval(-600), incoming: true,
                  contentPreview: "Please check it in time.")
        ], controls: .init(mode: "vowlan", modeTitle: "VoWLAN", nextMode: "bluetooth",
                          nextModeTitle: "Bluetooth", currentAgentID: "preview-galaxy",
                          nextAgentID: "preview-redmi", nextAgentName: "Redmi", blockedByCall: false))
    }
}

struct iTamasWidgetStore {
    let fileURL: URL?
    init(fileURL: URL? = nil) {
        if let fileURL { self.fileURL = fileURL; return }
        guard let group = Bundle.main.object(forInfoDictionaryKey: "iTamasWidgetAppGroup") as? String,
              group.hasPrefix("group."), !group.contains("$("),
              let container = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)
        else { self.fileURL = nil; return }
        self.fileURL = container.appendingPathComponent("widget-snapshot-v1.json")
    }
    func load() -> iTamasWidgetSnapshot {
        guard let fileURL, let data = try? Data(contentsOf: fileURL), data.count < 256_000,
              let snapshot = try? JSONDecoder().decode(iTamasWidgetSnapshot.self, from: data),
              snapshot.version == 1 else { return .empty }
        return snapshot
    }
    @discardableResult
    func save(_ snapshot: iTamasWidgetSnapshot) -> Bool {
        guard let fileURL else { return false }
        do {
            let data = try JSONEncoder().encode(snapshot)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch { return false }
    }
}

enum iTamasWidgetDestination: String, CaseIterable {
    case status, dial, messages, contacts, recents
    func url(agentID: String? = nil) -> URL {
        var c = URLComponents()
        c.scheme = "airsim"; c.host = "widget"; c.path = "/" + rawValue
        if let agentID { c.queryItems = [.init(name: "agent", value: agentID)] }
        return c.url!
    }
    static func parse(_ url: URL) -> (destination: Self, agentID: String?)? {
        guard url.scheme?.lowercased() == "airsim", url.host == "widget",
              url.user == nil, url.password == nil, url.port == nil,
              let destination = Self(rawValue: String(url.path.dropFirst())),
              let c = URLComponents(url: url, resolvingAgainstBaseURL: false) else { return nil }
        let id = c.queryItems?.first(where: { $0.name == "agent" })?.value
        return (destination, id)
    }
}

/// Shared Control Center state for Android Airplane Mode toggle (iOS 18+).
struct iTamasAirplaneControlState: Codable, Equatable, Sendable {
    static let kind = "com.itamas.control.airplane"
    var enabled: Bool
    var updatedAt: Date

    static var defaultState: Self { .init(enabled: false, updatedAt: .distantPast) }
}

@_silgen_name("notify_register_check")
private func itamas_notify_register_check(_ name: UnsafePointer<CChar>, _ outToken: UnsafeMutablePointer<Int32>) -> UInt32
@_silgen_name("notify_set_state")
private func itamas_notify_set_state(_ token: Int32, _ state64: UInt64) -> UInt32
@_silgen_name("notify_get_state")
private func itamas_notify_get_state(_ token: Int32, _ state64: UnsafeMutablePointer<UInt64>) -> UInt32
@_silgen_name("notify_cancel")
private func itamas_notify_cancel(_ token: Int32) -> UInt32
@_silgen_name("notify_post")
private func itamas_notify_post(_ name: UnsafePointer<CChar>) -> UInt32

/// App-Group-free cross-process state & command bridge (Extension <-> Host App) using Darwin notifyd.
/// Works identically on App Store builds AND sideloaded IPAs with stripped/rewritten App Groups!
enum iTamasDarwinStateBridge {
    static let stateChannel = "com.itamas.cc.state.v1"

    struct Snapshot: Equatable, Sendable {
        var valid: Bool = false
        var airplane: Bool = false
        var mobileData: Bool = false
        var hotspot: Bool = false
        var airplaneKnown: Bool = false
        var mobileDataKnown: Bool = false
        var hotspotKnown: Bool = false
        var dataSimSlot: Int = 0        // 0=unknown, 1=SIM 1, 2=SIM 2
        var networkCode: Int = 0        // 0=none, 1=2G, 2=3G, 3=LTE, 4=LTE+, 5=5G, 6=5G+
        var ackSeq: UInt8 = 0
        var ackOK: Bool = false

        var networkModeLabel: String {
            switch networkCode {
            case 1: return "2G"
            case 2: return "3G"
            case 3: return "LTE"
            case 4: return "LTE+"
            case 5: return "5G"
            case 6: return "5G+"
            default: return ""
            }
        }

        static func encodeNetworkMode(_ raw: String) -> Int {
            switch raw.trimmingCharacters(in: .whitespacesAndNewlines).uppercased() {
            case "2G", "G", "E", "EDGE": return 1
            case "3G", "H", "H+", "UMTS", "HSPA": return 2
            case "LTE", "4G": return 3
            case "LTE+", "4G+": return 4
            case "5G", "NR": return 5
            case "5G+": return 6
            default: return 0
            }
        }

        var packed: UInt64 {
            var v: UInt64 = 0
            if valid { v |= (1 << 0) }
            if airplane { v |= (1 << 1) }
            if mobileData { v |= (1 << 2) }
            if hotspot { v |= (1 << 3) }
            if ackOK { v |= (1 << 4) }
            if airplaneKnown { v |= (1 << 5) }
            if mobileDataKnown { v |= (1 << 6) }
            if hotspotKnown { v |= (1 << 7) }
            v |= (UInt64(max(0, min(15, dataSimSlot))) << 8)
            v |= (UInt64(max(0, min(15, networkCode))) << 12)
            v |= (UInt64(ackSeq) << 16)
            return v
        }

        static func unpack(_ v: UInt64) -> Snapshot {
            Snapshot(
                valid: (v & (1 << 0)) != 0,
                airplane: (v & (1 << 1)) != 0,
                mobileData: (v & (1 << 2)) != 0,
                hotspot: (v & (1 << 3)) != 0,
                airplaneKnown: (v & (1 << 5)) != 0,
                mobileDataKnown: (v & (1 << 6)) != 0,
                hotspotKnown: (v & (1 << 7)) != 0,
                dataSimSlot: Int((v >> 8) & 0xF),
                networkCode: Int((v >> 12) & 0xF),
                ackSeq: UInt8((v >> 16) & 0xFF),
                ackOK: (v & (1 << 4)) != 0
            )
        }
    }

    static let stateAirplaneOn = "com.itamas.cc.state.airplane.on"
    static let stateAirplaneOff = "com.itamas.cc.state.airplane.off"
    static let stateMobileDataOn = "com.itamas.cc.state.mobile_data.on"
    static let stateMobileDataOff = "com.itamas.cc.state.mobile_data.off"
    static let stateHotspotOn = "com.itamas.cc.state.hotspot.on"
    static let stateHotspotOff = "com.itamas.cc.state.hotspot.off"
    static let ackOkNotification = "com.itamas.cc.ack.ok"
    static let ackFailNotification = "com.itamas.cc.ack.fail"

    static let fallbackAirplaneKey = "itamas.cc.fallback.airplane"
    static let fallbackMobileDataKey = "itamas.cc.fallback.mobiledata"
    static let fallbackHotspotKey = "itamas.cc.fallback.hotspot"

    private static let lock = NSLock()
    private static var persistentStateToken: Int32 = -1
    private static var observerInstalled = false
    private static var localAckSeq: UInt64 = 0
    private static var localAckResult = false
    private static var remoteStateCallback: (@Sendable (String) -> Void)?

    static func setRemoteStateCallback(_ callback: @escaping @Sendable (String) -> Void) {
        lock.lock()
        remoteStateCallback = callback
        lock.unlock()
        ensureStateObserverInstalled()
    }

    /// Pin an open notifyd token for the lifetime of this process so notifyd NEVER
    /// destroys and zeroes the 64-bit state register between host writes and extension reads.
    private static func ensurePersistentTokenLocked() -> Int32? {
        if persistentStateToken >= 0 { return persistentStateToken }
        var token: Int32 = 0
        guard stateChannel.withCString({ itamas_notify_register_check($0, &token) }) == 0 else {
            return nil
        }
        persistentStateToken = token
        return token
    }

    static func ensureStateObserverInstalled() {
        lock.lock()
        _ = ensurePersistentTokenLocked()
        let shouldInstall = !observerInstalled
        if shouldInstall { observerInstalled = true }
        lock.unlock()
        guard shouldInstall else { return }

        let center = CFNotificationCenterGetDarwinNotifyCenter()
        let callback: CFNotificationCallback = { _, _, name, _, _ in
            let notifName = (name?.rawValue as String?) ?? ""
            iTamasDarwinStateBridge.handleIncomingStateNotification(notifName)
        }
        for notif in [
            stateAirplaneOn, stateAirplaneOff,
            stateMobileDataOn, stateMobileDataOff,
            stateHotspotOn, stateHotspotOff,
            ackOkNotification, ackFailNotification
        ] {
            CFNotificationCenterAddObserver(
                center,
                nil,
                callback,
                notif as CFString,
                nil,
                .deliverImmediately
            )
        }
    }

    private static func handleIncomingStateNotification(_ name: String) {
        let changedFeature: String?
        switch name {
        case stateAirplaneOn:
            UserDefaults.standard.set(true, forKey: fallbackAirplaneKey)
            changedFeature = "airplane"
        case stateAirplaneOff:
            UserDefaults.standard.set(false, forKey: fallbackAirplaneKey)
            changedFeature = "airplane"
        case stateMobileDataOn:
            UserDefaults.standard.set(true, forKey: fallbackMobileDataKey)
            changedFeature = "mobile_data"
        case stateMobileDataOff:
            UserDefaults.standard.set(false, forKey: fallbackMobileDataKey)
            changedFeature = "mobile_data"
        case stateHotspotOn:
            UserDefaults.standard.set(true, forKey: fallbackHotspotKey)
            changedFeature = "hotspot"
        case stateHotspotOff:
            UserDefaults.standard.set(false, forKey: fallbackHotspotKey)
            changedFeature = "hotspot"
        case ackOkNotification:
            lock.lock()
            localAckSeq &+= 1
            localAckResult = true
            lock.unlock()
            changedFeature = nil
        case ackFailNotification:
            lock.lock()
            localAckSeq &+= 1
            localAckResult = false
            lock.unlock()
            changedFeature = nil
        default:
            changedFeature = nil
        }
        if let feature = changedFeature {
            lock.lock()
            let cb = remoteStateCallback
            lock.unlock()
            cb?(feature)
        }
    }

    static func localAckSnapshot() -> (seq: UInt64, ok: Bool) {
        lock.lock()
        defer { lock.unlock() }
        return (localAckSeq, localAckResult)
    }

    static func publishState(feature: String, enabled: Bool) {
        let notif: String?
        switch (feature, enabled) {
        case ("airplane", true):
            UserDefaults.standard.set(true, forKey: fallbackAirplaneKey)
            notif = stateAirplaneOn
        case ("airplane", false):
            UserDefaults.standard.set(false, forKey: fallbackAirplaneKey)
            notif = stateAirplaneOff
        case ("mobile_data", true):
            UserDefaults.standard.set(true, forKey: fallbackMobileDataKey)
            notif = stateMobileDataOn
        case ("mobile_data", false):
            UserDefaults.standard.set(false, forKey: fallbackMobileDataKey)
            notif = stateMobileDataOff
        case ("hotspot", true):
            UserDefaults.standard.set(true, forKey: fallbackHotspotKey)
            notif = stateHotspotOn
        case ("hotspot", false):
            UserDefaults.standard.set(false, forKey: fallbackHotspotKey)
            notif = stateHotspotOff
        default:
            notif = nil
        }
        if let notif {
            postNotification(notif)
        }
    }

    static func read() -> Snapshot {
        ensureStateObserverInstalled()
        lock.lock()
        defer { lock.unlock() }
        guard let token = ensurePersistentTokenLocked() else { return Snapshot() }
        var raw: UInt64 = 0
        if itamas_notify_get_state(token, &raw) != 0 {
            persistentStateToken = -1
            guard let retryToken = ensurePersistentTokenLocked(),
                  itamas_notify_get_state(retryToken, &raw) == 0 else {
                return Snapshot()
            }
        }
        return Snapshot.unpack(raw)
    }

    static func update(_ mutate: (inout Snapshot) -> Void) {
        ensureStateObserverInstalled()
        lock.lock()
        var snap = Snapshot()
        if let token = ensurePersistentTokenLocked() {
            var raw: UInt64 = 0
            if itamas_notify_get_state(token, &raw) == 0 {
                snap = Snapshot.unpack(raw)
            }
            snap.valid = true
            mutate(&snap)
            if itamas_notify_set_state(token, snap.packed) != 0 {
                persistentStateToken = -1
                if let retryToken = ensurePersistentTokenLocked() {
                    _ = itamas_notify_set_state(retryToken, snap.packed)
                }
            }
        }
        lock.unlock()
        _ = stateChannel.withCString { itamas_notify_post($0) }
    }

    static func writeAck(ok: Bool) {
        update { snap in
            snap.ackSeq = snap.ackSeq &+ 1
            if snap.ackSeq == 0 { snap.ackSeq = 1 }
            snap.ackOK = ok
        }
        postNotification(ok ? ackOkNotification : ackFailNotification)
    }

    static func postNotification(_ name: String) {
        _ = name.withCString { itamas_notify_post($0) }
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(center, CFNotificationName(name as CFString), nil, nil, true)
    }
}

enum iTamasSharedGroupContainer {
    static func containerURL() -> URL? {
        var candidates: [String] = []
        if let infoGroup = Bundle.main.object(forInfoDictionaryKey: "iTamasWidgetAppGroup") as? String,
           infoGroup.hasPrefix("group."), !infoGroup.contains("$(") {
            candidates.append(infoGroup)
        }
        if let bundleID = Bundle.main.bundleIdentifier, !bundleID.isEmpty {
            let hostID: String
            if let dot = bundleID.lastIndex(of: "."),
               bundleID.hasSuffix(".liveactivity")
                || bundleID.hasSuffix(".notificationservice")
                || bundleID.hasSuffix(".notificationcontent") {
                hostID = String(bundleID[..<dot])
            } else {
                hostID = bundleID
            }
            candidates.append("group.\(hostID).widgets")
            candidates.append("group.\(hostID)")
        }
        candidates.append("group.com.example.airsim.widgets")
        var seen = Set<String>()
        for group in candidates where seen.insert(group).inserted {
            if let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) {
                return url
            }
        }
        return nil
    }
}

struct iTamasAirplaneControlStore: Sendable {
    let fileURL: URL?
    init(fileURL: URL? = nil) {
        if let fileURL { self.fileURL = fileURL; return }
        self.fileURL = iTamasSharedGroupContainer.containerURL()?.appendingPathComponent("airplane-control-v1.json")
    }
    func load() -> iTamasAirplaneControlState {
        let darwin = iTamasDarwinStateBridge.read()
        if darwin.valid && darwin.airplaneKnown {
            return iTamasAirplaneControlState(enabled: darwin.airplane, updatedAt: Date())
        }
        if let fileURL, let data = try? Data(contentsOf: fileURL), data.count < 8_192,
           let state = try? JSONDecoder().decode(iTamasAirplaneControlState.self, from: data) {
            return state
        }
        if darwin.valid {
            return iTamasAirplaneControlState(enabled: darwin.airplane, updatedAt: Date())
        }
        if UserDefaults.standard.object(forKey: iTamasDarwinStateBridge.fallbackAirplaneKey) != nil {
            return iTamasAirplaneControlState(
                enabled: UserDefaults.standard.bool(forKey: iTamasDarwinStateBridge.fallbackAirplaneKey),
                updatedAt: Date()
            )
        }
        return .defaultState
    }
    @discardableResult
    func save(_ state: iTamasAirplaneControlState) -> Bool {
        UserDefaults.standard.set(state.enabled, forKey: iTamasDarwinStateBridge.fallbackAirplaneKey)
        guard let fileURL else { return false }
        do {
            let data = try JSONEncoder().encode(state)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch { return false }
    }
}

/// Shared Control Center state for Android Mobile Data toggle & Data SIM switcher (iOS 18+).
struct iTamasMobileDataControlState: Codable, Equatable, Sendable {
    static let kind = "com.itamas.control.mobiledata"
    static let simSwitchKind = "com.itamas.control.datasim"

    struct SIMOption: Codable, Equatable, Sendable, Identifiable {
        let id: String
        let subID: Int
        let slotIndex: Int
        let label: String
        let carrier: String
        let networkMode: String
        let isDefaultData: Bool

        var displayTitle: String {
            let cleanLabel = label.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanCarrier = carrier.trimmingCharacters(in: CharacterSet(charactersIn: "_ "))
            if !cleanLabel.isEmpty && !cleanCarrier.isEmpty && !cleanLabel.localizedCaseInsensitiveContains(cleanCarrier) {
                return "\(cleanLabel) · \(cleanCarrier)"
            }
            if !cleanLabel.isEmpty { return cleanLabel }
            if !cleanCarrier.isEmpty { return cleanCarrier }
            return "SIM \(slotIndex + 1)"
        }
    }

    var enabled: Bool
    var activeSubID: Int?
    var activeSIMLabel: String
    var activeNetworkMode: String
    var sims: [SIMOption]
    var updatedAt: Date

    static var defaultState: Self {
        .init(enabled: false, activeSubID: nil, activeSIMLabel: "", activeNetworkMode: "", sims: [], updatedAt: .distantPast)
    }

    var visualSignature: String {
        let simSig = sims.map { "\($0.subID):\($0.label):\($0.carrier):\($0.networkMode):\($0.isDefaultData)" }.joined(separator: "|")
        return "\(enabled)|\(activeSubID ?? -1)|\(activeSIMLabel)|\(activeNetworkMode)|\(simSig)"
    }
}

struct iTamasMobileDataControlStore: Sendable {
    let fileURL: URL?
    init(fileURL: URL? = nil) {
        if let fileURL { self.fileURL = fileURL; return }
        self.fileURL = iTamasSharedGroupContainer.containerURL()?.appendingPathComponent("mobile-data-control-v1.json")
    }
    func load() -> iTamasMobileDataControlState {
        let darwin = iTamasDarwinStateBridge.read()
        if let fileURL, let data = try? Data(contentsOf: fileURL), data.count < 32_768,
           var state = try? JSONDecoder().decode(iTamasMobileDataControlState.self, from: data) {
            if darwin.valid && darwin.mobileDataKnown {
                state.enabled = darwin.mobileData
                if !darwin.networkModeLabel.isEmpty {
                    state.activeNetworkMode = darwin.networkModeLabel
                }
            }
            return state
        }
        if darwin.valid && darwin.mobileDataKnown {
            let simLabel = darwin.dataSimSlot > 0 ? "SIM \(darwin.dataSimSlot)" : ""
            return iTamasMobileDataControlState(
                enabled: darwin.mobileData,
                activeSubID: nil,
                activeSIMLabel: simLabel,
                activeNetworkMode: darwin.networkModeLabel,
                sims: [],
                updatedAt: Date()
            )
        }
        if UserDefaults.standard.object(forKey: iTamasDarwinStateBridge.fallbackMobileDataKey) != nil {
            let simLabel = darwin.dataSimSlot > 0 ? "SIM \(darwin.dataSimSlot)" : ""
            return iTamasMobileDataControlState(
                enabled: UserDefaults.standard.bool(forKey: iTamasDarwinStateBridge.fallbackMobileDataKey),
                activeSubID: nil,
                activeSIMLabel: simLabel,
                activeNetworkMode: darwin.networkModeLabel,
                sims: [],
                updatedAt: Date()
            )
        }
        if darwin.valid {
            let simLabel = darwin.dataSimSlot > 0 ? "SIM \(darwin.dataSimSlot)" : ""
            return iTamasMobileDataControlState(
                enabled: darwin.mobileData,
                activeSubID: nil,
                activeSIMLabel: simLabel,
                activeNetworkMode: darwin.networkModeLabel,
                sims: [],
                updatedAt: Date()
            )
        }
        return .defaultState
    }
    @discardableResult
    func save(_ state: iTamasMobileDataControlState) -> Bool {
        UserDefaults.standard.set(state.enabled, forKey: iTamasDarwinStateBridge.fallbackMobileDataKey)
        guard let fileURL else { return false }
        do {
            let data = try JSONEncoder().encode(state)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch { return false }
    }
}

/// Shared Control Center state for Android Hotspot toggle (iOS 18+).
struct iTamasHotspotControlState: Codable, Equatable, Sendable {
    static let kind = "com.itamas.control.hotspot"
    var enabled: Bool
    var updatedAt: Date

    static var defaultState: Self { .init(enabled: false, updatedAt: .distantPast) }
}

struct iTamasHotspotControlStore: Sendable {
    let fileURL: URL?
    init(fileURL: URL? = nil) {
        if let fileURL { self.fileURL = fileURL; return }
        self.fileURL = iTamasSharedGroupContainer.containerURL()?.appendingPathComponent("hotspot-control-v1.json")
    }
    func load() -> iTamasHotspotControlState {
        let darwin = iTamasDarwinStateBridge.read()
        if darwin.valid && darwin.hotspotKnown {
            return iTamasHotspotControlState(enabled: darwin.hotspot, updatedAt: Date())
        }
        if let fileURL, let data = try? Data(contentsOf: fileURL), data.count < 8_192,
           let state = try? JSONDecoder().decode(iTamasHotspotControlState.self, from: data) {
            return state
        }
        if darwin.valid {
            return iTamasHotspotControlState(enabled: darwin.hotspot, updatedAt: Date())
        }
        if UserDefaults.standard.object(forKey: iTamasDarwinStateBridge.fallbackHotspotKey) != nil {
            return iTamasHotspotControlState(
                enabled: UserDefaults.standard.bool(forKey: iTamasDarwinStateBridge.fallbackHotspotKey),
                updatedAt: Date()
            )
        }
        return .defaultState
    }
    @discardableResult
    func save(_ state: iTamasHotspotControlState) -> Bool {
        UserDefaults.standard.set(state.enabled, forKey: iTamasDarwinStateBridge.fallbackHotspotKey)
        guard let fileURL else { return false }
        do {
            let data = try JSONEncoder().encode(state)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch { return false }
    }
}
