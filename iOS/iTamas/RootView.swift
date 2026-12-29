import SwiftUI
import UIKit

enum SystemCommunicationDestination: Equatable {
    case call(String)
    case message(String)
    case liveActivity(iTamasLiveActivityAction, callID: String)
}

enum SystemCommunicationURL {
    static func destination(for url: URL) -> SystemCommunicationDestination? {
        if let action = iTamasLiveActivityActionURL.parse(url) {
            return .liveActivity(action.action, callID: action.callID)
        }
        guard let scheme = url.scheme?.lowercased(), scheme == "tel" || scheme == "im" else {
            return nil
        }
        let prefixLength = scheme.count + 1
        guard url.absoluteString.count > prefixLength else { return nil }
        var target = String(url.absoluteString.dropFirst(prefixLength))
        while target.hasPrefix("//") { target.removeFirst(2) }
        target = String(target.split(separator: "?", maxSplits: 1).first ?? "")
        target = target.removingPercentEncoding ?? target
        target = target.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !target.isEmpty else { return nil }
        return scheme == "tel" ? .call(target) : .message(target)
    }
}

enum PhoneTab: String, CaseIterable, Identifiable {
    case dial = "Dial"
    case recents = "Recents"
    case messages = "Messages"
    case contacts = "Contacts"
    case settings = "Settings"

    var id: String { rawValue }

    var icon: String {
        switch self {
        case .dial: return "circle.grid.3x3.fill"
        case .recents: return "clock.fill"
        case .messages: return "message.fill"
        case .contacts: return "person.crop.circle.fill"
        case .settings: return "gearshape.fill"
        }
    }

    // Reuse immutable symbol images when connection updates invalidate RootView.
    // Keep titles and native hit targets independent of artwork size.
    private static let tabImages: [PhoneTab: UIImage] = Dictionary(uniqueKeysWithValues:
        allCases.map { tab in
            (tab, UIImage(systemName: tab.icon, withConfiguration:
                UIImage.SymbolConfiguration(pointSize: 23, weight: .medium, scale: .medium)) ?? UIImage())
        })

    var tabImage: UIImage { Self.tabImages[self] ?? UIImage() }

    var tabTitle: String {
        switch self {
        case .dial: return "Keypad"
        case .recents: return L10n.t("Recents")
        case .contacts: return L10n.t("Contacts")
        default: return rawValue
        }
    }
}


/// Five major destinations use system TabView; iOS 26 native tab bar is responsible for Liquid Glass,
/// Long press zoom to interact with the selected state to avoid paging gestures and self-draw button scramble lateral swipes.
struct RootView: View {
    @Environment(\.horizontalSizeClass) private var windowClass
    @Environment(\.locale) private var presentationLocale

    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var appUpdates: AppUpdateController
    @Environment(\.scenePhase) private var scenePhase
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var appUpdatePresentation: AppUpdatePresentation?
    @AppStorage("airsim.selected-tab") private var selectedTabRawValue = PhoneTab.dial.rawValue
    @State private var showingDashboard = false
    @State private var showingBluetoothPairing = false
    @State private var recentCallPath: [RecentCallNotificationDestination] = []
    @State private var dashboardDestination: DashboardDestination?
    @State private var connectedSince: Date?

    private enum DashboardDestination {
        case dial(String)
        case message(String)
        case settings
        case recentCall(RecentCallNotificationDestination)
        case bluetoothPairing
    }

    @State private var callbackSIMRequest: CallbackSIMDialRequest?
    @State private var pendingSMSRecipient: String?
    @State private var messageListState = SMSConversationListState()
    @State private var conversationSender: String?
    @State private var showingConversation = false
    @AppStorage("airsim.first-connection-complete") private var firstConnectionComplete = false
    @State private var controlCenterBanner: String?
    @State private var controlCenterBannerIsError = false
    @State private var controlCenterBannerIcon: String?
    @State private var controlCenterBannerColor: Color?
    @State private var controlCenterBannerTask: Task<Void, Never>?

    private var presentedCall: CallRecord? {
#if DEBUG && targetEnvironment(simulator)
        if ProcessInfo.processInfo.environment["AIRSIM_UI_FIXTURE"] == "sms-navigation",
           let preview = SMSNavigationFixture.previewCall { return preview }
#endif
        return model.inAppPresentedCall
    }

