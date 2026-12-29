import AudioToolbox
import AVFoundation
import CallKit
import CryptoKit
import Foundation
import UIKit
import UserNotifications
import WidgetKit

enum BackgroundStandbySuspensionPolicy {
    static func shouldStopAudio(isAlreadySuspended: Bool) -> Bool {
        !isAlreadySuspended
    }

    /// CallKit owns the shared AVAudioSession while a system call is active.
    /// Deactivating it from the standby engine tears down CallKit audio and can
    /// end the call immediately after answer.
    static func shouldDeactivateSession(callKitAudioActive: Bool) -> Bool {
        !callKitAudioActive
    }

    static func shouldRunStandby(callKitAudioActive: Bool) -> Bool {
        !callKitAudioActive
    }
}

extension Notification.Name {
    static let airsimRemoteSMSReceived = Notification.Name("iTamasRemoteSMSReceived")
    static let airsimOpenRecentCall = Notification.Name("iTamasOpenRecentCall")
    static let airsimOpenSMSConversation = Notification.Name("iTamasOpenSMSConversation")
    static let airsimOpenIncomingCall = Notification.Name("iTamasOpenIncomingCall")
    static let airsimOpenOtherAndroidCall = Notification.Name("iTamasOpenOtherAndroidCall")
}

enum OtherAndroidCallPresentationRequest {
    private static let key = "airsim.pending-other-android-call"
    static func mark(_ info: [AnyHashable: Any], defaults: UserDefaults = .standard) {
        guard let identity = OtherDeviceCallReminder.key(from: info) else { return }
        defaults.set(["event": "other_android_incoming", "agent_id": identity.agentID,
            "call_id": identity.callID, "generation": String(identity.generation)], forKey: key)
    }
    static func consume(defaults: UserDefaults = .standard) -> [AnyHashable: Any]? {
        defer { defaults.removeObject(forKey: key) }
        return defaults.dictionary(forKey: key)
    }
}

/// Lock screen caller notifications use a stable identity; actions do not require device unlocking or force open the App interface.
enum IncomingCallNotification {
    static let categoryIdentifier = "AIRSIM_INCOMING_CALL"
    static let mirrorCategoryIdentifier = "AIRSIM_INCOMING_CALL_MIRROR"
    static let answerActionIdentifier = "AIRSIM_ANSWER_CALL"
    static let rejectActionIdentifier = "AIRSIM_REJECT_CALL"
    static let callIDKey = "call_id"

    static func registerCategory() {
        let answer = UNNotificationAction(
            identifier: answerActionIdentifier,
            title: "Accept",
            options: []
        )
        let reject = UNNotificationAction(
            identifier: rejectActionIdentifier,
            title: "Rejection",
            options: [.destructive]
        )
        let category = UNNotificationCategory(
            identifier: categoryIdentifier,
            actions: [answer, reject],
            intentIdentifiers: [],
            options: []
        )
        let mirrorCategory = UNNotificationCategory(
            identifier: mirrorCategoryIdentifier,
            actions: [],
            intentIdentifiers: [],
            options: []
        )
        let smsReplyAction = UNTextInputNotificationAction(
            identifier: "itamas.sms.reply",
            title: L10n.t("Reply"),
            options: [],
            textInputButtonTitle: L10n.t("Send"),
            textInputPlaceholder: L10n.t("Message")
        )
        let smsCopyCodeAction = UNNotificationAction(
            identifier: "itamas.sms.copy_code",
            title: L10n.effectiveLanguage == .fa ? "کپی کد تأیید" : "Copy Code",
            options: []
        )
        let smsCategory = UNNotificationCategory(
            identifier: "itamas.incoming_sms",
            actions: [smsCopyCodeAction, smsReplyAction],
            intentIdentifiers: [],
            options: [.customDismissAction]
        )
        UNUserNotificationCenter.current().setNotificationCategories([category, mirrorCategory, smsCategory])
    }
}

enum IncomingCallPresentationRequest {
    static let key = "airsim.pending-in-app-call-presentation"

    static func markPending(defaults: UserDefaults = .standard) {
        defaults.set(true, forKey: key)
    }

    static func consume(defaults: UserDefaults = .standard) -> Bool {
        let pending = defaults.bool(forKey: key)
        if pending { defaults.removeObject(forKey: key) }
        return pending
    }


    static func isPending(defaults: UserDefaults = .standard) -> Bool {
        defaults.bool(forKey: key)
    }
}

/// SwiftUI first screen may not have subscribed to events after notification point open; only sender is saved, not persistent text message body.
enum IncomingSMSPresentationRequest {
    static let key = "airsim.pending-sms-sender"

    static func markPending(sender: String, defaults: UserDefaults = .standard) {
        defaults.set(sender, forKey: key)
    }

    static func consume(defaults: UserDefaults = .standard) -> String? {
        let sender = defaults.string(forKey: key)
        defaults.removeObject(forKey: key)
        return sender
    }
}

struct RecentCallNotificationDestination: Codable, Hashable {
    let callID: String?
    let agentID: String?
    let number: String?

