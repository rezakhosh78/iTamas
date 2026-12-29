import AppIntents
import SwiftUI
import WidgetKit

struct iTamasDeviceWidgetEntry: TimelineEntry {
    let date: Date
    let snapshot: iTamasWidgetSnapshot
}
struct iTamasDeviceWidgetProvider: TimelineProvider {
    func placeholder(in context: Context) -> iTamasDeviceWidgetEntry {
        .init(date: Date(), snapshot: .preview())
    }
    func getSnapshot(in context: Context, completion: @escaping (iTamasDeviceWidgetEntry) -> Void) {
        completion(.init(date: Date(), snapshot: context.isPreview ? .preview() : iTamasWidgetStore().load()))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<iTamasDeviceWidgetEntry>) -> Void) {
        let now = Date(), snapshot = iTamasWidgetStore().load()
        let entries = ([now] + snapshot.expirationDates(after: now)).map {
            iTamasDeviceWidgetEntry(date: $0, snapshot: snapshot)
        }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(900))))
    }
}
struct iTamasDeviceWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: iTamasWidgetSnapshot.kind, provider: iTamasDeviceWidgetProvider()) { entry in
            iTamasDeviceWidgetEntryView(entry: entry)
                .environment(\.locale, Locale(identifier: PresentationLocalizer.selectedLanguage))
                .environment(\.layoutDirection, PresentationLocalizer.selectedLanguage == "fa" ? .rightToLeft : .leftToRight)
        }
        .configurationDisplayName(Text(PresentationLocalizer.t("Android device with recent calls")))
        .description(Text(PresentationLocalizer.t("View recently synced connections to quickly open dials, SMS and contacts.")))
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge, .systemExtraLarge,
                            .accessoryCircular, .accessoryRectangular, .accessoryInline])
    }
}
private struct iTamasDeviceWidgetEntryView: View {
    let entry: iTamasDeviceWidgetEntry
    @Environment(\.widgetFamily) private var family
    var body: some View {
        if #available(iOS 17.0, *) {
            content.containerBackground(for: .widget) { Color(uiColor: .systemBackground) }
        } else {
            content.padding(family == .accessoryInline || family == .accessoryCircular || family == .accessoryRectangular ? 0 : 16)
                .background(family == .accessoryInline || family == .accessoryCircular || family == .accessoryRectangular
                            ? Color.clear : Color(uiColor: .systemBackground))
        }
    }
    private var content: some View {
        iTamasDeviceWidgetView(snapshot: entry.snapshot, date: entry.date, family: family)
    }
}


@available(iOS 18.0, *)
private enum iTamasControlExtensionSync {
    static func registerIfNeeded() {
        iTamasDarwinStateBridge.setRemoteStateCallback { feature in
            switch feature {
            case "airplane":
                ControlCenter.shared.reloadControls(ofKind: iTamasAirplaneControlState.kind)
            case "mobile_data":
                ControlCenter.shared.reloadControls(ofKind: iTamasMobileDataControlState.kind)
                ControlCenter.shared.reloadControls(ofKind: iTamasMobileDataControlState.simSwitchKind)
            case "hotspot":
                ControlCenter.shared.reloadControls(ofKind: iTamasHotspotControlState.kind)
            default:
                ControlCenter.shared.reloadAllControls()
            }
        }
    }
}

@available(iOS 18.0, *)
struct iTamasAirplaneModeControlProvider: ControlValueProvider {
    var previewValue: Bool { false }

    func currentValue() async throws -> Bool {
        iTamasControlExtensionSync.registerIfNeeded()
        return iTamasAirplaneControlStore().load().enabled
    }
}

/// Circular 1x1 Control Center toggle for Android Airplane Mode (iOS 18+).
@available(iOS 18.0, *)
struct iTamasAirplaneModeControl: ControlWidget {
    static let kind: String = iTamasAirplaneControlState.kind

    private static var controlTitle: String {
        PresentationLocalizer.selectedLanguage == "fa" ? "حالت پرواز" : "Airplane Mode"
    }

    private static func statusLabel(_ isEnabled: Bool) -> String {
        let isFa = PresentationLocalizer.selectedLanguage == "fa"
        return isEnabled ? (isFa ? "روشن" : "On") : (isFa ? "خاموش" : "Off")
    }

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: iTamasAirplaneModeControlProvider()) { isEnabled in
            ControlWidgetToggle(
                Self.controlTitle,
                isOn: isEnabled,
                action: ToggleAndroidAirplaneModeIntent()
            ) { isOn in
                Label(Self.statusLabel(isOn), systemImage: "airplane")
            }
            .tint(.orange)
        }
        .displayName("Airplane Mode")
        .description("Toggle Android phone Airplane Mode from Control Center.")
    }
}

@available(iOS 18.0, *)
struct iTamasMobileDataControlValue: Sendable {
    let isOn: Bool
    let simLabel: String
    let networkMode: String
}

@available(iOS 18.0, *)
struct iTamasMobileDataControlProvider: ControlValueProvider {
    var previewValue: iTamasMobileDataControlValue {
        .init(isOn: true, simLabel: "SIM 1", networkMode: "5G")
    }

