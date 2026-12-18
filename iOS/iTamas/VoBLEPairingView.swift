import SwiftUI

struct VoBLEPairingView: View {
    @Environment(\.locale) private var presentationLocale
    @EnvironmentObject private var model: AppModel
    @State private var showingUnpairConfirmation = false
    @State private var unpairing = false
    @State private var pulse = false
    @State private var qrMessage = ""
    @State private var enteredCode = ""
    @State private var codeMismatch = false
    @State private var showingCodeSheet = false
    @State private var accessoryPickerActive = false
    @FocusState private var codeFieldFocused: Bool
    let scannedQR: iTamasPairingQR?

    init(scannedQR: iTamasPairingQR? = nil) { self.scannedQR = scannedQR }

    var body: some View {
        let _ = presentationLocale
        List {
            Section {
                VStack(spacing: 16) {
                    VoBLEPairingHeroGraphic(state: model.vobleHub.pairingState)
                        .padding(.top, 6)

                    VStack(spacing: 6) {
                        Text(dashboardText(stateTitleEN, stateTitleFA))
                            .font(.title3.weight(.bold))
                            .multilineTextAlignment(.center)
                        Text(dashboardText(stateDetailEN, stateDetailFA))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    if model.vobleHub.pairingState != .ready {
                        let hasKnownGateway = !PairedAndroidDeviceStore.records().isEmpty
                        if hasKnownGateway {
                            Button {
                                qrMessage = ""
                                model.resumeBridgeConnection(.bluetooth)
                                model.vobleHub.start()
                                if let peer = visiblePeers.first {
                                    model.vobleHub.connect(peer, qr: scannedQR)
                                } else {
                                    model.vobleHub.radio.rescan()
                                }
                            } label: {
                                HStack(spacing: 8) {
                                    Spacer(minLength: 0)
                                    Image(systemName: "arrow.triangle.2.circlepath")
                                    Text(dashboardText("Reconnect", "اتصال مجدد"))
                                    Spacer(minLength: 0)
                                }
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.blue)
                            .disabled(model.callLifecycleSnapshot.state.representsCall)
                            .padding(.top, 4)

                            Button {
                                startDevicePairing(preferSystemPicker: true)
                            } label: {
                                HStack(spacing: 8) {
                                    Spacer(minLength: 0)
                                    Image(systemName: "antenna.radiowaves.left.and.right")
                                    Text(dashboardText("New Device", "دستگاه جدید"))
                                    Spacer(minLength: 0)
                                }
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 10)
                            }
                            .buttonStyle(.bordered)
                            .tint(.blue)
                            .disabled(model.callLifecycleSnapshot.state.representsCall)
                        } else {
                            Button {
                                startDevicePairing(preferSystemPicker: false)
                            } label: {
                                HStack(spacing: 8) {
                                    Spacer(minLength: 0)
                                    Image(systemName: "antenna.radiowaves.left.and.right")
                                    Text(dashboardText("Pair Android Device", "جفت‌سازی دستگاه اندروید"))
                                    Spacer(minLength: 0)
                                }
                                .font(.headline)
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                            }
                            .buttonStyle(.borderedProminent)
                            .tint(.blue)
                            .disabled(model.callLifecycleSnapshot.state.representsCall)
                            .padding(.top, 4)
                        }
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 10)
            }

            if model.vobleHub.pairingState != .ready && model.voble.pendingSAS == nil {
                Section(dashboardText("How to Connect", "مسیر اتصال")) {
                    VStack(alignment: .leading, spacing: 8) {
                        Label(dashboardText(
                            "1. Tap Pair Android Device (or Reconnect)",
                            "۱. روی جفت‌سازی دستگاه اندروید (یا اتصال مجدد) بزنید"
                        ), systemImage: "1.circle.fill")
                        Label(dashboardText(
                            "2. Tap your Android phone in Nearby Android Devices below",
                            "۲. گوشی اندروید را در لیست دستگاه‌های نزدیک پایین لمس کنید"
                        ), systemImage: "2.circle.fill")
                        Label(dashboardText(
                            "3. Enter the 6-digit security code shown on Android",
                            "۳. کد امنیتی ۶ رقمی نمایش‌داده‌شده در اندروید را وارد کنید"
                        ), systemImage: "3.circle.fill")
                    }
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.vertical, 4)
                }
            }

            if model.voble.pendingSAS != nil {
                Section(dashboardText("Security Code Required", "نیاز به کد امنیتی")) {
                    Button {
                        showingCodeSheet = true
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: "key.fill")
                                .foregroundStyle(.blue)
                            Text(dashboardText("Enter 6-Digit Security Code", "ورود کد امنیتی ۶ رقمی"))
                                .font(.headline)
                            Spacer()
                            Image(systemName: "chevron.forward")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(.tertiary)
                        }
                        .padding(.vertical, 6)
                    }
                }
            }

