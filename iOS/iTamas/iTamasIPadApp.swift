import SwiftUI

/// iTamas iPhone/iPad Entry: Samsung VoWLAN with Independent Cloud Relay.
@main
struct iTamasIPadApp: App {
    // One lazy instance for both scene presentation and background widget intents.
    // Do not wait for onAppear, or create a second transport/CallKit owner.
    static let productionModel = AppModel()
    @UIApplicationDelegateAdaptor(iTamasNotificationDelegate.self) private var appDelegate
    @StateObject private var model: AppModel
    @StateObject private var settings = AppSettings()
    @StateObject private var appUpdates: AppUpdateController
    @Environment(\.scenePhase) private var scenePhase
    private let uiTestDefaults: UserDefaults?

    init() {
        AgentVerboseTraceRecorder.installUncaughtExceptionLogger()
#if DEBUG && targetEnvironment(simulator)
        let fixture = SMSNavigationFixture.fromLaunchEnvironment()
        _model = StateObject(wrappedValue: fixture?.model ?? Self.productionModel)
        _appUpdates = StateObject(wrappedValue: fixture?.updates ?? AppUpdateController())
        uiTestDefaults = fixture?.defaults
#else
        _model = StateObject(wrappedValue: Self.productionModel)
        _appUpdates = StateObject(wrappedValue: AppUpdateController())
        uiTestDefaults = nil
#endif
        if uiTestDefaults == nil {
            iTamasBackgroundRuntime.bootstrapBLE = {
                let activeModel = Self.productionModel
                activeModel.start(sceneIsActive: UIApplication.shared.applicationState == .active)
            }
            iTamasBackgroundRuntime.sendSMSReply = { sender, text in
                let activeModel = Self.productionModel
                _ = await activeModel.sendSMS(to: sender, content: text)
            }
            iTamasBackgroundRuntime.markSMSNotificationRead = { sender, deliveryID, agentID in
                let activeModel = Self.productionModel
                activeModel.markNotificationSMSRead(sender: sender, deliveryID: deliveryID, agentID: agentID)
            }
            iTamasWidgetControlBridge.bootstrap = {
                // A locked cold launch must not overwrite protected history.
                guard UIApplication.shared.isProtectedDataAvailable else { return }
                let activeModel = Self.productionModel
                activeModel.start(sceneIsActive: UIApplication.shared.applicationState == .active)
            }
        }
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .id(settings.language.rawValue)
                .environment(\.font, settings.language == .fa
                    ? Font.custom("Vazirmatn-Regular", size: 17, relativeTo: .body)
                    : Font.body)
                .environmentObject(model)
                .environmentObject(model.contacts)
                .environmentObject(model.audio)
                .environmentObject(settings)
                .environment(\.locale, Locale(identifier: settings.language == .fa ? "fa" : "en"))
                .environment(\.layoutDirection, settings.language == .fa ? .rightToLeft : .leftToRight)
                .environmentObject(appUpdates)
                .defaultAppStorage(uiTestDefaults ?? .standard)
                .onAppear {
                    guard uiTestDefaults == nil else { return }
                    AppReopenReminder.cancel()
                    WatchCallCoordinator.shared.configure(model: model)
                    WatchCallCoordinator.shared.start()
                    model.start(sceneIsActive: scenePhase == .active)
                }
        }
        .onChange(of: scenePhase) { phase in
            guard uiTestDefaults == nil else { return }
            switch phase {
            case .active:
                AppReopenReminder.cancel()
                model.didBecomeActive()
            case .inactive:
                // The audio session must be started before it actually enters the background; when .background does not start,
                // iOS may have frozen the process, and subsequent calls and SMS events cannot wait.
                model.willResignActive()
            case .background:
                model.didEnterBackground()
            default:
                break
            }
        }
    }
}
