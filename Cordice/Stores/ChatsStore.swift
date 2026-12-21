import CordiceKit
import Foundation
import Observation

/// The chat list: `conversations.getConversations` + the last message of each, kept
/// current by live updates (Android `ChatRepository`).
///
/// The first load waits (up to 3 s) for the last-message previews, so the list shows up once,
/// complete and in its final order, instead of jumping as previews arrive.
@MainActor
@Observable
final class ChatsStore {
    /// Layer 18: bumps when a chat's important posts change live (one arrived, read elsewhere); the
    /// open chat's bell asks the server again. Server channels too (they have no summary here).
    private(set) var importantTicks: [Int64: Int] = [:]
    struct Typing: Equatable {
        var action: Cordice_V1_TypingAction
        var until: Date
    }

    private(set) var chats: [ChatSummary] = []
    private(set) var isLoading = false
    private(set) var loaded = false
    private(set) var error: String?
    /// conversation → user → what they are doing.
    private(set) var typing: [Int64: [Int64: Typing]] = [:]
    /// Server channel → when its newest message came (live; orders servers in the list).
    private(set) var channelActivity: [Int64: Date] = [:]

    private let connection: Connection
    private let users: UserDirectory
    @ObservationIgnored private var pendingChats: Set<Int64> = []

    init(connection: Connection, users: UserDirectory) {
        self.connection = connection
        self.users = users
    }

    /// Unread messages in chats that are not muted.
    var totalUnread: Int { chats.filter { !$0.isMuted }.reduce(0) { $0 + $1.unreadCount } }

    /// Tab badge: chats (not muted) with something unread.
    var unreadChatsCount: Int { chats.filter { !$0.isMuted && $0.unreadCount > 0 }.count }

    /// @mentions of me waiting in chats.
    var mentionTotal: Int { chats.reduce(0) { $0 + $1.mentionCount } }

    func chat(_ id: Int64) -> ChatSummary? {
        chats.first { $0.id == id }
    }

    /// «Избранное» (the DM with myself), once the list knows it.
    var saved: ChatSummary? { chats.first { $0.isSaved } }

    func reset() {
        chats = []
        loaded = false
        error = nil
        typing = [:]
        channelActivity = [:]
        pendingChats = []
    }

    // MARK: Loading

    func reload() async {
        guard !isLoading else { return }
        isLoading = true
        defer { isLoading = false }
        let client = connection.client
        var lastError: Error?
        // The first load after a (re)connect is retried (rate limit, a dropped socket).
        for attempt in 0..<4 {
            do {
                try await load(client: client)
                error = nil
                return
            } catch {
                lastError = error
                if Task.isCancelled { break }
                try? await Task.sleep(nanoseconds: UInt64(1_000_000_000) << UInt64(attempt))
            }
        }
        if let lastError { error = userMessage(for: lastError) }
    }

    private func load(client: RpcClient) async throws {
        let list = try await client.getConversations()
        for c in list.conversations where c.hasPeerUser { users.remember(c.peerUser) }
        var next = list.conversations.compactMap { ChatSummary($0, myUserID: connection.myUserID) }
        // Keep the previews we already have.
        for i in next.indices {
            if let old = chat(next[i].id), old.lastMessageID == next[i].lastMessageID {
                next[i].lastMessage = old.lastMessage
            }
        }
        let wanted = next.filter { $0.lastMessageID != nil && $0.lastMessage?.id != $0.lastMessageID }.map(\.id)
        let fetched = await previews(wanted, client: client, timeout: 3)
        for i in next.indices {
            if let message = fetched[next[i].id] { next[i].lastMessage = message }
        }
        users.ensure(next.compactMap { $0.kind == .dm ? nil : $0.lastMessage?.authorID })
        chats = sorted(next)
        loaded = true
        // Who is online among DM partners.
        users.loadPresence(next.compactMap { $0.isSaved ? nil : $0.peer?.id })
        // Previews that missed the deadline load in the background.
        let late = chats.filter { $0.lastMessageID != nil && $0.lastMessage == nil }.map(\.id)
        for id in late { refreshPreview(id) }
    }

