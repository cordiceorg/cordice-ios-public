import CordiceKit
import Foundation
import Observation

/// Where a chat screen points: a DM / group / broadcast, or a server text channel
/// (channels are conversations too: their id is the conversation id).
struct ChatRoute: Hashable {
    var conversationID: Int64
    var title: String
    var kind: ChatKind
    var serverID: Int64?

    var isChannel: Bool { kind == .channel }
    var isGroupLike: Bool { kind != .dm }
}

/// A file picked / recorded for sending (already copied into the app's temp folder).
struct ChatOutgoingFile: Hashable {
    var url: URL
    var contentType: String
    var kind: MediaKind
    var filename: String?
    var width = 0
    var height = 0
    var durationMs = 0
    var waveform: Data?
    /// Layer 22: a video «как медиа» still to be compressed (720p H.264, moov first) — done while
    /// sending, under the upload ring (`ChatMediaPrep.finish`).
    var compress = false
    /// Layer 22: the preview frame, JPEG ≤ 320 px, ≤ 64 KiB (`InputMedia.thumb`).
    var thumb: Data?
    /// Layer 22: written with the moov first (`InputMedia.supports_streaming`).
    var streamable = false

    var size: Int64 {
        Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
    }

    var label: String {
        switch kind {
        case .photo: return "Фото"
        case .video: return "Видео"
        case .voice: return "Голосовое сообщение"
        case .round: return "Видеосообщение"
        case .audio, .file: return filename.map { "Файл · \($0)" } ?? "Файл"
        }
    }
}

/// Layer 14: a custom emoji put into the draft from the picker (its fallback emoji is in the text).
struct DraftCustomEmoji: Hashable {
    var emoji: String
    var id: Int64
}

/// Deleted messages wait 5 s for «Отменить» before the server hears about it (Android parity).
struct ChatPendingDeletion: Equatable {
    let id = UUID()
    /// When the 5 s to undo began (the countdown ring counts from it).
    let started = Date()
    static let undoSeconds: Double = 5
    var messages: [ChatMessage]
    var forEveryone: Bool
}

/// One open conversation (or one thread of it, `threadRootID`): history, sending, media,
/// pins, polls, scheduling and live updates. Port of Android `ChatRepository` + `ChatScreen` state.
@MainActor
@Observable
final class ChatStore {
    struct ChannelTyping: Equatable {
        var action: Cordice_V1_TypingAction
        var until: Date
    }

    let route: ChatRoute
    /// Set: this store is the thread under that message (`ThreadView`).
    let threadRootID: Int64?

    private(set) var messages: [ChatMessage] = []
    private(set) var isLoading = false
    private(set) var loadedOnce = false
    private(set) var isLoadingOlder = false
    private(set) var reachedStart = false
    private(set) var error: String?
    /// Highest message id the other side has read («прочитано»).
    private(set) var readOutboxMaxID: Int64 = 0
    /// Pinned messages, newest first (main chat only).
    private(set) var pins: [ChatMessage] = []
    private(set) var scheduledCount = 0
    /// The thread's root message (thread mode).
    private(set) var threadRoot: ChatMessage?
    /// Server channels: who is typing (the chat list ignores channel updates).
    private(set) var channelTyping: [Int64: ChannelTyping] = [:]
    private(set) var pendingDeletion: ChatPendingDeletion?

    var draft = ""
    /// Layer 14: custom emoji inserted into the draft, in order (found again in the text on send).
    @ObservationIgnored var draftEmoji: [DraftCustomEmoji] = []
    var replyTo: ChatMessage?
    var editing: ChatMessage?
    /// Layer 19: one reply to several messages — the whole set in chat order; it counts while its
    /// first one is `replyTo`.
    var multiReply: [ChatMessage] = []
    /// The other quotes of the reply being written (besides `replyTo`).
    var replyMore: [ChatMessage] {
        guard let first = multiReply.first, multiReply.count > 1, first.id == replyTo?.id else { return [] }
        return Array(multiReply.dropFirst())
    }

    private let connection: Connection
    private let users: UserDirectory
    private let chats: ChatsStore
    private let servers: ServersStore
    @ObservationIgnored private var lastReadSent: Int64 = 0
    @ObservationIgnored private var lastTypingSent = Date.distantPast
    @ObservationIgnored private var localSeq: Int64 = 0
    @ObservationIgnored private var outgoing: [String: ChatOutgoingFile] = [:]

    /// The reaction bar of the long-press menu (board «Меню сообщения»); the rest is in the picker.
    static let quickReactions = ["👍", "❤️", "🔥", "😂", "😮", "😢", "🎲"]

    /// Unread incoming messages when the chat opened («Новые сообщения» goes above the oldest).
    @ObservationIgnored private let unreadAtOpen: Int
    /// The line «Новые сообщения» sits above this message (set once after the first page).
    private(set) var newLineMessageID: Int64?
    /// «@»: mentions of me that were unread when the chat opened, still to jump through.
    private(set) var mentionsLeft = 0
    /// Layer 18: unread important posts of a muted chat (the bell), and the ones not visited yet.
    private(set) var importantLeft = 0
    @ObservationIgnored private var importantIDs: [Int64]?
    @ObservationIgnored private var mentionIDs: [Int64]?
    /// People to @mention here: the group's members or the server's (first 200); empty in a DM.
    private(set) var mentionables: [UserInfo] = []
    /// «@everyone · Уведомить всех · N» (groups and channels), nil in a DM.
    private(set) var everyoneCount: Int?

    init(route: ChatRoute, threadRootID: Int64? = nil, connection: Connection, users: UserDirectory, chats: ChatsStore, servers: ServersStore) {
        self.route = route
        self.threadRootID = threadRootID
        self.connection = connection
        self.users = users
        self.chats = chats
        self.servers = servers
        let summary = chats.chat(route.conversationID)
        if let summary {
            readOutboxMaxID = summary.readOutboxMaxID
            lastReadSent = summary.lastReadMessageID
        }
        if threadRootID != nil {
            unreadAtOpen = 0
        } else if route.isChannel {
            unreadAtOpen = 0
            mentionsLeft = servers.channel(route.conversationID)?.channel.mentionCount ?? 0
        } else {
            unreadAtOpen = summary?.unreadCount ?? 0
            mentionsLeft = summary?.mentionCount ?? 0
            importantLeft = summary?.importantApplies == true ? (summary?.importantCount ?? 0) : 0
        }
    }

    var myUserID: Int64? { connection.myUserID }
    /// An end-to-end encrypted chat: the server sees only ciphertext (personal chats and small groups).
    var isE2ee: Bool { !route.isChannel && chats.chat(route.conversationID)?.e2ee == true }
    var isThread: Bool { threadRootID != nil }
    var summary: ChatSummary? { chats.chat(route.conversationID) }

