import Foundation
import UserNotifications

enum IPhoneSMSNotificationSound {
    static let preferenceKey = "itamas.sms-notification-sound"
    static let modePreferenceKey = "itamas.sms-notification-mode"
    static let defaultValue = "itamas"
    static let includedTone = "iTamasTextTone.caf"

    enum AlertMode: String, CaseIterable, Identifiable {
        case ringAndVibrate = "ring_vibrate"
        case vibrateOnly = "vibrate"
        case silent = "silent"

        var id: String { rawValue }
        var englishTitle: String {
            switch self {
            case .ringAndVibrate: return "Ring + Vibrate"
            case .vibrateOnly: return "Vibrate"
            case .silent: return "Silent"
            }
        }
        var persianTitle: String {
            switch self {
            case .ringAndVibrate: return "زنگ + ویبره"
            case .vibrateOnly: return "ویبره"
            case .silent: return "سایلنت"
            }
        }
        var systemImage: String {
            switch self {
            case .ringAndVibrate: return "bell.and.waves.left.and.right.fill"
            case .vibrateOnly: return "iphone.radiowaves.left.and.right"
            case .silent: return "bell.slash.fill"
            }
        }
        var englishSubtitle: String {
            switch self {
            case .ringAndVibrate: return "Plays tone and vibrates; automatically vibrates when iPhone is on Silent."
            case .vibrateOnly: return "Vibrates without playing notification sound."
            case .silent: return "No sound and no vibration."
            }
        }
        var persianSubtitle: String {
            switch self {
            case .ringAndVibrate: return "زنگ و ویبره فعال؛ در حالت سایلنت آیفون خودکار روی ویبره می‌رود."
            case .vibrateOnly: return "فقط ویبره بدون پخش صدای اعلان."
            case .silent: return "بدون صدا و بدون ویبره."
            }
        }
    }

    struct Option: Identifiable, Equatable {
        let id: String
        let englishTitle: String
        let persianTitle: String
        let fileName: String?
    }

    static let options: [Option] = [
        Option(id: "itamas", englishTitle: "iTamas", persianTitle: "آی‌تماس", fileName: "iTamasTextTone.caf"),
        Option(id: "bubble", englishTitle: "Bubble", persianTitle: "حباب", fileName: "itell-bubble.caf"),
        Option(id: "daf", englishTitle: "Daf", persianTitle: "دف", fileName: "itell-daf.caf"),
        Option(id: "drop", englishTitle: "Drop", persianTitle: "قطره", fileName: "itell-drop.caf"),
        Option(id: "glass", englishTitle: "Glass", persianTitle: "شیشه", fileName: "itell-glass.caf"),
        Option(id: "kalimba", englishTitle: "Kalimba", persianTitle: "کالیمبا", fileName: "itell-kalimba.caf"),
        Option(id: "santur", englishTitle: "Santur", persianTitle: "سنتور", fileName: "itell-santur.caf"),
        Option(id: "space", englishTitle: "Space", persianTitle: "فضا", fileName: "itell-space.caf"),
        Option(id: "sparrow", englishTitle: "Sparrow", persianTitle: "گنجشک", fileName: "itell-sparrow.caf"),
        Option(id: "tar", englishTitle: "Tar", persianTitle: "تار", fileName: "itell-tar.caf"),
        Option(id: "telegraph", englishTitle: "Telegraph", persianTitle: "تلگراف", fileName: "itell-telegraph.caf"),
        Option(id: "system", englishTitle: "iOS Default", persianTitle: "پیش‌فرض iOS", fileName: nil),
        Option(id: "off", englishTitle: "Off", persianTitle: "خاموش", fileName: nil),
    ]

