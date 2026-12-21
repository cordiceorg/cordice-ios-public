import CordiceKit
import Foundation
import Observation

/// «Ко мне»: mentions of me, replies to me and reactions to my messages from every chat and
/// server — the server inbox (`messages.getInbox`), plus live mentions / replies until the next load.
/// The screen and the bell show groups and servers only (a DM is a chat of its own): see
/// `badge(isDirect:)` / `visible(isDirect:)`.
@MainActor
@Observable
final class ActivityStore {
    struct Item: Identifiable, Hashable {
        enum Kind: Hashable {
            case mention
            case reply
            case reaction
        }

        var id: String
        var kind: Kind
        var message: ChatMessage
        var conversationID: Int64
        var serverID: Int64?
        /// Who mentioned / answered / reacted.
        var fromUserID: Int64?
        /// The reaction (kind == .reaction).
        var emoji: String?
        /// «и ещё N» for reactions.
        var others: Int
        var date: Date
        /// New since I last looked (shown first, tinted).
        var fresh: Bool
    }

    private(set) var items: [Item] = []
    private(set) var isLoading = false
    private(set) var loaded = false
    private(set) var error: String?
    /// Unseen inbox items (the server's counter, plus live ones).
    private(set) var unreadCount = 0
    /// When the feed was last opened: fresh items older than this no longer count on the bell.
    private(set) var seenAt: Date = .distantPast

    private let connection: Connection
    private let users: UserDirectory

    init(connection: Connection, users: UserDirectory) {
        self.connection = connection
        self.users = users
    }

    var freshItems: [Item] { items.filter(\.fresh) }
    var olderItems: [Item] { items.filter { !$0.fresh } }

    /// Items from groups and servers only. `isDirect(conversationID)` says whether a chat is a DM.
    func visible(isDirect: (Int64) -> Bool) -> [Item] {
        items.filter { $0.serverID != nil || !isDirect($0.conversationID) }
    }

    /// The bell's number: unseen mentions, replies and reactions from groups and servers.
    func badge(isDirect: (Int64) -> Bool) -> Int {
        visible(isDirect: isDirect).filter { $0.fresh && $0.date > seenAt }.count
    }

    func reset() {
        items = []
        loaded = false
        error = nil
        unreadCount = 0
        seenAt = .distantPast
    }

    /// Every (re)connect: the counter and the list.
    func onAuthorized() {
        Task { await load() }
    }

    func load() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let inbox = try await connection.client.inbox(limit: 80)
            for u in inbox.users { users.remember(u) }
            var seen: Set<String> = []
            var next: [Item] = []
            for entry in inbox.items {
                guard let message = ChatMessage(entry.message) else { continue }
                let kind: Item.Kind
                switch entry.kind {
                case .reaction: kind = .reaction
                case .reply: kind = .reply
                default: kind = .mention
                }
                let emoji = entry.hasEmoji && !entry.emoji.isEmpty ? entry.emoji : (kind == .reaction ? "❤️" : nil)
                let id = Self.key(kind, message.conversationID, message.id, emoji)
                guard seen.insert(id).inserted else { continue }
                let from: Int64? = entry.fromUserID != 0 ? entry.fromUserID : message.authorID
                next.append(Item(
                    id: id, kind: kind, message: message, conversationID: message.conversationID,
                    serverID: entry.hasServerID ? entry.serverID : nil, fromUserID: from,
                    emoji: kind == .reaction ? emoji : nil, others: Int(entry.others),
                    date: entry.atMs > 0 ? Date(ms: entry.atMs) : message.createdAt, fresh: entry.unread
                ))
            }
            users.ensure(next.compactMap(\.fromUserID))
            items = next
            unreadCount = Int(inbox.unread)
            loaded = true
            error = nil
        } catch {
            self.error = userMessage(for: error)
        }
    }

    /// The feed was seen: the counter goes to zero (the «Новое» marks stay until the next load).
    func markRead() {
        seenAt = Date()
        guard unreadCount > 0 else { return }
        unreadCount = 0
        let client = connection.client
        Task { try? await client.markInboxRead() }
    }

    func apply(_ update: Cordice_V1_Update) {
        guard case .newMessage(let u)? = update.kind, case .regular(let m)? = u.message.kind,
              let me = connection.myUserID, m.hasAuthorID, m.authorID != me,
              let message = ChatMessage(u.message) else { return }
        let replyToMe = m.hasReplyTo && m.replyTo.hasAuthorID && m.replyTo.authorID == me
        let mention = Self.mentions(m.body, username: connection.myUsername)
        guard replyToMe || mention else { return }
        let kind: Item.Kind = replyToMe ? .reply : .mention
        let id = Self.key(kind, m.conversationID, m.id, nil)
        guard !items.contains(where: { $0.id == id }) else { return }
        users.ensure([m.authorID])
        items.insert(Item(
            id: id, kind: kind, message: message, conversationID: m.conversationID, serverID: nil,
            fromUserID: m.authorID, emoji: nil, others: 0, date: message.createdAt, fresh: true
        ), at: 0)
        if items.count > 200 { items.removeLast(items.count - 200) }
        unreadCount += 1
    }

    private static func key(_ kind: Item.Kind, _ conversationID: Int64, _ messageID: Int64, _ emoji: String?) -> String {
        "\(kind)-\(conversationID)-\(messageID)-\(emoji ?? "")"
    }

    /// «@name» as a whole word (not inside an e-mail or a longer handle), @everyone, @here, @все.
    static func mentions(_ body: String, username: String?) -> Bool {
        let text = body.lowercased()
        var handles = ["everyone", "here", "все"]
        if let username, !username.isEmpty { handles.append(username.lowercased()) }
        return handles.contains { handle in
            var searchRange = text.startIndex..<text.endIndex
            while let r = text.range(of: "@" + handle, range: searchRange) {
                let before = r.lowerBound == text.startIndex ? nil : text[text.index(before: r.lowerBound)]
                let after = r.upperBound == text.endIndex ? nil : text[r.upperBound]
                let wordChar = { (c: Character?) in c.map { $0.isLetter || $0.isNumber || $0 == "." || $0 == "_" } ?? false }
                if !wordChar(before) && !wordChar(after) { return true }
                searchRange = r.upperBound..<text.endIndex
            }
            return false
        }
    }
}