    func isMine(_ m: ChatMessage) -> Bool {
        m.authorID != nil && m.authorID == connection.myUserID
    }

    /// Messages on screen (minus those waiting for «Отменить»).
    var visibleMessages: [ChatMessage] {
        guard let pending = pendingDeletion else { return messages }
        let gone = Set(pending.messages.map(\.id))
        return messages.filter { !gone.contains($0.id) }
    }

    func isRead(_ m: ChatMessage) -> Bool {
        isMine(m) && !m.isLocal && readOutboxMaxID >= m.id
    }

    /// «Алина печатает…» in a server channel.
    var channelTypingText: String? {
        let now = Date()
        let live = channelTyping.filter { $0.value.until > now }
        guard let first = live.first else { return nil }
        if live.count > 1 { return "\(live.count) \(RuFormat.plural(live.count, "человек", "человека", "человек")) \(typingVerb(first.value.action))" }
        return "\(users.name(first.key)) \(typingVerb(first.value.action))"
    }

    // MARK: Loading

    func loadInitial() async {
        guard !isLoading, !loadedOnce || messages.allSatisfy(\.isLocal) else { return }
        isLoading = true
        defer { isLoading = false }
        let client = connection.client
        do {
            let page = try await client.getHistory(conversationID: route.conversationID, threadRootID: threadRootID, limit: 50)
            if isE2ee, let e = connection.e2ee { await e.openAll(page.messages) }
            let loaded = page.messages.compactMap { ChatMessage($0) }.filter(belongsHere)
            // Keep messages that arrived live (or were sent) while the page was loading.
            let known = Set(loaded.map(\.id))
            messages = loaded.sorted { $0.id < $1.id } + messages.filter { !known.contains($0.id) }
            reachedStart = page.messages.count < 50
            error = nil
            let first = !loadedOnce
            loadedOnce = true
            users.ensure(people(loaded))
            if first { placeNewLine() }
        } catch {
            self.error = userMessage(for: error)
        }
        if let threadRootID { await loadThreadRoot(threadRootID) }
        if !route.isChannel { await loadMembers() } else { await loadServerMembers() }
        if !isThread {
            await loadPins()
            await refreshScheduledCount()
        }
    }

    func loadOlder() async {
        guard !isLoadingOlder, !reachedStart, loadedOnce, let oldest = messages.first(where: { !$0.isLocal }) else { return }
        isLoadingOlder = true
        defer { isLoadingOlder = false }
        do {
            let page = try await connection.client.getHistory(conversationID: route.conversationID, before: oldest.id, threadRootID: threadRootID, limit: 50)
            if isE2ee, let e = connection.e2ee { await e.openAll(page.messages) }
            let known = Set(messages.map(\.id))
            let older = page.messages.compactMap { ChatMessage($0) }.filter { belongsHere($0) && !known.contains($0.id) }.sorted { $0.id < $1.id }
            messages = older + messages
            reachedStart = page.messages.count < 50
            users.ensure(people(older))
        } catch {
            self.error = userMessage(for: error)
        }
    }

    /// Loads older pages until `id` is in the list (search hits, reply quotes, pins).
    func ensureLoaded(_ id: Int64) async -> Bool {
        var tries = 0
        while !messages.contains(where: { $0.id == id }) && !reachedStart && tries < 15 {
            tries += 1
            await loadOlder()
            if error != nil { break }
        }
        return messages.contains { $0.id == id }
    }

    private func loadThreadRoot(_ rootID: Int64) async {
        if let page = try? await connection.client.getHistory(conversationID: route.conversationID, around: rootID, limit: 5),
           let root = page.messages.compactMap({ ChatMessage($0) }).first(where: { $0.id == rootID }) {
            threadRoot = root
            users.ensure(people([root]))
        }
    }

    /// Group members come with the conversation (≤ 200): no per-author lookups needed.
    private func loadMembers() async {
        guard let conversation = try? await connection.client.getConversation(route.conversationID) else { return }
        if conversation.hasPeerUser { users.remember(conversation.peerUser) }
        for member in conversation.members where member.hasUser { users.remember(member.user) }
        if route.kind != .dm && route.kind != .secret {
            let me = connection.myUserID
            mentionables = conversation.members.filter { $0.hasUser && $0.user.id != me }.map { UserInfo($0.user) }
            everyoneCount = Int(conversation.memberCount)
        }
        if conversation.membership.hasReadOutboxMaxID {
            readOutboxMaxID = max(readOutboxMaxID, conversation.membership.readOutboxMaxID)
        }
        lastReadSent = max(lastReadSent, conversation.membership.lastReadMessageID)
        if conversation.hasPeerUser { users.loadPresence([conversation.peerUser.id]) }
    }

    /// Server channels: the first 200 members to @mention.
    private func loadServerMembers() async {
        guard let serverID = route.serverID ?? servers.channel(route.conversationID)?.server.id else { return }
        everyoneCount = servers.server(serverID)?.memberCount
        guard let list = try? await connection.client.members(serverID: serverID) else { return }
        let me = connection.myUserID
        for m in list.members where m.hasUser { users.remember(m.user) }
        mentionables = list.members.filter { $0.hasUser && $0.user.id != me }.map { UserInfo($0.user) }
    }

    /// «Новые сообщения»: above the oldest incoming message that was unread when the chat opened.
    private func placeNewLine() {
        guard unreadAtOpen > 0 else { return }
        let incoming = messages.reversed().filter { !isMine($0) && !$0.isService && !$0.isLocal }
        if incoming.indices.contains(unreadAtOpen - 1) {
            newLineMessageID = incoming[unreadAtOpen - 1].id
        } else if let oldest = incoming.last, reachedStart {
            newLineMessageID = oldest.id
        }
    }

    /// The next unread mention of me (oldest first), or nil when there are none left.
    func nextMention() async -> Int64? {
        guard mentionsLeft > 0 else { return nil }
        var ids: [Int64]
        if let known = mentionIDs {
            ids = known
        } else {
            let result = try? await connection.client.searchMessages(
                conversationID: route.conversationID, hasMention: true, limit: UInt32(max(1, min(50, mentionsLeft)))
            )
            ids = (result?.messages.compactMap(\.idValue) ?? []).filter { $0 > 0 }.sorted()
        }
        guard let first = ids.first else {
            mentionsLeft = 0
            mentionIDs = []
            return nil
        }
        ids.removeFirst()
        mentionIDs = ids
        mentionsLeft = ids.count
        return first
    }

    /// Server channels: whether every post is heard there (my overrides), set by `loadImportant`.
    private(set) var channelQuiet = false

    /// Layer 18: a rule makes sense here (a muted or quiet chat or channel, not end-to-end, not a thread).
    var importantApplies: Bool {
        if isThread { return false }
        return route.isChannel ? channelQuiet : summary?.importantApplies == true
    }

