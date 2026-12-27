import SwiftUI
import UIKit
import WidgetKit

enum AppInformation {
    static let repositoryURL = URL(string: "https://github.com/kai-wu-cortex/iTamas")!
    static let releasesURL = repositoryURL.appendingPathComponent("releases")
    static var version: String { version(info: Bundle.main.infoDictionary ?? [:]) }

    static func version(info: [String: Any]) -> String {
        let name = (info["CFBundleShortVersionString"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let build = (info["CFBundleVersion"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        guard let build else { return name ?? "Unknown version" }
        return "\(name ?? "Unknown version") (\(build))"
    }
}

/// Concentrate the mobile device name to avoid hard-coded iPad copywriting on your iPhone.
enum DeviceContext {
    static var displayName: String {
        UIDevice.current.userInterfaceIdiom == .phone ? "iPhone" : "iPad"
    }

    static var symbolName: String {
        UIDevice.current.userInterfaceIdiom == .phone ? "iphone" : "ipad"
    }
}

/// The iPhone/iPad side retains the Mac look option.
enum AppAppearance: String, CaseIterable, Identifiable {
    case system, light, dark
    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return L10n.t("Follow System")
        case .light: return L10n.t("Light")
        case .dark: return L10n.t("Dark")
        }
    }

    var colorScheme: ColorScheme? {
        switch self {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }
}

enum AppLanguage: String, CaseIterable, Identifiable {
    case system, zh, en, fa
    // Legacy values migrate to English; only supported languages are selectable.
    static var allCases: [AppLanguage] { [.en, .fa] }
    var id: String { rawValue }

    var title: String {
        switch self {
        case .system: return L10n.t("Follow System")
        case .zh: return "English (legacy preference)"
        case .en: return "English"
        case .fa: return "فارسی"
        }
    }
}

enum AppTheme: String, CaseIterable, Identifiable {
    case forest, sky
    var id: String { rawValue }
    var title: String { self == .forest ? "Ink Green" : "Sky Blue" }
    var accent: Color { self == .forest ? Color(red: 0.12, green: 0.47, blue: 0.38) : Color(red: 0.12, green: 0.56, blue: 0.88) }
}


enum UnknownSendersPreference {
    static let filterKey = "airsim.sms-filter-unknown-senders"
    static let silenceNotificationsKey = "airsim.sms-silence-unknown-senders"
    static let spamFilterEnabledKey = "airsim.sms-spam-keyword-filter-enabled"
    static let spamKeywordsKey = "airsim.sms-spam-keywords"

    static let suggestedPersianSpamKeywords: [String] = [
        "لغو11", "لغو 11", "تخفیف", "جشنواره", "قرعه‌کشی", "فروش ویژه", "تبلیغات", "وام"
    ]

    static func isFilterEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: filterKey)
    }

    static func isSilenceNotificationsEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: silenceNotificationsKey)
    }

    static func isSpamFilterEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: spamFilterEnabledKey)
    }

    static func isManualSpamSender(_ sender: String, defaults: UserDefaults = .standard) -> Bool {
        let key = SMSNotificationReadBridge.conversationKey(sender)
        guard !key.isEmpty else { return false }
        return SMSNotificationReadBridge.manualSpamSenders(in: defaults).contains(key)
    }

    static func hasManualSpamSenders(defaults: UserDefaults = .standard) -> Bool {
        SMSNotificationReadBridge.hasManualSpamSenders(in: defaults)
    }

    static func shouldShowSpamFilter(defaults: UserDefaults = .standard) -> Bool {
        isSpamFilterEnabled(defaults: defaults) || hasManualSpamSenders(defaults: defaults)
    }

    static func spamKeywords(defaults: UserDefaults = .standard) -> [String] {
        defaults.stringArray(forKey: spamKeywordsKey) ?? []
    }

    static func setSpamKeywords(_ keywords: [String], defaults: UserDefaults = .standard) {
        defaults.set(keywords, forKey: spamKeywordsKey)
        if defaults == .standard {
            SMSNotificationReadBridge.syncSpamPreferences(
                enabled: isSpamFilterEnabled(defaults: defaults),
                keywords: keywords
            )
        }
    }

    static func syncSpamConfigToSharedDefaults(defaults: UserDefaults = .standard) {
        guard defaults == .standard else { return }
        SMSNotificationReadBridge.syncSpamPreferences(
            enabled: isSpamFilterEnabled(defaults: defaults),
            keywords: spamKeywords(defaults: defaults)
        )
    }

    @discardableResult
    static func addSpamKeyword(_ raw: String, defaults: UserDefaults = .standard) -> [String] {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return spamKeywords(defaults: defaults) }
        var current = spamKeywords(defaults: defaults)
        let normNew = normalizeForSpamMatch(trimmed)
        guard !normNew.isEmpty else { return current }
        if !current.contains(where: { normalizeForSpamMatch($0) == normNew }) {
            current.append(trimmed)
            setSpamKeywords(current, defaults: defaults)
        }
        return current
    }

    @discardableResult
    static func removeSpamKeyword(_ keyword: String, defaults: UserDefaults = .standard) -> [String] {
        var current = spamKeywords(defaults: defaults)
        let normTarget = normalizeForSpamMatch(keyword)
        current.removeAll { normalizeForSpamMatch($0) == normTarget }
        setSpamKeywords(current, defaults: defaults)
        return current
    }

    static func normalizeForSpamMatch(_ text: String) -> String {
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

    struct CompiledSpamMatcher {
        let pairs: [(norm: String, compact: String)]
        var isEmpty: Bool { pairs.isEmpty }

        private let exceptions: Set<String>

        init(keywords: [String], defaults: UserDefaults = .standard) {
            exceptions = SMSNotificationReadBridge.exceptions(in: defaults)
            self.pairs = keywords.compactMap { raw in
                let norm = UnknownSendersPreference.normalizeForSpamMatch(raw)
                guard !norm.isEmpty else { return nil }
                return (norm, norm.replacingOccurrences(of: " ", with: ""))
            }
        }

        func matches(content: String, sender: String) -> Bool {
            guard !pairs.isEmpty, !exceptions.contains(SMSNotificationReadBridge.conversationKey(sender)) else { return false }
            let haystack = UnknownSendersPreference.normalizeForSpamMatch(content + " " + sender)
            guard !haystack.isEmpty else { return false }
            let compactHaystack = haystack.replacingOccurrences(of: " ", with: "")
            for pair in pairs {
                if haystack.contains(pair.norm) { return true }
                if pair.compact.count >= 3 && compactHaystack.contains(pair.compact) { return true }
            }
            return false
        }
    }

    static func compiledSpamMatcher(defaults: UserDefaults = .standard) -> CompiledSpamMatcher {
        guard isSpamFilterEnabled(defaults: defaults) else { return CompiledSpamMatcher(keywords: []) }
        return CompiledSpamMatcher(keywords: spamKeywords(defaults: defaults), defaults: defaults)
    }

    static func matchesSpamKeyword(content: String, sender: String, defaults: UserDefaults = .standard) -> Bool {
        compiledSpamMatcher(defaults: defaults).matches(content: content, sender: sender)
    }

    static func isSpamMessage(
        content: String,
        sender: String,
        isKnownContact: Bool,
        hasVerificationCode: Bool,
        defaults: UserDefaults = .standard
    ) -> Bool {
        if isManualSpamSender(sender, defaults: defaults) { return true }
        guard !isKnownContact, !hasVerificationCode else { return false }
        return matchesSpamKeyword(content: content, sender: sender, defaults: defaults)
    }
}