    init(_ info: [AnyHashable: Any]) {
        callID = (info["action_call_id"] ?? info["call_id"]) as? String
        agentID = (info["agent_id"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        number = RecentCallGroup.normalizedNumber(info["number"] as? String)
    }

    func groupID(in history: [CallRecord]) -> String? {
        let groups = RecentCallGroup.grouped(history)
        if let callID {
            if let group = groups.first(where: { g in
                g.records.contains { [$0.id, $0.androidID, $0.sourceCallID].contains(callID) }
            }) {
                return group.id
            }
        }
        if let number {
            if let group = groups.first(where: { RecentCallGroup.normalizedNumber($0.latest.number) == number }) {
                return group.id
            }
        }
        return nil
    }

    func matchingRecords(in history: [CallRecord]) -> [CallRecord] {
        let groups = RecentCallGroup.grouped(history)
        if let callID, let group = groups.first(where: { g in
            g.records.contains { [$0.id, $0.androidID, $0.sourceCallID].contains(callID) }
        }) {
            return group.records
        }
        if let number {
            let matched = history.filter { RecentCallGroup.normalizedNumber($0.number) == number }
                .sorted { $0.startedAt > $1.startedAt }
            if !matched.isEmpty { return matched }
        }
        return []
    }

    private static let pendingKey = "airsim.pending-recent-call"

    func markPending() {
        UserDefaults.standard.set(try? JSONEncoder().encode(self), forKey: Self.pendingKey)
    }

    static func consume() -> Self? {
        guard let data = UserDefaults.standard.data(forKey: pendingKey) else { return nil }
        UserDefaults.standard.removeObject(forKey: pendingKey)
        return try? JSONDecoder().decode(Self.self, from: data)
    }
}

/// Receive the lock screen notification action and directly control the module call during the background execution time granted by the system.
@MainActor
enum iTamasBackgroundRuntime {
    static var bootstrapBLE: (() -> Void)?
    static var sendSMSReply: ((String, String) async -> Void)?
    static var markSMSNotificationRead: ((String?, String?, String?) -> Void)?
}

@MainActor
final class iTamasNotificationDelegate: NSObject, UIApplicationDelegate, @preconcurrency UNUserNotificationCenterDelegate {
    private let coldLaunchCallHandler = ColdLaunchCallKitHandler()

    /// AppModel has taken over CallKit actions; release the cold-launch browser so
    /// two VoWLAN controllers do not run concurrent Bonjour/network recovery loops.
    func releaseColdLaunchHandler() {
        coldLaunchCallHandler.stop()
    }
    private let historyStore = LocalHistoryStore()
    private lazy var badgeContacts = ContactStore()

    private func visibleUnread(_ records: [SMSMessage]) -> Set<String> {
        AppModel.visibleUnread(in: records, raw: historyStore.unreadMessageIDs(in: records)) {
            self.badgeContacts.contact(for: $0) != nil
        }
    }

    func application(
        _ application: UIApplication,
        didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
    ) -> Bool {
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        IncomingCallNotification.registerCategory()
        CrashDiagnosticsStore.shared.start()
        let policy = ConnectionModeRuntimePolicy(mode: ConnectionModePreference.selected())
        CallKitController.shared.setEnabled(policy.usesCallKit)
        if policy.usesCallKit, CallKitController.shared.handler == nil {
            CallKitController.shared.handler = coldLaunchCallHandler
        }
		// Watch token and cross-device access ownership must be received in the cold start phase, cannot wait
		// SwiftUI first screen onAppear (the first screen may never appear when the lock screen PushKit wakes up).
		WatchCallCoordinator.shared.start()
        if CloudSignalingPreference.isEnabled() {
            VoIPPushController.shared.start()
            application.registerForRemoteNotifications()
        }
        // Wake CoreBluetooth State Restoration & CallKit/SMS handlers immediately on cold
        // background launch (e.g. after app termination / OS relaunch for BLE events),
        // without waiting for SwiftUI RootView.onAppear.
        let restoredIDs = (launchOptions?[.bluetoothCentrals] as? [String]) ?? []
        let appStateName = UIApplication.shared.applicationState == .background ? "background"
            : (UIApplication.shared.applicationState == .inactive ? "inactive" : "active")
        Task {
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "ios", category: "ble_lifecycle", phase: "launch",
                title: "App didFinishLaunching",
                fields: [
                    "app_state": appStateName,
                    "ble_restore_ids": restoredIDs.joined(separator: ","),
                    "starts_ble": String(policy.startsBluetooth),
                    "mode": ConnectionModePreference.selected().rawValue
                ]
            )
        }
        if iTamasWidgetControlBridge.bootstrap == nil {
            iTamasWidgetControlBridge.bootstrap = {
                guard UIApplication.shared.isProtectedDataAvailable else { return }
                let activeModel = iTamasIPadApp.productionModel
                activeModel.start(sceneIsActive: UIApplication.shared.applicationState == .active)
            }
        }
        if launchOptions?[.bluetoothCentrals] != nil
            || UIApplication.shared.applicationState == .background
            || policy.startsBluetooth {
            // Do NOT rely on iTamasBackgroundRuntime.bootstrapBLE (which may still be nil
            // before SwiftUI App.init() runs on a cold background launch). Start productionModel directly!
            let activeModel = iTamasIPadApp.productionModel
            activeModel.start(sceneIsActive: UIApplication.shared.applicationState == .active)
        }
#if DEBUG
        print(String(describing: !CloudSignalingPreference.isEnabled()
            ? "[iTamas Local] Skipped APNs with PushKit Registration"
            : "[iTamas APNs] Common notification started with PushKit registration").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
        return true
    }

    func applicationWillTerminate(_ application: UIApplication) {
        let model = iTamasIPadApp.productionModel
        let bluetoothReady = model.voble.liveActivityLinkReady
        let blePaired = !PairedAndroidDeviceStore.records().isEmpty && !BridgeUserConnection.paused
        let remoteReady = model.remoteRelay.isReadyForCommands
        let remoteEnabled = model.remoteRelay.enabled && !model.remoteRelay.serverURL.isEmpty
        // Keep OS-level auto-reconnect armed on the paired Finding Accessory peripheral,
        // and keep Dynamic Island & Lock Screen alive across termination when BLE/Remote is paired.
        if blePaired {
            model.vobleHub.armAutoReconnectForTermination()
        }
        LiveActivityController.prepareForTermination(bluetoothReady: bluetoothReady)
        if remoteEnabled && !bluetoothReady {
            AppReopenReminder.scheduleForRemoteTermination()
        }
        Task {
            await AgentVerboseTraceRecorder.shared.recordEvent(
                source: "ios", category: "ble_lifecycle", phase: "terminate",
                title: "App applicationWillTerminate",
                fields: ["app_state": String(application.applicationState.rawValue),
                         "bluetooth_ready": String(bluetoothReady)]
            )
        }
    }

    func applicationDidBecomeActive(_ application: UIApplication) {
        // The first authorization popup may be later than didFinishLaunching returns; re-registration is idempotent when returning to the foreground.
        guard CloudSignalingPreference.isEnabled() else { return }
        VoIPPushController.shared.start()
        application.registerForRemoteNotifications()
        Task { await VoIPPushController.shared.syncRegistration() }
    }

    func application(
        _ application: UIApplication,
        didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
    ) {
        guard CloudSignalingPreference.isEnabled() else { return }
        VoIPPushController.shared.storeAlertToken(deviceToken)
#if DEBUG
        print(String(describing: "[iTamas APNs] Common Notice  token It has been updated; number of bytes=\(deviceToken.count)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
    }

    func application(
        _ application: UIApplication,
        didFailToRegisterForRemoteNotificationsWithError error: Error
    ) {
        guard CloudSignalingPreference.isEnabled() else { return }
        VoIPPushController.shared.clearAlertToken()
#if DEBUG
        print(String(describing: "[iTamas APNs] Common Notice  token Failed to register:\(error.localizedDescription)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
    }

    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        guard CloudSignalingPreference.isEnabled() else {
            completionHandler(.noData)
            return
        }
        if userInfo["event"] as? String == "call_owner" {
            IncomingCallNotifier.shared.reconcilePush(userInfo)
        }
        if userInfo["event"] as? String == "call_owner",
           let owner = userInfo["owner"] as? String,
           owner == "watch" || owner == "android" {
            let callID = userInfo["call_id"] as? String
            let uuid = (userInfo["call_uuid"] as? String).flatMap(UUID.init(uuidString:))
            let generation = (userInfo["generation"] as? NSNumber)?.uint64Value
            let phase = userInfo["phase"] as? String
            if CallKitController.shared.matchesCurrentCall(
                callID: callID, uuid: uuid, generation: generation
            ) {
                // Cloud answer acknowledgment and the Android call_owner push can
                // arrive out of order. A prepared/answered cloud session already
                // proves this iPhone owns the call; do not end it as answeredElsewhere.
                let answered = CallKitController.shared.currentCallIsAnswered
                    || IPhoneCloudCallSession.shared.answered
                if owner == "android", phase == "active", answered {
                    completionHandler(.noData)
                    return
                }
                let reason: CXCallEndedReason
                if owner == "android" {
                    reason = phase == "active" ? .answeredElsewhere : .remoteEnded
                } else {
                    reason = phase == "active" ? .answeredElsewhere : .declinedElsewhere
                }
                CallKitController.shared.reportCurrentCallEnded(reason: reason)
                IPhoneCloudCallSession.shared.stop()
                completionHandler(.newData)
            } else {
                completionHandler(.noData)
            }
            return
        }
        do {
            let pushed = try IncomingRemoteSMS(userInfo: userInfo)
            if SMSNotificationCoordinator.shared.hasLocal(agentID: pushed.agentID, deliveryID: pushed.deliveryID) {
                completionHandler(.noData)
                return
            }
            SMSNotificationCoordinator.shared.markPush(agentID: pushed.agentID,
                                                        deliveryID: pushed.deliveryID)
            let saved = persistRemoteSMS(pushed)
            if saved {
                NotificationCenter.default.post(name: .airsimRemoteSMSReceived, object: nil)
            }
            completionHandler(saved ? .newData : .noData)
        } catch RemoteSMSPushError.unsupportedEvent {
            completionHandler(.noData)
        } catch {
#if DEBUG
            print(String(describing: "[iTamas APNs] SMS Push Resolution Failed:\(error.localizedDescription)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
#endif
            completionHandler(.failed)
        }
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let info = notification.request.content.userInfo
        if notification.request.identifier == "itamas.settings.notification-test" {
            completionHandler([.banner, .list, .sound])
            return
        }
        if notification.request.identifier == AppReopenReminder.identifier {
            completionHandler([])
            return
        }
        if info["event"] as? String == "call_owner" {
            IncomingCallNotifier.shared.reconcilePush(info)
            completionHandler(CallNotificationTruth.isMissedPush(info) ? [.banner, .list, .badge] : [])
            return
        }
        if info["event"] as? String == "missed_call" {
            completionHandler([.banner, .list, .badge]); return
        }
        if notification.request.content.userInfo["event"] as? String == "other_android_incoming" {
            completionHandler([.banner, .list]); return
        }
        let event = info["event"] as? String
        if event == "incoming_sms_local" || event == "incoming_sms" {
            let sender = event == "incoming_sms_local" ? info["sender"] as? String
                : ((try? IncomingRemoteSMS(userInfo: info))?.sender ?? info["sender"] as? String)
            if let sender, ThreadAlerts.muted(sender) || SMSNotificationCoordinator.shared.isViewing(sender) {
                completionHandler([])
                return
            }
            if SMSNotificationReadBridge.isSpamPayload(
                content: notification.request.content.body,
                sender: sender ?? notification.request.content.title
            ) {
                completionHandler([])
                return
            }
        }
        if info["event"] as? String == "incoming_sms_local" {
            completionHandler([.banner, .list, .sound, .badge])
            return
        }
        guard info["event"] as? String == "incoming_sms" else {
            completionHandler([])
            return
        }
        if let pushed = try? IncomingRemoteSMS(userInfo: notification.request.content.userInfo) {
            SMSNotificationCoordinator.shared.markPush(agentID: pushed.agentID,
                                                        deliveryID: pushed.deliveryID)
        }
        completionHandler([.banner, .list, .sound, .badge])
    }

    func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let actionIdentifier = response.actionIdentifier
        if response.notification.request.content.userInfo["event"] as? String == "reopen_itamas" {
            // A default notification tap already foregrounds the app. Do not route
            // this reminder into the incoming-call or message presentation paths.
            AppReopenReminder.cancel()
            completionHandler(); return
        }
        let info = response.notification.request.content.userInfo
        let event = info["event"] as? String
        if actionIdentifier == UNNotificationDismissActionIdentifier,
           event == "incoming_sms" || event == "incoming_sms_local"
            || response.notification.request.content.categoryIdentifier == "itamas.incoming_sms" {
            markNotificationSMSRead(info: info, event: event, content: response.notification.request.content)
            completionHandler()
            return
        }
        if actionIdentifier == "itamas.sms.copy_code" {
            let otp = (info["otp_code"] as? String).flatMap({ $0.isEmpty ? nil : $0 })
                ?? SMSVerificationCodeExtractor.extract(from: response.notification.request.content.body)
            if let otp, !otp.isEmpty {
                UIPasteboard.general.string = otp
            }
            markNotificationSMSRead(info: info, event: event, content: response.notification.request.content)
            completionHandler()
            return
        }
        if actionIdentifier == "itamas.sms.reply",
           let textResponse = response as? UNTextInputNotificationResponse {
            let replyText = textResponse.userText.trimmingCharacters(in: .whitespacesAndNewlines)
            let pushed = event == "incoming_sms" ? (try? IncomingRemoteSMS(userInfo: info)) : nil
            let sender = (pushed?.sender ?? info["sender"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            markNotificationSMSRead(info: info, event: event, content: response.notification.request.content)
            if !sender.isEmpty && !replyText.isEmpty {
                iTamasBackgroundRuntime.bootstrapBLE?()
                Task { @MainActor in
                    await iTamasBackgroundRuntime.sendSMSReply?(sender, replyText)
                    completionHandler()
                }
                return
            }
            completionHandler()
            return
        }
        if actionIdentifier == UNNotificationDefaultActionIdentifier,
           event == "incoming_sms" || event == "incoming_sms_local" {
            let pushed = event == "incoming_sms" ? (try? IncomingRemoteSMS(userInfo: info)) : nil
            markNotificationSMSRead(info: info, event: event, content: response.notification.request.content)
            // Encrypted pushes carry no plaintext sender; the decrypted one opens the conversation.
            let sender = (pushed?.sender ?? info["sender"] as? String)?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if let sender, !sender.isEmpty { IncomingSMSPresentationRequest.markPending(sender: sender) }
            NotificationCenter.default.post(
                name: .airsimOpenSMSConversation,
                object: nil,
                userInfo: sender.flatMap { $0.isEmpty ? nil : ["sender": $0] }
            )
            completionHandler()
            return
        }
        if actionIdentifier == UNNotificationDefaultActionIdentifier,
           event == "incoming_call" || event == "incoming_call_mirror" || event == "missed_call"
               || event == "other_android_incoming" || CallNotificationTruth.isMissedPush(info)
               || response.notification.request.content.categoryIdentifier == IncomingCallNotification.categoryIdentifier {
            RecentCallNotificationDestination(info).markPending()
            NotificationCenter.default.post(name: .airsimOpenRecentCall, object: nil)
            completionHandler()
            return
        }
        guard actionIdentifier == IncomingCallNotification.answerActionIdentifier
                || actionIdentifier == IncomingCallNotification.rejectActionIdentifier,
              let callID = (response.notification.request.content.userInfo["action_call_id"]
                ?? response.notification.request.content.userInfo[IncomingCallNotification.callIDKey]) as? String else {
            completionHandler()
            return
        }

        Task { @MainActor in
            defer {
                center.removeDeliveredNotifications(
                    withIdentifiers: [response.notification.request.identifier]
                )
                completionHandler()
            }
            do {
                if callID.hasPrefix("local:") {
                    guard let model = CallKitController.shared.handler as? AppModel else { throw DeviceCallRoutingError.stale }
                    _ = try await model.performOwnedIncomingNotificationAction(actionIdentifier, callID: callID)
                    return
                }
                guard let api = await coldLaunchCallHandler.availableSamsungAPI() else {
                    throw CallKitBridgeError.noReachableTransport
                }
                let status = try await api.callStatus()
                // The same call that is still ringing must be matched, preventing the user from misoperating a new call by clicking on the expiration notification.
                guard status.active?.id == callID,
                      status.active?.direction == "incoming",
                      let state = status.active?.state,
                      ["incoming", "waiting"].contains(state) else { return }

                if actionIdentifier == IncomingCallNotification.answerActionIdentifier {
                    try await api.answerCall(callID: callID)
                } else {
                    _ = try await api.rejectCall(callID: callID)
                }
            } catch {
                Self.reportActionFailure(error)
            }
        }
    }

    private static func reportActionFailure(_ error: Error) {
        let content = UNMutableNotificationContent()
        content.title = "iTamas operation failed"
        content.body = error.localizedDescription
        content.sound = .default
        UNUserNotificationCenter.current().add(
            UNNotificationRequest(
                identifier: "airsim.call-action-failed.\(UUID().uuidString)",
                content: content,
                trigger: nil
            )
        )
    }

    private func persistRemoteSMS(_ pushed: IncomingRemoteSMS) -> Bool {
        // The long content is previewed in the APNs payload, waiting for the next time the full body is synchronized with the agent to avoid two local occurrences.
        guard !pushed.contentTruncated else { return false }
        let saved = PairedAndroidDeviceStore.withSMSIdentitySnapshot { current in
            historyStore.ingestMessages([pushed.message], legacySourceAgentID: current.uniqueAgentID)
        }
        guard let saved, saved.changed else { return false }
        OTPBridge.publishMessages(saved.newMessages)
        // A background notification need not create a SwiftUI scene/AppModel.
        // Refresh counts from durable state without starting any connection.
        let store = iTamasWidgetStore()
        var snapshot = store.load()
        let stored = historyStore.loadMessages()
        let unread = visibleUnread(stored)
        snapshot.devices = snapshot.devices.map { device in
            var updated = device
            updated.unreadMessages = Set(stored.filter {
                $0.sourceAgentID == device.id && unread.contains($0.id)
            }.map(\.id)).count
            return updated
        }
        snapshot.messages = snapshot.devices.flatMap { device in
            iTamasWidgetSnapshot.recentRecords(stored, for: device.id,
                agent: \.sourceAgentID, date: \.timestamp).map { message in
                .init(agentID: message.sourceAgentID, date: message.timestamp, incoming: !message.isOutgoing,
                      contentPreview: iTamasWidgetSnapshot.messagePreview(message.content),
                      unread: unread.contains(message.id))
            }
        }
        if store.save(snapshot) { WidgetCenter.shared.reloadTimelines(ofKind: iTamasWidgetSnapshot.kind) }
        syncApplicationIconBadgeFromHistory(records: stored, unread: unread)
        return true
    }

    private func markNotificationSMSRead(
        info: [AnyHashable: Any],
        event: String?,
        content: UNNotificationContent
    ) {
        let pushed = event == "incoming_sms" ? (try? IncomingRemoteSMS(userInfo: info)) : nil
        let sender = (pushed?.sender ?? info["sender"] as? String)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
            ?? (content.threadIdentifier.hasPrefix("airsim-sms-")
                ? String(content.threadIdentifier.dropFirst("airsim-sms-".count))
                : nil)
        let deliveryID = pushed?.deliveryID ?? (info["delivery_id"] as? String)
        let agentID = pushed?.agentID ?? (info["agent_id"] as? String)
        if let pushed {
            SMSNotificationCoordinator.shared.markPush(agentID: pushed.agentID,
                                                        deliveryID: pushed.deliveryID)
            _ = persistRemoteSMS(pushed)
            historyStore.markMessagesRead([pushed.message])
        }
        if let allMessages = historyStore.messageSnapshot() {
            let senderKey = sender.flatMap { $0.isEmpty ? nil : SMSConversationPresentation.conversationKey($0) }
            let matching = allMessages.filter { msg in
                guard !msg.isOutgoing else { return false }
                if let agentID, !agentID.isEmpty, let source = msg.sourceAgentID, source != agentID { return false }
                if let deliveryID, !deliveryID.isEmpty, msg.deliveryID == deliveryID {
                    return agentID == nil || msg.sourceAgentID == nil || msg.sourceAgentID == agentID
                }
                if let senderKey, SMSConversationPresentation.conversationKey(msg.sender) == senderKey {
                    return true
                }
                return false
            }
            if !matching.isEmpty {
                historyStore.markMessagesRead(matching)
            }
        }
        if let hostHook = iTamasBackgroundRuntime.markSMSNotificationRead {
            hostHook(sender, deliveryID, agentID)
        } else {
            syncApplicationIconBadgeFromHistory()
        }
        NotificationCenter.default.post(name: .airsimRemoteSMSReceived, object: nil)
    }

    private func syncApplicationIconBadgeFromHistory(records: [SMSMessage]? = nil, unread: Set<String>? = nil) {
        let all = records ?? historyStore.loadMessages()
        AttentionBadge.publish(messages: all, unread: unread ?? visibleUnread(all),
            missed: historyStore.unseenMissedCallIDs(in: historyStore.loadCallHistory()).count)
    }
}

/// SwiftUI status center can also respond to system reception/rejection when it is not yet established; AppModel takes over handler after startup.
@MainActor
private final class ColdLaunchCallKitHandler: CallKitActionHandling {
    private let vowlan = VoWLANController()

    init() { vowlan.startBrowsing() }
    func stop() { vowlan.stopBrowsing() }

    private func selectedAgent() -> VoWLANDiscoveredAgent? {
        let candidates = vowlan.discoveredAgents.filter {
            PairedAndroidDeviceStore.permits($0.id)
                && VoWLANCredentialStore.load(agentID: $0.id) != nil
        }
        if let bound = AndroidAgentBindingPreference.selected() {
            return candidates.first { $0.id == bound }
        }
        return candidates.count == 1 ? candidates[0] : nil
    }

    func availableSamsungAPI() async -> iTamasAPI? {
        // PushKit can answer before the SwiftUI AppModel and Bonjour browser
        // have completed startup. Wait briefly for the bound device, never use
        // the legacy global credential or an arbitrary discovered Android.
        for attempt in 0..<10 {
            await vowlan.probeNow()
            if vowlan.availability.isOnlineForDisplay,
               let activeEndpoint = vowlan.availability.endpoint,
               let agent = selectedAgent(),
               agent.endpoint == activeEndpoint,
               let credential = VoWLANCredentialStore.load(agentID: agent.id) {
                return iTamasAPI(route: .vowlan(endpoint: activeEndpoint, credential: credential))
            }
            if attempt < 9 { try? await Task.sleep(for: .milliseconds(300)) }
        }
        return nil
    }

    func callKitStart(number: String) async throws {
        let intentID = CallKitController.shared.currentSystemCallUUID ?? UUID()
        guard let api = await availableSamsungAPI() else { throw CallKitBridgeError.noReachableTransport }
        guard !Task.isCancelled,
              CallKitController.shared.currentSystemCallUUID == intentID else { throw CancellationError() }
        try await api.dial(number: number, operationID: intentID)
    }
    func callKitPrepareAudioSession() throws {
        if ConnectionModePreference.selected() == .bluetooth,
           CallKitController.shared.currentIncomingPush?.isVirtual != true {
            try AVAudioSession.sharedInstance().setCategory(.playAndRecord, mode: .voiceChat,
                                                           options: [.allowBluetoothHFP])
            return
        }
        if ConnectionModePreference.selected() != .bluetooth, CloudModePreference.isEnabled(),
           CallKitController.shared.currentIncomingPush?.authenticatedMediaURL != nil {
            try IPhoneCloudCallSession.shared.prepareAudioForCallKit()
        }
    }
    func callKitAnswer(origin: CallAnswerOrigin) async throws {
        if ConnectionModePreference.selected() == .bluetooth,
           CallKitController.shared.currentIncomingPush?.isVirtual != true {
            let uuid = CallKitController.shared.currentSystemCallUUID
            for _ in 0..<25 {
                guard !Task.isCancelled, let uuid,
                      CallKitController.shared.currentSystemCallUUID == uuid else { throw CancellationError() }
                if let model = CallKitController.shared.handler as? AppModel {
                    try await model.callKitAnswer(uuid: uuid, origin: origin)
                    return
                }
                try await Task.sleep(for: .milliseconds(200))
            }
            throw CallKitBridgeError.bluetoothUnavailable
        }
        if let pushedCall = CallKitController.shared.currentIncomingPush,
           pushedCall.isVirtual {
            try VirtualCallTTSController.shared.prepare(pushedCall)
        } else if CloudModePreference.isEnabled(),
                  let pushedCall = CallKitController.shared.currentIncomingPush,
                  pushedCall.authenticatedMediaURL != nil {
            try await IPhoneCloudCallSession.shared.answer(pushedCall)
        } else if let api = await availableSamsungAPI() {
            try await api.answerCall()
        } else {
            throw CallKitBridgeError.noReachableTransport
        }
    }
    func callKitEnd() async throws {
        if ConnectionModePreference.selected() == .bluetooth,
           CallKitController.shared.currentIncomingPush?.isVirtual != true {
            guard let model = CallKitController.shared.handler as? AppModel,
                  let uuid = CallKitController.shared.currentSystemCallUUID else {
                throw CallKitBridgeError.bluetoothUnavailable
            }
            try await model.callKitEnd(uuid: uuid)
            return
        }
        if VirtualCallTTSController.shared.isPrepared
            || CallKitController.shared.currentIncomingPush?.isVirtual == true {
            VirtualCallTTSController.shared.stop()
            return
        }
        if CloudModePreference.isEnabled(),
           let pushedCall = CallKitController.shared.currentIncomingPush,
            pushedCall.authenticatedMediaURL != nil {
            if IPhoneCloudCallSession.shared.isPrepared {
                await IPhoneCloudCallSession.shared.end()
            } else {
                try await IPhoneCloudCallSession.shared.reject(pushedCall)
            }
            return
        }
        guard let api = await availableSamsungAPI() else { throw CallKitBridgeError.noReachableTransport }
        let call = (try? await api.callStatus())?.active
        if let call,
           call.direction == "incoming",
           ["incoming", "waiting"].contains(call.state) {
            _ = try await api.rejectCall(callID: call.id)
        } else {
            try await api.hangupCall(callID: call?.id)
        }
    }
    func callKitSetMuted(_ muted: Bool) async {
        if VirtualCallTTSController.shared.isPrepared {
            VirtualCallTTSController.shared.setMuted(muted)
            return
        }
        IPhoneCloudCallSession.shared.setMuted(muted)
        if !IPhoneCloudCallSession.shared.isPrepared,
           let api = await availableSamsungAPI() { try? await api.setAudioMuted(muted) }
    }
    func callKitPlayDTMF(_ digits: String) async throws {
        if VirtualCallTTSController.shared.isPrepared { return }
        for digit in digits where "0123456789*#".contains(digit) {
            guard let api = await availableSamsungAPI() else { throw CallKitBridgeError.noReachableTransport }
            try await api.sendDTMF(String(digit))
        }
    }
    func callKitAudioSessionDidActivate() async {
        if VirtualCallTTSController.shared.isPrepared {
            VirtualCallTTSController.shared.start()
        } else if IPhoneCloudCallSession.shared.hasActiveCall {
            IPhoneCloudCallSession.shared.startAudioWithRetry()
        }
    }
    func callKitAudioSessionDidDeactivate() {
        if VirtualCallTTSController.shared.isPrepared { VirtualCallTTSController.shared.stop() }
        else { IPhoneCloudCallSession.shared.stopAudio() }
    }
    func callKitProviderDidReset() async {
        if VirtualCallTTSController.shared.isPrepared { VirtualCallTTSController.shared.stop() }
        else { IPhoneCloudCallSession.shared.stopAudio() }
    }
    func callKitDidFail(_ message: String) {}
}

enum VoBLEStandbyPolicy {
    static func usesBluetooth(mode: iTamasConnectionMode, remoteOnly: Bool) -> Bool {
        (mode == .bluetooth || mode == .localDual) && !remoteOnly
    }

    static func needsPlayback(native: Bool, manual: Bool, relay: Bool) -> Bool {
        !native && (manual || relay)
    }
}

enum BackgroundStandbyPreference {
    static let key = "airsim.background-standby-enabled"

    /// Off by default: silent audio keeps the process alive but is expensive.
    static func isEnabled(defaults: UserDefaults = .standard) -> Bool {
        defaults.object(forKey: key) as? Bool ?? false
    }
}

/// Maintain silent playback in Personal Sideload mode, allowing iOS to continue module polling after the screen is off.
@MainActor
final class BackgroundStandbyController {
    private var audioPlayer: AVAudioPlayer?
    var audioGraphPrepared: Bool { audioPlayer != nil }
    private let keepAliveWavData: Data
    private var enabled = false
    private var appIsBackground = false
    private var suspendedForCall = false
    private var disconnectCuePending = false

    private var isStandbyActive: Bool {
        enabled
    }

    func setDisconnectCuePending(_ pending: Bool) {
        disconnectCuePending = pending
        if pending {
            retryTask?.cancel()
            retryTask = nil
            if audioPlayer?.isPlaying == true { stop(deactivateSession: false) }
        } else {
            ensureRunning()
        }
    }
    private var retryTask: Task<Void, Never>?
    private var watchdogTask: Task<Void, Never>?
    private var interruptionObserver: NSObjectProtocol?
    private var routeChangeObserver: NSObjectProtocol?
    private var mediaServicesResetObserver: NSObjectProtocol?
    private var lastTraceAt: Date = .distantPast

    init() {
        // Generate an in-memory 1-second 8 kHz 16-bit mono WAV containing an imperceptible
        // 1-LSB micro-dither (+/-1 out of 32767 = -90 dBFS, played at volume 0.01 = -130 dBFS).
        // Completely inaudible to human ears, yet prevents iOS 18-26 mediaserverd from flagging
        // pure zero-fill audio as dead silence and suspending the process in the background.
        keepAliveWavData = Self.makeInaudibleKeepAliveWAV()

        interruptionObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.interruptionNotification,
            object: nil,
            queue: .main
        ) { [weak self] notification in
            Task { @MainActor [weak self] in
                self?.handleInterruption(notification)
            }
        }
        routeChangeObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.routeChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard let self, self.isStandbyActive, !self.suspendedForCall, !self.disconnectCuePending else { return }
                if self.audioPlayer?.isPlaying != true {
                    self.ensureRunning()
                }
            }
        }
        mediaServicesResetObserver = NotificationCenter.default.addObserver(
            forName: AVAudioSession.mediaServicesWereResetNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor [weak self] in
                self?.audioPlayer = nil
                self?.ensureRunning()
            }
        }
    }

    deinit {
        retryTask?.cancel()
        watchdogTask?.cancel()
        if let interruptionObserver {
            NotificationCenter.default.removeObserver(interruptionObserver)
        }
        if let routeChangeObserver {
            NotificationCenter.default.removeObserver(routeChangeObserver)
        }
        if let mediaServicesResetObserver {
            NotificationCenter.default.removeObserver(mediaServicesResetObserver)
        }
    }

    private static func makeInaudibleKeepAliveWAV() -> Data {
        let sampleRate: UInt32 = 8_000
        let sampleCount = Int(sampleRate)
        let dataBytes = UInt32(sampleCount * 2)
        var wav = Data(capacity: 44 + Int(dataBytes))
        func appendU16(_ v: UInt16) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 2)) }
        func appendU32(_ v: UInt32) { var le = v.littleEndian; wav.append(Data(bytes: &le, count: 4)) }
        wav.append(contentsOf: "RIFF".utf8)
        appendU32(36 + dataBytes)
        wav.append(contentsOf: "WAVE".utf8)
        wav.append(contentsOf: "fmt ".utf8)
        appendU32(16)
        appendU16(1) // PCM
        appendU16(1) // mono
        appendU32(sampleRate)
        appendU32(sampleRate * 2)
        appendU16(2)
        appendU16(16)
        wav.append(contentsOf: "data".utf8)
        appendU32(dataBytes)
        for i in 0..<sampleCount {
            let sample: Int16 = (i & 1) == 0 ? 1 : -1
            appendU16(UInt16(bitPattern: sample))
        }
        return wav
    }

    func setEnabled(_ enabled: Bool) {
        guard self.enabled != enabled else {
            if enabled && audioPlayer?.isPlaying != true { ensureRunning() }
            return
        }
        self.enabled = enabled
        refreshActiveState()
    }

    private func refreshActiveState() {
        if isStandbyActive {
            ensureRunning()
            startWatchdogIfNeeded()
        } else {
            watchdogTask?.cancel()
            watchdogTask = nil
            stop(deactivateSession: true)
        }
    }

    /// Apply the current standby policy before a lifecycle transition
    /// so iOS never freezes Remote Server WebSockets during foreground -> background transitions.
    func setApplicationIsBackground(_ isBackground: Bool) {
        appIsBackground = isBackground
        if isStandbyActive && !suspendedForCall {
            ensureRunning()
            startWatchdogIfNeeded()
        }
    }

    /// Pre-start / re-verify silent audio when entering inactive or background.
    func prepareForBackground() {
        appIsBackground = true
        ensureRunning()
        startWatchdogIfNeeded()
    }

    /// Native Bluetooth standby never owns the audio session.
    func ensureRunning() {
        guard isStandbyActive,
              !suspendedForCall, !disconnectCuePending,
              BackgroundStandbySuspensionPolicy.shouldRunStandby(
                  callKitAudioActive: CallKitController.shared.audioSessionIsActive) else { return }
        retryTask?.cancel()
        retryTask = nil
        do {
            let session = AVAudioSession.sharedInstance()
            if audioPlayer?.isPlaying == true, session.category == .playback,
               session.mode == .default, session.categoryOptions.contains(.mixWithOthers) {
                startWatchdogIfNeeded()
                return
            }
            try session.setCategory(.playback, mode: .default, options: [.mixWithOthers])
            try session.setActive(true)
            let wasPlaying = (audioPlayer?.isPlaying == true)
            if audioPlayer == nil {
                let p = try AVAudioPlayer(data: keepAliveWavData)
                p.numberOfLoops = -1
                p.volume = 0.01
                p.prepareToPlay()
                audioPlayer = p
            }
            guard let player = audioPlayer else { return }
            if !player.isPlaying {
                player.numberOfLoops = -1
                player.volume = 0.01
                if !player.play() {
                    // Recreate player cleanly if iOS invalidated it across a CallKit session transition.
                    let fresh = try AVAudioPlayer(data: keepAliveWavData)
                    fresh.numberOfLoops = -1
                    fresh.volume = 0.01
                    fresh.prepareToPlay()
                    _ = fresh.play()
                    audioPlayer = fresh
                }
            }
            startWatchdogIfNeeded()
            if !wasPlaying && Date().timeIntervalSince(lastTraceAt) >= 15 {
                lastTraceAt = Date()
                Task {
                    await AgentVerboseTraceRecorder.shared.recordEvent(
                        source: "ios", category: "background", phase: "standby_running",
                        title: "Silent Audio Maintenance active",
                        fields: ["bg": String(appIsBackground)]
                    )
                }
            }
        } catch {
            audioPlayer = nil
            scheduleRetry()
        }
    }

    private func startWatchdogIfNeeded() {
        guard isStandbyActive, watchdogTask == nil else { return }
        watchdogTask = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(15), tolerance: .seconds(1))
                guard !Task.isCancelled, let self else { return }
                guard self.isStandbyActive else {
                    self.watchdogTask = nil
                    return
                }
                if !self.suspendedForCall && !self.disconnectCuePending
                    && !CallKitController.shared.audioSessionIsActive
                    && self.audioPlayer?.isPlaying != true {
                    self.ensureRunning()
                }
            }
        }
    }

    /// The call PCM must own the voiceChat session and cannot compete with background silent playback.
    func suspendForCall() {
        guard BackgroundStandbySuspensionPolicy.shouldStopAudio(
            isAlreadySuspended: suspendedForCall
        ) else { return }
        suspendedForCall = true
        stop(deactivateSession: BackgroundStandbySuspensionPolicy.shouldDeactivateSession(
            callKitAudioActive: CallKitController.shared.audioSessionIsActive))
    }

    func resumeAfterCall() {
        suspendedForCall = false
        ensureRunning()
        if isStandbyActive && !disconnectCuePending {
            // Re-verify once after CallKit finishes tearing down its audio session (~1.2s).
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(1_200))
                guard let self, self.isStandbyActive, !self.suspendedForCall, !self.disconnectCuePending else { return }
                if self.audioPlayer?.isPlaying != true {
                    self.ensureRunning()
                }
            }
        }
    }

    private func stop(deactivateSession: Bool) {
        retryTask?.cancel()
        retryTask = nil
        let ownedPlayback = audioPlayer != nil
        audioPlayer?.stop()
        audioPlayer = nil
        if ownedPlayback, deactivateSession,
           BackgroundStandbySuspensionPolicy.shouldDeactivateSession(
               callKitAudioActive: CallKitController.shared.audioSessionIsActive) {
            try? AVAudioSession.sharedInstance().setActive(
                false,
                options: .notifyOthersOnDeactivation
            )
        }
    }

    private func scheduleRetry() {
        guard retryTask == nil, isStandbyActive, !suspendedForCall else { return }
        retryTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(1.5))
            guard !Task.isCancelled else { return }
            self?.retryNow()
        }
    }

    private func retryNow() {
        retryTask = nil
        ensureRunning()
    }

    private func handleInterruption(_ notification: Notification) {
        guard let rawType = notification.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: rawType),
              type == .ended else { return }
        ensureRunning()
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(600))
            guard let self, self.isStandbyActive, !self.suspendedForCall, !self.disconnectCuePending else { return }
            if self.audioPlayer?.isPlaying != true {
                self.ensureRunning()
            }
        }
    }
}