    static var resolvedAppGroupIdentifier: String? {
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
            if FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) != nil {
                return group
            }
        }
        return nil
    }

    static var sharedDefaults: UserDefaults? {
        if let group = resolvedAppGroupIdentifier {
            return UserDefaults(suiteName: group)
        }
        if let infoGroup = Bundle.main.object(forInfoDictionaryKey: "iTamasWidgetAppGroup") as? String,
           !infoGroup.isEmpty, !infoGroup.contains("$(") {
            return UserDefaults(suiteName: infoGroup)
        }
        return nil
    }

    static var selectedValue: String {
        sharedDefaults?.string(forKey: preferenceKey) ?? defaultValue
    }

    static var selectedMode: AlertMode {
        if let raw = sharedDefaults?.string(forKey: modePreferenceKey),
           let mode = AlertMode(rawValue: raw) {
            return mode
        }
        if selectedValue == "off" { return .silent }
        return .ringAndVibrate
    }

    static var shouldVibrate: Bool {
        // When `selectedSound != nil` (.ringAndVibrate), iOS automatically triggers a single
        // vibration synchronized with the notification sound (and a single vibration when the
        // physical Silent switch is enabled). Manual vibration is only needed for `.vibrateOnly`.
        selectedMode == .vibrateOnly
    }

    static var selectedSound: UNNotificationSound? {
        switch selectedMode {
        case .silent, .vibrateOnly:
            return nil
        case .ringAndVibrate:
            let val = selectedValue
            return sound(for: val == "off" ? defaultValue : val)
        }
    }

    static func option(for value: String) -> Option {
        options.first(where: { $0.id == value }) ?? options[0]
    }

    static func sound(for value: String) -> UNNotificationSound? {
        switch value {
        case "system": return .default
        case "off": return nil
        default:
            let file = option(for: value).fileName ?? includedTone
            return UNNotificationSound(named: UNNotificationSoundName(rawValue: file))
        }
    }
}


@_silgen_name("notify_register_check")
private func sms_notify_register_check(_ name: UnsafePointer<CChar>, _ outToken: UnsafeMutablePointer<Int32>) -> UInt32
@_silgen_name("notify_set_state")
private func sms_notify_set_state(_ token: Int32, _ state64: UInt64) -> UInt32
@_silgen_name("notify_get_state")
private func sms_notify_get_state(_ token: Int32, _ state64: UnsafeMutablePointer<UInt64>) -> UInt32
@_silgen_name("notify_cancel")
private func sms_notify_cancel(_ token: Int32) -> UInt32
@_silgen_name("notify_post")
private func sms_notify_post(_ name: UnsafePointer<CChar>) -> UInt32

/// Cross-process IPC bridge shared by the main iTamas app, iTamasNotificationService,
/// and iTamasNotificationContent (UNNotificationContentExtension) via BOTH App Group
/// defaults AND App-Group-free Darwin notifyd 64-bit state registers (so it works
/// reliably even on sideloaded IPAs with stripped or rewritten App Groups!).
enum SMSNotificationReadBridge {
    static let darwinNotificationName = "com.itamas.sms.notification_expanded"
    private static let expandedReadStateChannel = "com.itamas.sms.expanded_read.v1"
    private static let badgeStateChannel = "com.itamas.sms.badge_state.v1"
    private static let pendingReadsKey = "itamas.sms.pending_notif_reads.v1"
    private static let badgeTotalKey = "itamas.sms.badge_total.v1"
    private static let unreadBySenderKey = "itamas.sms.unread_by_sender.v1"
    private static let sharedSpamEnabledKey = "itamas.shared.sms_spam_filter_enabled.v1"
    private static let sharedSpamKeywordsKey = "itamas.shared.sms_spam_keywords.v1"

    private static let stateLock = NSLock()
    private static var pinnedExpandedToken: Int32 = -1
    private static var pinnedBadgeToken: Int32 = -1
    private static var lastConsumedDarwinSeq: UInt8 = 0

    /// Deterministic 56-bit FNV-1a hash of a normalized sender conversation key (never 0).
    static func senderHash56(_ rawSender: String) -> UInt64 {
        let key = conversationKey(rawSender)
        guard !key.isEmpty else { return 0 }
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in key.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        let masked = hash & 0x00FF_FFFF_FFFF_FFFF
        return masked == 0 ? 1 : masked
    }

    private static func ensurePinnedTokenLocked(channel: String, storage: inout Int32) -> Int32? {
        if storage >= 0 { return storage }
        var token: Int32 = 0
        guard channel.withCString({ sms_notify_register_check($0, &token) }) == 0 else { return nil }
        storage = token
        return token
    }