    var body: some View {
        let _ = presentationLocale

        ZStack(alignment: .topTrailing) {
                TabView(selection: selectedTabBinding) {
                    DialPadView()
                        .environment(\.horizontalSizeClass, windowClass)
                        .tag(PhoneTab.dial)
                        .tabItem { Label { Text(L10n.t(PhoneTab.dial.tabTitle)) } icon: {
                            Image(uiImage: PhoneTab.dial.tabImage)
                        }.environment(\.symbolVariants, .none) }


                    RecentsView(notificationPath: $recentCallPath, onCall: dial, onMessage: openSMSConversation)
                        .environment(\.horizontalSizeClass, windowClass)
                        .tag(PhoneTab.recents)
                        .tabItem { Label { Text(L10n.t(PhoneTab.recents.tabTitle)) } icon: {
                            Image(uiImage: PhoneTab.recents.tabImage)
                        }.environment(\.symbolVariants, .none) }

                        .badge(iTamasWidgetSnapshot.badgeText(model.unseenMissedCallIDs.count))

                    Group {
                        if #available(iOS 17.0, *) {
                            AdaptiveMessagesView(pendingRecipient: $pendingSMSRecipient,
                                state: $messageListState, sender: $conversationSender,
                                showingConversation: $showingConversation,
                                openConversation: showSMSConversation)
                        } else {
                            NavigationStack {
                                MessagesView(
                                    pendingRecipient: $pendingSMSRecipient,
                                    state: $messageListState,
                                    usesEmbeddedHeader: true,
                                    openConversation: showSMSConversation
                                )
                                .toolbar(.hidden, for: .navigationBar)
                                .toolbar(.visible, for: .tabBar)
                                .navigationDestination(isPresented: $showingConversation) {
                                    if let sender = conversationSender {
                                        MessageThreadView(sender: sender)
                                            .id(sender)
                                            .toolbar(.hidden, for: .tabBar)
                                    }
                                }
                            }
                        }
                    }
                        .environment(\.horizontalSizeClass, windowClass)
                        .tag(PhoneTab.messages)
                        .tabItem { Label { Text(L10n.t(PhoneTab.messages.tabTitle)) } icon: {
                            Image(uiImage: PhoneTab.messages.tabImage)
                        }.environment(\.symbolVariants, .none) }

                        .badge(iTamasWidgetSnapshot.badgeText(model.unreadMessageIDs.count))

                    ContactsView(onCall: dial, onMessage: composeMessage)
                        .environment(\.horizontalSizeClass, windowClass)
                        .tag(PhoneTab.contacts)
                        .tabItem { Label { Text(L10n.t(PhoneTab.contacts.tabTitle)) } icon: {
                            Image(uiImage: PhoneTab.contacts.tabImage)
                        }.environment(\.symbolVariants, .none) }


                    iTamasSettingsView(dashboard: BridgeDashboardView(onCall: dial, onMessage: openSMSConversation, onBluetoothPairing: { showingBluetoothPairing = true }, onRecentCall: openRecentCall))
                        .environment(\.horizontalSizeClass, windowClass)
                        .tag(PhoneTab.settings)
                        .tabItem { Label { Text(L10n.t(PhoneTab.settings.tabTitle)) } icon: {
                            Image(uiImage: PhoneTab.settings.tabImage)
                        }.environment(\.symbolVariants, .none) }

                }
                // Keep navigation state, but remove the underlying native tab
                // chrome from rendering, hit testing and VoiceOver during calls.
                // Duo promotes that chrome outside the SwiftUI content stack.
                .opacity(presentedCall == nil ? 1 : 0)
                .allowsHitTesting(presentedCall == nil)
                .accessibilityHidden(presentedCall != nil)
                // Keep the phone's native bottom tab strip across rotations.
                // Each destination above inherits the actual window traits.
                .environment(\.horizontalSizeClass, UIDevice.current.userInterfaceIdiom == .phone ? .compact : windowClass)
                .phoneTabBarAlwaysExpanded()
                .phoneTabSelectionFeedback(selectedTabRawValue)
                .tint(settings.theme.accent)

            if let call = presentedCall {
                ActiveCallView(call: call)
                    .id(call.id)
                    .zIndex(1)
                    .transition(.opacity)
            }
        }
        .background(PhoneBackdrop())
        .sheet(isPresented: $showingBluetoothPairing) {
            NavigationStack {
                VoBLEPairingView()
                    .toolbar {
                        ToolbarItem(placement: .topBarTrailing) {
                            Button(L10n.t("Done")) { showingBluetoothPairing = false }
                        }
                    }
            }
        }
        .onChange(of: dashboardConnectionActive) { connected in
            connectedSince = connected ? (connectedSince ?? Date()) : nil
        }
        .onChange(of: presentedCall?.id) { callID in
            if callID != nil { showingDashboard = false; dashboardDestination = nil }
        }
        .modifier(CallbackSIMDialChoice(request: $callbackSIMRequest, choose: confirmCallbackSIM))
        .onChange(of: model.callLifecycleSnapshot.state.representsCall) { inCall in
            if inCall { callbackSIMRequest = nil }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.16), value: presentedCall != nil)
        .preferredColorScheme(settings.appearance.colorScheme)
        .safeAreaInset(edge: .top, spacing: 0) {
            if let reminder = model.otherDeviceCallReminders.first {
                Button {
                    _ = model.openOtherDeviceCallNotification(reminder.userInfo)
                } label: {
                    Label(L10n.t("\(reminder.deviceName) Call · Other Equipment  \(model.otherDeviceCallReminders.count)"), systemImage: "phone.badge.waveform")
                        .font(.subheadline.weight(.semibold)).padding(12)
                        .frame(maxWidth: .infinity)
                        .phoneGlassSurface(cornerRadius: 16, interactive: true)
                }
                .buttonStyle(.plain).padding(.horizontal)
            }
        }
        .sheet(item: $model.focusedOtherDeviceCall, onDismiss: presentAppUpdateIfIdle) { reminder in
            OtherDeviceCallSheet(reminder: reminder).environmentObject(model)
        }
        .onAppear {
            firstConnectionComplete = true
            if dashboardConnectionActive && connectedSince == nil { connectedSince = Date() }
            // Open directly to the app. Release notes remain available manually.
            if appUpdates.needsNotes { appUpdates.acknowledgeNotes() }
        }
        .onOpenURL(perform: handleSystemCommunicationURL)
        .overlay(alignment: .top) {
            if let banner = controlCenterBanner {
                HStack(spacing: 8) {
                    Image(systemName: controlCenterBannerIcon ?? (controlCenterBannerIsError ? "exclamationmark.triangle.fill" : "checkmark.circle.fill"))
                        .foregroundStyle(controlCenterBannerColor ?? (controlCenterBannerIsError ? Color.orange : Color.green))
                    Text(banner)
                        .font(.subheadline.weight(.semibold))
                        .lineLimit(2)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 10)
                .phoneGlassSurface(cornerRadius: 22, interactive: false)
                .shadow(color: .black.opacity(0.14), radius: 10, y: 4)
                .padding(.top, 12)
                .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .fullScreenCover(item: $appUpdatePresentation, onDismiss: presentAppUpdateIfIdle) { presentation in
            AppUpdateSheet(presentation: presentation, updates: appUpdates)
        }
        .task(id: scenePhase) {
            guard scenePhase == .active else { return }
            presentAppUpdateIfIdle()
            if firstConnectionComplete && appUpdateCallIdle {
                _ = await appUpdates.check(manual: false)
                presentAppUpdateIfIdle()
            }
        }
        .onChange(of: appUpdates.needsNotes) { _ in presentAppUpdateIfIdle() }
        .onChange(of: appUpdates.pendingUpdate) { _ in presentAppUpdateIfIdle() }
        .onChange(of: model.callEndFeedbackRevision) { _ in
            if let notice = model.callEndNotice, !notice.isEmpty {
                let rejected = model.callEndNoticeIsRejection
                let isLocal = model.callEndNoticeIsLocal
                showControlCenterBanner(
                    notice,
                    isError: !isLocal,
                    symbol: "phone.down.fill",
                    color: isLocal ? .secondary : (rejected ? .red : .orange)
                )
                model.callEndNotice = nil
            }
        }
        .onAppear { if selectedTab == .recents { model.markMissedCallsSeen() } }
        .onChange(of: selectedTabRawValue) { _ in
            if selectedTab == .recents { model.markMissedCallsSeen() }
            presentAppUpdateIfIdle()
        }
        .onChange(of: firstConnectionComplete) { complete in
            if complete && scenePhase == .active && appUpdateCallIdle {
                Task { _ = await appUpdates.check(manual: false); presentAppUpdateIfIdle() }
            }
        }
        .onChange(of: model.inAppPresentedCall?.id) { _ in handleAppUpdateCallChange() }
        .onChange(of: model.activeCall?.id) { _ in handleAppUpdateCallChange() }
        .onChange(of: model.remoteCall?.id) { _ in handleAppUpdateCallChange() }
        .onChange(of: model.pendingOutgoingCall?.id) { _ in handleAppUpdateCallChange() }
        .onChange(of: model.errorMessage) { _ in presentAppUpdateIfIdle() }
        .onAppear {
            if let info = OtherAndroidCallPresentationRequest.consume() { _ = model.openOtherDeviceCallNotification(info) }
            if let destination = RecentCallNotificationDestination.consume() { openRecentCall(destination) }
            if let sender = IncomingSMSPresentationRequest.consume() {
                openSMSConversation(sender)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .airsimRemoteSMSReceived)) { _ in
            model.reloadMessagesFromLocalStore()
        }
        .onReceive(NotificationCenter.default.publisher(for: .airsimOpenSMSConversation)) { notification in
            let sender = IncomingSMSPresentationRequest.consume()
                ?? notification.userInfo?["sender"] as? String
            guard let sender else {
                showingDashboard = false
                selectedTab = .messages
                return
            }
            if showingDashboard { closeDashboard(.message(sender)) }
            else { openSMSConversation(sender) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .airsimOpenRecentCall)) { _ in
            if let destination = RecentCallNotificationDestination.consume() { openRecentCall(destination) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .airsimOpenIncomingCall)) { _ in
            model.presentCurrentCallInApp()
        }
        .onReceive(NotificationCenter.default.publisher(for: .airsimOpenOtherAndroidCall)) { notification in
            let info = OtherAndroidCallPresentationRequest.consume() ?? notification.userInfo ?? [:]
            _ = model.openOtherDeviceCallNotification(info)
        }
        .alert(L10n.t("Error"), isPresented: errorBinding) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
    }

    private var errorBinding: Binding<Bool> {
        Binding(
            get: { model.errorMessage?.isEmpty == false },
            set: { if !$0 { model.errorMessage = nil } }
        )
    }

    private func presentAppUpdateIfIdle() {
        guard scenePhase == .active, appUpdatePresentation == nil, !showingDashboard,
              appUpdateCallIdle, model.focusedOtherDeviceCall == nil,
              model.errorMessage == nil else { return }
        if appUpdates.needsNotes { appUpdates.acknowledgeNotes() }
        if firstConnectionComplete && selectedTabRawValue == PhoneTab.dial.rawValue,
                  let candidate = appUpdates.pendingUpdate {
            appUpdatePresentation = .result(.init(message: L10n.t("New app version available"), candidate: candidate))
        }
    }

    private var appUpdateCallIdle: Bool {
        model.inAppPresentedCall == nil && model.activeCall == nil
            && model.remoteCall == nil && model.pendingOutgoingCall == nil
    }

    private func handleAppUpdateCallChange() {
        if !appUpdateCallIdle { appUpdatePresentation = nil }
        else { presentAppUpdateIfIdle() }
    }

    private var dashboardConnectionActive: Bool {
        !BridgeUserConnection.paused && model.dialPadTransportPresentation != nil
    }

    private func closeDashboard(_ destination: DashboardDestination) {
        dashboardDestination = destination
        showingDashboard = false
    }

    private func handleDashboardDestination() {
        let destination = dashboardDestination
        dashboardDestination = nil
        switch destination {
        case let .dial(number): dial(number)
        case let .message(sender): openSMSConversation(sender)
        case .settings: selectedTab = .settings
        case let .recentCall(destination): openRecentCall(destination)
        case .bluetoothPairing: showingBluetoothPairing = true
        case nil: break
        }
    }

    private var selectedTabBinding: Binding<PhoneTab> {
        Binding(
            get: { PhoneTab(rawValue: selectedTabRawValue) ?? .dial },
            set: { newTab in
                guard newTab.rawValue != selectedTabRawValue else { return }
                selectedTabRawValue = newTab.rawValue
            }
        )
    }

    private var selectedTab: PhoneTab {
        get { PhoneTab(rawValue: selectedTabRawValue) ?? .dial }
        nonmutating set { selectedTabRawValue = newValue.rawValue }
    }

    private func dial(_ number: String) {
        // Obey Default Call SIM from Settings; when set to Ask (or unresolved), prompt the user to pick a SIM first.
        let agentID = AndroidAgentBindingPreference.selected() ?? model.currentAndroidAgent?.id
        if let agentID,
           (model.isCallSIMAskMode(for: agentID) || model.selectedSIMSlotID(for: agentID) == nil) {
            let slots = model.simSlots(for: agentID)
            if slots.count > 1 {
                callbackSIMRequest = .init(agentID: agentID, number: number, slots: slots)
                return
            }
        }
        dialUsingCurrentSIM(number)
    }

    private func confirmCallbackSIM(_ request: CallbackSIMDialRequest, _ slot: AndroidSIMSlot) {
        let agentID = AndroidAgentBindingPreference.selected() ?? model.currentAndroidAgent?.id
        guard request.permits(agentID: agentID, liveSlots: agentID.map { model.simSlots(for: $0) } ?? [],
                              slotID: slot.id, callInProgress: model.callLifecycleSnapshot.state.representsCall || model.pendingOutgoingCall != nil) else {
            callbackSIMRequest = nil
            model.errorMessage = L10n.t("equipment or SIM Card has changed, please dial again")
            return
        }
        let keepAskMode = model.isCallSIMAskMode(for: request.agentID)
        if !keepAskMode {
            model.selectSIMSlot(slot.id, for: request.agentID)
        }
        callbackSIMRequest = nil
        dialUsingCurrentSIM(request.number, simSlotIDOverride: keepAskMode ? slot.id : nil)
    }

    private func dialUsingCurrentSIM(_ number: String, simSlotIDOverride: String? = nil) {
        showingConversation = false
        model.numberInput = number
        selectedTab = .dial
        Task { await model.dial(explicitNumber: number, simSlotIDOverride: simSlotIDOverride) }
    }

    private func composeMessage(_ number: String) {
        showingConversation = false
        pendingSMSRecipient = number
        selectedTab = .messages
    }

    private func openRecentCall(_ destination: RecentCallNotificationDestination) {
        showingDashboard = false
        dashboardDestination = nil
        selectedTab = .recents
        recentCallPath = [destination]
    }

    private func openSMSConversation(_ sender: String) {
        model.reloadMessagesFromLocalStore()
        let key = SMSConversationPresentation.conversationKey(sender)
        let matching = model.messages.filter { SMSConversationPresentation.conversationKey($0.sender) == key }
        if !matching.isEmpty {
            model.markMessagesRead(matching)
        }
        showSMSConversation(sender)
    }

    private func showSMSConversation(_ sender: String) {
        selectedTab = .messages
        conversationSender = sender
        showingConversation = true
    }

    private func showControlCenterBanner(
        _ text: String,
        isError: Bool = false,
        symbol: String? = nil,
        color: Color? = nil
    ) {
        controlCenterBannerTask?.cancel()
        withAnimation(.spring(response: 0.3, dampingFraction: 0.82)) {
            controlCenterBannerIsError = isError
            controlCenterBannerIcon = symbol
            controlCenterBannerColor = color
            controlCenterBanner = text
        }
        controlCenterBannerTask = Task { @MainActor in
            try? await Task.sleep(for: .seconds(2.8))
            guard !Task.isCancelled else { return }
            withAnimation(.easeOut(duration: 0.25)) {
                controlCenterBanner = nil
            }
        }
    }

    private func handleControlCenterURL(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "airsim",
              url.host?.lowercased() == "control",
              let comps = URLComponents(url: url, resolvingAgainstBaseURL: false),
              let action = comps.queryItems?.first(where: { $0.name == "action" })?.value,
              !action.isEmpty else {
            return false
        }
        let target = comps.queryItems?.first(where: { $0.name == "target" })?.value ?? "toggle"
        let expected = comps.queryItems?.first(where: { $0.name == "expected" })?.value ?? ""
        let actionTitle: String
        switch action {
        case "airplane": actionTitle = dashboardText("Airplane Mode", "حالت پرواز")
        case "mobile_data": actionTitle = dashboardText("Mobile Data", "اینترنت همراه")
        case "data_sim": actionTitle = dashboardText("Data SIM", "سیم‌کارت دیتا")
        case "hotspot": actionTitle = dashboardText("Hotspot", "هات‌اسپات")
        default: actionTitle = "iTamas"
        }
        showControlCenterBanner(dashboardText("Updating \(actionTitle)…", "در حال تغییر \(actionTitle)…"))
        Task { @MainActor in
            model.start(sceneIsActive: true)
            let ok = await model.performWidgetControl(action: action, expected: expected, target: target)
            if ok {
                showControlCenterBanner(dashboardText("\(actionTitle) updated", "\(actionTitle) اعمال شد"))
            } else {
                showControlCenterBanner(
                    dashboardText("Could not update \(actionTitle) — check Android connection",
                                  "خطا در تغییر \(actionTitle) — اتصال اندروید را بررسی کنید"),
                    isError: true
                )
            }
        }
        return true
    }

    private func handleSystemCommunicationURL(_ url: URL) {
        if handleControlCenterURL(url) { return }
        if let target = iTamasWidgetDestination.parse(url) {
            // Widget links only navigate. Never treat a widget tap as a dial or
            // SMS-send command, and never retarget an established call.
            if let id = target.agentID,
               !model.callLifecycleSnapshot.state.representsCall,
               !IPhoneCloudCallSession.shared.hasActiveCall,
               model.pairedAndroidAgents.contains(where: { $0.id == id }) {
                model.bindAndroidAgent(id)
            }
            switch target.destination {
            case .status:
                if presentedCall == nil { selectedTab = .settings }
            case .dial: selectedTab = .dial
            case .messages: selectedTab = .messages
            case .contacts: selectedTab = .contacts
            case .recents: selectedTab = .recents
            }
            return
        }
        switch SystemCommunicationURL.destination(for: url) {
        case let .call(number):
            dial(number)
        case let .message(recipient):
            composeMessage(recipient)
        case let .liveActivity(action, callID):
            // Legacy links still open the app; use the same unified path as intents
            // so a stale island is dismissed instead of showing a Bluetooth-call error.
            Task { _ = await model.performLiveActivityAction(action, callID: callID) }
        case nil:
            break
        }
    }
}

