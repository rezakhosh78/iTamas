import SwiftUI
import WidgetKit
import AppIntents

/// Shared with the host solely so tests render the exact extension views.
struct iTamasDeviceWidgetView: View {
    let snapshot: iTamasWidgetSnapshot
    let date: Date
    let family: WidgetFamily
    @Environment(\.widgetRenderingMode) private var renderingMode
    @Environment(\.dynamicTypeSize) private var textSize
    @Environment(\.colorScheme) private var colorScheme
    @ScaledMetric(relativeTo: .caption) private var historyRowHeight: CGFloat = 26
    @ScaledMetric(relativeTo: .caption) private var historyHeaderHeight: CGFloat = 18
    private var device: iTamasWidgetSnapshot.Device? { snapshot.devices.first }
    private var accent: Color { colorScheme == .dark ? Color(red: 0.42, green: 0.70, blue: 1) : Color(red: 0, green: 0.32, blue: 0.78) }
    private var secondaryText: Color { colorScheme == .dark ? Color(red: 0.67, green: 0.71, blue: 0.78) : Color(red: 0.35, green: 0.40, blue: 0.47) }
    private var primaryText: Color { colorScheme == .dark ? Color(red: 0.95, green: 0.96, blue: 0.98) : Color(red: 0.06, green: 0.11, blue: 0.20) }
    private var accessory: Bool { [.accessoryInline, .accessoryCircular, .accessoryRectangular].contains(family) }

    var body: some View {
        content
            .buttonStyle(.plain)
            .foregroundStyle(primaryText)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .widgetURL(iTamasWidgetDestination.status.url(agentID: device?.id))
            .privacySensitive()
    }

    @ViewBuilder private var content: some View {
        if accessory { lockScreen }
        else if let device {
            if textSize.isAccessibilitySize { accessible(device) } else {
            switch family {
            case .systemSmall: small(device)
            case .systemMedium: medium(device)
            case .systemExtraLarge: extraLarge
            default: large(device)
            }
            }
        } else {
            VStack(alignment: .leading, spacing: 10) {
                brand(size: 36)
                Text(PresentationLocalizer.t("Connect your Android phone")).font(.headline)
                Text(PresentationLocalizer.t("Open iTamas to complete pairing")).font(.caption).foregroundStyle(secondaryText)
                if family != .systemSmall {
                    Link(destination: iTamasWidgetDestination.status.url()) {
                        Label(PresentationLocalizer.t("Open iTamas"), systemImage: "arrow.up.forward")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(accent)
                            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                            .contentShape(Rectangle())
                    }.widgetAccentable()
                }
            }
        }
    }

    @ViewBuilder private func accessible(_ d: iTamasWidgetSnapshot.Device) -> some View {
        if family == .systemSmall {
            VStack(alignment: .leading, spacing: 2) {
                if snapshot.controls != nil { switchControls(vertical: true, compact: true) }
                else { Text(d.name).font(.caption2.bold()).lineLimit(1) }
                Text(d.status(at: date)).font(.caption2).lineLimit(1).minimumScaleFactor(0.6)
                if snapshot.controls == nil, let observed = d.observedAt {
                    Text(observed, style: .time).font(.caption2).foregroundStyle(secondaryText)
                        .accessibilityLabel(PresentationLocalizer.t("Last update  \(observed.formatted(date: .abbreviated, time: .shortened))"))
                }
            }
        } else if family == .systemMedium {
            HStack(spacing: 12) {
                accessibleIdentity(d).frame(maxWidth: .infinity, alignment: .leading)
                if snapshot.controls != nil { switchControls(vertical: true, compact: true).frame(maxWidth: .infinity) }
                else { VStack(spacing: 8) {
                    action(PresentationLocalizer.t("Calls"), symbol: nil, to: .recents, agent: d.id)
                    action(PresentationLocalizer.t("Messages"), symbol: nil, to: .messages, agent: d.id)
                }.frame(maxWidth: .infinity) }
            }
        } else if family == .systemExtraLarge {
            HStack(alignment: .top, spacing: 24) {
                ForEach(Array(snapshot.devices.prefix(2))) { item in
                    accessibleDetails(item).frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        } else { accessibleDetails(d) }
    }
    private func accessibleIdentity(_ d: iTamasWidgetSnapshot.Device, showTimestamp: Bool = true) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(d.name).font(.caption2.bold()).lineLimit(1)
            Text(d.status(at: date)).font(.caption2).foregroundStyle(secondaryText).lineLimit(1).minimumScaleFactor(0.6)
            if showTimestamp, let observed = d.observedAt {
                Text(observed, style: .time).font(.caption2).foregroundStyle(secondaryText)
            }
        }
    }
    private func accessibleDetails(_ d: iTamasWidgetSnapshot.Device) -> some View {
        VStack(alignment: .leading, spacing: 14) {
            accessibleIdentity(d, showTimestamp: snapshot.controls == nil)
            if let controls = snapshot.controls,
               family != .systemExtraLarge || d.id == controls.currentAgentID {
                switchControls(vertical: false, compact: true)
            }
            Divider()
            recentDetails(d)
            Spacer(minLength: 0)
        }
    }

