import Foundation
import UserNotifications

enum IPhoneSMSNotificationSound {
    static let preferenceKey = "itamas.sms-notification-sound"
    static let defaultValue = "itamas"
    static let includedTone = "iTamasTextTone.caf"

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

    static var selectedSound: UNNotificationSound? {
        sound(for: selectedValue)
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