    /// One-message history pages, all at once; whatever has not come after `timeout` is skipped.
    private func previews(_ ids: [Int64], client: RpcClient, timeout: Double) async -> [Int64: ChatMessage] {
        guard !ids.isEmpty else { return [:] }
        let (stream, continuation) = AsyncStream<(Int64, ChatMessage?)>.makeStream()
        for id in ids {
            Task {
                let page = try? await client.getHistory(conversationID: id, limit: 1)
                continuation.yield((id, page?.messages.last.flatMap { ChatMessage($0) }))
            }
        }
        let timer = Task {
            try? await Task.sleep(nanoseconds: UInt64(timeout * 1_000_000_000))
            continuation.finish()
        }
        var out: [Int64: ChatMessage] = [:]
        var received = 0
        for await (id, message) in stream {
            if let message { out[id] = message }
            received += 1
            if received == ids.count { break }
        }
        timer.cancel()
        continuation.finish()
        return out
    }

    private func sorted(_ list: [ChatSummary]) -> [ChatSummary] {
        list.sorted { $0.sortDate > $1.sortDate }
    }

    // MARK: Actions

    /// «Без звука» / «Включить звук» (account.setChatNotify, like Android: forever or off).
    func setMuted(_ id: Int64, _ muted: Bool) async throws {
        try await connection.client.setChatNotify(conversationID: id, level: .all, mutedUntilMs: muted ? Int64.max / 2 : 0)
        guard let i = index(id) else { return }
        chats[i].mutedUntil = muted ? Date(ms: Int64.max / 2) : nil
    }

    // MARK: Pins and archive (layer 25, dialogs.*)

    /// Pinned chats outside / inside the archive, in my order.
    func pinned(archived: Bool) -> [ChatSummary] {
        chats.filter { $0.isPinned && $0.archived == archived }.sorted { ($0.pinnedPosition ?? 0) < ($1.pinnedPosition ?? 0) }
    }

    /// Pin or unpin; a new pin goes first. Shown at once, rolled back if the server says no.
    func setPinned(_ id: Int64, _ pinned: Bool) async throws {
        guard let i = index(id) else { return }
        let before = chats
        let archived = chats[i].archived
        if pinned {
            for j in chats.indices where chats[j].isPinned && chats[j].archived == archived {
                chats[j].pinnedPosition = (chats[j].pinnedPosition ?? 0) + 1
            }
            chats[i].pinnedPosition = 0
        } else {
            chats[i].pinnedPosition = nil
        }
        do {
            try await connection.client.setDialogPinned(conversationID: id, pinned: pinned)
        } catch {
            chats = before
            throw error
        }
    }

    /// The new order of pinned chats (drag in the list).
    func reorderPinned(_ ids: [Int64], archived: Bool) async throws {
        let before = chats
        for (pos, id) in ids.enumerated() {
            if let i = index(id) { chats[i].pinnedPosition = pos }
        }
        do {
            try await connection.client.reorderPinnedDialogs(ids, archived: archived)
        } catch {
            chats = before
            throw error
        }
    }

    /// Into the archive or out of it (archiving unpins, like the server).
    func setArchived(_ ids: [Int64], _ archived: Bool) async throws {
        let before = chats
        for id in ids {
            guard let i = index(id) else { continue }
            chats[i].archived = archived
            if archived { chats[i].pinnedPosition = nil }
        }
        do {
            try await connection.client.setDialogsArchived(ids, archived: archived)
        } catch {
            chats = before
            throw error
        }
    }

    /// «Прочитано» from the list: up to the newest message.
    func markReadOnServer(_ id: Int64) async throws {
        guard let chat = chat(id), let last = chat.lastMessageID ?? chat.lastMessage?.id, last > 0 else { return }
        markRead(id, upTo: last)
        try await connection.client.readHistory(conversationID: id, maxID: last)
    }

    /// «Удалить чат»: clears the history (for me, or for both in a DM) and drops the row.
    func deleteChat(_ id: Int64, forEveryone: Bool) async throws {
        try await connection.client.clearHistory(conversationID: id, forEveryone: forEveryone)
        chats.removeAll { $0.id == id }
    }