    func currentValue() async throws -> iTamasMobileDataControlValue {
        iTamasControlExtensionSync.registerIfNeeded()
        let state = iTamasMobileDataControlStore().load()
        return iTamasMobileDataControlValue(
            isOn: state.enabled,
            simLabel: state.activeSIMLabel,
            networkMode: state.activeNetworkMode.replacingOccurrences(of: "4G", with: "LTE")
        )
    }
}

/// Circular 1x1 Control Center toggle for Android Mobile Data (iOS 18+).
@available(iOS 18.0, *)
struct iTamasMobileDataControl: ControlWidget {
    static let kind: String = iTamasMobileDataControlState.kind

    private static var controlTitle: String {
        PresentationLocalizer.selectedLanguage == "fa" ? "اینترنت همراه" : "Mobile Data"
    }

    private static func statusLabel(for value: iTamasMobileDataControlValue, isOn: Bool) -> String {
        let isFa = PresentationLocalizer.selectedLanguage == "fa"
        if isOn {
            if !value.networkMode.isEmpty && !value.simLabel.isEmpty {
                return "\(value.simLabel) · \(value.networkMode)"
            }
            return !value.simLabel.isEmpty ? value.simLabel : (isFa ? "روشن" : "On")
        }
        return isFa ? "خاموش" : "Off"
    }

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: iTamasMobileDataControlProvider()) { value in
            ControlWidgetToggle(
                Self.controlTitle,
                isOn: value.isOn,
                action: ToggleAndroidMobileDataIntent()
            ) { isOn in
                Label(Self.statusLabel(for: value, isOn: isOn), systemImage: "antenna.radiowaves.left.and.right")
            }
            .tint(.green)
        }
        .displayName("Mobile Data")
        .description("Turn Android Mobile Data on or off from Control Center.")
    }
}

@available(iOS 18.0, *)
struct iTamasDataSIMControlValue: Sendable {
    let activeSIMLabel: String
    let networkMode: String
}

@available(iOS 18.0, *)
struct iTamasDataSIMControlProvider: ControlValueProvider {
    var previewValue: iTamasDataSIMControlValue {
        .init(activeSIMLabel: "SIM 1", networkMode: "5G")
    }

    func currentValue() async throws -> iTamasDataSIMControlValue {
        iTamasControlExtensionSync.registerIfNeeded()
        let state = iTamasMobileDataControlStore().load()
        let isFa = PresentationLocalizer.selectedLanguage == "fa"
        let label = state.activeSIMLabel.isEmpty ? (isFa ? "تغییر سیم دیتا" : "Data SIM") : state.activeSIMLabel
        return iTamasDataSIMControlValue(activeSIMLabel: label, networkMode: state.activeNetworkMode.replacingOccurrences(of: "4G", with: "LTE"))
    }
}

/// Circular 1x1 Control Center button to switch Android active Internet SIM (SIM 1 <-> SIM 2).
@available(iOS 18.0, *)
struct iTamasDataSIMControl: ControlWidget {
    static let kind: String = iTamasMobileDataControlState.simSwitchKind

    private static func labelText(for value: iTamasDataSIMControlValue) -> String {
        value.networkMode.isEmpty
            ? value.activeSIMLabel
            : "\(value.activeSIMLabel) · \(value.networkMode)"
    }

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: iTamasDataSIMControlProvider()) { value in
            ControlWidgetButton(action: SwitchAndroidDataSIMIntent()) {
                Label(Self.labelText(for: value), systemImage: "simcard.2")
            }
        }
        .displayName("Data SIM Switch")
        .description("Switch Android Mobile Data between SIM 1 and SIM 2.")
    }
}

@available(iOS 18.0, *)
struct iTamasHotspotControlProvider: ControlValueProvider {
    var previewValue: Bool { false }

    func currentValue() async throws -> Bool {
        iTamasControlExtensionSync.registerIfNeeded()
        return iTamasHotspotControlStore().load().enabled
    }
}

/// Circular 1x1 Control Center toggle for Android Personal Hotspot (iOS 18+).
@available(iOS 18.0, *)
struct iTamasHotspotControl: ControlWidget {
    static let kind: String = iTamasHotspotControlState.kind

    private static var controlTitle: String {
        PresentationLocalizer.selectedLanguage == "fa" ? "هات‌اسپات" : "Hotspot"
    }

    private static func statusLabel(_ isEnabled: Bool) -> String {
        let isFa = PresentationLocalizer.selectedLanguage == "fa"
        return isEnabled ? (isFa ? "روشن" : "On") : (isFa ? "خاموش" : "Off")
    }

    var body: some ControlWidgetConfiguration {
        StaticControlConfiguration(kind: Self.kind, provider: iTamasHotspotControlProvider()) { isEnabled in
            ControlWidgetToggle(
                Self.controlTitle,
                isOn: isEnabled,
                action: ToggleAndroidHotspotIntent()
            ) { isOn in
                Label(Self.statusLabel(isOn), systemImage: "personalhotspot")
            }
            .tint(.green)
        }
        .displayName("Hotspot")
        .description("Toggle Android phone Hotspot from Control Center.")
    }
}
