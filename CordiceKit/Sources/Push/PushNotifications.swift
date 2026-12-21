import Foundation
import UserNotifications

/// Message notification categories (the app registers them at launch, the Notification Service
/// Extension puts one on each message): «Ответить» with a text field and «Прочитано», like Telegram.
/// E2EE / secret chats get «Прочитано» only — a reply from the notification would go out as plain text.
public enum PushCategory {
    public static let message = "message"
    public static let secretMessage = "message.secret"
    public static let replyAction = "reply"
    public static let readAction = "read"

    public static var all: Set<UNNotificationCategory> {
        // The text is sent by the app in the background; the phone is unlocked first.
        let reply = UNTextInputNotificationAction(
            identifier: replyAction,
            title: "Ответить",
            options: [.authenticationRequired],
            textInputButtonTitle: "Отправить",
            textInputPlaceholder: "Сообщение"
        )
        let read = UNNotificationAction(identifier: readAction, title: "Прочитано", options: [])
        return [
            UNNotificationCategory(identifier: message, actions: [reply, read], intentIdentifiers: [], options: []),
            UNNotificationCategory(identifier: secretMessage, actions: [read], intentIdentifiers: [], options: []),
        ]
    }
}

/// Taking delivered message notifications down: the chat was opened or read (here, on another
/// device — `t: read`, or `UpdateReadHistory` on the socket), or answered from a notification.
public enum DeliveredNotifications {
    /// Message notifications of the chat; with `maxID`, only those of messages up to it (one whose
    /// message id is unknown goes too). Calls and missed calls stay. `done` runs on any thread.
    public static func removeMessages(conversationID: Int64, upTo maxID: Int64? = nil, done: (() -> Void)? = nil) {
        let thread = String(conversationID)
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { list in
            let ids = list.filter { n in
                let content = n.request.content
                guard let p = PushPayload(userInfo: content.userInfo) else { return content.threadIdentifier == thread }
                guard p.kind == .message, p.conversationID == conversationID || content.threadIdentifier == thread else { return false }
                guard let maxID, let id = p.messageID else { return true }
                return id <= maxID
            }.map(\.request.identifier)
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
            done?()
        }
    }

    /// The app icon number (`badge` of a push, or the unread count the app knows).
    public static func setBadge(_ count: Int) {
        UNUserNotificationCenter.current().setBadgeCount(max(0, count)) { _ in }
    }
}