    /// «Покинуть группу».
    func leave(_ id: Int64) async throws {
        try await connection.client.leaveGroup(conversationID: id)
        chats.removeAll { $0.id == id }
    }

    // MARK: Live updates

    func apply(_ update: Cordice_V1_Update, meta: UpdateMeta) {
        if case .readHistory(let u)? = update.kind {
            // Read here or on another device (server channels too): its notifications go.
            DeliveredNotifications.removeMessages(conversationID: u.conversationID, upTo: u.maxID)
        }
        // Server channels are not in the list (ServersStore keeps their counters); only their
        // activity time is kept to order servers among the chats.
        if let channelID = meta.channelID {
            if case .newMessage(let u)? = update.kind, let message = ChatMessage(u.message) {
                channelActivity[channelID] = max(channelActivity[channelID] ?? .distantPast, message.createdAt)
            }
            return
        }
        switch update.kind {
        case .newMessage(let u)?:
            guard let message = ChatMessage(u.message) else { return }
            // A reply inside a thread lives in the thread, not in the list preview.
            guard message.threadRootID == nil else { return }
            if let author = message.authorID { typing[message.conversationID]?[author] = nil }
            // Layer 25: a new message brings a chat that isn't muted out of the archive (the server does the same).
            if let i = index(message.conversationID), chats[i].archived, !chats[i].isMuted, !chats[i].quietLevel {
                chats[i].archived = false
            }
            receive(message)
        case .editMessage(let u)?:
            guard let message = ChatMessage(u.message), let i = index(message.conversationID),
                  chats[i].lastMessage?.id == message.id else { return }
            chats[i].lastMessage = message
        case .deleteMessage(let u)?:
            if let i = index(u.conversationID), chats[i].lastMessage?.id == u.messageID {
                chats[i].lastMessage = nil
                chats[i].lastMessageID = nil
                refreshPreview(u.conversationID)
            }
        case .readHistory(let u)?:
            guard let i = index(u.conversationID) else { return }
            chats[i].lastReadMessageID = max(chats[i].lastReadMessageID, u.maxID)
            if u.hasUnreadCount {
                chats[i].unreadCount = Int(u.unreadCount)
            } else if let last = chats[i].lastMessageID, last <= u.maxID {
                chats[i].unreadCount = 0
            }
            chats[i].mentionCount = u.hasMentionCount ? Int(u.mentionCount) : (chats[i].unreadCount == 0 ? 0 : chats[i].mentionCount)
            if u.hasImportantCount {
                chats[i].importantCount = Int(u.importantCount)
            } else if chats[i].unreadCount == 0 {
                chats[i].importantCount = 0
            }
            importantTicks[u.conversationID, default: 0] += 1
        case .importantPost(let u)?:
            if let i = index(u.conversationID) { chats[i].importantCount += 1 }
            importantTicks[u.conversationID, default: 0] += 1
        case .readOutbox(let u)?:
            if let i = index(u.conversationID) { chats[i].readOutboxMaxID = max(chats[i].readOutboxMaxID, u.maxID) }
        case .newConversation(let u)?:
            if u.hasConversation, let summary = ChatSummary(u.conversation, myUserID: connection.myUserID) {
                if u.conversation.hasPeerUser { users.remember(u.conversation.peerUser) }
                upsert(summary)
            } else {
                fetchChat(u.conversationID)
            }
        case .historyCleared(let u)?:
            chats.removeAll { $0.id == u.conversationID }
        case .userTyping(let u)?:
            setTyping(u)
        case .fileVariants(let u)?:
            // Layer 22: the list's previews draw the video's poster too.
            for i in chats.indices where chats[i].lastMessage?.carries(fileID: u.fileID) == true {
                chats[i].lastMessage?.apply(u)
            }
        default:
            break
        }
    }

