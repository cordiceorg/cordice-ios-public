#if DEBUG
import CordiceKit
import Foundation
import os

/// A server inside the app for screenshots and UI checks (`-cordiceDemo`): answers the RPC calls
/// from sample data, no network. Methods it does not know get an empty result, which decodes as
/// the method's default message (empty lists, defaults).
final class DemoTransport: RpcTransport, @unchecked Sendable {
    let events: AsyncStream<TransportEvent>
    private let sink: AsyncStream<TransportEvent>.Continuation
    private let closed = OSAllocatedUnfairLock(initialState: false)

    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: TransportEvent.self)
        events = stream
        sink = continuation
    }

    func start() {
        sink.yield(.opened)
    }

    func send(_ data: Data) {
        // `-demoOffline YES`: the connection opens and nothing ever answers («Подключение…»).
        if UserDefaults.standard.bool(forKey: "demoOffline") { return }
        guard let frame = try? FrameCodec.decode(data) else { return }
        var out: [Cordice_V1_RpcFrame] = []
        for item in FrameCodec.items(frame) {
            switch item.kind {
            case .request(let request)?:
                var response = Cordice_V1_RpcResponse()
                response.id = request.id
                response.result = DemoData.shared.answer(method: request.method, payload: request.payload)
                var reply = Cordice_V1_RpcFrame()
                reply.response = response
                out.append(reply)
            case .ping(let ping)?:
                var pong = Cordice_V1_Pong()
                pong.pingID = ping.pingID
                var reply = Cordice_V1_RpcFrame()
                reply.pong = pong
                out.append(reply)
            default:
                break
            }
        }
        for reply in out {
            if let bytes = try? FrameCodec.encode(reply, threshold: Int.max) { sink.yield(.message(bytes)) }
        }
    }

    func close(code: Int) {
        let first = closed.withLock { (done: inout Bool) -> Bool in
            defer { done = true }
            return !done
        }
        guard first else { return }
        sink.yield(.closed(code: code))
        sink.finish()
    }
}

/// The sample account: people, chats, history, contacts, calls, devices.
final class DemoData: @unchecked Sendable {
    static let shared = DemoData()

    static let meID: Int64 = 1000
    private let now = Int64(Date().timeIntervalSince1970 * 1000)
    private let minute: Int64 = 60_000

    private(set) var users: [Int64: Cordice_V1_User] = [:]
    private var conversations: [Cordice_V1_Conversation] = []
    private var history: [Int64: [Cordice_V1_Message]] = [:]

    private init() {
        build()
    }

    // MARK: Answers

    func answer(method: String, payload: Data) -> Data {
        guard let message = respond(method: method, payload: payload) else { return Data() }
        return (try? message.serializedBytes() as Data) ?? Data()
    }

    /// `-demoEmpty YES`: a new account — no chats, contacts or calls yet.
    private var empty: Bool { UserDefaults.standard.bool(forKey: "demoEmpty") }

    private func respond(method: String, payload: Data) -> (any SwiftProtobuf.Message)? {
        switch RpcMethod(rawValue: method) {
        case .initConnection?:
            var c = Cordice_V1_ConnectionConfig()
            c.layer = SchemaLayer.client
            c.minLayer = 1
            c.maxLayer = SchemaLayer.client
            c.serverTimeMs = now
            c.maxFrameBytes = 16 << 20
            c.compressionThresholdBytes = 1 << 30
            c.pingIntervalMs = 3_600_000
            c.filePartSize = 512 << 10
            c.profileLink = "https://cordice.org/@{username}"
            return c
        case .importAuthorization?:
            var a = Cordice_V1_AuthorizedConnection()
            a.user = me
            a.sessionID = 1
            a.deviceID = 1
            a.pts = 1
            return a
        case .getMe?:
            var m = Cordice_V1_Me()
            m.user = me
            var mail = Cordice_V1_Identity()
            mail.kind = .email
            mail.value = "alina@example.com"
            mail.verifiedAtMs = now - 90 * 24 * 60 * minute
            m.identities = [mail]
            m.langCode = "ru"
            return m
        case .getUser?:
            let r = try? Cordice_V1_GetUserRequest(serializedBytes: payload)
            return users[r?.userID ?? 0] ?? me
        case .getConversations?:
            var list = Cordice_V1_ConversationList()
            if empty { list.users = [me]; return list }
            list.conversations = conversations
            list.messages = conversations.compactMap { c in history[c.id]?.last }
            list.users = Array(users.values)
            return list
        case .getConversation?:
            let r = try? Cordice_V1_GetConversationRequest(serializedBytes: payload)
            return conversations.first { $0.id == r?.conversationID } ?? Cordice_V1_Conversation()
        case .getHistory?:
            let r = try? Cordice_V1_GetHistoryRequest(serializedBytes: payload)
            var page = Cordice_V1_MessagePage()
            // One page holds the whole sample chat: older pages are empty.
            if let r, !r.hasBefore, !r.hasThreadRootID {
                page.messages = history[r.conversationID] ?? []
            }
            return page
        case .getContacts?:
            var list = Cordice_V1_ContactList()
            if empty { return list }
            list.contacts = contactIDs.compactMap { id in
                guard let user = users[id] else { return nil }
                var c = Cordice_V1_Contact()
                c.user = user
                c.mutual = true
                c.favorite = id == 1001
                c.createdAtMs = now - 30 * 24 * 60 * minute
                return c
            }
            return list
        case .callsGetHistory?:
            return empty ? Cordice_V1_CallHistory() : callHistory()
        case .getSessions?:
            return sessions()
        case .getPrivacy?:
            var p = Cordice_V1_PrivacySettings()
            p.friendRequests = .everyone
            p.findByEmail = .nobody
            p.lastSeen = .contacts
            p.calls = .contacts
            p.groups = .contacts
            p.readReceipts = true
            p.profilePhoto = .everyone
            p.about = .everyone
            p.forwards = .everyone
            p.voiceMessages = .everyone
            p.messages = .everyone
            p.birthday = .contacts
            return p
        default:
            return nil
        }
    }

