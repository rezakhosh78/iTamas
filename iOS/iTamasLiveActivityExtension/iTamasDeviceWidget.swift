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