    /// Pin both notifyd tokens in the host app so notifyd never destroys the 64-bit state registers.
    static func pinHostRegisters() {
        stateLock.lock()
        _ = ensurePinnedTokenLocked(channel: expandedReadStateChannel, storage: &pinnedExpandedToken)
        _ = ensurePinnedTokenLocked(channel: badgeStateChannel, storage: &pinnedBadgeToken)
        stateLock.unlock()
    }

    private static func readRegister(channel: String, storage: inout Int32) -> UInt64 {
        stateLock.lock()
        defer { stateLock.unlock() }
        guard let token = ensurePinnedTokenLocked(channel: channel, storage: &storage) else { return 0 }
        var value: UInt64 = 0
        if sms_notify_get_state(token, &value) != 0 {
            storage = -1
            guard let retry = ensurePinnedTokenLocked(channel: channel, storage: &storage),
                  sms_notify_get_state(retry, &value) == 0 else { return 0 }
        }
        return value
    }

    private static func writeRegister(channel: String, storage: inout Int32, value: UInt64) {
        stateLock.lock()
        if let token = ensurePinnedTokenLocked(channel: channel, storage: &storage) {
            if sms_notify_set_state(token, value) != 0 {
                storage = -1
                if let retry = ensurePinnedTokenLocked(channel: channel, storage: &storage) {
                    _ = sms_notify_set_state(retry, value)
                }
            }
        }
        stateLock.unlock()
    }

    /// Consumes the latest 56-bit sender hash written by iTamasNotificationContent via notifyd,
    /// returning the 56-bit hash if a new pull-down occurred since the last consumption.
    static func consumeDarwinExpandedReadHash() -> UInt64? {
        let raw = readRegister(channel: expandedReadStateChannel, storage: &pinnedExpandedToken)
        let seq = UInt8((raw >> 56) & 0xFF)
        guard seq != 0 else { return nil }
        stateLock.lock()
        let isNew = (seq != lastConsumedDarwinSeq)
        if isNew { lastConsumedDarwinSeq = seq }
        stateLock.unlock()
        guard isNew else { return nil }
        return raw & 0x00FF_FFFF_FFFF_FFFF
    }

    struct PendingRead: Codable, Equatable {
        let sender: String
        let deliveryID: String?
        let agentID: String?
        let notificationID: String?
        let timestamp: TimeInterval
    }

    private static var store: UserDefaults {
        IPhoneSMSNotificationSound.sharedDefaults ?? .standard
    }

    /// Mirrors `SMSConversationPresentation.conversationKey(_:)` for extension targets.
    static func conversationKey(_ sender: String) -> String {
        let value = sender.trimmingCharacters(in: .whitespacesAndNewlines)
        let digits = value.compactMap { $0.wholeNumberValue }.map(String.init).joined()
        guard !digits.isEmpty,
              value.allSatisfy({ $0.isNumber || "+ -().\u{00a0}".contains($0) }) else {
            return value.lowercased()
        }
        if digits.count == 14, digits.hasPrefix("0098") { return "0" + String(digits.dropFirst(4)) }
        if digits.count == 12, digits.hasPrefix("98") { return "0" + String(digits.dropFirst(2)) }
        return digits
    }

    static func publishBadgeSnapshot(totalBadge: Int, unreadCountBySenderKey: [String: Int]) {
        let clamped = max(0, min(65535, totalBadge))
        let defaults = store
        defaults.set(clamped, forKey: badgeTotalKey)
        defaults.set(unreadCountBySenderKey, forKey: unreadBySenderKey)
        let packedBadge: UInt64 = 1 | (UInt64(clamped) << 8)
        writeRegister(channel: badgeStateChannel, storage: &pinnedBadgeToken, value: packedBadge)
    }

