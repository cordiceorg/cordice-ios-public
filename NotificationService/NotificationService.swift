import CordiceKit
import Intents
import UIKit
import UserNotifications

/// The server sends a placeholder alert («Новое сообщение») with `mutable-content`
/// and the real payload in `p`, so APNs never sees message text in the clear for
/// the system UI. Here we turn it into «sender — text», group by chat, and drop the
/// sound for silent pushes.
///
/// Messages are shown like Telegram's: a communication notification (the sender's photo and name,
/// the group title and photo — `INSendMessageIntent`, needs the
/// `com.apple.developer.usernotifications.communication` entitlement of the app), «Ответить» /
/// «Прочитано» (category `message`, see `PushCategory`), one thread per chat, the badge from the
/// payload. Without the entitlement it falls back to «group title / sender / text». E2EE messages
/// carry nothing to show: «Зашифрованное сообщение», no name.
///
/// `call_end` (the call stopped ringing: answered on another device, declined, over) takes the
/// ringing «Входящий звонок» of that chat down and shows nothing itself. It shares the APNs
/// collapse id `c<chat>` with the ringing push, so it also replaces it. (Without the
/// `com.apple.developer.usernotifications.filtering` entitlement an extension cannot drop a push;
/// an empty title and body is not presented.) `read` is a background push and never comes here;
/// if one does, it is emptied the same way.
final class NotificationService: UNNotificationServiceExtension {
    private let lock = NSLock()
    private var contentHandler: ((UNNotificationContent) -> Void)?
    private var bestAttempt: UNMutableNotificationContent?

    override func didReceive(_ request: UNNotificationRequest, withContentHandler contentHandler: @escaping (UNNotificationContent) -> Void) {
        self.contentHandler = contentHandler
        guard let content = request.content.mutableCopy() as? UNMutableNotificationContent else {
            finish(request.content)
            return
        }
        bestAttempt = content
        guard let payload = PushPayload(userInfo: request.content.userInfo) else {
            finish(content)
            return
        }
        switch payload.kind {
        case .callEnd:
            Self.empty(content)
            if let id = payload.conversationID { content.threadIdentifier = String(id) }
            Self.removeRinging(conversationID: payload.conversationID) {
                self.finish(content)
            }
            return
        case .read:
            Self.empty(content)
            if let badge = payload.badge { content.badge = NSNumber(value: badge) }
            finish(content)
            return
        case .message, .call, .missed:
            break
        }
        content.title = payload.title
        content.body = payload.text
        if let id = payload.conversationID { content.threadIdentifier = String(id) }
        content.sound = payload.silent ? nil : .default
        content.interruptionLevel = payload.silent ? .passive : .active
        if let badge = payload.badge { content.badge = NSNumber(value: badge) }
        guard payload.kind == .message else {
            finish(content)
            return
        }
        content.categoryIdentifier = payload.canReply ? PushCategory.message : PushCategory.secretMessage
        content.relevanceScore = payload.relevance
        // The actions read the chat and the message from here (and from `p`).
        var info = content.userInfo
        if let id = payload.conversationID { info["c"] = String(id) }
        if let id = payload.messageID { info["m"] = String(id) }
        content.userInfo = info
        // E2EE: no sender to show.
        guard !payload.e2ee, let sender = payload.senderName, let conversationID = payload.conversationID else {
            finish(content)
            return
        }
        // What is shown if the communication notification does not work out (or time runs out).
        if payload.isGroup, let title = payload.chatTitle {
            content.title = title
            content.subtitle = sender
        }
        let plain = content.mutableCopy() as? UNMutableNotificationContent ?? content
        plain.title = sender
        plain.subtitle = ""
        Task {
            let shown = await Self.communication(plain, payload: payload, sender: sender, conversationID: conversationID)
            self.finish(shown ?? content)
        }
    }

    override func serviceExtensionTimeWillExpire() {
        lock.lock()
        let best = bestAttempt
        lock.unlock()
        if let best { finish(best) }
    }

    /// Hands the content to the system once (a late photo download and the expiry race).
    private func finish(_ content: UNNotificationContent) {
        lock.lock()
        let handler = contentHandler
        contentHandler = nil
        lock.unlock()
        handler?(content)
    }

    private static func empty(_ content: UNMutableNotificationContent) {
        content.title = ""
        content.subtitle = ""
        content.body = ""
        content.sound = nil
        content.badge = nil
    }

    // MARK: Communication notification

    /// The sender (name, photo `av`) and, in a group, its title and photo (`ca`) as an incoming
    /// `INSendMessageIntent`; nil when the system refuses it (no entitlement, Focus settings…).
    private static func communication(
        _ content: UNMutableNotificationContent, payload: PushPayload, sender: String, conversationID: Int64
    ) async -> UNNotificationContent? {
        async let avatar = image(payload.avatarURL)
        async let groupPhoto = image(payload.isGroup ? payload.chatPhotoURL : nil)
        let handleValue = payload.authorID.map(String.init) ?? sender
        let senderPhoto = await avatar
        let person = INPerson(
            personHandle: INPersonHandle(value: handleValue, type: .unknown),
            nameComponents: nil,
            displayName: sender,
            image: senderPhoto,
            contactIdentifier: nil,
            customIdentifier: payload.authorID.map(String.init),
            isMe: false,
            suggestionType: .none
        )
        let group = payload.isGroup ? payload.chatTitle : nil
        var recipients: [INPerson]?
        if group != nil {
            // A group needs more than one recipient to be shown as one.
            let me = INPerson(
                personHandle: INPersonHandle(value: "me", type: .unknown),
                nameComponents: nil,
                displayName: nil,
                image: nil,
                contactIdentifier: nil,
                customIdentifier: nil,
                isMe: true,
                suggestionType: .none
            )
            recipients = [me, person]
        }
        let intent = INSendMessageIntent(
            recipients: recipients,
            outgoingMessageType: .outgoingMessageText,
            content: payload.body,
            speakableGroupName: group.map { INSpeakableString(spokenPhrase: $0) },
            conversationIdentifier: String(conversationID),
            serviceName: nil,
            sender: person,
            attachments: nil
        )
        if group != nil, let photo = await groupPhoto {
            intent.setImage(photo, forParameterNamed: \.speakableGroupName)
        }
        let interaction = INInteraction(intent: intent, response: nil)
        interaction.direction = .incoming
        try? await interaction.donate()
        return try? content.updating(from: intent)
    }

    /// A photo for the notification: up to 3 s, an image or nothing.
    private static func image(_ url: URL?) async -> INImage? {
        guard let url else { return nil }
        guard let loaded = try? await photoSession.data(from: url),
              (loaded.1 as? HTTPURLResponse)?.statusCode == 200,
              UIImage(data: loaded.0) != nil else { return nil }
        return INImage(imageData: loaded.0)
    }

    private static let photoSession: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 3
        config.timeoutIntervalForResource = 3
        config.waitsForConnectivity = false
        return URLSession(configuration: config)
    }()

    // MARK: Calls

    /// Delivered «Входящий звонок» notifications of that chat (all chats when unknown).
    static func removeRinging(conversationID: Int64?, done: @escaping () -> Void) {
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { list in
            let ids = list.filter { n in
                guard let p = PushPayload(userInfo: n.request.content.userInfo), p.kind == .call else { return false }
                return conversationID == nil || p.conversationID == conversationID
            }.map(\.request.identifier)
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
            done()
        }
    }
}