/// Light mode uses system telephone pure white; dark mode draws dark blue black bottom ambient light.
struct PhoneBackdrop: View {
    @Environment(\.locale) private var presentationLocale

    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let _ = presentationLocale

        ZStack {
            if colorScheme == .dark {
                Color.black
            } else {
                Color(uiColor: .systemGroupedBackground)
            }
        }
        .ignoresSafeArea()
    }
}

/// Content cards use system grouping backgrounds, guaranteeing readability under dark shades and themes.
struct PhoneCard: ViewModifier {
    func body(content: Content) -> some View {
        content.padding(18).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(uiColor: .secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 24, style: .continuous))
    }
}

struct PhoneGlassSurface: ViewModifier {
    let cornerRadius: CGFloat
    let tint: Color?
    let interactive: Bool

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            let glass = interactive
                ? Glass.regular.tint(tint).interactive()
                : Glass.regular.tint(tint)
            content.glassEffect(
                glass,
                in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
            )
        } else {
            content
                .background(
                    .regularMaterial,
                    in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                )
                .overlay {
                    RoundedRectangle(cornerRadius: cornerRadius, style: .continuous)
                        .strokeBorder(.primary.opacity(0.08))
                }
        }
    }
}

/// Shared metrics for the top-bar Edit/Done pill and trailing filter circle in Recents and Messages.
enum PhoneTopBarButtonMetrics {
    static let height: CGFloat = 44
    static let editMinWidth: CGFloat = 56
    static let editHorizontalPadding: CGFloat = 14
    static let filterSize: CGFloat = 44
    static let filterIconSize: CGFloat = 17
}