/// Only explicit terminal evidence may label a notification as missed.
enum CallNotificationTruth {
    static func isMissed(_ call: CallRecord) -> Bool {
        call.isTerminal && call.direction == "incoming" && call.missed && call.connectedAt == nil
    }
    static func isMissedPush(_ info: [AnyHashable: Any]) -> Bool {
        info["event"] as? String == "call_owner" && info["phase"] as? String == "ended"
            && info["direction"] as? String == "incoming" && info["missed"] as? Bool == true
            && info["notification_status"] as? String == "missed"
    }
    // An absent agent must never act as a wildcard across paired devices.
    static func matches(_ left: [AnyHashable: Any], _ right: [AnyHashable: Any]) -> Bool {
        guard let agent = left["agent_id"] as? String, !agent.isEmpty,
              agent == right["agent_id"] as? String,
              let call = left["call_id"] as? String, !call.isEmpty,
              call == right["call_id"] as? String else { return false }
        if let a = left["generation"] as? NSNumber, let b = right["generation"] as? NSNumber, a != b { return false }
        if let a = left["call_uuid"] as? String, let b = right["call_uuid"] as? String, a != b { return false }
        return true
    }
    static func key(_ info: [AnyHashable: Any]) -> String? {
        guard let agent = info["agent_id"] as? String, !agent.isEmpty,
              let call = info["call_id"] as? String, !call.isEmpty else { return nil }
        // Native Android IDs are UUIDs, never reused across calls. Legacy history
        // without a generation can therefore match its cloud notification safely.
        return Data(agent.utf8).base64EncodedString() + ":" + Data(call.utf8).base64EncodedString()
    }
    static func info(_ call: CallRecord) -> [AnyHashable: Any] {
        var info: [AnyHashable: Any] = [
            "agent_id": call.sourceAgentID ?? "", "call_id": call.androidID ?? call.sourceCallID ?? call.id
        ]
        if let number = call.number { info["number"] = number }
        return info
    }
    static func body(number: String?, callerName: String?, slotIndex: Int?) -> String {
        let number = number.flatMap { $0.isEmpty ? nil : $0 } ?? "Unknown number"
        let name = callerName.flatMap { $0.isEmpty ? nil : $0 }
        var parts = [name == nil || name == number ? number : "\(name!) · \(number)"]
        if let slotIndex, slotIndex >= 0 { parts.append("SIM \(slotIndex + 1)") }
        return parts.joined(separator: " · ")
    }

