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
