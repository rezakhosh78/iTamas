import UIKit
import UserNotifications
import UserNotificationsUI

/// Lightweight zero-chrome UNNotificationContentExtension for `itamas.incoming_sms`.
/// Leaves `UNNotificationExtensionDefaultContentHidden = false` and uses a transparent
/// minimal surface so iOS 26 renders the native Liquid Glass expanded notification and
/// Reply action natively, while immediately marking the SMS read and updating the Home
/// Screen badge the exact moment the user pulls down or long-presses the notification.
final class NotificationViewController: UIViewController, UNNotificationContentExtension {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.isOpaque = false
        view.backgroundColor = .clear
        view.clipsToBounds = true
        preferredContentSize = CGSize(width: 0, height: 0.01)
    }

    func didReceive(_ notification: UNNotification) {
        preferredContentSize = CGSize(width: 0, height: 0.01)
        let content = notification.request.content
        let info = content.userInfo
        let rawSender: String = {
            if let s = info["sender"] as? String, !s.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                return s
            }
            let thread = content.threadIdentifier
            if thread.hasPrefix("airsim-sms-") {
                return String(thread.dropFirst("airsim-sms-".count))
            }
            return content.title
        }()
        let deliveryID = info["delivery_id"] as? String
        let agentID = info["agent_id"] as? String
        let notifID = notification.request.identifier

        let updatedBadge = SMSNotificationReadBridge.recordExpandedNotification(
            sender: rawSender,
            deliveryID: deliveryID,
            agentID: agentID,
            notificationID: notifID
        )
        if let updatedBadge {
            if #available(iOS 16.0, *) {
                UNUserNotificationCenter.current().setBadgeCount(updatedBadge) { _ in }
            }
        }
        // Clear any older delivered notifications from the same sender (keep `notifID` itself
        // intact while the user is actively viewing/replying to this expanded sheet).
        let targetKey = SMSNotificationReadBridge.conversationKey(rawSender)
        guard !targetKey.isEmpty else { return }
        UNUserNotificationCenter.current().getDeliveredNotifications { delivered in
            let others = delivered.compactMap { item -> String? in
                guard item.request.identifier != notifID else { return nil }
                let itemContent = item.request.content
                guard itemContent.categoryIdentifier == "itamas.incoming_sms" else { return nil }
                let itemSender: String = {
                    if let s = itemContent.userInfo["sender"] as? String, !s.isEmpty { return s }
                    if itemContent.threadIdentifier.hasPrefix("airsim-sms-") {
                        return String(itemContent.threadIdentifier.dropFirst("airsim-sms-".count))
                    }
                    return itemContent.title
                }()
                guard SMSNotificationReadBridge.conversationKey(itemSender) == targetKey else { return nil }
                return item.request.identifier
            }
            if !others.isEmpty {
                UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: others)
            }
        }
    }
}
