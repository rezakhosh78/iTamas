import UIKit
import UserNotifications
import UserNotificationsUI

/// Keep the system notification body and Reply action. The extension adds
/// no material or custom tint and records expansion through the shared group.
final class NotificationViewController: UIViewController, UNNotificationContentExtension {
    override func viewDidLoad() {
        super.viewDidLoad()
        view.isOpaque = false
        view.backgroundColor = .clear
        preferredContentSize = CGSize(width: max(1, view.bounds.width), height: 1)
    }

    func didReceive(_ notification: UNNotification) {
        preferredContentSize = CGSize(width: max(1, view.bounds.width), height: 1)
        let content = notification.request.content
        guard content.categoryIdentifier == "itamas.incoming_sms" else { return }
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
                guard item.date <= notification.date,
                      (item.request.content.userInfo["agent_id"] as? String) == agentID,
                      item.request.identifier != notifID else { return nil }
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