    static func missedBody(number: String?, callerName: String?) -> String {
        let number = number.flatMap { $0.isEmpty ? nil : $0 } ?? L10n.t("Unknown number")
        let name = callerName.flatMap { $0.isEmpty ? nil : $0 }
        if let name, name != number {
            return name
        }
        return number
    }
}

/// App Send local notifications after module incoming calls are detected in the background; do not rely APNs Or a remote server.
@MainActor
final class IncomingCallNotifier {
    static let shared = IncomingCallNotifier()
    private let launchedAt = Date()
    private var missedTasks: [String: Task<Void, Never>] = [:]
    private var missedIDs = Set(UserDefaults.standard.stringArray(forKey: "airsim.missed-notification.ids.v1") ?? [])
    private(set) var currentCallID: String?
    private var notifiedCallIDs: [String] = []

    func requestAuthorization() {
        IncomingCallNotification.registerCategory()
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, error in
#if DEBUG
            if let error {
                print(String(describing: "[iTamas APNs] Notice of Authorization Failure:\(error.localizedDescription)").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
            } else {
                print(String(describing: "[iTamas APNs] Notification of Authorization Status:\(granted ? "It has been allowed" : "Not allowed")").replacingOccurrences(of: "[\\x{2E80}-\\x{9FFF}\\x{F900}-\\x{FAFF}\\x{20000}-\\x{323AF}]+", with: "[external text]", options: .regularExpression))
            }
#endif
            Task { @MainActor in
                guard CloudSignalingPreference.isEnabled() else { return }
                VoIPPushController.shared.start()
                UIApplication.shared.registerForRemoteNotifications()
            }
        }
    }