enum PhoneToolbarGlassShape {
    case capsule
    case circle
}

struct PhoneTopBarEditLabel: View {
    let title: String
    var isDisabled: Bool = false

    var body: some View {
        Text(title)
            .font(.subheadline.weight(.medium))
            .foregroundStyle(isDisabled ? Color.secondary.opacity(0.45) : Color.primary)
            .lineLimit(1)
            .fixedSize(horizontal: true, vertical: false)
            .padding(.horizontal, PhoneTopBarButtonMetrics.editHorizontalPadding)
            .frame(
                minWidth: PhoneTopBarButtonMetrics.editMinWidth,
                minHeight: PhoneTopBarButtonMetrics.height
            )
            .contentShape(Capsule(style: .continuous))
    }
}

struct PhoneTopBarFilterIconLabel: View {
    var body: some View {
        Image(systemName: "line.3.horizontal.decrease")
            .font(.system(size: PhoneTopBarButtonMetrics.filterIconSize, weight: .regular))
            .foregroundStyle(.primary)
            .frame(
                width: PhoneTopBarButtonMetrics.filterSize,
                height: PhoneTopBarButtonMetrics.filterSize
            )
            .contentShape(Circle())
    }
}

/// Custom toolbar materials are only used for ToolbarItem that hides the shared background of the system, ensuring there is always only one layer of glass.
private struct PhoneToolbarGlassMorph: ViewModifier {
    let id: String
    let shape: PhoneToolbarGlassShape
    @Namespace private var glassNamespace

