import SwiftUI
import WebKit

enum AppUpdatePresentation: Identifiable {
    case notes
    case result(AppUpdateResult)
    var id: String {
        switch self { case .notes: return "notes"; case .result: return "result" }
    }
}

enum AppReleaseNotes {
    // Bundled: showing installed-version notes never needs GitHub, Relay or pairing.
    // Keep this summary in sync with the candidate's source and docs when publishing.
    static let items = [
        L10n.t("Bluetooth caller will wait for the paired device to resume authentication, then follow the Bluetooth link."),
        L10n.t("Optimise the integration and transmission rhythm of voice before Bluetooth operators; audio only, no advance timing, and no microphone."),
        L10n.t("Fix some Android SMS SIM Mapping and sending receipts, not repeated when sending results are uncertain; iPhone Sending a record."),
        L10n.t("Bluetooth mode complements Android power display, cloud mode complements SIM Select;Watch Calls are synchronized with SMS by device identity."),
        L10n.t("Cloud audio buffering adds automatic, stable priority and manual modes 720 ms Weak net testing; taking effect from the next call, larger buffers also increase conversation delays."),
        L10n.t("Voice can be switched on in the settings; compatible end-to-end encryption for SMS SIM, And improve missed reminders to go heavy."),
        L10n.t("VoWLAN,Bluetooth and cloud support early media for compatible devices; only receive voice before connection, no time or microphone."),
        L10n.t("Fix U30Air Announcement playback of old protocols in the cloud, and sound interruptions after the cartridge and speaker switch."),
        L10n.t("The Island Wi-Fi,Bluetooth, dual channel combination and cloud distinguish the connection status; active expiration will not mark the device offline directly."),
        L10n.t("Settings are categorized by Connections, Caller SMS, Spirit Island widgets, etc., reducing duplicate entrances; bottom tabs remain unfolded."),
        L10n.t("SMS supports search of contacts, numbers, and message content; large widgets are displayed at most 5 Recent calls and texts."),
        L10n.t("Supports connecting U30Air running compatible iTamas devices and using Call and Text on iPhone."),
        L10n.t("Desktop and Lock Screen widgets showcase device status; supported desktop sizes provide summary of device and connection mode switching, recent calls, and SMS content."),
        L10n.t("The widget supports background switching, display the reported power on the device; refresh is scheduled by the system, display unknown when no valid sampling."),
        L10n.t("Experimental TLS public domain pairing and direct connection: Make the first pairing with a self-built HTTPS/TLS entry or add a public entry to a paired device."),
        L10n.t("The bottom tab of recent calls and SMS messages, widget headers show the number of missed/unread."),
        L10n.t("Stop waiting for tone and timing by calling identity at the end of callout; network fluctuations do not automatically repeat dialing.")
    ]
    static let limitations = L10n.t("cloud buffer only adjusts receive playback, old Agent Only iPhone side effect;U30Air Cushion adaption not included in this App Update. SMS encryption is compatible with both ends Relay Please check the encryption status.U30Air Requires compatible device. Operators early media dependency compatibility Agent,phone audio ability and carrier actual downside, does not guarantee every rejection or hang-up there is an announcement.TLS Public network function is experimental, requires inbound gateway, valid certificate and independent audio forwarding; NAT, No background push is added. The widget refresh is scheduled by the system. Mode switch is not connected.GitHub Posting does not represent TestFlight It can be updated.")
}

enum AppUpdateChannel {
    static var isTestFlight: Bool {
        Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt"
            && Bundle.main.url(forResource: "embedded", withExtension: "mobileprovision") == nil
    }
    static var title: String { isTestFlight ? "TestFlight" : L10n.t("Self-signing/sideloading or other installation channels") }
}

struct AppUpdateSheet: View {
    @Environment(\.locale) private var presentationLocale

    let presentation: AppUpdatePresentation
    @ObservedObject var updates: AppUpdateController
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let _ = presentationLocale