    /// Called by iTamasNotificationContent the moment the user pulls down / expands
    /// an SMS notification. Records the pending read, decrements the cached badge
    /// immediately (so Home Screen badge updates even when the host app is suspended),
    /// and notifies the host app via Darwin notification.
    @discardableResult
    static func recordExpandedNotification(
        sender: String?,
        deliveryID: String?,
        agentID: String?,
        notificationID: String?
    ) -> Int? {
        let cleanSender = sender?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let cleanDelivery = deliveryID?.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanSender.isEmpty || (cleanDelivery?.isEmpty == false) else { return nil }

        let defaults = store
        var queue = loadPendingReads(from: defaults)
        let item = PendingRead(
            sender: cleanSender,
            deliveryID: cleanDelivery?.isEmpty == false ? cleanDelivery : nil,
            agentID: agentID?.trimmingCharacters(in: .whitespacesAndNewlines),
            notificationID: notificationID,
            timestamp: Date().timeIntervalSince1970
        )
        let alreadyQueued = queue.contains { existing in
            if let d1 = item.deliveryID, let d2 = existing.deliveryID, d1 == d2 { return true }
            if let n1 = item.notificationID, let n2 = existing.notificationID, n1 == n2 { return true }
            return !cleanSender.isEmpty
                && conversationKey(existing.sender) == conversationKey(cleanSender)
                && abs(existing.timestamp - item.timestamp) < 2.0
        }
        if !alreadyQueued {
            queue.append(item)
            if queue.count > 64 {
                queue = Array(queue.suffix(64))
            }
            if let data = try? JSONEncoder().encode(queue) {
                defaults.set(data, forKey: pendingReadsKey)
            }
        }

        // 1. Always write the 56-bit sender hash + monotonic sequence into Darwin notifyd
        //    so the host app receives it IMMEDIATELY even if App Group defaults are unshared!
        let prevRaw = readRegister(channel: expandedReadStateChannel, storage: &pinnedExpandedToken)
        let prevSeq = UInt8((prevRaw >> 56) & 0xFF)
        var nextSeq = prevSeq &+ 1
        if nextSeq == 0 { nextSeq = 1 }
        let hash56 = senderHash56(cleanSender)
        let packedRead: UInt64 = (UInt64(nextSeq) << 56) | hash56
        writeRegister(channel: expandedReadStateChannel, storage: &pinnedExpandedToken, value: packedRead)

        // 2. Compute and persist immediate badge decrement (App Group first, Darwin notifyd fallback)
        var updatedBadge: Int? = nil
        if defaults.object(forKey: badgeTotalKey) != nil {
            let currentTotal = max(0, defaults.integer(forKey: badgeTotalKey))
            var bySender = (defaults.dictionary(forKey: unreadBySenderKey) as? [String: Int]) ?? [:]
            let key = cleanSender.isEmpty ? "" : conversationKey(cleanSender)
            let decrement: Int
            if !key.isEmpty, let senderUnread = bySender[key], senderUnread > 0 {
                decrement = senderUnread
                bySender.removeValue(forKey: key)
            } else if !alreadyQueued && currentTotal > 0 {
                decrement = 1
            } else {
                decrement = 0
            }
            let nextTotal = max(0, currentTotal - decrement)
            defaults.set(nextTotal, forKey: badgeTotalKey)
            defaults.set(bySender, forKey: unreadBySenderKey)
            writeRegister(channel: badgeStateChannel, storage: &pinnedBadgeToken, value: 1 | (UInt64(min(65535, nextTotal)) << 8))
            updatedBadge = nextTotal
        } else {
            let darwinBadgeRaw = readRegister(channel: badgeStateChannel, storage: &pinnedBadgeToken)
            if (darwinBadgeRaw & 1) != 0 {
                let currentTotal = Int((darwinBadgeRaw >> 8) & 0xFFFF)
                let nextTotal = max(0, currentTotal - 1)
                writeRegister(channel: badgeStateChannel, storage: &pinnedBadgeToken, value: 1 | (UInt64(min(65535, nextTotal)) << 8))
                updatedBadge = nextTotal
            }
        }

        postDarwinNotification()
        return updatedBadge
    }

    static func consumePendingReads() -> [PendingRead] {
        let defaults = store
        let items = loadPendingReads(from: defaults)
        if !items.isEmpty {
            defaults.removeObject(forKey: pendingReadsKey)
        }
        return items
    }