    @ViewBuilder
    func body(content: Content) -> some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: 14) {
                switch shape {
                case .capsule:
                    content
                        .buttonStyle(.plain)
                        .contentShape(Capsule(style: .continuous))
                        .glassEffect(.regular.interactive(), in: Capsule(style: .continuous))
                        .glassEffectID(id, in: glassNamespace)
                        .glassEffectTransition(.materialize)
                case .circle:
                    content
                        .buttonStyle(.plain)
                        .contentShape(Circle())
                        .glassEffect(.regular.interactive(), in: Circle())
                        .glassEffectID(id, in: glassNamespace)
                        .glassEffectTransition(.materialize)
                }
            }
            .transition(.opacity.combined(with: .scale(scale: 0.82)))
        } else {
            content
        }
    }
}

/// iOS 26 hides the auto-generated shared button background of navigation bar, then use the single layer of deformable glass above;
/// The old system continues to be handed over to ToolbarItem using the platform default style.
@ToolbarContentBuilder
func phoneMorphingToolbarItem<Content: View>(
    placement: ToolbarItemPlacement,
    id: String,
    shape: PhoneToolbarGlassShape = .capsule,
    @ViewBuilder content: () -> Content
) -> some ToolbarContent {
    if #available(iOS 26.0, *) {
        ToolbarItem(placement: placement) {
            content().phoneToolbarGlassMorph(id: id, shape: shape)
        }
        .sharedBackgroundVisibility(.hidden)
    } else {
        ToolbarItem(placement: placement, content: content)
    }
}