        Group {
            switch presentation {
        case .notes:
            NewFeatureOnboardingView(
                version: AppInformation.version,
                onConfirm: {
                    updates.acknowledgeNotes()
                    dismiss()
                }
            )
        case .result(let result):
            NavigationStack {
                List {
                    Section { Text(L10n.t(result.message)) }
                    if let candidate = result.candidate {
                        Section(L10n.t("Public version  \(candidate.version)(\(candidate.build))")) {
                            Text(candidate.notes.isEmpty ? L10n.t("Please see the update instructions in the release page.") : candidate.notes)
                                .textSelection(.enabled)
                            Link(L10n.t("View GitHub Release Notes"), destination: candidate.page)
                        }
                        Section(L10n.t("How to update")) {
                            Text(AppUpdateChannel.isTestFlight
                                ? L10n.t("Please open TestFlight to see if the app is already available. GitHub releases do not mean Apple has processed or that the tester can update.")
                                : L10n.t("GitHub IPA requires sideload tool re-signing and cannot be installed directly. Users using TestFlight should check in TestFlight."))
                            Text(L10n.t("There is no automatic download installation and no changes to pairing, calling or AVF Agent."))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .navigationTitle(L10n.t("App Update"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(L10n.t("Got It")) {
                            if let candidate = result.candidate { updates.acknowledgeUpdate(candidate) }
                            dismiss()
                        }
                    }
                }
            }
        }
        }
        .interactiveDismissDisabled()
    }
}

private struct NewFeaturePage: Identifiable {
    let id: Int
    let kicker: String
    let title: String
    let body: String
    let symbol: String
    let accent: Color
    let demo: NewFeatureDemo
}

private enum NewFeatureCatalog {
    static let pages: [NewFeaturePage] = [
        NewFeaturePage(
            id: 9, kicker: L10n.t("Bluetooth connectivity with audio"),
            title: L10n.t("incoming calls are answered along Bluetooth,\nPrompts speech to be more coherent"),
            body: L10n.t("After the call wakes up, wait for the paired device to restore the authentication, fixed Bluetooth mode does not change to the cloud. Optimize voice transmission before connection, only receive real downlink."),
            symbol: "waveform", accent: .cyan, demo: .bluetoothRecovery
        ),
        NewFeaturePage(
            id: 10, kicker: L10n.t("SMS Send and Record"),
            title: L10n.t("Confirm the sending result,\nKeep every letter"),
            body: L10n.t("Repair part of Android SIM Mapping with iTamas Send receipt. After the system has confirmed theiPhone Save the message; stop retrying if the result is uncertain."),
            symbol: "message", accent: .green, demo: .smsReceipt
        ),
        NewFeaturePage(
            id: 6,
            kicker: L10n.t("Cloud Audio Buffer"),
            title: L10n.t("The network has its ups and downs,\nSound more than one"),
            body: L10n.t("Automatically hold the original policy; stability prioritizes increased buffering, optional manually 720 ms. Larger buffers ease transient cardtons and increase conversation delay. Effective from the next cloud call."),
            symbol: "waveform",
            accent: .cyan,
            demo: .audioBuffer
        ),
        NewFeaturePage(
            id: 7,
            kicker: L10n.t("Voice before operator switch-on"),
            title: L10n.t("Hear the real prompt first,\nTime it after you connect."),
            body: L10n.t("Select whether to receive carrier bells and prompts in settings. Compatible VoWLAN, Bluetooth and cloud link can be used; only receive the downside before connecting, no microphone."),
            symbol: "phone.waveform",
            accent: .green,
            demo: .carrierAudio
        ),
        NewFeaturePage(
            id: 0,
            kicker: L10n.t("U30Air Support"),
            title: L10n.t("Connect  U30Air, \nPhone text on the go"),
            body: L10n.t("Connect to a U30Air running compatible iTamas device side to make, receive calls and send texts on your iPhone. Update the device side first and complete the pairing."),
            symbol: "phone.connection.fill",
            accent: .cyan,
            demo: .u30Air
        ),
        NewFeaturePage(
            id: 1,
            kicker: L10n.t("Desktop and Lock Screen widget"),
            title: L10n.t("No need to open  App, \nCommon information at a glance"),
            body: L10n.t("View device status and power, large size up to display 5 Bar recent calls with SMS content; supported desktop size switchable device and connection mode. refresh is scheduled by system."),
            symbol: "rectangle.grid.2x2.fill",
            accent: .green,
            demo: .widgetSummary
        ),
        NewFeaturePage(
            id: 2,
            kicker: L10n.t("TLS Public Network · Experimental"),
            title: L10n.t("With your own domain name,\nIt can also be paired outside"),
            body: L10n.t("Create your own HTTPS/TLS gateway for first pairing, or add public access to existing devices. Inbound networks, valid certificates and independent audio forwarding are required; tutorials are included on the configuration page."),
            symbol: "lock.shield.fill",
            accent: .blue,
            demo: .publicTLS
        ),
        NewFeaturePage(
            id: 3,
            kicker: L10n.t("SMS encryption · SIM With Unreceived Reminders"),
            title: L10n.t("The news is more reassuring,\nCaller is clearer"),
            body: L10n.t("Cloud SMS supports end-to-end encryption after negotiation. Caller and SMS display SIM; Improve missed notifications and expired reminders clean up, and keep unread, unpicked numbers."),
            symbol: "app.badge.fill",
            accent: .orange,
            demo: .secureNotifications
        ),
    ]
}

struct NewFeatureOnboardingView: View {
    @Environment(\.locale) private var presentationLocale

    let version: String
    let onConfirm: () -> Void
    @State private var page = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var selected: NewFeaturePage { NewFeatureCatalog.pages[page] }

    var body: some View {
        let _ = presentationLocale

        ZStack {
            LinearGradient(
                colors: [
                    Color.black,
                    selected.accent.opacity(0.34),
                    Color.black,
                ],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            .ignoresSafeArea()
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.45), value: page)

            TabView(selection: $page) {
                ForEach(Array(NewFeatureCatalog.pages.enumerated()), id: \.element.id) { index, item in
                    NewFeaturePageView(item: item, isActive: page == index)
                        .tag(index)
                }
            }
            .tabViewStyle(.page(indexDisplayMode: .never))
            .animation(reduceMotion ? nil : .easeInOut(duration: 0.35), value: page)
        }
        .safeAreaInset(edge: .top, spacing: 0) {
            HStack(alignment: .center) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("iTamas")
                        .font(.system(size: 20, weight: .bold, design: .rounded))
                        .foregroundStyle(.white)
                    Text(L10n.t("Version  \(version)"))
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.55))
                }
                Spacer()
                Button("OK") { onConfirm() }
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.black)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 9)
                    .background(.white, in: Capsule())
                    .accessibilityLabel(L10n.t("Identify and close the introduction of new features"))
            }
            .padding(.horizontal, 24)
            .padding(.top, 10)
            .padding(.bottom, 8)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 12) {
                HStack(spacing: 7) {
                    ForEach(NewFeatureCatalog.pages.indices, id: \.self) { index in
                        Capsule()
                            .fill(index == page ? .white : .white.opacity(0.25))
                            .frame(width: index == page ? 22 : 7, height: 7)
                            .animation(reduceMotion ? nil : .spring(response: 0.4, dampingFraction: 0.8), value: page)
                    }
                }
                Text(L10n.t("Swipe left and right · See all new features"))
                    .font(.caption2.weight(.medium))
                    .foregroundStyle(.white.opacity(0.55))
                    .padding(.bottom, 6)
            }
            .padding(.top, 4)
        }
        .preferredColorScheme(.dark)
        .interactiveDismissDisabled()
    }
}