    func reconcilePush(_ info: [AnyHashable: Any]) {
        guard ["active", "ended"].contains(info["phase"] as? String ?? "") else { return }
        removeStaleIncoming(info: info)
        if CallNotificationTruth.isMissedPush(info), let key = CallNotificationTruth.key(info) {
            missedTasks.removeValue(forKey: key)?.cancel()
            remember(key)
            let center = UNUserNotificationCenter.current()
            center.removeDeliveredNotifications(withIdentifiers: [localMissedID(key)])
            center.removePendingNotificationRequests(withIdentifiers: [localMissedID(key)])
        }
    }

    private func localMissedID(_ key: String) -> String {
        "airsim.missed." + SHA256.hash(data: Data(key.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    private func remember(_ key: String) {
        missedIDs.insert(key)
        if missedIDs.count > 512 { missedIDs = [key] }
        UserDefaults.standard.set(Array(missedIDs), forKey: "airsim.missed-notification.ids.v1")
    }
    private func removeStaleIncoming(info: [AnyHashable: Any]) {
        let center = UNUserNotificationCenter.current()
        Task { @MainActor in
            let delivered = await center.deliveredNotifications()
            let stale = delivered.filter {
                [IncomingCallNotification.categoryIdentifier, IncomingCallNotification.mirrorCategoryIdentifier]
                    .contains($0.request.content.categoryIdentifier)
                    && CallNotificationTruth.matches(info, $0.request.content.userInfo)
            }.map { $0.request.identifier }
            center.removeDeliveredNotifications(withIdentifiers: stale)
        }
    }

    func reconcileHistory(
        _ records: [CallRecord],
        previous: [CallRecord],
        callerName: (String?) -> String,
        badgeCount: (@MainActor () -> Int)? = nil
    ) {
        let old = Dictionary(previous.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for call in records where call.isTerminal && old[call.id] != call {
            let info = CallNotificationTruth.info(call)
            removeStaleIncoming(info: info)
            if let key = CallNotificationTruth.key(info), !CallNotificationTruth.isMissed(call) {
                missedTasks.removeValue(forKey: key)?.cancel()
                if call.connectedAt != nil {
                    remember(key)
                    UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [localMissedID(key)])
                }
            }
            // Never replay imported history on launch. An old Agent's explicit
            // missed fact remains eligible even when cloud signaling is enabled.
            guard (call.endedAt ?? call.updatedAt).timeIntervalSinceReferenceDate >= launchedAt.timeIntervalSinceReferenceDate,
                  CallNotificationTruth.isMissed(call), let key = CallNotificationTruth.key(info),
                  !missedIDs.contains(key), missedTasks[key] == nil else { continue }
            let body = CallNotificationTruth.missedBody(number: call.number, callerName: callerName(call.number))
            missedTasks[key] = Task { @MainActor [weak self] in
                try? await Task.sleep(for: .seconds(2))
                guard let self else { return }
                defer { self.missedTasks[key] = nil }
                guard !Task.isCancelled, !self.missedIDs.contains(key) else { return }
                let delivered = await UNUserNotificationCenter.current().deliveredNotifications()
                guard !Task.isCancelled, !self.missedIDs.contains(key) else { return }
                if delivered.contains(where: { CallNotificationTruth.isMissedPush($0.request.content.userInfo)
                    && CallNotificationTruth.matches(info, $0.request.content.userInfo) }) {
                    self.remember(key)
                    return
                }
                let content = UNMutableNotificationContent()
                content.title = L10n.t("Missed Call")
                content.body = body
                content.userInfo = info.merging(["event": "missed_call"]) { _, new in new }
                content.categoryIdentifier = "AIRSIM_MISSED_CALL"
                if let count = badgeCount?() {
                    content.badge = NSNumber(value: max(0, count))
                }
                // No second ring. Cloud's later alert replaces this local record.
                do {
                    try await UNUserNotificationCenter.current().add(UNNotificationRequest(
                        identifier: self.localMissedID(key), content: content, trigger: nil))
                    // APNs or corrected history may arrive while add() yields.
                    if Task.isCancelled || self.missedIDs.contains(key) {
                        UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [self.localMissedID(key)])
                        UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [self.localMissedID(key)])
                    } else { self.remember(key) }
                } catch { /* A later history update may retry. */ }
            }
        }
    }

    func update(call: CallRecord?, callerName: String?, appIsActive: Bool, presentIncoming: Bool = true) {
        if let call, !["incoming", "waiting"].contains(call.state) {
            removeStaleIncoming(info: CallNotificationTruth.info(call))
        }
        let nextID = call.flatMap { ["incoming", "waiting"].contains($0.state) ? $0.id : nil }
        if let old = currentCallID, old != nextID {
            let center = UNUserNotificationCenter.current()
            center.removeDeliveredNotifications(withIdentifiers: ["airsim.incoming.\(old)"])
            center.removePendingNotificationRequests(withIdentifiers: ["airsim.incoming.\(old)"])
        }
        currentCallID = nextID
        guard presentIncoming, !appIsActive,
              let call,
              call.direction == "incoming",
              ["incoming", "waiting"].contains(call.state),
              !notifiedCallIDs.contains(call.id) else { return }

        notifiedCallIDs.append(call.id)
        if notifiedCallIDs.count > 32 { notifiedCallIDs.removeFirst() }

        let content = UNMutableNotificationContent()
        content.title = "iTamas Incoming Call"
        content.body = CallNotificationTruth.body(number: call.number, callerName: callerName,
            slotIndex: call.slotIndex ?? call.slotID)
        content.sound = .default
        content.interruptionLevel = .timeSensitive
        content.categoryIdentifier = IncomingCallNotification.categoryIdentifier
        content.userInfo = CallNotificationTruth.info(call)
        content.userInfo["action_call_id"] = call.id
        let request = UNNotificationRequest(
            identifier: "airsim.incoming.\(call.id)",
            content: content,
            trigger: nil
        )
        UNUserNotificationCenter.current().add(request, withCompletionHandler: nil)
    }
}

/// APNs alert and local SMS sync must agree on one notification identity.
/// The key is source agent + delivery ID; the contact name is display-only.
@MainActor
final class SMSNotificationCoordinator {
    var visibleThreads: [UUID: String] = [:]

