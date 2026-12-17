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
               bundleID.hasSuffix(".liveactivity") || bundleID.hasSuffix(".notificationservice") {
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
        guard let fileURL, let data = try? Data(contentsOf: fileURL), data.count < 8_192,
              let state = try? JSONDecoder().decode(iTamasAirplaneControlState.self, from: data)
        else { return .defaultState }
        return state
    }
    @discardableResult
    func save(_ state: iTamasAirplaneControlState) -> Bool {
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
        guard let fileURL, let data = try? Data(contentsOf: fileURL), data.count < 32_768,
              let state = try? JSONDecoder().decode(iTamasMobileDataControlState.self, from: data)
        else { return .defaultState }
        return state
    }
    @discardableResult
    func save(_ state: iTamasMobileDataControlState) -> Bool {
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
        guard let fileURL, let data = try? Data(contentsOf: fileURL), data.count < 8_192,
              let state = try? JSONDecoder().decode(iTamasHotspotControlState.self, from: data)
        else { return .defaultState }
        return state
    }
    @discardableResult
    func save(_ state: iTamasHotspotControlState) -> Bool {
        guard let fileURL else { return false }
        do {
            let data = try JSONEncoder().encode(state)
            try data.write(to: fileURL, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            return true
        } catch { return false }
    }
}