private struct NewFeaturePageView: View {
    @Environment(\.locale) private var presentationLocale

    let item: NewFeaturePage
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let _ = presentationLocale

        VStack(spacing: 0) {
            Spacer(minLength: 12)

            FeatureDemoView(demo: item.demo, isActive: isActive)
                .accessibilityHidden(true)
                .frame(height: 220)
                .padding(.horizontal, 4)
                .opacity(isActive ? 1 : 0.55)
                .scaleEffect(isActive ? 1 : 0.94)
                .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: isActive)
                .padding(.bottom, 22)

            Text(item.kicker.uppercased())
                .font(.caption.weight(.bold))
                .tracking(2.2)
                .foregroundStyle(item.accent)

            Text(L10n.t(item.title))
                .font(.system(size: 36, weight: .bold, design: .rounded))
                .multilineTextAlignment(.center)
                .foregroundStyle(.white)
                .minimumScaleFactor(0.8)
                .padding(.top, 8)

            Text(item.body)
                .font(.callout)
                .multilineTextAlignment(.center)
                .foregroundStyle(.white.opacity(0.68))
                .lineSpacing(4)
                .padding(.top, 14)
                .padding(.horizontal, 8)

            Spacer(minLength: 18)
        }
        .padding(.horizontal, 28)
        .opacity(isActive ? 1 : 0.55)
        .scaleEffect(isActive ? 1 : 0.94)
        .animation(reduceMotion ? nil : .easeOut(duration: 0.3), value: isActive)
        .accessibilityElement(children: .combine)
    }
}


