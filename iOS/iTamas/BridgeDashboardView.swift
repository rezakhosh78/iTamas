import SwiftUI
import UIKit

func dashboardText(_ english: String, _ persian: String) -> String {
    L10n.effectiveLanguage == .fa ? PresentationLocalizer.formatPersianBiDi(persian) : english
}

enum DashboardHistory {
    static func latestVoicemail(_ entries: [CallRecordingEntry]) -> CallRecordingEntry? {
        entries.lazy.filter { $0.kind == .voicemail && $0.isUnread }.max { $0.startedAt < $1.startedAt }
    }

    static func missedCalls(_ records: [CallRecord], unseenIDs: Set<String>) -> [CallRecord] {
        records.filter { $0.missed && $0.direction == "incoming" && unseenIDs.contains($0.id) }.sorted {
            $0.startedAt == $1.startedAt ? $0.id > $1.id : $0.startedAt > $1.startedAt
        }
    }
}

struct BridgeDashboardView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @Environment(\.locale) private var locale
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @ScaledMetric(relativeTo: .footnote) private var summaryHeight: CGFloat = 102
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var cachedSIMSlots: [AndroidSIMSlot] = []
    @AppStorage("itamas.cached_android_name") private var cachedAndroidName = ""
    @AppStorage("itamas.cached_android_battery_percent") private var cachedBatteryPercent = -1
    @AppStorage("itamas.cached_android_battery_charging") private var cachedBatteryCharging = false


    let onCall: (String) -> Void
    let onBluetoothPairing: () -> Void
    let onRecentCall: (RecentCallNotificationDestination) -> Void

    private var agent: AndroidAgentPresentation? { model.currentAndroidAgent }
    private var route: DialPadTransportPresentation? {
        if BridgeUserConnection.paused {
            return model.remoteRelay.isReadyForCommands ? model.dialPadTransportPresentation : nil
        }
        return model.dialPadTransportPresentation
    }
    private var online: Bool { route != nil }
    private var connecting: Bool {
        agent != nil && !BridgeUserConnection.paused && model.isReconnecting && !online
    }
    private var canDisconnect: Bool { online || connecting }
    private var bridgeColor: Color { online ? .green : (connecting ? .orange : .secondary) }
    private static let genericAndroidNames: Set<String> = [
        "Android Bluetooth Agent", "Android Phone", "Android device", "دستگاه اندروید"
    ]
    private var androidDeviceName: String {
        if let agent {
            let configuredName = agent.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
            if !configuredName.isEmpty && !Self.genericAndroidNames.contains(configuredName) {
                return configuredName
            }
        }
        if !cachedAndroidName.isEmpty && !Self.genericAndroidNames.contains(cachedAndroidName) {
            return cachedAndroidName
        }
        if let stored = PairedAndroidDeviceStore.records().first?.deviceName.trimmingCharacters(in: .whitespacesAndNewlines),
           !stored.isEmpty && !Self.genericAndroidNames.contains(stored) {
            return stored
        }
        return dashboardText("Android device", "دستگاه اندروید")
    }
    private var iPhoneDisplayName: String {
        let raw = UIDevice.current.name.trimmingCharacters(in: .whitespacesAndNewlines)
        if !raw.isEmpty && raw.caseInsensitiveCompare("iPhone") != .orderedSame && raw.caseInsensitiveCompare("iPad") != .orderedSame {
            return raw
        }
        return Self.hardwareModelName() ?? (raw.isEmpty ? "iPhone" : raw)
    }
    var body: some View {
        VStack(spacing: 12) {
            bridgeCard
            androidDeviceCard
            Text(dashboardText("SIM Manager", "مدیریت سیم‌کارت"))
                .font(.caption.bold()).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, alignment: .leading)
            simCards
                .onAppear {
                    if let agent {
                        let live = model.radioSlots(for: agent.id)
                        if !live.isEmpty { cachedSIMSlots = live }
                    }
                }
                .onChange(of: agent.map { model.radioSlots(for: $0.id) } ?? []) { updated in
                    if !updated.isEmpty { cachedSIMSlots = updated }
                }
                .task(id: online && scenePhase == .active) {
                    guard online, scenePhase == .active else { return }
                    await model.refreshLiveSIMManagerNow()
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .seconds(4))
                        guard !Task.isCancelled, scenePhase == .active else { break }
                        await model.refreshLiveSIMManagerNow()
                    }
                }
            historyCards
        }
    }

    @ViewBuilder
    private var historyCards: some View {
        if typeSize.isAccessibilitySize {
            VStack(spacing: 8) {
                voicemailCard
                missedCard
            }
        } else {
            HStack(alignment: .top, spacing: 8) {
                voicemailCard
                missedCard
            }
        }
    }

    private var heroVisualMode: AndroidBridgeVisualMode {
        let remoteUp = model.remoteRelay.enabled && model.remoteRelay.isConnected && !model.remoteRelay.isReadyForCommands
        if online { return .connected }
        if model.vobleHub.radio.isBluetoothPoweredOff && !remoteUp { return .bluetoothOff }
        if connecting || remoteUp { return .connecting }
        return .offline
    }

    private var heroVisualTransport: AndroidBridgeVisualTransport {
        let bleReady = (model.voble.state == .ready) && !BridgeUserConnection.paused
        let remoteReady = model.remoteRelay.isReadyForCommands
        let remoteUp = model.remoteRelay.enabled && model.remoteRelay.isConnected && !remoteReady
        let wifiReady = (route?.transport == .vowlan) && !BridgeUserConnection.paused
        if bleReady && remoteReady { return .dual }
        if remoteReady { return .remote }
        if bleReady { return .bluetooth }
        if wifiReady { return .wifi }
        if remoteUp { return .remoteWaiting }
        return .none
    }

    private var bridgeCard: some View {
        let mode = heroVisualMode
        let transport = heroVisualTransport
        let statusTint: Color = {
            switch mode {
            case .connected:
                switch transport {
                case .remote: return Color(red: 59 / 255, green: 130 / 255, blue: 246 / 255)
                case .wifi: return Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255)
                default: return Color(red: 16 / 255, green: 185 / 255, blue: 129 / 255)
                }
            case .connecting:
                return Color(red: 245 / 255, green: 158 / 255, blue: 11 / 255)
            case .bluetoothOff:
                return Color(red: 244 / 255, green: 63 / 255, blue: 94 / 255)
            case .offline:
                return Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255)
            }
        }()
        let statusTitle: String = {
            switch mode {
            case .connected:
                if let route {
                    return dashboardText("Connected · \(route.title)", "متصل · \(route.title)")
                }
                return dashboardText("Connected to Android", "متصل به اندروید")
            case .connecting:
                if transport == .remoteWaiting {
                    return dashboardText("Remote Server · Waiting for Android", "سرور ریموت · در انتظار اندروید")
                }
                return dashboardText("Connecting…", "در حال اتصال…")
            case .bluetoothOff:
                return dashboardText("iPhone Bluetooth is Off", "بلوتوث آیفون خاموش است")
            case .offline:
                return dashboardText("Devices Not Connected", "دستگاه‌ها متصل نیستند")
            }
        }()

        return AndroidSyncedBridgeHeroCard(
            mode: mode,
            transport: transport,
            statusTitle: statusTitle,
            statusTint: statusTint,
            isPersian: L10n.effectiveLanguage == .fa,
            darkMode: colorScheme == .dark,
            reduceMotion: reduceMotion
        )
        .contentShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
        .onTapGesture {
            if !online { onBluetoothPairing() }
        }
    }

    private func modernPhoneTile(image: String, title: String, tint: Color, isLeft: Bool) -> some View {
        VStack(spacing: 6) {
            ZStack {
                Circle()
                    .fill(tint.opacity(online ? 0.14 : (connecting ? 0.12 : 0.08)))
                    .frame(width: 66, height: 66)
                Circle()
                    .stroke(tint.opacity(online ? 0.30 : (connecting ? 0.25 : 0.14)), lineWidth: 1)
                    .frame(width: 66, height: 66)
                Image(image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 42, height: 66)
            }
            .frame(width: 72, height: 72)
            .accessibilityHidden(true)
            Text(title)
                .font(.caption.bold())
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(minWidth: 82, maxWidth: .infinity)
    }

    private var channelStatusBadge: some View {
        HStack(spacing: 5) {
            Image(systemName: route?.systemImage ?? "wifi.slash")
            Text(route?.title ?? L10n.t("Offline"))
                .lineLimit(1)
        }
        .font(.caption2.monospaced().weight(.semibold))
        .foregroundStyle(route == nil ? Color.secondary : Color.green)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityElement(children: .combine)
        .accessibilityLabel(dashboardText("Channel status", "وضعیت کانال") + ": " + (route?.title ?? L10n.t("Offline")))
    }

    @ViewBuilder
    private var androidDeviceCard: some View {
        if agent != nil || !PairedAndroidDeviceStore.records().isEmpty || !cachedAndroidName.isEmpty {
            let liveBattery = agent.flatMap { model.androidBattery(for: $0.id) }
            let effectivePercent: Int? = liveBattery?.percent ?? (cachedBatteryPercent >= 0 ? cachedBatteryPercent : nil)
            let effectiveCharging: Bool = liveBattery?.charging ?? cachedBatteryCharging
            let effectiveSymbol: String = liveBattery?.symbol ?? Self.batterySymbol(percent: effectivePercent, charging: effectiveCharging)
            let bleSession = agent.flatMap { model.vobleHub.session(for: $0.id) }
            let bleOnline = (bleSession?.state == .ready || model.voble.state == .ready)
            let usingRemoteOnly = online && !bleOnline && model.remoteRelay.isReadyForCommands
            let bluetoothLevel = bleOnline ? (bleSession?.bluetoothSignalLevel ?? model.voble.bluetoothSignalLevel ?? 1) : 0
            let rawRSSI = bleOnline ? (bleSession?.bluetoothRSSI ?? model.voble.bluetoothRSSI) : nil
            let bluetoothRSSI: Int? = (rawRSSI != nil && rawRSSI! < 0) ? rawRSSI : nil
            let remotePingMs = usingRemoteOnly ? model.remoteRelay.pingMs : nil
            let remotePingColor: Color = {
                guard let ms = remotePingMs else { return .blue }
                if ms <= 120 { return .green }
                if ms <= 280 { return .orange }
                return .red
            }()
            let batteryTint: Color = {
                guard let percent = effectivePercent else { return .secondary }
                if effectiveCharging { return .green }
                return percent <= 20 ? .red : .green
            }()
            let signalText: String = {
                if usingRemoteOnly {
                    if let ms = remotePingMs { return "\(ms) ms" }
                    return dashboardText("Measuring…", "در حال سنجش…")
                }
                if let rssi = bluetoothRSSI { return "\(rssi) dBm" }
                return online ? dashboardText("Connected", "متصل") : "—"
            }()
            let statusTint: Color = online ? .green : (connecting ? .orange : .secondary)
            let statusLabel: String = online
                ? dashboardText("Online", "آنلاین")
                : (connecting ? dashboardText("Connecting", "در حال اتصال") : dashboardText("Offline", "آفلاین"))

            VStack(alignment: .leading, spacing: 11) {
                HStack(spacing: 10) {
                    DashboardIcon(symbol: "smartphone", color: online ? .green : .secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(androidDeviceName)
                            .font(.subheadline.bold())
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                        Text(usingRemoteOnly
                            ? dashboardText("Android Remote Server", "سرور ریموت اندروید")
                            : dashboardText("Android Bluetooth device", "دستگاه بلوتوث اندروید"))
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 8)
                    HStack(spacing: 5) {
                        Circle()
                            .fill(statusTint)
                            .frame(width: 6, height: 6)
                        Text(statusLabel)
                            .font(.caption2.bold())
                            .foregroundStyle(statusTint)
                            .lineLimit(1)
                    }
                    .padding(.horizontal, 9)
                    .padding(.vertical, 4)
                    .background(statusTint.opacity(0.12), in: Capsule())
                    .fixedSize(horizontal: true, vertical: false)
                }

                Divider().opacity(0.55)

                HStack(spacing: 8) {
                    HStack(spacing: 8) {
                        if usingRemoteOnly {
                            Image(systemName: "network")
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(remotePingColor)
                                .frame(width: 18, height: 14, alignment: .center)
                        } else {
                            BluetoothSignalBars(level: bluetoothLevel)
                                .frame(width: 18, height: 14, alignment: .center)
                        }
                        VStack(alignment: .leading, spacing: 1) {
                            Text(usingRemoteOnly
                                ? dashboardText("Ping", "پینگ")
                                : dashboardText("Signal", "سیگنال بلوتوث"))
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                            Text(signalText)
                                .font(.caption.bold())
                                .monospacedDigit()
                                .foregroundStyle(usingRemoteOnly ? remotePingColor : (online ? .blue : .secondary))
                                .lineLimit(1)
                                .environment(\.layoutDirection, .leftToRight)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background((usingRemoteOnly ? remotePingColor : Color.blue).opacity(0.08), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                    .onAppear {
                        if usingRemoteOnly && model.remoteRelay.pingMs == nil {
                            model.remoteRelay.measurePingNow()
                        }
                    }

                    HStack(spacing: 8) {
                        Image(systemName: effectiveSymbol)
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(batteryTint)
                            .frame(width: 22, alignment: .center)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(effectiveCharging
                                 ? dashboardText("Charging", "در حال شارژ")
                                 : dashboardText("Battery", "باتری"))
                                .font(.caption2)
                                .foregroundStyle(effectiveCharging ? .green : .secondary)
                                .lineLimit(1)
                            Text(effectivePercent.map { "\($0)%" } ?? dashboardText("Unavailable", "ناموجود"))
                                .font(.caption.bold())
                                .monospacedDigit()
                                .foregroundStyle(effectivePercent != nil ? .primary : .secondary)
                                .lineLimit(1)
                                .environment(\.layoutDirection, .leftToRight)
                        }
                        Spacer(minLength: 0)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(batteryTint.opacity(0.08), in: RoundedRectangle(cornerRadius: 13, style: .continuous))
                }
            }
            .bridgeCard()
            .onAppear { syncCachedAndroidCard() }
            .onChange(of: agent?.deviceName ?? "") { _ in syncCachedAndroidCard() }
            .onChange(of: liveBattery?.percent ?? -1) { _ in syncCachedAndroidCard() }
            .onChange(of: liveBattery?.charging ?? false) { _ in syncCachedAndroidCard() }
        }
    }

    private func syncCachedAndroidCard() {
        guard let agent else { return }
        let name = agent.deviceName.trimmingCharacters(in: .whitespacesAndNewlines)
        if !name.isEmpty && !Self.genericAndroidNames.contains(name) { cachedAndroidName = name }
        if let battery = model.androidBattery(for: agent.id) {
            cachedBatteryPercent = battery.percent
            cachedBatteryCharging = battery.charging
        }
    }

    private static func batterySymbol(percent: Int?, charging: Bool) -> String {
        if charging { return "battery.100percent.bolt" }
        guard let percent else { return "battery.0percent" }
        switch percent {
        case 88...: return "battery.100percent"
        case 63...: return "battery.75percent"
        case 38...: return "battery.50percent"
        case 13...: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    private static func hardwareModelName() -> String? {
        var systemInfo = utsname()
        uname(&systemInfo)
        let code = withUnsafePointer(to: &systemInfo.machine) {
            $0.withMemoryRebound(to: CChar.self, capacity: 1) { String(validatingUTF8: $0) }
        } ?? ""
        let map: [String: String] = [
            "iPhone12,1": "iPhone 11", "iPhone12,3": "iPhone 11 Pro", "iPhone12,5": "iPhone 11 Pro Max",
            "iPhone13,1": "iPhone 12 mini", "iPhone13,2": "iPhone 12", "iPhone13,3": "iPhone 12 Pro", "iPhone13,4": "iPhone 12 Pro Max",
            "iPhone14,4": "iPhone 13 mini", "iPhone14,5": "iPhone 13", "iPhone14,2": "iPhone 13 Pro", "iPhone14,3": "iPhone 13 Pro Max",
            "iPhone14,6": "iPhone SE", "iPhone14,7": "iPhone 14", "iPhone14,8": "iPhone 14 Plus",
            "iPhone15,2": "iPhone 14 Pro", "iPhone15,3": "iPhone 14 Pro Max",
            "iPhone15,4": "iPhone 15", "iPhone15,5": "iPhone 15 Plus",
            "iPhone16,1": "iPhone 15 Pro", "iPhone16,2": "iPhone 15 Pro Max",
            "iPhone17,3": "iPhone 16", "iPhone17,4": "iPhone 16 Plus", "iPhone17,1": "iPhone 16 Pro", "iPhone17,2": "iPhone 16 Pro Max", "iPhone17,5": "iPhone 16e",
            "iPhone18,3": "iPhone 17", "iPhone18,4": "iPhone 17 Air", "iPhone18,1": "iPhone 17 Pro", "iPhone18,2": "iPhone 17 Pro Max",
            "iPhone19,3": "iPhone 18", "iPhone19,4": "iPhone 18 Air", "iPhone19,1": "iPhone 18 Pro", "iPhone19,2": "iPhone 18 Pro Max",
        ]
        if let mapped = map[code] { return mapped }
        return code.isEmpty ? nil : code
    }

    private var bridgeAnimation: some View {
        let animateNow = !reduceMotion && (online || connecting)
        let badgeTint: Color = online ? .green : (connecting ? .orange : .red)
        let badgeIcon: String = online ? "checkmark" : (connecting ? "dot.radiowaves.left.and.right" : "xmark")
        return TimelineView(.periodic(from: .now, by: animateNow ? 1.0 / 24.0 : 1.0)) { timeline in
            let progress = reduceMotion ? 0.35 : timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.0) / 2.0
            Canvas { context, size in
                let midY = size.height / 2
                let startX: CGFloat = 2
                let endX = size.width - 2
                let midX = size.width / 2
                if online {
                    for direction in [CGFloat(-1), CGFloat(1)] {
                        let control = CGPoint(x: midX, y: midY + direction * 18)
                        let path = Path { p in
                            p.move(to: CGPoint(x: startX, y: midY))
                            p.addQuadCurve(to: CGPoint(x: endX, y: midY), control: control)
                        }
                        let color: Color = direction < 0 ? .green : .blue
                        context.stroke(path, with: .color(color.opacity(0.65)),
                                       style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                        if !reduceMotion {
                            for particle in 0..<3 {
                                let phase = (progress + Double(particle) / 3.0).truncatingRemainder(dividingBy: 1.0)
                                let t = CGFloat(direction < 0 ? phase : 1.0 - phase)
                                let inv = 1 - t
                                let x = inv * inv * startX + 2 * inv * t * midX + t * t * endX
                                let y = inv * inv * midY + 2 * inv * t * (midY + direction * 18) + t * t * midY
                                context.fill(Path(ellipseIn: CGRect(x: x - 6, y: y - 6, width: 12, height: 12)),
                                             with: .color(color.opacity(0.22)))
                                context.fill(Path(ellipseIn: CGRect(x: x - 3, y: y - 3, width: 6, height: 6)),
                                             with: .color(color))
                            }
                        }
                    }
                } else if connecting {
                    let dots = 7
                    for i in 0..<dots {
                        let frac = Double(i) / Double(dots - 1)
                        let dx = startX + (endX - startX) * CGFloat(frac)
                        var dist = abs(progress - frac)
                        if dist > 0.5 { dist = 1.0 - dist }
                        let glow = max(0.0, 1.0 - dist * 3.5)
                        let r = CGFloat(2.2 + glow * 2.6)
                        let color: Color = i % 2 == 0 ? .orange : .blue
                        context.fill(Path(ellipseIn: CGRect(x: dx - r, y: midY - r, width: r * 2, height: r * 2)),
                                     with: .color(color.opacity(0.3 + glow * 0.7)))
                    }
                } else {
                    let gap: CGFloat = 17
                    let leftPath = Path { p in
                        p.move(to: CGPoint(x: startX, y: midY))
                        p.addLine(to: CGPoint(x: midX - gap, y: midY))
                    }
                    let rightPath = Path { p in
                        p.move(to: CGPoint(x: midX + gap, y: midY))
                        p.addLine(to: CGPoint(x: endX, y: midY))
                    }
                    let style = StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4, 4])
                    context.stroke(leftPath, with: .color(.red.opacity(0.5)), style: style)
                    context.stroke(rightPath, with: .color(.red.opacity(0.5)), style: style)
                }
            }
            .overlay {
                ZStack {
                    Circle()
                        .fill(badgeTint.opacity(0.20))
                        .frame(width: 38, height: 38)
                        .scaleEffect(connecting && !reduceMotion ? (1.0 + CGFloat(sin(progress * .pi * 2)) * 0.14) : 1.0)
                    Circle()
                        .fill(badgeTint)
                        .frame(width: 28, height: 28)
                    Image(systemName: badgeIcon)
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
        }
        .drawingGroup()
        .frame(height: 58)
        .accessibilityHidden(true)
    }

    private func device(_ image: String, _ title: String, _ detail: String, badge: String?, color: Color) -> some View {
        VStack(spacing: 4) {
            Image(image).resizable().frame(width: 46, height: 78)
                .overlay(alignment: .bottomTrailing) {
                    if let badge {
                        Text(badge).font(.system(size: 9, weight: .heavy)).foregroundStyle(.white)
                            .padding(4).background(color, in: RoundedRectangle(cornerRadius: 5))
                            .offset(x: 9, y: 3)
                    }
                }
                .padding(.bottom, 3)
                .accessibilityHidden(true)
            Text(title).font(.caption.bold())
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)

        }
        .frame(minWidth: 86, maxWidth: .infinity)
    }

    @ViewBuilder
    private var simCards: some View {
        let liveSlots = agent.map { model.radioSlots(for: $0.id) } ?? []
        let slots = liveSlots.isEmpty ? cachedSIMSlots : liveSlots
        if !slots.isEmpty {
            let columns = slots.count <= 2
                ? [GridItem(.flexible(), spacing: 10), GridItem(.flexible(), spacing: 10)]
                : [GridItem(.adaptive(minimum: 134), spacing: 10)]
            LazyVGrid(columns: columns, spacing: 10) {
                ForEach(slots) { slot in
                    NavigationLink {
                        AndroidSIMNetworkSettings(slot: slot).environmentObject(model)
                    } label: {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                Label(SIMCustomNameStore.displayName(for: slot), systemImage: "simcard")
                                    .font(.caption.bold()).foregroundStyle(.blue)
                                Spacer(minLength: 4)
                                if slot.defaultData == true {
                                    Text(dashboardText("Data", "اینترنت"))
                                        .font(.system(size: 10, weight: .bold))
                                        .foregroundStyle(.green)
                                        .padding(.horizontal, 6)
                                        .padding(.vertical, 2)
                                        .background(Color.green.opacity(0.14), in: Capsule())
                                }
                            }
                            let airplaneMode = model.androidAirplaneMode
                            let noService = slot.isNoService(airplaneMode: airplaneMode)
                            let effectiveLevel = slot.effectiveSignalLevel(airplaneMode: airplaneMode)
                            HStack(spacing: 8) {
                                CellularSignalBars(level: effectiveLevel)
                                Text(slot.carrierName?.trimmingCharacters(in: CharacterSet(charactersIn: "_ ")).isEmpty == false
                                     ? slot.carrierName!.trimmingCharacters(in: CharacterSet(charactersIn: "_ ")) : "—")
                                    .font(.caption.bold())
                            }
                            HStack(spacing: 6) {
                                Text(noService ? dashboardText("No Service", "بدون سرویس") : SIMPreferredNetworkStore.displayedNetwork(for: slot))
                                    .font(.caption2.weight(.bold).monospaced())
                                    .foregroundStyle(noService ? Color.secondary : (slot.defaultData == true ? Color.primary : Color.secondary))
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.primary.opacity(0.08), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                                    .environment(\.layoutDirection, noService && L10n.effectiveLanguage == .fa ? .rightToLeft : .leftToRight)
                                if let dbm = slot.effectiveSignalDBM(airplaneMode: airplaneMode), dbm < 0 {
                                    Text("\(dbm) dBm")
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.secondary)
                                        .environment(\.layoutDirection, .leftToRight)
                                }
                            }
                        }
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                        .bridgeCard()
                    }
                    .buttonStyle(.plain)
                }

                if slots.count == 1 {
                    let emptySlotNumber = slots.first?.slotIndex == 1 ? 1 : 2
                    let emptySlotTitle = emptySlotNumber == 1
                        ? dashboardText("SIM 1", "سیم‌کارت ۱")
                        : dashboardText("SIM 2", "سیم‌کارت ۲")
                    emptySIMSlotCard(title: emptySlotTitle)
                }
            }
        } else {
            dashboardLabel("No SIM information", "اطلاعات سیم‌کارت در دسترس نیست", icon: "simcard", color: .blue)
                .frame(maxWidth: .infinity, alignment: .leading)
                .bridgeCard()
        }
    }

    private func emptySIMSlotCard(title: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Label(title, systemImage: "simcard")
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                Spacer(minLength: 4)
            }
            HStack(spacing: 8) {
                CellularSignalBars(level: 0)
                Text(dashboardText("No Active Line", "بدون خط فعال"))
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
            }
            HStack(spacing: 6) {
                Text(dashboardText("Inactive", "غیرفعال"))
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            }
        }
        .opacity(0.82)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .bridgeCard()
    }

    private var voicemailCard: some View {
        NavigationLink {
            CallRecordingsAndVoicemailView(scope: .voicemail)
        } label: {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 4) {
                    dashboardLabel("Voicemail", "پیام صوتی", icon: "recordingtape", color: .purple)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.forward").font(.caption2.bold()).foregroundStyle(.secondary)
                }
                .frame(minHeight: 36)
                Divider()
                VoicemailSummary(engine: CallRecordingEngine.shared, timeLabel: relativeDate)
                    .frame(maxWidth: .infinity, minHeight: summaryHeight, maxHeight: summaryHeight, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .bridgeCard()
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("dashboard.voicemail")
    }

    private var missedCard: some View {
        let calls = DashboardHistory.missedCalls(model.callHistory, unseenIDs: model.unseenMissedCallIDs)
        return VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 3) {
                dashboardLabel("Missed", "بی‌پاسخ", icon: "phone.down", color: .red)
                    .layoutPriority(1)
                Spacer(minLength: 0)
                if !calls.isEmpty {
                    Button { model.markMissedCallsSeen(calls) } label: {
                        HStack(spacing: 2) {
                            Image(systemName: "checkmark")
                            Text(calls.count.formatted(.number.locale(locale)))
                        }
                        .font(.caption2.bold()).foregroundStyle(.red)
                        .lineLimit(1).minimumScaleFactor(0.7)
                        .padding(5).background(Color.red.opacity(0.10), in: Capsule())
                        .frame(minWidth: 36, minHeight: 36)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(dashboardText("Mark missed calls as seen", "علامت‌گذاری تماس‌های بی‌پاسخ به‌عنوان دیده‌شده"))
                    .accessibilityValue(Text(calls.count.formatted(.number.locale(locale))))
                }
            }
            .frame(minHeight: 36)
            Divider()
            Group {
                if calls.isEmpty {
                    Text(dashboardText("No new missed calls", "تماس بی‌پاسخ تازه‌ای نیست"))
                        .font(.footnote).foregroundStyle(.secondary)
                } else if let only = calls.first, calls.count == 1 {
                    missedRow(only)
                } else {
                    ScrollView(.vertical, showsIndicators: true) {
                        LazyVStack(spacing: 4) {
                            ForEach(calls) { call in
                                missedRow(call)
                                if call.id != calls.last?.id { Divider() }
                            }
                        }
                    }
                    .id(calls.first?.id)
                    .accessibilityIdentifier("dashboard.missed.scroll")
                }
            }
            .frame(maxWidth: .infinity, minHeight: summaryHeight, maxHeight: summaryHeight, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, alignment: .topLeading)
        .bridgeCard()
    }

    private func missedCallSubtitle(_ call: CallRecord) -> String {
        let date = relativeDate(call.startedAt)
        guard let index = call.physicalSIMIndex else { return date }
        return L10n.t("SIM \(index + 1)") + " · " + date
    }

    private func missedRow(_ call: CallRecord) -> some View {
        HStack(spacing: 2) {
            Button {
                onRecentCall(RecentCallNotificationDestination(CallNotificationTruth.info(call)))
            } label: {
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.contacts.displayName(for: call.number))
                        .font(.footnote.bold()).lineLimit(1).truncationMode(.middle)
                        .foregroundStyle(.red)
                    if let number = call.number, !number.isEmpty,
                       model.contacts.contact(for: number) != nil {
                        Text(number).font(.caption2).foregroundStyle(.secondary)
                            .lineLimit(1).minimumScaleFactor(0.72).truncationMode(.middle)
                    }
                    Text(missedCallSubtitle(call))
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(2)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if let number = call.number, !number.isEmpty {
                Button {
                    model.markMissedCallsSeen([call])
                    onCall(number)
                } label: {
                    Image(systemName: "phone.fill").font(.footnote.bold())
                        .foregroundStyle(.green).frame(width: 32, height: 32)
                        .background(Color.green.opacity(0.13), in: Circle())
                        .frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(L10n.t("Call"))
            }
        }
        .frame(minHeight: summaryHeight * 0.72)
    }

    private struct VoicemailSummary: View {
        @EnvironmentObject private var model: AppModel
        @ObservedObject var engine: CallRecordingEngine
        let timeLabel: (Date) -> String

        var body: some View {
            if let entry = DashboardHistory.latestVoicemail(engine.entries) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(entry.callerTitle(contacts: model.contacts))
                        .font(.subheadline.bold()).lineLimit(2).truncationMode(.middle)
                    Text(timeLabel(entry.startedAt))
                        .font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    HStack(spacing: 5) {
                        Image(systemName: "waveform").foregroundStyle(.purple)
                        Text(entry.durationLabel).monospacedDigit()
                        if entry.isUnread {
                            Circle().fill(Color.blue).frame(width: 7, height: 7)
                                .accessibilityLabel(dashboardText("New", "جدید"))
                        }
                    }
                    .font(.caption.bold())
                }
                .padding(.top, 5)
            } else {
                Text(dashboardText("No new voicemail", "پیام صوتی تازه‌ای ندارید"))
                    .font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private func relativeDate(_ date: Date) -> String {
        let formatter = RelativeDateTimeFormatter()
        formatter.locale = locale
        formatter.unitsStyle = .short
        return formatter.localizedString(for: date, relativeTo: Date())
    }

    private func dashboardLabel(_ english: String, _ persian: String, icon: String, color: Color) -> some View {
        Label {
            Text(dashboardText(english, persian)).font(.caption.bold()).lineLimit(1).minimumScaleFactor(0.78)
        } icon: {
            Image(systemName: icon).foregroundStyle(color)
        }
    }
}

private struct CellularSignalBars: View {
    let level: Int

    private var color: Color {
        switch level {
        case ...0: .secondary
        case 1: .red
        case 2: .orange
        default: .green
        }
    }

    var body: some View {
        HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<4, id: \.self) { bar in
                Capsule().fill(level > 0 && bar < level ? color : Color.secondary.opacity(0.25))
                    .frame(width: 4, height: CGFloat(4 + 3 * bar))
            }
        }
        .frame(height: 14)
        .accessibilityLabel(level <= 0 ? dashboardText("No Service", "بدون سرویس") : dashboardText("Cellular signal", "قدرت آنتن"))
    }
}