    /// Channels: works out `channelQuiet` and the bell's posts (no counter for them in the list).
    func loadImportant() async {
        guard route.isChannel, !isThread,
              let serverID = route.serverID ?? servers.channel(route.conversationID)?.server.id,
              let list = try? await connection.client.notifyOverrides() else { return }
        let now = SrvFormat.nowMs
        let own = list.first { $0.scope == "channel" && $0.scopeID == route.conversationID }
        let srv = list.first { $0.scope == "server" && $0.scopeID == serverID }
        let muted = [own, srv].compactMap { $0 }.contains { $0.hasMutedUntilMs && $0.mutedUntilMs > now }
        let level = [own?.level, srv?.level].compactMap { $0 }.first { $0 != .unspecified }
        channelQuiet = muted || level != .all
        await refreshImportant()
    }

    /// A change arrived live: ask the server for the unread ones again.
    func refreshImportant() async {
        guard importantApplies, let ids = try? await connection.client.importantIDs(conversationID: route.conversationID) else { return }
        importantIDs = ids
        importantLeft = ids.count
    }

    /// The next unread important post (oldest first), or nil when there are none left.
    func nextImportant() async -> Int64? {
        guard importantLeft > 0 else { return nil }
        var ids: [Int64]
        if let known = importantIDs {
            ids = known
        } else {
            ids = (try? await connection.client.importantIDs(conversationID: route.conversationID)) ?? []
        }
        guard let first = ids.first else {
            importantLeft = 0
            importantIDs = []
            return nil
        }
        ids.removeFirst()
        importantIDs = ids
        importantLeft = ids.count
        return first
    }

    func loadPins() async {
        guard !isThread, let list = try? await connection.client.pinned(conversationID: route.conversationID) else { return }
        pins = list.compactMap { ChatMessage($0) }.sorted { $0.id > $1.id }
        users.ensure(people(pins))
    }

    func refreshScheduledCount() async {
        guard !isThread, !route.isChannel else { return }
        if let list = try? await connection.client.scheduled(conversationID: route.conversationID) {
            scheduledCount = list.count
        }
    }

    private func people(_ list: [ChatMessage]) -> [Int64] {
        list.flatMap { [$0.authorID, $0.forwardFromUserID, $0.reply?.authorID, $0.viaBotID].compactMap { $0 } }
            .filter { $0 != connection.myUserID }
    }

    /// Main chat: no thread replies; thread: only its replies.
    private func belongsHere(_ m: ChatMessage) -> Bool {
        if let threadRootID { return m.threadRootID == threadRootID }
        return m.threadRootID == nil
    }

    // MARK: Sending text

    /// The composer's «send»: a new message, or saves the edit.
    func submit(silent: Bool = false) {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        if let editing {
            self.editing = nil
            draft = ""
            if !text.isEmpty && text != editing.text { Task { await edit(editing, to: text) } }
            return
        }
        guard !text.isEmpty else { return }
        let emoji = CustomEmojiRange.locate(draftEmoji.map { (emoji: $0.emoji, id: $0.id) }, in: text)
        draft = ""
        draftEmoji = []
        let reply = replyTo
        replyTo = nil
        send(text: text, reply: reply, silent: silent, customEmoji: emoji)
    }

    /// Layer 14: a custom emoji from the picker — its fallback emoji goes into the text, the picture
    /// replaces it once sent (`content_json.custom_emoji`).
    func insertCustomEmoji(_ sticker: StickerItem) {
        guard !sticker.emoji.isEmpty else { return }
        draft += sticker.emoji
        draftEmoji.append(DraftCustomEmoji(emoji: sticker.emoji, id: sticker.id))
    }

    func send(text: String, reply: ChatMessage? = nil, silent: Bool = false, customEmoji: [CustomEmojiRange] = []) {
        let body = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !body.isEmpty else { return }
        // Layer 19: the other quotes go with the reply they belong to.
        let extra = multiReply.first?.id == reply?.id && multiReply.count > 1 ? Array(multiReply.dropFirst()) : []
        multiReply = []
        var local = makeLocal(text: body, reply: reply, extra: extra)
        local.silent = silent
        // Offsets were found in the trimmed text the caller passed; drop any that no longer fit.
        local.customEmoji = body == text ? customEmoji : CustomEmojiRange.locate(
            customEmoji.compactMap { r in r.range(in: text).map { (emoji: String(text[$0]), id: r.id) } }, in: body
        )
        messages.append(local)
        Task { await deliver(local) }
        sendTyping(.cancel)
    }

    func retry(_ message: ChatMessage) {
        guard message.delivery == .failed, let i = messages.firstIndex(where: { $0.id == message.id }) else { return }
        if let media = message.media, media.fileID == 0, let nonce = message.nonce, let file = outgoing[nonce] {
            messages[i].delivery = .sending
            messages[i].progress = 0
            upload(file, local: messages[i])
            return
        }
        messages[i].delivery = .sending
        let m = messages[i]
        Task { await deliver(m) }
    }

    private func makeLocal(text: String, reply: ChatMessage?, extra: [ChatMessage] = []) -> ChatMessage {
        localSeq += 1
        // Built through the wire type so the reply quote comes out exactly like a server one.
        var r = Cordice_V1_MessageRegular()
        r.id = -localSeq
        r.conversationID = route.conversationID
        if let me = connection.myUserID { r.authorID = me }
        if !text.isEmpty { r.body = text }
        r.createdAtMs = Date().chatEpochMs
        r.nonce = UUID().uuidString
        if let threadRootID { r.threadRootID = threadRootID }
        if let reply {
            if !reply.isLocal { r.replyToID = reply.id }
            var header = Cordice_V1_MessageReplyHeader()
            header.messageID = reply.id
            if let author = reply.authorID { header.authorID = author }
            header.text = String(reply.preview.prefix(100))
            r.replyTo = header
            r.extraReplies = extra.map { m in
                var h = Cordice_V1_MessageReplyHeader()
                h.messageID = m.id
                if let author = m.authorID { h.authorID = author }
                h.text = String(m.preview.prefix(100))
                return h
            }
            if let quote = reply.voiceQuote { r.contentJson = VoiceQuote.merge(quote, into: nil) ?? "" }
            if let photo = reply.photoQuote {
                r.contentJson = PhotoQuote.merge(photo, into: r.contentJson.isEmpty ? nil : r.contentJson) ?? ""
                r.replyTo.text = photo.label(count: max(1, reply.album.count))
            }
        }
        var wire = Cordice_V1_Message()
        wire.regular = r
        var local = ChatMessage(wire) ?? ChatMessage(
            id: -localSeq, conversationID: route.conversationID, authorID: connection.myUserID,
            text: text, createdAt: Date(), nonce: r.nonce
        )
        local.delivery = .sending
        return local
    }