private enum NewFeatureDemo: String {
    case u30Air, widgetSummary, publicTLS, unreadBadges, connectionModes, settingsOverview, audioBuffer, carrierAudio, secureNotifications, bluetoothRecovery, smsReceipt
}

private struct FeatureDemoView: View {
    let demo: NewFeatureDemo
    let isActive: Bool

    var body: some View {
        switch demo {
        case .connectionModes:
            VStack(spacing: 24) {
                HStack(spacing: 22) {
                    ForEach([LiveActivityConnectionMark.vowlan, .bluetooth, .dualLocal, .cloud], id: \.self) { mark in
                        VStack(spacing: 12) {
                            LiveActivityConnectionIcon(mark: mark, size: 25)
                            Text(mark == .dualLocal ? L10n.t("Dual channel") : mark.title)
                                .font(.caption2.weight(.semibold)).foregroundStyle(.white.opacity(0.8))
                        }
                    }
                }
                .padding(24).background(.black, in: Capsule())
                Text(L10n.t("Connection status schematic")).font(.caption).foregroundStyle(.secondary)
            }
        case .settingsOverview:
            VStack(alignment: .leading, spacing: 16) {
                Label(L10n.t("Search for contact, number or text message content"), systemImage: "magnifyingglass")
                    .font(.subheadline).foregroundStyle(.secondary)
                Divider().overlay(.white.opacity(0.15))
                Label(L10n.t("Connect with Device"), systemImage: "antenna.radiowaves.left.and.right")
                Label(L10n.t("Call and Text"), systemImage: "phone")
                Label(L10n.t("Spirit Island with widgets"), systemImage: "rectangle.on.rectangle")
            }
            .font(.subheadline.weight(.medium)).foregroundStyle(.white)
            .padding(24).background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 24))
        default:
            WebFeatureDemoView(demo: demo, isActive: isActive)
        }
    }
}

private struct WebFeatureDemoView: UIViewRepresentable {
    let demo: NewFeatureDemo
    let isActive: Bool
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase

    private var animationEnabled: Bool { isActive && !reduceMotion && scenePhase == .active }

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: .zero, configuration: configuration)
        view.isOpaque = false
        view.backgroundColor = .clear
        view.scrollView.backgroundColor = .clear
        view.scrollView.isScrollEnabled = false
        view.isUserInteractionEnabled = false
        load(view, coordinator: context.coordinator)
        return view
    }

    func updateUIView(_ view: WKWebView, context: Context) {
        load(view, coordinator: context.coordinator)
    }

    private func load(_ view: WKWebView, coordinator: Coordinator) {
        let key = "\(demo.rawValue)-\(animationEnabled)"
        guard coordinator.key != key else { return }
        coordinator.key = key
        view.loadHTMLString(FeatureDemoHTML.html(for: demo, animated: animationEnabled), baseURL: nil)
    }

    final class Coordinator { var key: String? }
}

private enum FeatureDemoHTML {
    // Bundled, decorative illustrations. Never fetch resources or use real device data.
    static func html(for demo: NewFeatureDemo, animated: Bool) -> String {
        let illustration: String
        switch demo {
        case .bluetoothRecovery: illustration = bluetoothRecovery
        case .smsReceipt: illustration = smsReceipt
        case .audioBuffer: illustration = audioBuffer
        case .carrierAudio: illustration = carrierAudio
        case .secureNotifications: illustration = secureNotifications
        case .u30Air: illustration = u30Air
        case .widgetSummary: illustration = widgetSummary
        case .publicTLS: illustration = publicTLS
        case .unreadBadges: illustration = unreadBadges
        case .connectionModes, .settingsOverview: illustration = "" // Rendered natively above.
        }
        return """
        <!doctype html><html><head>
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'">
        <style>
        html,body{margin:0;width:100%;height:100%;background:transparent;overflow:hidden}
        svg{display:block;width:100%;height:100%}
        text{font-family:-apple-system,BlinkMacSystemFont,'PingFang SC',sans-serif}
        .buffer-fill{transform-origin:42px 0;animation:buffer-fill 4s ease-in-out infinite}
        @keyframes buffer-fill{0%,100%{transform:scaleX(.3)}45%,75%{transform:scaleX(1)}}
        .route{stroke-dasharray:6 7;animation:flow 2s linear infinite}
        .pulse{transform-box:fill-box;transform-origin:center;animation:pulse 3s ease-in-out infinite}
        .reveal{animation:reveal 4s ease-in-out infinite}
        .delayed{animation-delay:.5s}
        .mode-a{animation:mode-a 6s ease-in-out infinite}
        .mode-b{opacity:0;animation:mode-b 6s ease-in-out infinite}
        @keyframes flow{to{stroke-dashoffset:-26}}
        @keyframes pulse{0%,70%,100%{transform:scale(1)}82%{transform:scale(1.12)}90%{transform:scale(1)}}
        @keyframes reveal{0%,100%{opacity:.5}25%,80%{opacity:1}}
        @keyframes mode-a{0%,40%,100%{opacity:1}50%,90%{opacity:0}}
        @keyframes mode-b{0%,40%,100%{opacity:0}50%,90%{opacity:1}}
        body.still *{animation:none!important}
        @media(prefers-reduced-motion:reduce){*{animation:none!important}}
        </style></head><body class="\(animated ? "animated" : "still")">
        <svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 360 220" aria-hidden="true">
        \(illustration)
        </svg></body></html>
        """
    }

    private static let bluetoothRecovery = """
    <rect x="18" y="20" width="324" height="180" rx="26" fill="#142535" stroke="#345970"/>
    <text x="180" y="49" text-anchor="middle" fill="#B2DEFA" font-size="13">VoBLE · Answering after certification resumes</text>
    <rect x="42" y="72" width="48" height="82" rx="12" fill="#214B67" stroke="#6ECBF7"/>
    <rect x="270" y="72" width="48" height="82" rx="12" fill="#214B67" stroke="#6ECBF7"/>
    <path class="route" d="M103 112h29l8-16 12 32 14-42 14 51 14-37 12 23 12-11h39" fill="none" stroke="#6ECBF7" stroke-width="3" stroke-linejoin="round"/>
    <circle class="pulse" cx="180" cy="166" r="5" fill="#40D985"/>
    <text x="180" y="190" text-anchor="middle" fill="white" font-size="12">Listen only before you connect · Time it after you connect.</text>
    """

