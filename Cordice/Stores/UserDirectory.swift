import CordiceKit
import Foundation
import Observation

/// People seen so far (DM peers, group members, message authors) and their presence.
@MainActor
@Observable
final class UserDirectory {
    private(set) var users: [Int64: UserInfo] = [:]
    /// Raw users (bio, status text, cover) for profiles.
    private(set) var raw: [Int64: Cordice_V1_User] = [:]
    private(set) var presence: [Int64: Cordice_V1_UserPresence] = [:]
    @ObservationIgnored private var pending: Set<Int64> = []
    @ObservationIgnored private var presencePending: Set<Int64> = []
    private let connection: Connection

    init(connection: Connection) {
        self.connection = connection
    }

    func remember(_ user: Cordice_V1_User) {
        let info = UserInfo(user)
        if users[info.id] != info { users[info.id] = info }
        if raw[user.id] != user { raw[user.id] = user }
    }

    func user(_ id: Int64?) -> UserInfo? {
        id.flatMap { users[$0] }
    }

    func name(_ id: Int64?) -> String {
        guard let id else { return "Cordice" }
        if id == connection.myUserID { return "Ты" }
        return users[id]?.name ?? "Участник"
    }

    func status(_ id: Int64?) -> Cordice_V1_PresenceStatus? {
        id.flatMap { presence[$0]?.status }
    }

    /// «в сети», «был(а) недавно», «был(а) в 14:20»…
    func lastSeenText(_ id: Int64) -> String? {
        guard let p = presence[id] else { return nil }
        switch p.status {
        case .online: return "в сети"
        case .idle: return "отошёл"
        case .dnd: return "не беспокоить"
        default: break
        }
        switch p.lastSeen {
        case .exact where p.hasLastSeenMs:
            let date = Date(ms: p.lastSeenMs)
            let day = RuFormat.day(date)
            return day == "Сегодня" ? "был(а) в \(RuFormat.time(date))" : "был(а) \(day.lowercased()) в \(RuFormat.time(date))"
        case .recently: return "был(а) недавно"
        case .withinWeek: return "был(а) на этой неделе"
        case .withinMonth: return "был(а) в этом месяце"
        case .longAgo: return "был(а) давно"
        default: return nil
        }
    }

    /// Fetches the people not known yet (one `users.getUser` each; they go out together and land in
    /// one write — every write of `users` redraws everything that shows a name).
    func ensure(_ ids: some Sequence<Int64>) {
        let missing = Set(ids).subtracting(users.keys).subtracting(pending)
        guard !missing.isEmpty else { return }
        pending.formUnion(missing)
        let client = connection.client
        Task {
            defer { pending.subtract(missing) }
            let fetched = await withTaskGroup(of: Cordice_V1_User?.self) { group -> [Cordice_V1_User] in
                for id in missing {
                    group.addTask { try? await client.getUser(id) }
                }
                var out: [Cordice_V1_User] = []
                for await user in group { if let user { out.append(user) } }
                return out
            }
            guard !fetched.isEmpty else { return }
            var nextUsers = users
            var nextRaw = raw
            for user in fetched {
                nextUsers[user.id] = UserInfo(user)
                nextRaw[user.id] = user
            }
            users = nextUsers
            raw = nextRaw
        }
    }

    /// Presence of people on screen (chat list, members, contacts); batched by the API.
    func loadPresence(_ ids: some Sequence<Int64>) {
        let wanted = Set(ids).subtracting(presencePending)
        guard !wanted.isEmpty else { return }
        presencePending.formUnion(wanted)
        let client = connection.client
        Task {
            defer { presencePending.subtract(wanted) }
            guard let list = try? await client.presence(Array(wanted)) else { return }
            // One write, and only when something changed.
            var next = presence
            for p in list { next[p.userID] = p }
            if next != presence { presence = next }
        }
    }

    func apply(_ update: Cordice_V1_Update) {
        guard case .userStatus(let u)? = update.kind else { return }
        var p = presence[u.userID] ?? Cordice_V1_UserPresence()
        p.userID = u.userID
        p.status = u.status
        if u.hasCustomStatus { p.customStatus = u.customStatus } else { p.clearCustomStatus() }
        if u.status == .offline || u.status == .invisible {
            p.lastSeen = .exact
            p.lastSeenMs = Int64(Date().timeIntervalSince1970 * 1000)
        }
        if presence[u.userID] != p { presence[u.userID] = p }
    }

    func reset() {
        users = [:]
        raw = [:]
        presence = [:]
        pending = []
        presencePending = []
    }
}
