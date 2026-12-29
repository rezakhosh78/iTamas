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

    static var sharedDefaults: UserDefaults? {
        guard let group = Bundle.main.object(forInfoDictionaryKey: "iTamasWidgetAppGroup") as? String,
              !group.isEmpty else { return nil }
        return UserDefaults(suiteName: group)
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


/// Cross-process IPC bridge shared by the main iTamas app, iTamasNotificationService,
/// and iTamasNotificationContent (UNNotificationContentExtension) via App Group defaults
/// and Darwin notifications.
enum SMSNotificationReadBridge {
    static let darwinNotificationName = "com.itamas.sms.notification_expanded"
    private static let pendingReadsKey = "itamas.sms.pending_notif_reads.v1"
    private static let badgeTotalKey = "itamas.sms.badge_total.v1"
    private static let unreadBySenderKey = "itamas.sms.unread_by_sender.v2"
    private static let sharedSpamEnabledKey = "itamas.shared.sms_spam_filter_enabled.v1"
    private static let sharedSpamKeywordsKey = "itamas.shared.sms_spam_keywords.v1"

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

    // Base64 contains no colon. A missing source denotes a legacy message.
    static func badgeKey(sender: String, agentID: String?) -> String {
        let prefix = Data(conversationKey(sender).utf8).base64EncodedString()
        return prefix + ":" + (agentID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "")
    }

    static func consumeSenderCount(sender: String, agentID: String?, counts: inout [String: Int]) -> Int {
        guard !sender.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return 0 }
        let legacy = badgeKey(sender: sender, agentID: nil)
        let scoped = badgeKey(sender: sender, agentID: agentID)
        let keys = scoped == legacy ? counts.keys.filter { $0.hasPrefix(legacy) } : [scoped, legacy]
        return keys.reduce(0) { $0 + max(0, counts.removeValue(forKey: $1) ?? 0) }
    }

    static func publishBadgeSnapshot(totalBadge: Int, unreadCountBySenderKey: [String: Int]) {
        let defaults = store
        defaults.set(max(0, totalBadge), forKey: badgeTotalKey)
        defaults.set(unreadCountBySenderKey, forKey: unreadBySenderKey)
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
            guard (item.agentID ?? "") == (existing.agentID ?? "") else { return false }
            if let d1 = item.deliveryID, let d2 = existing.deliveryID, d1 == d2 { return true }
            if let n1 = item.notificationID, let n2 = existing.notificationID, n1 == n2 { return true }
            return false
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

        var updatedBadge: Int?
        if !alreadyQueued, defaults.object(forKey: badgeTotalKey) != nil {
            let currentTotal = max(0, defaults.integer(forKey: badgeTotalKey))
            var bySender = (defaults.dictionary(forKey: unreadBySenderKey) as? [String: Int]) ?? [:]
            let decrement = consumeSenderCount(sender: cleanSender, agentID: item.agentID, counts: &bySender)
            // Unknown senders and spam must never consume a missed-call badge.
            if decrement > 0 {
                let nextTotal = max(0, currentTotal - decrement)
                defaults.set(nextTotal, forKey: badgeTotalKey)
                defaults.set(bySender, forKey: unreadBySenderKey)
                updatedBadge = nextTotal
            }
        }

        // Flush the cross-process handoff before waking a running host.
        defaults.synchronize()
        postDarwinNotification()
        return updatedBadge
    }

    static func consumePendingReads(ready: (PendingRead) -> Bool) -> [PendingRead] {
        let defaults = store
        let items = loadPendingReads(from: defaults)
        guard !items.isEmpty else { return [] }
        var pending: [PendingRead] = []
        var consumed: [PendingRead] = []
        for item in items {
            if ready(item) { consumed.append(item) } else { pending.append(item) }
        }
        guard !consumed.isEmpty else { return [] }
        if pending.isEmpty {
            defaults.removeObject(forKey: pendingReadsKey)
        } else if let data = try? JSONEncoder().encode(pending) {
            defaults.set(data, forKey: pendingReadsKey)
        }
        return consumed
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

    private static let exceptionsKey = "itamas.sms.notSpam.v1"
    private static let manualSpamKey = "itamas.sms.manualSpam.v1"

    static func exceptions(in defaults: UserDefaults) -> Set<String> {
        Set(defaults.stringArray(forKey: exceptionsKey) ?? [])
    }

    static func setException(_ enabled: Bool, sender: String) {
        let key = conversationKey(sender)
        guard !key.isEmpty else { return }
        var keys = exceptions(in: .standard)
        if enabled {
            keys.insert(key)
            // Restoring a sender to Inbox also removes any manual spam assignment.
            var manual = manualSpamSenders(in: .standard)
            if manual.remove(key) != nil {
                UserDefaults.standard.set(Array(manual), forKey: manualSpamKey)
                store.set(Array(manual), forKey: manualSpamKey)
            }
        } else {
            keys.remove(key)
        }
        UserDefaults.standard.set(Array(keys), forKey: exceptionsKey)
        store.set(Array(keys), forKey: exceptionsKey)
    }

    static func manualSpamSenders(in defaults: UserDefaults) -> Set<String> {
        Set(defaults.stringArray(forKey: manualSpamKey) ?? [])
    }

    static func hasManualSpamSenders(in defaults: UserDefaults = .standard) -> Bool {
        !manualSpamSenders(in: defaults).isEmpty
    }

    static func setManualSpam(_ enabled: Bool, sender: String, defaults: UserDefaults = .standard) {
        let key = conversationKey(sender)
        guard !key.isEmpty else { return }
        var manual = manualSpamSenders(in: defaults)
        if enabled {
            manual.insert(key)
            // Moving a sender to Spam clears any previous "Not Spam" exception.
            var exempt = exceptions(in: defaults)
            if exempt.remove(key) != nil {
                defaults.set(Array(exempt), forKey: exceptionsKey)
                if defaults == .standard {
                    store.set(Array(exempt), forKey: exceptionsKey)
                }
            }
        } else {
            manual.remove(key)
        }
        defaults.set(Array(manual), forKey: manualSpamKey)
        if defaults == .standard {
            store.set(Array(manual), forKey: manualSpamKey)
        }
    }

    static func syncSpamPreferences(enabled: Bool, keywords: [String]) {
        let defaults = store
        defaults.set(Array(exceptions(in: .standard)), forKey: exceptionsKey)
        defaults.set(Array(manualSpamSenders(in: .standard)), forKey: manualSpamKey)
        defaults.set(enabled, forKey: sharedSpamEnabledKey)
        defaults.set(keywords, forKey: sharedSpamKeywordsKey)
    }

    static func isSpamFilterEnabledInSharedDefaults() -> Bool {
        store.bool(forKey: sharedSpamEnabledKey)
    }

    static var hasAnyActiveSpamRuleInSharedDefaults: Bool {
        isSpamFilterEnabledInSharedDefaults() || !manualSpamSenders(in: store).isEmpty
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

    static func looksLikeOTP(_ content: String) -> Bool {
        SMSVerificationCodeExtractor.extract(from: content) != nil
    }

    static func isSpamPayload(content: String, sender: String) -> Bool {
        let key = conversationKey(sender)
        if !key.isEmpty && manualSpamSenders(in: store).contains(key) {
            return true
        }
        guard isSpamFilterEnabledInSharedDefaults(), !exceptions(in: store).contains(key) else { return false }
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