    private static let smsReceipt = """
    <rect x="18" y="20" width="324" height="180" rx="26" fill="#152D29" stroke="#386A57"/>
    <text x="42" y="49" fill="#A4DDC1" font-size="13">SMS Sending · Return to sign</text>
    <rect x="43" y="65" width="207" height="44" rx="16" fill="#275B46"/>
    <text x="60" y="92" fill="white" font-size="15">Sending content is saved in iPhone</text>
    <path class="route" d="M68 126h211" stroke="#63E6A5" stroke-width="3" fill="none"/>
    <circle class="reveal" cx="285" cy="87" r="19" fill="#36C77B"/>
    <path d="M276 87l6 6 12-13" fill="none" stroke="white" stroke-width="3" stroke-linecap="round" stroke-linejoin="round"/>
    <text class="reveal delayed" x="180" y="158" text-anchor="middle" fill="white" font-size="16">Waiting for system callback → Confirmation sent</text>
    <text x="180" y="183" text-anchor="middle" fill="#A4DDC1" font-size="12">Not automatically reissued when the result is not confirmed</text>
    """

    private static let audioBuffer = """
    <rect x="18" y="20" width="324" height="180" rx="26" fill="#142535" stroke="#345970"/>
    <text x="40" y="52" fill="#A9D8EB" font-size="13">Receive in the cloud · Buffer gesture</text>
    <path class="route" d="M40 80l12-12 12 24 12-24 12 24 12-12h220" fill="none" stroke="#59D8F3" stroke-width="3"/>
    <rect x="40" y="101" width="280" height="28" rx="9" fill="#243F51"/>
    <rect class="buffer-fill" x="42" y="103" width="276" height="24" rx="7" fill="#40BDE0"/>
    <text x="180" y="121" text-anchor="middle" fill="#061F2C" font-size="13" font-weight="700">720 ms</text>
    <text x="40" y="158" fill="white" font-size="14">Auto</text>
    <text x="126" y="158" fill="white" font-size="14">Stability priority</text>
    <rect x="236" y="140" width="84" height="28" rx="14" fill="#1A687E"/>
    <text x="278" y="159" text-anchor="middle" fill="white" font-size="14">Manual</text>
    <text x="180" y="186" text-anchor="middle" fill="#A9BFCF" font-size="11">Greater cushioning and also more waiting</text>
    """

    private static let carrierAudio = """
    <rect x="32" y="18" width="296" height="184" rx="26" fill="#152D29" stroke="#386A57"/>
    <text x="56" y="51" fill="#A4DDC1" font-size="13">Voice before operator switch-on</text>
    <rect x="257" y="32" width="48" height="25" rx="13" fill="#32C975"/>
    <circle cx="292" cy="44.5" r="10" fill="white"/>
    <path class="route" d="M59 99h23l8-19 12 37 12-54 12 70 12-43 12 20 10-11h137" fill="none" stroke="#63E6A5" stroke-width="4" stroke-linejoin="round"/>
    <text class="reveal" x="180" y="159" text-anchor="middle" fill="white" font-size="19" font-weight="600">It's calling · Not connected yet</text>
    <text x="180" y="183" text-anchor="middle" fill="#A4DDC1" font-size="12">Receive voice only · Microphone not on</text>
    """

