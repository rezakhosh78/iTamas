import AppIntents
import AudioToolbox
import AVFoundation
import SwiftUI
import UIKit
import UniformTypeIdentifiers
import UserNotifications
import Vision
import VisionKit

/// iTamas only guides Android pairing; it does not inspect legacy module firmware or networks.
struct iTamasFirstConnectionView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage("airsim.first-connection-complete") private var completed = false
    @AppStorage(ConnectionModePreference.key) private var connectionModeRaw = ConnectionModePreference.selected().rawValue
    @State private var showingPairing = false

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 24) {
                Image(systemName: "iphone.radiowaves.left.and.right")
                    .font(.system(size: 42, weight: .medium))
                    .foregroundStyle(.blue)
                    .frame(width: 76, height: 76)
                    .background(.blue.opacity(0.1), in: RoundedRectangle(cornerRadius: 22))

                VStack(alignment: .leading, spacing: 8) {
                    Text(L10n.t("Connect Android Phone"))
                        .font(.largeTitle.bold())
                    Text(L10n.t("iTamas connects to Android phones through Bluetooth or cloud Relay."))
                        .foregroundStyle(.secondary)
                }

                VStack(alignment: .leading, spacing: 18) {
                    Label(L10n.t("Launch iTamas and Audio Bridge on Android Phone"), systemImage: "1.circle.fill")
                    Label(selectedMode == .bluetooth ? L10n.t("Turn on Bluetooth for both devices") : L10n.t("Prepare network or Bluetooth by selected mode"), systemImage: "2.circle.fill")
                    Label(L10n.t("Check pairing security codes and complete certification"), systemImage: "3.circle.fill")
                }
                .font(.body.weight(.medium))
                .padding(20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 24))

                Picker(L10n.t("Connection mode"), selection: $connectionModeRaw) {
                    ForEach(iTamasConnectionMode.availableModes) { mode in
                        Text(mode.title).tag(mode.rawValue)
                    }
                }
                .pickerStyle(.menu)
                .onChange(of: connectionModeRaw) { rawValue in
                    guard let mode = iTamasConnectionMode(rawValue: rawValue) else { return }
                    model.resumeBridgeConnection(mode)
                }
                Text(selectedMode.detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)

                Spacer()

                Button(L10n.t("Start pairing"), systemImage: "lock.shield") {
                    showingPairing = true
                }
                .buttonStyle(.borderedProminent)
                .controlSize(.large)
                .frame(maxWidth: .infinity)

                if selectedMode == .localDual {
                    NavigationLink(L10n.t("Add a Bluetooth device")) { VoBLEPairingView().environmentObject(model) }
                        .frame(maxWidth: .infinity)
                }

                Button(L10n.t("Pair later in the settings")) { completed = true }
                    .frame(maxWidth: .infinity)
            }
            .padding(24)
            .navigationTitle("iTamas")
            .navigationBarTitleDisplayMode(.inline)
            .sheet(isPresented: $showingPairing, onDismiss: {
                if model.vowlan.availability.isOnlineForDisplay || model.voble.state == .ready { completed = true }
            }) {
                NavigationStack {
                    Group {
                        if selectedMode == .bluetooth {
                            VoBLEPairingView()
                        } else {
                            SamsungPairingView()
                        }
                    }
                        .environmentObject(model)
                        .toolbar {
                            ToolbarItem(placement: .confirmationAction) {
                                Button(L10n.t("Done")) { showingPairing = false }
                            }
                        }
                }
            }
        }
    }

    private var selectedMode: iTamasConnectionMode {
        iTamasConnectionMode(rawValue: connectionModeRaw) ?? .automatic
    }
}

#Preview(L10n.t("Paired Devices · Empty List")) {
    Form { Section(L10n.t("Android Connect")) { PairedAndroidDeviceRows(devices: [], onDelete: { _ in }) } }
}

#Preview(L10n.t("Paired Devices · Online and Offline")) {
    Form {
        Section(L10n.t("Android Connect")) {
            PairedAndroidDeviceRows(devices: [
                .init(id: "preview-flip", deviceName: L10n.t("Samsung Flip7"), phoneNumber: "+10000000001",
                      agentKind: "standalone", cloudOnline: false, vowlanOnline: false,
                      bluetoothOnline: true, isCurrent: true),
                .init(id: "preview-vivo", deviceName: L10n.t("vivo X60"), phoneNumber: nil,
                      agentKind: "standalone", cloudOnline: false, vowlanOnline: false, isCurrent: false)
            ], onDelete: { _ in })
        }
    }
}

private struct PairedAndroidDeviceRows: View {
    let devices: [AndroidAgentPresentation]
    let onDelete: (AndroidAgentPresentation) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(L10n.t("Paired Device")).font(.subheadline.weight(.semibold))
            if devices.isEmpty {
                Text(L10n.t("No matchmaking record yet")).font(.caption).foregroundStyle(.secondary)
            }
            ForEach(devices) { device in
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(device.deviceName).font(.subheadline.weight(.medium))
                        Text(device.phoneNumber ?? L10n.t("Number not provided")).font(.caption).foregroundStyle(.secondary)
                        Text(connectionText(device)).font(.caption2).foregroundStyle(.secondary)
                        if let pairing = VoWLANPairingRecordStore.records()
                            .first(where: { $0.agentID == device.id }) {
                            Text(L10n.t("Native Pair Record · \(pairing.id.prefix(8)) · \(pairing.endpoints.count) An address"))
                                .font(.caption2.monospaced())
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 8)
                    Button(role: .destructive) { onDelete(device) } label: {
                        Image(systemName: "trash").padding(10)
                    }
                    .buttonStyle(.borderless)
                    .accessibilityLabel(L10n.t("Delete  \(device.deviceName) Pairing records"))
                }
            }
            Text(L10n.t("Re-read current information when reconnecting, offline records do not save number."))
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private func connectionText(_ device: AndroidAgentPresentation) -> String {
        let routes = [device.vowlanOnline ? L10n.t("VoWLAN Online") : nil,
                      device.bluetoothOnline ? L10n.t("VoBLE Online") : nil,
                      device.cloudOnline ? L10n.t("Cloud Online") : nil].compactMap { $0 }
        return routes.isEmpty ? L10n.t("Offline · Re-read next connection") : routes.joined(separator: " · ")
    }
}

private struct PureLocalSlideControl: View {
    let enabled: Bool
    let busy: Bool
    let blockedByCall: Bool
    let action: (Bool) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    @GestureState private var dragTranslation: CGFloat = 0
    @Namespace private var glassNamespace

    private var isInteractive: Bool { !busy && !blockedByCall }
    private var title: String {
        if busy { return L10n.t("Switching Connection Policy") }
        if blockedByCall { return L10n.t("Non-switchable on call") }
        return enabled ? L10n.t("Pure local mode is on") : L10n.t("Slide to open pure local mode")
    }

    private var statusText: String { enabled ? L10n.t("Local connection only · Cloud is deactivated") : L10n.t("Run by Connection Preference") }
    private var tint: Color { enabled ? .green : .blue }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Image(systemName: enabled ? "network.badge.shield.half.filled" : "network")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(tint)
                    .frame(width: 30, height: 30)
                    .background(tint.opacity(0.12), in: RoundedRectangle(cornerRadius: 8, style: .continuous))

                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.body.weight(.semibold))
                    Text(statusText).font(.caption).foregroundStyle(.secondary)
                }
                Spacer(minLength: 8)
                if busy { ProgressView().controlSize(.small) }
                else {
                    Text(L10n.t(enabled ? "It’s on" : "Closed"))
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(enabled ? Color.green : Color.secondary)
                        .padding(.horizontal, 9).padding(.vertical, 5)
                        .background((enabled ? Color.green : Color.secondary).opacity(0.1), in: Capsule())
                }
            }

            // Keep instructions above the glass surface so material blending
            // and the moving thumb cannot obscure them in either appearance.
            slideInstruction

            GeometryReader { proxy in
                let knob: CGFloat = 48
                let inset: CGFloat = 4
                let travel = max(1, proxy.size.width - knob - inset * 2)
                let directionalDrag = enabled ? -dragTranslation : dragTranslation
                let progress = min(1, max(0, directionalDrag / travel))
                let restingOffset = enabled ? travel : 0
                let movingOffset = enabled ? restingOffset - progress * travel : progress * travel

                Group {
                    if #available(iOS 26.0, *), !reduceTransparency {
                        GlassEffectContainer(spacing: 6) {
                            ZStack(alignment: .leading) {
                                Capsule(style: .continuous)
                                    .fill(.clear)
                                    .glassEffect(
                                        .regular.tint(tint.opacity(0.12)),
                                        in: .capsule
                                    )
                                    .glassEffectID("pure-local-track", in: glassNamespace)

                                sliderThumb(knob: knob)
                                    .glassEffect(
                                        .regular.tint(tint.opacity(enabled ? 0.72 : 0.58)).interactive(),
                                        in: .circle
                                    )
                                    .glassEffectID("pure-local-thumb", in: glassNamespace)
                                    .offset(x: inset + movingOffset)
                            }
                        }
                    } else {
                        ZStack(alignment: .leading) {
                            Capsule(style: .continuous)
                                .fill(reduceTransparency ? AnyShapeStyle(Color(uiColor: .secondarySystemGroupedBackground)) : AnyShapeStyle(.ultraThinMaterial))
                                .overlay {
                                    Capsule(style: .continuous)
                                        .fill(tint.opacity(0.12))
                                }
                            sliderThumb(knob: knob)
                                .background(tint, in: Circle())
                                .shadow(color: .black.opacity(0.14), radius: 3, y: 1)
                                .offset(x: inset + movingOffset)
                        }
                    }
                }
                .contentShape(Capsule())
                .gesture(
                    DragGesture(minimumDistance: 6)
                        .updating($dragTranslation) { value, state, _ in
                            guard isInteractive else { return }
                            state = value.translation.width
                        }
                        .onEnded { value in
                            guard isInteractive else { return }
                            let distance = enabled ? -value.translation.width : value.translation.width
                            guard distance >= travel * 0.78 else { return }
                            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                            action(enabled)
                        }
                )
                .animation(reduceMotion ? nil : .interactiveSpring(response: 0.32, dampingFraction: 0.82), value: dragTranslation)
            }
            .frame(height: 56)
        }
        .padding(.vertical, 4)
        .opacity(isInteractive ? 1 : 0.62)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(L10n.t("Local Only Mode"))
        .accessibilityValue(L10n.t("\(enabled ? "It's on" : "Closed"), \(statusText)"))
        .accessibilityHint(blockedByCall ? L10n.t("You can switch after ending the call") : (enabled ? L10n.t("Double click to turn off Pure Local Mode") : L10n.t("Double click to open pure local mode")))
        .accessibilityAddTraits(isInteractive ? .isButton : [])
        .accessibilityAction {
            guard isInteractive else { return }
            UIImpactFeedbackGenerator(style: .medium).impactOccurred()
            action(enabled)
        }
        .accessibilityIdentifier("pureLocalModeSlider")
    }

    private var slideInstruction: some View {
        Text(busy ? L10n.t("Is switching, please wait") : blockedByCall ? L10n.t("Please end the current call") : (enabled ? L10n.t("Swipe left to close") : L10n.t("Swipe right to open")))
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.primary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .fixedSize(horizontal: false, vertical: true)
            .contentTransition(.opacity)
    }

    private func sliderThumb(knob: CGFloat) -> some View {
        Circle()
            .fill(.clear)
            .frame(width: knob, height: knob)
            .overlay {
                if busy { ProgressView().tint(.white) }
                else {
                    Image(systemName: enabled ? "chevron.left.2" : "chevron.right.2")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(.white)
                }
            }
    }
}

private struct RemoteDirectSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @State private var agentID = ""
    @State private var enabled = false
    @State private var host = ""
    @State private var controlPort = "443"
    @State private var pcmPort = "7593"
    @State private var message = ""
    @State private var saving = false
    @State private var saveTask: Task<Void, Never>?

    var body: some View {
        Form {
            Section {
                RemoteDirectGuideEntry(context: .existingDevice)
            }

            Section {
                Picker(L10n.t("Paired Device"), selection: $agentID) {
                    Text(L10n.t("Select Android Phone")).tag("")
                    ForEach(model.pairedDeviceHistory) { device in
                        Text(device.deviceName).tag(device.id)
                    }
                }
                Toggle(L10n.t("Enable self-built domain direct connection"), isOn: $enabled)
                    .disabled(agentID.isEmpty)
            } footer: {
                Text(L10n.t("Experimental feature, real public pairing and two-way audio are still pending real acceptance. Configure NAS or soft route encryption entry for phones that have been paired with private or public domain names."))
            }
            .disabled(saving || model.vowlan.callInProgress() || model.activeCall != nil || model.remoteCall != nil || model.pendingOutgoingCall != nil)
            if enabled {
                Section(L10n.t("Remote entry")) {
                    TextField(L10n.t("DDNS domain names such as phone.example.com"), text: $host)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    TextField(L10n.t("HTTPS control port"), text: $controlPort).keyboardType(.numberPad)
                    TextField(L10n.t("TLS audio port"), text: $pcmPort).keyboardType(.numberPad)
                }
                .disabled(saving || model.vowlan.callInProgress() || model.activeCall != nil || model.remoteCall != nil || model.pendingOutgoingCall != nil)
            }
            Section {
                Button(enabled ? L10n.t("Verify and Save") : L10n.t("Save Close")) {
                    saving = true
                    let target = agentID
                    saveTask = Task { @MainActor in
                        defer { saving = false }
                        do {
                            let route = enabled ? try RemoteDirectConfiguration.route(agentID: target,
                                host: host, controlPort: controlPort, pcmPort: pcmPort) : nil
                            try await model.configureRemoteDirect(agentID: target, route: route)
                            message = route == nil ? L10n.t("Self-built domain direct connection for this device has been turned off.") :
                                L10n.t("Control entry and device authentication passed, saved. Audio entry must be verified on actual call.")
                        } catch is CancellationError {
                            message = L10n.t("The configuration has been cancelled, please re-verify.")
                        } catch { message = error.localizedDescription }
                    }
                }
                .disabled(agentID.isEmpty || saving || model.vowlan.callInProgress() || model.activeCall != nil || model.remoteCall != nil || model.pendingOutgoingCall != nil)
                if saving { ProgressView(L10n.t("Is verifying the remote device...")) }
                if !message.isEmpty { Text(L10n.t(message)).font(.footnote) }
            } footer: {
                Text(L10n.t("When you select VoWLAN or Auto mode, the LAN takes priority and try to build your own domain name when not available. NAS requires TLS forwarding for control and audio separately; only reverse proxy for web pages is insufficient to transmit audio."))
            }
        }
        .navigationTitle(L10n.t("Own Domain Name Direct (Trial)"))
        .onAppear {
            if agentID.isEmpty { agentID = model.pairedDeviceHistory.first?.id ?? "" }
            load()
        }
        .onChange(of: agentID) { _ in load() }
        .onDisappear { saveTask?.cancel() }
    }

    private func load() {
        let route = VoWLANManualRouteStore.routes().first { $0.agentID == agentID && $0.isRemote }
        enabled = route != nil
        host = route?.host ?? ""
        controlPort = route.map { String($0.controlPort) } ?? "443"
        pcmPort = route.map { String($0.pcmPort) } ?? "7593"
        message = ""
    }
}

/// Typed navigation keeps drafts in the settings owner while details come and go.
enum iTamasSettingsPage: Hashable, Identifiable {
    case home, advanced, local, connections, mode, add, pairAuto, pairManual, pairDomain, pairingQR
    case device(String), deviceInfo(String)
    case androidHotspot(String), androidWifi(String), androidMobileData(String)
    case status, network, prefixes, bluetooth, bluetoothPair, bluetoothStatus, relay, remoteRelay, tls, tlsGuide
    case audioBuffer, importCallHistory, importSMSHistory
    case calls, background, widgets, order, widgetGuide, islandGuide
    case preferences, accessibility, help, diagnostics, localCheck, cloudCheck, permissions
    case logs, feedback, feedbackPreview, guide, networkGuide, about

    var id: String {
        switch self {
        case .device(let id): return "device-\(id)"
        case .deviceInfo(let id): return "deviceInfo-\(id)"
        case .androidHotspot(let id): return "androidHotspot-\(id)"
        case .androidWifi(let id): return "androidWifi-\(id)"
        case .androidMobileData(let id): return "androidMobileData-\(id)"
        default: return String(describing: self)
        }
    }
    var title: String {
        switch self {
        case .home: return L10n.t("Settings")
        case .advanced: return dashboardText("More settings", "تنظیمات بیشتر")
        case .local: return L10n.t("Local Only Mode")
        case .connections: return L10n.t("Connect with Device")
        case .mode: return L10n.t("Call connection method")
        case .add: return L10n.t("Add a device")
        case .pairingQR: return dashboardText("QR pairing", "جفت‌سازی با QR")
        case .pairAuto: return L10n.t("Auto-Discover Pairings")
        case .pairManual: return L10n.t("Pair by Address")
        case .pairDomain: return L10n.t("Public Domain Matching")
        case .device: return L10n.t("Equipment details")
        case .deviceInfo: return L10n.t("Address and Matchmaking Information")
        case .androidHotspot: return dashboardText("Hotspot", "هات‌اسپات")
        case .androidWifi: return dashboardText("Wi-Fi", "وای‌فای")
        case .androidMobileData: return dashboardText("Mobile Data", "اینترنت همراه")
        case .status: return L10n.t("Current Connection Details")
        case .network: return L10n.t("Local Area Network and VPN")
        case .prefixes: return L10n.t("Custom Private Network Segment")
        case .bluetooth: return L10n.t("Bluetooth Connection")
        case .bluetoothPair: return L10n.t("Bluetooth pairing")
        case .bluetoothStatus: return L10n.t("Bluetooth Link Status")
        case .relay: return L10n.t("Cloud Relay")
        case .remoteRelay: return dashboardText("Remote Server", "سرور از راه دور")
        case .tls: return L10n.t("Public Domain Direct")
        case .tlsGuide: return L10n.t("Domain Name Direct Tutorial")
        case .calls: return L10n.t("Call and Text")
        case .background: return L10n.t("Running in the background")
        case .widgets: return L10n.t("Dynamic Island")
        case .order: return L10n.t("Device display order")
        case .widgetGuide: return L10n.t("Desktop widget")
        case .islandGuide: return L10n.t("Lock Screen and Spirit Island")
        case .preferences: return L10n.t("Appearance")
        case .accessibility: return L10n.t("Language and Accessibility")
        case .help: return L10n.t("Help and Diagnosis")
        case .diagnostics: return L10n.t("Check the connection")
        case .localCheck: return L10n.t("Local connection check")
        case .cloudCheck: return L10n.t("Cloud Connect Self Inspection")
        case .permissions: return L10n.t("System Permissions")
        case .logs: return L10n.t("Detailed Log and Technical Information")
        case .feedback: return L10n.t("Submit feedback")
        case .feedbackPreview: return L10n.t("Upload Content Range")
        case .guide: return L10n.t("How to Use")
        case .networkGuide: return L10n.t("Connecting Ready with Barricades")
        case .audioBuffer: return L10n.t("Audio buffering")
        case .importCallHistory: return dashboardText("Import Calls History", "انتقال تاریخچهٔ تماس")
        case .importSMSHistory: return dashboardText("Import SMS History", "انتقال تاریخچهٔ پیامک")
        case .about: return L10n.t("About iTamas")
        }
    }
}

enum iTamasSettingsPolicy {
    static func canSelect(_ mode: iTamasConnectionMode, pureLocal: Bool, callBusy: Bool) -> Bool {
        !callBusy && !(pureLocal && mode == .cloud)
    }

    /// Accept existing self-hosted HTTP deployments as well as HTTPS. Never
    /// silently replace invalid input with the maintainer's default Relay.
    static func validRelayURL(_ input: String) -> String? {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let url = URLComponents(string: value),
              ["http", "https"].contains(url.scheme?.lowercased() ?? ""),
              let host = url.host, !host.isEmpty,
              !host.contains(where: { $0.isWhitespace }),
              url.user == nil, url.password == nil, url.query == nil, url.fragment == nil,
              url.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        return value
    }
}


/// Only visible home values participate in diffing. PCM counters, history updates
/// and unrelated AppModel publications do not invalidate the scrolling sections.
struct iTamasSettingsHomeSnapshot: Equatable {
    let deviceID: String?
    let deviceName: String
    let connectionDetail: String
    var battery: AndroidBatteryReading? = nil
    let modeTitle: String
    let version: String
    let pureLocalEnabled: Bool
    let pureLocalBusy: Bool
    let callBusy: Bool
    let pureLocalError: String?
    let language: String
}

