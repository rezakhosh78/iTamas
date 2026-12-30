import ActivityKit
import AppIntents
import SwiftUI
import WidgetKit

@main
struct iTamasLiveActivityBundle: WidgetBundle {
    @WidgetBundleBuilder
    var body: some Widget {
        iTamasLiveActivityWidget()
        iTamasDeviceWidget()
        if #available(iOS 18.0, *) {
            iTamasAirplaneModeControl()
            iTamasMobileDataControl()
            iTamasDataSIMControl()
            iTamasHotspotControl()
        }
    }
}

/// Standby remains minimal, expand and lock screen to render network details and call actions.
struct iTamasLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: iTamasCallActivityAttributes.self) { context in
            let state = context.state.liveActivityDisplayState(isStale: context.isStale)
            lockScreenView(state)
                .foregroundStyle(.primary)
                .activityBackgroundTint(.clear)
        } dynamicIsland: { context in
            let state = context.state.liveActivityDisplayState(isStale: context.isStale)
            return DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    if usesAgentList(state) {
                        HStack(spacing: 5) {
                            Text(state.agentDeviceName ?? "Android")
                                .font(.caption.weight(.semibold)).foregroundStyle(.white).lineLimit(1)
                            if state.phase != .offline && state.bluetoothOnline == true {
                                BluetoothIcon(color: .blue)
                            }
                        }
                    } else {
                        islandIdentity(for: state)
                    }
                }
                DynamicIslandExpandedRegion(.center) {
                    if usesAgentList(state) {
                        EmptyView()
                    } else {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(idleTitle(state))
                                .font(.headline)
                                .lineLimit(1)
                            if state.phase == .standby && state.bluetoothOnline == true {
                                Text("Bluetooth")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.blue)
                                    .lineLimit(1)
                            } else {
                                Text(activityStatusLine(state, compactBluetooth: true))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(state.phase == .offline ? Color.orange : tint(for: state.phase))
                                    .lineLimit(state.phase == .offline ? 2 : 1)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    if usesAgentList(state) {
                        HStack(spacing: 6) {
                            if state.phase != .offline && state.bluetoothOnline == true {
                                HStack(spacing: 3) {
                                    bluetoothBars(level: state.bluetoothSignalLevel ?? (state.bluetoothOnline == true ? 1 : 0), compact: true)
                                    if let rssi = state.bluetoothRSSI {
                                        Text("\(rssi) dBm")
                                            .font(.system(size: 10, weight: .semibold))
                                            .monospacedDigit()
                                            .foregroundStyle(.blue)
                                            .lineLimit(1)
                                            .minimumScaleFactor(0.8)
                                            .environment(\.layoutDirection, .leftToRight)
                                    }
                                }
                            }
                            androidBattery(state)
                        }
                    } else {
                        expandedTrailingView(state)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    if usesAgentList(state) {
                        VStack(alignment: .leading, spacing: 5) {
                            if state.phase == .offline {
                                Text(disconnectedAlertLine(state))
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.orange)
                                    .lineLimit(2)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            } else {
                                cellularDetails(state, compact: true)
                            }
                        }
                    } else {
                        expandedBottomView(state)
                    }
                }
            } compactLeading: {
                compactSignalView(state)
            } compactTrailing: {
                if hasCompactAlert(state) {
                    compactAlertView(state)
                } else {
                    EmptyView()
                }
            } minimal: {
                minimalSignalView(state)
            }
            .contentMargins(.horizontal, 0, for: .minimal)
            .widgetURL(iTamasWidgetDestination.status.url())
            .keylineTint(LiveActivityConnectionMark.resolve(state).color)
        }
    }

    @ViewBuilder
    private func islandIdentity(
        for state: iTamasCallActivityAttributes.ContentState
    ) -> some View {
        if state.phase == .standby || state.phase == .cloudStandby {
            statusMark(for: state, size: 32)
        } else if state.phase == .incoming || state.phase == .active || state.phase == .held {
            callerMark(size: 32)
        } else {
            statusMark(for: state, size: 32)
        }
    }

    @ViewBuilder
    private func compactStatusView(_ state: iTamasCallActivityAttributes.ContentState) -> some View {
        if let missed = state.missedCallCount, missed > 0 {
            Label(missed > 99 ? "99+" : String(missed), systemImage: "phone.down.fill")
                .font(.system(size: 10, weight: .bold)).foregroundStyle(.red)
        } else if state.latestSMSName != nil || state.lastEvent == .sms {
            Image(systemName: "message.fill").foregroundStyle(.green)
        } else if state.phase == .offline {
            BluetoothSlashedIcon()
        } else {
            compactTrailingView(state)
        }
    }

    @ViewBuilder
    private func expandedTrailingView(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> some View {
        switch state.phase {
        case .standby:
            agentSwitchControl(state)
        case .cloudStandby:
            agentSwitchControl(state)
        case .active, .incoming, .held:
            EmptyView()
        case .offline:
            Text(isPersian(state)
                 ? "آیفون به گوشی اندروید متصل نیست"
                 : "iPhone is not connected to Android phone")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.8)
        }
    }

    @ViewBuilder
    private func lockScreenView(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> some View {
        if usesAgentList(state) {
            agentListLockScreen(state)
        } else {
            callLockScreenView(state)
        }
    }

    private func callLockScreenView(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> some View {
        let callPhase = state.phase == .incoming || state.phase == .active || state.phase == .held
        return VStack(spacing: callPhase ? 10 : 12) {
            HStack(spacing: 10) {
                if state.phase == .standby || state.phase == .cloudStandby {
                    statusMark(for: state, size: 44)
                } else if state.phase == .incoming || state.phase == .active || state.phase == .held {
                    callerMark(size: 44)
                } else {
                    statusMark(for: state, size: 44)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text(idleTitle(state))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                    if state.phase == .standby {
                        HStack(spacing: 5) {
                            Circle().fill(Color.green).frame(width: 7, height: 7)
                            Text(connectionStatusLine(state) ?? PresentationLocalizer.t("Agent on line"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.green)
                        }
                        Text(standbyNetworkLine(state))
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(1)
                    } else if state.phase == .cloudStandby {
                        HStack(spacing: 5) {
                            Circle().fill(Color.cyan).frame(width: 7, height: 7)
                            Text(PresentationLocalizer.t("Remote Online"))
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.cyan)
                        }
                        Text(standbyNetworkLine(state))
                            .font(.caption2)
                            .foregroundStyle(.white.opacity(0.62))
                            .lineLimit(1)
                    } else {
                        Text(activityStatusLine(state))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(tint(for: state.phase))
                    }
                }
                Spacer(minLength: 6)
                lockScreenMetric(state)
                    .layoutPriority(1)
                    .fixedSize(horizontal: true, vertical: false)
            }

            // Call phases already use the height for the action row; repeating the
            // agent summary here pushed the lock-screen card past its system bounds.
            if hasAgentMetadata(state), !callPhase {
                agentSummaryRow(state)
            }


        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(LockScreenLiveActivityGlass(cornerRadius: 25))
    }

    private func usesAgentList(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> Bool {
        switch state.phase {
        case .standby, .cloudStandby, .offline: return true
        case .incoming, .active, .held: return false
        }
    }

    private var agentListBrandMark: some View {
        Text("iTamas")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(.white)
            .lineLimit(1)
            .minimumScaleFactor(0.7)
            .allowsTightening(true)
    }

    private func agentListCount(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> some View {
        let count = agentCount(state)
        let pages = LiveActivityAgentPaging.pageCount(for: count)
        return HStack(spacing: 4) {
            if #available(iOS 17.0, *), pages > 1 {
                Button(intent: SwitchiTamasAgentIntent()) {
                    Image(systemName: "arrow.triangle.2.circlepath")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.white.opacity(0.70))
                        .frame(width: 18, height: 18)
                        .background(Color.white.opacity(0.10), in: Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(PresentationLocalizer.t("Switch to next page Android Agent"))
            }
        }
    }

    private func agentListFooter(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> String? {
        let count = agentCount(state)
        let pages = LiveActivityAgentPaging.pageCount(for: count)
        if pages > 1 {
            let page = LiveActivityAgentPaging.pageIndex(state.agentPage, for: count)
            return PresentationLocalizer.t("The First  \(page + 1)/\(pages) Page · Top right turn page")
        }
        return count > 1 ? PresentationLocalizer.t("Tap the device to switch next dial") : nil
    }

    private func agentCount(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> Int {
        max(displayAgents(state).count,
            state.pairedAgentCount ?? 0,
            state.agents?.count ?? 0)
    }

    private func displayAgents(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> [iTamasCallActivityAttributes.ContentState.AgentSummary] {
        if let values = state.agents, !values.isEmpty {
            // AppModel has been ordered by ”Top Fix + User Sort”; up to 3 units per page.
            return LiveActivityAgentPaging.slice(values, requestedPage: state.agentPage)
        }
        guard let name = nonEmpty(state.agentDeviceName) else {
            return [.init(
                id: "current",
                name: PresentationLocalizer.t("Android Agent"),
                phoneNumber: nil,
                agentKind: state.agentKind,
                vowlanOnline: state.vowlanOnline == true,
                bluetoothOnline: state.bluetoothOnline == true,
                cloudOnline: state.cloudOnline == true,
                isCurrent: true
            )]
        }
        return [.init(
            id: "current",
            name: name,
            phoneNumber: state.agentPhoneNumber,
            agentKind: state.agentKind,
            vowlanOnline: state.vowlanOnline == true,
            bluetoothOnline: state.bluetoothOnline == true,
            cloudOnline: state.cloudOnline == true,
            isCurrent: true
        )]
    }

    private func agentListLockScreen(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Label(state.agentDeviceName ?? "Android", systemImage: "antenna.radiowaves.left.and.right")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                    .minimumScaleFactor(0.85)
                Spacer(minLength: 6)
                if state.phase == .offline {
                    BluetoothSlashedIcon()
                } else if state.bluetoothOnline == true {
                    HStack(spacing: 4) {
                        BluetoothIcon(color: .blue)
                        bluetoothBars(level: state.bluetoothSignalLevel ?? (state.bluetoothOnline == true ? 1 : 0), compact: false)
                        if let rssi = state.bluetoothRSSI {
                            Text("\(rssi) dBm")
                                .font(.caption2.weight(.semibold))
                                .monospacedDigit()
                                .foregroundStyle(.blue)
                                .lineLimit(1)
                                .environment(\.layoutDirection, .leftToRight)
                        }
                    }
                }
                androidBattery(state)
            }
            if state.phase == .offline {
                Text(disconnectedAlertLine(state))
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                cellularDetails(state)
            }
        }
        .padding(16)
        .modifier(LockScreenLiveActivityGlass(cornerRadius: 25))
    }

    private func androidBattery(_ state: iTamasCallActivityAttributes.ContentState) -> some View {
        HStack(spacing: 5) {
            Image(systemName: batterySymbol(state.agentBatteryPercent, charging: state.agentBatteryCharging == true))
                .foregroundStyle(state.agentBatteryCharging == true ? Color.green : .primary)
            if let percent = state.agentBatteryPercent { Text("\(percent)%") }
        }
        .font(.subheadline.weight(.semibold))
        .foregroundStyle(state.agentBatteryCharging == true ? Color.green : .primary)
    }

    private func cellularDetails(_ state: iTamasCallActivityAttributes.ContentState, compact: Bool = false) -> some View {
        HStack(spacing: compact ? 6 : 14) {
            ForEach(Array((state.cellularSIMs ?? []).prefix(2).enumerated()), id: \.offset) { index, sim in
                let displayLevel = state.phase == .offline ? 0 : sim.level
                HStack(spacing: compact ? 4 : 6) {
                    cellularBars(displayLevel, color: cellularSignalColor(displayLevel), stacked: false, compact: compact)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(sim.name)
                            .font(compact ? .system(size: 9, weight: .medium) : .subheadline.weight(.medium))
                            .lineLimit(1)
                        Text([sim.mode.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : sim.mode.replacingOccurrences(of: "4G", with: "LTE"), sim.dbm.map { "\($0) dBm" }].compactMap { $0 }.joined(separator: " · "))
                            .font(.system(size: compact ? 7 : 11)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func cellularBars(_ strength: Int?, color: Color, stacked: Bool, compact: Bool = false) -> some View {
        let spacing: CGFloat = (stacked || compact) ? 1.5 : 2
        let width: CGFloat = (stacked || compact) ? 3 : 5
        let baseHeight = stacked ? 4 : (compact ? 3 : 5)
        let step = stacked ? 3 : (compact ? 2 : 4)
        let rowHeight: CGFloat = stacked ? 13 : (compact ? 10 : 18)
        let level = strength ?? 0

        return HStack(alignment: .bottom, spacing: spacing) {
            ForEach(0..<4, id: \.self) { index in
                let height = CGFloat(baseHeight + index * step)
                let fillColor = (level > 0 && index < level) ? color : Color.white.opacity(0.22)
                RoundedRectangle(cornerRadius: 1.5)
                    .fill(fillColor)
                    .frame(width: width, height: height)
            }
        }
        .frame(height: rowHeight)
    }

    @ViewBuilder
    private func bridgeAttentionSummary(_ state: iTamasCallActivityAttributes.ContentState) -> some View {
        let sender = nonEmpty(state.latestSMSName)
        let missedNames = (state.missedCallNames ?? []).filter { !$0.isEmpty }
        if sender != nil || (state.missedCallCount ?? 0) > 0 {
            VStack(alignment: .leading, spacing: 3) {
                if let sender {
                    HStack(spacing: 4) {
                        Image(systemName: "message.fill").foregroundStyle(.green)
                        Text(sender).fontWeight(.semibold).lineLimit(1)
                    }
                }
                if let count = state.missedCallCount, count > 0 {
                    HStack(spacing: 4) {
                        Image(systemName: "phone.down.fill").foregroundStyle(.red)
                        Text(PresentationLocalizer.t("Missed calls") + " · \(count)").fontWeight(.semibold)
                        if !missedNames.isEmpty {
                            Text("· " + missedNames.joined(separator: ", "))
                                .foregroundStyle(.white.opacity(0.76)).lineLimit(1)
                        }
                    }
                }
            }
            .font(.system(size: 9, weight: .medium))
            .foregroundStyle(.white)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 3)
        }
    }

    private func cellularSignalColor(_ strength: Int?) -> Color {
        switch strength ?? 0 {
        case ...0: return .gray
        case 1: return .red
        case 2: return .orange
        default: return .white
        }
    }

    private func expandedAgentList(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> some View {
        let agents = displayAgents(state)
        return VStack(spacing: 1) {
            ForEach(Array(agents.enumerated()), id: \.offset) { index, agent in
                if index > 0 {
                    Rectangle()
                        .fill(Color.white.opacity(0.07))
                        .frame(height: 0.5)
                        .padding(.leading, 34)
                }
                agentRow(agent, compact: true)
            }
            if let footer = agentListFooter(state) {
                Text(footer)
                    .font(.system(size: 8.5, weight: .medium))
                    .foregroundStyle(.white.opacity(0.48))
                    .lineLimit(1)
                    .minimumScaleFactor(0.75)
                    .allowsTightening(true)
                    .frame(maxWidth: .infinity)
                    .padding(.top, 2)
            }
        }
        .padding(.horizontal, 4)
    }

    @ViewBuilder
    private func agentRow(
        _ agent: iTamasCallActivityAttributes.ContentState.AgentSummary,
        compact: Bool
    ) -> some View {
        if #available(iOS 17.0, *) {
            Button(intent: SelectiTamasAgentIntent(agentID: agent.id)) {
                agentRowContent(agent, compact: compact)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(PresentationLocalizer.t("\(agent.name), \(agent.isCurrent ? "Current device" : "Switch to this device")"))
        } else {
            agentRowContent(agent, compact: compact)
        }
    }

    private func agentRowContent(
        _ agent: iTamasCallActivityAttributes.ContentState.AgentSummary,
        compact: Bool
    ) -> some View {
        let color = agent.isCurrent ? Color.green : transportColor(agent.transport)
        return HStack(spacing: compact ? 6 : 8) {
            Image(systemName: "iphone")
                .font(.system(size: compact ? 11 : 13, weight: .medium))
                .foregroundStyle(color)
                .frame(width: compact ? 24 : 30, height: compact ? 24 : 30)

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 5) {
                    Text(agent.name)
                        .font(.system(size: compact ? 11 : 12.5, weight: .semibold))
                        .foregroundStyle(.white)
                        .lineLimit(1)
                        .minimumScaleFactor(0.72)
                        .layoutPriority(1)
                    if agent.isCurrent {
                        Text(PresentationLocalizer.t("Current"))
                            .font(.system(size: 8, weight: .bold))
                            .foregroundStyle(.green)
                            .padding(.horizontal, 4)
                            .padding(.vertical, 1)
                            .background(Color.green.opacity(0.16), in: Capsule())
                            .fixedSize()
                    }
                }
                HStack(spacing: 4) {
                    Image(systemName: batterySymbol(agent.batteryPercent, charging: agent.batteryCharging == true))
                        .font(.system(size: compact ? 8 : 9, weight: .medium))
                        .foregroundStyle(agent.batteryCharging == true ? Color.green : .white.opacity(0.62))
                    Text(agent.batteryPercent.map { "\($0)%" } ?? "—")
                        .font(.system(size: compact ? 8.5 : 9.5, weight: .medium).monospacedDigit())
                    if agent.bluetoothOnline {
                        bluetoothBars(level: agent.bluetoothSignalLevel ?? (agent.bluetoothOnline ? 1 : 0), compact: compact)
                    }
                }
                .foregroundStyle(.white.opacity(0.62))
                .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            agentTransportPill(agent, compact: compact)
                .fixedSize(horizontal: true, vertical: false)
        }
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background {
            if agent.isCurrent {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color.green.opacity(0.12))
            }
        }
        .overlay {
            if agent.isCurrent {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(Color.green.opacity(0.22), lineWidth: 0.7)
            }
        }
        .contentShape(Rectangle())
    }

    private func agentTransportPill(
        _ agent: iTamasCallActivityAttributes.ContentState.AgentSummary,
        compact: Bool
    ) -> some View {
        let transport = agent.transport
        let mark = LiveActivityConnectionMark.resolve(agent)
        let color = mark.color
        let title = mark.title
        return HStack(spacing: compact ? 3 : 4) {
            LiveActivityConnectionIcon(mark: mark, size: compact ? 9 : 10)
            Text(title)
                .font(.system(size: compact ? 8.5 : 10, weight: .semibold))
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, compact ? 6 : 8)
        .padding(.vertical, compact ? 2 : 4)
        .background(color.opacity(transferBackgroundOpacity(transport)), in: Capsule())
        .overlay(Capsule().strokeBorder(color.opacity(0.22), lineWidth: 0.5))
    }

    private func transferBackgroundOpacity(
        _ transport: iTamasCallActivityAttributes.ContentState.Transport?
    ) -> Double {
        transport == .cloud || transport == nil ? 0.10 : 0.15
    }

    private func transportColor(
        _ transport: iTamasCallActivityAttributes.ContentState.Transport?
    ) -> Color {
        switch transport {
        case .vowlan: return .green
        case .bluetooth: return Color(red: 0.30, green: 0.66, blue: 1.0)
        case .cloud: return .white.opacity(0.70)
        case nil: return .white.opacity(0.45)
        }
    }

    private func displayAgentNumber(_ raw: String?) -> String {
        LiveActivityNumberFormatter.display(raw)
    }

    private func batterySymbol(_ percent: Int?, charging: Bool = false) -> String {
        if charging { return "battery.100percent.bolt" }
        guard let percent else { return "battery.0percent" }
        switch percent {
        case 90...: return "battery.100percent"
        case 60..<90: return "battery.75percent"
        case 35..<60: return "battery.50percent"
        case 15..<35: return "battery.25percent"
        default: return "battery.0percent"
        }
    }

    private func bluetoothBars(level: Int, compact: Bool) -> some View {
        HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(0..<4, id: \.self) { index in
                Capsule()
                    .fill(index < min(4, max(0, level)) ? Color.white : Color.white.opacity(0.25))
                    .frame(width: compact ? 2 : 2.5, height: CGFloat(3 + index * 2))
            }
        }
        .frame(height: 10, alignment: .bottom)
        .accessibilityLabel(PresentationLocalizer.t("Bluetooth signal strength"))
    }

    @ViewBuilder
    private func lockScreenMetric(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> some View {
        if state.phase == .standby {
            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 5) {
                    if state.bluetoothOnline == true {
                        BluetoothIcon(color: .blue)
                        bluetoothBars(level: state.bluetoothSignalLevel ?? (state.bluetoothOnline == true ? 1 : 0), compact: false)
                    }
                    signalBars(state: state)
                }
                if let signal = state.signalDBM {
                    Text(PresentationLocalizer.t("\(signal) dBm"))
                        .font(.caption2.monospacedDigit())
                        .foregroundStyle(.white.opacity(0.62))
                }
            }
        } else if state.phase == .cloudStandby {
            VStack(alignment: .trailing, spacing: 2) {
                HStack(spacing: 5) {
                    Image(systemName: "globe")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.cyan)
                    signalBars(state: state)
                }
            }
        } else if state.phase == .offline {
            Text(isPersian(state) ? "آفلاین" : "Offline")
                .font(.headline)
                .foregroundStyle(.white.opacity(0.55))
        }
    }

    @ViewBuilder
    private func expandedBottomView(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> some View {
        switch state.phase {
        case .standby:
            expandedAgentDetail(state)
        case .cloudStandby:
            expandedAgentDetail(state)
        case .offline:
            expandedAgentDetail(state)
        case .incoming, .active, .held:
            EmptyView()
        }
    }

    /// The device name and connection status of the unfolded state are presented at the top; only one line of supplementary information is retained at the bottom,
    /// Avoid repeating the card and cutting the last line in the system-restricted Spirit Island height.
    private func expandedAgentDetail(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> some View {
        HStack(spacing: 6) {
            Image(systemName: batterySymbol(state.agentBatteryPercent, charging: state.agentBatteryCharging == true))
                .font(.caption2.weight(.semibold))
                .foregroundStyle(state.agentBatteryCharging == true ? Color.green : .white.opacity(0.82))
            Text(state.agentBatteryPercent.map { "\($0)%" } ?? "—")
                .font(.caption2.monospacedDigit())
                .lineLimit(1)
            Spacer(minLength: 3)
            if state.bluetoothOnline == true {
                Image(systemName: "bluetooth").font(.caption2.weight(.semibold))
                bluetoothBars(level: state.bluetoothSignalLevel ?? (state.bluetoothOnline == true ? 1 : 0), compact: false)
            }
        }
        .font(.caption2.weight(.medium))
        .foregroundStyle(.white.opacity(0.82))
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .modifier(ProgressiveIslandGlassSurface())
    }

    @ViewBuilder
    private func agentSwitchControl(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> some View {
        if #available(iOS 17.0, *), (state.pairedAgentCount ?? 0) > 1 {
            Button(intent: SwitchiTamasAgentIntent()) {
                Image(systemName: "arrow.triangle.2.circlepath")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(tint(for: state.phase))
                    .frame(width: 30, height: 30)
                    .background(Color.white.opacity(0.10), in: Circle())
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(PresentationLocalizer.t("Switch to the Android Agent"))
        } else {
            pairedAgentCountView(state)
        }
    }

    private func pairedAgentCountView(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> some View {
        Group {
            if let count = state.pairedAgentCount, count > 1 {
                Text(PresentationLocalizer.t("\(count) The Desk"))
            } else {
                Image(systemName: state.phase == .cloudStandby ? "icloud.fill" : "smartphone")
            }
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(tint(for: state.phase))
    }

    private func agentSummaryRow(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> some View {
        HStack(alignment: .center, spacing: 10) {
            Image(systemName: "smartphone")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.green)
                .frame(width: 26, height: 26)
                .background(Color.green.opacity(0.16), in: Circle())

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(nonEmpty(state.agentDeviceName) ?? PresentationLocalizer.t("Android Agent"))
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(1)
                        .minimumScaleFactor(0.8)
                        .layoutPriority(1)
                    Spacer(minLength: 6)
                    if #available(iOS 17.0, *), (state.pairedAgentCount ?? 0) > 1 {
                        Button(intent: SwitchiTamasAgentIntent()) {
                            HStack(spacing: 3) {
                                Image(systemName: "arrow.triangle.2.circlepath")
                                Text(PresentationLocalizer.t("Switch"))
                            }
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(.white.opacity(0.85))
                            .fixedSize(horizontal: true, vertical: false)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 5)
                            .background(Color.white.opacity(0.10), in: Capsule())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(PresentationLocalizer.t("Switch to the Android Agent"))
                    }
                }
                Text(agentDetailLine(state))
                    .font(.caption2)
                    .foregroundStyle(.white.opacity(0.62))
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.10), lineWidth: 0.5)
        }
    }

    @ViewBuilder
    private func compactTrailingView(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> some View {
        let levels = Array((state.cellularSIMs ?? []).prefix(2).map { $0.level })
        let primaryLevel = state.phase == .offline ? 0 : min(4, max(0, levels.first.flatMap { $0 } ?? 0))
        let isDual = levels.count >= 2
        let barHeights: [CGFloat] = isDual ? [4.2, 6.2, 8.4, 10.6] : [4.4, 6.8, 9.4, 12.0]
        VStack(alignment: .center, spacing: 2.0) {
            HStack(alignment: .bottom, spacing: 2.0) {
                ForEach(0..<4, id: \.self) { index in
                    RoundedRectangle(cornerRadius: 1.2, style: .continuous)
                        .fill(Color.white.opacity(index < primaryLevel ? 1.0 : 0.30))
                        .frame(width: 2.8, height: barHeights[index])
                }
            }
            if isDual {
                let secondaryLevel = state.phase == .offline ? 0 : min(4, max(0, levels[1] ?? 0))
                HStack(spacing: 2.0) {
                    ForEach(0..<4, id: \.self) { index in
                        Circle()
                            .fill(Color.white.opacity(index < secondaryLevel ? 1.0 : 0.30))
                            .frame(width: 2.8, height: 2.8)
                    }
                }
            }
        }
        .frame(width: 18, height: isDual ? 15.5 : 13, alignment: .center)
        .padding(.trailing, 2)
        .fixedSize()
        .environment(\.layoutDirection, .leftToRight)
    }

    private func islandLevels(_ state: iTamasCallActivityAttributes.ContentState) -> (top: Int, bottom: Int?) {
        let sims = state.cellularSIMs ?? []
        let levels = state.cellLevels ?? []
        func level(_ index: Int) -> Int {
            guard state.phase != .offline else { return 0 }
            let sim: Int? = sims.indices.contains(index) ? sims[index].level : nil
            let fallback: Int = levels.indices.contains(index) ? levels[index] : 0
            return min(4, max(0, sim ?? fallback))
        }
        let dual = sims.count >= 2 || levels.count >= 2
        return (level(0), dual ? level(1) : nil)
    }

    private func resolvedSignalAssetName(_ state: iTamasCallActivityAttributes.ContentState) -> String {
        let levels = islandLevels(state)
        if let bottom = levels.bottom {
            return "signal_dual_top-\(levels.top)_bottom-\(bottom)"
        }
        return "signal_single_\(levels.top)"
    }

    private func hasCompactAlert(_ state: iTamasCallActivityAttributes.ContentState) -> Bool {
        let hasSMS = state.latestSMSName != nil || state.lastEvent == .sms
        let hasMissedCall = (state.missedCallCount ?? 0) > 0
        return hasSMS || hasMissedCall
    }

    @ViewBuilder
    private func compactAlertView(_ state: iTamasCallActivityAttributes.ContentState) -> some View {
        let hasSMS = state.latestSMSName != nil || state.lastEvent == .sms
        let hasMissedCall = (state.missedCallCount ?? 0) > 0
        let bothActive = hasSMS && hasMissedCall
        let iconSize: CGFloat = bothActive ? 10.5 : 11.5
        HStack(spacing: bothActive ? 2 : 0) {
            if hasSMS {
                Image(systemName: "message.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(width: iconSize, height: iconSize)
                    .foregroundStyle(.green)
            }
            if hasMissedCall {
                Image(systemName: "phone.down.fill")
                    .resizable()
                    .scaledToFit()
                    .frame(width: iconSize, height: iconSize)
                    .foregroundStyle(.red)
            }
        }
        .padding(.leading, 6)
        .padding(.trailing, 3)
        .frame(minWidth: 18, maxWidth: bothActive ? 32 : 22, minHeight: 15, maxHeight: 15, alignment: .trailing)
        .clipped()
        .environment(\.layoutDirection, .leftToRight)
    }

    @ViewBuilder
    private func compactSignalView(_ state: iTamasCallActivityAttributes.ContentState) -> some View {
        let assetName = resolvedSignalAssetName(state)
        Image(assetName)
            .interpolation(.high)
            .resizable()
            .scaledToFit()
            .frame(width: 18, height: 15)
            .fixedSize()
            .opacity(state.phase == .offline ? 0.55 : 1.0)
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityLabel(PresentationLocalizer.t(state.phase == .offline ? "Offline" : "Cellular signal"))
    }

    // The detached island has a circular mask. Keep all four columns inside
    // its safe area, including the dim bars and the second SIM's dot row.
    private func minimalSignalView(_ state: iTamasCallActivityAttributes.ContentState) -> some View {
        let levels = islandLevels(state)
        let dual = levels.bottom != nil
        let strength = state.phase == .offline ? 0.42 : 1.0
        return HStack(alignment: .bottom, spacing: 1.5) {
            ForEach(0..<4, id: \.self) { index in
                VStack(spacing: 1.5) {
                    RoundedRectangle(cornerRadius: 0.85, style: .continuous)
                        .fill(Color.white.opacity(index < levels.top ? strength : 0.32))
                        .frame(width: 3, height: CGFloat((dual ? 3 : 4) + 2 * index))
                    if let bottom = levels.bottom {
                        Circle()
                            .fill(Color.white.opacity(index < bottom ? strength : 0.32))
                            .frame(width: 3, height: 3)
                    }
                }
            }
        }
        .fixedSize()
        .frame(width: 18, height: 16, alignment: .center)
        .environment(\.layoutDirection, .leftToRight)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(PresentationLocalizer.t(state.phase == .offline ? "Offline" : "Cellular signal"))
    }

    private func bridgeEventStrip(_ state: iTamasCallActivityAttributes.ContentState) -> some View {
        let title: String
        let symbol: String
        switch state.lastEvent {
        case .sms: title = "Latest incoming SMS"; symbol = "message.fill"
        case .missedCall: title = "Missed calls"; symbol = "phone.down.fill"
        case nil: title = "Connection status"; symbol = "waveform.path"
        }
        return HStack(spacing: 6) {
            Label(PresentationLocalizer.t(title), systemImage: symbol)
                .lineLimit(1)
            Spacer(minLength: 4)
            if let count = state.missedCallCount, count > 0 {
                Text(PresentationLocalizer.t("Missed calls") + " · " + count.formatted())
                    .fontWeight(.bold)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 3)
                    .foregroundStyle(Color(red: 1, green: 0.45, blue: 0.5))
                    .background(Color.red.opacity(0.14), in: Capsule())
            }
        }
        .font(.caption2)
        .foregroundStyle(.white.opacity(0.82))
        .padding(8)
        .background(Color.white.opacity(0.09), in: RoundedRectangle(cornerRadius: 11))
    }

    private func signalBars(state: iTamasCallActivityAttributes.ContentState) -> some View {
        let strength: Int
        if state.bluetoothOnline == true {
            strength = min(4, max(0, state.bluetoothSignalLevel ?? 1))
        } else {
            let measured = state.signalDBM ?? -120
            if measured >= -79 {
                strength = 4
            } else if measured >= -89 {
                strength = 3
            } else if measured >= -99 {
                strength = 2
            } else if measured >= -109 {
                strength = 1
            } else {
                strength = 0
            }
        }
        return HStack(alignment: .bottom, spacing: 2) {
            ForEach(0..<4, id: \.self) { index in
                Capsule()
                    .fill(index < strength ? Color.white : Color.white.opacity(0.2))
                    .frame(width: 3, height: CGFloat(4 + index * 3))
            }
        }
        .frame(height: 14)
        .accessibilityLabel(state.bluetoothOnline == true
            ? PresentationLocalizer.t("Bluetooth signal strength")
            : state.signalDBM.map { PresentationLocalizer.t("Signal  \($0) dBm") }
                ?? PresentationLocalizer.t("Signal unknown"))
    }

    private func nonEmpty(_ value: String?) -> String? {
        let trimmed = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return trimmed.isEmpty ? nil : trimmed
    }

    private func hasAgentMetadata(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> Bool {
        nonEmpty(state.agentDeviceName) != nil
            || nonEmpty(state.agentPhoneNumber) != nil
            || (state.pairedAgentCount ?? 0) > 0
    }

    private func agentDetailLine(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> String {
        var parts: [String] = []
        if let number = nonEmpty(state.agentPhoneNumber) {
            parts.append("SIM \(number)")
        }
        parts.append(agentKindTitle(state.agentKind))
        return parts.joined(separator: " · ")
    }

    private func agentKindTitle(_ kind: String?) -> String {
        switch kind {
        case "standalone": return PresentationLocalizer.t("Standalone")
        case "avf": return PresentationLocalizer.t("AVF Agent")
        default: return PresentationLocalizer.t("Android Agent")
        }
    }

    private func vowlanIsOnline(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> Bool {
        state.vowlanOnline == true || state.transport == .vowlan
    }

    private func cloudIsOnline(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> Bool {
        state.cloudOnline == true || state.transport == .cloud
    }

    private func bluetoothIsOnline(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> Bool {
        state.bluetoothOnline == true || state.transport == .bluetooth
    }

    private func connectionStatusLine(
        _ state: iTamasCallActivityAttributes.ContentState,
        compactBluetooth: Bool = false
    ) -> String? {
        var values: [String] = []
        if vowlanIsOnline(state) { values.append("VoWLAN Online") }
        if bluetoothIsOnline(state) { values.append(compactBluetooth ? "Online" : "Bluetooth Online") }
        if cloudIsOnline(state) { values.append("Cloud Online") }
        return values.isEmpty ? nil : values.joined(separator: " · ")
    }

    private func standbyNetworkLine(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> String {
        if let sims = state.cellularSIMs, !sims.isEmpty {
            let formatted = sims.prefix(2).compactMap { sim -> String? in
                let name = sim.name.trimmingCharacters(in: .whitespacesAndNewlines)
                let mode = sim.mode.replacingOccurrences(of: "4G", with: "LTE").trimmingCharacters(in: .whitespacesAndNewlines)
                if !name.isEmpty && !mode.isEmpty { return "\(name) \(mode)" }
                if !name.isEmpty { return name }
                if !mode.isEmpty { return mode }
                return nil
            }
            if !formatted.isEmpty {
                return formatted.joined(separator: " · ")
            }
        }
        var parts: [String] = []
        if let mode = state.networkMode?.replacingOccurrences(of: "4G", with: "LTE"), !mode.isEmpty { parts.append(mode) }
        if let band = state.radioBand, !band.isEmpty { parts.append(band) }
        return parts.isEmpty ? PresentationLocalizer.t("Reading the cellular network") : parts.joined(separator: " · ")
    }

    private func standbyCarrierName(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> String {
        nonEmpty(state.operatorName) ?? PresentationLocalizer.t("Cellular networks")
    }

    private func idleTitle(
        _ state: iTamasCallActivityAttributes.ContentState
    ) -> String {
        switch state.phase {
        case .standby:
            return nonEmpty(state.agentDeviceName) ?? standbyCarrierName(state)
        case .cloudStandby:
            return nonEmpty(state.agentDeviceName) ?? PresentationLocalizer.t("Cloud Online")
        case .incoming, .active, .held, .offline:
            return state.phase == .offline
                ? nonEmpty(state.agentDeviceName) ?? PresentationLocalizer.t("Android Agent")
                : state.displayName
        }
    }

    private func statusMark(
        for state: iTamasCallActivityAttributes.ContentState,
        size: CGFloat
    ) -> some View {
        let mark = LiveActivityConnectionMark.resolve(state)
        return LiveActivityConnectionIcon(mark: mark, size: size * 0.48)
            .frame(width: size, height: size)
            .background(mark.color.opacity(0.16), in: Circle())
    }

    private func callerMark(size: CGFloat) -> some View {
        Image(systemName: "person.fill")
            .font(.system(size: size * 0.42, weight: .semibold))
            .foregroundStyle(.white.opacity(0.9))
            .frame(width: size, height: size)
            .background(Color.white.opacity(0.18), in: Circle())
            .overlay(Circle().stroke(Color.white.opacity(0.12), lineWidth: 1))
            .accessibilityHidden(true)
    }

    private func activityStatusLine(
        _ state: iTamasCallActivityAttributes.ContentState,
        compactBluetooth: Bool = false
    ) -> String {
        switch state.phase {
        case .incoming, .active, .held:
            guard let transport = state.transport else { return state.phase.title }
            return PresentationLocalizer.t("\(state.phase.title) · \(transport.title)")
        case .standby:
            if let status = connectionStatusLine(state, compactBluetooth: compactBluetooth) { return status }
            if let transport = state.transport {
                return transport == .bluetooth && compactBluetooth
                    ? "Online"
                    : PresentationLocalizer.t("\(transport.title) Online")
            }
            return state.phase.title
        case .cloudStandby:
            return connectionStatusLine(state, compactBluetooth: compactBluetooth) ?? state.phase.title
        case .offline:
            return disconnectedAlertLine(state)
        }
    }

    private func isPersian(_ state: iTamasCallActivityAttributes.ContentState) -> Bool {
        (state.languageCode ?? PresentationLocalizer.selectedLanguage) == "fa"
    }

    private func disconnectedAlertLine(_ state: iTamasCallActivityAttributes.ContentState) -> String {
        isPersian(state)
            ? "ارتباط با اندروید قطع شده! مجدد وصل شوید!!"
            : "Disconnected from Android! Please reconnect!!"
    }

    private func tint(
        for phase: iTamasCallActivityAttributes.ContentState.Phase
    ) -> Color {
        switch phase {
        case .incoming, .active, .standby: return .green
        case .cloudStandby: return .cyan
        case .held: return .orange
        case .offline: return .secondary
        }
    }

}

private struct LiveActivityGlassButtonStyle: ViewModifier {
    let prominent: Bool
    let tint: Color

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOSApplicationExtension 26.0, *) {
            if prominent {
                content.buttonStyle(.glassProminent).tint(tint).buttonBorderShape(.circle)
            } else {
                content.buttonStyle(.glass).tint(tint).buttonBorderShape(.circle)
            }
        } else {
            content.buttonStyle(.borderedProminent).tint(tint)
        }
    }
}

/// The Spirit Island shell is drawn by the system and opaque; the gradient acts only on the native glass information strips within the island.
private struct ProgressiveIslandGlassSurface: ViewModifier {
    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOSApplicationExtension 26.0, *) {
            content.background {
                Color.clear
                    .glassEffect(.regular.tint(.white.opacity(0.12)),
                                 in: .rect(cornerRadius: 14))
                    .mask {
                        LinearGradient(
                            stops: [
                                .init(color: .clear, location: 0),
                                .init(color: .white.opacity(0.45), location: 0.42),
                                .init(color: .white, location: 1)
                            ],
                            startPoint: .top,
                            endPoint: .bottom
                        )
                    }
            }
            .overlay {
                RoundedRectangle(cornerRadius: 14, style: .continuous)
                    .strokeBorder(
                        LinearGradient(
                            colors: [.clear, .white.opacity(0.16)],
                            startPoint: .top,
                            endPoint: .bottom
                        ),
                        lineWidth: 0.5
                    )
            }
        } else {
            content
                .background(.ultraThinMaterial,
                            in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
    }
}

private struct LockScreenLiveActivityGlass: ViewModifier {
    let cornerRadius: CGFloat

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOSApplicationExtension 26.0, *) {
            content.background {
                Color.clear.glassEffect(.regular,
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
            }
        } else {
            content.background(.ultraThinMaterial,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
        }
    }
}

private struct BluetoothSlashedIcon: View {
    var body: some View {
        ZStack {
            Path { path in
                path.move(to: CGPoint(x: 6, y: 1))
                path.addLine(to: CGPoint(x: 6, y: 13))
                path.move(to: CGPoint(x: 6, y: 1))
                path.addLine(to: CGPoint(x: 10, y: 4.2))
                path.addLine(to: CGPoint(x: 2.2, y: 9.8))
                path.move(to: CGPoint(x: 2.2, y: 4.2))
                path.addLine(to: CGPoint(x: 10, y: 9.8))
                path.addLine(to: CGPoint(x: 6, y: 13))
            }
            .stroke(Color.blue, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
            Path { path in
                path.move(to: CGPoint(x: 1.5, y: 1.5))
                path.addLine(to: CGPoint(x: 11.5, y: 12.5))
            }
            .stroke(Color.blue, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
        }
        .frame(width: 13, height: 14)
    }
}

private struct BluetoothIcon: View {
    var color: Color = .blue
    var body: some View {
        Path { path in
            path.move(to: CGPoint(x: 6, y: 1))
            path.addLine(to: CGPoint(x: 6, y: 13))
            path.move(to: CGPoint(x: 6, y: 1))
            path.addLine(to: CGPoint(x: 10, y: 4.2))
            path.addLine(to: CGPoint(x: 2.2, y: 9.8))
            path.move(to: CGPoint(x: 2.2, y: 4.2))
            path.addLine(to: CGPoint(x: 10, y: 9.8))
            path.addLine(to: CGPoint(x: 6, y: 13))
        }
        .stroke(color, style: StrokeStyle(lineWidth: 1.4, lineCap: .round, lineJoin: .round))
        .frame(width: 12, height: 14)
    }
}