    private static let secureNotifications = """
    <rect x="24" y="20" width="312" height="83" rx="22" fill="#182D42" stroke="#385876"/>
    <path d="M49 57v-9a9 9 0 0 1 18 0v9m-22 0h26v23H45z" fill="none" stroke="#6ECBF7" stroke-width="3" stroke-linejoin="round"/>
    <text x="89" y="52" fill="#6ECBF7" font-size="13">Text messages · SIM 2</text>
    <text x="89" y="78" fill="white" font-size="16">End-to-end encryption negotiated</text>
    <rect x="24" y="118" width="312" height="83" rx="22" fill="#32291E" stroke="#725339"/>
    <circle class="pulse" cx="58" cy="159" r="17" fill="#EF685B"/>
    <text x="58" y="165" text-anchor="middle" fill="white" font-size="18" font-weight="700">1</text>
    <text x="89" y="150" fill="#FFBD78" font-size="13">No incoming calls · SIM 1</text>
    <text x="89" y="177" fill="white" font-size="16">Number and source, at a glance</text>
    """

    private static let u30Air = """
    <rect x="20" y="51" width="104" height="122" rx="25" fill="#172A3B" stroke="#42738C"/>
    <rect x="45" y="69" width="54" height="9" rx="4" fill="#304D63"/>
    <circle class="pulse" cx="72" cy="109" r="8" fill="#55DBF6"/>
    <text x="72" y="149" text-anchor="middle" fill="white" font-size="16" font-weight="700">U30Air</text>
    <path class="route" d="M132 109H224" stroke="#55DBF6" stroke-width="2"/>
    <rect x="151" y="91" width="54" height="35" rx="17" fill="#13394A"/>
    <path d="M170 108l6 6 12-13" fill="none" stroke="#55DBF6" stroke-width="3" stroke-linecap="round"/>
    <rect x="233" y="20" width="107" height="177" rx="23" fill="#182233" stroke="#54677C"/>
    <rect x="269" y="31" width="35" height="7" rx="4" fill="#526178"/>
    <text x="286" y="66" text-anchor="middle" fill="white" font-size="16" font-weight="700">iTamas</text>
    <g class="reveal"><rect x="247" y="83" width="79" height="37" rx="12" fill="#164458"/>
    <text x="286" y="107" text-anchor="middle" fill="#69DFF5" font-size="14">Calls</text></g>
    <g class="reveal delayed"><rect x="247" y="129" width="79" height="37" rx="12" fill="#233D57"/>
    <text x="286" y="153" text-anchor="middle" fill="#A9D3FF" font-size="14">Messages</text></g>
    <text x="125" y="211" text-anchor="middle" fill="#B5C5D8" font-size="11">Connecting signal · Compatible device side</text>
    """

    private static let widgetSummary = """
    <rect x="14" y="18" width="332" height="182" rx="28" fill="#F4F8FC"/>
    <rect x="32" y="35" width="42" height="42" rx="13" fill="#DCEEFF"/>
    <path d="M43 46q-4 12 17 22l6-7-8-5-4 4-6-7 3-4z" fill="#008BEE"/>
    <text x="85" y="53" fill="#152238" font-size="17" font-weight="700">Galaxy</text>
    <circle cx="89" cy="69" r="3" fill="#279D56"/>
    <text x="99" y="73" fill="#5B697B" font-size="11">Recently Online</text>
    <rect x="272" y="43" width="23" height="12" rx="3" fill="#2AC466"/>
    <rect x="296" y="47" width="2" height="4" rx="1" fill="#2AC466"/>
    <text x="270" y="73" fill="#152238" font-size="12">82%</text>
    <path d="M33 91H327" stroke="#D8E1EA"/>
    <text x="33" y="112" fill="#64748B" font-size="10">Equipment</text>
    <text x="33" y="132" fill="#0064CC" font-size="14" font-weight="600">Galaxy ↻</text>
    <text x="195" y="112" fill="#64748B" font-size="10">Connection mode</text>
    <text class="mode-a" x="195" y="132" fill="#0064CC" font-size="14" font-weight="600">VoWLAN ↻</text>
    <text class="mode-b" x="195" y="132" fill="#0064CC" font-size="14" font-weight="600">Auto ↻</text>
    <text x="33" y="158" fill="#152238" font-size="11" font-weight="600">Recents</text>
    <text x="33" y="180" fill="#64748B" font-size="11">138 •••• 6028</text>
    <text x="195" y="158" fill="#152238" font-size="11" font-weight="600">Recent Text Messages</text>
    <text x="195" y="180" fill="#64748B" font-size="11">I am already home.</text>
    <text x="180" y="216" text-anchor="middle" fill="#B5C5D8" font-size="10">Illustrative Data · Refresh Scheduled by System</text>
    """