private struct BluetoothSignalBars: View {
    let level: Int

    var body: some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(0..<4, id: \.self) { bar in
                Capsule().fill(bar < level ? Color.blue : Color.blue.opacity(0.24))
                    .frame(width: 2.5, height: CGFloat(3 + 2 * bar))
            }
        }
        .frame(height: 9)
        .accessibilityLabel(dashboardText("Bluetooth signal", "قدرت سیگنال بلوتوث"))
    }
}

struct DashboardIcon: View {
    let symbol: String
    let color: Color

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 14, weight: .semibold))
            .foregroundStyle(color)
            .frame(width: 30, height: 30)
            .background(color.opacity(0.13), in: RoundedRectangle(cornerRadius: 9))
            .accessibilityHidden(true)
    }
}

// MARK: - Android-Synced Aurora Glass Dual-Phone Hero Card

enum AndroidBridgeVisualMode: Equatable {
    case connected
    case connecting
    case bluetoothOff
    case offline
}

enum AndroidBridgeVisualTransport: Equatable {
    case none
    case bluetooth
    case remote
    case dual
    case wifi
    case remoteWaiting
}

struct AndroidSyncedBridgeHeroCard: View {
    let mode: AndroidBridgeVisualMode
    let transport: AndroidBridgeVisualTransport
    let statusTitle: String
    let statusTint: Color
    let isPersian: Bool
    let darkMode: Bool
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.periodic(from: .now, by: reduceMotion ? 1.0 : 1.0 / 30.0)) { timeline in
            let t = reduceMotion ? 0.25 : timeline.date.timeIntervalSinceReferenceDate
            let auroraPhase = (t.truncatingRemainder(dividingBy: 9.0)) / 9.0
            let linkPhase = (t.truncatingRemainder(dividingBy: 2.6)) / 2.6

            ZStack {
                auroraBackdropCanvas(phase: auroraPhase)

                VStack(spacing: 8) {
                    dualPhoneStageCanvas(phase: linkPhase)
                        .frame(maxWidth: .infinity)
                        .frame(height: 142)
                        .environment(\.layoutDirection, .leftToRight)

                    HStack(spacing: 7) {
                        ZStack {
                            if mode == .connected || mode == .connecting || mode == .offline {
                                Circle()
                                    .fill(statusTint.opacity((mode == .offline ? 0.22 : 0.28) + 0.16 * sin(linkPhase * .pi * 2)))
                                    .frame(width: 13, height: 13)
                            }
                            Circle()
                                .fill(statusTint)
                                .frame(width: 7.5, height: 7.5)
                        }
                        Text(statusTitle)
                            .font(.caption.weight(.bold))
                            .foregroundStyle(darkMode ? Color(red: 239 / 255, green: 244 / 255, blue: 255 / 255) : Color(red: 24 / 255, green: 34 / 255, blue: 58 / 255))
                            .lineLimit(1)
                            .minimumScaleFactor(0.85)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 6)
                    .background(
                        Capsule(style: .continuous)
                            .fill(darkMode ? Color(red: 11 / 255, green: 16 / 255, blue: 28 / 255).opacity(0.55) : Color.white.opacity(0.80))
                            .overlay(
                                Capsule(style: .continuous)
                                    .stroke(statusTint.opacity(darkMode ? 0.42 : 0.34), lineWidth: 1)
                            )
                    )
                }
                .padding(.horizontal, 14)
                .padding(.top, 10)
                .padding(.bottom, 12)
            }
            .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 26, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [
                                palette.c1.opacity(darkMode ? 0.48 : 0.56),
                                palette.c2.opacity(darkMode ? 0.34 : 0.42)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        ),
                        lineWidth: 1.15
                    )
            )
            .shadow(color: darkMode ? Color.black.opacity(0.28) : palette.c1.opacity(0.10), radius: 10, x: 0, y: 4)
        }
    }

    private var palette: (c1: Color, c2: Color, c3: Color) {
        switch mode {
        case .connected:
            switch transport {
            case .remote:
                return (Color(red: 59 / 255, green: 130 / 255, blue: 246 / 255),
                        Color(red: 139 / 255, green: 92 / 255, blue: 246 / 255),
                        Color(red: 14 / 255, green: 165 / 255, blue: 233 / 255))
            case .dual:
                return (Color(red: 16 / 255, green: 185 / 255, blue: 129 / 255),
                        Color(red: 59 / 255, green: 130 / 255, blue: 246 / 255),
                        Color(red: 139 / 255, green: 92 / 255, blue: 246 / 255))
            case .wifi:
                return (Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255),
                        Color(red: 16 / 255, green: 185 / 255, blue: 129 / 255),
                        Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255))
            default:
                return (Color(red: 16 / 255, green: 185 / 255, blue: 129 / 255),
                        Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255),
                        Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255))
            }
        case .connecting:
            return (Color(red: 245 / 255, green: 158 / 255, blue: 11 / 255),
                    Color(red: 99 / 255, green: 102 / 255, blue: 241 / 255),
                    Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255))
        case .bluetoothOff:
            return (Color(red: 244 / 255, green: 63 / 255, blue: 94 / 255),
                    Color(red: 249 / 255, green: 115 / 255, blue: 22 / 255),
                    Color(red: 139 / 255, green: 92 / 255, blue: 246 / 255))
        case .offline:
            return (Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255),
                    Color(red: 99 / 255, green: 102 / 255, blue: 241 / 255),
                    Color(red: 20 / 255, green: 184 / 255, blue: 166 / 255))
        }
    }

    private func auroraBackdropCanvas(phase: Double) -> some View {
        let pal = palette
        return Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let rect = CGRect(origin: .zero, size: size)

            // Base sleek gradient surface (exact match to Android AuroraHeroContainer)
            let bgTop = darkMode ? Color(red: 18 / 255, green: 24 / 255, blue: 38 / 255) : Color.white
            let bgBot = darkMode ? Color(red: 11 / 255, green: 15 / 255, blue: 25 / 255) : Color(red: 240 / 255, green: 247 / 255, blue: 255 / 255)
            ctx.fill(Path(rect), with: .linearGradient(
                Gradient(colors: [bgTop, bgBot]),
                startPoint: .zero,
                endPoint: CGPoint(x: w, y: h)
            ))

            let ang = phase * .pi * 2.0
            let ox1 = w * CGFloat(0.18 + 0.14 * cos(ang))
            let oy1 = h * CGFloat(0.20 + 0.10 * sin(ang))
            let ox2 = w * CGFloat(0.82 + 0.12 * sin(ang + 1.3))
            let oy2 = h * CGFloat(0.28 + 0.14 * cos(ang + 1.3))
            let ox3 = w * CGFloat(0.50 + 0.16 * cos(ang * 0.5 + 2.4))
            let oy3 = h * CGFloat(0.86 + 0.08 * sin(ang))

            let a1 = darkMode ? (mode == .connected ? 0.30 : 0.21) : (mode == .connected ? 0.17 : 0.11)
            let a2 = darkMode ? (mode == .connected ? 0.26 : 0.19) : (mode == .connected ? 0.15 : 0.10)
            let a3 = darkMode ? 0.17 : 0.10

            drawRadialOrb(ctx: &ctx, center: CGPoint(x: ox1, y: oy1), radius: w * 0.46, color: pal.c1, alpha: a1)
            drawRadialOrb(ctx: &ctx, center: CGPoint(x: ox2, y: oy2), radius: w * 0.44, color: pal.c2, alpha: a2)
            drawRadialOrb(ctx: &ctx, center: CGPoint(x: ox3, y: oy3), radius: w * 0.48, color: pal.c3, alpha: a3)

            // Subtle dot-matrix texture in top atmospheric band
            let dotColor = darkMode ? Color.white.opacity(0.07) : Color(red: 15 / 255, green: 23 / 255, blue: 42 / 255).opacity(0.07)
            var gx: CGFloat = 18
            while gx < w - 10 {
                var gy: CGFloat = 14
                while gy < h * 0.55 {
                    ctx.fill(Path(ellipseIn: CGRect(x: gx - 0.9, y: gy - 0.9, width: 1.8, height: 1.8)), with: .color(dotColor))
                    gy += 18
                }
                gx += 18
            }

            // Soft top glass sheen reflection
            let sheenTop = darkMode ? Color.white.opacity(0.11) : Color.white.opacity(0.55)
            ctx.fill(Path(CGRect(x: 0, y: 0, width: w, height: h * 0.28)), with: .linearGradient(
                Gradient(colors: [sheenTop, .clear]),
                startPoint: .zero,
                endPoint: CGPoint(x: 0, y: h * 0.28)
            ))
        }
    }

    private func dualPhoneStageCanvas(phase: Double) -> some View {
        let pal = palette
        let accentA = pal.c1
        let accentB = pal.c2
        let pulse = CGFloat(0.5 + 0.5 * sin(phase * .pi * 2.0))

        return Canvas { ctx, size in
            let w = size.width
            let h = size.height
            let cy = h * 0.46
            let phoneW = min(46, max(36, w * 0.135))
            let phoneH = phoneW * 1.94
            let leftX = w * 0.175
            let rightX = w * 0.825
            let midX = w * 0.5

            let floatA: CGFloat = (mode == .connected || mode == .connecting)
                ? CGFloat(sin(phase * .pi * 2.0)) * 2.4 : 0
            let floatB: CGFloat = (mode == .connected || mode == .connecting)
                ? CGFloat(sin(phase * .pi * 2.0 + .pi)) * 2.4
                : (mode == .offline ? CGFloat(sin(phase * .pi * 2.0)) * 1.4 : 0)

            // 1. Subtle floating sparkles when connected or connecting
            if mode == .connected || mode == .connecting {
                for s in 0..<7 {
                    let seed = Double(s) * 1.73
                    let sx = w * (0.28 + 0.44 * CGFloat(((seed * 0.618).truncatingRemainder(dividingBy: 1.0))))
                    let sy = cy + CGFloat(sin(phase * .pi * 2.0 + seed * 2.0)) * (h * 0.26)
                    let twinkle = 0.25 + 0.75 * (0.5 + 0.5 * sin(phase * .pi * 4.0 + seed * 3.1))
                    let r: CGFloat = 1.3 + CGFloat(twinkle) * 1.1
                    let spColor = (s % 2 == 0) ? accentA : accentB
                    ctx.fill(Path(ellipseIn: CGRect(x: sx - r, y: sy - r, width: r * 2, height: r * 2)),
                             with: .color(spColor.opacity(twinkle * (darkMode ? 0.58 : 0.42))))
                }
            }

            // 2. Ambient radial auras behind both phones
            let auraR = phoneH * 0.72
            let leftAuraColor = (mode == .offline)
                ? Color(red: 100 / 255, green: 116 / 255, blue: 139 / 255)
                : accentA
            let leftAuraAlpha = darkMode
                ? (mode == .connected ? 0.24 : (mode == .offline ? 0.10 : 0.14))
                : (mode == .connected ? 0.13 : (mode == .offline ? 0.06 : 0.08))
            let rightAuraAlpha = darkMode
                ? (mode == .connected ? 0.24 : (mode == .offline ? 0.22 : 0.14))
                : (mode == .connected ? 0.13 : (mode == .offline ? 0.14 : 0.08))
            drawRadialOrb(ctx: &ctx, center: CGPoint(x: leftX, y: cy + floatA), radius: auraR, color: leftAuraColor, alpha: leftAuraAlpha)
            drawRadialOrb(ctx: &ctx, center: CGPoint(x: rightX, y: cy + floatB), radius: auraR, color: (mode == .offline ? accentA : accentB), alpha: rightAuraAlpha)

            // 3. Transport-specific & Disconnection-specific bridge animation
            let linkStart = leftX + phoneW * 0.56
            let linkEnd = rightX - phoneW * 0.56
            switch mode {
            case .connected:
                switch transport {
                case .remote:
                    drawRemoteConnected(ctx: &ctx, x1: linkStart, x2: linkEnd, midX: midX, cy: cy, phase: phase, c1: accentA, c2: accentB)
                case .dual:
                    drawDualConnected(ctx: &ctx, x1: linkStart, x2: linkEnd, midX: midX, cy: cy, phase: phase)
                case .wifi:
                    drawWifiConnected(ctx: &ctx, x1: linkStart, x2: linkEnd, midX: midX, cy: cy, phase: phase, c1: accentA, c2: accentB)
                default:
                    drawBluetoothConnected(ctx: &ctx, x1: linkStart, x2: linkEnd, midX: midX, cy: cy, phase: phase, c1: accentA, c2: accentB)
                }
            case .connecting:
                drawConnectingRadar(ctx: &ctx, x1: linkStart, x2: linkEnd, midX: midX, cy: cy, leftX: leftX, rightX: rightX, phoneH: phoneH, phase: phase, c1: accentA, c2: accentB)
            case .bluetoothOff:
                drawBluetoothOff(ctx: &ctx, x1: linkStart, x2: linkEnd, midX: midX, cy: cy, pulse: pulse, c1: accentA)
            case .offline:
                drawDisconnectedStandby(ctx: &ctx, x1: linkStart, x2: linkEnd, midX: midX, cy: cy, rightX: rightX, phoneH: phoneH, phase: phase, pulse: pulse, c1: accentA, c2: accentB)
            }

            // 4. Sculpted Flagship Smartphones (Android Left, iPhone Right)
            drawModernPhone(ctx: &ctx, cx: leftX, cy: cy + floatA, pw: phoneW, ph: phoneH, isAndroid: true, primary: accentA, secondary: accentB, phase: phase)
            drawModernPhone(ctx: &ctx, cx: rightX, cy: cy + floatB, pw: phoneW, ph: phoneH, isAndroid: false, primary: accentB, secondary: accentA, phase: phase)

            // 5. Center Luminous Hub Orb with Transport/Status Glyph
            drawCenterHub(ctx: &ctx, cx: midX, cy: cy, phase: phase, pulse: pulse, c1: accentA, c2: accentB)

            // 6. Localized Device Captions underneath each phone (اندروید / آیفون in Persian)
            let androidLabel = isPersian ? "اندروید" : "Android"
            let iphoneLabel = isPersian ? "آیفون" : "iPhone"
            drawDeviceCaption(ctx: &ctx, text: androidLabel, cx: leftX, y: h - 10, accent: accentA, active: mode == .connected)
            drawDeviceCaption(ctx: &ctx, text: iphoneLabel, cx: rightX, y: h - 10, accent: (mode == .offline ? accentA : accentB), active: mode == .connected || mode == .offline)
        }
    }

    private func drawRadialOrb(ctx: inout GraphicsContext, center: CGPoint, radius: CGFloat, color: Color, alpha: Double) {
        let r = max(1, radius)
        let rect = CGRect(x: center.x - r, y: center.y - r, width: r * 2, height: r * 2)
        ctx.fill(Path(ellipseIn: rect), with: .radialGradient(
            Gradient(colors: [color.opacity(alpha), .clear]),
            center: center,
            startRadius: 0,
            endRadius: r
        ))
    }

    // --- 1A. Connected via Bluetooth (VoBLE): Intertwined Harmonic Sine Waves ---
    private func drawBluetoothConnected(ctx: inout GraphicsContext, x1: CGFloat, x2: CGFloat, midX: CGFloat, cy: CGFloat, phase: Double, c1: Color, c2: Color) {
        let span = max(1, x2 - x1)
        let amp: CGFloat = 11
        let steps = 44
        for wIdx in 0..<2 {
            var path = Path()
            let dir: Double = (wIdx == 0) ? 1.0 : -1.0
            let pShift: Double = (wIdx == 0) ? 0.0 : .pi
            for i in 0...steps {
                let t = CGFloat(i) / CGFloat(steps)
                let x = x1 + span * t
                let env = sin(Double(t) * .pi)
                let y = cy + CGFloat(sin(Double(t) * .pi * 2.2 - phase * .pi * 2.0 * dir + pShift) * env) * amp
                if i == 0 { path.move(to: CGPoint(x: x, y: y)) }
                else { path.addLine(to: CGPoint(x: x, y: y)) }
            }
            let grad = GraphicsContext.Shading.linearGradient(
                Gradient(colors: wIdx == 0 ? [c1, c2] : [c2, c1]),
                startPoint: CGPoint(x: x1, y: cy),
                endPoint: CGPoint(x: x2, y: cy)
            )
            ctx.stroke(path, with: grad, style: StrokeStyle(lineWidth: 2.0, lineCap: .round))
        }

        // 4 glowing energy packets gliding both ways
        for i in 0..<4 {
            let forward = (i % 2 == 0)
            let p = (phase + Double(i) * 0.25).truncatingRemainder(dividingBy: 1.0)
            let t = CGFloat(forward ? p : (1.0 - p))
            let px = x1 + span * t
            let env = sin(Double(t) * .pi)
            let py = cy + CGFloat(sin(Double(t) * .pi * 2.2 - phase * .pi * 2.0 * (forward ? 1.0 : -1.0) + (forward ? 0.0 : .pi)) * env) * amp
            let clr = forward ? c1 : c2
            drawRadialOrb(ctx: &ctx, center: CGPoint(x: px, y: py), radius: 8.5, color: clr, alpha: darkMode ? 0.72 : 0.45)
            ctx.fill(Path(ellipseIn: CGRect(x: px - 2.6, y: py - 2.6, width: 5.2, height: 5.2)), with: .color(.white))
        }
    }

    // --- 1B. Connected via Remote Server: Optical Arcs + Orbiting Satellite Ring ---
    private func drawRemoteConnected(ctx: inout GraphicsContext, x1: CGFloat, x2: CGFloat, midX: CGFloat, cy: CGFloat, phase: Double, c1: Color, c2: Color) {
        let arcH: CGFloat = 24
        for s in [-1.0, 1.0] {
            let sign = CGFloat(s)
            var path = Path()
            path.move(to: CGPoint(x: x1, y: cy))
            path.addQuadCurve(to: CGPoint(x: x2, y: cy), control: CGPoint(x: midX, y: cy + sign * arcH))
            let grad = GraphicsContext.Shading.linearGradient(
                Gradient(colors: sign < 0 ? [c1, c2] : [c2, c1]),
                startPoint: CGPoint(x: x1, y: cy),
                endPoint: CGPoint(x: x2, y: cy)
            )
            ctx.stroke(path, with: grad, style: StrokeStyle(lineWidth: 2.0, lineCap: .round))
        }

        // Orbiting tilted satellite ring around center hub
        ctx.drawLayer { layer in
            layer.translateBy(x: midX, y: cy)
            layer.rotate(by: .degrees(-18 + phase * 360.0))
            let orbitRect = CGRect(x: -24, y: -11, width: 48, height: 22)
            layer.stroke(Path(ellipseIn: orbitRect), with: .color(c2.opacity(darkMode ? 0.42 : 0.32)), lineWidth: 1.1)
            layer.fill(Path(ellipseIn: CGRect(x: 24 - 2.3, y: -2.3, width: 4.6, height: 4.6)), with: .color(c1))
        }

        // 4 comet-tailed photon packets
        for i in 0..<4 {
            let upper = (i % 2 == 0)
            let p = (phase + Double(i) * 0.25).truncatingRemainder(dividingBy: 1.0)
            let t = CGFloat(upper ? p : (1.0 - p))
            let ctrlY = cy + (upper ? -arcH : arcH)
            let clr = upper ? c1 : c2
            for tail in stride(from: 3, through: 0, by: -1) {
                let tt = max(0, min(1, t - (upper ? 1 : -1) * CGFloat(tail) * 0.032))
                let inv = 1 - tt
                let px = inv * inv * x1 + 2 * inv * tt * midX + tt * tt * x2
                let py = inv * inv * cy + 2 * inv * tt * ctrlY + tt * tt * cy
                let tr: CGFloat = 2.8 - CGFloat(tail) * 0.55
                if tail == 0 {
                    drawRadialOrb(ctx: &ctx, center: CGPoint(x: px, y: py), radius: 8.5, color: clr, alpha: darkMode ? 0.72 : 0.45)
                    ctx.fill(Path(ellipseIn: CGRect(x: px - tr, y: py - tr, width: tr * 2, height: tr * 2)), with: .color(.white))
                } else {
                    ctx.fill(Path(ellipseIn: CGRect(x: px - tr, y: py - tr, width: tr * 2, height: tr * 2)), with: .color(clr.opacity(0.45 - Double(tail) * 0.12)))
                }
            }
        }
    }

    // --- 1C. Connected Dual (Bluetooth + Remote): Two Parallel Channels ---
    private func drawDualConnected(ctx: inout GraphicsContext, x1: CGFloat, x2: CGFloat, midX: CGFloat, cy: CGFloat, phase: Double) {
        let btColor = Color(red: 16 / 255, green: 185 / 255, blue: 129 / 255)
        let btCyan = Color(red: 6 / 255, green: 182 / 255, blue: 212 / 255)
        let remBlue = Color(red: 59 / 255, green: 130 / 255, blue: 246 / 255)
        let remViolet = Color(red: 139 / 255, green: 92 / 255, blue: 246 / 255)

        var upperPath = Path()
        upperPath.move(to: CGPoint(x: x1, y: cy - 3))
        upperPath.addQuadCurve(to: CGPoint(x: x2, y: cy - 3), control: CGPoint(x: midX, y: cy - 28))
        ctx.stroke(upperPath, with: .linearGradient(Gradient(colors: [remBlue, remViolet]), startPoint: CGPoint(x: x1, y: cy), endPoint: CGPoint(x: x2, y: cy)), style: StrokeStyle(lineWidth: 2.0, lineCap: .round))

        var lowerPath = Path()
        lowerPath.move(to: CGPoint(x: x1, y: cy + 3))
        lowerPath.addQuadCurve(to: CGPoint(x: x2, y: cy + 3), control: CGPoint(x: midX, y: cy + 28))
        ctx.stroke(lowerPath, with: .linearGradient(Gradient(colors: [btColor, btCyan]), startPoint: CGPoint(x: x1, y: cy), endPoint: CGPoint(x: x2, y: cy)), style: StrokeStyle(lineWidth: 2.0, lineCap: .round))

        for i in 0..<2 {
            let tUp = CGFloat((phase + Double(i) * 0.5).truncatingRemainder(dividingBy: 1.0))
            let invU = 1 - tUp
            let ux = invU * invU * x1 + 2 * invU * tUp * midX + tUp * tUp * x2
            let uy = invU * invU * (cy - 3) + 2 * invU * tUp * (cy - 28) + tUp * tUp * (cy - 3)
            drawRadialOrb(ctx: &ctx, center: CGPoint(x: ux, y: uy), radius: 7.5, color: remBlue, alpha: 0.65)
            ctx.fill(Path(ellipseIn: CGRect(x: ux - 2.3, y: uy - 2.3, width: 4.6, height: 4.6)), with: .color(.white))

            let tDn = CGFloat(1.0 - (phase + Double(i) * 0.5 + 0.25).truncatingRemainder(dividingBy: 1.0))
            let invD = 1 - tDn
            let dx = invD * invD * x1 + 2 * invD * tDn * midX + tDn * tDn * x2
            let dy = invD * invD * (cy + 3) + 2 * invD * tDn * (cy + 28) + tDn * tDn * (cy + 3)
            drawRadialOrb(ctx: &ctx, center: CGPoint(x: dx, y: dy), radius: 7.5, color: btColor, alpha: 0.65)
            ctx.fill(Path(ellipseIn: CGRect(x: dx - 2.3, y: dy - 2.3, width: 4.6, height: 4.6)), with: .color(.white))
        }
    }

    // --- 1D. Connected via Local Wi-Fi ---
    private func drawWifiConnected(ctx: inout GraphicsContext, x1: CGFloat, x2: CGFloat, midX: CGFloat, cy: CGFloat, phase: Double, c1: Color, c2: Color) {
        var line = Path()
        line.move(to: CGPoint(x: x1, y: cy))
        line.addLine(to: CGPoint(x: x2, y: cy))
        ctx.stroke(line, with: .linearGradient(Gradient(colors: [c1, c2]), startPoint: CGPoint(x: x1, y: cy), endPoint: CGPoint(x: x2, y: cy)), style: StrokeStyle(lineWidth: 2.2, lineCap: .round))

        for i in 0..<3 {
            let p = (phase + Double(i) / 3.0).truncatingRemainder(dividingBy: 1.0)
            let rad = CGFloat(18 + p * 22)
            let alpha = (1.0 - p) * (darkMode ? 0.50 : 0.36)
            var arc = Path()
            arc.addArc(center: CGPoint(x: midX, y: cy), radius: rad, startAngle: .degrees(-135), endAngle: .degrees(-45), clockwise: false)
            ctx.stroke(arc, with: .color(c1.opacity(alpha)), style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        }

        for i in 0..<3 {
            let p = (phase + Double(i) / 3.0).truncatingRemainder(dividingBy: 1.0)
            let t = CGFloat(i % 2 == 0 ? p : (1.0 - p))
            let px = x1 + (x2 - x1) * t
            drawRadialOrb(ctx: &ctx, center: CGPoint(x: px, y: cy), radius: 7.5, color: c1, alpha: 0.68)
            ctx.fill(Path(ellipseIn: CGRect(x: px - 2.4, y: cy - 2.4, width: 4.8, height: 4.8)), with: .color(.white))
        }
    }

    // --- 2. Connecting / Searching Radar ---
    private func drawConnectingRadar(ctx: inout GraphicsContext, x1: CGFloat, x2: CGFloat, midX: CGFloat, cy: CGFloat, leftX: CGFloat, rightX: CGFloat, phoneH: CGFloat, phase: Double, c1: Color, c2: Color) {
        for i in 0..<3 {
            let rp = (phase + Double(i) / 3.0).truncatingRemainder(dividingBy: 1.0)
            let rad = phoneH * 0.34 + CGFloat(rp) * phoneH * 0.42
            let alpha = (1.0 - rp) * (darkMode ? 0.55 : 0.38)
            ctx.stroke(Path(ellipseIn: CGRect(x: leftX - rad, y: cy - rad, width: rad * 2, height: rad * 2)), with: .color(c1.opacity(alpha)), lineWidth: 1.4)
            ctx.stroke(Path(ellipseIn: CGRect(x: rightX - rad, y: cy - rad, width: rad * 2, height: rad * 2)), with: .color(c2.opacity(alpha)), lineWidth: 1.4)
        }

        var dash = Path()
        dash.move(to: CGPoint(x: x1, y: cy))
        dash.addLine(to: CGPoint(x: x2, y: cy))
        ctx.stroke(dash, with: .color(c1.opacity(darkMode ? 0.48 : 0.38)), style: StrokeStyle(lineWidth: 1.7, lineCap: .round, dash: [5, 5], dashPhase: CGFloat(-phase * 20)))

        let sweep = CGFloat(0.5 - 0.5 * cos(phase * .pi * 2.0))
        let sx = x1 + (x2 - x1) * sweep
        drawRadialOrb(ctx: &ctx, center: CGPoint(x: sx, y: cy), radius: 10, color: c1, alpha: 0.72)
        ctx.fill(Path(ellipseIn: CGRect(x: sx - 3.0, y: cy - 3.0, width: 6.0, height: 6.0)), with: .color(.white))
    }

    // --- 3. Bluetooth Off ---
    private func drawBluetoothOff(ctx: inout GraphicsContext, x1: CGFloat, x2: CGFloat, midX: CGFloat, cy: CGFloat, pulse: CGFloat, c1: Color) {
        let gap: CGFloat = 24
        var left = Path()
        left.move(to: CGPoint(x: x1, y: cy))
        left.addLine(to: CGPoint(x: midX - gap, y: cy))
        var right = Path()
        right.move(to: CGPoint(x: midX + gap, y: cy))
        right.addLine(to: CGPoint(x: x2, y: cy))
        let style = StrokeStyle(lineWidth: 1.8, lineCap: .round, dash: [4, 5])
        ctx.stroke(left, with: .color(c1.opacity(0.42)), style: style)
        ctx.stroke(right, with: .color(c1.opacity(0.42)), style: style)

        let wr = 20 + pulse * 6
        ctx.stroke(Path(ellipseIn: CGRect(x: midX - wr, y: cy - wr, width: wr * 2, height: wr * 2)),
                   with: .color(c1.opacity(0.18 + Double(pulse) * 0.28)), lineWidth: 1.5)
    }

    // --- 4. Disconnected Standby (iPhone Bluetooth ON, Paired Android Not Connected) ---
    private func drawDisconnectedStandby(ctx: inout GraphicsContext, x1: CGFloat, x2: CGFloat, midX: CGFloat, cy: CGFloat, rightX: CGFloat, phoneH: CGFloat, phase: Double, pulse: CGFloat, c1: Color, c2: Color) {
        let slate = darkMode
            ? Color(red: 148 / 255, green: 163 / 255, blue: 184 / 255)
            : Color(red: 100 / 255, green: 116 / 255, blue: 139 / 255)

        // 1. Expanding Bluetooth-ready arc waves radiating leftward from the awake iPhone
        for i in 0..<3 {
            let wp = (phase + Double(i) / 3.0).truncatingRemainder(dividingBy: 1.0)
            let rad = phoneH * 0.34 + CGFloat(wp) * phoneH * 0.46
            let alpha = (1.0 - wp) * (darkMode ? 0.50 : 0.36)
            var waveArc = Path()
            waveArc.addArc(
                center: CGPoint(x: rightX - 4, y: cy),
                radius: rad,
                startAngle: .degrees(142),
                endAngle: .degrees(218),
                clockwise: false
            )
            ctx.stroke(waveArc, with: .color(c1.opacity(alpha)), style: StrokeStyle(lineWidth: 1.65, lineCap: .round))
        }

        let leftGap: CGFloat = 26 + pulse * 2.5
        let rightGap: CGFloat = 24 + pulse * 2.0

        // 2. Left (Android side): dormant cool-slate dashed stub ending in an open hollow ring
        let leftEnd = max(x1 + 6, midX - leftGap)
        var leftStub = Path()
        leftStub.move(to: CGPoint(x: x1, y: cy))
        leftStub.addLine(to: CGPoint(x: leftEnd, y: cy))
        ctx.stroke(leftStub, with: .color(slate.opacity(darkMode ? 0.38 : 0.30)),
                   style: StrokeStyle(lineWidth: 1.6, lineCap: .round, dash: [3.5, 5]))
        ctx.stroke(Path(ellipseIn: CGRect(x: leftEnd - 3.0, y: cy - 3.0, width: 6.0, height: 6.0)),
                   with: .color(slate.opacity(darkMode ? 0.58 : 0.48)), lineWidth: 1.4)

        // 3. Right (iPhone side): live sky-blue Bluetooth probe line stopping short of the hub
        let rightStart = min(x2 - 6, midX + rightGap)
        var rightLine = Path()
        rightLine.move(to: CGPoint(x: x2, y: cy))
        rightLine.addLine(to: CGPoint(x: rightStart, y: cy))
        ctx.stroke(rightLine, with: .linearGradient(
            Gradient(colors: [c1.opacity(darkMode ? 0.85 : 0.72), c2.opacity(darkMode ? 0.48 : 0.38)]),
            startPoint: CGPoint(x: x2, y: cy),
            endPoint: CGPoint(x: rightStart, y: cy)
        ), style: StrokeStyle(lineWidth: 1.9, lineCap: .round))

        // Open luminous terminal dot on iPhone's side
        drawRadialOrb(ctx: &ctx, center: CGPoint(x: rightStart, y: cy), radius: 6.0, color: c1, alpha: darkMode ? 0.48 : 0.32)
        ctx.fill(Path(ellipseIn: CGRect(x: rightStart - 2.3, y: cy - 2.3, width: 4.6, height: 4.6)), with: .color(c1))

        // 4. Slow probe packet gliding out from iPhone toward the gap and fading gently (unanswered)
        let probeT = CGFloat(phase)
        let probeX = x2 - (x2 - rightStart) * probeT
        let probeFade = sin(Double(probeT) * .pi)
        drawRadialOrb(ctx: &ctx, center: CGPoint(x: probeX, y: cy), radius: 7.5, color: c1, alpha: probeFade * (darkMode ? 0.65 : 0.42))
        ctx.fill(Path(ellipseIn: CGRect(x: probeX - 2.2, y: cy - 2.2, width: 4.4, height: 4.4)),
                 with: .color(Color.white.opacity(probeFade * 0.92)))

        // 5. Subtle cool breathing halo around the center unlinked hub
        let haloR = 21 + pulse * 3.5
        ctx.stroke(Path(ellipseIn: CGRect(x: midX - haloR, y: cy - haloR, width: haloR * 2, height: haloR * 2)),
                   with: .color(c2.opacity(0.16 + Double(pulse) * 0.16)),
                   style: StrokeStyle(lineWidth: 1.25, dash: [4, 4]))
    }

    // --- 5. Center Glass Hub Orb with Exact Transport / Status Vector Glyph ---
    private func drawCenterHub(ctx: inout GraphicsContext, cx: CGFloat, cy: CGFloat, phase: Double, pulse: CGFloat, c1: Color, c2: Color) {
        let r: CGFloat = 17.5

        if mode == .connected {
            for s in 0..<2 {
                let sp = (phase + Double(s) * 0.5).truncatingRemainder(dividingBy: 1.0)
                let sr = r + 3 + CGFloat(sp) * 16
                ctx.stroke(Path(ellipseIn: CGRect(x: cx - sr, y: cy - sr, width: sr * 2, height: sr * 2)),
                           with: .color(c1.opacity((1.0 - sp) * (darkMode ? 0.48 : 0.34))), lineWidth: 1.3)
            }
        }

        drawRadialOrb(ctx: &ctx, center: CGPoint(x: cx, y: cy), radius: r * 1.9, color: c1, alpha: darkMode ? 0.36 : 0.22)

        // Outer glass bezel ring
        let outerR = r + 2.2
        ctx.fill(Path(ellipseIn: CGRect(x: cx - outerR, y: cy - outerR, width: outerR * 2, height: outerR * 2)),
                 with: .color(darkMode ? Color(red: 15 / 255, green: 23 / 255, blue: 42 / 255).opacity(0.82) : Color.white.opacity(0.92)))

        // Inner vibrant gradient orb
        let orbRect = CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2)
        ctx.fill(Path(ellipseIn: orbRect), with: .linearGradient(
            Gradient(colors: [c1, c2]),
            startPoint: CGPoint(x: cx - r, y: cy - r),
            endPoint: CGPoint(x: cx + r, y: cy + r)
        ))

        // Glossy top crescent sheen
        let sheenRect = CGRect(x: cx - r * 0.72, y: cy - r * 0.86, width: r * 1.44, height: r * 0.78)
        ctx.fill(Path(ellipseIn: sheenRect), with: .linearGradient(
            Gradient(colors: [Color.white.opacity(0.36), .clear]),
            startPoint: CGPoint(x: cx, y: cy - r),
            endPoint: CGPoint(x: cx, y: cy)
        ))

        // Vector glyph inside hub
        let whiteStroke = StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round)
        if mode == .connected {
            switch transport {
            case .remote:
                drawCloudGlyph(ctx: &ctx, cx: cx, cy: cy)
            case .dual:
                drawDualLinkGlyph(ctx: &ctx, cx: cx, cy: cy, style: whiteStroke)
            case .wifi:
                drawWifiGlyph(ctx: &ctx, cx: cx, cy: cy, style: whiteStroke)
            default:
                drawBluetoothGlyph(ctx: &ctx, cx: cx, cy: cy, slash: false)
            }
        } else if mode == .connecting {
            let spR: CGFloat = 7.5
            let baseDeg = phase * 360.0
            var arc1 = Path()
            arc1.addArc(center: CGPoint(x: cx, y: cy), radius: spR, startAngle: .degrees(baseDeg), endAngle: .degrees(baseDeg + 115), clockwise: false)
            var arc2 = Path()
            arc2.addArc(center: CGPoint(x: cx, y: cy), radius: spR, startAngle: .degrees(baseDeg + 180), endAngle: .degrees(baseDeg + 295), clockwise: false)
            ctx.stroke(arc1, with: .color(.white), style: whiteStroke)
            ctx.stroke(arc2, with: .color(.white), style: whiteStroke)
            let cr = 2.0 + pulse * 0.8
            ctx.fill(Path(ellipseIn: CGRect(x: cx - cr, y: cy - cr, width: cr * 2, height: cr * 2)), with: .color(.white))
        } else if mode == .bluetoothOff {
            drawBluetoothGlyph(ctx: &ctx, cx: cx, cy: cy, slash: true)
        } else {
            drawBrokenLinkGlyph(ctx: &ctx, cx: cx, cy: cy, pulse: pulse)
        }
    }

    private func drawBluetoothGlyph(ctx: inout GraphicsContext, cx: CGFloat, cy: CGFloat, slash: Bool) {
        let s: CGFloat = 4.6
        var bt = Path()
        bt.move(to: CGPoint(x: cx - s * 0.72, y: cy - s * 0.55))
        bt.addLine(to: CGPoint(x: cx + s * 0.72, y: cy + s * 0.58))
        bt.addLine(to: CGPoint(x: cx, y: cy + s * 1.28))
        bt.addLine(to: CGPoint(x: cx, y: cy - s * 1.28))
        bt.addLine(to: CGPoint(x: cx + s * 0.72, y: cy - s * 0.58))
        bt.addLine(to: CGPoint(x: cx - s * 0.72, y: cy + s * 0.55))
        ctx.stroke(bt, with: .color(.white), style: StrokeStyle(lineWidth: 1.75, lineCap: .round, lineJoin: .round))
        if slash {
            var sl = Path()
            sl.move(to: CGPoint(x: cx - 7.2, y: cy - 7.2))
            sl.addLine(to: CGPoint(x: cx + 7.2, y: cy + 7.2))
            ctx.stroke(sl, with: .color(.white), style: StrokeStyle(lineWidth: 2.1, lineCap: .round))
        }
    }

    private func drawCloudGlyph(ctx: inout GraphicsContext, cx: CGFloat, cy: CGFloat) {
        var cloud = Path()
        cloud.addRoundedRect(in: CGRect(x: cx - 7.5, y: cy - 1.0, width: 15, height: 6.2), cornerSize: CGSize(width: 3.1, height: 3.1))
        cloud.addEllipse(in: CGRect(x: cx - 6.8, y: cy - 4.4, width: 7.4, height: 7.4))
        cloud.addEllipse(in: CGRect(x: cx - 1.8, y: cy - 6.8, width: 8.6, height: 8.6))
        cloud.addEllipse(in: CGRect(x: cx + 2.0, y: cy - 3.6, width: 5.8, height: 5.8))
        ctx.fill(cloud, with: .color(.white))
    }

    private func drawWifiGlyph(ctx: inout GraphicsContext, cx: CGFloat, cy: CGFloat, style: StrokeStyle) {
        let baseY = cy + 4.8
        ctx.fill(Path(ellipseIn: CGRect(x: cx - 1.6, y: baseY - 1.6, width: 3.2, height: 3.2)), with: .color(.white))
        for r in [CGFloat(5.2), CGFloat(9.2)] {
            var arc = Path()
            arc.addArc(center: CGPoint(x: cx, y: baseY), radius: r, startAngle: .degrees(-135), endAngle: .degrees(-45), clockwise: false)
            ctx.stroke(arc, with: .color(.white), style: style)
        }
    }

    private func drawDualLinkGlyph(ctx: inout GraphicsContext, cx: CGFloat, cy: CGFloat, style: StrokeStyle) {
        ctx.drawLayer { layer in
            layer.translateBy(x: cx, y: cy)
            layer.rotate(by: .degrees(-35))
            layer.stroke(Path(roundedRect: CGRect(x: -7.5, y: -3.2, width: 9.0, height: 6.4), cornerRadius: 3.2), with: .color(.white), style: style)
            layer.stroke(Path(roundedRect: CGRect(x: -1.5, y: -3.2, width: 9.0, height: 6.4), cornerRadius: 3.2), with: .color(.white), style: style)
        }
    }

    private func drawBrokenLinkGlyph(ctx: inout GraphicsContext, cx: CGFloat, cy: CGFloat, pulse: CGFloat) {
        let sep = 1.6 + pulse * 0.9
        let style = StrokeStyle(lineWidth: 1.9, lineCap: .round, lineJoin: .round)
        ctx.drawLayer { layer in
            layer.translateBy(x: cx, y: cy)
            layer.rotate(by: .degrees(-35))
            var l = Path()
            l.move(to: CGPoint(x: -sep - 1.5, y: -3.1))
            l.addLine(to: CGPoint(x: -sep - 5.2, y: -3.1))
            l.addArc(center: CGPoint(x: -sep - 5.2, y: 0), radius: 3.1, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: true)
            l.addLine(to: CGPoint(x: -sep - 1.5, y: 3.1))
            layer.stroke(l, with: .color(.white), style: style)

            var r = Path()
            r.move(to: CGPoint(x: sep + 1.5, y: -3.1))
            r.addLine(to: CGPoint(x: sep + 5.2, y: -3.1))
            r.addArc(center: CGPoint(x: sep + 5.2, y: 0), radius: 3.1, startAngle: .degrees(-90), endAngle: .degrees(90), clockwise: false)
            r.addLine(to: CGPoint(x: sep + 1.5, y: 3.1))
            layer.stroke(r, with: .color(.white), style: style)

            var s1 = Path()
            s1.move(to: CGPoint(x: 0, y: -6.8))
            s1.addLine(to: CGPoint(x: 0, y: -4.2))
            var s2 = Path()
            s2.move(to: CGPoint(x: 0, y: 4.2))
            s2.addLine(to: CGPoint(x: 0, y: 6.8))
            layer.stroke(s1, with: .color(.white.opacity(0.85)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
            layer.stroke(s2, with: .color(.white.opacity(0.85)), style: StrokeStyle(lineWidth: 1.4, lineCap: .round))
        }
    }

    // --- 6. Sculpted Flagship Smartphone (Android & iPhone) ---
    private func drawModernPhone(ctx: inout GraphicsContext, cx: CGFloat, cy: CGFloat, pw: CGFloat, ph: CGFloat, isAndroid: Bool, primary: Color, secondary: Color, phase: Double) {
        let left = cx - pw / 2
        let top = cy - ph / 2
        let bodyRect = CGRect(x: left, y: top, width: pw, height: ph)
        let cornerR = pw * 0.24

        // Floating ground shadow
        let shadowRect = CGRect(x: cx - pw * 0.42, y: top + ph + 3, width: pw * 0.84, height: 5.5)
        ctx.fill(Path(ellipseIn: shadowRect), with: .color(Color.black.opacity(darkMode ? 0.34 : 0.13)))

        // Metallic titanium outer chassis
        let frameTop = darkMode ? Color(red: 71 / 255, green: 85 / 255, blue: 105 / 255) : Color(red: 51 / 255, green: 65 / 255, blue: 85 / 255)
        let frameBot = darkMode ? Color(red: 30 / 255, green: 41 / 255, blue: 59 / 255) : Color(red: 15 / 255, green: 23 / 255, blue: 42 / 255)
        ctx.fill(Path(roundedRect: bodyRect, cornerRadius: cornerR), with: .linearGradient(
            Gradient(colors: [frameTop, frameBot]),
            startPoint: CGPoint(x: left, y: top),
            endPoint: CGPoint(x: left + pw, y: top + ph)
        ))
        let chassisStroke: Color = {
            if mode == .connected { return primary.opacity(0.55) }
            if mode == .offline && !isAndroid { return primary.opacity(0.48) }
            if mode == .bluetoothOff && !isAndroid { return primary.opacity(0.42) }
            return Color.white.opacity(darkMode ? 0.22 : 0.32)
        }()
        ctx.stroke(Path(roundedRect: bodyRect, cornerRadius: cornerR),
                   with: .color(chassisStroke),
                   lineWidth: 1.1)

        // Recessed OLED glass screen
        let bezel = pw * 0.085
        let scrRect = bodyRect.insetBy(dx: bezel, dy: bezel)
        let scrR = max(2, cornerR - bezel * 0.7)
        let scrTop = mode == .connected
            ? Color(red: 15 / 255, green: 25 / 255, blue: 44 / 255)
            : Color(red: 15 / 255, green: 23 / 255, blue: 38 / 255)
        let scrBot = Color(red: 9 / 255, green: 13 / 255, blue: 24 / 255)
        ctx.fill(Path(roundedRect: scrRect, cornerRadius: scrR), with: .linearGradient(
            Gradient(colors: [scrTop, scrBot]),
            startPoint: CGPoint(x: scrRect.minX, y: scrRect.minY),
            endPoint: CGPoint(x: scrRect.maxX, y: scrRect.maxY)
        ))

        // Inner screen content clipped to OLED
        ctx.drawLayer { scr in
            scr.clip(to: Path(roundedRect: scrRect, cornerRadius: scrR))

            // Diagonal glossy glass glare
            var glare = Path()
            glare.move(to: CGPoint(x: scrRect.minX, y: scrRect.minY))
            glare.addLine(to: CGPoint(x: scrRect.maxX, y: scrRect.minY))
            glare.addLine(to: CGPoint(x: scrRect.minX, y: scrRect.minY + scrRect.height * 0.52))
            glare.closeSubpath()
            scr.fill(glare, with: .linearGradient(
                Gradient(colors: [Color.white.opacity(0.14), .clear]),
                startPoint: CGPoint(x: scrRect.minX, y: scrRect.minY),
                endPoint: CGPoint(x: scrRect.maxX, y: scrRect.midY)
            ))

            if mode == .connected {
                // Live 4-bar equalizer animation
                let barCount = 4
                let barW = scrRect.width * 0.115
                let gap = scrRect.width * 0.065
                let totalW = CGFloat(barCount) * barW + CGFloat(barCount - 1) * gap
                let bx0 = scrRect.midX - totalW / 2
                let bBase = scrRect.midY + scrRect.height * 0.14
                for b in 0..<barCount {
                    let wave = 0.25 + 0.75 * (0.5 + 0.5 * sin(phase * .pi * 4.0 + Double(b) * 1.15 + (isAndroid ? 0.0 : 1.5)))
                    let bh = scrRect.height * (0.09 + 0.18 * CGFloat(wave))
                    let bx = bx0 + CGFloat(b) * (barW + gap)
                    scr.fill(Path(roundedRect: CGRect(x: bx, y: bBase - bh, width: barW, height: bh), cornerRadius: barW / 2),
                             with: .color(b % 2 == 0 ? primary : secondary))
                }
            } else if mode == .connecting {
                let scanY = scrRect.minY + scrRect.height * (0.24 + 0.52 * CGFloat(0.5 - 0.5 * cos(phase * .pi * 2.0)))
                scr.fill(Path(CGRect(x: scrRect.minX, y: scanY - 7, width: scrRect.width, height: 14)),
                         with: .linearGradient(Gradient(colors: [.clear, primary.opacity(0.45), .clear]),
                                               startPoint: CGPoint(x: scrRect.midX, y: scanY - 7),
                                               endPoint: CGPoint(x: scrRect.midX, y: scanY + 7)))
                var sl = Path()
                sl.move(to: CGPoint(x: scrRect.minX + 3, y: scanY))
                sl.addLine(to: CGPoint(x: scrRect.maxX - 3, y: scanY))
                scr.stroke(sl, with: .color(primary), lineWidth: 1.5)
            } else if mode == .offline {
                if !isAndroid {
                    // iPhone screen: active blue Bluetooth standby badge (shows iPhone BT is ON)
                    let btPulse = 0.55 + 0.45 * sin(phase * .pi * 2.0)
                    let ringR = scrRect.width * 0.30
                    scr.fill(Path(ellipseIn: CGRect(x: scrRect.midX - ringR, y: scrRect.midY - ringR, width: ringR * 2, height: ringR * 2)),
                             with: .color(primary.opacity(0.16 + 0.10 * btPulse)))
                    scr.stroke(Path(ellipseIn: CGRect(x: scrRect.midX - ringR, y: scrRect.midY - ringR, width: ringR * 2, height: ringR * 2)),
                               with: .color(primary.opacity(0.45 + 0.30 * btPulse)), lineWidth: 1.1)
                    let s = scrRect.width * 0.115
                    var bt = Path()
                    bt.move(to: CGPoint(x: scrRect.midX - s * 0.72, y: scrRect.midY - s * 0.55))
                    bt.addLine(to: CGPoint(x: scrRect.midX + s * 0.72, y: scrRect.midY + s * 0.58))
                    bt.addLine(to: CGPoint(x: scrRect.midX, y: scrRect.midY + s * 1.28))
                    bt.addLine(to: CGPoint(x: scrRect.midX, y: scrRect.midY - s * 1.28))
                    bt.addLine(to: CGPoint(x: scrRect.midX + s * 0.72, y: scrRect.midY - s * 0.58))
                    bt.addLine(to: CGPoint(x: scrRect.midX - s * 0.72, y: scrRect.midY + s * 0.55))
                    scr.stroke(bt, with: .color(primary.opacity(0.95)), style: StrokeStyle(lineWidth: 1.35, lineCap: .round, lineJoin: .round))
                } else {
                    // Android screen: dormant/unlinked hollow dashed emblem
                    let sleepClr = Color(red: 148 / 255, green: 163 / 255, blue: 184 / 255)
                    let ringR = scrRect.width * 0.24
                    scr.stroke(Path(ellipseIn: CGRect(x: scrRect.midX - ringR, y: scrRect.midY - ringR - 2, width: ringR * 2, height: ringR * 2)),
                               with: .color(sleepClr.opacity(0.36)),
                               style: StrokeStyle(lineWidth: 1.1, dash: [2.5, 2.5]))
                    let w2 = scrRect.width * 0.36
                    scr.fill(Path(roundedRect: CGRect(x: scrRect.midX - w2 / 2, y: scrRect.midY + ringR + 3, width: w2, height: 2.4), cornerRadius: 1.2),
                             with: .color(sleepClr.opacity(0.24)))
                }
            } else {
                // Bluetooth Off: subtle crimson BT-off emblem on iPhone, dim bars on Android
                let standbyClr = Color(red: 148 / 255, green: 163 / 255, blue: 184 / 255)
                if !isAndroid {
                    let ringR = scrRect.width * 0.28
                    scr.fill(Path(ellipseIn: CGRect(x: scrRect.midX - ringR, y: scrRect.midY - ringR, width: ringR * 2, height: ringR * 2)),
                             with: .color(primary.opacity(0.18)))
                    var slash = Path()
                    slash.move(to: CGPoint(x: scrRect.midX - ringR * 0.52, y: scrRect.midY - ringR * 0.52))
                    slash.addLine(to: CGPoint(x: scrRect.midX + ringR * 0.52, y: scrRect.midY + ringR * 0.52))
                    slash.move(to: CGPoint(x: scrRect.midX + ringR * 0.52, y: scrRect.midY - ringR * 0.52))
                    slash.addLine(to: CGPoint(x: scrRect.midX - ringR * 0.52, y: scrRect.midY + ringR * 0.52))
                    scr.stroke(slash, with: .color(primary.opacity(0.85)), style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                } else {
                    let w1 = scrRect.width * 0.54
                    let w2 = scrRect.width * 0.36
                    scr.fill(Path(roundedRect: CGRect(x: scrRect.midX - w1 / 2, y: scrRect.midY - 5, width: w1, height: 2.8), cornerRadius: 1.4), with: .color(standbyClr.opacity(0.32)))
                    scr.fill(Path(roundedRect: CGRect(x: scrRect.midX - w2 / 2, y: scrRect.midY + 2, width: w2, height: 2.8), cornerRadius: 1.4), with: .color(standbyClr.opacity(0.22)))
                }
            }

            // Top bezel signature: punch-hole for Android, Dynamic Island (with active glow!) for iPhone
            if isAndroid {
                let camR = pw * 0.048
                scr.fill(Path(ellipseIn: CGRect(x: scrRect.midX - camR, y: scrRect.minY + 3.2, width: camR * 2, height: camR * 2)),
                         with: .color(Color(red: 15 / 255, green: 23 / 255, blue: 42 / 255)))
                scr.fill(Path(ellipseIn: CGRect(x: scrRect.midX - camR * 0.45, y: scrRect.minY + 3.2 + camR * 0.55, width: camR * 0.9, height: camR * 0.9)),
                         with: .color(Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255).opacity(0.55)))
            } else {
                let diW = scrRect.width * 0.36
                let diH = max(3.6, scrRect.height * 0.055)
                let diRect = CGRect(x: scrRect.midX - diW / 2, y: scrRect.minY + 3.2, width: diW, height: diH)
                scr.fill(Path(roundedRect: diRect, cornerRadius: diH / 2), with: .color(.black))
                if mode == .connected || mode == .connecting || mode == .offline {
                    let dotR = diH * 0.28
                    let dotA = 0.55 + 0.45 * sin(phase * .pi * (mode == .offline ? 2.0 : 4.0))
                    scr.fill(Path(ellipseIn: CGRect(x: diRect.maxX - diH * 0.5 - dotR, y: diRect.midY - dotR, width: dotR * 2, height: dotR * 2)),
                             with: .color(primary.opacity(dotA)))
                }
            }

            // Bottom gesture pill
            let hbW = scrRect.width * 0.38
            scr.fill(Path(roundedRect: CGRect(x: scrRect.midX - hbW / 2, y: scrRect.maxY - 5, width: hbW, height: 1.8), cornerRadius: 0.9),
                     with: .color(Color.white.opacity(0.32)))
        }
    }

    private func drawDeviceCaption(ctx: inout GraphicsContext, text: String, cx: CGFloat, y: CGFloat, accent: Color, active: Bool) {
        let textColor = darkMode
            ? Color(red: 226 / 255, green: 232 / 255, blue: 240 / 255)
            : Color(red: 51 / 255, green: 65 / 255, blue: 85 / 255)
        let font: Font = isPersian
            ? .custom("Vazirmatn-Bold", size: 11.5)
            : .system(size: 11, weight: .bold)
        let resolved = ctx.resolve(Text(text).font(font).foregroundColor(textColor))
        let sz = resolved.measure(in: CGSize(width: 120, height: 24))
        let offsetX: CGFloat = active ? (isPersian ? -4 : 4) : 0
        ctx.draw(resolved, at: CGPoint(x: cx + offsetX, y: y), anchor: .center)
        if active {
            let dotX = isPersian ? (cx + offsetX + sz.width / 2 + 5.5) : (cx + offsetX - sz.width / 2 - 5.5)
            ctx.fill(Path(ellipseIn: CGRect(x: dotX - 2.4, y: y - 2.4, width: 4.8, height: 4.8)), with: .color(accent))
        }
    }
}

extension View {
    func bridgeCard(selected: Bool = false) -> some View {
        self.padding(14)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24))
            .overlay {
                RoundedRectangle(cornerRadius: 24)
                    .strokeBorder(selected ? Color.blue.opacity(0.4) : Color.primary.opacity(0.06),
                        lineWidth: selected ? 2 : 1)
                    .allowsHitTesting(false)
            }
    }
}