            if !visiblePeers.isEmpty && model.vobleHub.pairingState != .ready && model.voble.pendingSAS == nil {
                Section(dashboardText("Nearby Android Devices", "دستگاه‌های اندروید نزدیک")) {
                    ForEach(visiblePeers) { peer in
                        Button {
                            if let scannedQR, scannedQR.expires <= Date().timeIntervalSince1970 {
                                qrMessage = QRScanError.invalid.localizedDescription
                            } else {
                                model.vobleHub.connect(peer, qr: scannedQR)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                ZStack {
                                    Circle()
                                        .fill(Color.blue.opacity(0.12))
                                        .frame(width: 36, height: 36)
                                    Image(systemName: "smartphone")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundStyle(.blue)
                                }
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(peer.name)
                                        .font(.body.weight(.semibold))
                                        .foregroundStyle(.primary)
                                        .lineLimit(1)
                                    Text(dashboardText("Tap to pair & connect", "برای جفت‌سازی و اتصال لمس کنید"))
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                }
                                Spacer(minLength: 8)
                                Text("\(peer.signal) dBm")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(.secondary)
                                    .environment(\.layoutDirection, .leftToRight)
                                Image(systemName: "chevron.forward")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.tertiary)
                            }
                            .padding(.vertical, 4)
                        }
                        .disabled(model.callLifecycleSnapshot.state.representsCall)
                    }
                }
            }

            if !qrMessage.isEmpty {
                Section {
                    Text(L10n.t(qrMessage))
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }

            if let error = model.voble.errorMessage, !error.isEmpty {
                Section {
                    Text(L10n.t(error))
                        .font(.footnote)
                        .foregroundStyle(.red)
                }
            }

            Section {
                Button {
                    if BridgeUserConnection.paused { model.resumeBridgeConnection(.bluetooth) }
                    else { model.disconnectBluetoothOnly() }
                } label: {
                    Label(
                        BridgeUserConnection.paused
                            ? dashboardText("Connect Bluetooth", "اتصال بلوتوث")
                            : dashboardText("Disconnect Bluetooth", "قطع اتصال بلوتوث"),
                        systemImage: BridgeUserConnection.paused ? "link" : "link.slash"
                    )
                }
                .disabled(model.callLifecycleSnapshot.state.representsCall)

                if canForgetBluetooth {
                    Button(role: .destructive) {
                        showingUnpairConfirmation = true
                    } label: {
                        Label(dashboardText("Forget & Reset Bluetooth Pairing", "حذف و ریست جفت‌سازی بلوتوث"), systemImage: "trash")
                    }
                    .disabled(unpairing || model.callLifecycleSnapshot.state.representsCall)
                }

                if model.voble.errorMessage != nil {
                    Button {
                        if let url = URL(string: UIApplication.openSettingsURLString) {
                            UIApplication.shared.open(url)
                        }
                    } label: {
                        Label(dashboardText("Open iPhone Settings (Clear Stale Bond)", "باز کردن تنظیمات آیفون (حذف Bond قدیمی)"), systemImage: "gear")
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(PhoneBackdrop())
        .navigationTitle(dashboardText("Bluetooth Pairing", "جفت‌سازی بلوتوث"))
        .navigationBarTitleDisplayMode(.inline)
        .onAppear {
            pulse = true
            guard !model.callLifecycleSnapshot.state.representsCall else { return }
            if scannedQR != nil, BridgeUserConnection.paused {
                model.resumeBridgeConnection(.bluetooth)
            } else if !BridgeUserConnection.paused {
                model.vobleHub.start()
            }
            if model.voble.pendingSAS != nil, !accessoryPickerActive {
                enteredCode = ""
                codeMismatch = false
                showingCodeSheet = true
            }
        }
        .onChange(of: model.vobleHub.pairingState) { state in
            if state == .ready {
                qrMessage = ""
                showingCodeSheet = false
            }
        }
        .onChange(of: model.voble.pendingSAS) { sas in
            if sas != nil {
                enteredCode = ""
                codeMismatch = false
                // Defer presentation until AccessorySetupKit's system sheet finishes dismissing;
                // otherwise SwiftUI drops `.sheet(isPresented:)` while another modal is active.
                if !accessoryPickerActive {
                    showingCodeSheet = true
                }
            } else {
                showingCodeSheet = false
            }
        }
        .sheet(isPresented: $showingCodeSheet, onDismiss: {
            codeFieldFocused = false
        }) {
            NavigationStack {
                VStack(spacing: 20) {
                    Image(systemName: "lock.shield.fill")
                        .font(.system(size: 46))
                        .foregroundStyle(.blue)
                        .padding(.top, 8)

                    Text(dashboardText(
                        "Enter the 6-digit security code shown on your Android phone:",
                        "کد امنیتی ۶ رقمی نمایش‌داده‌شده در گوشی اندروید را وارد کنید:"
                    ))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)

                    TextField("000000", text: $enteredCode)
                        .focused($codeFieldFocused)
                        .keyboardType(.numberPad)
                        .multilineTextAlignment(.center)
                        .font(.system(size: 36, weight: .bold, design: .monospaced))
                        .monospacedDigit()
                        .environment(\.layoutDirection, .leftToRight)
                        .padding(.vertical, 14)
                        .padding(.horizontal, 18)
                        .background(Color(.secondarySystemGroupedBackground))
                        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
                        .onChange(of: enteredCode) { newValue in
                            let digits = Self.normalizedDigits(newValue)
                            let clamped = String(digits.prefix(6))
                            if clamped != newValue {
                                enteredCode = clamped
                            }
                            codeMismatch = false
                        }

                    if codeMismatch {
                        Text(dashboardText(
                            "The code does not match. Check the number on Android and try again.",
                            "کد واردشده مطابقت ندارد. عدد نمایش‌داده‌شده در اندروید را بررسی و دوباره تلاش کنید."
                        ))
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .multilineTextAlignment(.center)
                    }

                    Button {
                        guard let sas = model.voble.pendingSAS else { return }
                        let expected = Self.normalizedDigits(sas)
                        let actual = Self.normalizedDigits(enteredCode)
                        if !actual.isEmpty && actual == expected {
                            codeMismatch = false
                            enteredCode = ""
                            showingCodeSheet = false
                            model.voble.confirmPairing()
                        } else {
                            codeMismatch = true
                        }
                    } label: {
                        HStack(spacing: 8) {
                            Spacer(minLength: 0)
                            Image(systemName: "checkmark.shield.fill")
                            Text(dashboardText("Confirm Pairing", "تأیید جفت‌سازی"))
                            Spacer(minLength: 0)
                        }
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .padding(.vertical, 12)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.green)
                    .disabled(Self.normalizedDigits(enteredCode).count < 6)

                    Spacer(minLength: 0)
                }
                .padding(22)
                .navigationTitle(dashboardText("Security Code", "کد امنیتی ۶ رقمی"))
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button(dashboardText("Cancel", "لغو")) {
                            enteredCode = ""
                            codeMismatch = false
                            showingCodeSheet = false
                            model.voble.cancelPairing()
                        }
                    }
                }
                .onAppear {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) {
                        codeFieldFocused = true
                    }
                }
            }
            .presentationDetents([.medium])
            .interactiveDismissDisabled(false)
        }
        .confirmationDialog(
            dashboardText("Forget Android Device?", "حذف جفت‌سازی دستگاه اندروید؟"),
            isPresented: $showingUnpairConfirmation,
            titleVisibility: .visible
        ) {
            Button(dashboardText("Forget & Reset Bluetooth", "حذف و ریست بلوتوث"), role: .destructive) {
                unpairing = true
                qrMessage = ""
                enteredCode = ""
                codeMismatch = false
                Task {
                    defer { unpairing = false }
                    await model.forceForgetAllBluetoothDevices()
                    qrMessage = dashboardText(
                        "Bluetooth pairing cleared. Tap Pair Android Device or New Device to pair fresh.",
                        "جفت‌سازی بلوتوث پاک شد. برای اتصال مجدد روی «جفت‌سازی دستگاه اندروید» بزنید."
                    )
                }
            }
            Button(dashboardText("Cancel", "لغو"), role: .cancel) {}
        }
    }

    private var canForgetBluetooth: Bool {
        model.voble.authenticatedIdentity != nil
            || model.voble.recoverableIdentity != nil
            || !PairedAndroidDeviceStore.records().isEmpty
            || !model.vobleHub.radio.authorizedAccessoryIDs.isEmpty
            || model.vobleHub.selectedPeripheralID != nil
            || !model.vobleHub.sessions.isEmpty
            || model.vobleHub.pairingState != .stopped
    }

    private func startDevicePairing(preferSystemPicker: Bool) {
        qrMessage = ""
        enteredCode = ""
        codeMismatch = false

        if preferSystemPicker {
            // Fresh New Device flow: cleanly abort any stuck/half-connected session so it never
            // silently blocks or reconnects to the broken previous peripheral.
            BridgeUserConnection.paused = false
            model.vobleHub.prepareForNewDevicePairing()
        } else {
            BridgeUserConnection.paused = false
            model.vobleHub.start()
            model.vobleHub.radio.rescan()
            if model.voble.pendingSAS != nil || pairingInProgress {
                return
            }
            if let peer = visiblePeers.first {
                let alreadyAuthorized: Bool
                if #available(iOS 18.0, *) {
                    alreadyAuthorized = model.vobleHub.radio.hasAuthorizedAccessory(peer.id)
                } else {
                    alreadyAuthorized = true
                }
                if alreadyAuthorized {
                    model.vobleHub.connect(peer, qr: scannedQR)
                    return
                }
            }
            if #available(iOS 18.0, *), model.vobleHub.radio.authorizedAccessoryIDs.isEmpty {
                // First-time pairing: open AccessorySetupPicker and run the post-picker continuation
                // so the 6-digit security code sheet opens automatically without tapping iTamas again.
                model.vobleHub.armInteractivePairing(qr: scannedQR)
                accessoryPickerActive = true
                model.vobleHub.radio.presentAccessorySetupPicker { error in
                    if let error {
                        accessoryPickerActive = false
                        let nsError = error as NSError
                        let isCancelled = nsError.code == 400
                            || nsError.localizedDescription.lowercased().contains("cancel")
                        if isCancelled {
                            model.vobleHub.disarmInteractivePairing()
                            return
                        }
                        if let peer = visiblePeers.first {
                            model.vobleHub.connect(peer, qr: scannedQR)
                        } else {
                            qrMessage = error.localizedDescription
                            model.vobleHub.radio.rescan()
                        }
                        return
                    }
                    runPostAccessoryPickerContinuation()
                }
                return
            }
        }

        model.vobleHub.armInteractivePairing(qr: scannedQR)
        model.vobleHub.radio.scanIfNeeded()

        if #available(iOS 18.0, *) {
            accessoryPickerActive = true
            model.vobleHub.radio.presentAccessorySetupPicker { error in
                if let error {
                    accessoryPickerActive = false
                    let nsError = error as NSError
                    let isCancelled = nsError.code == 400
                        || nsError.localizedDescription.lowercased().contains("cancel")
                    if isCancelled {
                        model.vobleHub.disarmInteractivePairing()
                        return
                    }
                    // Fallback: if AccessorySetupKit fails (e.g. already authorized) while the
                    // Android phone is visible over CoreBluetooth, connect directly to reach the code step.
                    if let peer = visiblePeers.first {
                        model.vobleHub.connect(peer, qr: scannedQR)
                    } else {
                        qrMessage = error.localizedDescription
                        model.vobleHub.radio.rescan()
                    }
                    return
                }
                runPostAccessoryPickerContinuation()
            }
        } else if let peer = visiblePeers.first {
            model.vobleHub.connect(peer, qr: scannedQR)
        } else {
            model.vobleHub.radio.rescan()
        }
    }

    private func runPostAccessoryPickerContinuation() {
        accessoryPickerActive = false
        Task { @MainActor in
            // Wait for AccessorySetupKit's modal dismissal animation to complete before presenting our code sheet.
            try? await Task.sleep(for: .milliseconds(420))
            if model.voble.pendingSAS != nil {
                enteredCode = ""
                codeMismatch = false
                showingCodeSheet = true
                return
            }
            guard model.vobleHub.pairingState != .ready else { return }
            if !pairingInProgress && !model.vobleHub.hasPendingAuthorizedConnect {
                if let peer = visiblePeers.first {
                    model.vobleHub.connect(peer, qr: scannedQR)
                } else if let authID = model.vobleHub.radio.authorizedAccessoryIDs.first,
                          let peripheral = model.vobleHub.radio.peripheral(authID) {
                    let peer = VoBLEDiscoveredPeer(
                        id: authID,
                        name: peripheral.name ?? "iTamas",
                        signal: 0
                    )
                    model.vobleHub.connect(peer, qr: scannedQR)
                } else {
                    model.vobleHub.radio.rescan()
                }
            }
            // Second check in case first-time OS bonding + SAS arrived shortly after picker dismissal.
            try? await Task.sleep(for: .milliseconds(800))
            if model.voble.pendingSAS != nil, !showingCodeSheet, !accessoryPickerActive {
                enteredCode = ""
                codeMismatch = false
                showingCodeSheet = true
            } else if case .failed = model.vobleHub.pairingState,
                      let peer = visiblePeers.first ?? model.vobleHub.radio.authorizedAccessoryIDs.first.flatMap({ id in
                          model.vobleHub.radio.peripheral(id).map {
                              VoBLEDiscoveredPeer(id: id, name: $0.name ?? "iTamas", signal: 0)
                          }
                      }) {
                // Automatic single retry if initial post-bonding handshake hit a transient error.
                model.vobleHub.connect(peer, qr: scannedQR)
            }
        }
    }

    private var pairingInProgress: Bool {
        switch model.vobleHub.pairingState {
        case .connecting, .connected, .authenticating: return true
        default: return false
        }
    }

    private var visiblePeers: [VoBLEDiscoveredPeer] {
        let peers = model.vobleHub.radio.discoveredPeers
        guard let hint = scannedQR?.hint?.lowercased() else { return peers }
        return peers.filter { $0.identityHint?.lowercased() == hint }
    }

    private var stateTitleEN: String {
        switch model.vobleHub.pairingState {
        case .stopped: "Disconnected"
        case .bluetoothUnavailable: "Bluetooth Off"
        case .scanning: "Ready to Pair"
        case .connecting, .connected: "Connecting…"
        case .authenticating: "Verifying Code…"
        case .ready: "Connected Securely"
        case .failed: "Connection Failed"
        }
    }

    private var stateTitleFA: String {
        switch model.vobleHub.pairingState {
        case .stopped: "متصل نیست"
        case .bluetoothUnavailable: "بلوتوث خاموش است"
        case .scanning: "آماده جفت‌سازی"
        case .connecting, .connected: "در حال اتصال…"
        case .authenticating: "در حال تأیید امنیتی…"
        case .ready: "اتصال امن برقرار است"
        case .failed: "اتصال ناموفق بود"
        }
    }

    private var stateDetailEN: String {
        switch model.vobleHub.pairingState {
        case .ready: "Your Android device is linked and ready for calls and SMS."
        case .failed(let message): message
        case .bluetoothUnavailable: "Turn on Bluetooth and allow iTamas access in iPhone Settings."
        default: "Open iTamas on your Android phone, then tap Pair Android Device."
        }
    }

    private var stateDetailFA: String {
        switch model.vobleHub.pairingState {
        case .ready: "گوشی اندروید متصل است و تماس و پیامک آماده استفاده هستند."
        case .failed(let message): message
        case .bluetoothUnavailable: "بلوتوث آیفون را روشن کنید و دسترسی آی‌تماس را در تنظیمات فعال کنید."
        default: "برنامه آی‌تماس را روی گوشی اندروید باز کنید و روی جفت‌سازی دستگاه اندروید بزنید."
        }
    }

    private var stateSymbol: String {
        switch model.vobleHub.pairingState {
        case .ready: "checkmark.circle.fill"
        case .failed, .bluetoothUnavailable: "exclamationmark.triangle.fill"
        default: "iphone.radiowaves.left.and.right"
        }
    }

    private var stateColor: Color {
        switch model.vobleHub.pairingState {
        case .ready: .green
        case .failed, .bluetoothUnavailable: .red
        default: .blue
        }
    }

    private static func normalizedDigits(_ raw: String) -> String {
        var result = ""
        for scalar in raw.unicodeScalars {
            switch scalar.value {
            case 0x30...0x39:
                result.append(Character(scalar))
            case 0x06F0...0x06F9: // Persian digits
                if let ascii = UnicodeScalar(scalar.value - 0x06F0 + 0x30) {
                    result.append(Character(ascii))
                }
            case 0x0660...0x0669: // Arabic-Indic digits
                if let ascii = UnicodeScalar(scalar.value - 0x0660 + 0x30) {
                    result.append(Character(ascii))
                }
            default:
                continue
            }
        }
        return result
    }
}


