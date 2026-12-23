import CordiceKit
import UIKit
import UserNotifications

/// What a message notification does without opening the app, like Telegram: «Ответить» (the text
/// goes out as an ordinary `messages.send`, then the chat is read up to that message), «Прочитано»
/// (`messages.readHistory`), and the silent «прочитано на другом устройстве» push (`t: read`).
/// The app may have been launched in the background just for this: the client connects on its own
/// (calls made before the handshake wait in its queue, each with its own timeout) and a background
/// task keeps the app running until the server answers.
extension AppModel {
    /// «Ответить» from a notification.
    func reply(toPush payload: PushPayload, text: String) async {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .signedIn, payload.canReply, let id = payload.conversationID, !body.isEmpty else { return }
        let activity = BackgroundActivity(name: "cordice.push.reply")
        defer { activity.end() }
        let client = connection.client
        await client.wake()
        do {
            let sent = try await client.send(conversationID: id, body: body, nonce: UUID().uuidString)
            if let message = ChatMessage(sent) { chats.receive(message) }
        } catch {
            Self.notifyNotSent(payload)
            return
        }
        await markRead(push: payload, client: client)
    }

    /// «Прочитано» from a notification.
    func markRead(push payload: PushPayload) async {
        guard phase == .signedIn, payload.conversationID != nil else { return }
        let activity = BackgroundActivity(name: "cordice.push.read")
        defer { activity.end() }
        await markRead(push: payload, client: connection.client)
    }

    /// `t: read` — the chat was read on another device: its notifications go, the badge follows.
    func applyRead(push payload: PushPayload, done: @escaping () -> Void) {
        if let badge = payload.badge { DeliveredNotifications.setBadge(badge) }
        guard let id = payload.conversationID else {
            done()
            return
        }
        DeliveredNotifications.removeMessages(conversationID: id, upTo: payload.messageID, done: done)
    }

    private func markRead(push payload: PushPayload, client: RpcClient) async {
        guard let id = payload.conversationID else { return }
        DeliveredNotifications.removeMessages(conversationID: id)
        guard let maxID = payload.messageID, maxID > 0 else { return }
        chats.markRead(id, upTo: maxID)
        if payload.serverID != nil { servers.markRead(channelID: id) }
        await client.wake()
        try? await client.readHistory(conversationID: id, maxID: maxID)
        // The server sends no `read` push to the device that read; the list knows the rest.
        if chats.loaded { DeliveredNotifications.setBadge(chats.totalUnread) }
    }

    /// The reply did not go out (no connection, the chat is gone): a notice in that chat's thread.
    private static func notifyNotSent(_ payload: PushPayload) {
        let content = UNMutableNotificationContent()
        content.title = payload.isGroup ? (payload.chatTitle ?? payload.title) : payload.title
        content.body = "Сообщение не отправлено — откройте чат и попробуйте ещё раз"
        content.sound = .default
        if let id = payload.conversationID {
            content.threadIdentifier = String(id)
            var info: [AnyHashable: Any] = ["t": "msg", "c": String(id)]
            if let server = payload.serverID { info["g"] = String(server) }
            content.userInfo = info
        }
        let request = UNNotificationRequest(identifier: "not-sent-\(UUID().uuidString)", content: content, trigger: nil)
        UNUserNotificationCenter.current().add(request) { _ in }
    }
}

/// `beginBackgroundTask` for the length of a notification action (ended at most once).
@MainActor
final class BackgroundActivity {
    private var id: UIBackgroundTaskIdentifier = .invalid

    init(name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            // The system calls this on the main thread right before it suspends the app.
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}