    /// The same nonce on a retry lets the server reconcile the push with the answer. Also sends
    /// stickers and GIFs (layer 14: `InputMedia.sticker_id` / `.gif_id`, no upload).
    private func deliver(_ local: ChatMessage) async {
        if isE2ee {
            await deliverEncrypted(local)
            return
        }
        do {
            var media: Cordice_V1_InputMedia?
            if let sticker = local.sticker {
                var input = Cordice_V1_InputMedia()
                input.stickerID = sticker.id
                media = input
            } else if let gif = local.gif {
                var input = Cordice_V1_InputMedia()
                input.gifID = gif.id
                media = input
            }
            let result = try await connection.client.send(
                conversationID: route.conversationID, body: local.text.isEmpty ? nil : local.text,
                contentJSON: PhotoQuote.merge(local.reply?.photo, into: VoiceQuote.merge(local.reply?.voice, into: CustomEmojiRange.merge(local.customEmoji, into: nil))), media: media,
                nonce: local.nonce ?? UUID().uuidString,
                replyToID: local.replyToID, silent: local.silent, threadRootID: threadRootID,
                extraReplyIDs: local.replies.map(\.messageID)
            )
            guard var sent = ChatMessage(result) else { return }
            if sent.reply == nil { sent.reply = local.reply }
            confirm(local: local, with: sent)
        } catch {
            if let i = messages.firstIndex(where: { $0.id == local.id }) { messages[i].delivery = .failed }
        }
    }

    /// An encrypted chat: the text (and its reply) sealed on this device; the server gets ciphertext only. Nothing goes
    /// in the clear: no engine yet, or no keys — the message stays failed with the reason.
    private func deliverEncrypted(_ local: ChatMessage) async {
        do {
            guard let e = connection.e2ee else { throw E2eeNotStarted() }
            let conversationID = route.conversationID
            let sealed = try await e.encrypt(conversationID: conversationID, text: local.text, replyTo: local.replyToID.flatMap { $0 > 0 ? $0 : nil })
            let result = try await connection.client.sendEncrypted(
                conversationID: conversationID, ciphertext: sealed.ciphertext, epoch: sealed.epoch,
                frankingCommitment: sealed.commitment, nonce: local.nonce ?? UUID().uuidString, silent: local.silent
            )
            if case .regular(let r)? = result.kind {
                e.keepMine(conversationID: conversationID, message: r.id, payload: sealed.payload, atMs: r.createdAtMs, ciphertext: sealed.ciphertext)
            }
            guard var sent = ChatMessage(result) else { return }
            if sent.reply == nil { sent.reply = local.reply }
            confirm(local: local, with: sent)
            // The push may have brought it first, before this device kept the text: show the text.
            if let i = messages.firstIndex(where: { $0.id == sent.id }) {
                messages[i].text = sent.text
                messages[i].isEncrypted = false
            }
        } catch {
            if let i = messages.firstIndex(where: { $0.id == local.id }) { messages[i].delivery = .failed }
            self.error = (error as? LocalizedError)?.errorDescription ?? userMessage(for: error)
        }
    }

    /// Replaces the optimistic copy (or drops it if the push already brought the message). The
    /// pictures keep drawing from the local files (`sent` carries them) whichever copy stays, so a
    /// photo just sent never reloads or flashes.
    private func confirm(local: ChatMessage, with sent: ChatMessage) {
        if let j = messages.firstIndex(where: { $0.id == sent.id }) {
            if messages[j].media != nil, messages[j].media?.localFile == nil, let file = sent.media?.localFile {
                messages[j].media?.localFile = file
            }
            for k in messages[j].album.indices where k < sent.album.count && messages[j].album[k].localFile == nil {
                messages[j].album[k].localFile = sent.album[k].localFile
            }
            messages.removeAll { $0.id == local.id }
        } else if let i = messages.firstIndex(where: { $0.id == local.id }) {
            messages[i] = sent
        } else {
            insert(sent)
        }
        if !route.isChannel && !isThread { chats.receive(sent) }
    }

    // MARK: Stickers and GIFs (layer 14)

    /// Sends a sticker at once (with the reply being written, if any), shown optimistically.
    func sendSticker(_ sticker: StickerItem) {
        let reply = replyTo
        replyTo = nil
        var local = makeLocal(text: "", reply: reply)
        local.sticker = sticker
        local.attachment = ChatMessage.stickerLabel(sticker.emoji)
        messages.append(local)
        Task { await deliver(local) }
    }

    /// Sends a GIF from the picker (the server keeps its own copy of the clip).
    func sendGif(_ gif: GifItem) {
        let reply = replyTo
        replyTo = nil
        var local = makeLocal(text: "", reply: reply)
        local.gif = gif
        local.attachment = "GIF"
        messages.append(local)
        Task { await deliver(local) }
    }

    // MARK: Sending files

    /// A voice note that goes up while `file` is being recorded (`send(file:stream:)` takes it; cancel
    /// it when the recording is thrown away or trimmed).
    func streamUpload(file: URL, contentType: String, filename: String?) -> StreamingUpload {
        Uploader(client: connection.client).stream(conversationID: route.conversationID, file: file, contentType: contentType, filename: filename)
    }