private struct VoBLEPairingHeroGraphic: View {
    let state: VoBLEConnectionState
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isConnected: Bool { state == .ready }
    private var isConnecting: Bool {
        switch state {
        case .scanning, .connecting, .connected, .authenticating: return true
        default: return false
        }
    }
    private var badgeColor: Color {
        if isConnected { return .green }
        if isConnecting { return .orange }
        return .red
    }
    private var badgeSymbol: String {
        if isConnected { return "checkmark" }
        if isConnecting { return "dot.radiowaves.left.and.right" }
        return "xmark"
    }

    var body: some View {
        TimelineView(.periodic(from: .now, by: reduceMotion ? 1.0 : 1.0 / 24.0)) { timeline in
            let progress = reduceMotion ? 0.35 : timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 2.0) / 2.0
            HStack(alignment: .center, spacing: 6) {
                phoneTile(image: "BridgeAndroid", label: "Android", tint: isConnected ? .green : (isConnecting ? .orange : .secondary), progress: progress, isLeft: true)
                Canvas { context, size in
                    let midY = size.height / 2
                    let startX: CGFloat = 4
                    let endX = size.width - 4
                    let midX = size.width / 2
                    if isConnected {
                        for dir in [CGFloat(-1), CGFloat(1)] {
                            let path = Path { p in
                                p.move(to: CGPoint(x: startX, y: midY))
                                p.addQuadCurve(to: CGPoint(x: endX, y: midY), control: CGPoint(x: midX, y: midY + dir * 18))
                            }
                            let color: Color = dir < 0 ? .green : .blue
                            context.stroke(path, with: .color(color.opacity(0.65)),
                                           style: StrokeStyle(lineWidth: 2.2, lineCap: .round))
                            if !reduceMotion {
                                for i in 0..<3 {
                                    let phase = (progress + Double(i) / 3.0).truncatingRemainder(dividingBy: 1.0)
                                    let t = CGFloat(dir < 0 ? phase : 1.0 - phase)
                                    let inv = 1 - t
                                    let px = inv * inv * startX + 2 * inv * t * midX + t * t * endX
                                    let py = inv * inv * midY + 2 * inv * t * (midY + dir * 18) + t * t * midY
                                    context.fill(Path(ellipseIn: CGRect(x: px - 6, y: py - 6, width: 12, height: 12)),
                                                 with: .color(color.opacity(0.22)))
                                    context.fill(Path(ellipseIn: CGRect(x: px - 3, y: py - 3, width: 6, height: 6)),
                                                 with: .color(color))
                                }
                            }
                        }
                    } else if isConnecting {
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
                        let gap: CGFloat = 18 + CGFloat(sin(progress * .pi * 2)) * 3
                        let leftSeg = Path { p in
                            p.move(to: CGPoint(x: startX, y: midY))
                            p.addLine(to: CGPoint(x: midX - gap, y: midY))
                        }
                        let rightSeg = Path { p in
                            p.move(to: CGPoint(x: midX + gap, y: midY))
                            p.addLine(to: CGPoint(x: endX, y: midY))
                        }
                        let style = StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4, 4])
                        context.stroke(leftSeg, with: .color(.red.opacity(0.55)), style: style)
                        context.stroke(rightSeg, with: .color(.red.opacity(0.55)), style: style)
                    }
                }
                .frame(height: 64)
                .overlay {
                    ZStack {
                        Circle()
                            .fill(badgeColor.opacity(0.20))
                            .frame(width: 40, height: 40)
                            .scaleEffect(isConnecting && !reduceMotion ? (1.0 + CGFloat(sin(progress * .pi * 2)) * 0.14) : 1.0)
                        Circle()
                            .fill(badgeColor)
                            .frame(width: 30, height: 30)
                        Image(systemName: badgeSymbol)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .drawingGroup()
                phoneTile(image: "BridgeiPhone", label: "iPhone", tint: isConnected ? .blue : (isConnecting ? .indigo : .secondary), progress: progress, isLeft: false)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 10)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(badgeColor.opacity(0.06))
                    .overlay(
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .stroke(badgeColor.opacity(0.18), lineWidth: 1)
                    )
            )
        }
    }

    private func phoneTile(image: String, label: String, tint: Color, progress: Double, isLeft: Bool) -> some View {
        VStack(spacing: 5) {
            ZStack {
                if isConnecting && !reduceMotion {
                    let wave = (progress + (isLeft ? 0.0 : 0.5)).truncatingRemainder(dividingBy: 1.0)
                    Circle()
                        .stroke(tint.opacity((1.0 - wave) * 0.55), lineWidth: 2)
                        .frame(width: 48 + CGFloat(wave) * 28, height: 48 + CGFloat(wave) * 28)
                }
                Circle()
                    .fill(tint.opacity(0.12))
                    .frame(width: 62, height: 62)
                Image(image)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 40, height: 64)
            }
            .frame(width: 70, height: 70)
            Text(label)
                .font(.caption2.bold())
                .foregroundStyle(.secondary)
        }
    }
}