    func isViewing(_ sender: String) -> Bool {
        guard UIApplication.shared.applicationState == .active else { return false }
        return visibleThreads.values.contains(SMSConversationPresentation.conversationKey(sender))
    }

    static let shared = SMSNotificationCoordinator()
    private struct Entry: Codable {
        var key: String
        var deliveryID: String? = nil
        var agentID: String? = nil
        var pushAt: Date? = nil
        var localAt: Date? = nil
        var localIdentifier: String? = nil
        var touchedAt: Date
    }
    private let keyName = "airsim.sms.notification-ledger.v1"
    private let defaults: UserDefaults
    private var entries: [String: Entry]

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        if let data = defaults.data(forKey: keyName),
           let values = try? JSONDecoder().decode([String: Entry].self, from: data) {
            entries = values
        } else {
            entries = [:]
        }
    }

    func key(agentID: String?, deliveryID: String?) -> String {
        let agent = agentID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let delivery = deliveryID?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let raw = "\(agent)\u{0}\(delivery)"
        return SHA256.hash(data: Data(raw.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func identifier(for key: String) -> String {
        "airsim.sms.\(key.prefix(40))"
    }

    func markPush(agentID: String?, deliveryID: String?) {
        guard let deliveryID, !deliveryID.isEmpty else { return }
        let exact = key(agentID: agentID, deliveryID: deliveryID)
        let target = entries[exact]
            ?? entries.values.first(where: { entry in
                entry.deliveryID == deliveryID
                    && (agentID?.isEmpty != false || entry.agentID == nil || entry.agentID == agentID)
            })
        let key = target?.key ?? exact
        var entry = target ?? Entry(key: key, deliveryID: deliveryID, agentID: agentID,
                                    touchedAt: Date())
        entry.pushAt = Date()
        entry.touchedAt = Date()
        entries[key] = entry
        if let identifier = entry.localIdentifier {
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: [identifier])
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: [identifier])
        }
        persist()
    }

    func claimLocal(agentID: String?, deliveryID: String?) -> (key: String, identifier: String)? {
        guard let deliveryID, !deliveryID.isEmpty else { return nil }
        let exact = key(agentID: agentID, deliveryID: deliveryID)
        if entries[exact]?.pushAt != nil || entries[exact]?.localAt != nil { return nil }
        // Older Relay payloads omitted agent_id. Match a legacy entry by
        // delivery ID so a push-first arrival still suppresses local display.
        if entries.values.contains(where: { entry in
            entry.deliveryID == deliveryID
                && (agentID?.isEmpty != false || entry.agentID == nil || entry.agentID == agentID)
                && (entry.pushAt != nil || entry.localAt != nil)
        }) { return nil }
        let identifier = identifier(for: exact)
        var entry = entries[exact] ?? Entry(key: exact, deliveryID: deliveryID,
                                           agentID: agentID, touchedAt: Date())
        entry.localAt = Date()
        entry.localIdentifier = identifier
        entry.touchedAt = Date()
        entries[exact] = entry
        persist()
        return (exact, identifier)
    }

    func hasLocal(agentID: String?, deliveryID: String?) -> Bool {
        guard let deliveryID, !deliveryID.isEmpty else { return false }
        return entries.values.contains { entry in
            entry.deliveryID == deliveryID && entry.localAt != nil
                && (agentID?.isEmpty != false || entry.agentID == nil || entry.agentID == agentID)
        }
    }

    private func persist() {
        let cutoff = Date().addingTimeInterval(-7 * 24 * 60 * 60)
        entries = entries.filter { $0.value.touchedAt.timeIntervalSinceReferenceDate >= cutoff.timeIntervalSinceReferenceDate }
        if entries.count > 500 {
            let keep = entries.sorted { $0.value.touchedAt > $1.value.touchedAt }.prefix(500)
            entries = Dictionary(uniqueKeysWithValues: keep.map { ($0.key, $0.value) })
        }
        defaults.set(try? JSONEncoder().encode(entries), forKey: keyName)
    }
}

/// The new text message has been read by the agent’s +CMTI URC single bar; the app sends system notifications in the background.
@MainActor
final class IncomingSMSNotifier {