    /// Shows the file at once with an upload ring, uploads it, then sends the message. `stream`: the
    /// file went up while it was recorded — only what is left is sent (or, if the stream is of no use,
    /// the whole file as usual).
    func send(file: ChatOutgoingFile, caption: String? = nil, reply: ChatMessage? = nil, stream: StreamingUpload? = nil) {
        var local = makeLocal(text: caption?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", reply: reply)
        local.media = MediaRef(
            kind: file.kind, fileID: 0, reference: Data(), contentType: file.contentType, size: file.size,
            width: file.width, height: file.height, durationMs: file.durationMs, waveform: file.waveform,
            filename: file.filename, localFile: file.url
        )
        local.attachment = file.label
        local.progress = 0
        if let nonce = local.nonce { outgoing[nonce] = file }
        messages.append(local)
        upload(file, local: local, stream: stream)
    }

    /// Layer 20: 2–10 photos and videos as one album — shown at once, uploaded, then sent.
    func sendAlbum(files: [ChatOutgoingFile], caption: String? = nil, reply: ChatMessage? = nil) {
        guard files.count > 1 else {
            if let f = files.first { send(file: f, caption: caption, reply: reply) }
            return
        }
        var local = makeLocal(text: caption?.trimmingCharacters(in: .whitespacesAndNewlines) ?? "", reply: reply)
        let refs = files.map { f in
            MediaRef(kind: f.kind, fileID: 0, reference: Data(), contentType: f.contentType, size: f.size,
                     width: f.width, height: f.height, durationMs: f.durationMs, waveform: nil, filename: f.filename, localFile: f.url)
        }
        local.media = refs.first
        local.album = refs
        local.attachment = "Альбом"
        local.progress = 0
        messages.append(local)
        let client = connection.client
        let conversationID = route.conversationID
        let nonce = local.nonce ?? UUID().uuidString
        Task {
            do {
                var inputs: [Cordice_V1_InputMedia] = []
                for (i, picked) in files.enumerated() {
                    // Layer 22: a video is compressed first (the first part of its share of the ring).
                    let prep = picked.compress ? ChatMediaPrep.compressShare : 0
                    let f = await ChatMediaPrep.finish(picked) { [weak self] share in
                        Task { @MainActor in self?.setProgress(nonce: nonce, (Double(i) + share * prep) / Double(files.count)) }
                    }
                    let meta = Uploader.Meta(width: f.width > 0 ? Int32(f.width) : nil, height: f.height > 0 ? Int32(f.height) : nil, durationMs: f.durationMs > 0 ? Int32(f.durationMs) : nil)
                    let id = try await Uploader(client: client).upload(conversationID: conversationID, file: f.url, contentType: f.contentType, filename: f.filename, meta: meta) { [weak self] share in
                        Task { @MainActor in self?.setProgress(nonce: nonce, (Double(i) + prep + share * (1 - prep)) / Double(files.count)) }
                    }
                    inputs.append(Self.input(id, f))
                }
                let result = try await client.sendAlbum(conversationID: conversationID, items: inputs, caption: local.text.isEmpty ? nil : local.text, nonce: nonce, replyToID: local.replyToID)
                guard var sent = ChatMessage(result) else { return }
                // Draw from the local copies until the server's are fetched.
                for i in sent.album.indices where i < refs.count { sent.album[i].localFile = refs[i].localFile }
                sent.media?.localFile = refs.first?.localFile
                if sent.reply == nil { sent.reply = local.reply }
                confirm(local: local, with: sent)
            } catch {
                if let i = messages.firstIndex(where: { $0.nonce == nonce && $0.isLocal }) {
                    messages[i].delivery = .failed
                    messages[i].progress = nil
                }
            }
        }
    }

    private static func input(_ fileID: Int64, _ width: Int, _ height: Int, _ durationMs: Int) -> Cordice_V1_InputMedia {
        var input = Cordice_V1_InputMedia()
        input.fileID = fileID
        if width > 0 { input.width = Int32(width) }
        if height > 0 { input.height = Int32(height) }
        if durationMs > 0 { input.durationMs = Int32(durationMs) }
        return input
    }

    /// An uploaded file with what this device knows about it (layer 22: its preview and that the
    /// moov is first — the server checks both).
    private static func input(_ fileID: Int64, _ file: ChatOutgoingFile) -> Cordice_V1_InputMedia {
        var input = input(fileID, file.width, file.height, file.durationMs)
        if let thumb = file.thumb { input.thumb = thumb }
        if file.streamable { input.supportsStreaming = true }
        return input
    }

    /// Layer 20: one item of an album being edited — a photo it has, or a new one.
    enum AlbumEditItem: Hashable, Identifiable {
        case kept(MediaRef)
        case added(ChatOutgoingFile)
        var id: String {
            switch self {
            case .kept(let r): return "k\(r.fileID)"
            case .added(let f): return "a\(f.url.path)"
            }
        }
    }

    /// Layer 20: the album of my message from now on, in order, with its caption. Throws on a refusal.
    func editAlbum(_ message: ChatMessage, items: [AlbumEditItem], caption: String) async throws {
        let client = connection.client
        let conversationID = route.conversationID
        var inputs: [Cordice_V1_InputMedia] = []
        for item in items {
            switch item {
            case .kept(let r):
                inputs.append(Self.input(r.fileID, r.width, r.height, r.durationMs))
            case .added(let f):
                let meta = Uploader.Meta(width: f.width > 0 ? Int32(f.width) : nil, height: f.height > 0 ? Int32(f.height) : nil, durationMs: nil)
                let id = try await Uploader(client: client).upload(conversationID: conversationID, file: f.url, contentType: f.contentType, filename: f.filename, meta: meta) { _ in }
                inputs.append(Self.input(id, f.width, f.height, 0))
            }
        }
        let result = try await client.editAlbum(conversationID: conversationID, messageID: message.id, items: inputs, caption: caption.trimmingCharacters(in: .whitespacesAndNewlines))
        if let edited = ChatMessage(result), let i = messages.firstIndex(where: { $0.id == edited.id }) {
            messages[i] = edited
        }
    }

    private func upload(_ picked: ChatOutgoingFile, local: ChatMessage, stream: StreamingUpload? = nil) {
        let client = connection.client
        let conversationID = route.conversationID
        let nonce = local.nonce ?? UUID().uuidString
        let threadRootID = threadRootID
        Task {
            try? await client.setTyping(conversationID: conversationID, action: .upload)
            // Layer 22: a video is compressed first (the first part of the ring); a retry reuses it.
            let prep = picked.compress ? ChatMediaPrep.compressShare : 0
            let file = await ChatMediaPrep.finish(picked) { [weak self] share in
                Task { @MainActor in self?.setProgress(nonce: nonce, share * prep) }
            }
            if outgoing[nonce] != nil { outgoing[nonce] = file }
            do {
                let meta = Uploader.Meta(
                    width: file.width > 0 ? Int32(file.width) : nil,
                    height: file.height > 0 ? Int32(file.height) : nil,
                    durationMs: file.durationMs > 0 ? Int32(file.durationMs) : nil
                )
                let progress: @Sendable (Double) -> Void = { [weak self] share in
                    Task { @MainActor in self?.setProgress(nonce: nonce, prep + share * (1 - prep)) }
                }
                var streamed: Int64?
                if let stream {
                    do {
                        streamed = try await stream.finish(progress: progress)
                    } catch let e as RpcError where e.code == 401 {
                        throw e
                    } catch {
                        streamed = nil // the whole file goes up as usual
                    }
                }
                let fileID: Int64
                if let streamed {
                    fileID = streamed
                } else {
                    fileID = try await Uploader(client: client).upload(
                        conversationID: conversationID, file: file.url, contentType: file.contentType,
                        filename: file.filename, meta: meta, progress: progress
                    )
                }
                var input = Self.input(fileID, file)
                if file.kind == .voice {
                    input.voice = true
                    if let waveform = file.waveform { input.waveform = waveform }
                }
                // Layer 13: a video message (the server takes it only for video/*, ≤ 60 s).
                if file.kind == .round { input.round = true }
                let result = try await client.send(
                    conversationID: conversationID, body: local.text.isEmpty ? nil : local.text, media: input,
                    nonce: nonce, replyToID: local.replyToID, threadRootID: threadRootID
                )
                guard var sent = ChatMessage(result) else { return }
                // Draw from the local copy until the server's is fetched.
                sent.media?.localFile = file.url
                if sent.reply == nil { sent.reply = local.reply }
                outgoing[nonce] = nil
                confirm(local: local, with: sent)
            } catch {
                if let i = messages.firstIndex(where: { $0.nonce == nonce && $0.isLocal }) {
                    messages[i].delivery = .failed
                    messages[i].progress = nil
                }
            }
        }
    }

    private func setProgress(nonce: String, _ share: Double) {
        guard let i = messages.firstIndex(where: { $0.nonce == nonce && $0.isLocal }) else { return }
        messages[i].progress = share
    }

    /// A poll (2–10 options).
    func sendPoll(question: String, options: [String], multiple: Bool, anonymous: Bool) async throws {
        let json = Poll.contentJSON(question: question, options: options, multiple: multiple, anonymous: anonymous)
        let result = try await connection.client.send(conversationID: route.conversationID, contentJSON: json, nonce: UUID().uuidString, threadRootID: threadRootID)
        if let m = ChatMessage(result), !messages.contains(where: { $0.id == m.id }) {
            insert(m)
            if !route.isChannel && !isThread { chats.receive(m) }
        }
    }

    /// A shared place from the attach sheet («Локация»), answering the composer's reply if any.
    func sendLocation(_ place: SharedLocation) async throws {
        let reply = replyTo
        let result = try await connection.client.send(
            conversationID: route.conversationID, contentJSON: place.contentJSON, nonce: UUID().uuidString,
            replyToID: reply.flatMap { $0.isLocal ? nil : $0.id }, threadRootID: threadRootID
        )
        if replyTo?.id == reply?.id { replyTo = nil }
        if let m = ChatMessage(result), !messages.contains(where: { $0.id == m.id }) {
            insert(m)
            if !route.isChannel && !isThread { chats.receive(m) }
        }
    }

    // MARK: Edit / delete

    private func edit(_ message: ChatMessage, to text: String) async {
        guard let i = messages.firstIndex(where: { $0.id == message.id }) else { return }
        let before = messages[i]
        messages[i].text = text
        messages[i].edited = true
        do {
            if isE2ee {
                guard let e = connection.e2ee else { throw E2eeNotStarted() }
                let conversationID = route.conversationID
                let sealed = try await e.encryptEdit(conversationID: conversationID, message: message.id, before: e.plainOf(conversationID, message.id), text: text)
                let result = try await connection.client.editEncrypted(
                    conversationID: conversationID, messageID: message.id, ciphertext: sealed.ciphertext, epoch: sealed.epoch,
                    frankingCommitment: sealed.commitment
                )
                let at = e.plainOf(conversationID, message.id)?.atMs ?? Int64(message.createdAt.timeIntervalSince1970 * 1000)
                e.keepMine(conversationID: conversationID, message: message.id, payload: sealed.payload, atMs: at, ciphertext: sealed.ciphertext)
                if let edited = ChatMessage(result) { replace(edited) }
                return
            }
            let result = try await connection.client.editMessage(conversationID: route.conversationID, messageID: message.id, body: text)
            if let edited = ChatMessage(result) { replace(edited) }
        } catch {
            if let j = messages.firstIndex(where: { $0.id == message.id }) { messages[j] = before }
            self.error = userMessage(for: error)
        }
    }

    func startEditing(_ message: ChatMessage) {
        replyTo = nil
        editing = message
        draft = message.text
        // An edit sends the text only: the pictures of the original stay where they were.
        draftEmoji = []
    }

    func startReply(_ message: ChatMessage) {
        if editing != nil { draft = "" }
        editing = nil
        replyTo = message
        multiReply = []
    }

    /// Layer 19: one reply to up to five messages, in chat order whatever order they were picked in.
    func startMultiReply(_ messages: [ChatMessage]) {
        let set = Array(messages.sorted { $0.id < $1.id }.prefix(Self.maxReplyQuotes))
        guard let first = set.first else { return }
        if editing != nil { draft = "" }
        editing = nil
        replyTo = first
        multiReply = set
    }

    /// Drops one quote; the next one takes the first place when the first goes.
    func removeReplyQuote(_ message: ChatMessage) {
        let all = ([replyTo].compactMap { $0 } + replyMore).filter { $0.id != message.id }
        multiReply = all
        replyTo = all.first
    }

    static let maxReplyQuotes = 5

    func cancelComposerMode() {
        if editing != nil {
            draft = ""
            draftEmoji = []
        }
        editing = nil
        replyTo = nil
    }

    /// Local (unsent) ones go at once; the rest wait 5 s for «Отменить».
    func requestDelete(_ list: [ChatMessage], forEveryone: Bool) {
        commitDeletion()
        let locals = Set(list.filter(\.isLocal).map(\.id))
        if !locals.isEmpty { messages.removeAll { locals.contains($0.id) } }
        let remote = list.filter { !$0.isLocal }
        guard !remote.isEmpty else { return }
        let pending = ChatPendingDeletion(messages: remote, forEveryone: forEveryone)
        pendingDeletion = pending
        Task {
            try? await Task.sleep(nanoseconds: 5_000_000_000)
            if pendingDeletion?.id == pending.id { commitDeletion() }
        }
    }

    func undoDeletion() {
        pendingDeletion = nil
    }

    func commitDeletion() {
        guard let pending = pendingDeletion else { return }
        pendingDeletion = nil
        let ids = Set(pending.messages.map(\.id))
        messages.removeAll { ids.contains($0.id) }
        pins.removeAll { ids.contains($0.id) }
        let client = connection.client
        let conversationID = route.conversationID
        for m in pending.messages {
            Task {
                do {
                    try await client.deleteMessage(conversationID: conversationID, messageID: m.id, forEveryone: pending.forEveryone)
                } catch {
                    if !messages.contains(where: { $0.id == m.id }) { insert(m) }
                    self.error = userMessage(for: error)
                }
            }
        }
    }

    // MARK: Reactions

    func toggleReaction(_ emoji: String, on message: ChatMessage) {
        guard !message.isLocal, let i = messages.firstIndex(where: { $0.id == message.id }) else { return }
        let had = messages[i].reactions.first { $0.emoji == emoji }?.mine ?? false
        messages[i].reactions = Self.applying(emoji, added: !had, mine: true, to: messages[i].reactions)
        Task {
            do {
                try await connection.client.react(conversationID: route.conversationID, messageID: message.id, emoji: emoji, remove: had)
            } catch {
                if let j = messages.firstIndex(where: { $0.id == message.id }) {
                    messages[j].reactions = Self.applying(emoji, added: had, mine: true, to: messages[j].reactions)
                }
                self.error = userMessage(for: error)
            }
        }
    }

    /// One reaction added / removed; my own were already applied optimistically.
    static func applying(_ emoji: String, added: Bool, mine: Bool, to list: [ReactionCount]) -> [ReactionCount] {
        var next = list
        let i: Int
        if let found = next.firstIndex(where: { $0.emoji == emoji }) {
            i = found
        } else {
            guard added else { return next }
            next.append(ReactionCount(emoji: emoji, count: 0, mine: false))
            i = next.count - 1
        }
        if mine {
            if next[i].mine == added { return next.filter { $0.count > 0 } }
            next[i].mine = added
        }
        next[i].count += added ? 1 : -1
        return next.filter { $0.count > 0 }
    }

    func reactors(_ message: ChatMessage, emoji: String?) async throws -> [Cordice_V1_ReactionUser] {
        let list = try await connection.client.reactions(conversationID: route.conversationID, messageID: message.id, emoji: emoji)
        for r in list where r.hasUser { users.remember(r.user) }
        return list
    }

    // MARK: Polls

    /// Optimistic: my choice moves the counters right away.
    func vote(_ message: ChatMessage, options: [Int]) {
        guard var poll = message.poll, let i = messages.firstIndex(where: { $0.id == message.id }) else { return }
        let had = poll.chosen ?? []
        for o in had where poll.counts.indices.contains(o) { poll.counts[o] = max(0, poll.counts[o] - 1) }
        for o in options where poll.counts.indices.contains(o) { poll.counts[o] += 1 }
        if had.isEmpty && !options.isEmpty { poll.voters += 1 }
        if !had.isEmpty && options.isEmpty { poll.voters = max(0, poll.voters - 1) }
        poll.chosen = options
        messages[i].poll = poll
        let client = connection.client
        let conversationID = route.conversationID
        Task {
            do {
                let result = try await client.votePoll(conversationID: conversationID, messageID: message.id, options: options.map { Int32($0) })
                if let m = ChatMessage(result) { replace(m) }
            } catch {
                self.error = userMessage(for: error)
            }
        }
    }

    func closePoll(_ message: ChatMessage) {
        let client = connection.client
        let conversationID = route.conversationID
        Task {
            do {
                let result = try await client.closePoll(conversationID: conversationID, messageID: message.id)
                if let m = ChatMessage(result) { replace(m) }
            } catch {
                self.error = userMessage(for: error)
            }
        }
    }

    func pollVoters(_ message: ChatMessage, option: Int) async throws -> [Cordice_V1_User] {
        let list = try await connection.client.pollVoters(conversationID: route.conversationID, messageID: message.id, option: Int32(option))
        for u in list { users.remember(u) }
        return list
    }

    // MARK: Pins, forward, report, reminders, threads, scheduling

    func isPinned(_ message: ChatMessage) -> Bool {
        pins.contains { $0.id == message.id }
    }

    /// Returns the toast: «Закреплено» / «Откреплено».
    func togglePin(_ message: ChatMessage) async throws -> String {
        let on = isPinned(message)
        try await connection.client.pin(conversationID: route.conversationID, messageID: message.id, unpin: on)
        await loadPins()
        return on ? "Откреплено" : "Закреплено"
    }

    /// Returns how many could not be unpinned (the caller says so).
    @discardableResult
    func unpinAll() async -> Int {
        var failed = 0
        for m in pins {
            do {
                try await connection.client.pin(conversationID: route.conversationID, messageID: m.id, unpin: true)
            } catch {
                failed += 1
            }
        }
        await loadPins()
        return failed
    }

    /// Forwards to every chosen chat (with an optional comment first). Returns how many succeeded.
    func forward(ids: [Int64], to targets: [Int64], comment: String, hideAuthor: Bool, albumIndex: Int? = nil) async -> Int {
        let client = connection.client
        let from = route.conversationID
        var ok = 0
        for to in targets {
            do {
                let text = comment.trimmingCharacters(in: .whitespacesAndNewlines)
                if !text.isEmpty {
                    let sent = try await client.send(conversationID: to, body: text, nonce: UUID().uuidString)
                    if let m = ChatMessage(sent) { chats.receive(m) }
                }
                try await client.forward(from: from, ids: ids, to: to, dropAuthor: hideAuthor, albumIndex: albumIndex)
                ok += 1
            } catch {
                continue
            }
        }
        return ok
    }

    func report(_ message: ChatMessage, reason: Cordice_V1_ReportReason) async throws {
        try await connection.client.report(reason: reason, userID: message.authorID, conversationID: route.conversationID, messageID: message.id)
    }

    func setReminder(_ message: ChatMessage, at date: Date) async throws {
        _ = try await connection.client.setReminder(conversationID: route.conversationID, messageID: message.id, atMs: date.chatEpochMs)
    }

    /// Starts a thread under the message (or returns the one already there).
    func openThread(_ message: ChatMessage) async throws -> Int64 {
        if message.thread != nil { return message.id }
        let title = String(message.preview.prefix(60))
        let result = try await connection.client.startThread(conversationID: route.conversationID, messageID: message.id, title: title.isEmpty ? "Тред" : title)
        if let m = ChatMessage(result) { replace(m) }
        return message.id
    }

    /// «Отправить позже»: the draft goes to the server's schedule.
    func scheduleDraft(at date: Date) async throws {
        let text = draft.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        let reply = replyTo
        _ = try await connection.client.schedule(
            conversationID: route.conversationID, body: text, sendAtMs: date.chatEpochMs,
            replyToID: reply.flatMap { $0.isLocal ? nil : $0.id }
        )
        draft = ""
        replyTo = nil
        await refreshScheduledCount()
    }

    func scheduledMessages() async throws -> [Cordice_V1_ScheduledMessage] {
        let list = try await connection.client.scheduled(conversationID: route.conversationID)
        scheduledCount = list.count
        return list.sorted { $0.sendAtMs < $1.sendAtMs }
    }

    func sendScheduledNow(_ id: Int64) async throws {
        try await connection.client.sendScheduledNow(id)
        await refreshScheduledCount()
    }

    func deleteScheduled(_ id: Int64) async throws {
        try await connection.client.deleteScheduled([id])
        await refreshScheduledCount()
    }

    // MARK: Search

    /// Message ids matching the query in this chat, newest first.
    func search(_ query: String) async -> [Int64] {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !q.isEmpty else { return [] }
        guard let result = try? await connection.client.searchMessages(conversationID: route.conversationID, query: q, limit: 50) else { return [] }
        return result.messages.compactMap(\.idValue).sorted(by: >)
    }

    func clearError() {
        error = nil
    }

    // MARK: Read state & typing

    /// The newest message is on screen: move the read marker.
    func markRead() {
        guard !isThread, let last = messages.last(where: { !$0.isLocal }), last.id > lastReadSent else { return }
        lastReadSent = last.id
        let id = route.conversationID
        chats.markRead(id, upTo: last.id)
        if route.isChannel { servers.markRead(channelID: id) }
        let client = connection.client
        Task { try? await client.readHistory(conversationID: id, maxID: last.id) }
    }

    /// At most one `setTyping` per 4 s (the server forwards no more anyway).
    func draftChanged() {
        if draft.isEmpty { draftEmoji = [] }
        guard !draft.trimmingCharacters(in: .whitespaces).isEmpty, editing == nil, Date().timeIntervalSince(lastTypingSent) > 4 else { return }
        sendTyping(.typing)
    }

    func sendTyping(_ action: Cordice_V1_TypingAction) {
        if action == .cancel {
            guard Date().timeIntervalSince(lastTypingSent) < 6 else { return }
            lastTypingSent = .distantPast
        } else {
            lastTypingSent = Date()
        }
        let client = connection.client
        let id = route.conversationID
        Task { try? await client.setTyping(conversationID: id, action: action) }
    }

    // MARK: Live updates

    func apply(_ update: Cordice_V1_Update) {
        switch update.kind {
        case .newMessage(let u)?:
            guard let message = ChatMessage(u.message) else { return }
            if let author = message.authorID { channelTyping[author] = nil }
            if !isThread, let root = message.threadRootID {
                // A reply in a thread: only the root's counter changes here.
                if let i = messages.firstIndex(where: { $0.id == root }), var t = messages[i].thread {
                    t.replies += 1
                    t.lastReplyAt = message.createdAt
                    if let a = message.authorID, !t.participants.contains(a) { t.participants.append(a) }
                    messages[i].thread = t
                }
                return
            }
            guard belongsHere(message) else { return }
            if let nonce = message.nonce, let i = messages.firstIndex(where: { $0.isLocal && $0.nonce == nonce }) {
                var confirmed = message
                if confirmed.reply == nil { confirmed.reply = messages[i].reply }
                if confirmed.media != nil, let local = messages[i].media?.localFile { confirmed.media?.localFile = local }
                // An album too: its photos keep drawing from the local files (no reload, no flash).
                for k in confirmed.album.indices where k < messages[i].album.count {
                    if confirmed.album[k].localFile == nil { confirmed.album[k].localFile = messages[i].album[k].localFile }
                }
                messages[i] = confirmed
                outgoing[nonce] = nil
            } else if !messages.contains(where: { $0.id == message.id }) {
                insert(message)
                users.ensure(people([message]))
            }
        case .editMessage(let u)?:
            guard let message = ChatMessage(u.message) else { return }
            replace(message)
        case .deleteMessage(let u)?:
            messages.removeAll { $0.id == u.messageID }
            pins.removeAll { $0.id == u.messageID }
        case .reaction(let u)?:
            guard let i = messages.firstIndex(where: { $0.id == u.messageID }) else { return }
            messages[i].reactions = Self.applying(u.emoji, added: u.added, mine: u.userID == connection.myUserID, to: messages[i].reactions)
        case .messageReactions(let u)?:
            guard let i = messages.firstIndex(where: { $0.id == u.messageID }) else { return }
            messages[i].reactions = u.reactions.map { ReactionCount(emoji: $0.emoji, count: Int($0.count), mine: $0.me) }
        case .readOutbox(let u)?:
            if u.userID != connection.myUserID { readOutboxMaxID = max(readOutboxMaxID, u.maxID) }
        case .historyCleared(let u)?:
            messages.removeAll { !$0.isLocal && $0.id <= u.maxID }
            pins.removeAll { $0.id <= u.maxID }
        case .fileVariants(let u)?:
            // Layer 22: a video's poster / faststart is ready — every message carrying the file.
            for i in messages.indices where messages[i].carries(fileID: u.fileID) { messages[i].apply(u) }
            for i in pins.indices where pins[i].carries(fileID: u.fileID) { pins[i].apply(u) }
            if threadRoot?.carries(fileID: u.fileID) == true { threadRoot?.apply(u) }
        case .pinnedMessage(let u)?:
            if let i = messages.firstIndex(where: { $0.id == u.messageID }) { messages[i].pinned = u.pinned }
            if !isThread { Task { await loadPins() } }
        case .userTyping(let u)?:
            guard route.isChannel, u.userID != connection.myUserID else { return }
            if u.action == .cancel {
                channelTyping[u.userID] = nil
                return
            }
            let seconds = u.expiresInMs > 0 ? Double(u.expiresInMs) / 1000 : 6
            channelTyping[u.userID] = ChannelTyping(action: u.action, until: Date().addingTimeInterval(seconds))
            users.ensure([u.userID])
            let user = u.userID
            Task {
                try? await Task.sleep(nanoseconds: UInt64((seconds + 0.1) * 1_000_000_000))
                if let entry = channelTyping[user], entry.until <= Date() { channelTyping[user] = nil }
            }
        default:
            break
        }
    }

    /// The gap was too old for getDifference: start from the latest page again.
    func reloadLatest() async {
        messages = messages.filter(\.isLocal)
        reachedStart = false
        loadedOnce = false
        await loadInitial()
    }

    /// An edited / re-sent copy from the server: keep what only this device knows.
    private func replace(_ message: ChatMessage) {
        func merged(_ old: ChatMessage) -> ChatMessage {
            var m = message
            if m.reply == nil { m.reply = old.reply }
            // An update for everyone carries poll results without my choice: keep mine.
            if var p = m.poll, p.chosen == nil {
                p.chosen = old.poll?.chosen
                m.poll = p
            }
            if m.media != nil, let local = old.media?.localFile { m.media?.localFile = local }
            for k in m.album.indices where k < old.album.count && m.album[k].localFile == nil && m.album[k].fileID == old.album[k].fileID {
                m.album[k].localFile = old.album[k].localFile
            }
            return m
        }
        if let i = messages.firstIndex(where: { $0.id == message.id }) { messages[i] = merged(messages[i]) }
        if let root = threadRoot, root.id == message.id { threadRoot = merged(root) }
        if let i = pins.firstIndex(where: { $0.id == message.id }) { pins[i] = merged(pins[i]) }
    }

    private func insert(_ message: ChatMessage) {
        if let i = messages.lastIndex(where: { !$0.isLocal && $0.id < message.id }) {
            messages.insert(message, at: i + 1)
        } else if messages.first(where: { !$0.isLocal }).map({ $0.id > message.id }) ?? false {
            messages.insert(message, at: 0)
        } else {
            // Newer than everything confirmed: before the optimistic tail.
            let firstLocal = messages.firstIndex(where: \.isLocal) ?? messages.endIndex
            messages.insert(message, at: firstLocal)
        }
    }
}

extension Date {
    /// Unix milliseconds for the API.
    var chatEpochMs: Int64 { Int64((timeIntervalSince1970 * 1000).rounded()) }
}
