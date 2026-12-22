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

    static func isFilterEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: filterKey)
    }

    static func isSilenceNotificationsEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: silenceNotificationsKey)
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
