import Foundation

/// The Cordice push payload (server: cordice-service notifications.rs, web: public/sw.js).
///
/// APNs carries a placeholder alert plus `p` = base64 of the JSON payload:
/// `t` — msg | call | missed | call_end | read, `c` — conversation id, `m` — message id, `g` — server id
/// (channel messages), `n` — sender name, `b` — text preview, `s` — silent, `e` — E2EE,
/// `u` — the author (messages) or the caller (calls), `k` — the chat kind, `ti` — the group /
/// channel title (none in a DM), `av` — the author's photo, `ca` — the group photo, `badge` — the
/// number for the app icon, `i` — call id, `v` — a video call. Ids are decimal strings (Snowflakes do
/// not fit a JSON double). An E2EE message carries `e: 1` and nothing about the sender or the text.
/// `call_end`: the call stopped ringing (answered elsewhere, declined, over) — take the ringing
/// notification down, show nothing. `read`: the chat was read on another device up to `m` — a
/// background push (`content-available`), the app takes that chat's notifications down and sets the
/// badge. The VoIP (PushKit) push carries the same `p` with `t: call`.
public struct PushPayload: Equatable, Sendable {
    public enum Kind: String, Sendable {
        case message = "msg"
        case call
        case missed
        case callEnd = "call_end"
        case read
    }

    /// `k`: what kind of chat the message is in.
    public enum ChatKind: String, Sendable {
        case dm
        case group
        case broadcast
        case serverChannel = "server_channel"
        case secret
    }

    public var kind: Kind
    public var conversationID: Int64?
    public var messageID: Int64?
    public var serverID: Int64?
    public var senderName: String?
    public var body: String?
    public var silent: Bool
    public var e2ee: Bool
    /// Calls: the caller, the call, video or not.
    public var callerID: Int64?
    public var callID: Int64?
    public var video: Bool
    /// Messages (not E2EE): the author, the chat kind and title, the photos.
    public var authorID: Int64?
    public var chatKind: ChatKind?
    public var chatTitle: String?
    public var avatarURL: URL?
    public var chatPhotoURL: URL?
    /// Unread messages in chats that are not muted (the app icon badge).
    public var badge: Int?

    /// From a notification's `userInfo`: the base64 `p` blob, or the same keys at the top level.
    public init?(userInfo: [AnyHashable: Any]) {
        if let p = userInfo["p"] as? String, let data = Data(base64Encoded: p),
           let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            self.init(json: object)
            return
        }
        var flat: [String: Any] = [:]
        for (key, value) in userInfo {
            if let key = key as? String { flat[key] = value }
        }
        self.init(json: flat)
    }

    public init?(json: [String: Any]) {
        guard let t = json["t"] as? String, let kind = Kind(rawValue: t) else { return nil }
        self.kind = kind
        conversationID = Self.id(json["c"])
        messageID = Self.id(json["m"])
        serverID = Self.id(json["g"])
        senderName = (json["n"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        body = (json["b"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        silent = Self.flag(json["s"])
        e2ee = Self.flag(json["e"])
        callerID = Self.id(json["u"])
        callID = Self.id(json["i"])
        video = Self.flag(json["v"])
        authorID = callerID
        chatKind = (json["k"] as? String).flatMap(ChatKind.init(rawValue:))
        chatTitle = (json["ti"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        avatarURL = Self.url(json["av"])
        chatPhotoURL = Self.url(json["ca"])
        badge = Self.id(json["badge"]).map { Int(clamping: max(0, $0)) }
    }

    /// A group, a channel or a server channel (shown under its title), not a DM.
    public var isGroup: Bool {
        switch chatKind {
        case .group?, .broadcast?, .serverChannel?: return chatTitle != nil
        case .dm?, .secret?: return false
        case nil: return chatTitle != nil
        }
    }

    /// «Ответить» from the notification sends plain text: never into an E2EE / secret chat.
    public var canReply: Bool {
        kind == .message && !e2ee && chatKind != .secret && conversationID != nil
    }

    /// `UNNotificationContent.relevanceScore`: DMs first, then groups, then channels.
    public var relevance: Double {
        switch chatKind {
        case .dm?, .secret?: return 1
        case .group?: return 0.6
        case .broadcast?, .serverChannel?: return 0.3
        case nil: return isGroup ? 0.6 : 1
        }
    }

    /// What the Notification Service Extension shows instead of the placeholder.
    public var title: String { senderName ?? "Cordice" }

    public var text: String {
        switch kind {
        case .call: return "Входящий звонок"
        case .missed: return "Пропущенный звонок"
        case .callEnd, .read: return ""
        case .message:
            if e2ee { return "Зашифрованное сообщение" }
            return body ?? "Новое сообщение"
        }
    }

    private static func id(_ value: Any?) -> Int64? {
        switch value {
        case let s as String: return Int64(s)
        case let n as NSNumber: return n.int64Value
        default: return nil
        }
    }

    /// `av` / `ca`: an absolute http(s) URL, anything else is ignored.
    private static func url(_ value: Any?) -> URL? {
        guard let s = value as? String, let url = URL(string: s),
              let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { return nil }
        return url
    }

    private static func flag(_ value: Any?) -> Bool {
        switch value {
        case let b as Bool: return b
        case let n as NSNumber: return n.intValue != 0
        case let s as String: return s == "1" || s == "true"
        default: return false
        }
    }
}