extension View {
    func phoneCard() -> some View { modifier(PhoneCard()) }

    func phoneGlassSurface(
        cornerRadius: CGFloat = 18,
        tint: Color? = nil,
        interactive: Bool = false
    ) -> some View {
        modifier(PhoneGlassSurface(
            cornerRadius: cornerRadius,
            tint: tint,
            interactive: interactive
        ))
    }

    @ViewBuilder
    func phoneTabBarAlwaysExpanded() -> some View {
        if #available(iOS 26.0, *) {
            self.tabBarMinimizeBehavior(.never)
        } else {
            self
        }
    }

    func phoneToolbarGlassMorph(id: String, shape: PhoneToolbarGlassShape = .capsule) -> some View {
        modifier(PhoneToolbarGlassMorph(id: id, shape: shape))
    }

    @ViewBuilder
    func phoneTabSelectionFeedback(_ trigger: String) -> some View {
        if #available(iOS 17.0, *) {
            sensoryFeedback(.selection, trigger: trigger)
        } else {
            self
        }
    }
}

@available(iOS 17.0, *)
private struct AdaptiveMessagesView: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Binding var pendingRecipient: String?
    @Binding var state: SMSConversationListState
    @Binding var sender: String?
    @Binding var showingConversation: Bool
    let openConversation: (String) -> Void
    @State private var sidebarHidden = false
    @State private var drafts: [String: String] = [:]

    private func draft(for address: String) -> Binding<String> {
        Binding(get: { drafts[address] ?? "" }, set: { text in
            drafts[address] = text.isEmpty ? nil : text
        })
    }

    private func toggleSidebar() {
        withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.2)) {
            sidebarHidden.toggle()
        }
    }

    private var inbox: some View {
        MessagesView(pendingRecipient: $pendingRecipient, state: $state,
                     usesEmbeddedHeader: true, openConversation: openConversation)
            .toolbar(.hidden, for: .navigationBar)
            .toolbar(.visible, for: .tabBar)
    }

    var body: some View {
        GeometryReader { window in
            if PhoneWindowLayout.canSplitMessages(window.size, accessibility: typeSize.isAccessibilitySize) {
                HStack(spacing: 0) {
                    if !sidebarHidden {
                        NavigationStack { inbox }
                            .frame(width: PhoneWindowLayout.sidebarWidth(window.size.width))
                        Divider()
                    }
                    // The button belongs to the detail pane. It survives removal of
                    // the sidebar, with or without a conversation selected.
                    NavigationStack {
                        if let sender, showingConversation {
                            MessageThreadView(sender: sender, isSplitDetail: true,
                                              sidebarToggle: toggleSidebar, sidebarHidden: sidebarHidden,
                                              retainedDraft: draft(for: sender))
                                .id(sender)
                        } else {
                            ContentUnavailableView(L10n.t("Select a Conversation"), systemImage: "message",
                                description: Text(dashboardText("Choose a conversation or create a new message.",
                                                                "یک گفت‌وگو انتخاب کنید یا پیام جدیدی بنویسید.")))
                                .frame(maxWidth: .infinity, maxHeight: .infinity)
                                .overlay(alignment: .topLeading) {
                                    MessageSidebarButton(hidden: sidebarHidden, action: toggleSidebar)
                                        .padding(12)
                                }
                                .toolbar(.hidden, for: .navigationBar)
                        }
                    }
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
                .toolbar(.visible, for: .tabBar)
            } else {
                NavigationStack {
                    inbox.navigationDestination(isPresented: $showingConversation) {
                        if let sender {
                            MessageThreadView(sender: sender, retainedDraft: draft(for: sender))
                                .id(sender)
                                .toolbar(.hidden, for: .tabBar)
                        }
                    }
                }
            }
        }
        .onChange(of: pendingRecipient) { recipient in
            if recipient != nil { sidebarHidden = false }
        }
        .onChange(of: showingConversation) { visible in
            if !visible { sidebarHidden = false }
        }
    }
}

