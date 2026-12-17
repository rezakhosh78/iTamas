import SwiftUI
import AVFoundation
import UIKit

struct SamsungPairingView: View {
    @Environment(\.locale) private var presentationLocale

    /// This toggle only controls whether Relay/APNs registration is written.
    /// It never changes the media connection mode.
    static var defaultLocalPairingOnly: Bool {
        // VoWLAN cannot wake a suspended iOS app over HTTP. Default new
        // pairings to Relay/APNs so background call and SMS notifications work;
        // keep an explicit user opt-out and pure-local mode respected.
        if RelayEgressGate.shared.isBlocked { return true }
        let defaults = UserDefaults.standard
        guard defaults.object(forKey: CloudSignalingPreference.key) != nil else { return false }
        return !CloudSignalingPreference.isEnabled()
    }
    @EnvironmentObject private var model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @State private var localPairingOnly = SamsungPairingView.defaultLocalPairingOnly
    @StateObject private var browser = SamsungPairingBrowser()
    @State private var code = ""
    @State private var pairingServiceID: String?
    @State private var message = ""
    enum Method { case automatic, privateIP, publicDomain }
    @State private var method: Method = .automatic
    private var manual: Bool { method != .automatic }
    private var usesTLS: Bool { method == .publicDomain }
    @State private var host = ""
    @State private var port = ""
    @State private var controlPort = "443"
    @State private var pcmPort = "7593"
    @State private var pairingTask: Task<Void, Never>?
    @State private var isVisible = false

    private let scannedQR: iTamasPairingQR?

    init(initialMethod: Method = .automatic, scannedQR: iTamasPairingQR? = nil) {
        self.scannedQR = scannedQR
        _method = State(initialValue: initialMethod)
        _host = State(initialValue: scannedQR?.host ?? "")
        _code = State(initialValue: scannedQR?.code ?? "")
        _port = State(initialValue: scannedQR?.port.map { String($0) } ?? (initialMethod == .publicDomain ? "9443" : ""))
    }