    private static func loadPendingReads(from defaults: UserDefaults) -> [PendingRead] {
        guard let data = defaults.data(forKey: pendingReadsKey),
              let decoded = try? JSONDecoder().decode([PendingRead].self, from: data) else {
            return []
        }
        let cutoff = Date().timeIntervalSince1970 - 7 * 24 * 60 * 60
        return decoded.filter { $0.timestamp >= cutoff }
    }

    private static func postDarwinNotification() {
        _ = darwinNotificationName.withCString { sms_notify_post($0) }
        let center = CFNotificationCenterGetDarwinNotifyCenter()
        CFNotificationCenterPostNotification(
            center,
            CFNotificationName(darwinNotificationName as CFString),
            nil,
            nil,
            true
        )
    }

    // MARK: - Shared Spam Filter Mirror (for NotificationService / background delegate)

    static func syncSpamPreferences(enabled: Bool, keywords: [String]) {
        let defaults = store
        defaults.set(enabled, forKey: sharedSpamEnabledKey)
        defaults.set(keywords, forKey: sharedSpamKeywordsKey)
    }

    static func isSpamFilterEnabledInSharedDefaults() -> Bool {
        store.bool(forKey: sharedSpamEnabledKey)
    }

    static func spamKeywordsInSharedDefaults() -> [String] {
        store.stringArray(forKey: sharedSpamKeywordsKey) ?? []
    }

    static func normalizeSpamText(_ text: String) -> String {
        var scalars = String.UnicodeScalarView()
        scalars.reserveCapacity(text.unicodeScalars.count)
        for s in text.lowercased().unicodeScalars {
            let v = s.value
            if v >= 0x06F0 && v <= 0x06F9 {
                scalars.append(UnicodeScalar(0x0030 + (v - 0x06F0))!)
            } else if v >= 0x0660 && v <= 0x0669 {
                scalars.append(UnicodeScalar(0x0030 + (v - 0x0660))!)
            } else if v == 0x064A || v == 0x0649 || v == 0x0626 {
                scalars.append(UnicodeScalar(0x06CC)!)
            } else if v == 0x0643 {
                scalars.append(UnicodeScalar(0x06A9)!)
            } else if v == 0x0622 || v == 0x0623 || v == 0x0625 || v == 0x0671 {
                scalars.append(UnicodeScalar(0x0627)!)
            } else if v == 0x0629 || v == 0x06C0 {
                scalars.append(UnicodeScalar(0x0647)!)
            } else if v == 0x200C || v == 0x00A0 || v == 0x200E || v == 0x200F {
                scalars.append(UnicodeScalar(0x0020)!)
            } else {
                scalars.append(s)
            }
        }
        return String(scalars)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    private static let quickOTPRegex = try? NSRegularExpression(
        pattern: #"(?:رمز|کد\s*(?:تایید|ورود|فعال|احراز|یک\s*بار|پویا|موقت|امنیتی)|otp|passcode|verification\s*code|security\s*code|login\s*code)"#,
        options: [.caseInsensitive]
    )
    private static let quickDigitsRegex = try? NSRegularExpression(
        pattern: #"(?<![0-9])[0-9]{4,8}(?![0-9])"#,
        options: []
    )

    static func looksLikeOTP(_ content: String) -> Bool {
        let norm = normalizeSpamText(content)
        let range = NSRange(norm.startIndex..., in: norm)
        guard quickDigitsRegex?.firstMatch(in: norm, range: range) != nil else { return false }
        return quickOTPRegex?.firstMatch(in: norm, range: range) != nil
    }

    static func isSpamPayload(content: String, sender: String) -> Bool {
        guard isSpamFilterEnabledInSharedDefaults() else { return false }
        let keywords = spamKeywordsInSharedDefaults()
        guard !keywords.isEmpty else { return false }
        if looksLikeOTP(content) { return false }
        let haystack = normalizeSpamText(content + " " + sender)
        guard !haystack.isEmpty else { return false }
        let compactHaystack = haystack.replacingOccurrences(of: " ", with: "")
        for raw in keywords {
            let norm = normalizeSpamText(raw)
            guard !norm.isEmpty else { continue }
            if haystack.contains(norm) { return true }
            let compact = norm.replacingOccurrences(of: " ", with: "")
            if compact.count >= 3 && compactHaystack.contains(compact) { return true }
        }
        return false
    }
}