    private static let publicTLS = """
    <rect x="26" y="18" width="308" height="44" rx="15" fill="#193453" stroke="#4278AA"/>
    <path d="M45 37v-5a5 5 0 0 1 10 0v5M43 37h14v12H43z" fill="none" stroke="#74BDFF" stroke-width="2"/>
    <text x="69" y="45" fill="#D8EBFF" font-size="15">https://phone.example.com</text>
    <rect x="18" y="101" width="78" height="58" rx="16" fill="#182A40" stroke="#42627F"/>
    <text x="57" y="135" text-anchor="middle" fill="white" font-size="15">iPhone</text>
    <path class="route" d="M101 130H134M226 130H259" stroke="#64B6FF" stroke-width="2"/>
    <rect x="139" y="91" width="82" height="78" rx="18" fill="#163D66" stroke="#4D9FE8"/>
    <text x="180" y="123" text-anchor="middle" fill="#A6D7FF" font-size="15" font-weight="700">TLS</text>
    <text x="180" y="146" text-anchor="middle" fill="#D8EBFF" font-size="12">Build a gateway</text>
    <rect x="264" y="101" width="78" height="58" rx="16" fill="#182A40" stroke="#42627F"/>
    <text x="303" y="135" text-anchor="middle" fill="white" font-size="15">Android</text>
    <text x="180" y="191" text-anchor="middle" fill="#9DCFFF" font-size="12">First Pair · Control · Audio</text>
    <text x="180" y="214" text-anchor="middle" fill="#B5C5D8" font-size="10">Experimental · Self-deployable inbound gateways</text>
    """

    private static let unreadBadges = """
    <rect x="18" y="16" width="324" height="184" rx="25" fill="#182233" stroke="#3B485D"/>
    <rect x="33" y="33" width="294" height="52" rx="13" fill="#243148"/>
    <circle class="pulse" cx="47" cy="59" r="4" fill="#FF625A"/>
    <text x="61" y="54" fill="white" font-size="14" font-weight="600">Missed Call</text>
    <text x="61" y="74" fill="#B8C6DA" font-size="11">138 •••• 6028</text>
    <rect x="33" y="94" width="294" height="52" rx="13" fill="#243148"/>
    <circle class="pulse delayed" cx="47" cy="120" r="4" fill="#FF625A"/>
    <text x="61" y="115" fill="white" font-size="14" font-weight="600">Unread text messages</text>
    <text x="61" y="135" fill="#B8C6DA" font-size="11">I am already home.</text>
    <text x="98" y="182" text-anchor="middle" fill="#A5CFFF" font-size="14">Recents</text>
    <g class="pulse"><rect x="115" y="159" width="20" height="20" rx="10" fill="#FF453A"/>
    <text x="125" y="173" text-anchor="middle" fill="white" font-size="12" font-weight="700">2</text></g>
    <text x="244" y="182" text-anchor="middle" fill="#A5CFFF" font-size="14">Messages</text>
    <g class="pulse delayed"><rect x="261" y="159" width="20" height="20" rx="10" fill="#FF453A"/>
    <text x="271" y="173" text-anchor="middle" fill="white" font-size="12" font-weight="700">3</text></g>
    <text x="180" y="216" text-anchor="middle" fill="#B5C5D8" font-size="10">Graphical Data · Digital Corner and Record Marker</text>
    """
}