    func notify(message: SMSMessage, displayName: String, badgeCount: Int? = nil) {
        post(message: message, displayName: displayName, badgeCount: badgeCount)
    }

    private func post(message: SMSMessage, displayName: String, badgeCount: Int?) {
        guard !ThreadAlerts.muted(message.sender) else {
            Task {
                await AgentVerboseTraceRecorder.shared.recordEvent(
                    source: "ios", category: "sms", phase: "local_notification_skipped",
                    title: "iOS local SMS notification skipped", fields: ["reason": "thread_muted"]
                )
            }
            return
        }
        let effectiveDeliveryID = (message.deliveryID?.isEmpty == false)
            ? message.deliveryID!
            : "fallback:\(message.sender)|\(Int(message.timestamp.timeIntervalSince1970))|\(message.content.prefix(48))"
        guard let claim = SMSNotificationCoordinator.shared.claimLocal(
            agentID: message.sourceAgentID, deliveryID: effectiveDeliveryID) else { return }
        let content = UNMutableNotificationContent()
        let cleanedName = displayName.trimmingCharacters(in: .whitespacesAndNewlines)
        let isSavedContact = !cleanedName.isEmpty && cleanedName != message.sender
        content.title = isSavedContact ? cleanedName : message.sender
        content.subtitle = ""
        content.body = message.content
        content.categoryIdentifier = "itamas.incoming_sms"
        content.threadIdentifier = "airsim-sms-\(SMSConversationPresentation.conversationKey(message.sender))"
        if let badgeCount {
            content.badge = NSNumber(value: max(0, badgeCount))
        }
        var info = ["event": "incoming_sms_local", "sender": message.sender]
        info["delivery_id"] = message.deliveryID
        info["agent_id"] = message.sourceAgentID
        if let otp = SMSVerificationCodeExtractor.preferred(body: message.content, hint: message.code) {
            info["otp_code"] = otp
        }
        content.userInfo = info
        let alertMode = IPhoneSMSNotificationSound.selectedMode
        content.sound = IPhoneSMSNotificationSound.selectedSound
        content.interruptionLevel = alertMode == .silent ? .passive : .active
        if alertMode == .vibrateOnly {
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        }
        let request = UNNotificationRequest(
            identifier: claim.identifier,
            content: content,
            trigger: nil
        )
        final class BackgroundTaskToken: @unchecked Sendable {
            var id: UIBackgroundTaskIdentifier = .invalid
            @MainActor func endIfNeeded() {
                if id != .invalid {
                    UIApplication.shared.endBackgroundTask(id)
                    id = .invalid
                }
            }
        }
        let bgToken = BackgroundTaskToken()
        bgToken.id = UIApplication.shared.beginBackgroundTask(withName: "iTamas.LocalSMSNotification") {
            Task { @MainActor in bgToken.endIfNeeded() }
        }
        let started = ProcessInfo.processInfo.systemUptime
        UNUserNotificationCenter.current().add(request) { error in
            let elapsedMS = Int((ProcessInfo.processInfo.systemUptime - started) * 1_000)
            let status = error.map { String(($0 as NSError).code) } ?? "accepted"
            let failed = error != nil
            Task { @MainActor in
                await AgentVerboseTraceRecorder.shared.recordEvent(
                    source: "ios", category: "sms", phase: "local_notification_submission",
                    title: "iOS local SMS notification submission",
                    fields: ["submission_ms": String(elapsedMS), "status": status],
                    isFailure: failed
                )
                bgToken.endIfNeeded()
            }
        }
    }
}

/// Remove reminders left by earlier releases when the app starts or resumes.
@MainActor
enum AppReopenReminder {
    static let identifier = "itamas.reopen-reminder"

