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
                VStack(spacing: 14) {
                    VoBLEPairingHeroGraphic(
                        state: model.vobleHub.pairingState,
                        bluetoothPoweredOff: model.vobleHub.radio.isBluetoothPoweredOff,
                        statusTitle: dashboardText(stateTitleEN, stateTitleFA)
                    )

                    Text(dashboardText(stateDetailEN, stateDetailFA))
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(.horizontal, 12)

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
                .padding(.vertical, 4)
            }
            .listRowInsets(EdgeInsets(top: 6, leading: 0, bottom: 6, trailing: 0))
            .listRowBackground(Color.clear)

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
        .onChange(of: accessoryPickerActive) { active in
            if !active, model.voble.pendingSAS != nil, !showingCodeSheet {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(350))
                    if !accessoryPickerActive, model.voble.pendingSAS != nil, !showingCodeSheet {
                        enteredCode = ""
                        codeMismatch = false
                        showingCodeSheet = true
                    }
                }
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
            // Follow-up checks for slower Android 11/12 OS bonding + SAS delivery after picker dismissal.
            for waitMs in [750, 1_100] {
                try? await Task.sleep(for: .milliseconds(waitMs))
                guard model.vobleHub.pairingState != .ready else { return }
                if model.voble.pendingSAS != nil, !showingCodeSheet, !accessoryPickerActive {
                    enteredCode = ""
                    codeMismatch = false
                    showingCodeSheet = true
                    return
                }
                if !pairingInProgress && !model.vobleHub.hasPendingAuthorizedConnect,
                   let peer = visiblePeers.first ?? model.vobleHub.radio.authorizedAccessoryIDs.first.flatMap({ id in
                       model.vobleHub.radio.peripheral(id).map {
                           VoBLEDiscoveredPeer(id: id, name: $0.name ?? "iTamas", signal: 0)
                       }
                   }) {
                    model.vobleHub.connect(peer, qr: scannedQR)
                }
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
        case .stopped: "Devices Not Connected"
        case .bluetoothUnavailable: model.vobleHub.radio.isBluetoothPoweredOff ? "iPhone Bluetooth is Off" : "Devices Not Connected"
        case .scanning: "Ready to Pair"
        case .connecting, .connected: "Connecting…"
        case .authenticating: "Verifying Code…"
        case .ready: "Connected Securely"
        case .failed: "Connection Failed"
        }
    }

    private var stateTitleFA: String {
        switch model.vobleHub.pairingState {
        case .stopped: "دستگاه‌ها متصل نیستند"
        case .bluetoothUnavailable: model.vobleHub.radio.isBluetoothPoweredOff ? "بلوتوث آیفون خاموش است" : "دستگاه‌ها متصل نیستند"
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
    let bluetoothPoweredOff: Bool
    let statusTitle: String

    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var visualMode: AndroidBridgeVisualMode {
        if bluetoothPoweredOff { return .bluetoothOff }
        switch state {
        case .ready:
            return .connected
        case .scanning, .connecting, .connected, .authenticating:
            return .connecting
        case .bluetoothUnavailable, .stopped, .failed:
            return .offline
        }
    }

    private var visualTransport: AndroidBridgeVisualTransport {
        switch visualMode {
        case .connected, .connecting:
            return .bluetooth
        case .bluetoothOff, .offline:
            return .none
        }
    }

    private var statusTint: Color {
        switch visualMode {
        case .connected:
            return Color(red: 16 / 255, green: 185 / 255, blue: 129 / 255)
        case .connecting:
            return Color(red: 245 / 255, green: 158 / 255, blue: 11 / 255)
        case .bluetoothOff:
            return Color(red: 244 / 255, green: 63 / 255, blue: 94 / 255)
        case .offline:
            if case .failed = state {
                return Color(red: 244 / 255, green: 63 / 255, blue: 94 / 255)
            }
            return Color(red: 56 / 255, green: 189 / 255, blue: 248 / 255)
        }
    }

    var body: some View {
        AndroidSyncedBridgeHeroCard(
            mode: visualMode,
            transport: visualTransport,
            statusTitle: statusTitle,
            statusTint: statusTint,
            isPersian: L10n.effectiveLanguage == .fa,
            darkMode: colorScheme == .dark,
            reduceMotion: reduceMotion
        )
    }
}