    var body: some View {
        let _ = presentationLocale

        Form {
            Section {
              DisclosureGroup(L10n.t("Cloud notifications for this pairing")) {
                Toggle(isOn: $localPairingOnly) {
                    Label(L10n.t("Only this pairing is not written to the cloud"), systemImage: "wifi")
                }
                .disabled(pairingServiceID != nil || RelayEgressGate.shared.isBlocked)
                .accessibilityIdentifier("localPairingOnly")
                Text(localPairingOnly
                     ? L10n.t("This pairing only writes VoWLAN keys, not Relay/APNs. The current call media mode is not changed.")
                     : L10n.t("Additional write Relay/APNs for this pairing; only for notifications and does not change the current call media mode."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
              }
            }

            Section(L10n.t("Connecting Steps")) {
                if usesTLS {
                    Label(L10n.t("TLS forwarding for valid certificates already configured by NAS or router"), systemImage: "lock.shield")
                    Label(L10n.t("temporarily enable the paired entry and close that entry when completed"), systemImage: "network")
                } else {
                    Label(L10n.t("Connect Android to the same Wi-Fi"), systemImage: "wifi")
                    Label(L10n.t("Connect to Android Mobile Hotspot"), systemImage: "personalhotspot")
                }
                Label(L10n.t("Click on “Start One-Time Pairing” in the Android App"), systemImage: "key")
            }

            Section(L10n.t("Matchmaking")) {
                Picker(L10n.t("Matchmaking"), selection: $method) {
                    Text(L10n.t("Autodiscovery")).tag(Method.automatic)
                    Text(L10n.t("Private Network IP")).tag(Method.privateIP)
                    Text(L10n.t("Public Domain")).tag(Method.publicDomain)
                }
                .pickerStyle(.menu)
                .disabled(pairingServiceID != nil)
            }

            if usesTLS {
                Section {
                    RemoteDirectGuideEntry(context: .firstPairing)
                }
            }

            if manual {
                Section {
                    TextField(usesTLS ? L10n.t("HTTPS domain names, such as phone.example.com") : L10n.t("Android IPv4, such as 192.168.1.2 or 100.64.1.2"), text: $host)
                        .keyboardType(usesTLS ? .URL : .decimalPad)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .accessibilityIdentifier("manualPairingHost")
                    TextField(usesTLS ? L10n.t("HTTPS pairing port, such as 9443") : L10n.t("Android pair port this time"), text: $port)
                        .keyboardType(.numberPad)
                        .accessibilityIdentifier("manualPairingPort")
                    if usesTLS {
                        TextField(L10n.t("HTTPS control port"), text: $controlPort).keyboardType(.numberPad)
                            .accessibilityIdentifier("publicPairingControlPort")
                        TextField(L10n.t("TLS audio port"), text: $pcmPort).keyboardType(.numberPad)
                            .accessibilityIdentifier("publicPairingPCMPort")
                    }
                    codeField
                    Button(L10n.t("Connect and encrypt pairing"), systemImage: "lock.shield") {
                        pairingTask = Task { await pairManually() }
                    }
                    .disabled(code.count != 6 || host.isEmpty || port.isEmpty || pairingServiceID != nil)
                    if pairingServiceID != nil { ProgressView(L10n.t("Is connecting with the certification...")) }
                } header: { Text(usesTLS ? L10n.t("Public domain name pairing (experimental · HTTPS)") : L10n.t("Pair by Address")) } footer: {
                    if usesTLS {
                        Text("Fill in the domain name, no https:// or path. All three ports are TLS ports provided by NAS; pair port forward to Android this pairing window, control and audio forwarding. The certificate must be trusted and match the domain name. No need to open iTamas cloud mode.")
                    } else {
                      Text(L10n.t("Open the one-time pairing window in Android and fill in the pairing port on this page, not ADB or call port. When using Tailscale, fill in Android’s Tailscale IPv4, both ends must be connected and allow mutual access; no need to turn on iTamas Cloud Mode.")
                        + L10n.t("If a local network uses a special segment (e.g. 30.0.0.0/8）, First on the set → Connect with Device → Local Area Network and VPNAdd the segment. Pair and select VoWLAN Or auto connect mode."))
                    }
                }
                .disabled(pairingServiceID != nil)
            } else {
              Section(L10n.t("Devices found")) {
                if browser.services.isEmpty {
                    HStack {
                        ProgressView()
                        Text(browser.stateText).foregroundStyle(.secondary)
                    }
                }
                ForEach(browser.services) { service in
                    VStack(alignment: .leading, spacing: 10) {
                        Label(service.displayName, systemImage: "iphone.radiowaves.left.and.right")
                            .font(.headline)
                        codeField
                        Button(L10n.t("Crypto pairing"), systemImage: "lock.shield") {
                            pairingTask = Task { await pair(service) }
                        }
                        .buttonStyle(.borderedProminent)
                        .disabled(code.count != 6 || pairingServiceID != nil)
                    }
                    .padding(.vertical, 4)
                }
                Button(L10n.t("Rescan"), systemImage: "arrow.clockwise") {
                    browser.restart()
                }
                .disabled(pairingServiceID != nil)
                Text(L10n.t("Open a one-time pairing window on Android and allow local network access for your iPhone. Back to the App or cut back to Autodiscover will be rescanned; router isolation or VPNs that don’t support broadcasting can use manual addresses."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
              }
            }

            if !message.isEmpty {
                Section(L10n.t("The results")) { Text(L10n.t(message)) }
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(usesTLS ? L10n.t("Public Domain Matching · Experimental") : manual ? L10n.t("Pair by Address") : L10n.t("Auto-Discover Pairings"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            isVisible = true
            if RelayEgressGate.shared.isBlocked { localPairingOnly = true }
            if !manual { browser.start() }
        }
        .onChange(of: method) { value in
            if value != .automatic { browser.stop() } else { browser.start() }
            host = ""
            port = value == .publicDomain ? "9443" : ""
            code = ""
            message = ""
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background {
                browser.stop()
            } else if isVisible, phase == .active, !manual, pairingServiceID == nil {
                browser.restart()
            }
        }
        .onDisappear {
            isVisible = false
            browser.stop()
            pairingTask?.cancel()
        }
    }

    private var codeField: some View {
        TextField(L10n.t("6-digit verification code displayed on Android"), text: $code)
            .keyboardType(.numberPad)
            .textContentType(.oneTimeCode)
            .onChange(of: code) { value in
                code = String(value.filter { $0.isASCII && $0.isNumber }.prefix(6))
            }
    }

    @MainActor
    private func pairManually() async {
        pairingServiceID = "manual"
        message = L10n.t("Connecting the android matchmaking window...")
        defer { pairingServiceID = nil }
        do {
            if let scannedQR, method == .privateIP, code == scannedQR.code,
               scannedQR.expires <= Date().timeIntervalSince1970 {
                throw QRScanError.invalid
            }
            let address = try SamsungManualPairingAddress(host: host, port: port, usesTLS: usesTLS,
                controlPort: controlPort, pcmPort: pcmPort)
            message = try await VoIPPushController.shared.performAndroidPairing(localOnly: localPairingOnly) { registration, offerE2E in
                let result = try await SamsungPairingClient.pairManually(address: address, code: code,
                    registration: registration, offerE2E: offerE2E)
                try Task.checkCancellation()
                let e2e = E2EPairingKeyChange.after(localOnly: localPairingOnly, sentKey: result.e2eKey,
                                                    deviceID: registration.deviceID)
                let hadKey = (try? KeychainE2EKeyStore.shared.record(agentID: result.route.agentID)) != nil
                try await model.completeLocalPairing(agentID: result.route.agentID,
                    registration: registration, endpoint: result.route.endpoint,
                    clockOffset: result.clockOffset, e2e: e2e)
                // completeLocalPairing has committed the key change on both paths.
                let encryption = e2e?.resultSuffix(agentID: result.route.agentID, hadKey: hadKey) ?? ""
                if address.usesTLS {
                    do {
                        try await model.configureRemoteDirect(agentID: result.route.agentID, route: result.route)
                    } catch is CancellationError { throw CancellationError() }
                    catch {
                        return L10n.t("Android Crypto Pairing Success\(encryption), But the public network control entrance has not been authenticated by device, and the domain routing is not saved. Please check the control port forwarding and then‘Own Domain Name Direct’Retry:\(error.localizedDescription)")
                    }
                    if !localPairingOnly { model.setCloudSignalingEnabled(true) }
                    return L10n.t("Public Domain Matching Success\(encryption), Control entry and device identity verified. Select VoWLAN Or auto mode and select this device; audio ports need to be verified during actual calls.")
                }
                try await model.vowlan.installManualRoute(result.route)
                if !localPairingOnly { model.setCloudSignalingEnabled(true) }
                let paired = L10n.t("Matchmaking success") + encryption
                // Tailscale/5G can need a moment before the control port is
                // reachable after the pairing window closes.
                for attempt in 0..<3 {
                    if model.vowlan.availability.isOnlineForDisplay {
                        return L10n.t("\(paired), Direct connection gateway is certified.Select VoWLAN Or after automatic connection mode can be used for calls and SMS.")
                    }
                    guard attempt < 2 else { break }
                    try? await Task.sleep(for: .milliseconds(400))
                    await model.vowlan.probeNow()
                }
                return L10n.t("\(paired), The address is saved, but the direct gateway is not available.Tailscale Access Rules and Android Audio Bridge; will not fall back write Relay.")
            }
        } catch is CancellationError {
            message = L10n.t("Unconnected")
        } catch {
            message = error.localizedDescription
        }
    }

    @MainActor
    private func pair(_ service: SamsungPairingService) async {
        pairingServiceID = service.id
        message = localPairingOnly
            ? L10n.t("Is encrypting and writing a VoWLAN local key...")
            : L10n.t("Encrypting and writing to Android Agent...")
#if DEBUG
        print(String(describing: "[iTamas Pair] claim_started session=\(service.sessionID)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: L10n.t("[external text]"), options: .regularExpression))
#endif
        defer { pairingServiceID = nil }
        do {
            message = try await VoIPPushController.shared.performAndroidPairing(
                localOnly: localPairingOnly
            ) { registration, offerE2E in
                let paired = try await SamsungPairingClient.pairDevice(
                        service: service,
                        code: code,
                        registration: registration,
                        offerE2E: offerE2E
                    )
                let e2e = E2EPairingKeyChange.after(localOnly: localPairingOnly, sentKey: paired.e2eKey,
                                                    deviceID: registration.deviceID)
                let hadKey = (try? KeychainE2EKeyStore.shared.record(agentID: paired.agentID)) != nil
                try await model.completeLocalPairing(agentID: paired.agentID, registration: registration, e2e: e2e)
                if !localPairingOnly { model.setCloudSignalingEnabled(true) }
                return model.localDevices.api(for: paired.agentID) == nil
                    ? E2EPairingKeyChange.waitingMessage(keySent: paired.e2eKey != nil)
                    : paired.message + (e2e?.resultSuffix(agentID: paired.agentID, hadKey: hadKey) ?? "")
            }
#if DEBUG
            print(String(describing: "[iTamas Pair] claim_completed session=\(service.sessionID)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: L10n.t("[external text]"), options: .regularExpression))
#endif
        } catch is CancellationError {
            message = L10n.t("Unconnected")
        } catch {
            message = L10n.t("Matchmaking fails:\(error.localizedDescription)")
#if DEBUG
            print(String(describing: "[iTamas Pair] claim_failed session=\(service.sessionID) error=\(String(describing: type(of: error)))").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: L10n.t("[external text]"), options: .regularExpression))
#endif
        }
    }
}


/// Contextual help only: reading the guide never writes pairing or route settings.
enum RemoteDirectGuideContext: String, CaseIterable, Identifiable {
    case firstPairing = "First Remote Pairing"
    case existingDevice = "Paired Device"
    var id: Self { self }
}

struct RemoteDirectGuideEntry: View {
    @Environment(\.locale) private var presentationLocale

    let context: RemoteDirectGuideContext
    @State private var showingGuide = false
    @State private var detent: PresentationDetent = .large

    var body: some View {
        let _ = presentationLocale

        Button {
            detent = .large
            showingGuide = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "book.closed")
                    .font(.title3)
                    .foregroundStyle(Color.accentColor)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 4) {
                    Text(L10n.t("Use the tutorial")).foregroundStyle(.primary)
                    Text(L10n.t("Prepare conditions, port forwarding and pairing steps"))
                        .font(.footnote).foregroundStyle(.secondary)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(.tertiary)
                    .accessibilityHidden(true)
            }
            .frame(minHeight: 44)
            .contentShape(Rectangle())
        }
        .accessibilityIdentifier("remoteDirectGuide")
        .sheet(isPresented: $showingGuide) {
            RemoteDirectGuideView(context: context)
                .presentationDetents([.medium, .large], selection: $detent)
                .presentationDragIndicator(.visible)
        }
    }
}

struct RemoteDirectGuideView: View {
    @Environment(\.locale) private var presentationLocale

    @Environment(\.dismiss) private var dismiss
    @State private var context: RemoteDirectGuideContext
    @State private var copied = false
    private let embedded: Bool

    init(context: RemoteDirectGuideContext, embedded: Bool = false) {
        self.embedded = embedded
        _context = State(initialValue: context)
    }

    private var firstPairing: Bool { context == .firstPairing }

    var body: some View {
        if embedded { content } else { NavigationStack { content } }
    }

    private var content: some View {
            Form {
                Section {
                    Label(L10n.t("Experimental function"), systemImage: "flask")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.orange)
                    Text(L10n.t("Connect to Android via your own domain name without iTamas Relay. Real public pairing and two-way audio are still waiting for real acceptance."))
                    Picker(L10n.t("Use the scenario"), selection: $context) {
                        ForEach(RemoteDirectGuideContext.allCases) { item in
                            Text(item.rawValue).tag(item)
                        }
                    }
                    .pickerStyle(.segmented)
                }

                Section(L10n.t("Prepare before you start")) {
                    requirement(L10n.t("The new iPhone app"), symbol: "iphone",
                        detail: L10n.t("A version that includes this experimental feature is required. Android uses versions that already support One-Time Pairing, VoWLAN and Audio Bridge."))
                    requirement(L10n.t("Domain Name and Trusted Certificate"), symbol: "lock.shield",
                        detail: L10n.t("For example, phone.example.com. The certificate must match the domain name and not expire. Skipping certificate check is not supported."))
                    requirement(L10n.t("TLS gateway accessible from the external network"), symbol: "network",
                        detail: L10n.t("NAS or soft routing requires inbound public IPv4 or IPv6 and access to Android from a trusted private network. Only DDNS configuration does not penetrate carrier NAT."))
                    DisclosureGroup(L10n.t("What if there is no public entrance?")) {
                        Text(L10n.t("You can continue to use your existing private IP/Tailscale pairing. This domain tutorial does not automatically establish NAT penetration; Audio Bridge audio cannot be forwarded only in normal web hosting spaces."))
                            .font(.subheadline)
                    }
                }

                Section(L10n.t("1 · Prepare Android with Gateway")) {
                    requirement(L10n.t("Launch VoWLAN and Audio Bridge services"), symbol: "antenna.radiowaves.left.and.right",
                        detail: L10n.t("Keep Android on the same trusted LAN as the gateway. It is recommended to set DHCP address retention for Android, e.g. 192.168.1.50."))
                    requirement(L10n.t("Resolve Domain Names and Configure TLS"), symbol: "server.rack",
                        detail: L10n.t("Domain name points to the public address accessible by gateway, configure port release and trusted certificate. You can forward raw TCP via stunnel or nginx stream; normal web reverse proxy cannot host Audio Bridge audio."))
                    if !firstPairing {
                        Text(L10n.t("Verify that the Android has completed VoWLAN pairing. Only Bluetooth pairing and no VoWLAN key are required to complete a VoWLAN pairing first."))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                }

                Section {
                    if firstPairing {
                        portRow(L10n.t("Temporary Matchmaking · HTTPS"), external: "9443", target: L10n.t("Random port of this pairing window for android"))
                    }
                    portRow(L10n.t("Call Control · HTTPS"), external: "443", target: L10n.t("Android actual control port, usually 7592"))
                    portRow(L10n.t("Audio · TCP TLS"), external: "17593", target: L10n.t("Android actual Audio Bridge port, usually 7593"))
                    if firstPairing {
                        Text(L10n.t("Click ”Start One-Time Pairing” on Android, then change the backend port of temporary pairing forwarding to the window display port."))
                            .font(.subheadline)
                    }
                    DisclosureGroup(L10n.t("View Gateway Configuration Example")) {
                        Text(L10n.t("Here is an example of the stunnel server. Replace the domain certificate path, Android address, and actual port, and load the configuration as the gateway service management."))
                            .font(.subheadline)
                        Text(gatewayExample)
                            .font(.system(.caption, design: .monospaced))
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                        Button {
                            UIPasteboard.general.string = gatewayExample
                            copied = true
                        } label: {
                            Label(copied ? L10n.t("Samples have been copied") : L10n.t("Copy Configuration Example"),
                                  systemImage: copied ? "checkmark" : "doc.on.doc")
                                .frame(minHeight: 44)
                        }
                        .accessibilityIdentifier("copyRemoteDirectExample")
                    }
                } header: {
                    Text(L10n.t("2 · Configure port forwarding"))
                } footer: {
                    Text(L10n.t("iPhone → Gateway TLS Entry → Android Private Interface. Ports are examples only, iPhone should fill in the actual external port. Do not map Android plaintext interface directly to the public network; audio and control must point to the same Android."))
                }

                Section(firstPairing ? L10n.t("3 · Encrypted Pairing on iPhone") : L10n.t("3 · Verify and Save Domain Names")) {
                    Text(firstPairing
                        ? L10n.t("Go back to the matchmaking page, select Public Domain, fill in the domain name, HTTPS pairing port, HTTPS control port, TLS audio port and Android six-digit captcha, then click Connect and Encrypt Pair.")
                        : L10n.t("Go back to “Create Domain Direct”, select Paired Android and turn on the Enable switch, fill in the Domain Name, HTTPS Control Port, and TLS Audio Port, click “Verify and Save”."))
                    Label(L10n.t("Domain Name Fill Phone.example.com"), systemImage: "text.cursor")
                    Text("No https://, path or port. Domain routing is saved only if the certificate and authentication of the Android device pass.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }

                Section(L10n.t("4 · Verify Calls with SMS")) {
                    Text(L10n.t("Select your Android device to use VoWLAN, Auto, or VoWLAN+VoBLE mode. Let your iPhone use an external network to test text messages, answer, dial-out and two-way sounds. Control entry is verified, it doesn’t mean audio is available."))
                    if firstPairing {
                        Label(L10n.t("Close temporary matchmaking entrance after pairing is complete"), systemImage: "lock")
                        Text(L10n.t("Only control and audio TLS entrances are reserved; temporarily open when repairing later."))
                            .font(.subheadline).foregroundStyle(.secondary)
                    }
                    Text(L10n.t("Domain Direct does not automatically turn on Relay. Open pure local mode when Relay is required; Direct success does not mean that calls can be received continuously after iOS lock screen."))
                        .font(.subheadline).foregroundStyle(.secondary)
                }

                Section(L10n.t("Having a problem")) {
                    DisclosureGroup(L10n.t("Pairing succeeds, but control entry verification fails")) {
                        Text(L10n.t("The pairing key remains. Check if the certificate, domain name resolution and control port is forwarded to the same Android, then select the device in ”Create Domain Direct” and try again without deleting the device first."))
                    }
                    DisclosureGroup(L10n.t("Can control, but calls have no sound")) {
                        Text(L10n.t("Check that the audio port is forwarded using the original TCP TLS, released, and if the Android Audio Bridge service is started. HTTP web proxies and regular Cloudflare web proxies are not substitutes for Audio Bridge forwarding."))
                    }
                    DisclosureGroup(L10n.t("Outnet is available, Wi-Fi is not available at home")) {
                        Text(L10n.t("Routers may not support NAT backflow. Verify public access with cellular networks first, LANs continue to use the original direct address; do not resolve this by turning off certificate verification."))
                    }
                }
            }
            .navigationTitle(L10n.t("Domain Name Direct Tutorial"))
            .navigationBarTitleDisplayMode(.inline)
            .safeAreaInset(edge: .bottom) {
                Button { dismiss() } label: {
                    Text(L10n.t("Return to Configuration"))
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: .infinity, minHeight: 44)
                }
                    .buttonStyle(.borderedProminent)
                    .padding(.horizontal)
                    .padding(.vertical, 8)
                    .background(.bar)
                    .accessibilityIdentifier("dismissRemoteDirectGuide")
            }
            .onChange(of: context) { _ in copied = false }
    }

    private func requirement(_ title: String, symbol: String, detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).font(.headline)
            Text(L10n.t(detail)).font(.subheadline).foregroundStyle(.secondary)
        }
        .padding(.vertical, 4)
    }

    private func portRow(_ title: String, external: String, target: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(L10n.t(title)).font(.headline)
            Text(L10n.t("External port  \(external) → \(target)"))
                .font(.subheadline).foregroundStyle(.secondary)
                .textSelection(.enabled)
        }
        .padding(.vertical, 4)
    }

    private var gatewayExample: String {
        let common = """
        client = no
        sslVersionMin = TLSv1.2
        cert = /certs/phone.example.com/fullchain.pem
        key = /certs/phone.example.com/privkey.pem

        [airsim-control]
        accept = 0.0.0.0:443
        connect = 192.168.1.50:7592
        TIMEOUTidle = 120

        [airsim-pcm]
        accept = 0.0.0.0:17593
        connect = 192.168.1.50:7593
        TIMEOUTidle = 120
        """
        guard firstPairing else { return common }
        return common + """


        # Temporary: replace 45945 with the current pairing port.
        # Disable this entry after pairing.
        [airsim-pairing]
        accept = 0.0.0.0:9443
        connect = 192.168.1.50:45945
        TIMEOUTidle = 15
        """
    }
}

// Versioned cross-platform QR payload. Never accepts arbitrary URLs or cloud credentials.
struct iTamasPairingQR: Decodable, Identifiable {
    var id: String { mode + (hint ?? host ?? "") + code }
    let app: String
    let v: Int
    let mode: String
    let host: String?
    let port: Int?
    let hint: String?
    let agent: String?
    let code: String
    let token: String?
    let expires: Double
    static func decode(_ value: String) throws -> Self {
        guard value.utf8.count <= 2048, let bytes = value.data(using: .utf8),
              let qr = try? JSONDecoder().decode(Self.self, from: bytes),
              (qr.app == "iTamas" || qr.app == "AirSIM"), qr.v == 1,
              qr.expires > Date().timeIntervalSince1970,
              qr.expires < Date().timeIntervalSince1970 + 900 else { throw QRScanError.invalid }
        if qr.mode == "vowlan" {
            guard let host = qr.host, let port = qr.port, (1024...65535).contains(port),
                  host.split(separator: ".").count == 4,
                  host.split(separator: ".").allSatisfy({ UInt8($0) != nil }),
                  qr.code.count == 6, qr.code.allSatisfy({ $0.isASCII && $0.isNumber }) else { throw QRScanError.invalid }
        } else if qr.mode == "voble" {
            guard let hint = qr.hint, hint.count == 16, hint.allSatisfy({ $0.isHexDigit }),
                  let agent = qr.agent, !agent.isEmpty,
                  qr.code.isEmpty || (qr.code.count == 6 && qr.code.allSatisfy({ $0.isASCII && $0.isNumber })) else { throw QRScanError.invalid }
            if let token = qr.token {
                guard token.count == 64, token.allSatisfy({ $0.isASCII && $0.isHexDigit }) else { throw QRScanError.invalid }
            }
        } else { throw QRScanError.invalid }
        return qr
    }
}
enum QRScanError: LocalizedError, Equatable {
    case invalid, camera
    var errorDescription: String? {
        L10n.t(self == .invalid ? "Invalid or expired iTamas QR" : "Camera unavailable. Allow camera access in Settings or use the pairing code.")
    }
}