    /// My own sent message (from the send result) or anyone's new message.
    func receive(_ message: ChatMessage) {
        guard let i = index(message.conversationID) else {
            fetchChat(message.conversationID)
            return
        }
        if let current = chats[i].lastMessageID, current > message.id, !message.isLocal { return }
        if chats[i].lastMessage?.id == message.id { return }
        chats[i].lastMessage = message
        if !message.isLocal { chats[i].lastMessageID = message.id }
        let mine = message.authorID == connection.myUserID
        if !mine && !message.isService { chats[i].unreadCount += 1 }
        if mine { chats[i].unreadCount = 0 }
        if let author = message.authorID, author != connection.myUserID { users.ensure([author]) }
        chats = sorted(chats)
    }

    /// Read locally (the chat is open and scrolled to the end); its notifications up to there go.
    func markRead(_ id: Int64, upTo maxID: Int64) {
        DeliveredNotifications.removeMessages(conversationID: id, upTo: maxID)
        guard let i = index(id) else { return }
        chats[i].lastReadMessageID = max(chats[i].lastReadMessageID, maxID)
        chats[i].unreadCount = 0
        chats[i].mentionCount = 0
        chats[i].importantCount = 0
    }

    /// «печатает…» in a DM, «Алина печатает…» / «2 человека печатают…» in a group.
    func typingText(for id: Int64, isGroup: Bool) -> String? {
        let now = Date()
        guard let entries = typing[id]?.filter({ $0.value.until > now }), let first = entries.first else { return nil }
        let verb = typingVerb(first.value.action)
        guard isGroup else { return verb }
        if entries.count > 1 {
            return "\(entries.count) \(RuFormat.plural(entries.count, "человек", "человека", "человек")) печатают…"
        }
        let name = users.name(first.key).split(separator: " ").first.map(String.init) ?? users.name(first.key)
        return "\(name) \(verb)"
    }

    private func setTyping(_ u: Cordice_V1_UpdateUserTyping) {
        guard u.userID != connection.myUserID else { return }
        if u.action == .cancel {
            typing[u.conversationID]?[u.userID] = nil
            return
        }
        let seconds = max(1, u.expiresInMs > 0 ? Double(u.expiresInMs) / 1000 : 6)
        let until = Date().addingTimeInterval(seconds)
        typing[u.conversationID, default: [:]][u.userID] = Typing(action: u.action, until: until)
        users.ensure([u.userID])
        let conversation = u.conversationID
        let user = u.userID
        Task {
            try? await Task.sleep(nanoseconds: UInt64((seconds + 0.1) * 1_000_000_000))
            if let entry = typing[conversation]?[user], entry.until <= Date() {
                typing[conversation]?[user] = nil
            }
        }
    }

    private func index(_ id: Int64) -> Int? {
        chats.firstIndex { $0.id == id }
    }

    private func upsert(_ summary: ChatSummary) {
        if let i = index(summary.id) {
            // Title, photo, peer, membership may have changed; keep the preview.
            var next = summary
            next.lastMessage = chats[i].lastMessage
            if let old = chats[i].lastMessageID, (next.lastMessageID ?? 0) < old { next.lastMessageID = old }
            chats[i] = next
            return
        }
        chats = sorted(chats + [summary])
        if let peer = summary.peer, !summary.isSaved { users.loadPresence([peer.id]) }
        refreshPreview(summary.id)
    }

    private func fetchChat(_ id: Int64) {
        guard !pendingChats.contains(id) else { return }
        pendingChats.insert(id)
        let client = connection.client
        Task {
            defer { pendingChats.remove(id) }
            guard let conversation = try? await client.getConversation(id) else { return }
            if conversation.hasPeerUser { users.remember(conversation.peerUser) }
            if let summary = ChatSummary(conversation, myUserID: connection.myUserID) { upsert(summary) }
        }
    }

    private func refreshPreview(_ id: Int64) {
        let client = connection.client
        Task {
            guard let page = try? await client.getHistory(conversationID: id, limit: 1),
                  let last = page.messages.last.flatMap({ ChatMessage($0) }),
                  let i = index(id) else { return }
            if let current = chats[i].lastMessage, current.id > last.id { return }
            chats[i].lastMessage = last
            chats[i].lastMessageID = last.id
            if let author = last.authorID, author != connection.myUserID { users.ensure([author]) }
            chats = sorted(chats)
        }
    }
}