    // MARK: Sample data

    private var me: Cordice_V1_User { users[Self.meID]! }

    private let contactIDs: [Int64] = [1001, 1002, 1003, 1004, 1005, 1006]

    private func build() {
        add(Self.meID, "Алина Сафарова", "alina", color: 3, bio: "Дизайнер интерфейсов. Ташкент")
        add(1001, "Тимур Каримов", "timur", color: 1, bio: "Бэкенд и кофе")
        add(1002, "Мария Ли", "maria_li", color: 5)
        add(1003, "Даниил Орлов", "dorlov", color: 2)
        add(1004, "Севара Юсупова", "sevara", color: 6)
        add(1005, "Илья Бондарь", "ilya", color: 4)
        add(1006, "Нигора Алиева", "nigora", color: 0)
        add(1007, "Cordice", "cordice", color: 3, system: true)

        dm(1, with: 1001, unread: 2, pinned: 0, [
            (1001, "Привет! Ты посмотрела новые макеты?", 180),
            (Self.meID, "Да, очень нравится тёмная тема", 176),
            (1001, "Отлично. Тогда сегодня вечером соберу сборку", 170),
            (Self.meID, "Давай, проверю на телефоне", 168),
            (1001, "Готово, ссылка в канале команды", 12),
            (1001, "Посмотришь до созвона?", 11),
        ])
        dm(2, with: 1002, unread: 0, pinned: nil, [
            (1002, "Спасибо за помощь вчера!", 600),
            (Self.meID, "Обращайся 🙂", 590),
            (1002, "В субботу идём в горы, ты с нами?", 95),
        ])
        group(3, "Команда дизайна", members: [1001, 1002, 1003, 1004], unread: 5, [
            (1003, "Коллеги, ревью в 15:00", 300),
            (1004, "Буду, только чуть опоздаю", 290),
            (1001, "Я подготовлю демо", 280),
            (Self.meID, "Отправила новые иконки в общую папку", 60),
            (1002, "Классные! Особенно для звонков", 40),
        ])
        dm(4, with: 1005, unread: 0, pinned: nil, [
            (1005, "Созвонимся завтра утром?", 1500),
            (Self.meID, "Да, в 10 удобно", 1490),
        ])
        broadcast(5, "Новости Cordice", owner: 1007, [
            (1007, "Вышло обновление: папки с чатами, стикеры и быстрые ответы.", 2880),
            (1007, "Звонки стали стабильнее на слабом интернете.", 700),
        ])
        dm(6, with: 1006, unread: 1, pinned: nil, [
            (1006, "Отправила документы на почту", 30),
        ])
    }

    private func add(_ id: Int64, _ name: String, _ username: String, color: Int32, bio: String? = nil, system: Bool = false) {
        var u = Cordice_V1_User()
        u.id = id
        u.displayName = name
        u.username = username
        u.usernames = [username]
        u.avatarColor = color
        u.createdAtMs = now - 200 * 24 * 60 * minute
        u.system = system
        if let bio { u.bio = bio }
        users[id] = u
    }

    private typealias Line = (author: Int64, text: String, minutesAgo: Int64)

    private func messages(_ conversation: Int64, _ lines: [Line]) -> [Cordice_V1_Message] {
        lines.enumerated().map { index, line in
            var r = Cordice_V1_MessageRegular()
            r.id = conversation * 1000 + Int64(index) + 1
            r.conversationID = conversation
            r.authorID = line.author
            r.body = line.text
            r.createdAtMs = now - line.minutesAgo * minute
            var m = Cordice_V1_Message()
            m.regular = r
            return m
        }
    }

    private func membership(_ list: [Cordice_V1_Message], unread: Int32, pinned: Int32?, role: Cordice_V1_MemberRole = .member) -> Cordice_V1_Membership {
        var m = Cordice_V1_Membership()
        m.role = role
        let ids = list.map(\.regular.id)
        m.lastReadMessageID = ids.dropLast(Int(unread)).last ?? 0
        m.unreadCount = unread
        m.readOutboxMaxID = ids.last ?? 0
        if let pinned { m.pinnedPosition = pinned }
        return m
    }