    private func small(_ d: iTamasWidgetSnapshot.Device) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            if snapshot.controls != nil {
                switchControls(vertical: true)
                Text(d.status(at: date)).font(.caption).lineLimit(1)
                HStack { battery(d, compact: true); Spacer(minLength: 2); updated(d).font(.caption2).lineLimit(1) }
            } else {
            HStack { brand(size: 34); Spacer(); battery(d, compact: true) }
            Spacer(minLength: 2)
            Text(d.name).font(.headline).lineLimit(1)
            Label(d.transport.isEmpty ? PresentationLocalizer.t("Connection to be confirmed") : d.transport, systemImage: transportSymbol(d))
                .font(.caption).foregroundStyle(secondaryText).lineLimit(1)
            Text(d.status(at: date)).font(.caption).lineLimit(1)
            if !textSize.isAccessibilitySize { Divider() }
            updated(d).font(.caption2)
            }
        }
    }

    private func medium(_ d: iTamasWidgetSnapshot.Device) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 7) {
                if snapshot.controls != nil {
                    switchControls(vertical: true)
                    HStack(spacing: 5) {
                        Text(d.status(at: date)).font(.caption2).foregroundStyle(secondaryText).lineLimit(1)
                        Spacer(minLength: 0)
                        battery(d, compact: true).fixedSize()
                    }
                } else {
                HStack(spacing: 9) {
                    if !textSize.isAccessibilitySize { brand(size: 38) }
                    Text(d.name).font(.headline).lineLimit(1)
                }
                status(d)
                HStack { battery(d, compact: true); Spacer(minLength: 2); updated(d).font(.caption2).lineLimit(1) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
            Divider()
            VStack(alignment: .leading, spacing: 8) {
                let call = snapshot.latestCall(for: d.id)
                recentSummary(PresentationLocalizer.t("Recents"), symbol: "phone.fill", text: call?.maskedNumber,
                              timestamp: call?.date, to: .recents, agent: d.id, count: d.unseenMissedCalls ?? 0)
                Divider()
                let message = snapshot.latestMessage(for: d.id)
                recentSummary(PresentationLocalizer.t("Recent Text Messages"), symbol: "message.fill", text: message?.displayText,
                              timestamp: message?.date, to: .messages, agent: d.id, count: d.unreadMessages ?? 0)
            }.frame(maxWidth: .infinity)
        }
    }

    private func recentSummary(_ title: String, symbol: String, text: String?, timestamp: Date?,
                               to destination: iTamasWidgetDestination, agent: String, count: Int = 0) -> some View {
        Link(destination: destination.url(agentID: agent)) {
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Label(title, systemImage: symbol).font(.caption.weight(.semibold))
                        .foregroundStyle(accent).lineLimit(1)
                    Spacer(minLength: 0)
                    attentionBadge(count, missed: destination == .recents)
                }
                Text(text ?? PresentationLocalizer.t("No record yet")).font(.caption2).foregroundStyle(primaryText).lineLimit(1)
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .contentShape(Rectangle())
        }
        .accessibilityLabel(PresentationLocalizer.t("\(title), \(count) messages \(destination == .recents ? "Unchecked Calls Not Viewed" : "Unread text messages"), \(text ?? "No record yet")\(timestamp.map { ", " + $0.formatted(date: .abbreviated, time: .shortened) } ?? ""), Open the record"))
    }

    private func large(_ d: iTamasWidgetSnapshot.Device) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 12) {
                if !textSize.isAccessibilitySize { brand(size: 36) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(PresentationLocalizer.t("Device Status")).font(.caption2).foregroundStyle(secondaryText)
                    Text(d.name).font(.headline).lineLimit(1)
                    status(d)
                }
            }
            Divider()
            if snapshot.controls != nil { switchControls(vertical: false) }
            HStack { battery(d); Spacer(); updated(d).font(.caption2) }
            Divider()
            recentDetails(d)
            Spacer(minLength: 0)
        }
    }

    private func recentDetails(_ d: iTamasWidgetSnapshot.Device) -> some View {
        GeometryReader { geometry in
            // Accommodate smaller widget sizes and accessibility text without clipping.
            let capacity = max(1, min(iTamasWidgetSnapshot.recentRecordLimit,
                Int(max(0, geometry.size.height - historyHeaderHeight - 5 + 3) / (historyRowHeight + 3))))
            let calls = Array(snapshot.recentCalls(for: d.id).prefix(capacity))
            let messages = Array(snapshot.recentMessages(for: d.id).prefix(capacity))
            HStack(alignment: .top, spacing: 12) {
                recordDetail(PresentationLocalizer.t("Recents"), symbol: "phone.fill", to: .recents, agent: d.id, count: d.unseenMissedCalls ?? 0) {
                    if calls.isEmpty {
                        Text(PresentationLocalizer.t("No Recents")).font(.caption).foregroundStyle(secondaryText)
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(calls) { call in
                                historyRecord(text: call.maskedNumber, date: call.date,
                                    detail: call.missed ? PresentationLocalizer.t("Missed") : call.incoming ? PresentationLocalizer.t("Incall") : PresentationLocalizer.t("Exhale"),
                                    attention: call.unseen == true, missed: call.missed)
                            }
                        }
                    }
                }
                Divider()
                recordDetail(PresentationLocalizer.t("Recent Text Messages"), symbol: "message.fill", to: .messages, agent: d.id, count: d.unreadMessages ?? 0) {
                    if messages.isEmpty {
                        Text(PresentationLocalizer.t("No text message record yet")).font(.caption).foregroundStyle(secondaryText)
                    } else {
                        VStack(alignment: .leading, spacing: 3) {
                            // Snapshot-local indices avoid exporting legacy IDs containing SMS bodies.
                            ForEach(Array(messages.enumerated()), id: \.offset) { _, message in
                                historyRecord(text: message.displayText, date: message.date,
                                    detail: message.incoming ? PresentationLocalizer.t("Received") : PresentationLocalizer.t("Sent out"),
                                    attention: message.unread == true, missed: false)
                            }
                        }
                    }
                }
            }
        }
    }

    private func historyRecord(text: String, date: Date, detail: String,
                               attention: Bool, missed: Bool) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 3) {
                if attention { Circle().fill(missed ? Color.red : accent).frame(width: 5, height: 5) }
                Text(text).font(.caption.weight(attention ? .semibold : .regular))
                    .foregroundStyle(missed ? Color.red : primaryText).lineLimit(1)
            }
            Text(PresentationLocalizer.t("\(detail) · \(date.formatted(.dateTime.month().day().hour().minute()))"))
                .font(.caption2).foregroundStyle(secondaryText).lineLimit(1).minimumScaleFactor(0.85)
        }
        .frame(maxWidth: .infinity, minHeight: historyRowHeight, maxHeight: historyRowHeight, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(PresentationLocalizer.t("\(text), \(detail), \(date.formatted(date: .abbreviated, time: .shortened))\(attention ? (missed ? ", Not Viewed" : ", Unread") : "")"))
    }

    private func recordDetail<Content: View>(_ title: String, symbol: String,
                                             to destination: iTamasWidgetDestination, agent: String, count: Int,
                                             @ViewBuilder content: () -> Content) -> some View {
        Link(destination: destination.url(agentID: agent)) {
            VStack(alignment: .leading, spacing: 5) {
                HStack(alignment: .top, spacing: 3) {
                    Label(title, systemImage: symbol)
                        .font(.caption.weight(.semibold)).foregroundStyle(accent).lineLimit(1)
                    Spacer(minLength: 0)
                    attentionBadge(count, missed: destination == .recents)
                }
                content()
            }
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .topLeading)
            .contentShape(Rectangle())
        }
        .accessibilityElement(children: .combine)
        .accessibilityHint(PresentationLocalizer.t("Open \(title) Record"))
    }

    private func recordDate(_ value: Date) -> some View {
        Text(value.formatted(.dateTime.month().day().hour().minute()))
            .font(.caption2).foregroundStyle(secondaryText).lineLimit(2)
    }

    @ViewBuilder private func attentionBadge(_ count: Int, missed: Bool) -> some View {
        if let text = iTamasWidgetSnapshot.badgeText(count) {
            Text(text).font(.system(size: 11, weight: .semibold, design: .rounded))
                .foregroundStyle(.white).padding(.horizontal, 4)
                .frame(minWidth: 18, minHeight: 18)
                .background(Color.red, in: Capsule()).fixedSize()
                .accessibilityLabel(PresentationLocalizer.t("\(count) messages \(missed ? "Unchecked Calls Not Viewed" : "Unread text messages")"))
        }
    }

    private var extraLarge: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 20) {
                ForEach(Array(snapshot.devices.prefix(2).enumerated()), id: \.element.id) { index, d in
                    if index > 0 { Divider() }
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 10) {
                            brand(size: 42)
                            VStack(alignment: .leading, spacing: 5) {
                                Text(d.name).font(.headline).lineLimit(1)
                                status(d)
                            }
                        }
                        HStack { battery(d); Spacer(); updated(d).font(.caption2) }
                        actions(d, compact: true)
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
                if snapshot.devices.count == 1 { Spacer(minLength: 0) }
            }
            Divider()
            if snapshot.controls != nil { switchControls(vertical: false) }
            recentHeader
            HStack(alignment: .top, spacing: 20) {
                ForEach(Array(snapshot.devices.prefix(2).enumerated()), id: \.element.id) { index, d in
                    if index > 0 { Divider() }
                    history(agent: d.id, limit: snapshot.controls != nil || textSize.isAccessibilitySize ? 1 : 2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
            Spacer(minLength: 0)
        }
    }

    @ViewBuilder private func switchControls(vertical: Bool, compact: Bool = false) -> some View {
        if let controls = snapshot.controls {
            let layout = vertical ? AnyLayout(VStackLayout(alignment: .leading, spacing: 0))
                                  : AnyLayout(HStackLayout(alignment: .center, spacing: 12))
            layout {
                switchControl(action: "device", title: PresentationLocalizer.t("Equipment"),
                    value: snapshot.devices.first(where: { $0.id == controls.currentAgentID })?.name ?? PresentationLocalizer.t("Not selected"),
                    expected: controls.currentAgentID, target: controls.nextAgentID ?? "",
                    hint: controls.nextAgentName.map { PresentationLocalizer.t("Switch to  \($0)") } ?? PresentationLocalizer.t("Only one pairing device"),
                    disabled: controls.blockedByCall || controls.nextAgentID == nil, compact: compact)
                switchControl(action: "mode", title: PresentationLocalizer.t("Pattern"), value: controls.modeTitle,
                    expected: controls.mode, target: controls.nextMode,
                    hint: PresentationLocalizer.t("Switch to  \(controls.nextModeTitle)"), disabled: controls.blockedByCall, compact: compact)
            }
        }
    }

    @ViewBuilder private func switchControl(action: String, title: String, value: String,
                                            expected: String, target: String, hint: String,
                                            disabled: Bool, compact: Bool) -> some View {
        if #available(iOS 17.0, *) {
            Button(intent: iTamasWidgetSwitchIntent(action: action, expected: expected, target: target)) {
                controlLabel(title: title, value: value, compact: compact)
            }
            .disabled(disabled).opacity(disabled ? 0.55 : 1)
            .accessibilityLabel(PresentationLocalizer.t("\(title): \(value)"))
            .accessibilityHint(snapshot.controls?.blockedByCall == true ? PresentationLocalizer.t("Can’t switch on call") : hint + PresentationLocalizer.t(", back office execution"))
        } else {
            controlLabel(title: title, value: value, compact: compact)
                .opacity(0.55)
                .accessibilityLabel(PresentationLocalizer.t("\(title): \(value), Backstage switching needs  iOS 17 Or a newer version"))
        }
    }

    private func controlLabel(title: String, value: String, compact: Bool) -> some View {
        HStack(spacing: 4) {
            if compact {
                Text(title).font(.caption2.bold()).lineLimit(1).minimumScaleFactor(0.6)
            } else {
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.caption2).foregroundStyle(secondaryText)
                    Text(value).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                }
            }
            Spacer(minLength: 0)
            Image(systemName: "arrow.triangle.2.circlepath").font(.caption2)
        }
        .foregroundStyle(accent)
        .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
        .contentShape(Rectangle())
    }

    @ViewBuilder private var lockScreen: some View {
        switch family {
        case .accessoryInline:
            Label(device.map { PresentationLocalizer.t("\($0.name) · \($0.status(at: date))") } ?? PresentationLocalizer.t("iTamas · Open  App Pair"), systemImage: "phone.fill")
        case .accessoryCircular:
            VStack(spacing: 2) {
                Image(systemName: "phone.fill").font(.title3)
                Text(device?.name ?? "iTamas").font(.caption2.bold()).lineLimit(1)
                Text(device.map { $0.isFresh(at: date) ? PresentationLocalizer.t("Recent Updates") : PresentationLocalizer.t("To be refreshed") } ?? PresentationLocalizer.t("To be paired")).font(.caption2).lineLimit(1)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        default:
            HStack(spacing: 8) {
                Image(systemName: "phone.fill").font(.title2)
                VStack(alignment: .leading, spacing: 3) {
                    Text(device?.name ?? "iTamas").font(.headline).lineLimit(1)
                    if let d = device { updated(d).font(.caption); Text(d.status(at: date)).font(.caption) }
                    else { Text(PresentationLocalizer.t("Open App Pairing")).font(.caption) }
                }
            }.frame(maxHeight: .infinity)
        }
    }

    private func brand(size: CGFloat) -> some View {
        Image(systemName: "phone.fill")
            .font(.system(size: size * 0.55, weight: .semibold))
            .foregroundStyle(LinearGradient(colors: [Color.cyan, Color.blue], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: size, height: size)
            // Inherit WidgetKit's corner geometry rather than assuming a
            // radius that only fits one Home Screen size or display.
            .background(Color(uiColor: .systemBackground), in: ContainerRelativeShape())
            .overlay(ContainerRelativeShape().stroke(Color.primary.opacity(0.05), lineWidth: 0.5))
            .accessibilityHidden(true)
    }
    private func statusDot(_ d: iTamasWidgetSnapshot.Device) -> some View {
        Circle().fill(d.isFresh(at: date) && d.recentlyReachable ? Color.green : Color.secondary)
            .frame(width: 8, height: 8).accessibilityHidden(true)
    }
    private func status(_ d: iTamasWidgetSnapshot.Device) -> some View {
        HStack(spacing: 5) {
            statusDot(d)
            Text(d.isFresh(at: date) && d.recentlyReachable && !d.transport.isEmpty
                 ? PresentationLocalizer.t("\(d.status(at: date)) · \(d.transport)") : d.status(at: date))
                .lineLimit(2)
        }.font(.caption).foregroundStyle(secondaryText)
    }
    private func updated(_ d: iTamasWidgetSnapshot.Device) -> some View {
        Group {
            if let observed = d.observedAt {
                if Calendar.current.isDate(observed, inSameDayAs: date) {
                    Text(PresentationLocalizer.t("Updated at  \(observed.formatted(date: .omitted, time: .shortened))"))
                } else {
                    Text(PresentationLocalizer.t("Updated at  \(observed.formatted(.dateTime.month().day().hour().minute()))"))
                }
            } else { Text(PresentationLocalizer.t("Waiting for first sync")) }
        }.foregroundStyle(secondaryText).lineLimit(1)
    }
    private func battery(_ d: iTamasWidgetSnapshot.Device, compact: Bool = false) -> some View {
        let reading = d.battery.flatMap { $0.isFresh(at: date) ? $0 : nil }
        return HStack(spacing: 5) {
            Image(systemName: reading?.symbol ?? "battery.0percent")
                .foregroundStyle(reading.map { $0.charging ? Color.green : $0.percent <= 20 ? Color.red : primaryText } ?? secondaryText)
            Text(reading.map { "\($0.percent)%" } ?? "—")
        }
            .font((compact ? Font.caption2 : Font.subheadline).weight(.semibold))
            .accessibilityLabel(reading.map { PresentationLocalizer.t("Android Power  \($0.percent)%, \($0.charging ? "It's charging" : "Uncharged"), Sampling in  \($0.observedAt.formatted(date: .omitted, time: .shortened))") } ?? PresentationLocalizer.t("Android power to refresh"))
    }
    private func transportSymbol(_ d: iTamasWidgetSnapshot.Device) -> String {
        d.transport == "Cloud" ? "cloud" : d.transport == "VoBLE" ? "antenna.radiowaves.left.and.right" : "wifi"
    }
    private func action(_ title: String, symbol: String?, to destination: iTamasWidgetDestination,
                        agent: String? = nil, primary: Bool = false) -> some View {
        Link(destination: destination.url(agentID: agent)) {
            HStack(spacing: 5) {
                if let symbol { Image(systemName: symbol) }
                Text(title).lineLimit(1)
            }
            .font(.subheadline.weight(.semibold))
            .frame(maxWidth: .infinity, minHeight: 44)
            .foregroundStyle(primary && renderingMode == .fullColor ? (colorScheme == .dark ? Color.black : Color.white) : accent)
            .background(primary ? accent : accent.opacity(0.09), in: ContainerRelativeShape())
            .contentShape(ContainerRelativeShape())
        }.widgetAccentable()
    }
    private func actions(_ d: iTamasWidgetSnapshot.Device, compact: Bool) -> some View {
        HStack(spacing: 8) {
            action(compact ? PresentationLocalizer.t("Dial") : PresentationLocalizer.t("Turn on the dial"), symbol: "phone.fill", to: .dial, agent: d.id)
            action(compact ? PresentationLocalizer.t("Messages") : PresentationLocalizer.t("View text messages"), symbol: "message.fill", to: .messages, agent: d.id)
            if compact && !textSize.isAccessibilitySize { action(PresentationLocalizer.t("Contacts"), symbol: "person.fill", to: .contacts, agent: d.id) }
        }
    }
    private var recentHeader: some View {
        Link(destination: iTamasWidgetDestination.recents.url()) {
            HStack {
                Text(PresentationLocalizer.t("Recents")).font(.headline)
                Spacer()
                Image(systemName: "chevron.right").font(.caption).foregroundStyle(secondaryText)
            }.foregroundStyle(.primary)
        }
    }
    @ViewBuilder private func history(agent: String?, limit: Int) -> some View {
        let calls = snapshot.calls.filter { agent == nil || $0.agentID == agent }
        if calls.isEmpty {
            Text(PresentationLocalizer.t("No Recents")).font(.subheadline).foregroundStyle(secondaryText)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(calls.prefix(limit))) { call in
                    Link(destination: iTamasWidgetDestination.recents.url(agentID: call.agentID)) {
                        HStack(spacing: 9) {
                            Image(systemName: call.missed ? "phone.down.fill" : "phone.fill")
                                .font(.subheadline).foregroundStyle(call.missed ? Color.red : Color.secondary)
                                .frame(width: 30, height: 30)
                                .background(Color.secondary.opacity(0.08), in: Circle())
                            VStack(alignment: .leading, spacing: 3) {
                                Text(call.maskedNumber).font(.subheadline.weight(.semibold)).lineLimit(1)
                                Text(PresentationLocalizer.t("\(call.date.formatted(.dateTime.month().day().hour().minute())) · \(call.missed ? "Missed Call" : call.incoming ? "Incoming" : "Outgoing")"))
                                    .font(.caption2).foregroundStyle(secondaryText).lineLimit(1)
                            }
                            Spacer(minLength: 0)
                        }.foregroundStyle(.primary)
                    }
                }
            }
        }
    }
}