enum SMSSendVibrationPreference {
    static let key = "airsim.sms-send-vibration-enabled"

    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
}

/// Snapshot this preference when a call begins; never reconfigure live audio
/// because a settings view or another scene changes defaults mid-call.
enum CarrierRingbackPreference {
    static let key = "airsim.carrier-ringback-enabled"
    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? true
    }
    static func allowsReceiveOnly(enabled: Bool, outgoing: Bool, state: CallLifecycleState) -> Bool {
        enabled && outgoing && state == .connecting
    }
}

@MainActor
final class AppSettings: ObservableObject {
    @Published var theme: AppTheme {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: "airsim.ui-theme") }
    }
    @Published var appearance: AppAppearance {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: L10n.appearanceKey) }
    }
    @Published var language: AppLanguage {
        willSet {
            // Store presentation language before @Published invalidates the views.
            // L10n and extension resources must read the same new value in that pass.
            UserDefaults.standard.set(newValue.rawValue, forKey: L10n.languageKey)
            if let suite = Bundle.main.object(forInfoDictionaryKey: "iTamasWidgetAppGroup") as? String {
                UserDefaults(suiteName: suite)?.set(newValue.rawValue, forKey: L10n.languageKey)
            }
        }
        didSet {
            UserDefaults.standard.set(language.rawValue, forKey: L10n.languageKey)
            if let suite = Bundle.main.object(forInfoDictionaryKey: "iTamasWidgetAppGroup") as? String {
                UserDefaults(suiteName: suite)?.set(language.rawValue, forKey: L10n.languageKey)
            }
            WidgetCenter.shared.reloadAllTimelines()
            WatchCallCoordinator.shared.refreshPresentationLanguage()
        }
    }

    init() {
        let defaults = UserDefaults.standard
        theme = AppTheme(rawValue: defaults.string(forKey: "airsim.ui-theme") ?? "sky") ?? .sky
        appearance = AppAppearance(rawValue: defaults.string(forKey: L10n.appearanceKey) ?? "") ?? .system
        language = defaults.string(forKey: L10n.languageKey) == "fa" ? .fa : .en
        defaults.set(language.rawValue, forKey: L10n.languageKey)
        if let suite = Bundle.main.object(forInfoDictionaryKey: "iTamasWidgetAppGroup") as? String {
            UserDefaults(suiteName: suite)?.set(language.rawValue, forKey: L10n.languageKey)
        }
    }
}

/// Localization affects presentation only, never protocol fields or persisted call data.
enum L10n {
    static let appearanceKey = "airsim.appearance"
    static let languageKey = "airsim.language"
    static var effectiveLanguage: AppLanguage {
        UserDefaults.standard.string(forKey: languageKey) == "fa" ? .fa : .en
    }
    static func t(_ key: String) -> String {
        PresentationLocalizer.translate(key, language: effectiveLanguage.rawValue)
    }
}