    private func dm(_ id: Int64, with peer: Int64, unread: Int32, pinned: Int32?, _ lines: [Line]) {
        let list = messages(id, lines)
        var c = Cordice_V1_Conversation()
        c.id = id
        c.kind = .dm
        c.memberCount = 2
        c.createdAtMs = now - 100 * 24 * 60 * minute
        var p = Cordice_V1_PeerUser()
        p.userID = peer
        c.peer.user = p
        if let user = users[peer] { c.peerUser = user }
        c.lastMessageID = list.last?.regular.id ?? 0
        c.membership = membership(list, unread: unread, pinned: pinned)
        conversations.append(c)
        history[id] = list
    }

    private func group(_ id: Int64, _ title: String, members: [Int64], unread: Int32, _ lines: [Line]) {
        let list = messages(id, lines)
        var c = Cordice_V1_Conversation()
        c.id = id
        c.kind = .group
        c.title = title
        c.avatarColor = 2
        c.ownerID = Self.meID
        c.memberCount = Int32(members.count + 1)
        c.createdAtMs = now - 60 * 24 * 60 * minute
        var p = Cordice_V1_PeerConversation()
        p.conversationID = id
        c.peer.conversation = p
        c.members = ([Self.meID] + members).compactMap { uid in
            guard let user = users[uid] else { return nil }
            var m = Cordice_V1_ConversationMember()
            m.user = user
            m.role = uid == Self.meID ? .owner : .member
            m.joinedAtMs = c.createdAtMs
            return m
        }
        c.lastMessageID = list.last?.regular.id ?? 0
        c.membership = membership(list, unread: unread, pinned: nil, role: .owner)
        conversations.append(c)
        history[id] = list
    }

    private func broadcast(_ id: Int64, _ title: String, owner: Int64, _ lines: [Line]) {
        let list = messages(id, lines)
        var c = Cordice_V1_Conversation()
        c.id = id
        c.kind = .broadcast
        c.title = title
        c.avatarColor = 3
        c.ownerID = owner
        c.memberCount = 12_480
        c.createdAtMs = now - 300 * 24 * 60 * minute
        var p = Cordice_V1_PeerConversation()
        p.conversationID = id
        c.peer.conversation = p
        c.lastMessageID = list.last?.regular.id ?? 0
        c.membership = membership(list, unread: 0, pinned: nil)
        conversations.append(c)
        history[id] = list
    }

    private func callHistory() -> Cordice_V1_CallHistory {
        let rows: [(peer: Int64, conv: Int64, video: Bool, outgoing: Bool, missed: Bool, minutesAgo: Int64, seconds: Int64)] = [
            (1001, 1, false, true, false, 50, 754),
            (1002, 2, true, false, true, 300, 0),
            (1005, 4, false, false, false, 1600, 1260),
            (1006, 6, true, true, false, 3000, 95),
        ]
        var h = Cordice_V1_CallHistory()
        h.missedUnseen = 1
        h.entries = rows.enumerated().map { index, row in
            var call = Cordice_V1_Call()
            call.id = Int64(index + 1)
            call.conversationID = row.conv
            call.callerID = row.outgoing ? Self.meID : row.peer
            call.video = row.video
            call.state = .ended
            call.startedAtMs = now - row.minutesAgo * minute
            if !row.missed {
                call.answeredAtMs = call.startedAtMs + 4000
                call.endedAtMs = call.answeredAtMs + row.seconds * 1000
            } else {
                call.endedAtMs = call.startedAtMs + 30_000
            }
            var e = Cordice_V1_CallHistoryEntry()
            e.call = call
            e.outgoing = row.outgoing
            e.missed = row.missed
            if !row.missed { e.durationMs = row.seconds * 1000 }
            if let user = users[row.peer] { e.peer = user }
            return e
        }
        return h
    }

    private func sessions() -> Cordice_V1_SessionList {
        let rows: [(name: String, platform: Cordice_V1_Platform, city: String, minutesAgo: Int64, current: Bool)] = [
            ("iPhone 17", .ios, "Ташкент", 0, true),
            ("MacBook Air · Safari", .web, "Ташкент", 45, false),
            ("Cordice для Windows", .desktop, "Самарканд", 2 * 24 * 60, false),
        ]
        var list = Cordice_V1_SessionList()
        list.sessionTtlDays = 180
        list.sessions = rows.enumerated().map { index, row in
            var s = Cordice_V1_Session()
            s.id = Int64(index + 1)
            s.deviceID = Int64(index + 1)
            s.deviceName = row.name
            s.platform = row.platform
            s.createdAtMs = now - 40 * 24 * 60 * minute
            s.lastSeenAtMs = now - row.minutesAgo * minute
            s.ipCity = row.city
            s.current = row.current
            return s
        }
        return list
    }
}

#endif