/// UI-only callback intent. The existing model/router remains the dial owner.
struct CallbackSIMDialRequest: Identifiable {
    let id = UUID()
    let agentID: String
    let number: String
    let slots: [AndroidSIMSlot]
    func permits(agentID current: String?, liveSlots: [AndroidSIMSlot], slotID: String, callInProgress: Bool) -> Bool {
        !callInProgress && current == agentID && slots.contains { $0.id == slotID }
            && liveSlots.contains { $0.id == slotID }
    }
}

private struct CallbackSIMDialChoice: ViewModifier {
    @EnvironmentObject private var model: AppModel
    @Binding var request: CallbackSIMDialRequest?
    let choose: (CallbackSIMDialRequest, AndroidSIMSlot) -> Void
    func body(content: Content) -> some View {
        content.overlay {
            Color.clear.frame(width: 1, height: 1)
                .popover(item: $request) { captured in
                    CompactSIMSelectionPanel(slots: captured.slots,
                        selectedID: model.isCallSIMAskMode(for: captured.agentID) ? nil : model.selectedSIMSlotID(for: captured.agentID),
                        title: L10n.t("Card for Dialing"),
                        subtitle: captured.number) { slot in
                        choose(captured, slot)
                    }.compactSIMPopoverPresentation()
                }
        }
    }
}
