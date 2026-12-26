import AudioToolbox
import UserNotifications

// Limit the effect of an unresponsive credential store on alert delivery.
private final class OTPAlertCompletion: @unchecked Sendable {
    private let lock = NSLock()
    private var action: (() -> Void)?
    init(_ action: @escaping () -> Void) { self.action = action }
    func send() {
        lock.lock()
        let callback = action
        action = nil
        lock.unlock()
        callback?()
    }
}

/// Replaces the Relay's placeholder ("iTamas／New text messages") for end-to-end encrypted SMS (issue #24) with
/// the decrypted sender and text, using the key the app keeps in the shared keychain group. Other
/// pushes pass through unchanged, except scoped missed-call alerts which replace
/// stale ringing/local notifications. Decryption remains synchronous.
final class NotificationService: UNNotificationServiceExtension {
    override func didReceive(_ request: UNNotificationRequest,
                             withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            contentHandler(request.content)
            return
        }
        if content.userInfo["event"] as? String == "call_owner",
           content.userInfo["notification_status"] as? String == "missed",
           let agent = content.userInfo["agent_id"] as? String, !agent.isEmpty,
           let call = content.userInfo["call_id"] as? String, !call.isEmpty {
            // Also reconcile when the host is suspended: a late APNs alert
            // replaces the local fallback and the ringing mirror, never SMS.
            let info = content.userInfo
            UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
                let stale = delivered.filter {
                    let old = $0.request.content.userInfo
                    guard ["AIRSIM_INCOMING_CALL", "AIRSIM_INCOMING_CALL_MIRROR", "AIRSIM_MISSED_CALL"]
                        .contains($0.request.content.categoryIdentifier),
                        old["agent_id"] as? String == agent, old["call_id"] as? String == call else { return false }
                    if let a = info["generation"] as? NSNumber, let b = old["generation"] as? NSNumber, a != b { return false }
                    if let a = info["call_uuid"] as? String, let b = old["call_uuid"] as? String, a != b { return false }
                    return true
                }.map { $0.request.identifier }
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: stale)
                contentHandler(content)
            }
            return
        }
        let outcome = E2ESMSPush.open(request.content.userInfo, store: KeychainE2EKeyStore.shared)
        var pendingOTP: OTPBridge.Entry?
        if #available(iOS 18, *), request.content.userInfo["event"] as? String == "incoming_sms" {
            let info = request.content.userInfo
            let delivery = (info["delivery_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let agent = (info["agent_id"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let raw = info["timestamp"] as? String ?? ""
            let parser = ISO8601DateFormatter()
            parser.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            let date = parser.date(from: raw) ?? ISO8601DateFormatter().date(from: raw)
            var payload: (String, String, String?)?
            switch outcome {
            case .decrypted(let sms) where !sms.truncated: payload = (sms.sender, sms.content, nil)
            case .plaintext where info["content_truncated"] as? Bool != true:
                if let sender = info["sender"] as? String, let body = info["content"] as? String {
                    payload = (sender, body, info["code"] as? String)
                }
            default: break
            }
            if let date, let payload, !delivery.isEmpty {
                let prefix = agent.isEmpty ? "" : "source:\(agent.utf8.count):\(agent)\u{0}"
                if let entry = OTPBridge.entry(id: prefix + "delivery:" + delivery, sender: payload.0,
                      body: payload.1, hint: payload.2, date: date) {
                    pendingOTP = entry
                }
            }
        }
        var detectedSpam = false
        if let notification = E2ESMSPush.notification(for: outcome) {
            content.title = notification.title
            // Decrypted message content belongs to the sender; localize only app-generated copy.
            if case .decrypted = outcome {
                content.subtitle = ""
                content.body = notification.body
                let senderForSpam = (notification.threadIdentifier?.hasPrefix("airsim-sms-") == true)
                    ? String(notification.threadIdentifier!.dropFirst("airsim-sms-".count))
                    : notification.title
                detectedSpam = SMSNotificationReadBridge.isSpamPayload(
                    content: notification.body,
                    sender: senderForSpam
                )
            } else {
                if let subtitle = notification.subtitle { content.subtitle = PresentationLocalizer.t(subtitle) }
                content.body = PresentationLocalizer.t(notification.body)
            }
            if let thread = notification.threadIdentifier { content.threadIdentifier = thread }
        }
        if request.content.userInfo["event"] as? String == "incoming_sms" {
            content.categoryIdentifier = "itamas.incoming_sms"
            if detectedSpam {
                // Spam SMS: no alert sound, no vibration, no home-screen badge increment.
                content.sound = nil
                content.badge = nil
                content.interruptionLevel = .passive
            } else {
                let alertMode = IPhoneSMSNotificationSound.selectedMode
                content.sound = IPhoneSMSNotificationSound.selectedSound
                content.interruptionLevel = alertMode == .silent ? .passive : .active
                if alertMode == .vibrateOnly {
                    AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
                }
            }
        }
        if let pendingOTP {
            let delivery = OTPAlertCompletion { contentHandler(content) }
            DispatchQueue.global().asyncAfter(deadline: .now() + .milliseconds(350)) { delivery.send() }
            OTPBridge.publish([pendingOTP]) { delivery.send() }
        } else {
            contentHandler(content)
        }
    }
}