private struct AndroidDeviceBatteryLabel: View {
    let reading: AndroidBatteryReading?
    var body: some View {
        Label {
            if let reading {
                Text("\(reading.percent)%" + (reading.charging ? " · " + L10n.t("Charging") : ""))
                    .environment(\.layoutDirection, .leftToRight)
            } else { Text(L10n.t("Electricity to be refreshed")) }
        } icon: {
            Image(systemName: reading?.symbol ?? "battery.0percent")
                .foregroundStyle(reading.map { $0.charging ? Color.green : $0.percent <= 20 ? .red : .secondary } ?? .secondary)
        }
        .accessibilityLabel(reading.map { L10n.t("Android Power  \($0.percent)%, \($0.charging ? "It's charging" : "Uncharged")") } ?? L10n.t("Android power to refresh"))
    }
}

private struct iTamasSettingsLink: View {
    let page: iTamasSettingsPage
    let icon: String
    var detail: String? = nil

    var body: some View {
        NavigationLink(value: page) {
            Label {
                VStack(alignment: .leading, spacing: 3) {
                    Text(page.title).foregroundStyle(.primary)
                    if let detail { Text(L10n.t(detail)).font(.caption).foregroundStyle(.secondary) }
                }
            } icon: {
                Image(systemName: icon).foregroundStyle(.blue).frame(width: 26)
            }
            .frame(minHeight: 44)
        }
        .accessibilityIdentifier("settings.link.\(page.id)")
    }
}

// Keep the Form inside the equality boundary so its Sections retain native
// row identity, hit testing and value-based navigation registration.
private struct iTamasSettingsHomeContent: View, Equatable {
    let snapshot: iTamasSettingsHomeSnapshot
    // This binding addresses stable owner state, not a closure capturing an old
    // model snapshot. The owner rechecks live call/busy state before any action.
    @Binding var requestedPureLocalMode: Bool?

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.snapshot == rhs.snapshot }

    private func link(_ page: iTamasSettingsPage, _ icon: String, detail: String? = nil) -> some View {
        iTamasSettingsLink(page: page, icon: icon, detail: detail)
    }

    var body: some View {
        Form {
            Section {
                PureLocalSlideControl(enabled: snapshot.pureLocalEnabled,
                    busy: snapshot.pureLocalBusy, blockedByCall: snapshot.callBusy) { current in
                    requestedPureLocalMode = !current
                }
                if let error = snapshot.pureLocalError { Text(L10n.t(error)).font(.footnote).foregroundStyle(.red) }
            }
            Section {
                if let deviceID = snapshot.deviceID {
                    NavigationLink(value: iTamasSettingsPage.device(deviceID)) {
                        Label {
                            VStack(alignment: .leading, spacing: 5) {
                                Text(snapshot.deviceName).font(.headline)
                                Text(L10n.t(snapshot.connectionDetail))
                                    .font(.subheadline).foregroundStyle(.secondary)
                                AndroidDeviceBatteryLabel(reading: snapshot.battery).font(.caption)
                            }
                        } icon: { Image(systemName: "iphone.radiowaves.left.and.right").foregroundStyle(.blue) }
                        .padding(.vertical, 6)
                    }
                } else {
                    link(.add, "iphone.badge.plus", detail: L10n.t("Connect your Android phone or U30 Air"))
                }
            }
            Section {
                link(.bluetoothPair, "wave.3.right", detail: "Bluetooth")
                link(.remoteRelay, "globe", detail: dashboardText("Internet relay", "اتصال از راه دور"))
                link(.calls, "phone", detail: L10n.t("Call and Text"))
                link(.widgets, "platter.filled.top.iphone", detail: "Connection status at a glance")
                link(.preferences, "paintpalette", detail: "Theme, appearance and language")
            }
            Section {
                link(.logs, "doc.text.magnifyingglass", detail: L10n.t("Calls, Bluetooth and notification diagnostics"))
                link(.about, "info.circle", detail: "Project information and app version")
            }
        }
    }
}

struct iTamasSettingsView: View {
    @Environment(\.colorScheme) private var colorScheme
    @State private var airplaneBusy = false
    @State private var airplaneFailed = false
    @State private var airplanePendingState: Bool?
    @State private var hotspotBusy = false
    @State private var hotspotPendingState: Bool?
    @State private var wifiBusy = false
    @State private var wifiPendingState: Bool?
    @State private var mobileDataBusy = false
    @State private var mobileDataPendingState: Bool?
    let dashboard: BridgeDashboardView
    private enum SelfTestPhase {
        case idle
        case running
        case completed
    }

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var appUpdates: AppUpdateController
    @Environment(\.scenePhase) private var updateScenePhase
    @State private var appUpdatePresentation: AppUpdatePresentation?
    @State private var appUpdateInbox = AppUpdateResultInbox()
    @State private var updateViewVisible = false
    @AppStorage(ConnectionModePreference.key) private var connectionModeRaw = ConnectionModePreference.selected().rawValue
    @AppStorage(CloudSignalingPreference.key) private var cloudSignalingEnabled = CloudSignalingPreference.isEnabled()
    @AppStorage(CarrierRingbackPreference.key) private var carrierRingbackEnabled = true
    @AppStorage(CloudAudioBufferPolicy.modeKey) private var cloudAudioBufferMode = "automatic"
    @AppStorage(CloudAudioBufferPolicy.millisecondsKey) private var cloudAudioBufferMilliseconds = 720
    @AppStorage(BackgroundStandbyPreference.key) private var backgroundStandbyEnabled = false
    @AppStorage(LiveActivityVisibilityPreference.key) private var liveActivityEnabled = true
    @AppStorage(SMSVerificationCodeClipboard.enabledKey) private var autoCopySMSCode = true
    @AppStorage(SMSSendVibrationPreference.key) private var smsSendVibrationEnabled = true
    @AppStorage(UnknownSendersPreference.filterKey) private var filterUnknownSenders = false
    @AppStorage(UnknownSendersPreference.spamFilterEnabledKey) private var spamFilterEnabled = false
    @AppStorage(CallEndBeepPreference.key) private var callEndBeepEnabled = true
    @AppStorage(SmartVoicemailPreferences.enabledKey) private var voicemailEnabled = false
    @ObservedObject private var callRecorder = CallRecordingEngine.shared
    @AppStorage(CallRingtonePreference.sim1Key) private var sim1RingtoneID = CallRingtonePreference.defaultValue
    @AppStorage(CallRingtonePreference.sim2Key) private var sim2RingtoneID = CallRingtonePreference.defaultValue
    @State private var keepScreenOffBusy = false
    @AppStorage(IPhoneSMSNotificationSound.preferenceKey, store: IPhoneSMSNotificationSound.sharedDefaults)
    private var smsNotificationSound = IPhoneSMSNotificationSound.defaultValue
    @AppStorage(IPhoneSMSNotificationSound.modePreferenceKey, store: IPhoneSMSNotificationSound.sharedDefaults)
    private var smsNotificationModeRaw = IPhoneSMSNotificationSound.AlertMode.ringAndVibrate.rawValue
    @AppStorage(FeedbackUploader.descriptionKey) private var feedbackDescription = ""
    @AppStorage(FeedbackUploader.remarkKey) private var feedbackRemark = ""
    @State private var feedbackUploadStatus = ""
    @State private var feedbackUploading = false
    @State private var relayURL = RelayConfiguration.effectiveURL(
        stored: UserDefaults.standard.string(forKey: "airsim.push-relay-url"),
        buildSetting: Bundle.main.object(forInfoDictionaryKey: "iTamasPushRelayURL") as? String,
        bundleID: Bundle.main.bundleIdentifier
    )
    @State private var message: String?
    @State private var selfTestPhase: SelfTestPhase = .idle
    @State private var selfTestReport: CloudSelfTestReport?
    @State private var selfTestTask: Task<Void, Never>?
    @State private var deletingImportedSMS = false
    @State private var showingHistoryDeletion = false
    @State private var showingIPhoneSMSImporter = false
    @State private var deletingHomeDevice: AndroidAgentPresentation?
    @State private var deletingDetailDevice: AndroidAgentPresentation?
    @State private var deviceDeletionInProgress = false
    @State private var deviceDeletionError: String?
    @State private var networkPrefixesText = NetworkRoutePreferences.storedText()
    @State private var networkPrefixError: String?
    @AppStorage(RelayEgressGate.persistenceKey) private var pureLocalEnabled = false
    @State private var pureLocalBusy = false
    @State private var pureLocalError: String?
    @State private var requestedPureLocalMode: Bool?
    @State private var diagnosticCloudOnline: Bool?
    @FocusState private var networkPrefixesFocused: Bool
    @FocusState private var feedbackFocusedField: FeedbackFocusedField?

    private enum FeedbackFocusedField: Hashable {
        case description
        case remark
    }

    @State private var path: [iTamasSettingsPage] = []
    @State private var testNotificationResult: String?
    @State private var showingPairingScanner = false
    @State private var scannedPairing: iTamasPairingQR?
    @State private var qrError: String?
    @State private var pendingQRError: String?
    @State private var localCheckRunning = false
    @State private var localCheckDate: Date?
    @State private var localCheckStatus: String?
    @State private var notificationPermission = L10n.t("It is being read")
    @State private var relaySaving = false
    @State private var selfTestCopied = false

    var body: some View {
        NavigationStack(path: $path) {
            settingsForm(.home)
                .background(
                    SettingsFullScreenPopInstaller(isRTL: L10n.effectiveLanguage == .fa) { remainingCount in
                        let expectedPathCount = max(0, remainingCount - 1)
                        if path.count > expectedPathCount {
                            path.removeLast(path.count - expectedPathCount)
                        }
                    }
                )
                .navigationDestination(for: iTamasSettingsPage.self) { page in
                    destination(page)
                }
        }
        // Keep lifecycle ownership outside the root Form: pushing a detail must
        // not cancel a diagnostic or discard the user's pending update result.
        .task { await model.refreshPairedDeviceInformation() }
        .fullScreenCover(item: $appUpdatePresentation, onDismiss: presentManualAppUpdateIfIdle) { presentation in
            AppUpdateSheet(presentation: presentation, updates: appUpdates)
        }
        .onAppear { updateViewVisible = true; presentManualAppUpdateIfIdle() }
        .onChange(of: requestedPureLocalMode) { requested in
            guard let requested else { return }
            requestedPureLocalMode = nil
            Task { @MainActor in await setPureLocalMode(requested) }
        }
        .onChange(of: model.activeCall?.id) { _ in handleUpdateCallChange() }
        .onChange(of: model.remoteCall?.id) { _ in handleUpdateCallChange() }
        .onChange(of: model.pendingOutgoingCall?.id) { _ in handleUpdateCallChange() }
        .onChange(of: updateScenePhase) { phase in
            presentManualAppUpdateIfIdle()
            if phase == .active { Task { await readNotificationPermission() } }
        }
        .onChange(of: model.errorMessage) { _ in presentManualAppUpdateIfIdle() }
        .onDisappear {
            updateViewVisible = false
            selfTestTask?.cancel()
            selfTestTask = nil
            if selfTestPhase == .running { selfTestPhase = .idle }
        }
    }

    @ViewBuilder
    private func destination(_ page: iTamasSettingsPage) -> some View {
        switch page {
        case .pairingQR:
            if let qr = scannedPairing {
                if qr.mode == "vowlan" {
                    SamsungPairingView(initialMethod: .privateIP, scannedQR: qr)
                } else {
                    VoBLEPairingView(scannedQR: qr)
                }
            }
        case .pairAuto: SamsungPairingView(initialMethod: .automatic)
        case .pairManual: SamsungPairingView(initialMethod: .privateIP)
        case .pairDomain: SamsungPairingView(initialMethod: .publicDomain)
        case .bluetoothPair: VoBLEPairingView()
        case .remoteRelay: RemoteRelaySettingsView(relay: model.remoteRelay)
        case .androidHotspot(let agentID): AndroidHotspotSettingsView(agentID: agentID).environmentObject(model)
        case .androidWifi(let agentID): AndroidWiFiListView(agentID: agentID).environmentObject(model)
        case .androidMobileData(let agentID): AndroidMobileDataSettingsView(agentID: agentID).environmentObject(model)
        case .tls: RemoteDirectSettingsView()
        case .tlsGuide: RemoteDirectGuideView(context: .firstPairing, embedded: true)
        case .logs: AgentVerboseTraceView(api: model.verboseDiagnosticsAPI)
        default: settingsForm(page)
        }
    }

    private func settingsForm(_ page: iTamasSettingsPage) -> some View {
        Group {
            if page == .home {
                bridgeSettingsHome
            } else if page == .advanced {
                iTamasSettingsHomeContent(snapshot: homeSnapshot,
                    requestedPureLocalMode: $requestedPureLocalMode).equatable()
            } else {
                Form { pageContent(page) }
            }
        }
            .id(settings.language.rawValue)
            .onChange(of: settings.language) { _ in
                Task { await model.refreshLiveActivityForLanguageChange() }
            }
            .formStyle(.grouped)
            .scrollContentBackground(.hidden)
            .background(PhoneBackdrop())
            .settingsSoftScrollEdge()
            .scrollDismissesKeyboard(.interactively)

            .navigationTitle(page == .home ? dashboardText("Settings", "تنظیمات") : page.title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .accessibilityIdentifier("settings.page.\(page.id)")
            .toolbar {
                if page == .home {
                    if #available(iOS 26.0, *) {
                        settingsLogoItem.sharedBackgroundVisibility(.hidden)
                    } else {
                        settingsLogoItem
                    }
                }
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button(L10n.t("Done")) { feedbackFocusedField = nil; networkPrefixesFocused = false }
                }
            }
    }

    private var settingsLogoItem: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            HStack(spacing: 5) {
                Image("iTamasHeaderAppIcon")
                    .resizable()
                    .scaledToFill()
                    .frame(width: 22, height: 22)
                    .clipShape(RoundedRectangle(cornerRadius: 5.5, style: .continuous))
                Image(colorScheme == .dark ? "iTamasHeaderLogoOnLight" : "iTamasHeaderLogoOnDark")
                    .resizable()
                    .scaledToFit()
                    .frame(width: 100, height: 18)
            }
            .environment(\.layoutDirection, .leftToRight)
            .accessibilityHidden(true)
        }
    }

    private var bridgeSettingsHome: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                dashboard
                bridgeSettingsGroup("Cellular", "شبکهٔ همراه") {
                    cellularControlsSection
                }
                bridgeSettingsGroup("Call", "تماس") {
                    bridgeSettingsSIMRow(sms: false)
                    Divider().padding(.leading, 42)
                    NavigationLink {
                        SIMRingtonesSettingsView(
                            sim1RingtoneID: $sim1RingtoneID,
                            sim2RingtoneID: $sim2RingtoneID
                        )
                    } label: {
                        let sim1Name = CallRingtonePreference.displayTitle(forSlot: 0, id: sim1RingtoneID)
                        let sim2Name = CallRingtonePreference.displayTitle(forSlot: 1, id: sim2RingtoneID)
                        let summaryText = sim1Name == sim2Name ? sim1Name : "\(sim1Name) / \(sim2Name)"
                        bridgeSettingsRow(
                            dashboardText("SIM Ringtones", "زنگ تماس سیم‌کارت‌ها"),
                            "music.note.list", .pink
                        ) {
                            HStack(spacing: 6) {
                                Text(summaryText)
                                    .font(.caption.bold())
                                    .foregroundStyle(.blue)
                                    .lineLimit(1)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(Color.blue.opacity(0.09), in: Capsule())
                                Image(systemName: "chevron.forward")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 42)
                    NavigationLink {
                        CallRecordingsAndVoicemailView(scope: .recordings)
                    } label: {
                        let recordingCount = callRecorder.entries.filter { $0.kind == .callRecording }.count
                        bridgeSettingsRow(
                            dashboardText("Recordings", "ضبط مکالمات"),
                            "waveform.circle.fill", .red
                        ) {
                            HStack(spacing: 6) {
                                if recordingCount > 0 {
                                    Text("\(recordingCount)")
                                        .font(.caption.bold())
                                        .foregroundStyle(.blue)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 5)
                                        .background(Color.blue.opacity(0.09), in: Capsule())
                                }
                                Image(systemName: "chevron.forward")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 42)
                    NavigationLink {
                        SmartVoicemailSettingsView()
                    } label: {
                        let unreadVM = callRecorder.unreadVoicemailCount
                        bridgeSettingsRow(
                            dashboardText("Voicemail", "منشی تلفنی"),
                            "recordingtape.circle.fill", .purple
                        ) {
                            HStack(spacing: 6) {
                                if unreadVM > 0 {
                                    Text(dashboardText("\(unreadVM) new", "\(unreadVM) جدید"))
                                        .font(.caption.bold())
                                        .foregroundStyle(.white)
                                        .padding(.horizontal, 8)
                                        .padding(.vertical, 4)
                                        .background(Color.purple, in: Capsule())
                                }
                                Text(voicemailEnabled
                                    ? dashboardText("On", "فعال")
                                    : dashboardText("Off", "غیرفعال"))
                                    .font(.caption.bold())
                                    .foregroundStyle(voicemailEnabled ? .purple : .secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background((voicemailEnabled ? Color.purple : Color.secondary).opacity(0.10), in: Capsule())
                                Image(systemName: "chevron.forward")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 42)
                    Toggle(isOn: $callEndBeepEnabled) {
                        bridgeSettingsRow(
                            dashboardText("Call End Beep", "بوق پایان مکالمه"),
                            "phone.down.waves.left.and.right", .teal
                        ) { EmptyView() }
                    }
                    Divider().padding(.leading, 42)
                    if model.usesVoBLEStandby {
                        voBLEStandbyHint
                    } else {
                        Toggle(isOn: $backgroundStandbyEnabled) {
                            bridgeSettingsRow(L10n.t("Silent Audio Maintenance"), "waveform", .indigo) { EmptyView() }
                        }
                        .onChange(of: backgroundStandbyEnabled) { model.setBackgroundStandbyEnabled($0) }
                    }
                    Divider().padding(.leading, 42)
                    Toggle(isOn: Binding(
                        get: { model.androidKeepScreenOffInCalls },
                        set: { newValue in
                            guard !keepScreenOffBusy else { return }
                            keepScreenOffBusy = true
                            Task {
                                _ = await model.setAndroidKeepScreenOffInCalls(newValue)
                                keepScreenOffBusy = false
                            }
                        }
                    )) {
                        bridgeSettingsRow(
                            dashboardText("Keep Screen Off in Calls", "خاموش نگه داشتن صفحه هنگام تماس"),
                            "iphone.slash", .purple
                        ) { EmptyView() }
                    }
                    .disabled(!model.canToggleAndroidKeepScreenOffInCalls || keepScreenOffBusy)
                    Divider().padding(.leading, 42)
                    bridgeSettingsLink(.importCallHistory,
                        dashboardText("Import Calls History", "انتقال تاریخچهٔ تماس"),
                        "phone.arrow.down.left", .green)
                }

                bridgeSettingsGroup("SMS", "پیامک") {
                    bridgeSettingsSIMRow(sms: true)
                    Divider().padding(.leading, 42)
                    NavigationLink {
                        UnknownSendersSettingsView()
                    } label: {
                        bridgeSettingsRow(dashboardText("Unknown Senders", "فرستندگان ناشناس"),
                            "person.crop.circle.badge.questionmark", .indigo) {
                            let anySMSFilterOn = filterUnknownSenders || spamFilterEnabled
                            HStack(spacing: 6) {
                                Text(anySMSFilterOn
                                    ? dashboardText("On", "فعال")
                                    : dashboardText("Off", "غیرفعال"))
                                    .font(.caption.bold())
                                    .foregroundStyle(anySMSFilterOn ? .blue : .secondary)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background((anySMSFilterOn ? Color.blue : Color.secondary).opacity(0.09), in: Capsule())
                                Image(systemName: "chevron.forward")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 42)
                    if #available(iOS 18, *) {
                        VStack(alignment: .leading, spacing: 5) {
                            Label(dashboardText("AutoFill verification codes", "پر کردن خودکار کد تأیید"),
                                  systemImage: "keyboard.badge.ellipsis")
                            Text(dashboardText("Enable iTamas in Settings → General → AutoFill & Passwords. Select a code from iTamas to mark just that message read. Clipboard suggestions are separate.",
                                "در تنظیمات آیفون، از بخش General و سپس AutoFill & Passwords، گزینهٔ iTamas را فعال کنید. انتخاب کد از iTamas فقط همان پیام را خوانده‌شده می‌کند. پیشنهاد کلیپ‌بورد جداست."))
                                .font(.footnote).foregroundStyle(.secondary)
                        }
                        Divider().padding(.leading, 42)
                    }
                    Toggle(isOn: $autoCopySMSCode) {
                        bridgeSettingsRow(dashboardText("Auto-Copy OTP", "کپی خودکار کد تأیید"),
                            "key.fill", .purple) { EmptyView() }
                    }
                    Divider().padding(.leading, 42)
                    Toggle(isOn: $smsSendVibrationEnabled) {
                        bridgeSettingsRow(dashboardText("Vibrate on Send", "ویبره هنگام ارسال پیامک"),
                            "iphone.radiowaves.left.and.right", .green) { EmptyView() }
                    }
                    Divider().padding(.leading, 42)
                    bridgeSettingsLink(.importSMSHistory,
                        dashboardText("Import SMS History", "انتقال تاریخچهٔ پیامک"),
                        "message.fill", .blue)
                }

                bridgeSettingsGroup("Notification", "اعلان‌ها") {
                    NavigationLink {
                        SMSAlertModePickerView(selectedModeRaw: $smsNotificationModeRaw)
                    } label: {
                        let currentMode = IPhoneSMSNotificationSound.AlertMode(rawValue: smsNotificationModeRaw) ?? .ringAndVibrate
                        bridgeSettingsRow(dashboardText("Alert Mode", "حالت اعلان"),
                            currentMode.systemImage,
                            currentMode == .silent ? .gray : (currentMode == .vibrateOnly ? .cyan : .teal)) {
                            HStack(spacing: 6) {
                                Text(dashboardText(currentMode.englishTitle, currentMode.persianTitle))
                                    .font(.caption.bold())
                                    .foregroundStyle(.blue)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(Color.blue.opacity(0.09), in: Capsule())
                                Image(systemName: "chevron.forward")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    Divider().padding(.leading, 42)
                    NavigationLink {
                        SMSNotificationSoundPickerView(selectedSound: $smsNotificationSound)
                    } label: {
                        let currentOpt = IPhoneSMSNotificationSound.option(for: smsNotificationSound)
                        bridgeSettingsRow(dashboardText("Notification Sound", "صدای اعلان"),
                            "bell.badge.fill", .pink) {
                            HStack(spacing: 6) {
                                Text(dashboardText(currentOpt.englishTitle, currentOpt.persianTitle))
                                    .font(.caption.bold())
                                    .foregroundStyle(.blue)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 5)
                                    .background(Color.blue.opacity(0.09), in: Capsule())
                                Image(systemName: "chevron.forward")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("settings.smsNotificationSound")
                    Divider().padding(.leading, 42)
                    Button(action: testBridgeNotification) {
                        bridgeSettingsRow(dashboardText("Send test notification", "ارسال اعلان آزمایشی"),
                            "bell.badge", .green) { EmptyView() }
                    }
                    .disabled(localCheckRunning || updateCallBusy)
                    Divider().padding(.leading, 42)
                    NavigationLink {
                        AlertsAndShortcutsView().environmentObject(model)
                    } label: {
                        bridgeSettingsRow(dashboardText("Alert", "هشدارها"),
                            "bell.and.waves.left.and.right.fill", .red) {
                            Image(systemName: "chevron.forward")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                    }
                    .buttonStyle(.plain)
                }

                bridgeSettingsGroup("More settings", "تنظیمات بیشتر") {
                    Toggle(isOn: Binding(get: { liveActivityEnabled }, set: { model.setLiveActivityEnabled($0) })) {
                        bridgeSettingsRow(dashboardText("Dynamic Island", "داینامیک آیلند"),
                            "sparkles", .indigo) { EmptyView() }
                    }
                    Divider().padding(.leading, 42)
                    bridgeSettingsLink(.remoteRelay,
                        dashboardText("Remote Server", "سرور از راه دور"),
                        "globe", .blue)
                    Divider().padding(.leading, 42)
                    bridgeSettingsLink(.preferences, dashboardText("Appearance and language", "ظاهر و زبان"), "paintpalette", .indigo)
                    Divider().padding(.leading, 42)
                    bridgeSettingsLink(.logs, dashboardText("Diagnostics", "عیب‌یابی"), "questionmark.circle", .blue)
                    Divider().padding(.leading, 42)
                    bridgeSettingsLink(.about, dashboardText("About iTamas", "دربارهٔ iTamas"),
                        "info.circle", .blue)
                }

                if let agent = model.currentAndroidAgent {
                    Button(role: .destructive) { deletingHomeDevice = agent } label: {
                        Label(dashboardText("Disconnect and forget device", "قطع اتصال و لغو جفت‌سازی دستگاه"),
                            systemImage: "link.badge.minus")
                            .font(.subheadline.bold())
                            .frame(maxWidth: .infinity).padding(12)
                            .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: 15))
                    }
                    .disabled(deviceDeletionInProgress || updateCallBusy)
                    .confirmationDialog(
                        L10n.t("Forget about this device?"),
                        isPresented: Binding(get: { deletingHomeDevice != nil }, set: { if !$0 { deletingHomeDevice = nil } }),
                        titleVisibility: .visible,
                        presenting: deletingHomeDevice
                    ) { device in
                        Button(L10n.t("Forget \(device.deviceName)"), role: .destructive) {
                            performForgetDevice(device)
                        }
                        Button(L10n.t("Cancel"), role: .cancel) {}
                    }
                    if let deviceDeletionError {
                        Text(deviceDeletionError).font(.caption).foregroundStyle(.red)
                    }
                }
                Text(dashboardText("All rights reserved. Copyright © ReZa Kh (RKh)",
                                   "تمامی حقوق برنامه و کپی‌رایت برای ReZa Kh (RKh) است"))
                    .font(.caption2).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? ""
                let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
                Text("iTamas for iOS · \(version) (\(build))")
                    .font(.caption2.monospaced()).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.plain)
            .frame(maxWidth: 540)
            .padding(16)
            .frame(maxWidth: .infinity)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .overlay(alignment: .bottomTrailing) {
            DashboardConnectionIconButton(
                canDisconnect: dashboardCanDisconnect,
                isConnected: model.dialPadTransportPresentation != nil,
                accessibilityTitle: dashboardText("Bluetooth Pairing", "جفت‌سازی بلوتوث"),
                action: { path.append(.bluetoothPair) }
            )
            .padding(16)
        }
        .sheet(isPresented: $showingPairingScanner, onDismiss: openScannedPairing) {
            NavigationStack {
                BridgePairingScanner { result in
                    do { scannedPairing = try iTamasPairingQR.decode(result.get()) }
                    catch { pendingQRError = error.localizedDescription }
                    showingPairingScanner = false
                }
                .navigationTitle(dashboardText("Scan Android QR", "اسکن کد QR اندروید"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L10n.t("Cancel")) { showingPairingScanner = false }
                    }
                }
            }
        }
        .alert(dashboardText("QR pairing", "جفت‌سازی با QR"),
            isPresented: Binding(get: { qrError != nil }, set: { if !$0 { qrError = nil } })) {
            Button(L10n.t("OK")) { qrError = nil }
        } message: {
            Text(qrError ?? "")
        }
        .alert(dashboardText("Test notification", "اعلان آزمایشی"),
            isPresented: Binding(get: { testNotificationResult != nil }, set: { if !$0 { testNotificationResult = nil } })) {
            Button(L10n.t("OK")) { testNotificationResult = nil }
        } message: {
            Text(testNotificationResult ?? "")
        }
    }

    private var dashboardCanDisconnect: Bool {
        !BridgeUserConnection.paused
            && (model.dialPadTransportPresentation != nil
                || (model.currentAndroidAgent != nil && model.isReconnecting))
    }

    private var dashboardConnectionTitle: String {
        if dashboardCanDisconnect { return dashboardText("Disconnect", "قطع اتصال") }
        if model.currentAndroidAgent != nil { return dashboardText("Connect", "اتصال") }
        return dashboardText("Pair device", "جفت‌سازی دستگاه")
    }

    private func toggleDashboardConnection() {
        if dashboardCanDisconnect {
            model.disconnectBridgeConnection()
        } else if model.currentAndroidAgent != nil {
            model.resumeBridgeConnection(ConnectionModePreference.selected())
        } else {
            path.append(.bluetoothPair)
        }
    }

    private func openScannedPairing() {
        if let pendingQRError {
            qrError = pendingQRError
            self.pendingQRError = nil
        } else if scannedPairing != nil, !updateCallBusy {
            path.append(.pairingQR)
        }
    }

    private func bridgeSettingsGroup<Content: View>(_ english: String, _ persian: String,
        @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 7) {
            Text(dashboardText(english, persian))
                .font(.caption.bold()).foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 9, content: content)
                .bridgeCard()
        }
    }

    private func simSlotDisplayTitle(_ slot: AndroidSIMSlot) -> String {
        CompactSIMSelectionPanel.title(for: slot)
    }

    @ViewBuilder
    private var cellularControlsSection: some View {
        let airplaneOn = airplanePendingState ?? (model.androidAirplaneMode ?? false)
        let columns = [
            GridItem(.flexible(), spacing: 9),
            GridItem(.flexible(), spacing: 9)
        ]

        if let agent = model.currentAndroidAgent {
            let agentID = agent.id
            let canControlNetwork = model.canChangeAndroidHotspot(for: agentID)
            let mobileDataOn = mobileDataPendingState ?? (model.androidMobileDataEnabled(for: agentID) ?? false)
            let wifiOn = wifiPendingState ?? (model.androidWifiEnabled(for: agentID) ?? false)
            let hotspotOn = hotspotPendingState ?? (model.androidHotspotEnabled(for: agentID) ?? false)
            let connectedWifiSSID = model.androidWifiSSID(for: agentID)
            let hotspotSSID = model.androidHotspotSSID(for: agentID)
            let activeDataSummary: String? = {
                guard mobileDataOn else { return nil }
                let slots = model.radioSlots(for: agentID)
                guard let dataSlot = slots.first(where: { $0.defaultData == true }) ?? slots.first else { return nil }
                let rawNet = SIMPreferredNetworkStore.resolvedNetworkMode(for: dataSlot)
                let net = rawNet == "LTE" ? "4G" : rawNet
                let carrier = SIMCustomNameStore.customName(for: dataSlot)
                let fallbackCarrier = dataSlot.carrierName?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
                let label = !carrier.isEmpty ? carrier : fallbackCarrier
                if !net.isEmpty && !label.isEmpty { return "\(net) · \(label)" }
                if !net.isEmpty { return net }
                return label.isEmpty ? nil : label
            }()

            LazyVGrid(columns: columns, spacing: 9) {
                CellularControlWidgetTile(
                    title: dashboardText("Airplane Mode", "حالت پرواز"),
                    symbol: "airplane",
                    accentColor: .orange,
                    secondaryGlow: .yellow,
                    isOn: airplaneOn,
                    isBusy: airplaneBusy,
                    canToggle: model.canChangeAndroidAirplaneMode,
                    onToggle: {
                        let target = !(model.androidAirplaneMode ?? false)
                        airplanePendingState = target
                        airplaneBusy = true
                        airplaneFailed = false
                        Task {
                            let ok = await model.changeAndroidAirplaneMode(target)
                            airplaneFailed = !ok
                            airplanePendingState = nil
                            airplaneBusy = false
                        }
                    }
                )

                CellularControlWidgetTile(
                    title: dashboardText("Hotspot", "هات‌اسپات"),
                    subtitle: hotspotOn ? hotspotSSID : nil,
                    symbol: "personalhotspot",
                    accentColor: .mint,
                    secondaryGlow: .green,
                    isOn: hotspotOn,
                    isBusy: hotspotBusy,
                    canToggle: canControlNetwork,
                    onToggle: {
                        let target = !(model.androidHotspotEnabled(for: agentID) ?? false)
                        hotspotPendingState = target
                        hotspotBusy = true
                        Task {
                            _ = await model.changeAndroidHotspot(target, agentID: agentID)
                            hotspotPendingState = nil
                            hotspotBusy = false
                        }
                    },
                    onOpenDetail: {
                        path.append(.androidHotspot(agentID))
                    }
                )

                CellularControlWidgetTile(
                    title: dashboardText("Wi-Fi", "وای‌فای"),
                    subtitle: wifiOn ? connectedWifiSSID : nil,
                    symbol: "wifi",
                    accentColor: .blue,
                    secondaryGlow: .cyan,
                    isOn: wifiOn,
                    isBusy: wifiBusy,
                    canToggle: canControlNetwork,
                    onToggle: {
                        let target = !(model.androidWifiEnabled(for: agentID) ?? false)
                        wifiPendingState = target
                        wifiBusy = true
                        Task {
                            _ = await model.changeAndroidWifi(target, agentID: agentID)
                            wifiPendingState = nil
                            wifiBusy = false
                        }
                    },
                    onOpenDetail: {
                        path.append(.androidWifi(agentID))
                    }
                )

                CellularControlWidgetTile(
                    title: dashboardText("Mobile Data", "اینترنت همراه"),
                    subtitle: activeDataSummary,
                    symbol: "antenna.radiowaves.left.and.right",
                    accentColor: .green,
                    secondaryGlow: .teal,
                    isOn: mobileDataOn,
                    isBusy: mobileDataBusy,
                    canToggle: canControlNetwork,
                    onToggle: {
                        let target = !(model.androidMobileDataEnabled(for: agentID) ?? false)
                        mobileDataPendingState = target
                        mobileDataBusy = true
                        Task {
                            _ = await model.changeAndroidMobileData(target, agentID: agentID)
                            mobileDataPendingState = nil
                            mobileDataBusy = false
                        }
                    },
                    onOpenDetail: {
                        path.append(.androidMobileData(agentID))
                    }
                )
            }
            .task(id: "\(agentID)-\(hotspotOn)") {
                if hotspotOn {
                    await model.refreshAndroidHotspotSSIDIfNeeded(agentID: agentID)
                }
            }

            if airplaneFailed {
                Text(dashboardText("Change unconfirmed. Check the Android privileged bridge.",
                    "تغییر تأیید نشد. دسترسی سیستمی اندروید را بررسی کنید."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            androidDataSimRow(agentID: agentID)
        } else {
            CellularControlWidgetTile(
                title: dashboardText("Airplane Mode", "حالت پرواز"),
                symbol: "airplane",
                accentColor: .orange,
                secondaryGlow: .yellow,
                isOn: airplaneOn,
                isBusy: airplaneBusy,
                canToggle: model.canChangeAndroidAirplaneMode,
                onToggle: {
                    let target = !(model.androidAirplaneMode ?? false)
                    airplanePendingState = target
                    airplaneBusy = true
                    airplaneFailed = false
                    Task {
                        let ok = await model.changeAndroidAirplaneMode(target)
                        airplaneFailed = !ok
                        airplanePendingState = nil
                        airplaneBusy = false
                    }
                }
            )
            if airplaneFailed {
                Text(dashboardText("Change unconfirmed. Check the Android privileged bridge.",
                    "تغییر تأیید نشد. دسترسی سیستمی اندروید را بررسی کنید."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
    @ViewBuilder
    private func androidDataSimRow(agentID: String) -> some View {
        let dataSlots: [AndroidSIMSlot] = model.radioSlots(for: agentID)
        if !dataSlots.isEmpty {
            let currentDataSlot: AndroidSIMSlot? = dataSlots.first(where: { $0.defaultData == true })
            let currentLabel: String = currentDataSlot.map(simSlotDisplayTitle) ?? L10n.t("Switch SIM")
            Divider().padding(.top, 2)
            bridgeSettingsRow(dashboardText("Default data SIM", "سیم‌کارت اینترنت"),
                "simcard.2", .teal) {
                CompactSIMPicker(
                    slots: dataSlots,
                    selectedID: currentDataSlot?.id,
                    select: { slot in
                        Task { await model.selectDataSIM(slot, agentID: agentID) }
                    }
                ) {
                    Text(currentLabel)
                        .font(.caption.bold()).foregroundStyle(.blue)
                        .padding(6).background(Color.blue.opacity(0.09), in: Capsule())
                }
                .disabled(!model.canChangeAndroidHotspot(for: agentID))
            }
        }
    }

    private func bridgeSettingsRow<Trailing: View>(_ title: String, _ symbol: String, _ color: Color,
        detail: String? = nil, @ViewBuilder trailing: () -> Trailing) -> some View {
        HStack(spacing: 10) {
            DashboardIcon(symbol: symbol, color: color)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.subheadline.weight(.medium))
                if let detail { Text(detail).font(.caption2).foregroundStyle(.secondary) }
            }
            Spacer(minLength: 0)
            trailing()
        }
        .frame(minHeight: 40)
        .contentShape(Rectangle())
    }

    private func bridgeSettingsLink(_ page: iTamasSettingsPage, _ title: String, _ symbol: String,
        _ color: Color) -> some View {
        NavigationLink(value: page) {
            bridgeSettingsRow(title, symbol, color) {
                Image(systemName: "chevron.forward").font(.caption.bold()).foregroundStyle(.tertiary)
            }
        }
        .accessibilityIdentifier("settings.link.\(page.id)")
    }


    @ViewBuilder
    private func androidHistoryControls(sms: Bool) -> some View {
        let kind = sms ? "sms" : "calls"
        let active = model.historyTransferKind == kind
        Section {
            Button { model.beginAndroidHistoryTransfer(sms: sms) } label: {
                bridgeSettingsRow(sms
                    ? dashboardText("Import SMS History", "انتقال تاریخچهٔ پیامک")
                    : dashboardText("Import Calls History", "انتقال تاریخچهٔ تماس"),
                    sms ? "message.fill" : "phone.arrow.down.left",
                    sms ? .blue : .green,
                    detail: sms
                        ? dashboardText("Syncs new SMS & updates without duplicates", "افزودن پیامک‌های جدید و بروزرسانی بدون تکرار")
                        : dashboardText("Syncs new calls & updates without duplicates", "افزودن تماس‌های جدید و بروزرسانی بدون تکرار")) {
                    Image(systemName: "arrow.down.circle").foregroundStyle(.blue)
                }
            }
            .disabled(model.historyTransferKind != nil || updateCallBusy)
            if active {
                HStack {
                    ProgressView(value: model.historyTransferProgress)
                    Text("\(Int(model.historyTransferProgress * 100))%")
                        .font(.caption.monospacedDigit())
                    Button(L10n.t("Cancel")) { model.cancelAndroidHistoryTransfer() }
                        .buttonStyle(.borderless)
                        .font(.caption)
                }
            }
            if let status = model.historyTransferStatus[kind] {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        }
        if sms {
            Section {
                Button { showingIPhoneSMSImporter = true } label: {
                    bridgeSettingsRow(
                        dashboardText("Import from iPhone Messages", "انتقال از Messages آیفون"),
                        "iphone.and.arrow.forward",
                        .indigo,
                        detail: dashboardText(
                            "Reads sms.db, CSV, JSON or XML without duplicates",
                            "ایمپورت فایل sms.db، CSV، JSON یا XML بدون تکرار"
                        )
                    ) {
                        Image(systemName: "doc.badge.plus").foregroundStyle(.indigo)
                    }
                }
                .disabled(model.historyTransferKind != nil || updateCallBusy)
                .fileImporter(
                    isPresented: $showingIPhoneSMSImporter,
                    allowedContentTypes: [.item]
                ) { result in
                    switch result {
                    case .success(let url):
                        model.beginIPhoneSMSFileImport(from: url)
                    case .failure(let error):
                        model.recordIPhoneSMSImportError(error.localizedDescription)
                    }
                }
                if model.historyTransferKind == "iphone_sms" {
                    HStack {
                        ProgressView(value: model.historyTransferProgress)
                        Text("\(Int(model.historyTransferProgress * 100))%")
                            .font(.caption.monospacedDigit())
                        Button(L10n.t("Cancel")) { model.cancelAndroidHistoryTransfer() }
                            .buttonStyle(.borderless)
                            .font(.caption)
                    }
                }
                if let iphoneStatus = model.historyTransferStatus["iphone_sms"] {
                    Text(iphoneStatus).font(.caption).foregroundStyle(.secondary)
                }
            } footer: {
                Text(dashboardText(
                    "Due to iOS security restrictions, apps cannot read Apple Messages directly. Export your iPhone messages file (sms.db, CSV, JSON, or XML) via an iTunes/Finder backup, 3uTools, or iMazing, save it to Files, and choose it here.",
                    "به‌دلیل محدودیت امنیتی iOS، هیچ برنامه‌ای دسترسی مستقیم به Messages آیفون ندارد. فایل پیامک‌های آیفون (sms.db، CSV، JSON یا XML) را از بکاپ iTunes/Finder، 3uTools یا iMazing در Files ذخیره کرده و اینجا انتخاب کنید."
                ))
            }
        }
        Section {
            Button(role: .destructive) {
                deletingImportedSMS = sms
                showingHistoryDeletion = true
            } label: {
                bridgeSettingsRow(dashboardText("Delete imported history", "حذف تاریخچهٔ منتقل‌شده"),
                    "trash", .red) { EmptyView() }
            }
            .disabled(model.historyTransferKind != nil)
            .confirmationDialog(
                dashboardText("Delete imported history?", "تاریخچهٔ منتقل‌شده حذف شود؟"),
                isPresented: Binding(
                    get: { showingHistoryDeletion && deletingImportedSMS == sms },
                    set: { if !$0 { showingHistoryDeletion = false } }
                ),
                titleVisibility: .visible
            ) {
                Button(dashboardText("Delete", "حذف"), role: .destructive) {
                    model.removeImportedAndroidHistory(sms: sms)
                }
                Button(L10n.t("Cancel"), role: .cancel) {}
            } message: {
                Text(dashboardText("Deletes imported records from iTamas on this iPhone. Android history is kept.",
                    "تاریخچهٔ منتقل‌شده از iTamas این آیفون حذف می‌شود. تاریخچهٔ اندروید حفظ می‌شود."))
            }
        }
    }

    private func bridgeSettingsSIMRow(sms: Bool) -> some View {
        let title = sms ? dashboardText("Default SMS SIM", "سیم‌کارت ارسال پیامک") :
            dashboardText("Default call SIM", "سیم‌کارت پیش‌فرض تماس")
        return bridgeSettingsRow(title, sms ? "paperplane.fill" : "simcard.fill", sms ? .blue : .indigo) {
            if let agent = model.currentAndroidAgent {
                let slots = sms ? model.smsSIMSlots(for: agent.id) : model.simSlots(for: agent.id)
                if !slots.isEmpty {
                    let isAsk = sms ? model.isSMSSIMAskMode(for: agent.id) : model.isCallSIMAskMode(for: agent.id)
                    let activeID = sms ? model.selectedSMSSlotID(for: agent.id) : model.selectedSIMSlotID(for: agent.id)
                    let pillTitle: String = isAsk
                        ? dashboardText("Ask", "هر بار بپرس")
                        : (slots.first { $0.id == activeID }.map { CompactSIMSelectionPanel.title(for: $0) } ?? L10n.t("Switch SIM"))
                    CompactSIMPicker(
                        slots: slots,
                        selectedID: isAsk ? nil : activeID,
                        includeAskOption: true,
                        isAskSelected: isAsk,
                        onSelectAsk: {
                            if sms { model.selectSMSSIMAskMode(for: agent.id) }
                            else { model.selectCallSIMAskMode(for: agent.id) }
                        },
                        select: { slot in
                            if sms { model.selectSMSSlot(slot.id, for: agent.id) }
                            else { model.selectSIMSlot(slot.id, for: agent.id) }
                        }
                    ) {
                        Text(pillTitle)
                            .font(.caption.bold()).foregroundStyle(.blue)
                            .padding(.horizontal, 8).padding(.vertical, 5)
                            .background(Color.blue.opacity(0.09), in: Capsule())
                    }
                }
            }
        }
    }

    private func testBridgeNotification() {
        localCheckStatus = nil
        if model.dialPadTransportPresentation?.transport == .vowlan { checkLocalConnection() }
        Task { @MainActor in
            let center = UNUserNotificationCenter.current()
            do {
                let permission = await center.notificationSettings().authorizationStatus
                let allowed: Bool
                if permission == .notDetermined {
                    allowed = try await center.requestAuthorization(options: [.alert, .sound, .badge])
                } else {
                    allowed = [.authorized, .provisional, .ephemeral].contains(permission)
                }
                guard allowed else {
                    testNotificationResult = dashboardText("Allow notifications in iOS Settings to run this test.",
                        "برای اجرای آزمایش، اعلان‌ها را در تنظیمات آیفون اجازه بدهید.")
                    return
                }
                let content = UNMutableNotificationContent()
                content.title = "iTamas"
                let build = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "?"
                content.body = dashboardText("Test notification from iTamas", "اعلان آزمایشی آی‌تماس")
                    + " · build \(build)"
                content.sound = IPhoneSMSNotificationSound.selectedSound
                try await center.add(UNNotificationRequest(identifier: "itamas.settings.notification-test",
                    content: content, trigger: nil))
            } catch {
                testNotificationResult = error.localizedDescription
            }
        }
    }

    private func link(_ page: iTamasSettingsPage, _ icon: String, detail: String? = nil) -> some View {
        iTamasSettingsLink(page: page, icon: icon, detail: detail)
    }

    @ViewBuilder
    private func pageContent(_ page: iTamasSettingsPage) -> some View {
        switch page {
        case .home, .advanced, .pairingQR:
            EmptyView() // The home Form owns its value-based update boundary.
        case .local:
            Section { pureLocalControl }
            Section(L10n.t("After opening")) {
                Label(L10n.t("Pass only VoWLANBluetooth or VPN Straight"), systemImage: "checkmark.shield")
                Label(L10n.t("Blocking iTamas Cloud notification,Relay Upload with feedback"), systemImage: "cloud.slash")
                Text(L10n.t("Does not fall back to when local links are not available Relay.GitHub Version check is not affected, Android third-party notification forwarding is still controlled by its independent settings."))
                Text(L10n.t("Android offline can not confirm cross-end policy synced, check Android status after reconnecting."))
            }
        case .connections:
            Section {
                link(.mode, "arrow.triangle.branch", detail: selectedMode.title)
                link(.add, "plus.circle")
            }
            deviceListSection
            Section { link(.status, "waveform.path.ecg") }
        case .mode:
            Section {
                ForEach(iTamasConnectionMode.availableModes) { mode in
                    Button { selectMode(mode) } label: {
                        HStack(alignment: .top, spacing: 12) {
                            Image(systemName: modeIcon(mode)).frame(width: 24).foregroundStyle(.blue)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(mode.title).foregroundStyle(.primary)
                                Text(mode.detail).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 4)
                            if selectedMode == mode { Image(systemName: "checkmark").foregroundStyle(.blue) }
                        }.padding(.vertical, 6)
                    }
                    .disabled(!iTamasSettingsPolicy.canSelect(mode, pureLocal: pureLocalEnabled, callBusy: updateCallBusy))
                    .accessibilityIdentifier("settings.mode.\(mode.rawValue)")
                    .accessibilityAddTraits(selectedMode == mode ? .isSelected : [])
                }
            } footer: {
                Text(updateCallBusy ? L10n.t("Switchable after the call.") : pureLocalEnabled
                    ? L10n.t("Pure local is on, auto mode only tries local links.") : L10n.t("This is connection preference, the actual link is based on device status; does not affect manual cloud self-testing."))
            }
            cloudAudioBufferSection
        case .add:
            Section {
                Text(L10n.t("First on Android iTamas Open the one-time pairing window and select the connection method."))
                link(.pairAuto, "wifi", detail: L10n.t("The same Wi-Fi Or Android Hotspot"))
                link(.pairManual, "network", detail: L10n.t("Manual IPtheTailscale Or other VPN"))
                link(.bluetoothPair, "wave.3.right", detail: L10n.t("Check the security code at both ends"))
                link(.pairDomain, "lock.shield", detail: L10n.t("Experimental · Need to be credible TLS Certificates"))
            }
        case .device(let id): deviceSections(id)
        case .deviceInfo(let id): deviceInformation(id)
        case .status: connectionStatusSection
        case .network:
            Section {
                LabeledContent("VoWLAN", value: VoWLANStatusCopy.text(for: model.vowlan.availability))
                Button(L10n.t("Rediscover and Validate"), systemImage: "arrow.clockwise") { checkLocalConnection() }
                    .disabled(localCheckRunning || updateCallBusy)
                if localCheckRunning { ProgressView(L10n.t("Checking Direct Gateway…")) }
                if let localCheckStatus { Text(localCheckStatus).font(.footnote).foregroundStyle(.secondary) }
            }
            Section {
                link(.pairManual, "network")
                link(.prefixes, "slider.horizontal.3", detail: L10n.t("The network needs to be modified."))
                link(.networkGuide, "book")
            }
        case .prefixes: networkPrefixesSection
        case .bluetooth:
            bluetoothSection
            Section { link(.bluetoothStatus, "waveform.path.ecg") }
        case .bluetoothStatus:
            Section { LabeledContent(L10n.t("Connection status"), value: voBLEStatus) }
            bluetoothDiagnosticsSection
            Section {
                Text(L10n.t("These are the current Bluetooth status, not a full call test. Control certification is not the audio has been tested."))
                link(.bluetoothPair, "wave.3.right")
                link(.permissions, "hand.raised")
            }
        case .relay: relaySections
        case .audioBuffer: cloudAudioBufferSection
        case .importCallHistory:
            androidHistoryControls(sms: false)
        case .importSMSHistory:
            androidHistoryControls(sms: true)
        case .calls:
            Section {
                Toggle(isOn: Binding(get: { !pureLocalEnabled && cloudSignalingEnabled }, set: {
                    cloudSignalingEnabled = $0
                    model.setCloudSignalingEnabled($0)
                })) { Label(L10n.t("Cloud Notification"), systemImage: "bell") }
                    .disabled(pureLocalEnabled || pureLocalBusy)
                    .accessibilityIdentifier("cloudSignaling")
                settingHint("Receive incoming call alerts while iTamas is in the background. Requires notification permission and an available connection.")
            }
            Section {
                Toggle(isOn: $carrierRingbackEnabled) { Label(L10n.t("Voice before operator switch-on"), systemImage: "speaker.wave.2") }
                    .disabled(model.callLifecycleSnapshot.state != .idle && !model.callLifecycleSnapshot.state.isTerminal)
                    .accessibilityIdentifier("carrierRingback")
                settingHint("Play the carrier’s ringing and connection audio before the other person answers. This does not start the connected call timer.")
            }
            Section {
                if model.usesVoBLEStandby { voBLEStandbyHint } else {
                    Toggle(isOn: $backgroundStandbyEnabled) { Label(L10n.t("Silent Audio Maintenance"), systemImage: "waveform") }
                        .onChange(of: backgroundStandbyEnabled) { model.setBackgroundStandbyEnabled($0) }
                        .accessibilityIdentifier("backgroundStandby")
                    settingHint("Use silent audio to help maintain the background connection. Keeping this enabled may increase battery use.")
                }
            }
        case .background: backgroundSection
        case .widgets:
            liveActivitySection
            Section {
                link(.order, "list.number")
                link(.widgetGuide, "square.grid.2x2")
                link(.islandGuide, "platter.filled.top.iphone")
            }
        case .order:
            if model.liveActivityOrderedAgents.isEmpty {
                Section { Text(L10n.t("The display order can be adjusted after pairing the device.")).foregroundStyle(.secondary); link(.add, "plus.circle") }
            } else { deviceOrderSection }
        case .preferences:
            Section {
                Picker(L10n.t("Theme"), selection: $settings.theme) {
                    ForEach(AppTheme.allCases) { theme in Text(L10n.t(theme.title)).tag(theme) }
                }
                Picker(L10n.t("Appearance"), selection: $settings.appearance) {
                    ForEach(AppAppearance.allCases) { Text($0.title).tag($0) }
                }
            }
            Section {
                Picker(L10n.t("Language"), selection: $settings.language) {
                    ForEach(AppLanguage.allCases) { Text($0.title).tag($0) }
                }
            }
        case .help:
            Section { link(.diagnostics, "stethoscope", detail: L10n.t("Local, Bluetooth and Cloud Status")); link(.permissions, "hand.raised") }
            Section { link(.logs, "doc.text.magnifyingglass"); link(.feedback, "bubble.left.and.bubble.right") }
            Section { link(.guide, "book") }
        case .diagnostics:
            Section {
                link(.localCheck, "wifi")
                link(.bluetoothStatus, "wave.3.right")
                link(.cloudCheck, "cloud", detail: pureLocalEnabled ? L10n.t("Not run in pure local mode") : nil)
            }
        case .localCheck:
            Section {
                Button(L10n.t("Check Local Connections"), systemImage: "stethoscope") { checkLocalConnection() }
                    .disabled(localCheckRunning || updateCallBusy)
                if localCheckRunning { ProgressView(L10n.t("Validating the gateway…")) }
                if let localCheckStatus {
                    Text(localCheckStatus)
                    if let localCheckDate { Text(localCheckDate, style: .time).font(.caption).foregroundStyle(.secondary) }
                } else { Text(L10n.t("Click to verify that the paired gateway is not dialing or reading audio.")).foregroundStyle(.secondary) }
            }
            Section {
                Text(updateCallBusy ? L10n.t("Connections can be rechecked after the call.") : L10n.t("gateway verification only confirms the control link,Audio Bridge Two-way audio requires call real-time testing."))
                link(.network, "wifi"); link(.permissions, "hand.raised"); link(.logs, "doc.text")
            }
        case .cloudCheck:
            cloudSelfTestSection
            if selfTestPhase == .completed, selfTestReport?.allPassed == false {
                Section(L10n.t("Next Next Next")) {
                    link(.relay, "cloud")
                    link(.permissions, "hand.raised")
                    link(.logs, "doc.text.magnifyingglass")
                }
            }
        case .permissions: permissionSections
        case .feedback:
            feedbackSection
            Section { link(.feedbackPreview, "hand.raised") }
        case .feedbackPreview:
            Section(L10n.t("Range of manual uploads")) {
                Text(L10n.t("Upload app and system version, device model, connection status, diagnostics, and readable Android logs."))
                Text(L10n.t("No audio is recorded or uploaded. Do not paste passwords, captchas, pair keys or other personal information in descriptions and notes."))
                Text(L10n.t("Log Handling vs Original TXT Export is different flow; original export please check the content first, then share."))
            }
            Section(L10n.t("Your text")) {
                Text(feedbackDescription.isEmpty ? L10n.t("No description filled") : feedbackDescription).textSelection(.enabled)
                Text(feedbackRemark.isEmpty ? L10n.t("Not filled in") : feedbackRemark).textSelection(.enabled)
            }
            Section { Text(L10n.t("Just tap“Upload feedback”Only submit; fail to keep drafts. This page shows only upload ranges, not a full preview of what the server actually receives.")).font(.footnote) }
        case .about: aboutSection
        case .guide:
            Section {
                link(.add, "iphone.badge.plus")
                link(.networkGuide, "network")
                link(.tlsGuide, "lock.shield")
                link(.background, "moon")
                link(.widgetGuide, "rectangle.on.rectangle")
            }
        case .networkGuide:
            guideSection(L10n.t("Local Area Network and Hotspot"), steps: [L10n.t("Two devices connected to the same Wi-Fi, Or let iPhone Connect the Android hotspot."), L10n.t("Android Opens One-Time Pairing Window; Automatically Unavailable When Use Android IP Pair port with the current."), L10n.t("Pair authentication and audio preparation are different steps. Calls are still required after the gateway has been authenticated.")])
            guideSection(L10n.t("Tailscale With other VPN"), steps: [L10n.t("Both ends join the same tunnel and allow mutual access."), L10n.t("Fill in the android in VPN The address is not. iPhone Address. Pairing ports and controls, audio ports are required."), L10n.t("Tailscale the 100.64/10 Built-in support, no need to open iTamas Call in the cloud.")])
            Section { link(.pairManual, "network"); link(.localCheck, "stethoscope") }
        case .widgetGuide:
            guideSection(L10n.t("Add small components"), steps: [L10n.t("Long press the home screen blank and select Edit → Add small components."), L10n.t("Search iTamas, Choose a size and add."), L10n.t("Large size recent calls and texts appear up to per bar 5 Bars; Medium Size Display Summary by Space."), L10n.t("The device along with the mode button can be switched within the widget; the record entry opens corresponding.")])
            Section { Text(L10n.t("Widget displays recently synchronized information, update frequency is scheduled by the system. Pair data with unread corners need to be opened App Sync.")); link(.order, "arrow.up.arrow.down") }
        case .islandGuide:
            guideSection(L10n.t("Spirit Island and Lock Screen"), steps: [L10n.t("On“Show Spirit Island”Post display device status."), L10n.t("The system limits the live activity duration and expiration does not mean the device is offline."), L10n.t("Back to iTamas Front desk will resume showing; caller PushKit／CallKit The link is independent of real-time activity.")])
            Section { Text(L10n.t("Don't treat backstage maintenance or live activity as forced exit App Then you will receive a call.")) }
        case .accessibility:
            guideSection(L10n.t("Follow iPhone Set up"), steps: [L10n.t("In the system settings → Resize text, reduce dynamic effects, or reduce transparency in accessibility."), L10n.t("iTamas Lists and forms follow system text size, important states use both text and icons."), L10n.t("Slider also supports VoiceOver On/off operation without precise dragging.")])
        default: EmptyView()
        }
    }

    private var homeSnapshot: iTamasSettingsHomeSnapshot {
        let devices = model.pairedDeviceHistory
        let device = devices.first(where: \.isCurrent) ?? devices.first
        let connection = model.connectionModePresentation
        return iTamasSettingsHomeSnapshot(deviceID: device?.id,
            deviceName: device?.deviceName ?? "", connectionDetail: L10n.t(connection.status) + " · " + L10n.t(connection.title),
            battery: device.flatMap { model.androidBattery(for: $0.id) },
            modeTitle: selectedMode.title, version: AppInformation.version,
            pureLocalEnabled: pureLocalEnabled, pureLocalBusy: pureLocalBusy,
            callBusy: updateCallBusy, pureLocalError: pureLocalError,
            language: settings.language.rawValue)
    }

    private var pureLocalControl: some View {
        PureLocalSlideControl(enabled: pureLocalEnabled, busy: pureLocalBusy, blockedByCall: updateCallBusy) { current in
            Task { @MainActor in await setPureLocalMode(!current) }
        }
    }

    private var deviceListSection: some View {
        Section(L10n.t("Paired Device")) {
            ForEach(model.pairedDeviceHistory) { device in
                NavigationLink(value: iTamasSettingsPage.device(device.id)) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(device.deviceName)
                        Text(device.isCurrent ? L10n.t("Current device") : L10n.t("Pairings saved")).font(.caption).foregroundStyle(.secondary)
                    }.padding(.vertical, 4)
                }
            }
            link(.add, "plus.circle")
        }
    }

    @ViewBuilder
    private func deviceSections(_ id: String) -> some View {
        if let device = model.pairedDeviceHistory.first(where: { $0.id == id }) {
            Section {
                Text(device.deviceName).font(.title2.bold())
                HStack {
                    Text(L10n.t("Battery"))
                    Spacer()
                    AndroidDeviceBatteryLabel(reading: model.androidBattery(for: id))
                        .labelStyle(.titleAndIcon)
                        .foregroundStyle(.secondary)
                }
                LabeledContent(L10n.t("Bluetooth"), value: device.bluetoothOnline ? L10n.t("Online") : L10n.t("Disconnected"))
            }
            Section {
                Button(L10n.t("Forget this device"), role: .destructive) { deviceDeletionError = nil; deletingDetailDevice = device }
                    .disabled(deviceDeletionInProgress || updateCallBusy)
                    .confirmationDialog(
                        L10n.t("Forget about this device?"),
                        isPresented: Binding(get: { deletingDetailDevice != nil }, set: { if !$0 { deletingDetailDevice = nil } }),
                        titleVisibility: .visible,
                        presenting: deletingDetailDevice
                    ) { targetDevice in
                        Button(L10n.t("Forget \(targetDevice.deviceName)"), role: .destructive) {
                            performForgetDevice(targetDevice)
                        }
                        Button(L10n.t("Cancel"), role: .cancel) {}
                    }
                if let deviceDeletionError { Text(deviceDeletionError).font(.footnote).foregroundStyle(.red) }
            }
        } else {
            Section { Text(L10n.t("The native pairing record for this device has been removed.")); link(.add, "plus.circle") }
        }
    }

    private func performForgetDevice(_ device: AndroidAgentPresentation) {
        deviceDeletionInProgress = true
        Task {
            defer { deviceDeletionInProgress = false }
            do {
                try await model.forgetAndroidDevice(device.id)
                if case .device = path.last { path.removeLast() }
            } catch { deviceDeletionError = error.localizedDescription }
        }
    }

    @ViewBuilder
    private func deviceInformation(_ id: String) -> some View {
        Section(L10n.t("Device Identity")) { Text(L10n.t("Identity …\(id.suffix(8))")).font(.body.monospaced()).textSelection(.enabled) }
        if let record = VoWLANPairingRecordStore.records().first(where: { $0.agentID == id }) {
            Section {
                LabeledContent(L10n.t("Native Record"), value: String(record.id.prefix(8)))
                LabeledContent(L10n.t("Endpoints saved"), value: "\(record.endpoints.count)")
                ForEach(Array(record.endpoints.enumerated()), id: \.offset) { _, endpoint in
                    VStack(alignment: .leading, spacing: 4) {
                        Text(endpoint.host).textSelection(.enabled)
                        Text(L10n.t("Control \(endpoint.controlPort) · Audio \(endpoint.pcmPort) · \(endpoint.tls == true ? "TLS" : "Private Network Direct")"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(L10n.t("The pairing key is stored locally securely and is not displayed on the page.")).font(.footnote)
            }
        }
    }

    private var relaySections: some View {
        Group {
            Section {
                LabeledContent(L10n.t("Cloud call"), value: pureLocalEnabled ? L10n.t("Pure Local Has Blocked") : runtimePolicy.startsCloud ? L10n.t("Current Mode Enabled") : L10n.t("Not currently in use"))
                TextField("https://relay.example.com", text: $relayURL)
                    .keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled()
                    .accessibilityIdentifier("settings.relayURL")
                Button(relaySaving ? L10n.t("It is being saved…") : L10n.t("Save Relay Address Address")) { saveRelay() }
                    .disabled(pureLocalEnabled || updateCallBusy || relaySaving)
                if let message { Text(L10n.t(message)).font(.footnote).foregroundStyle(.secondary) }
            } footer: {
                Text(pureLocalEnabled ? L10n.t("Pure local mode is blocked Relay, Please turn off pure local mode first.") : L10n.t("Save address and device registration are different steps."))
            }
            cloudAudioBufferSection
            Section { link(.cloudCheck, "stethoscope") }
        }
    }

    private var cloudAudioBufferSection: some View {
        Section {
            Picker(L10n.t("Audio buffering"), selection: $cloudAudioBufferMode) {
                ForEach(CloudAudioBufferMode.allCases, id: \.rawValue) { mode in
                    Text(mode.title).tag(mode.rawValue)
                }
            }
            .accessibilityIdentifier("settings.cloudAudioBufferMode")
            .disabled(updateCallBusy)
            if cloudAudioBufferMode == "manual" {
                Picker(L10n.t("Cushion duration"), selection: $cloudAudioBufferMilliseconds) {
                    ForEach(CloudAudioBufferPolicy.manualChoices, id: \.self) { milliseconds in
                        Text(L10n.t("\(milliseconds) ms")).tag(milliseconds)
                    }
                }
                .accessibilityIdentifier("settings.cloudAudioBufferMilliseconds")
                .disabled(updateCallBusy)
            }
        } header: { Text(L10n.t("Cloud Audio")) } footer: {
            Text(L10n.t("Automatically maintain existing adaptive policies; stable prioritization 240–720 ms Buffer. Manual 720 ms Can be used for weak network testing. The larger the buffer, the more obvious the conversation wait, and the persistent disconnect cannot be resolved. Only affect cloud playback, effective from the next call; new Android sync app, old Agent This machine is valid only."))
        }
    }

    private var permissionSections: some View {
        Group {
            Section {
                LabeledContent(L10n.t("Notification Permissions"), value: notificationPermission)
                Text(L10n.t("Check local network and Bluetooth permissions in system settings.iOS No unified query interface is provided, and unconnected is not necessarily permission denied."))
                Button(L10n.t("Open iTamas System Setup"), systemImage: "gearshape") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { UIApplication.shared.open(url) }
                }
            }
            Section {
                Text(L10n.t("Android also needs to check phone, text and iTamas／Root Audio Bridge Authorization. Verify on Call Audio Bridge Two way audio."))
                link(.diagnostics, "stethoscope")
            }
        }.task { await readNotificationPermission() }
    }

    private func guideSection(_ title: String, steps: [String]) -> some View {
        Section(title) {
            ForEach(Array(steps.enumerated()), id: \.offset) { index, text in
                Label(text, systemImage: "\(index + 1).circle").padding(.vertical, 6)
            }
        }
    }

    private func selectMode(_ mode: iTamasConnectionMode) {
        guard iTamasSettingsPolicy.canSelect(mode, pureLocal: pureLocalEnabled, callBusy: updateCallBusy) else { return }
        connectionModeRaw = mode.rawValue
        model.resumeBridgeConnection(mode)
        // Mode changes do not invalidate read-only cloud diagnostic results.
    }

    private func checkLocalConnection() {
        guard !localCheckRunning, !updateCallBusy else { return }
        localCheckRunning = true
        Task { @MainActor in
            defer { localCheckRunning = false }
            model.vowlan.restartBrowsing()
            await model.vowlan.probeNow()
            localCheckDate = Date()
            localCheckStatus = VoWLANStatusCopy.text(for: model.vowlan.availability)
        }
    }

    private func saveRelay() {
        guard !pureLocalEnabled, !updateCallBusy, !relaySaving else { return }
        guard let value = iTamasSettingsPolicy.validRelayURL(relayURL) else {
            message = "Please enter full http:// Or https:// Address, no account number, password, query parameters or fragment."
            return
        }
        relaySaving = true
        VoIPPushController.shared.updateRelayURL(value)
        relayURL = VoIPPushController.shared.configuredRelayURL()
        selfTestTask?.cancel(); selfTestReport = nil; selfTestPhase = .idle
        diagnosticCloudOnline = nil
        message = L10n.t("The address is saved; please run self-check to confirm.")
        Task { @MainActor in
            defer { relaySaving = false }
            if let (api, _) = await model.readyVoWLANRoute() {
                await VoIPPushController.shared.syncRegistration(with: api)
            }
            if !pureLocalEnabled { await model.refreshCloudStatusForDiagnostics() }
        }
    }

    private func readNotificationPermission() async {
        let value = await UNUserNotificationCenter.current().notificationSettings()
        switch value.authorizationStatus {
        case .authorized: notificationPermission = L10n.t("It has allowed")
        case .provisional, .ephemeral: notificationPermission = L10n.t("Temporary Allowance")
        case .denied: notificationPermission = L10n.t("Not allowed")
        case .notDetermined: notificationPermission = L10n.t("No request yet")
        @unknown default: notificationPermission = L10n.t("Please confirm in system settings")
        }
    }

    private var voBLEStandbyHint: some View {
        Label {
            VStack(alignment: .leading, spacing: 4) {
                Text(dashboardText("VoBLE standby", "آماده‌به‌کار با بلوتوث"))
                Text(dashboardText("Calls, SMS and cellular bars use Bluetooth events. Silent audio is off. For background relay backup, select Auto.",
                    "تماس، پیامک و آنتن از بلوتوث به‌روز می‌شوند. پخش بی‌صدا خاموش است. برای پشتیبانی ریموت در پس‌زمینه، حالت خودکار را انتخاب کنید."))
                    .font(.footnote).foregroundStyle(.secondary)
            }
        } icon: { Image(systemName: "leaf.fill").foregroundStyle(.green) }
        .accessibilityIdentifier("voBLEStandby")
    }

    @ViewBuilder
    private var backgroundSection: some View {
        if model.usesVoBLEStandby {
            Section { voBLEStandbyHint }
        } else {
            Section {
                Toggle(isOn: $backgroundStandbyEnabled) { Label(L10n.t("Silent Audio Maintenance"), systemImage: "waveform") }
                    .onChange(of: backgroundStandbyEnabled) { enabled in
                        model.setBackgroundStandbyEnabled(enabled)
                    }
                    .accessibilityIdentifier("backgroundStandby")
                Text(backgroundStandbyEnabled
                     ? L10n.t("It's turned on:App Play mute audio when backstage, try to keep polling,CallKit With Push processing; will significantly increase power consumption.")
                     : L10n.t("Closed: no background mute audio, reduce power consumption;iOS Still available through PushKit Wake, but backstage polling may be hung."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            } header: {
                Text(L10n.t("Backstage Care"))
            } footer: {
                Text(L10n.t("This is the global switch, all background mute audio retention paths will stop after shutdown; will not turn off VoWLANBluetooth or Cloud Push Features."))
            }
        }
    }

    private var connectionStatusSection: some View {
        Section(L10n.t("Current Connection")) {
            LabeledContent(L10n.t("Current Mode"), value: model.connectionModePresentation.title)
            LabeledContent(L10n.t("Connection status"), value: model.connectionModePresentation.status)
            LabeledContent("VoWLAN", value: VoWLANStatusCopy.text(for: model.vowlan.availability))
            LabeledContent(
                L10n.t("Cloud Relay"),
                value: CloudRelayStatusCopy.text(pureLocal: pureLocalEnabled,
                    cloudOnline: runtimePolicy.startsCloud ? model.cloudAgentStatus?.cloudOnline : diagnosticCloudOnline,
                    usesCloudCalls: runtimePolicy.startsCloud)
            )
            if !pureLocalEnabled && !runtimePolicy.startsCloud {
                Text(L10n.t("Current call uses local link; cloud call is not enabled but can still be checked manually RelayRegister and Agent Heartbeat."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Text(model.connectionModePresentation.detail)
                .font(.footnote)
                .foregroundStyle(.secondary)
            if let connectionMessage = model.connectionMessage, !connectionMessage.isEmpty {
                Text(connectionMessage)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var networkPrefixesSection: some View {
        Section {
            // Single line input + Default enter key: press“Back”Put away the keyboard directly, multi-line input will turn the return into a newline.
            TextField(L10n.t("For example, 30.0.0.0/8, 100.64.0.0/10"), text: $networkPrefixesText)
                .keyboardType(.numbersAndPunctuation)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.done)
                .focused($networkPrefixesFocused)
                .onSubmit {
                    networkPrefixesFocused = false
                    saveNetworkPrefixes()
                }
                .accessibilityIdentifier("privateNetworkPrefixes")
            if let networkPrefixError {
                Text(networkPrefixError).font(.footnote).foregroundStyle(.red)
            } else {
                Text(L10n.t("separating multiple net segments with commas, such as 30.0.0.0/8, 100.64.0.0/10.Repair or rediscover after saving to use."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Button(L10n.t("Save Private Net Segment")) {
                networkPrefixesFocused = false
                saveNetworkPrefixes()
            }
            .accessibilityIdentifier("savePrivateNetworkPrefixes")
        } header: {
            Text(L10n.t("Private Network"))
        } footer: {
            Text(L10n.t("Built-in support 10/8the172.16/12the192.168/16the169.254/16 With 100.64/10（Tailscale）.")
                + L10n.t("Public addresses are never considered private."))
        }
    }

    private var bluetoothSection: some View {
        Section(L10n.t("Bluetooth Connection")) {
            LabeledContent("VoBLE", value: voBLEStatus)
            link(.bluetoothPair, "wave.3.right")
            Button(L10n.t("Rescan Bluetooth Agent"), systemImage: "arrow.clockwise") {
                model.vobleHub.radio.rescan()
            }
            .disabled(!runtimePolicy.startsBluetooth)
        }
    }

    private var bluetoothDiagnosticsSection: some View {
        Section(L10n.t("Bluetooth Diagnostic (Desensitized)")) {
            let diagnostics = model.vobleDiagnostics
            LabeledContent(L10n.t("Certification"), value: diagnostics.peerAuthenticated ? "By" : L10n.t("Unfinished"))
            LabeledContent("Audio Bridge", value: diagnostics.pcmReady ? L10n.t("Running") : L10n.t("Not started"))
            LabeledContent(L10n.t("Coding"), value: diagnostics.codec)
            LabeledContent(L10n.t("Send Queue"), value: L10n.t("\(diagnostics.queuedFrames) / 8 Frame"))
            LabeledContent(L10n.t("Losing frames"), value: "\(diagnostics.droppedFrames)")
            LabeledContent(L10n.t("Jitter buffer"), value: L10n.t("\(diagnostics.jitterFrames) Frame"))
            LabeledContent(L10n.t("Recent Errors"), value: diagnostics.lastError.rawValue)
            Text(L10n.t("The diagnosis will not show the number, the key,nonce, certification label or audio content."))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    private var liveActivitySection: some View {
        Section {
            Toggle(isOn: $liveActivityEnabled) {
                Label(L10n.t("Show Dynamic Island"), systemImage: "platter.filled.top.iphone")
            }
            .onChange(of: liveActivityEnabled) { enabled in
                model.setLiveActivityEnabled(enabled)
            }
        }
    }

    private var deviceOrderSection: some View {
        Section {
            ForEach(model.liveActivityOrderedAgents) { agent in
                HStack(spacing: 8) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(agent.deviceName)
                            .fixedSize(horizontal: false, vertical: true)
                        if let number = agent.phoneNumber, !number.isEmpty {
                            Text(number)
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                    }
                    Spacer(minLength: 4)
                    Button {
                        model.toggleLiveActivityAgentPin(agent.id)
                    } label: {
                        Image(systemName: LiveActivityAgentOrder.isPinned(agent.id)
                            ? "pin.fill" : "pin")
                    }
                    .buttonStyle(.borderless)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel(LiveActivityAgentOrder.isPinned(agent.id)
                        ? L10n.t("Remove the top \(agent.deviceName)") : L10n.t("Set top \(agent.deviceName)"))
                    Button {
                        model.moveLiveActivityAgent(agent.id, by: -1)
                    } label: {
                        Image(systemName: "chevron.up")
                    }
                    .buttonStyle(.borderless)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel(L10n.t("Move up \(agent.deviceName)"))
                    Button {
                        model.moveLiveActivityAgent(agent.id, by: 1)
                    } label: {
                        Image(systemName: "chevron.down")
                    }
                    .buttonStyle(.borderless)
                    .frame(minWidth: 44, minHeight: 44)
                    .accessibilityLabel(L10n.t("Downshift \(agent.deviceName)"))
                }
            }
        } header: {
            Text(L10n.t("Device display order"))
        } footer: {
            Text(L10n.t("The top is fixed in front; the rest is sorted here. 5 Turn to the next page."))
        }
    }

    private var cloudSelfTestSection: some View {
        Section {
            Button {
                startCloudSelfTest()
            } label: {
                HStack {
                    Label(L10n.t("Run cloud mode self-test"), systemImage: "stethoscope")
                    Spacer()
                    if selfTestPhase == .running {
                        ProgressView()
                    }
                }
            }
            .disabled(pureLocalEnabled || selfTestPhase == .running)

            if let report = selfTestReport {
                ForEach(report.steps) { step in
                    HStack(alignment: .top, spacing: 12) {
                        Image(systemName: selfTestSymbol(for: step.state))
                            .foregroundStyle(selfTestColor(for: step.state))
                            .frame(width: 20)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(step.title)
                                .textSelection(.enabled)
                            Text(step.detail)
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .textSelection(.enabled)
                        }
                    }
                }
                if selfTestPhase == .completed {
                    Text(report.allPassed ? L10n.t("Cloud mode self test pass") : L10n.t("Self-test not passed, please try again after failure."))
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(report.allPassed ? .green : .orange)
                    Button {
                        UIPasteboard.general.string = report.copyText
                        selfTestCopied = true
                    } label: {
                        Label(selfTestCopied ? L10n.t("Self-test results have been copied") : L10n.t("Copy the self-test results"), systemImage: "doc.on.doc")
                    }
                    .font(.footnote)
                }
            }
        } header: {
            Text(L10n.t("Cloud Connect Self Inspection"))
        } footer: {
            Text(pureLocalEnabled
                ? L10n.t("Pure local mode is turned on, access is prohibited Relay; Manual self-test after closing.")
                : L10n.t("Verify native machine in turn Push Credentials,Relay identity, device registration,Agent The record,150 Seconds heartbeat and command routing; failure step gives specific card points and will not dial or send text messages."))
        }
    }

    private func settingHint(_ text: String) -> some View {
        Text(L10n.t(text))
            .font(.footnote)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .listRowSeparator(.hidden)
    }

    private var smsSection: some View {
        Section(L10n.t("Messages")) {
            Toggle(L10n.t("Automatically copy captcha to clipboard"), isOn: $autoCopySMSCode)
            settingHint("Automatically copy verification codes from newly received text messages so you can paste them into apps and websites.")
        }
    }

    private var aboutSection: some View {
        Section(L10n.t("About")) {
            LabeledContent(L10n.t("Project"), value: "iTamas")
            LabeledContent(L10n.t("Version"), value: AppInformation.version).textSelection(.enabled)
            LabeledContent(dashboardText("Developer", "توسعه‌دهنده"), value: "ReZa Kh (RKh)")
        }
    }

    private var feedbackSection: some View {
        Section(L10n.t("Feedback")) {
            TextField(L10n.t("User description (optional)"), text: $feedbackDescription, axis: .vertical)
                .accessibilityIdentifier("settings.feedbackDescription")
                .lineLimit(2...4)
                .focused($feedbackFocusedField, equals: .description)
                .submitLabel(.done)
                .onSubmit { feedbackFocusedField = nil }
            TextField(L10n.t("Remarks (optional)"), text: $feedbackRemark, axis: .vertical)
                .lineLimit(2...4)
                .focused($feedbackFocusedField, equals: .remark)
                .submitLabel(.done)
                .onSubmit { feedbackFocusedField = nil }
            Button {
                guard !pureLocalEnabled else { return }
                feedbackFocusedField = nil
                feedbackUploading = true
                feedbackUploadStatus = L10n.t("It is being collected and uploaded…")
                Task {
                    defer { feedbackUploading = false }
                    let result = await FeedbackUploader.shared.upload(
                        trigger: "manual",
                        eventID: UUID().uuidString,
                        api: model.verboseDiagnosticsAPI,
                        model: model
                    )
                    feedbackUploadStatus = result
                }
            } label: {
                Label(feedbackUploading ? L10n.t("Self-test results have been copied") : L10n.t("Upload feedback"), systemImage: "paperplane")
            }
            .disabled(feedbackUploading || pureLocalEnabled)
            if pureLocalEnabled { Text(L10n.t("Pure local mode has blocked uploads and drafts remain.")).font(.footnote) }
            if !feedbackUploadStatus.isEmpty {
                Text(feedbackUploadStatus)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            Text(L10n.t("Only upload diagnostics manually. Check the scope of the upload to avoid including personal information in text."))
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    @MainActor
    private func setPureLocalMode(_ enabled: Bool) async {
        guard !pureLocalBusy else { return }
        selfTestTask?.cancel()
        selfTestPhase = .idle
        selfTestReport = nil
        diagnosticCloudOnline = nil
        guard !updateCallBusy else { pureLocalError = L10n.t("Can't switch pure local mode on calls"); return }
        pureLocalBusy = true; pureLocalError = nil
        defer { pureLocalBusy = false }
        if enabled {
            UserDefaults.standard.set(connectionModeRaw, forKey: "airsim.pure-local.prior-mode")
            UserDefaults.standard.set(cloudSignalingEnabled, forKey: "airsim.pure-local.prior-cloud")
            RelayEgressGate.shared.setPersistentBlocked(true)
            pureLocalEnabled = true
            guard await RelayEgressGate.shared.disableAndDrain() else {
                pureLocalError = L10n.t("Cloud connection is not empty, please try again later")
                return
            }
            cloudSignalingEnabled = false
            model.setCloudSignalingEnabled(false)
            connectionModeRaw = iTamasConnectionMode.localDual.rawValue
            model.setConnectionMode(.localDual)
        } else {
            do {
                try RelayEgressGate.shared.enableAfterRestore()
                RelayEgressGate.shared.setPersistentBlocked(false)
                pureLocalEnabled = false
                let raw = UserDefaults.standard.string(forKey: "airsim.pure-local.prior-mode") ?? iTamasConnectionMode.automatic.rawValue
                let cloud = UserDefaults.standard.object(forKey: "airsim.pure-local.prior-cloud") as? Bool ?? true
                connectionModeRaw = raw
                cloudSignalingEnabled = cloud
                model.setCloudSignalingEnabled(cloud)
                model.setConnectionMode(iTamasConnectionMode(rawValue: raw) ?? .automatic)
            } catch { pureLocalError = L10n.t("Local exit is not complete:\(error.localizedDescription)") }
        }
    }

    private var updateCallBusy: Bool {
        model.activeCall != nil || model.remoteCall != nil || model.pendingOutgoingCall != nil
    }

    private func handleUpdateCallChange() {
        if updateCallBusy { appUpdatePresentation = nil }
        else { presentManualAppUpdateIfIdle() }
    }

    private func presentManualAppUpdateIfIdle() {
        if let result = appUpdateInbox.takeIfIdle(isActive: updateViewVisible && updateScenePhase == .active,
            callBusy: updateCallBusy, hasModal: appUpdatePresentation != nil || model.errorMessage != nil) {
            appUpdatePresentation = .result(result)
        }
    }

    private func startCloudSelfTest() {
        guard !pureLocalEnabled, !RelayEgressGate.shared.isBlocked else { return }
        selfTestTask?.cancel()
        selfTestCopied = false
        selfTestPhase = .running
        selfTestReport = .initial
        selfTestTask = Task { @MainActor in
            let report = await VoIPPushController.shared.runCloudSelfTest { update in
                guard !Task.isCancelled else { return }
                selfTestReport = update
            }
            guard !Task.isCancelled else { return }
            selfTestReport = report
            selfTestPhase = .completed
            if runtimePolicy.startsCloud {
                await model.refreshCloudStatusForDiagnostics()
            } else {
                // Explicit diagnostics must not use the automatic cloud-mode fetch guard.
                let status = try? await VoIPPushController.shared.fetchCloudAgentStatusForDiagnostics(allowLocalMode: true)
                guard !Task.isCancelled, !pureLocalEnabled else { return }
                diagnosticCloudOnline = status?.cloudOnline
            }
        }
    }

    private var selectedMode: iTamasConnectionMode {
        iTamasConnectionMode(rawValue: connectionModeRaw) ?? .automatic
    }

    private var runtimePolicy: ConnectionModeRuntimePolicy {
        ConnectionModeRuntimePolicy(mode: selectedMode)
    }

    private func saveNetworkPrefixes() {
        // Treat pasted newlines in single-line input as separators.
        let invalid = networkPrefixesText
            .split { $0 == "," || $0 == ";" || $0.isWhitespace }
            .map(String.init)
            .filter { NetworkRoutePreferences.parse($0) == nil }
        guard invalid.isEmpty else {
            networkPrefixError = L10n.t("Network segment format is invalid:\(invalid.joined(separator: "the"))")
            return
        }
        NetworkRoutePreferences.save(networkPrefixesText)
        networkPrefixError = nil
        // Reload endpoint allowlists on connection; restart discovery to apply changes.
        model.vowlan.restartBrowsing()
    }

    private var voBLEStatus: String {
        switch model.vobleHub.pairingState {
        case .stopped: return runtimePolicy.startsBluetooth ? L10n.t("Not started") : L10n.t("Current mode is off")
        case .bluetoothUnavailable: return L10n.t("Bluetooth not available")
        case .scanning: return L10n.t("It is being found")
        case .connecting, .connected: return L10n.t("Being connected")
        case .authenticating: return L10n.t("Being certified")
        case .ready: return L10n.t("Certified")
        case .failed(let message): return "Failure:\(message)"
        }
    }

    private func modeIcon(_ mode: iTamasConnectionMode) -> String {
        switch mode {
        case .localDual: return "wifi.circle"
        case .vowlan: return "wifi"
        case .bluetooth: return "wave.3.right"
        case .cloud: return "cloud"
        case .automatic: return "arrow.triangle.branch"
        }
    }

    private func selfTestSymbol(for state: CloudSelfTestStepState) -> String {
        switch state {
        case .pending: return "circle"
        case .running: return "arrow.triangle.2.circlepath"
        case .passed: return "checkmark.circle.fill"
        case .failed: return "xmark.circle.fill"
        }
    }

    private func selfTestColor(for state: CloudSelfTestStepState) -> Color {
        switch state {
        case .pending: return .secondary
        case .running: return .blue
        case .passed: return .green
        case .failed: return .red
        }
    }
}

import Foundation
import SwiftUI

private struct BridgePairingScanner: UIViewControllerRepresentable {
    let onResult: (Result<String, Error>) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(onResult: onResult) }

    func makeUIViewController(context: Context) -> DataScannerViewController {
        let scanner = DataScannerViewController(recognizedDataTypes: [.barcode(symbologies: [.qr])],
            recognizesMultipleItems: false, isGuidanceEnabled: true, isHighlightingEnabled: true)
        let coordinator = context.coordinator
        scanner.delegate = coordinator
        Task { @MainActor [weak scanner] in
            guard let scanner else { return }
            do { try scanner.startScanning() }
            catch { coordinator.finish(.failure(error)) }
        }
        return scanner
    }

    func updateUIViewController(_ scanner: DataScannerViewController, context: Context) {}

    static func dismantleUIViewController(_ scanner: DataScannerViewController, coordinator: Coordinator) {
        scanner.stopScanning()
    }

    @MainActor
    final class Coordinator: NSObject, DataScannerViewControllerDelegate {
        let onResult: (Result<String, Error>) -> Void
        private var finished = false

        init(onResult: @escaping (Result<String, Error>) -> Void) { self.onResult = onResult }

        func dataScanner(_ scanner: DataScannerViewController,
                         didAdd addedItems: [RecognizedItem], allItems: [RecognizedItem]) {
            for item in addedItems {
                guard case let .barcode(barcode) = item, let value = barcode.payloadStringValue else { continue }
                scanner.stopScanning()
                finish(.success(value))
                return
            }
        }

        func dataScanner(_ scanner: DataScannerViewController,
                         becameUnavailableWithError error: DataScannerViewController.ScanningUnavailable) {
            finish(.failure(error))
        }

        func finish(_ result: Result<String, Error>) {
            guard !finished else { return }
            finished = true
            onResult(result)
        }
    }
}

@MainActor
final class FeedbackUploader {
    static let shared = FeedbackUploader()
    static let descriptionKey = "airsim.feedback-description"
    static let remarkKey = "airsim.feedback-remark"
    private static let endpoint = URL(string: "https://airsim-push.remotepilot.site/v1/feedback")!

    private init() {}

    static func permitsUpload(trigger: String) -> Bool { trigger == "manual" }

    func upload(trigger: String, eventID: String, api: iTamasAPI?, model: AppModel?) async -> String {
        // Reject before collecting Android logs or contacting either endpoint.
        guard Self.permitsUpload(trigger: trigger) else { return L10n.t("Automatic feedback upload is off, please upload manually") }
        guard !RelayEgressGate.shared.isBlocked else { return L10n.t("Pure local mode is on, feedback upload is off") }

        let snapshot: AgentFeedbackSnapshot?
        if let api {
            snapshot = try? await api.feedbackSnapshot()
        } else {
            snapshot = nil
        }
        let trace = await AgentVerboseTraceRecorder.shared.exportText(agentEvents: [])
        // Keep the newest Android rows; a prefix loses the call/crash window that
        // triggered this feedback.
        let androidLog = String((snapshot?.bridgeLog ?? "").suffix(400_000))
        let pcm = Self.pcm(from: androidLog)
        let audio = Self.audioDiagnostics(trace: trace, snapshot: snapshot)
        let mode = ConnectionModePreference.selected()
        let modeValue: String
        switch mode {
        case .vowlan, .localDual: modeValue = "vowlan"
        case .bluetooth: modeValue = "voble"
        case .cloud: modeValue = "cloud"
        case .automatic: modeValue = "auto"
        }
        let device = UIDevice.current
        let body: [String: Any] = [
            "feedback_id": UUID().uuidString,
            "trigger": trigger,
            "platform": snapshot == nil ? "iOS" : L10n.t("Both"),
            "app_version": AppInformation.version,
            "ios_version": device.systemVersion,
            "iphone_model": device.model,
            "android_model": snapshot?.model ?? "",
            "android_sdk": snapshot?.sdk ?? 0,
            "connection_mode": modeValue,
            "route": mode.title,
            "relay_status": "unknown",
            "pcm": pcm,
            "audio": audio,
            "crash": CrashDiagnosticsStore.shared.recent(),
            "error_summary": "",
            "description": UserDefaults.standard.string(forKey: Self.descriptionKey) ?? "",
            "remark": UserDefaults.standard.string(forKey: Self.remarkKey) ?? "",
            "ios_trace": String(trace.prefix(250_000)),
            "android_log": androidLog,
        ]
        guard let data = try? JSONSerialization.data(withJSONObject: body) else {
            return L10n.t("Feedback Data Generation Failure")
        }
        var request = URLRequest(url: Self.endpoint)
        request.httpMethod = "POST"
        request.timeoutInterval = 25
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = data
        do {
            let (responseData, response) = try await RelayEgressGate.shared.send(request)
            guard let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode) else {
                return L10n.t("Failed to upload (HTTP \( (response as? HTTPURLResponse)?.statusCode ?? 0))")
            }
            if let object = try? JSONSerialization.jsonObject(with: responseData) as? [String: Any],
               let url = object["url"] as? String, !url.isEmpty {
                return L10n.t("It has been uploaded:\(url)")
            }
            return L10n.t("It has been uploaded to Notion")
        } catch {
            return L10n.t("Failed to upload:\(error.localizedDescription)")
        }
    }

    private static func audioDiagnostics(trace: String, snapshot: AgentFeedbackSnapshot?) -> [String: Any] {
        let lines = trace.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        let start = lines.lastIndex { $0.contains("phase=answer_observed") } ?? 0
        let relevant = lines[start...]
        var stages: [String] = []
        var startupMilliseconds = 0
        for line in relevant {
            // Trace lines are formatted as "[APP] ... AUDIO Call Audio Launch".
            guard line.contains("AUDIO Call Audio Startup") else { continue }
            if let phase = Self.value(after: "phase=", in: line), !phase.isEmpty,
               !stages.contains(phase) { stages.append(phase) }
            let phase = Self.value(after: "phase=", in: line) ?? ""
            if phase != "stopped", phase != "failed",
               let duration = Int(Self.value(after: "duration_ms=", in: line) ?? "") {
                startupMilliseconds = max(startupMilliseconds, duration)
            }
        }
        let expected = ["answer_observed", "phone_start", "engine_ready", "agent_register",
                        "pcm_ready", "first_downlink", "agent_ready", "stopped"]
        let missing = expected.filter { !stages.contains($0) }
        let telecom = snapshot?.audio?.telecomState ?? ""
        let clientClosed = snapshot?.audio?.pcmClientClosed ?? false
        let pcmHealth = String((snapshot?.audio?.pcmHealth ?? "").prefix(500))
        let summary = L10n.t("stages=\(stages.joined(separator: ",")); missing=\(missing.joined(separator: ",")); ")
            + "telecom=\(telecom); pcm_client_closed=\(clientClosed); pcm=\(pcmHealth)"
        return [
            "stages": stages,
            "missing": missing,
            "startup_ms": startupMilliseconds,
            "pcm_client_closed": clientClosed,
            "telecom_state": telecom,
            "summary": summary,
        ]
    }

    private static func value(after marker: String, in line: String) -> String? {
        guard let range = line.range(of: marker) else { return nil }
        return line[range.upperBound...].split(whereSeparator: { $0 == " " || $0 == "\t" }).first.map(String.init)
    }

    private static func pcm(from log: String) -> [String: Any] {
        let route = value("pcm_route", in: log)
        let capture = value("pcm_capture", in: log)
        let initialized = value("pcm_initialized", in: log) == "true"
        let verified = route == "verified"
        let down = Int(value("pcm_down_peak", in: log)) ?? 0
        let up = Int(value("pcm_up_peak", in: log)) ?? 0
        let downBytes = Int(value("pcm_down_bytes", in: log)) ?? 0
        let upBytes = Int(value("pcm_up_bytes", in: log)) ?? 0
        let mode: String
        if !initialized || route.isEmpty {
            mode = "not_connected"
        } else if route == "verified" && down > 0 && up > 0 {
            mode = "vowlan_direct_full_duplex"
        } else if route == "verified" && down > 0 {
            mode = "vowlan_direct_downlink_only"
        } else if route == "verified" && up > 0 {
            mode = "vowlan_direct_uplink_only"
        } else {
            mode = "vowlan_direct_silent"
        }
        return [
            "mode": mode,
            "route": route,
            "capture_source": capture.isEmpty ? "" : "voice_downlink",
            "initialized": initialized,
            "route_verified": verified,
            "capture": capture.isEmpty ? "unverified" : capture,
            "down_peak": down,
            "up_peak": up,
            "down_bytes": downBytes,
            "up_bytes": upBytes,
            "failure": value("pcm_failure", in: log),
        ]
    }

    private static func value(_ key: String, in log: String) -> String {
        guard let expression = try? NSRegularExpression(pattern: "\\b" + NSRegularExpression.escapedPattern(for: key) + "=([^\\s]+)") else { return "" }
        let range = NSRange(log.startIndex..<log.endIndex, in: log)
        guard let match = expression.firstMatch(in: log, range: range),
              let valueRange = Range(match.range(at: 1), in: log) else { return "" }
        return String(log[valueRange])
    }
}


enum SIMCustomNameStore {
    private static func subKey(_ subID: Int) -> String { "itamas.sim.custom_name.sub.\(subID)" }
    private static func slotIndexKey(_ index: Int) -> String { "itamas.sim.custom_name.slot.\(index)" }
    private static func legacyKey(for slot: AndroidSIMSlot) -> String {
        "itamas.sim.custom_name.\(slot.subID ?? slot.slotIndex ?? -1).\(slot.id)"
    }

    static func customName(slotIndex: Int?, subID: Int?) -> String? {
        let d = UserDefaults.standard
        if let subID, subID >= 0,
           let val = d.string(forKey: subKey(subID))?.trimmingCharacters(in: .whitespacesAndNewlines),
           !val.isEmpty {
            return val
        }
        if let slotIndex, slotIndex >= 0,
           let val = d.string(forKey: slotIndexKey(slotIndex))?.trimmingCharacters(in: .whitespacesAndNewlines),
           !val.isEmpty {
            return val
        }
        return nil
    }

    static func customName(for slot: AndroidSIMSlot) -> String {
        if let canonical = customName(slotIndex: slot.slotIndex, subID: slot.subID), !canonical.isEmpty {
            return canonical
        }
        return UserDefaults.standard.string(forKey: legacyKey(for: slot))?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
    }

    static func setCustomName(_ name: String, for slot: AndroidSIMSlot) {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let d = UserDefaults.standard
        if trimmed.isEmpty {
            d.removeObject(forKey: legacyKey(for: slot))
            if let subID = slot.subID, subID >= 0 { d.removeObject(forKey: subKey(subID)) }
            if let idx = slot.slotIndex, idx >= 0 { d.removeObject(forKey: slotIndexKey(idx)) }
        } else {
            d.set(trimmed, forKey: legacyKey(for: slot))
            if let subID = slot.subID, subID >= 0 { d.set(trimmed, forKey: subKey(subID)) }
            if let idx = slot.slotIndex, idx >= 0 { d.set(trimmed, forKey: slotIndexKey(idx)) }
        }
    }

    static func displayName(for slot: AndroidSIMSlot) -> String {
        let custom = customName(for: slot)
        return custom.isEmpty ? slot.label : custom
    }
}

struct AndroidSIMNetworkSettings: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    let slot: AndroidSIMSlot
    @State private var simName: String
    @State private var networkBusy = false
    @State private var networkStatus: String?
    @State private var networkRevision = 0

    init(slot: AndroidSIMSlot) {
        self.slot = slot
        _simName = State(initialValue: SIMCustomNameStore.customName(for: slot))
    }

    private var liveSlot: AndroidSIMSlot {
        guard let agent = model.currentAndroidAgent else { return slot }
        return model.radioSlots(for: agent.id).first(where: { $0.id == slot.id && $0.subID == slot.subID }) ?? slot
    }

    var body: some View {
        let current = liveSlot
        let airplaneMode = model.androidAirplaneMode
        let noService = current.isNoService(airplaneMode: airplaneMode)
        let effectiveLevel = current.effectiveSignalLevel(airplaneMode: airplaneMode)
        let effectiveDBM = current.effectiveSignalDBM(airplaneMode: airplaneMode)
        let displayedNet = noService
            ? dashboardText("No Service", "بدون سرویس")
            : SIMPreferredNetworkStore.displayedNetwork(for: current)
        let shownPreferredMode = SIMPreferredNetworkStore.savedPreferredNetwork(for: current)
            ?? current.networkMode

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(dashboardText("SIM Label", "نام سیم‌کارت"))
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .accessibilityAddTraits(.isHeader)

                    VStack(alignment: .leading, spacing: 10) {
                        TextField(current.label, text: $simName)
                            .font(.body)
                            .onChange(of: simName) { newValue in
                                SIMCustomNameStore.setCustomName(newValue, for: current)
                                SIMCustomNameStore.setCustomName(newValue, for: slot)
                                model.objectWillChange.send()
                                Task { await model.refreshLiveActivityForSIMLabelChange() }
                            }

                        if current.signalLevel != nil || noService {
                            Divider()
                            HStack {
                                Text(dashboardText("Signal", "آنتن"))
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                Text("\(effectiveLevel)/4")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                            }
                        }

                        if let dbm = effectiveDBM {
                            Divider()
                            HStack {
                                Text(dashboardText("Strength", "قدرت سیگنال"))
                                    .foregroundStyle(.primary)
                                Spacer(minLength: 8)
                                Text("\(dbm) dBm")
                                    .foregroundStyle(.secondary)
                                    .monospacedDigit()
                                    .environment(\.layoutDirection, .leftToRight)
                            }
                        }

                        Divider()
                        HStack {
                            Text(dashboardText("Current network", "شبکهٔ فعلی"))
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Text(displayedNet)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .bridgeCard()
                }

                let _ = networkRevision
                let currentMode = shownPreferredMode ?? ""
                let modes: [(id: String, label: String)] = [
                    ("5g", "5G"),
                    ("lte", "4G / LTE"),
                    ("3g", "3G")
                ]
                let canControlNetwork = model.currentAndroidAgent.map { model.canChangeAndroidHotspot(for: $0.id) } ?? model.remoteRelay.isReadyForCommands

                VStack(alignment: .leading, spacing: 7) {
                    Text(dashboardText("Network Settings", "تنظیمات شبکه"))
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .accessibilityAddTraits(.isHeader)

                    VStack(alignment: .leading, spacing: 11) {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack(spacing: 10) {
                                DashboardIcon(symbol: "antenna.radiowaves.left.and.right", color: .blue)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(dashboardText("Network Type", "نوع شبکه"))
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(currentMode.isEmpty
                                        ? dashboardText("Select 5G, 4G or 3G", "انتخاب 5G، 4G یا 3G")
                                        : (currentMode == "LTE" ? "4G / LTE" : currentMode))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 6)
                                if networkBusy {
                                    ProgressView().controlSize(.small)
                                }
                            }

                            HStack(spacing: 8) {
                                ForEach(modes, id: \.id) { item in
                                    let selected = isPreferredNetworkSelected(item.id, current: currentMode)
                                    Button {
                                        applyPreferredNetwork(item.id, for: current)
                                    } label: {
                                        Text(item.label)
                                            .font(.caption.bold())
                                            .foregroundStyle(selected ? Color.white : Color.primary)
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 8)
                                            .background(
                                                selected ? Color.blue : Color.primary.opacity(0.07),
                                                in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                                            )
                                    }
                                    .buttonStyle(.plain)
                                    .disabled(!canControlNetwork || networkBusy || current.subID == nil)
                                }
                            }
                            .environment(\.layoutDirection, .leftToRight)

                            if let networkStatus, !networkStatus.isEmpty {
                                Text(networkStatus)
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }

                        Divider().padding(.leading, 42)

                        NavigationLink {
                            AndroidSIMAPNListView(slot: current).environmentObject(model)
                        } label: {
                            HStack(spacing: 12) {
                                DashboardIcon(symbol: "network", color: .teal)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("APN")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.primary)
                                    Text(dashboardText("Access Point Names", "نام نقاط دسترسی"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                Image(systemName: "chevron.forward")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                    .bridgeCard()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle(SIMCustomNameStore.displayName(for: current))
        .navigationBarTitleDisplayMode(.inline)
        .task(id: scenePhase == .active) {
            guard scenePhase == .active else { return }
            await model.refreshLiveSIMManagerNow()
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(3))
                guard !Task.isCancelled, scenePhase == .active else { break }
                await model.refreshLiveSIMManagerNow()
            }
        }
    }

    private func isPreferredNetworkSelected(_ mode: String, current raw: String) -> Bool {
        let current = raw.uppercased()
        if mode == "5g" { return current.contains("NR") || current.contains("5G") }
        if mode == "lte" { return (current.contains("LTE") || current.contains("4G")) && !current.contains("5G") && !current.contains("NR") }
        return ["3G", "UMTS", "HSPA", "HSDPA", "HSUPA", "WCDMA"].contains { current.contains($0) }
    }

    private func applyPreferredNetwork(_ mode: String, for targetSlot: AndroidSIMSlot) {
        guard !networkBusy, targetSlot.subID != nil else { return }
        let target = mode == "5g" ? "5G" : mode.uppercased()
        let previous = SIMPreferredNetworkStore.resolvedNetworkMode(for: targetSlot)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        SIMPreferredNetworkStore.save(target, for: targetSlot)
        networkRevision &+= 1
        model.refreshAfterPreferredNetworkChange()
        networkBusy = true
        networkStatus = nil

        Task { @MainActor in
            defer {
                networkBusy = false
                networkRevision &+= 1
            }
            do {
                _ = try await model.androidNetworkCommand("network_set", slot: targetSlot, value: mode)
                SIMPreferredNetworkStore.save(target, for: targetSlot)
                model.refreshAfterPreferredNetworkChange()
                for delayMs in [1_200, 2_200] {
                    try? await Task.sleep(for: .milliseconds(delayMs))
                    if let agentID = model.currentAndroidAgent?.id,
                       let central = model.vobleHub.session(for: agentID),
                       central.state == .ready {
                        await central.refreshDeviceInformation(preserveCachedUntilResponse: true)
                    } else if model.remoteRelay.isReadyForCommands {
                        await model.remoteRelay.refreshDeviceInformation()
                    }
                    model.refreshAfterPreferredNetworkChange()
                }
                networkStatus = dashboardText("Applied on Android", "روی اندروید اعمال شد")
            } catch {
                let msg = error.localizedDescription
                if msg.localizedCaseInsensitiveContains("connect") && !previous.isEmpty {
                    SIMPreferredNetworkStore.save(previous, for: targetSlot)
                    model.refreshAfterPreferredNetworkChange()
                }
                networkStatus = msg
            }
        }
    }
}

enum SIMPreferredNetworkStore {
    static func preferredNetworkKey(subID: Int?) -> String {
        "itamas.preferred_network.\(subID ?? -1)"
    }

    private static func slotFallbackKey(slotIndex: Int?) -> String? {
        guard let idx = slotIndex, idx >= 0 else { return nil }
        return "itamas.preferred_network.slot.\(idx)"
    }

    static func savedPreferredNetwork(for slot: AndroidSIMSlot) -> String? {
        if let sub = slot.subID, sub >= 0,
           let saved = UserDefaults.standard.string(forKey: preferredNetworkKey(subID: sub)),
           !saved.isEmpty {
            return saved
        }
        if let slotKey = slotFallbackKey(slotIndex: slot.slotIndex),
           let saved = UserDefaults.standard.string(forKey: slotKey),
           !saved.isEmpty {
            return saved
        }
        return nil
    }

    static func save(_ mode: String, for slot: AndroidSIMSlot) {
        if let sub = slot.subID, sub >= 0 {
            UserDefaults.standard.set(mode, forKey: preferredNetworkKey(subID: sub))
        }
        if let slotKey = slotFallbackKey(slotIndex: slot.slotIndex) {
            UserDefaults.standard.set(mode, forKey: slotKey)
        }
    }

    /// Authoritative network type for Dynamic Island, Lock Screen, and Control Center:
    /// always uses the iPhone's saved Preferred Network (5G / LTE / 3G) when set.
    static func resolvedNetworkMode(for slot: AndroidSIMSlot) -> String {
        if let saved = savedPreferredNetwork(for: slot), !saved.isEmpty {
            return saved
        }
        if let live = slot.networkMode, !live.isEmpty {
            return live
        }
        return ""
    }

    static func displayedNetwork(for slot: AndroidSIMSlot) -> String {
        let mode = resolvedNetworkMode(for: slot)
        return mode.isEmpty ? "—" : mode
    }
}

private struct AndroidSIMPreferredNetworkView: View {
    @EnvironmentObject private var model: AppModel
    let slot: AndroidSIMSlot
    @State private var selectedNetwork: String
    @State private var working = false
    @State private var status: String?

    init(slot: AndroidSIMSlot) {
        self.slot = slot
        let saved = SIMPreferredNetworkStore.savedPreferredNetwork(for: slot)
        _selectedNetwork = State(initialValue: saved ?? (slot.networkMode ?? ""))
    }

    var body: some View {
        let modes = ["5g", "lte", "3g"]
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(dashboardText("Preferred Network", "نوع شبکهٔ ترجیحی"))
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .accessibilityAddTraits(.isHeader)

                    VStack(alignment: .leading, spacing: 10) {
                        ForEach(Array(modes.enumerated()), id: \.element) { idx, mode in
                            if idx > 0 {
                                Divider()
                            }
                            Button {
                                applyNetwork(mode)
                            } label: {
                                HStack {
                                    Text(mode == "lte" ? "4G (LTE)" : mode.uppercased())
                                        .font(.body)
                                        .foregroundStyle(.primary)
                                    Spacer()
                                    if isSelected(mode) {
                                        Image(systemName: "checkmark")
                                            .font(.body.weight(.semibold))
                                            .foregroundStyle(.blue)
                                    }
                                }
                                .frame(maxWidth: .infinity, minHeight: 34, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .disabled(working || slot.subID == nil)
                        }
                    }
                    .bridgeCard()
                }

                if let status {
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle(dashboardText("Preferred Network", "نوع شبکهٔ ترجیحی"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if let saved = SIMPreferredNetworkStore.savedPreferredNetwork(for: slot) {
                selectedNetwork = saved
            }
        }
    }

    private func isSelected(_ mode: String) -> Bool {
        let current = selectedNetwork.uppercased()
        if mode == "5g" { return current.contains("NR") || current.contains("5G") }
        if mode == "lte" { return (current.contains("LTE") || current.contains("4G")) && !current.contains("5G") && !current.contains("NR") }
        return ["3G", "UMTS", "HSPA", "HSDPA", "HSUPA", "WCDMA"].contains { current.contains($0) }
    }

    private func applyNetwork(_ mode: String) {
        let target = mode == "5g" ? "5G" : mode.uppercased()
        let previous = selectedNetwork
        // Optimistically update the checkmark, persisted preference, Dynamic Island & Lock Screen immediately.
        selectedNetwork = target
        SIMPreferredNetworkStore.save(target, for: slot)
        model.refreshAfterPreferredNetworkChange()
        working = true
        status = nil
        Task { @MainActor in
            do {
                _ = try await model.androidNetworkCommand("network_set", slot: slot, value: mode)
                selectedNetwork = target
                SIMPreferredNetworkStore.save(target, for: slot)
                model.refreshAfterPreferredNetworkChange()
                for delayMs in [1_200, 2_200] {
                    try? await Task.sleep(for: .milliseconds(delayMs))
                    if let agentID = model.currentAndroidAgent?.id,
                       let central = model.vobleHub.session(for: agentID),
                       central.state == .ready {
                        await central.refreshDeviceInformation(preserveCachedUntilResponse: true)
                    } else if model.remoteRelay.isReadyForCommands {
                        await model.remoteRelay.refreshDeviceInformation()
                    }
                    model.refreshAfterPreferredNetworkChange()
                }
                status = dashboardText("Applied on Android", "روی اندروید اعمال شد")
            } catch {
                // Keep the selected target if Android already applied it but timed out on reply;
                // only revert on explicit non-timeout failure.
                let msg = error.localizedDescription
                if msg.localizedCaseInsensitiveContains("connect") {
                    selectedNetwork = previous
                    SIMPreferredNetworkStore.save(previous, for: slot)
                    model.refreshAfterPreferredNetworkChange()
                }
                status = msg
            }
            working = false
        }
    }
}

private struct APNProfile: Identifiable, Codable, Equatable {
    var id: String = ""
    var name: String = ""
    var apn: String = ""
    var proxy: String = ""
    var port: String = ""
    var user: String = ""
    var password: String = ""
    var mmsc: String = ""
    var type: String = ""
    var protocolName: String = ""

    enum CodingKeys: String, CodingKey {
        case id, name, apn, proxy, port, user, password, mmsc, type
        case protocolName = "protocol"
    }

    init(id: String = "", name: String = "", apn: String = "", proxy: String = "", port: String = "",
         user: String = "", password: String = "", mmsc: String = "", type: String = "", protocolName: String = "") {
        self.id = id
        self.name = name
        self.apn = apn
        self.proxy = proxy
        self.port = port
        self.user = user
        self.password = password
        self.mmsc = mmsc
        self.type = type
        self.protocolName = protocolName
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = (try? c.decode(String.self, forKey: .id)) ?? UUID().uuidString
        name = (try? c.decode(String.self, forKey: .name)) ?? ""
        apn = (try? c.decode(String.self, forKey: .apn)) ?? ""
        proxy = (try? c.decode(String.self, forKey: .proxy)) ?? ""
        port = (try? c.decode(String.self, forKey: .port)) ?? ""
        user = (try? c.decode(String.self, forKey: .user)) ?? ""
        password = (try? c.decode(String.self, forKey: .password)) ?? ""
        mmsc = (try? c.decode(String.self, forKey: .mmsc)) ?? ""
        type = (try? c.decode(String.self, forKey: .type)) ?? ""
        protocolName = (try? c.decode(String.self, forKey: .protocolName)) ?? ""
    }
}

private struct AndroidSIMAPNListView: View {
    @EnvironmentObject private var model: AppModel
    let slot: AndroidSIMSlot
    @State private var apnEntries: [APNProfile] = []
    @State private var loading = false
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if loading && apnEntries.isEmpty {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(dashboardText("Loading APNs…", "در حال بارگذاری APNها…"))
                            .foregroundStyle(.secondary)
                        Spacer(minLength: 0)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .bridgeCard()
                } else if apnEntries.isEmpty {
                    Text(dashboardText("No APNs found. Tap + to add one.", "APNای یافت نشد. برای افزودن + را بزنید."))
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .bridgeCard()
                } else {
                    VStack(alignment: .leading, spacing: 7) {
                        Text("APN")
                            .font(.caption.bold())
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 5)
                            .accessibilityAddTraits(.isHeader)

                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(apnEntries.enumerated()), id: \.element.id) { idx, entry in
                                if idx > 0 {
                                    Divider()
                                }
                                NavigationLink {
                                    AndroidSIMAPNEditView(slot: slot, profile: entry, onSaved: { loadAPNs() })
                                        .environmentObject(model)
                                } label: {
                                    HStack(spacing: 12) {
                                        DashboardIcon(symbol: "network", color: .teal)
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(entry.name.isEmpty ? entry.apn : entry.name)
                                                .font(.body)
                                                .foregroundStyle(.primary)
                                            if !entry.apn.isEmpty {
                                                Text(entry.apn)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                            }
                                        }
                                        Spacer(minLength: 8)
                                        Image(systemName: "chevron.forward")
                                            .font(.caption.weight(.semibold))
                                            .foregroundStyle(.tertiary)
                                    }
                                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .bridgeCard()
                    }
                }

                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .bridgeCard()
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle("APN")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink {
                    AndroidSIMAPNEditView(slot: slot, profile: APNProfile(), onSaved: { loadAPNs() })
                        .environmentObject(model)
                } label: {
                    Image(systemName: "plus")
                }
                .accessibilityLabel(dashboardText("Add APN", "افزودن APN"))
            }
        }
        .task { loadAPNs() }
        .refreshable { loadAPNs() }
    }

    private struct APNListEnvelope: Decodable {
        let active: String?
        let profiles: [String]?
        let entries: [APNProfile]?
    }

    private func loadAPNs() {
        loading = true
        errorMessage = nil
        Task {
            defer { loading = false }
            do {
                let raw = try await model.androidNetworkCommand("apn", slot: slot, value: ":list")
                guard let data = raw.data(using: .utf8) else { return }
                if let envelope = try? JSONDecoder().decode(APNListEnvelope.self, from: data) {
                    if let entries = envelope.entries, !entries.isEmpty {
                        apnEntries = entries
                    } else if let profiles = envelope.profiles, !profiles.isEmpty {
                        apnEntries = profiles.map { APNProfile(id: $0, name: $0, apn: $0) }
                    } else if let active = envelope.active, !active.isEmpty {
                        apnEntries = [APNProfile(id: active, name: active, apn: active)]
                    }
                } else if let decoded = try? JSONDecoder().decode([APNProfile].self, from: data) {
                    apnEntries = decoded
                }
            } catch {
                errorMessage = error.localizedDescription
            }
        }
    }
}

private struct AndroidSIMAPNEditView: View {
    @EnvironmentObject private var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let slot: AndroidSIMSlot
    @State var profile: APNProfile
    var onSaved: () -> Void
    @State private var saving = false
    @State private var status: String?

    var body: some View {
        let saveDisabled = saving || profile.apn.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(dashboardText("APN Details", "مشخصات APN"))
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .accessibilityAddTraits(.isHeader)

                    VStack(alignment: .leading, spacing: 10) {
                        Group {
                            TextField(dashboardText("Name", "نام"), text: $profile.name)
                            Divider()
                            TextField("APN", text: $profile.apn)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Divider()
                            TextField(dashboardText("Proxy", "پراکسی"), text: $profile.proxy)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Divider()
                            TextField(dashboardText("Port", "پورت"), text: $profile.port)
                                .keyboardType(.numberPad)
                            Divider()
                            TextField(dashboardText("Username", "نام کاربری"), text: $profile.user)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                        Divider()
                        Group {
                            TextField(dashboardText("Password", "رمز عبور"), text: $profile.password)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Divider()
                            TextField("MMSC", text: $profile.mmsc)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Divider()
                            TextField("APN Type", text: $profile.type)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                            Divider()
                            TextField("Protocol", text: $profile.protocolName)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                        }
                    }
                    .font(.body)
                    .bridgeCard()
                }

                Button {
                    saveAPN()
                } label: {
                    HStack {
                        Spacer()
                        if saving {
                            ProgressView()
                        } else {
                            Text(dashboardText("Save APN", "ذخیرهٔ APN"))
                                .font(.headline)
                                .foregroundStyle(saveDisabled ? Color.secondary : Color.blue)
                        }
                        Spacer()
                    }
                    .frame(maxWidth: .infinity, minHeight: 28)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(saveDisabled)
                .bridgeCard()

                if let status {
                    Text(status)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle(profile.id.isEmpty ? dashboardText("New APN", "APN جدید") : (profile.name.isEmpty ? profile.apn : profile.name))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func saveAPN() {
        saving = true
        status = nil
        Task {
            defer { saving = false }
            do {
                let encoded = (try? JSONEncoder().encode(profile)).flatMap { String(data: $0, encoding: .utf8) } ?? profile.apn
                _ = try await model.androidNetworkCommand("apn", slot: slot, value: encoded)
                status = dashboardText("Saved on Android", "روی اندروید ذخیره شد")
                onSaved()
                dismiss()
            } catch {
                status = error.localizedDescription
            }
        }
    }
}


private struct CellularWidgetTileButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? 0.955 : 1.0)
            .brightness(configuration.isPressed ? -0.02 : 0.0)
            .animation(.spring(response: 0.20, dampingFraction: 0.74), value: configuration.isPressed)
    }
}

private struct CellularSymbolBounceEffect: ViewModifier {
    let trigger: Int
    func body(content: Content) -> some View {
        if #available(iOS 17.0, *) {
            content.symbolEffect(.bounce, value: trigger)
        } else {
            content
        }
    }
}

private struct CellularControlWidgetTile: View {
    @Environment(\.colorScheme) private var colorScheme
    let title: String
    let subtitle: String?
    let symbol: String
    let accentColor: Color
    let secondaryGlow: Color
    let isOn: Bool
    let isBusy: Bool
    let canToggle: Bool
    let onToggle: () -> Void
    let onOpenDetail: (() -> Void)?

    @State private var togglePulse = 0
    @State private var iconBounce = false
    @State private var rippleExpanded = false
    @State private var rippleVisible = false
    @State private var suppressTapUntil: TimeInterval = 0

    init(
        title: String,
        subtitle: String? = nil,
        symbol: String,
        accentColor: Color,
        secondaryGlow: Color? = nil,
        isOn: Bool,
        isBusy: Bool,
        canToggle: Bool,
        onToggle: @escaping () -> Void,
        onOpenDetail: (() -> Void)? = nil
    ) {
        self.title = title
        self.subtitle = subtitle
        self.symbol = symbol
        self.accentColor = accentColor
        self.secondaryGlow = secondaryGlow ?? accentColor
        self.isOn = isOn
        self.isBusy = isBusy
        self.canToggle = canToggle
        self.onToggle = onToggle
        self.onOpenDetail = onOpenDetail
    }

    private var statusText: String {
        if isBusy {
            return dashboardText("Updating…", "در حال تغییر…")
        }
        if isOn, let subtitle, !subtitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return subtitle
        }
        return isOn ? dashboardText("On", "روشن") : dashboardText("Off", "خاموش")
    }

    var body: some View {
        let isDark = colorScheme == .dark
        let baseButton = Button {
            guard ProcessInfo.processInfo.systemUptime >= suppressTapUntil else { return }
            guard canToggle, !isBusy else { return }
            UIImpactFeedbackGenerator(style: .light).impactOccurred()
            onToggle()
        } label: {
            tileSurface
        }
        .buttonStyle(CellularWidgetTileButtonStyle())

        ZStack(alignment: .topTrailing) {
            if let onOpenDetail {
                baseButton
                    .simultaneousGesture(
                        LongPressGesture(minimumDuration: 0.38, maximumDistance: 18)
                            .onEnded { _ in
                                suppressTapUntil = ProcessInfo.processInfo.systemUptime + 0.85
                                UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                                onOpenDetail()
                            }
                    )

                if !isBusy {
                    Button {
                        suppressTapUntil = ProcessInfo.processInfo.systemUptime + 0.35
                        UIImpactFeedbackGenerator(style: .light).impactOccurred()
                        onOpenDetail()
                    } label: {
                        Image(systemName: "ellipsis")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(isOn ? accentColor : Color.secondary.opacity(0.75))
                            .frame(width: 22, height: 22)
                            .background(
                                isOn
                                    ? accentColor.opacity(isDark ? 0.24 : 0.14)
                                    : Color.primary.opacity(isDark ? 0.10 : 0.06),
                                in: Circle()
                            )
                            .overlay {
                                Circle()
                                    .strokeBorder(
                                        isOn ? accentColor.opacity(0.32) : Color.primary.opacity(0.06),
                                        lineWidth: 0.7
                                    )
                            }
                            .frame(width: 30, height: 30)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .padding(.top, 2)
                    .padding(.trailing, 2)
                    .accessibilityLabel(dashboardText("\(title) settings", "تنظیمات \(title)"))
                }
            } else {
                baseButton
            }
        }
        .onChange(of: isOn) { _ in
            fireStateAnimation()
        }
        .accessibilityElement(children: .contain)
    }

    private var tileSurface: some View {
        let isDark = colorScheme == .dark
        let offStart = Color.primary.opacity(isDark ? 0.08 : 0.045)
        let offEnd = Color.primary.opacity(isDark ? 0.05 : 0.025)
        let onStart = accentColor.opacity(isDark ? 0.30 : 0.19)
        let onEnd = secondaryGlow.opacity(isDark ? 0.12 : 0.07)
        let iconOffBg = Color.primary.opacity(isDark ? 0.15 : 0.085)
        let iconForeground: Color = isOn
            ? Color.white
            : accentColor.opacity(canToggle ? 0.96 : 0.42)
        let statusForeground: Color = isOn ? accentColor : Color.secondary
        let borderGradient = isOn
            ? LinearGradient(
                colors: [
                    accentColor.opacity(isDark ? 0.68 : 0.48),
                    secondaryGlow.opacity(isDark ? 0.30 : 0.20)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            : LinearGradient(
                colors: [
                    Color.primary.opacity(isDark ? 0.13 : 0.08),
                    Color.primary.opacity(isDark ? 0.06 : 0.04)
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )

        return ZStack(alignment: .leading) {
            if isOn {
                Circle()
                    .fill(
                        RadialGradient(
                            colors: [
                                accentColor.opacity(isDark ? 0.26 : 0.16),
                                Color.clear
                            ],
                            center: .center,
                            startRadius: 2,
                            endRadius: 40
                        )
                    )
                    .frame(width: 68, height: 68)
                    .offset(x: -10)
                    .allowsHitTesting(false)
            }

            HStack(spacing: 9) {
                ZStack {
                    Circle()
                        .stroke(
                            accentColor.opacity(rippleVisible ? (rippleExpanded ? 0.0 : 0.65) : 0.0),
                            lineWidth: 2.0
                        )
                        .frame(width: 36, height: 36)
                        .scaleEffect(rippleExpanded ? 1.42 : 0.88)

                    Circle()
                        .fill(
                            isOn
                                ? LinearGradient(
                                    colors: [accentColor, secondaryGlow.opacity(0.84)],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                                : LinearGradient(
                                    colors: [iconOffBg, iconOffBg],
                                    startPoint: .topLeading,
                                    endPoint: .bottomTrailing
                                )
                        )
                        .frame(width: 36, height: 36)
                        .overlay {
                            Circle()
                                .strokeBorder(
                                    LinearGradient(
                                        colors: [
                                            Color.white.opacity(isOn ? 0.40 : (isDark ? 0.14 : 0.45)),
                                            Color.clear
                                        ],
                                        startPoint: .topLeading,
                                        endPoint: .bottomTrailing
                                    ),
                                    lineWidth: 0.9
                                )
                        }
                        .shadow(
                            color: isOn ? accentColor.opacity(isDark ? 0.45 : 0.28) : Color.clear,
                            radius: isOn ? 6 : 0,
                            y: isOn ? 2 : 0
                        )

                    Image(systemName: symbol)
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(iconForeground)
                        .scaleEffect(iconBounce ? 1.18 : 1.0)
                        .modifier(CellularSymbolBounceEffect(trigger: togglePulse))
                }

                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold, design: .rounded))
                        .foregroundStyle(Color.primary)
                        .lineLimit(1)
                        .minimumScaleFactor(0.78)

                    HStack(spacing: 4) {
                        if isBusy {
                            ProgressView()
                                .controlSize(.mini)
                                .tint(isOn ? accentColor : Color.secondary)
                        } else if isOn {
                            Circle()
                                .fill(accentColor)
                                .frame(width: 5, height: 5)
                        }
                        Text(statusText)
                            .font(.system(size: 11, weight: .medium))
                            .foregroundStyle(statusForeground)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                }
                .padding(.trailing, onOpenDetail != nil ? 18 : 2)

                Spacer(minLength: 0)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 10)
        }
        .frame(maxWidth: .infinity, minHeight: 58, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .fill(
                    isOn
                        ? LinearGradient(colors: [onStart, onEnd], startPoint: .topLeading, endPoint: .bottomTrailing)
                        : LinearGradient(colors: [offStart, offEnd], startPoint: .topLeading, endPoint: .bottomTrailing)
                )
        )
        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 16, style: .continuous)
                .strokeBorder(borderGradient, lineWidth: isOn ? 1.15 : 0.85)
                .allowsHitTesting(false)
        }
        .shadow(
            color: isOn ? accentColor.opacity(isDark ? 0.18 : 0.10) : Color.clear,
            radius: isOn ? 8 : 0,
            y: isOn ? 3 : 0
        )
        .opacity(canToggle ? 1.0 : 0.56)
        .animation(.spring(response: 0.30, dampingFraction: 0.74), value: isOn)
        .contentShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
    }

    private func fireStateAnimation() {
        togglePulse &+= 1
        rippleVisible = true
        rippleExpanded = false
        withAnimation(.spring(response: 0.24, dampingFraction: 0.52)) {
            iconBounce = true
        }
        withAnimation(.easeOut(duration: 0.40)) {
            rippleExpanded = true
        }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(155))
            withAnimation(.spring(response: 0.26, dampingFraction: 0.68)) {
                iconBounce = false
            }
            try? await Task.sleep(for: .milliseconds(265))
            rippleVisible = false
            rippleExpanded = false
        }
    }
}

struct AndroidMobileDataSettingsView: View {
    @EnvironmentObject private var model: AppModel
    let agentID: String

    @State private var togglingData = false
    @State private var pendingDataEnabled: Bool?
    @State private var switchingSubID: Int?
    @State private var pendingDataSubID: Int?
    @State private var networkBusySlots = Set<String>()
    @State private var networkStatusBySlot: [String: String] = [:]
    @State private var networkRevision = 0

    var body: some View {
        let _ = networkRevision
        let canControl = model.canChangeAndroidHotspot(for: agentID)
        let dataEnabled = pendingDataEnabled ?? (model.androidMobileDataEnabled(for: agentID) ?? false)
        let dataSlots = model.radioSlots(for: agentID)
        let currentDataSlot = dataSlots.first(where: { $0.defaultData == true })
        let activeSubID = pendingDataSubID ?? currentDataSlot?.subID

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(dashboardText("Mobile Data Status", "وضعیت اینترنت همراه"))
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .accessibilityAddTraits(.isHeader)

                    Toggle(isOn: Binding(
                        get: { dataEnabled },
                        set: { enabled in
                            guard !togglingData else { return }
                            pendingDataEnabled = enabled
                            togglingData = true
                            Task {
                                _ = await model.changeAndroidMobileData(enabled, agentID: agentID)
                                pendingDataEnabled = nil
                                togglingData = false
                            }
                        }
                    )) {
                        HStack(spacing: 12) {
                            DashboardIcon(symbol: "antenna.radiowaves.left.and.right", color: .green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(dashboardText("Mobile Data", "اینترنت همراه"))
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                Text(dataEnabled
                                    ? dashboardText("On", "روشن")
                                    : dashboardText("Off", "خاموش"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            if togglingData {
                                Spacer(minLength: 4)
                                ProgressView().controlSize(.small)
                            }
                        }
                    }
                    .disabled(!canControl || togglingData)
                    .bridgeCard()
                }

                VStack(alignment: .leading, spacing: 7) {
                    Text(dashboardText("Default Data SIM", "سیم‌کارت اینترنت همراه"))
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .accessibilityAddTraits(.isHeader)

                    if dataSlots.isEmpty {
                        HStack(spacing: 10) {
                            Image(systemName: "simcard")
                                .foregroundStyle(.secondary)
                            Text(dashboardText("No SIM cards detected on Android.", "سیم‌کارتی روی گوشی اندروید شناسایی نشد."))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .bridgeCard()
                    } else {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(dataSlots.enumerated()), id: \.element.id) { index, slot in
                                if index > 0 {
                                    Divider().padding(.leading, 42)
                                }
                                let isSelected = (activeSubID != nil && slot.subID == activeSubID)
                                    || (activeSubID == nil && slot.defaultData == true)
                                let isSwitchingThis = switchingSubID != nil && slot.subID == switchingSubID
                                let slotTitle = CompactSIMSelectionPanel.title(for: slot)
                                let resolvedMode = SIMPreferredNetworkStore.resolvedNetworkMode(for: slot)
                                let detailParts: [String] = {
                                    var parts: [String] = []
                                    if !resolvedMode.isEmpty {
                                        parts.append(resolvedMode == "LTE" ? "4G / LTE" : resolvedMode)
                                    }
                                    if let num = slot.number?.trimmingCharacters(in: .whitespacesAndNewlines), !num.isEmpty {
                                        parts.append(num)
                                    }
                                    return parts
                                }()

                                Button {
                                    guard canControl, switchingSubID == nil, !isSelected, let sub = slot.subID else { return }
                                    UIImpactFeedbackGenerator(style: .light).impactOccurred()
                                    pendingDataSubID = sub
                                    switchingSubID = sub
                                    Task {
                                        await model.selectDataSIM(slot, agentID: agentID)
                                        pendingDataSubID = nil
                                        switchingSubID = nil
                                    }
                                } label: {
                                    HStack(spacing: 12) {
                                        DashboardIcon(
                                            symbol: "simcard.fill",
                                            color: isSelected ? .teal : .gray
                                        )
                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(slotTitle)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundStyle(.primary)
                                            if !detailParts.isEmpty {
                                                Text(detailParts.joined(separator: " · "))
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(1)
                                            }
                                        }
                                        Spacer(minLength: 8)
                                        if isSwitchingThis {
                                            ProgressView().controlSize(.small)
                                        } else if isSelected {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.title3)
                                                .foregroundStyle(.teal)
                                        } else {
                                            Image(systemName: "circle")
                                                .font(.title3)
                                                .foregroundStyle(.tertiary)
                                        }
                                    }
                                    .frame(minHeight: 42)
                                    .contentShape(Rectangle())
                                }
                                .buttonStyle(.plain)
                                .disabled(!canControl || switchingSubID != nil)
                            }
                        }
                        .bridgeCard()
                    }

                    Text(dashboardText(
                        "Synced with Default Data SIM in Cellular settings and Android mobile data.",
                        "به‌صورت خودکار با گزینه Default Data SIM در تنظیمات و سیم‌کارت اینترنت اندروید هماهنگ است."
                    ))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
                }

                if !dataSlots.isEmpty {
                    ForEach(dataSlots) { slot in
                        simNetworkAndAPNCard(
                            slot: slot,
                            isActiveDataSIM: (activeSubID != nil && slot.subID == activeSubID)
                                || (activeSubID == nil && slot.defaultData == true),
                            canControl: canControl
                        )
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle(dashboardText("Mobile Data", "اینترنت همراه"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await model.refreshPairedDeviceInformation() }
    }

    @ViewBuilder
    private func simNetworkAndAPNCard(slot: AndroidSIMSlot, isActiveDataSIM: Bool, canControl: Bool) -> some View {
        let slotTitle = CompactSIMSelectionPanel.title(for: slot)
        let currentMode = SIMPreferredNetworkStore.resolvedNetworkMode(for: slot)
        let isBusy = networkBusySlots.contains(slot.id)
        let modes: [(id: String, label: String)] = [
            ("5g", "5G"),
            ("lte", "4G"),
            ("3g", "3G")
        ]

        VStack(alignment: .leading, spacing: 7) {
            HStack(spacing: 6) {
                Text(slotTitle)
                    .font(.caption.bold())
                    .foregroundStyle(.secondary)
                if isActiveDataSIM {
                    Text(dashboardText("Active Data", "اینترنت فعال"))
                        .font(.caption2.bold())
                        .foregroundStyle(.teal)
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Color.teal.opacity(0.12), in: Capsule())
                }
            }
            .padding(.horizontal, 5)
            .accessibilityAddTraits(.isHeader)

            VStack(alignment: .leading, spacing: 11) {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(spacing: 10) {
                        DashboardIcon(symbol: "antenna.radiowaves.left.and.right", color: .blue)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(dashboardText("Network Type", "نوع شبکه"))
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(currentMode.isEmpty
                                ? dashboardText("Select 5G, 4G or 3G", "انتخاب 5G، 4G یا 3G")
                                : (currentMode == "LTE" ? "4G / LTE" : currentMode))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 6)
                        if isBusy {
                            ProgressView().controlSize(.small)
                        }
                    }

                    HStack(spacing: 8) {
                        ForEach(modes, id: \.id) { item in
                            let selected = isPreferredNetworkSelected(item.id, current: currentMode)
                            Button {
                                applyPreferredNetwork(item.id, for: slot)
                            } label: {
                                Text(item.label)
                                    .font(.caption.bold())
                                    .foregroundStyle(selected ? Color.white : Color.primary)
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                                    .background(
                                        selected ? Color.blue : Color.primary.opacity(0.07),
                                        in: RoundedRectangle(cornerRadius: 11, style: .continuous)
                                    )
                            }
                            .buttonStyle(.plain)
                            .disabled(!canControl || isBusy || slot.subID == nil)
                        }
                    }
                    .environment(\.layoutDirection, .leftToRight)

                    if let statusMsg = networkStatusBySlot[slot.id], !statusMsg.isEmpty {
                        Text(statusMsg)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                }

                Divider().padding(.leading, 42)

                NavigationLink {
                    AndroidSIMAPNListView(slot: slot).environmentObject(model)
                } label: {
                    HStack(spacing: 12) {
                        DashboardIcon(symbol: "network", color: .teal)
                        VStack(alignment: .leading, spacing: 2) {
                            Text("APN")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(.primary)
                            Text(dashboardText("Access Point Names", "نام نقاط دسترسی"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 8)
                        Image(systemName: "chevron.forward")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .frame(maxWidth: .infinity, minHeight: 36, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .bridgeCard()
        }
    }

    private func isPreferredNetworkSelected(_ mode: String, current raw: String) -> Bool {
        let current = raw.uppercased()
        if mode == "5g" { return current.contains("NR") || current.contains("5G") }
        if mode == "lte" { return (current.contains("LTE") || current.contains("4G")) && !current.contains("5G") && !current.contains("NR") }
        return ["3G", "UMTS", "HSPA", "HSDPA", "HSUPA", "WCDMA"].contains { current.contains($0) }
    }

    private func applyPreferredNetwork(_ mode: String, for slot: AndroidSIMSlot) {
        guard !networkBusySlots.contains(slot.id), slot.subID != nil else { return }
        let target = mode == "5g" ? "5G" : mode.uppercased()
        let previous = SIMPreferredNetworkStore.resolvedNetworkMode(for: slot)
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        SIMPreferredNetworkStore.save(target, for: slot)
        networkRevision &+= 1
        model.refreshAfterPreferredNetworkChange()
        networkBusySlots.insert(slot.id)
        networkStatusBySlot[slot.id] = nil

        Task { @MainActor in
            defer {
                networkBusySlots.remove(slot.id)
                networkRevision &+= 1
            }
            do {
                _ = try await model.androidNetworkCommand("network_set", slot: slot, value: mode)
                SIMPreferredNetworkStore.save(target, for: slot)
                model.refreshAfterPreferredNetworkChange()
                for delayMs in [1_200, 2_200] {
                    try? await Task.sleep(for: .milliseconds(delayMs))
                    if let central = model.vobleHub.session(for: agentID), central.state == .ready {
                        await central.refreshDeviceInformation(preserveCachedUntilResponse: true)
                    } else if model.remoteRelay.isReadyForCommands {
                        await model.remoteRelay.refreshDeviceInformation()
                    }
                    model.refreshAfterPreferredNetworkChange()
                }
                networkStatusBySlot[slot.id] = dashboardText("Applied on Android", "روی اندروید اعمال شد")
            } catch {
                let msg = error.localizedDescription
                if msg.localizedCaseInsensitiveContains("connect") && !previous.isEmpty {
                    SIMPreferredNetworkStore.save(previous, for: slot)
                    model.refreshAfterPreferredNetworkChange()
                }
                networkStatusBySlot[slot.id] = msg
            }
        }
    }
}
struct AndroidHotspotSettingsView: View {
    @EnvironmentObject private var model: AppModel
    let agentID: String
    @State private var config = AndroidHotspotConfig()
    @State private var loading = false
    @State private var saving = false
    @State private var statusMessage: String?

    var body: some View {
        let saveDisabled = loading || saving
            || config.ssid.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            || (!config.password.isEmpty && config.password.count < 8)

        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 7) {
                    Text(dashboardText("Hotspot Status", "وضعیت هات‌اسپات"))
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .accessibilityAddTraits(.isHeader)

                    Toggle(isOn: Binding(get: {
                        model.androidHotspotEnabled(for: agentID) ?? false
                    }, set: { enabled in
                        Task { _ = await model.changeAndroidHotspot(enabled, agentID: agentID) }
                    })) {
                        HStack(spacing: 12) {
                            DashboardIcon(symbol: "personalhotspot", color: .green)
                            Text(dashboardText("Hotspot", "هات‌اسپات"))
                                .font(.body)
                                .foregroundStyle(.primary)
                        }
                    }
                    .disabled(!model.canChangeAndroidHotspot(for: agentID))
                    .bridgeCard()
                }

                VStack(alignment: .leading, spacing: 7) {
                    Text(dashboardText("Hotspot Settings", "تنظیمات هات‌اسپات"))
                        .font(.caption.bold())
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 5)
                        .accessibilityAddTraits(.isHeader)

                    VStack(alignment: .leading, spacing: 12) {
                        TextField(dashboardText("Network Name (SSID)", "نام شبکه (SSID)"), text: $config.ssid)
                            .font(.body)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        Divider()

                        TextField(dashboardText("Password (min 8 chars, empty = Open)", "رمز عبور (حداقل ۸ کاراکتر، خالی = بدون رمز)"), text: $config.password)
                            .font(.body)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()

                        Divider()

                        HStack(spacing: 12) {
                            Text(dashboardText("Frequency Band", "باند فرکانسی"))
                                .font(.body)
                                .foregroundStyle(.primary)
                            Spacer(minLength: 8)
                            Picker(dashboardText("Frequency Band", "باند فرکانسی"), selection: $config.band) {
                                Text("2.4 GHz").tag(1)
                                Text("5 GHz").tag(2)
                            }
                            .pickerStyle(.segmented)
                            .frame(maxWidth: 170)
                        }

                        Divider()

                        Button {
                            saveConfig()
                        } label: {
                            HStack {
                                Text(dashboardText("Save Hotspot Settings", "ذخیره تنظیمات هات‌اسپات"))
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(saveDisabled ? Color.secondary : Color.blue)
                                Spacer()
                                if saving || loading { ProgressView() }
                            }
                            .frame(maxWidth: .infinity, minHeight: 30, alignment: .leading)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .disabled(saveDisabled)
                    }
                    .bridgeCard()
                }

                if let statusMessage {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .padding(.horizontal, 8)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color(uiColor: .systemGroupedBackground).ignoresSafeArea())
        .navigationTitle(dashboardText("Hotspot Settings", "تنظیمات هات‌اسپات"))
        .navigationBarTitleDisplayMode(.inline)
        .task { await loadConfig() }
    }

    private func loadConfig() async {
        loading = true
        defer { loading = false }
        do {
            config = try await model.fetchAndroidHotspotConfig(agentID: agentID)
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func saveConfig() {
        saving = true
        statusMessage = nil
        Task {
            defer { saving = false }
            do {
                config = try await model.saveAndroidHotspotConfig(config, agentID: agentID)
                statusMessage = dashboardText("Hotspot settings saved on Android", "تنظیمات هات‌اسپات روی اندروید ذخیره شد")
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }
}

private extension View {
    @ViewBuilder
    func settingsSoftScrollEdge() -> some View {
        if #available(iOS 26.0, *) {
            // Let the system blend scrolling content into the navigation chrome,
            // including Duo's changing safe area and accessibility settings.
            scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }
}


enum AlertsAndShortcutsPreferences {
    static let leftBehindEnabledKey = "itamas.alerts.left_behind"
    static let leftBehindDelayKey = "itamas.alerts.left_behind_delay"
    static let reconnectedEnabledKey = "itamas.alerts.reconnected"
    static let lowBatteryEnabledKey = "itamas.alerts.low_battery"
    static let lowBatteryThresholdKey = "itamas.alerts.low_battery_threshold"
    static let fullBatteryEnabledKey = "itamas.alerts.full_battery"
    static let noServiceEnabledKey = "itamas.alerts.no_service"

    static var leftBehindEnabled: Bool {
        if UserDefaults.standard.object(forKey: leftBehindEnabledKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: leftBehindEnabledKey)
    }

    static var leftBehindDelaySeconds: Int {
        let saved = UserDefaults.standard.integer(forKey: leftBehindDelayKey)
        return saved > 0 ? saved : 15
    }

    static var reconnectedEnabled: Bool {
        UserDefaults.standard.bool(forKey: reconnectedEnabledKey)
    }

    static var lowBatteryEnabled: Bool {
        if UserDefaults.standard.object(forKey: lowBatteryEnabledKey) == nil { return true }
        return UserDefaults.standard.bool(forKey: lowBatteryEnabledKey)
    }

    static var lowBatteryThreshold: Int {
        let saved = UserDefaults.standard.integer(forKey: lowBatteryThresholdKey)
        return saved > 0 ? saved : 20
    }

    static var fullBatteryEnabled: Bool {
        UserDefaults.standard.bool(forKey: fullBatteryEnabledKey)
    }

    static var noServiceEnabled: Bool {
        UserDefaults.standard.bool(forKey: noServiceEnabledKey)
    }
}

private struct SIMRingtonesSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @Binding var sim1RingtoneID: String
    @Binding var sim2RingtoneID: String
    @State private var refreshRevision = 0

    private func simTitle(slotIndex: Int) -> String {
        dashboardText("SIM \(slotIndex + 1)", "سیم‌کارت \(slotIndex + 1)")
    }

    var body: some View {
        let _ = refreshRevision
        List {
            Section {
                NavigationLink {
                    SIMRingtonePickerView(
                        title: simTitle(slotIndex: 0),
                        slotIndex: 0,
                        selectedRingtoneID: $sim1RingtoneID,
                        onCustomChanged: { refreshRevision &+= 1 }
                    )
                } label: {
                    let currentTitle = CallRingtonePreference.displayTitle(forSlot: 0, id: sim1RingtoneID)
                    HStack(spacing: 12) {
                        DashboardIcon(symbol: "simcard.fill", color: .blue)
                        Text(simTitle(slotIndex: 0))
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(currentTitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                NavigationLink {
                    SIMRingtonePickerView(
                        title: simTitle(slotIndex: 1),
                        slotIndex: 1,
                        selectedRingtoneID: $sim2RingtoneID,
                        onCustomChanged: { refreshRevision &+= 1 }
                    )
                } label: {
                    let currentTitle = CallRingtonePreference.displayTitle(forSlot: 1, id: sim2RingtoneID)
                    HStack(spacing: 12) {
                        DashboardIcon(symbol: "simcard.2.fill", color: .orange)
                        Text(simTitle(slotIndex: 1))
                            .foregroundStyle(.primary)
                        Spacer()
                        Text(currentTitle)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
            } header: {
                Text(dashboardText("Incoming Ringtone per SIM", "زنگ تماس مجزا برای هر سیم‌کارت"))
            } footer: {
                Text(dashboardText(
                    "Choose a built-in ringtone or pick your own audio file from iPhone Files for SIM 1 and SIM 2.",
                    "برای سیم‌کارت ۱ و سیم‌کارت ۲ زنگ پیش‌فرض یا آهنگ دلخواه خود را از برنامه Files آیفون انتخاب کنید."
                ))
            }
        }
        .navigationTitle(dashboardText("SIM Ringtones", "زنگ تماس سیم‌کارت‌ها"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { refreshRevision &+= 1 }
    }
}

private struct SIMRingtonePickerView: View {
    let title: String
    let slotIndex: Int
    @Binding var selectedRingtoneID: String
    var onCustomChanged: () -> Void = {}
    @State private var previewPlayer: AVAudioPlayer?
    @State private var previewingID: String?
    @State private var showingFileImporter = false
    @State private var importingCustom = false
    @State private var customError: String?
    @State private var customRevision = 0

    @ViewBuilder
    private func ringtoneRow(_ option: CallRingtonePreference.Option) -> some View {
        Button {
            let wasPreviewingSame = (previewingID == option.id && previewPlayer?.isPlaying == true)
            selectedRingtoneID = option.id
            if slotIndex == 0 {
                CallKitController.shared.applyRingtoneConfiguration(forSlot: 0)
            }
            if wasPreviewingSame {
                stopPreview()
            } else {
                previewRingtone(id: option.id)
            }
        } label: {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(dashboardText(option.englishTitle, option.persianTitle))
                        .foregroundStyle(.primary)
                    if let enSub = option.englishSubtitle, let faSub = option.persianSubtitle {
                        Text(dashboardText(enSub, faSub))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if previewingID == option.id && previewPlayer?.isPlaying == true {
                    Image(systemName: "speaker.wave.2.fill")
                        .font(.subheadline)
                        .foregroundStyle(.pink)
                }
                if selectedRingtoneID == option.id {
                    Image(systemName: "checkmark")
                        .font(.body.weight(.semibold))
                        .foregroundStyle(.blue)
                }
            }
        }
    }

    var body: some View {
        let _ = customRevision
        let customName = CallRingtonePreference.customDisplayName(forSlot: slotIndex)
        List {
            Section {
                if let customName {
                    Button {
                        let wasPreviewingSame = (previewingID == CallRingtonePreference.customOptionID && previewPlayer?.isPlaying == true)
                        selectedRingtoneID = CallRingtonePreference.customOptionID
                        CallKitController.shared.applyRingtoneConfiguration(forSlot: slotIndex)
                        if wasPreviewingSame {
                            stopPreview()
                        } else {
                            previewRingtone(id: CallRingtonePreference.customOptionID)
                        }
                    } label: {
                        HStack(spacing: 10) {
                            DashboardIcon(symbol: "music.note", color: .pink)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(customName)
                                    .foregroundStyle(.primary)
                                    .lineLimit(1)
                                Text(dashboardText("Custom audio from Files", "آهنگ انتخاب‌شده از Files"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if previewingID == CallRingtonePreference.customOptionID && previewPlayer?.isPlaying == true {
                                Image(systemName: "speaker.wave.2.fill")
                                    .font(.subheadline)
                                    .foregroundStyle(.pink)
                            }
                            if selectedRingtoneID == CallRingtonePreference.customOptionID {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.blue)
                            }
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            stopPreview()
                            CallRingtonePreference.removeCustomRingtone(forSlot: slotIndex)
                            if selectedRingtoneID == CallRingtonePreference.customOptionID {
                                selectedRingtoneID = CallRingtonePreference.defaultValue
                            }
                            CallKitController.shared.applyRingtoneConfiguration(forSlot: slotIndex)
                            customRevision &+= 1
                            onCustomChanged()
                        } label: {
                            Label(dashboardText("Remove", "حذف"), systemImage: "trash")
                        }
                    }
                }

                Button {
                    customError = nil
                    showingFileImporter = true
                } label: {
                    HStack(spacing: 10) {
                        DashboardIcon(symbol: "folder.fill.badge.plus", color: .purple)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(customName == nil
                                ? dashboardText("Choose Audio from Files", "انتخاب آهنگ از Files آیفون")
                                : dashboardText("Replace Audio from Files", "تغییر آهنگ از Files آیفون"))
                                .foregroundStyle(.primary)
                            Text(dashboardText("MP3, M4A, M4R, WAV or CAF (up to 29s)", "فرمت MP3، M4A، M4R، WAV یا CAF (تا ۲۹ ثانیه)"))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        if importingCustom {
                            ProgressView().controlSize(.small)
                        }
                    }
                }
                .disabled(importingCustom)

                if let customError {
                    Text(customError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            } header: {
                Text(dashboardText("Custom Ringtone", "زنگ دلخواه"))
            }

            Section(dashboardText("Ringtones", "زنگ‌های تماس")) {
                ForEach(CallRingtonePreference.ringtoneOptions) { option in
                    ringtoneRow(option)
                }
            }
            Section(dashboardText("Short Tones", "زنگ‌های کوتاه")) {
                ForEach(CallRingtonePreference.shortToneOptions) { option in
                    ringtoneRow(option)
                }
            }
        }
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.inline)
        .fileImporter(
            isPresented: $showingFileImporter,
            allowedContentTypes: [.audio],
            allowsMultipleSelection: false
        ) { result in
            switch result {
            case .success(let urls):
                guard let url = urls.first else { return }
                importSelectedAudio(from: url)
            case .failure(let error):
                customError = error.localizedDescription
            }
        }
        .toolbar {
            if previewPlayer?.isPlaying == true {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(dashboardText("Stop", "توقف")) {
                        stopPreview()
                    }
                }
            }
        }
        .onDisappear {
            stopPreview()
        }
    }

    private func importSelectedAudio(from url: URL) {
        stopPreview()
        importingCustom = true
        customError = nil
        let targetSlot = slotIndex
        Task.detached(priority: .userInitiated) {
            do {
                _ = try CallRingtonePreference.importCustomRingtone(from: url, forSlot: targetSlot)
                await MainActor.run {
                    importingCustom = false
                    selectedRingtoneID = CallRingtonePreference.customOptionID
                    CallKitController.shared.applyRingtoneConfiguration(forSlot: targetSlot)
                    customRevision &+= 1
                    onCustomChanged()
                    previewRingtone(id: CallRingtonePreference.customOptionID)
                }
            } catch {
                await MainActor.run {
                    importingCustom = false
                    customError = error.localizedDescription
                }
            }
        }
    }

    private func stopPreview() {
        previewPlayer?.stop()
        previewPlayer = nil
        previewingID = nil
    }

    private func previewRingtone(id: String) {
        stopPreview()
        guard let url = CallRingtonePreference.soundFileURL(forSlot: slotIndex, id: id) else {
            if id == CallRingtonePreference.defaultValue {
                AudioServicesPlaySystemSound(1005)
            }
            return
        }
        do {
            try AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try AVAudioSession.sharedInstance().setActive(true)
            let player = try AVAudioPlayer(contentsOf: url)
            player.numberOfLoops = 0
            player.volume = 0.9
            player.prepareToPlay()
            player.play()
            previewPlayer = player
            previewingID = id
        } catch {
            var soundID: SystemSoundID = 0
            if AudioServicesCreateSystemSoundID(url as CFURL, &soundID) == kAudioServicesNoError {
                AudioServicesPlaySystemSoundWithCompletion(soundID) {
                    AudioServicesDisposeSystemSoundID(soundID)
                }
            }
        }
    }
}

private struct SMSNotificationSoundPickerView: View {
    @Binding var selectedSound: String

    var body: some View {
        List {
            Section(dashboardText("Text Tone", "صدای پیامک")) {
                ForEach(IPhoneSMSNotificationSound.options) { option in
                    Button {
                        selectedSound = option.id
                        previewSound(option)
                    } label: {
                        HStack {
                            Text(dashboardText(option.englishTitle, option.persianTitle))
                                .foregroundStyle(.primary)
                            Spacer()
                            if selectedSound == option.id {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.blue)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(dashboardText("SMS notification sound", "صدای اعلان پیامک"))
        .navigationBarTitleDisplayMode(.inline)
    }

    private func previewSound(_ option: IPhoneSMSNotificationSound.Option) {
        guard let fileName = option.fileName else {
            if option.id == "system" {
                AudioServicesPlaySystemSound(1007)
            }
            return
        }
        let base = (fileName as NSString).deletingPathExtension
        let ext = (fileName as NSString).pathExtension
        guard let url = Bundle.main.url(forResource: base, withExtension: ext) else { return }
        var soundID: SystemSoundID = 0
        if AudioServicesCreateSystemSoundID(url as CFURL, &soundID) == kAudioServicesNoError {
            AudioServicesPlaySystemSoundWithCompletion(soundID) {
                AudioServicesDisposeSystemSoundID(soundID)
            }
        }
    }
}

struct FindAndroidPhoneShortcutIntent: AppIntent {
    static var title: LocalizedStringResource = "Find Android Phone"
    static var description = IntentDescription("Rings the paired Android phone loudly even if it is on Silent.")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        _ = await iTamasWidgetControlBridge.perform(action: "find_phone", expected: "", target: "ring")
        return .result()
    }
}

struct ToggleAndroidAirplaneShortcutIntent: AppIntent {
    static var title: LocalizedStringResource = "Toggle Android Airplane Mode"
    static var description = IntentDescription("Toggles Airplane Mode on the paired Android phone.")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        _ = await iTamasWidgetControlBridge.perform(action: "airplane", expected: "", target: "toggle")
        return .result()
    }
}

struct ToggleAndroidMobileDataShortcutIntent: AppIntent {
    static var title: LocalizedStringResource = "Toggle Android Mobile Data"
    static var description = IntentDescription("Toggles Mobile Data on the paired Android phone.")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        _ = await iTamasWidgetControlBridge.perform(action: "mobile_data", expected: "", target: "toggle")
        return .result()
    }
}

struct SwitchAndroidDataSIMShortcutIntent: AppIntent {
    static var title: LocalizedStringResource = "Switch Android Data SIM"
    static var description = IntentDescription("Switches the active Mobile Data SIM on the paired Android phone.")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        _ = await iTamasWidgetControlBridge.perform(action: "data_sim", expected: "", target: "next")
        return .result()
    }
}

struct ToggleAndroidHotspotShortcutIntent: AppIntent {
    static var title: LocalizedStringResource = "Toggle Android Hotspot"
    static var description = IntentDescription("Toggles Wi-Fi Hotspot on the paired Android phone.")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult {
        _ = await iTamasWidgetControlBridge.perform(action: "hotspot", expected: "", target: "toggle")
        return .result()
    }
}

struct iTamasAppShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: FindAndroidPhoneShortcutIntent(),
            phrases: [
                "Find my Android phone with \(.applicationName)",
                "Ring my Android phone in \(.applicationName)"
            ]
        )
        AppShortcut(
            intent: ToggleAndroidAirplaneShortcutIntent(),
            phrases: [
                "Toggle Android Airplane Mode in \(.applicationName)"
            ]
        )
        AppShortcut(
            intent: ToggleAndroidMobileDataShortcutIntent(),
            phrases: [
                "Toggle Android Mobile Data in \(.applicationName)"
            ]
        )
        AppShortcut(
            intent: SwitchAndroidDataSIMShortcutIntent(),
            phrases: [
                "Switch Android Data SIM in \(.applicationName)"
            ]
        )
        AppShortcut(
            intent: ToggleAndroidHotspotShortcutIntent(),
            phrases: [
                "Toggle Android Hotspot in \(.applicationName)"
            ]
        )
    }
}

private struct AlertsAndShortcutsView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(AlertsAndShortcutsPreferences.leftBehindEnabledKey) private var leftBehindEnabled = true
    @AppStorage(AlertsAndShortcutsPreferences.leftBehindDelayKey) private var leftBehindDelay = 15
    @AppStorage(AlertsAndShortcutsPreferences.reconnectedEnabledKey) private var reconnectedEnabled = false
    @AppStorage(AlertsAndShortcutsPreferences.lowBatteryEnabledKey) private var lowBatteryEnabled = true
    @AppStorage(AlertsAndShortcutsPreferences.lowBatteryThresholdKey) private var lowBatteryThreshold = 20
    @AppStorage(AlertsAndShortcutsPreferences.fullBatteryEnabledKey) private var fullBatteryEnabled = false
    @AppStorage(AlertsAndShortcutsPreferences.noServiceEnabledKey) private var noServiceEnabled = false
    @State private var testSent = false

    var body: some View {
        List {
            Section {
                Text(dashboardText(
                    "Your Android phone is in your bag, out of sight. iTamas lets you know here on the iPhone if it's getting left behind, loses signal, or its battery is low. If you wear an Apple Watch, these notices show on it too while the iPhone is locked.",
                    "گوشی اندرویدتان توی کیف است و آن را نمی‌بینید. اگر دارد جا می‌ماند، آنتنش قطع شده یا شارژش کم است، آی‌تماس همین‌جا روی آیفون خبرتان می‌کند. اگر اپل واچ دارید، این خبرها وقتی آیفون قفل است روی ساعت هم می‌آیند."
                ))
                .font(.footnote)
                .foregroundStyle(.secondary)
            }

            Section(dashboardText("Connection & Left-Behind Alerts", "هشدار اتصال و جا ماندن")) {
                Toggle(isOn: $leftBehindEnabled) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(dashboardText("Left-behind alert", "هشدار جا ماندن گوشی"))
                        Text(dashboardText(
                            "Notify if the Bluetooth link to your Android phone drops unexpectedly.",
                            "اگر ارتباط بلوتوث با گوشی اندروید به‌طور ناگهانی قطع شد، اعلان بفرستد."
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .onChange(of: leftBehindEnabled) { enabled in
                    if enabled { requestNotificationPermission() }
                    model.resetAndroidAlertCooldowns()
                }

                if leftBehindEnabled {
                    Picker(dashboardText("Alert delay", "تأخیر ارسال هشدار"), selection: $leftBehindDelay) {
                        Text(dashboardText("10 seconds", "۱۰ ثانیه")).tag(10)
                        Text(dashboardText("15 seconds", "۱۵ ثانیه")).tag(15)
                        Text(dashboardText("30 seconds", "۳۰ ثانیه")).tag(30)
                        Text(dashboardText("60 seconds", "۶۰ ثانیه")).tag(60)
                    }
                    .onChange(of: leftBehindDelay) { _ in
                        model.resetAndroidAlertCooldowns()
                    }
                }

                Toggle(isOn: $reconnectedEnabled) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(dashboardText("Reconnected alert", "اعلان اتصال مجدد"))
                        Text(dashboardText(
                            "Notify when your Android phone comes back into Bluetooth range.",
                            "وقتی گوشی اندروید دوباره در محدودهٔ بلوتوث قرار گرفت و متصل شد، خبر بدهد."
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .onChange(of: reconnectedEnabled) { enabled in
                    if enabled { requestNotificationPermission() }
                }
            }

            Section(dashboardText("Battery & Signal Alerts", "هشدارهای باتری و آنتن")) {
                Toggle(isOn: $lowBatteryEnabled) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(dashboardText("Low battery alert", "هشدار شارژ کم اندروید"))
                        Text(dashboardText(
                            "Notify when the Android phone battery drops below the threshold.",
                            "وقتی شارژ گوشی اندروید از حد تعیین‌شده کمتر شد، خبر بدهد."
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .onChange(of: lowBatteryEnabled) { enabled in
                    if enabled { requestNotificationPermission() }
                    model.resetAndroidAlertCooldowns()
                }

                if lowBatteryEnabled {
                    Picker(dashboardText("Battery threshold", "حد هشدار باتری"), selection: $lowBatteryThreshold) {
                        Text("10%").tag(10)
                        Text("15%").tag(15)
                        Text("20%").tag(20)
                        Text("25%").tag(25)
                        Text("30%").tag(30)
                    }
                    .onChange(of: lowBatteryThreshold) { _ in
                        model.resetAndroidAlertCooldowns()
                    }
                }

                Toggle(isOn: $fullBatteryEnabled) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(dashboardText("Full battery alert (100%)", "هشدار تکمیل شارژ (۱۰۰٪)"))
                        Text(dashboardText(
                            "Notify when your Android phone finishes charging to 100%.",
                            "وقتی شارژ گوشی اندروید به ۱۰۰٪ رسید، خبر بدهد."
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .onChange(of: fullBatteryEnabled) { enabled in
                    if enabled { requestNotificationPermission() }
                    model.resetAndroidAlertCooldowns()
                }

                Toggle(isOn: $noServiceEnabled) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(dashboardText("No service alert", "هشدار قطع آنتن سیم‌کارت"))
                        Text(dashboardText(
                            "Notify if all SIM cards on your Android phone lose signal while Airplane Mode is off.",
                            "اگر در حالت عادی (خاموش بودن حالت هواپیما) آنتن سیم‌کارت‌های اندروید قطع شود، هشدار بدهد."
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    }
                }
                .onChange(of: noServiceEnabled) { enabled in
                    if enabled { requestNotificationPermission() }
                    model.resetAndroidAlertCooldowns()
                }

                Button {
                    sendTestAlert()
                } label: {
                    Label(
                        testSent
                            ? dashboardText("Test alert sent", "هشدار آزمایشی ارسال شد")
                            : dashboardText("Send test alert", "ارسال هشدار آزمایشی"),
                        systemImage: testSent ? "checkmark.circle.fill" : "bell.badge"
                    )
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 8) {
                    shortcutCapabilityRow(
                        icon: "bell.and.waves.left.and.right.fill", color: .pink,
                        title: dashboardText("Find Android Phone", "پیدا کردن گوشی اندروید"),
                        subtitle: dashboardText("Ring your Android phone via Siri or Action Button", "زنگ زدن اندروید با سیری یا دکمه اکشن")
                    )
                    Divider()
                    shortcutCapabilityRow(
                        icon: "airplane", color: .orange,
                        title: dashboardText("Toggle Airplane Mode", "تغییر حالت هواپیما"),
                        subtitle: dashboardText("Turn Android Airplane Mode on or off in automations", "روشن و خاموش کردن حالت هواپیما در اتوماسیون‌ها")
                    )
                    Divider()
                    shortcutCapabilityRow(
                        icon: "antenna.radiowaves.left.and.right", color: .green,
                        title: dashboardText("Toggle Mobile Data & Switch SIM", "تغییر اینترنت همراه و سیم‌کارت دیتا"),
                        subtitle: dashboardText("Control Android Mobile Data or switch active Data SIM", "کنترل اینترنت همراه یا جابه‌جایی سیم‌کارت اینترنت")
                    )
                    Divider()
                    shortcutCapabilityRow(
                        icon: "personalhotspot", color: .blue,
                        title: dashboardText("Toggle Hotspot", "روشن/خاموش کردن هات‌اسپات"),
                        subtitle: dashboardText("Start or stop Android Wi-Fi Hotspot from Shortcuts", "روشن و خاموش کردن هات‌اسپات اندروید از Shortcuts")
                    )
                }
                .padding(.vertical, 4)

                ShortcutsLink()
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, 4)

                Button {
                    if let url = URL(string: "shortcuts://") {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Label(dashboardText("Open Apple Shortcuts", "باز کردن برنامه Shortcuts"),
                          systemImage: "square.stack.3d.up.fill")
                }

                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                } label: {
                    Label(dashboardText("Open iPhone Settings for iTamas", "باز کردن تنظیمات آیفون برای آی‌تماس"),
                          systemImage: "gear")
                }
            } header: {
                Text(dashboardText("Shortcuts & Siri", "میان‌برها و سیری"))
            } footer: {
                Text(dashboardText(
                    "Use Apple Shortcuts, Siri, Back Tap, or the Action Button to trigger iTamas actions without opening the app.",
                    "می‌توانید از طریق برنامه Apple Shortcuts، سیری، Back Tap یا دکمه اکشن آیفون، دستورهای آی‌تماس را بدون باز کردن برنامه اجرا کنید."
                ))
            }
        }
        .navigationTitle(dashboardText("Alert & Shortcuts", "هشدارها و میان‌برها"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            if leftBehindEnabled || lowBatteryEnabled || fullBatteryEnabled || noServiceEnabled || reconnectedEnabled {
                requestNotificationPermission()
            }
        }
    }

    private func shortcutCapabilityRow(icon: String, color: Color, title: String, subtitle: String) -> some View {
        HStack(spacing: 11) {
            Image(systemName: icon)
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 28, height: 28)
                .background(color, in: RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(.primary)
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private func requestNotificationPermission() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { _, _ in }
    }

    private func sendTestAlert() {
        requestNotificationPermission()
        let content = UNMutableNotificationContent()
        content.title = dashboardText("iTamas Alert Test", "آزمایش هشدار آی‌تماس")
        content.body = dashboardText(
            "Android phone alerts are active on this iPhone.",
            "هشدارهای گوشی اندروید روی این آیفون فعال هستند."
        )
        content.sound = .default
        if #available(iOS 15.0, *) {
            content.interruptionLevel = .active
        }
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1, repeats: false)
        let request = UNNotificationRequest(identifier: "itamas.alert.test", content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(request)
        testSent = true
    }
}


private struct UnknownSendersSettingsView: View {
    @EnvironmentObject private var model: AppModel
    @AppStorage(UnknownSendersPreference.filterKey) private var filterEnabled = false
    @AppStorage(UnknownSendersPreference.silenceNotificationsKey) private var silenceNotifications = false
    @AppStorage(UnknownSendersPreference.spamFilterEnabledKey) private var spamFilterEnabled = false
    @State private var spamKeywords: [String] = UnknownSendersPreference.spamKeywords()
    @State private var newKeywordInput = ""

    private func addKeyword(_ raw: String? = nil) {
        let candidate = (raw ?? newKeywordInput).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !candidate.isEmpty else { return }
        spamKeywords = UnknownSendersPreference.addSpamKeyword(candidate)
        model.refreshAttentionForSpamFilterChange()
        if raw == nil {
            newKeywordInput = ""
        }
    }

    var body: some View {
        Form {
            Section {
                Toggle(isOn: $filterEnabled) {
                    Label(
                        dashboardText("Filter Unknown Senders", "فیلتر فرستندگان ناشناس"),
                        systemImage: "line.3.horizontal.decrease.circle"
                    )
                }
            } footer: {
                Text(dashboardText(
                    "Sort messages from people who are not in your Contacts into a separate Unknown Senders list in Messages.",
                    "پیامک‌های افرادی که در مخاطبین شما ذخیره نشده‌اند را در بخش جداگانهٔ فرستندگان ناشناس در پیام‌ها دسته‌بندی می‌کند."
                ))
            }

            if filterEnabled {
                Section {
                    Toggle(isOn: $silenceNotifications) {
                        Label(
                            dashboardText("Silence Notifications", "بی‌صدا کردن اعلان‌ها"),
                            systemImage: "bell.slash"
                        )
                    }
                } footer: {
                    Text(dashboardText(
                        "Turn off notification alerts for incoming messages from unknown senders. Messages will still appear in the Unknown Senders list.",
                        "اعلان پیامک‌های ورودی از شماره‌های ناشناس را خاموش می‌کند. پیام‌ها همچنان در لیست فرستندگان ناشناس ذخیره می‌شوند."
                    ))
                }
            }

            Section {
                Toggle(isOn: $spamFilterEnabled) {
                    Label(
                        dashboardText("Filter Spam by Keywords", "فیلتر هرزنامه با کلمات دلخواه"),
                        systemImage: "exclamationmark.octagon.fill"
                    )
                }

                if spamFilterEnabled {
                    HStack(spacing: 8) {
                        TextField(
                            dashboardText("Add spam word (e.g. promo, discount)", "کلمه تبلیغاتی را وارد کنید (مثلاً: تخفیف، لغو 11)"),
                            text: $newKeywordInput
                        )
                        .submitLabel(.done)
                        .onSubmit { addKeyword() }

                        Button(dashboardText("Add", "افزودن")) {
                            addKeyword()
                        }
                        .buttonStyle(.borderedProminent)
                        .controlSize(.small)
                        .disabled(newKeywordInput.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }

                    let unusedSuggestions = UnknownSendersPreference.suggestedPersianSpamKeywords.filter { suggestion in
                        let norm = UnknownSendersPreference.normalizeForSpamMatch(suggestion)
                        return !spamKeywords.contains(where: { UnknownSendersPreference.normalizeForSpamMatch($0) == norm })
                    }
                    if !unusedSuggestions.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 7) {
                                ForEach(unusedSuggestions, id: \.self) { suggestion in
                                    Button {
                                        addKeyword(suggestion)
                                    } label: {
                                        HStack(spacing: 4) {
                                            Image(systemName: "plus")
                                                .font(.caption2.bold())
                                            Text(suggestion)
                                                .font(.caption.weight(.medium))
                                        }
                                        .foregroundStyle(.blue)
                                        .padding(.horizontal, 10)
                                        .padding(.vertical, 5)
                                        .background(Color.blue.opacity(0.10), in: Capsule())
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }

                    if spamKeywords.isEmpty {
                        Text(dashboardText(
                            "No spam keywords added yet.",
                            "هنوز هیچ کلمه کلیدی برای فیلتر هرزنامه اضافه نشده است."
                        ))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    } else {
                        ForEach(spamKeywords, id: \.self) { keyword in
                            HStack {
                                Image(systemName: "tag.slash.fill")
                                    .font(.caption)
                                    .foregroundStyle(.orange)
                                Text(keyword)
                                    .foregroundStyle(.primary)
                                Spacer()
                                Button {
                                    spamKeywords = UnknownSendersPreference.removeSpamKeyword(keyword)
                                    model.refreshAttentionForSpamFilterChange()
                                } label: {
                                    Image(systemName: "minus.circle.fill")
                                        .foregroundStyle(.red)
                                }
                                .buttonStyle(.plain)
                            }
                        }
                        .onDelete { offsets in
                            for index in offsets.sorted(by: >) where spamKeywords.indices.contains(index) {
                                spamKeywords = UnknownSendersPreference.removeSpamKeyword(spamKeywords[index])
                            }
                            model.refreshAttentionForSpamFilterChange()
                        }
                    }
                }
            } header: {
                Text(dashboardText("Spam Keyword Filter", "فیلتر هرزنامه (Spam)"))
            } footer: {
                Text(dashboardText(
                    "Messages from unknown senders containing any of these words (except OTP codes) are automatically muted and moved to the Spam section in Messages.",
                    "پیامک‌های فرستندگان ناشناس که شامل هر یک از این کلمات باشند (به‌جز پیامک‌های حاوی کد تأیید) به‌طور خودکار بی‌صدا شده و به بخش هرزنامه (Spam) در پیام‌ها منتقل می‌شوند."
                ))
            }
        }
        .formStyle(.grouped)
        .scrollContentBackground(.hidden)
        .background(PhoneBackdrop())
        .navigationTitle(dashboardText("Unknown Senders", "فرستندگان ناشناس"))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: spamFilterEnabled) { _ in
            model.refreshAttentionForSpamFilterChange()
        }
        .onAppear {
            spamKeywords = UnknownSendersPreference.spamKeywords()
        }
    }
}


private struct DashboardConnectionIconButton: View {
    let canDisconnect: Bool
    let isConnected: Bool
    let accessibilityTitle: String
    let action: () -> Void
    @State private var pulse = false

    private var tint: Color { canDisconnect ? .red : .green }

    var body: some View {
        Button(action: action) {
            ZStack {
                Circle()
                    .stroke(tint.opacity(pulse ? 0.0 : 0.45), lineWidth: 2.2)
                    .frame(width: 48, height: 48)
                    .scaleEffect(pulse ? 1.32 : 1.0)
                Circle()
                    .fill(.regularMaterial)
                    .frame(width: 48, height: 48)
                    .overlay(
                        Circle().stroke(tint.opacity(0.35), lineWidth: 1.2)
                    )
                    .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
                Image(systemName: isConnected ? "antenna.radiowaves.left.and.right" : "link")
                    .font(.system(size: 19, weight: .bold))
                    .foregroundStyle(tint)
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel(accessibilityTitle)
        .onAppear {
            withAnimation(.easeOut(duration: 1.8).repeatForever(autoreverses: false)) {
                pulse = true
            }
        }
    }
}


private struct RemoteRelayLiveStatusSection: View {
    @ObservedObject var relay: RemoteRelayController
    let onDisconnected: () -> Void

    var body: some View {
        Section {
            HStack(spacing: 12) {
                Circle()
                    .fill(
                        (relay.lastError?.contains("mismatch") == true || relay.lastError?.contains("E2EE") == true)
                            ? Color.red
                            : ((relay.isReadyForCommands && relay.e2eeVerified)
                                ? Color.green
                                : (relay.isConnected ? Color.orange : Color.secondary))
                    )
                    .frame(width: 10, height: 10)
                VStack(alignment: .leading, spacing: 2) {
                    Text(dashboardText(relay.statusTextEN, relay.statusTextFA))
                        .font(.subheadline.weight(.semibold))
                    if let err = relay.lastError, !err.isEmpty, relay.enabled && (!relay.isConnected || !relay.e2eeVerified) {
                        Text(err).font(.caption).foregroundStyle(.red)
                    }
                }
                Spacer(minLength: 4)
                if relay.isConnected, let ms = relay.pingMs {
                    Text("\(ms) ms")
                        .font(.caption.bold().monospacedDigit())
                        .foregroundStyle(ms <= 120 ? .green : (ms <= 280 ? .orange : .red))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 4)
                        .background((ms <= 120 ? Color.green : (ms <= 280 ? Color.orange : Color.red)).opacity(0.12), in: Capsule())
                        .environment(\.layoutDirection, .leftToRight)
                }
            }
            Text(dashboardText(
                "Connect Android and iPhone over the internet via your own VPS or Cloudflare Worker (AES-256-GCM end-to-end encrypted) for voice calls, SMS, live metrics, and network control.",
                "اتصال اینترنتی امن بین اندروید و آیفون از طریق سرور مجازی (VPS) یا ورکر کلادفلر شما (رمزنگاری سرتاسری AES-256-GCM) برای تماس صوتی، پیامک، آنتن و کنترل شبکه."
            ))
            .font(.footnote)
            .foregroundStyle(.secondary)

            if relay.enabled || relay.isConnected {
                Button(role: .destructive) {
                    relay.disconnect()
                    onDisconnected()
                } label: {
                    HStack {
                        Spacer()
                        Label(dashboardText("Disconnect", "قطع اتصال از سرور"), systemImage: "xmark.circle.fill")
                            .fontWeight(.semibold)
                        Spacer()
                    }
                }
            }
        }
    }
}

struct RemoteRelaySettingsView: View {
    let relay: RemoteRelayController
    @State private var enabledDraft: Bool
    @State private var urlDraft: String
    @State private var roomDraft: String
    @State private var secretDraft: String
    @State private var tokenDraft: String
    @State private var barkEnabledDraft: Bool
    @State private var barkDraft: String
    @State private var preferRemoteOnlyDraft: Bool
    @State private var statusBanner: String?
    enum ServerBackendKind: String, CaseIterable, Identifiable {
        case vps
        case cloudflareWorker
        var id: String { rawValue }
    }

    @State private var serverKind: ServerBackendKind
    @State private var testing = false
    @State private var showingQRScanner = false

    init(relay: RemoteRelayController) {
        self.relay = relay
        _serverKind = State(initialValue: relay.serverURL.lowercased().contains(".workers.dev") ? .cloudflareWorker : .vps)
        _enabledDraft = State(initialValue: relay.enabled)
        _urlDraft = State(initialValue: relay.serverURL)
        _roomDraft = State(initialValue: relay.roomID)
        _secretDraft = State(initialValue: relay.secret)
        _tokenDraft = State(initialValue: relay.authToken)
        _barkEnabledDraft = State(initialValue: relay.barkEnabled)
        _barkDraft = State(initialValue: relay.barkURL)
        _preferRemoteOnlyDraft = State(initialValue: relay.preferRemoteOnly)
    }

    var body: some View {
        Form {
            RemoteRelayLiveStatusSection(relay: relay) {
                enabledDraft = false
                statusBanner = dashboardText("Disconnected from remote server.", "اتصال از سرور از راه دور قطع شد.")
            }

            Section(dashboardText("Quick Setup", "تنظیم سریع")) {
                Button {
                    showingQRScanner = true
                } label: {
                    Label(dashboardText("Scan QR Code from Android", "اسکن بارکد QR از اندروید"), systemImage: "qrcode.viewfinder")
                }

                Button {
                    if let clip = UIPasteboard.general.string, relay.importFromShareURI(clip) {
                        syncDraftsFromRelay()
                        statusBanner = dashboardText("Imported settings from Android and connecting…", "تنظیمات از اندروید وارد شد و اتصال برقرار می‌شود…")
                    } else {
                        statusBanner = dashboardText("No valid iTamas Remote Relay link found in clipboard.", "لینک معتبر سرور از راه دور iTamas در کلیپ‌بورد یافت نشد.")
                    }
                } label: {
                    Label(dashboardText("Paste Setup Link from Android", "جای‌گذاری لینک تنظیم از اندروید"), systemImage: "doc.on.clipboard")
                }
            }

            Section {
                Picker(dashboardText("Server Type", "نوع سرور"), selection: $serverKind) {
                    Text(dashboardText("VPS Server", "سرور مجازی (VPS)")).tag(ServerBackendKind.vps)
                    Text(dashboardText("Cloudflare Worker", "ورکر کلادفلر")).tag(ServerBackendKind.cloudflareWorker)
                }
                .pickerStyle(.segmented)
                Toggle(dashboardText("Enable Remote Server", "فعال‌سازی سرور از راه دور"), isOn: $enabledDraft)
                TextField(
                    serverKind == .cloudflareWorker
                        ? "https://itamas-relay.yourname.workers.dev"
                        : "wss://relay.yourdomain.com",
                    text: $urlDraft
                )
                    .keyboardType(.URL)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .environment(\.layoutDirection, .leftToRight)
                TextField(dashboardText("Room ID", "شناسه اتاق (Room ID)"), text: $roomDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .environment(\.layoutDirection, .leftToRight)
                TextField(dashboardText("Shared Secret Key", "کلید رمزنگاری مشترک"), text: $secretDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .environment(\.layoutDirection, .leftToRight)
                TextField(dashboardText("Auth Token (optional)", "توکن سرور (اختیاری)"), text: $tokenDraft)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .environment(\.layoutDirection, .leftToRight)

                Toggle(dashboardText("Prefer Remote Only (bypass Bluetooth)", "استفاده اختصاصی از ریموت (جدا از بلوتوث)"), isOn: $preferRemoteOnlyDraft)
                    .onChange(of: preferRemoteOnlyDraft) { newVal in
                        relay.preferRemoteOnly = newVal
                    }

                Toggle(dashboardText("Bark Offline Wake Alerts", "هشدار بیدارباش آفلاین Bark"), isOn: $barkEnabledDraft)
                    .onChange(of: barkEnabledDraft) { newVal in
                        relay.barkEnabled = newVal
                        relay.syncBarkConfigToServer()
                    }
                if barkEnabledDraft {
                    TextField(dashboardText("Bark URL or Key (e.g. https://api.day.app/KEY)", "لینک یا کلید Bark (مثلاً https://api.day.app/KEY)"), text: $barkDraft)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .environment(\.layoutDirection, .leftToRight)
                }

                Button {
                    relay.applyConfig(
                        enabled: enabledDraft,
                        url: urlDraft,
                        room: roomDraft,
                        secret: secretDraft,
                        token: tokenDraft,
                        barkOn: barkEnabledDraft,
                        bark: barkDraft,
                        preferRemoteOnly: preferRemoteOnlyDraft
                    )
                    barkDraft = relay.barkURL
                    statusBanner = enabledDraft
                        ? dashboardText("Saved. Connecting to remote server…", "ذخیره شد. در حال اتصال به سرور…")
                        : dashboardText("Remote server disabled.", "سرور از راه دور غیرفعال شد.")
                } label: {
                    HStack {
                        Spacer()
                        Text(dashboardText("Save & Connect", "ذخیره و اتصال")).fontWeight(.semibold)
                        Spacer()
                    }
                }
                .buttonStyle(.borderedProminent)
            } header: {
                Text(dashboardText("Server Configuration", "پیکربندی سرور"))
            } footer: {
                if serverKind == .cloudflareWorker {
                    Text(dashboardText(
                        "No terminal needed: deploy in 1 click from the README (recommended for voice calls + SMS) or paste worker.js + KV (ITAMAS_KV) directly in the Cloudflare Dashboard, then enter your workers.dev or Custom Domain URL above.",
                        "بدون نیاز به ترمینال: با دکمه نصب ۱-کلیک در README (پیشنهادی برای تماس + پیامک) یا کپی‌پیست مستقیم worker.js + KV (ITAMAS_KV) در داشبورد کلادفلر ورکر را بسازید و آدرس workers.dev یا دامنه شخصی را بالا وارد کنید."
                    ))
                } else {
                    Text(dashboardText(
                        "HTTP/SOCKS proxies are bypassed automatically. On iOS, if a VPN app tunnel is active, add your relay domain to its Direct/Bypass rules for lowest call latency.",
                        "پراکسی‌های HTTP/SOCKS به‌صورت خودکار دور زده می‌شوند. در آیفون به دلیل محدودیت سیستم‌عامل iOS، هنگام روشن بودن فیلترشکن بهتر است دامنه سرور ریموت را در بخش Direct/Bypass برنامه VPN خود قرار دهید."
                    ))
                }
            }

            if relay.isConnected {
                Section {
                    Button {
                        testing = true
                        statusBanner = nil
                        Task {
                            defer { testing = false }
                            do {
                                let reply = try await relay.sendCommand("ping", timeout: 8)
                                statusBanner = reply.ok
                                    ? dashboardText("Ping OK · Android responded!", "تست موفق · گوشی اندروید پاسخ داد!")
                                    : dashboardText("Android returned error: \(reply.detail)", "خطا از اندروید: \(reply.detail)")
                            } catch {
                                statusBanner = error.localizedDescription
                            }
                        }
                    } label: {
                        HStack {
                            Label(dashboardText("Test Connection to Android", "تست ارتباط با اندروید"), systemImage: "bolt.horizontal.circle")
                            Spacer()
                            if testing { ProgressView() }
                        }
                    }
                    .disabled(testing)
                }
            }

            if let statusBanner, !statusBanner.isEmpty {
                Section {
                    Text(statusBanner)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(dashboardText("Remote Server", "سرور از راه دور"))
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $showingQRScanner) {
            NavigationStack {
                RemoteRelayQRScannerView { scanned in
                    showingQRScanner = false
                    if relay.importFromShareURI(scanned) {
                        syncDraftsFromRelay()
                        statusBanner = dashboardText("QR scanned! Connecting to remote server…", "بارکد با موفقیت اسکن شد! در حال اتصال به سرور…")
                    } else {
                        statusBanner = dashboardText("Invalid iTamas Remote Server QR code.", "بارکد اسکن‌شده مربوط به سرور از راه دور iTamas نیست.")
                    }
                }
                .ignoresSafeArea()
                .navigationTitle(dashboardText("Scan Android QR", "اسکن بارکد QR اندروید"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(dashboardText("Cancel", "لغو")) { showingQRScanner = false }
                    }
                }
            }
        }
    }

    private func syncDraftsFromRelay() {
        serverKind = relay.serverURL.lowercased().contains(".workers.dev") ? .cloudflareWorker : .vps
        enabledDraft = relay.enabled
        urlDraft = relay.serverURL
        roomDraft = relay.roomID
        secretDraft = relay.secret
        tokenDraft = relay.authToken
        preferRemoteOnlyDraft = relay.preferRemoteOnly
    }
}

/// Universal AVFoundation QR scanner compatible with all iOS 15+ devices.
private struct RemoteRelayQRScannerView: UIViewControllerRepresentable {
    let onScan: (String) -> Void

    func makeUIViewController(context: Context) -> ScannerVC {
        ScannerVC(onScan: onScan)
    }

    func updateUIViewController(_ uiViewController: ScannerVC, context: Context) {}

    final class ScannerVC: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
        private let onScan: (String) -> Void
        private let session = AVCaptureSession()
        private var previewLayer: AVCaptureVideoPreviewLayer?
        private var delivered = false
        private let statusLabel = UILabel()

        init(onScan: @escaping (String) -> Void) {
            self.onScan = onScan
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { fatalError() }

        override func viewDidLoad() {
            super.viewDidLoad()
            view.backgroundColor = .black
            statusLabel.textColor = .white
            statusLabel.font = .preferredFont(forTextStyle: .callout)
            statusLabel.textAlignment = .center
            statusLabel.numberOfLines = 0
            statusLabel.translatesAutoresizingMaskIntoConstraints = false
            view.addSubview(statusLabel)
            NSLayoutConstraint.activate([
                statusLabel.centerXAnchor.constraint(equalTo: view.centerXAnchor),
                statusLabel.centerYAnchor.constraint(equalTo: view.centerYAnchor),
                statusLabel.leadingAnchor.constraint(greaterThanOrEqualTo: view.leadingAnchor, constant: 24),
                statusLabel.trailingAnchor.constraint(lessThanOrEqualTo: view.trailingAnchor, constant: -24)
            ])
            checkCameraAndStart()
        }

        override func viewDidLayoutSubviews() {
            super.viewDidLayoutSubviews()
            previewLayer?.frame = view.bounds
        }

        override func viewWillDisappear(_ animated: Bool) {
            super.viewWillDisappear(animated)
            if session.isRunning {
                DispatchQueue.global(qos: .userInitiated).async { [session] in session.stopRunning() }
            }
        }

        private func checkCameraAndStart() {
            switch AVCaptureDevice.authorizationStatus(for: .video) {
            case .authorized:
                configureSession()
            case .notDetermined:
                AVCaptureDevice.requestAccess(for: .video) { [weak self] granted in
                    DispatchQueue.main.async {
                        if granted { self?.configureSession() }
                        else { self?.statusLabel.text = dashboardText("Camera permission is required to scan QR codes.", "برای اسکن بارکد QR دسترسی دوربین لازم است.") }
                    }
                }
            default:
                statusLabel.text = dashboardText("Enable Camera access for iTamas in iPhone Settings.", "لطفاً دسترسی دوربین برای iTamas را در تنظیمات آیفون فعال کنید.")
            }
        }

        private func configureSession() {
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input) else {
                statusLabel.text = dashboardText("Camera is unavailable on this device.", "دوربین در دسترس نیست.")
                return
            }
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            guard session.canAddOutput(output) else { return }
            session.addOutput(output)
            output.setMetadataObjectsDelegate(self, queue: .main)
            output.metadataObjectTypes = [.qr]

            let preview = AVCaptureVideoPreviewLayer(session: session)
            preview.videoGravity = .resizeAspectFill
            preview.frame = view.bounds
            view.layer.insertSublayer(preview, at: 0)
            previewLayer = preview
            statusLabel.text = nil

            DispatchQueue.global(qos: .userInitiated).async { [session] in
                session.startRunning()
            }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput,
                            didOutput metadataObjects: [AVMetadataObject],
                            from connection: AVCaptureConnection) {
            guard !delivered,
                  let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let value = obj.stringValue, !value.isEmpty else { return }
            delivered = true
            AudioServicesPlaySystemSound(SystemSoundID(kSystemSoundID_Vibrate))
            DispatchQueue.global(qos: .userInitiated).async { [session] in session.stopRunning() }
            onScan(value)
        }
    }
}


private struct AndroidWiFiListView: View {
    @EnvironmentObject private var model: AppModel
    let agentID: String

    @State private var wifiEnabled = false
    @State private var connectedSSID = ""
    @State private var networks: [AndroidWiFiNetwork] = []
    @State private var loading = false
    @State private var toggling = false
    @State private var connectingSSID: String?
    @State private var statusMessage: String?
    @State private var passwordPromptTarget: AndroidWiFiNetwork?
    @State private var passwordInput = ""

    var body: some View {
        List {
            Section {
                Toggle(isOn: Binding(get: { wifiEnabled }, set: { next in
                    guard !toggling else { return }
                    toggling = true
                    statusMessage = nil
                    Task {
                        let ok = await model.changeAndroidWifi(next, agentID: agentID)
                        toggling = false
                        if ok {
                            wifiEnabled = next
                            if next {
                                try? await Task.sleep(for: .milliseconds(900))
                                await refreshScan()
                            } else {
                                connectedSSID = ""
                                networks = []
                            }
                        } else {
                            statusMessage = model.errorMessage
                        }
                    }
                })) {
                    HStack(spacing: 10) {
                        DashboardIcon(symbol: "wifi", color: .blue)
                        Text(dashboardText("Wi-Fi", "وای‌فای"))
                            .font(.body)
                        if toggling { Spacer(); ProgressView() }
                    }
                }
                .disabled(!model.canChangeAndroidHotspot(for: agentID) || toggling)
            }

            if wifiEnabled {
                if !connectedSSID.isEmpty {
                    Section(dashboardText("Connected", "متصل")) {
                        let currentNet = networks.first(where: { $0.connected || $0.ssid == connectedSSID })
                        HStack(spacing: 12) {
                            Image(systemName: "checkmark.circle.fill")
                                .foregroundStyle(.green)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(connectedSSID).font(.body.weight(.medium))
                                Text(dashboardText("Connected on Android", "متصل روی گوشی اندروید"))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer()
                            if let nid = currentNet?.networkID, nid >= 0 {
                                Button(dashboardText("Forget", "فراموش"), role: .destructive) {
                                    forgetNetwork(nid)
                                }
                                .font(.caption.weight(.semibold))
                                .buttonStyle(.borderless)
                            }
                        }
                    }
                }

                Section {
                    if loading && networks.isEmpty {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text(dashboardText("Scanning nearby Wi-Fi networks…", "در حال جستجوی شبکه‌های وای‌فای…"))
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                        }
                    } else if networks.isEmpty {
                        Text(dashboardText("No Wi-Fi networks found. Pull to refresh.", "شبکه وای‌فایی پیدا نشد. برای اسکن مجدد بکشید."))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    } else {
                        ForEach(networks) { net in
                            Button {
                                handleTap(net)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: wifiSignalSymbol(level: net.level))
                                        .foregroundStyle(net.connected ? .green : .blue)
                                        .frame(width: 22)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(net.ssid)
                                            .font(.body)
                                            .foregroundStyle(.primary)
                                        HStack(spacing: 6) {
                                            if net.connected {
                                                Text(dashboardText("Connected", "متصل"))
                                                    .foregroundStyle(.green)
                                            } else if net.saved {
                                                Text(dashboardText("Saved", "ذخیره‌شده"))
                                                    .foregroundStyle(.blue)
                                            }
                                            Text("\(net.rssi) dBm")
                                                .foregroundStyle(.secondary)
                                                .environment(\.layoutDirection, .leftToRight)
                                        }
                                        .font(.caption2)
                                    }
                                    Spacer()
                                    if connectingSSID == net.ssid {
                                        ProgressView()
                                    } else {
                                        if net.secured {
                                            Image(systemName: "lock.fill")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        if net.connected {
                                            Image(systemName: "checkmark")
                                                .font(.caption.bold())
                                                .foregroundStyle(.green)
                                        }
                                    }
                                }
                            }
                            .disabled(connectingSSID != nil)
                            .swipeActions(edge: .trailing) {
                                if net.saved && net.networkID >= 0 {
                                    Button(dashboardText("Forget", "فراموش"), role: .destructive) {
                                        forgetNetwork(net.networkID)
                                    }
                                }
                                if net.secured && !net.connected {
                                    Button(dashboardText("Password", "رمز عبور")) {
                                        passwordInput = ""
                                        passwordPromptTarget = net
                                    }
                                    .tint(.blue)
                                }
                            }
                        }
                    }
                } header: {
                    HStack {
                        Text(dashboardText("Networks", "شبکه‌ها"))
                        Spacer()
                        if loading { ProgressView().controlSize(.small) }
                    }
                }
            }

            if let statusMessage, !statusMessage.isEmpty {
                Section {
                    Text(statusMessage)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
        }
        .navigationTitle(dashboardText("Wi-Fi", "وای‌فای"))
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button {
                    Task { await refreshScan() }
                } label: {
                    Image(systemName: "arrow.clockwise")
                }
                .disabled(loading)
            }
        }
        .refreshable {
            await refreshScan()
        }
        .task {
            wifiEnabled = model.androidWifiEnabled(for: agentID) ?? false
            connectedSSID = model.androidWifiSSID(for: agentID) ?? ""
            await refreshScan()
        }
        .sheet(item: $passwordPromptTarget) { net in
            NavigationStack {
                Form {
                    Section(dashboardText("Enter Password for \(net.ssid)", "رمز عبور \(net.ssid)")) {
                        SecureField(dashboardText("Wi-Fi Password", "رمز وای‌فای"), text: $passwordInput)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                    }
                    Section {
                        Button(dashboardText("Connect", "اتصال")) {
                            let pwd = passwordInput
                            passwordPromptTarget = nil
                            passwordInput = ""
                            connectTo(net, password: pwd)
                        }
                        .disabled(passwordInput.isEmpty)
                    }
                }
                .navigationTitle(net.ssid)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(L10n.t("Cancel")) {
                            passwordPromptTarget = nil
                            passwordInput = ""
                        }
                    }
                }
            }
            .presentationDetents([.medium])
        }
    }

    private func wifiSignalSymbol(level: Int) -> String {
        switch level {
        case ...1: return "wifi.exclamationmark"
        default: return "wifi"
        }
    }

    private func handleTap(_ net: AndroidWiFiNetwork) {
        if net.connected { return }
        if !net.secured || (net.saved && net.networkID >= 0) {
            connectTo(net, password: "")
        } else {
            passwordInput = ""
            passwordPromptTarget = net
        }
    }

    private func refreshScan() async {
        guard !loading else { return }
        loading = true
        statusMessage = nil
        defer { loading = false }
        do {
            let result = try await model.scanAndroidWifi(agentID: agentID)
            wifiEnabled = result.enabled
            connectedSSID = result.connectedSSID
            networks = result.networks
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func connectTo(_ net: AndroidWiFiNetwork, password: String) {
        connectingSSID = net.ssid
        statusMessage = nil
        Task {
            defer { connectingSSID = nil }
            do {
                let state = try await model.connectAndroidWifi(
                    ssid: net.ssid,
                    password: password,
                    security: net.security,
                    secured: net.secured,
                    networkID: net.networkID,
                    agentID: agentID
                )
                if state == "need_password" {
                    passwordInput = ""
                    passwordPromptTarget = net
                    statusMessage = dashboardText(
                        "Enter the password for \(net.ssid) to connect from iPhone.",
                        "برای اتصال به \(net.ssid) یک‌بار رمز وای‌فای را وارد کنید."
                    )
                    return
                }
                statusMessage = state == "connected"
                    ? dashboardText("Connected to \(net.ssid)", "به \(net.ssid) متصل شد")
                    : dashboardText("Connecting to \(net.ssid)…", "در حال اتصال به \(net.ssid)…")
                await refreshScan()
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    private func forgetNetwork(_ networkID: Int) {
        statusMessage = nil
        Task {
            do {
                try await model.forgetAndroidWifi(networkID: networkID, agentID: agentID)
                await refreshScan()
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }
}


private struct SMSAlertModePickerView: View {
    @Binding var selectedModeRaw: String

    private func color(for mode: IPhoneSMSNotificationSound.AlertMode) -> Color {
        switch mode {
        case .ringAndVibrate: return .orange
        case .vibrateOnly: return .blue
        case .silent: return .gray
        }
    }

    var body: some View {
        List {
            Section {
                ForEach(IPhoneSMSNotificationSound.AlertMode.allCases) { mode in
                    Button {
                        selectedModeRaw = mode.rawValue
                        if mode == .vibrateOnly || mode == .ringAndVibrate {
                            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
                        }
                    } label: {
                        HStack(spacing: 12) {
                            DashboardIcon(symbol: mode.systemImage, color: color(for: mode))
                            VStack(alignment: .leading, spacing: 3) {
                                Text(dashboardText(mode.englishTitle, mode.persianTitle))
                                    .font(.body)
                                    .foregroundStyle(.primary)
                                Text(dashboardText(mode.englishSubtitle, mode.persianSubtitle))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 8)
                            if selectedModeRaw == mode.rawValue {
                                Image(systemName: "checkmark")
                                    .font(.body.weight(.semibold))
                                    .foregroundStyle(.blue)
                            }
                        }
                        .padding(.vertical, 3)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            } footer: {
                Text(dashboardText(
                    "In Ring + Vibrate mode, switching iPhone to Silent automatically vibrates unless you manually select Silent here.",
                    "در حالت زنگ + ویبره، با قرار دادن آیفون روی سایلنت، اعلان خودکار روی ویبره می‌رود مگر اینکه دستی گزینه سایلنت را انتخاب کنید."
                ))
            }
        }
        .navigationTitle(dashboardText("Alert Mode", "حالت اعلان"))
        .navigationBarTitleDisplayMode(.inline)
    }
}