    static func scheduleForRemoteTermination() {
        let content = UNMutableNotificationContent()
        content.title = "iTamas · " + (L10n.effectiveLanguage == .fa ? "سرور از راه دور متوقف شد" : "Remote Server Paused")
        content.body = L10n.effectiveLanguage == .fa
            ? "اپ از Recent Apps بسته شد. برای دریافت تماس و پیامک از راه دور، لمس کنید تا دوباره باز شود (فقط به صفحه اصلی برگردید و نبندید)."
            : "App was swiped closed. Tap to reopen so Remote Server can receive calls & SMS in the background."
        content.sound = .default
        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: 1.0, repeats: false)
        let req = UNNotificationRequest(identifier: identifier, content: content, trigger: trigger)
        UNUserNotificationCenter.current().add(req) { _ in }
    }

    static func cancel() {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }
}

enum ThreadAlerts {
    private static func key(_ sender: String) -> String {
        "itamas.sms.muted." + SMSConversationPresentation.conversationKey(sender)
    }
    static func muted(_ sender: String) -> Bool { UserDefaults.standard.bool(forKey: key(sender)) }
    static func set(_ muted: Bool, _ sender: String) { UserDefaults.standard.set(muted, forKey: key(sender)) }
    static func toggle(_ sender: String) { set(!muted(sender), sender) }
}

/// Keep the notification extension snapshot and the icon on the same revision.
/// While iOS applies a count, retain only the most recent pending count.
@MainActor
enum AttentionBadge {
    private static var writing = false
    private static var pending: Int?

    static func publish(messages: [SMSMessage], unread: Set<String>, missed: Int) {
        var counts: [String: Int] = [:]
        if !unread.isEmpty {
            for message in messages where !message.isOutgoing && unread.contains(message.id) {
                counts[SMSNotificationReadBridge.badgeKey(sender: message.sender, agentID: message.sourceAgentID), default: 0] += 1
            }
        }
        let total = unread.count + missed
        SMSNotificationReadBridge.publishBadgeSnapshot(totalBadge: total, unreadCountBySenderKey: counts)
        pending = total
        drain()
    }

    private static func drain() {
        guard !writing, let total = pending else { return }
        pending = nil
        if #available(iOS 16.0, *) {
            writing = true
            UNUserNotificationCenter.current().setBadgeCount(total) { _ in
                Task { @MainActor in
                    AttentionBadge.writing = false
                    AttentionBadge.drain()
                }
            }
        } else {
            UIApplication.shared.applicationIconBadgeNumber = total
        }
    }
}
