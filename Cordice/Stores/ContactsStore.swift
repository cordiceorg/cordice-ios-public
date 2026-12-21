import CordiceKit
import Foundation
import Observation

/// Friends, friend requests, the block list and my own presence (Android `data/Community.kt`,
/// friends part). Reloads on every (re)connect and follows UpdateFriendRequest / UpdateContacts /
/// UpdateBlock / my UpdateUserStatus.
@MainActor
@Observable
final class ContactsStore {
    private(set) var contacts: [Cordice_V1_Contact] = []
    private(set) var incoming: [Cordice_V1_FriendRequest] = []
    private(set) var outgoing: [Cordice_V1_FriendRequest] = []
    /// Ids of the people I blocked.
    private(set) var blocked: Set<Int64> = []
    /// The same people with their profiles («Заблокированные»).
    private(set) var blockedUsers: [Cordice_V1_User] = []
    private(set) var loaded = false
    /// My presence as I chose it (never «offline»: that is only what others see when I leave).
    private(set) var myPresence: Cordice_V1_PresenceStatus = .online
    /// My own status line (emoji + text), nil when there is none.
    private(set) var myCustom: Cordice_V1_CustomStatus?

    var incomingCount: Int { incoming.count }

    @ObservationIgnored private var reloadTask: Task<Void, Never>?
    private let connection: Connection
    private let users: UserDirectory

    init(connection: Connection, users: UserDirectory) {
        self.connection = connection
        self.users = users
    }

    // MARK: Queries

    func isFriend(_ userID: Int64) -> Bool {
        contacts.contains { $0.user.id == userID }
    }

    func contact(_ userID: Int64) -> Cordice_V1_Contact? {
        contacts.first { $0.user.id == userID }
    }

    func outgoingRequest(to userID: Int64) -> Cordice_V1_FriendRequest? {
        outgoing.first { $0.toUserID == userID }
    }

    func incomingRequest(from userID: Int64) -> Cordice_V1_FriendRequest? {
        incoming.first { $0.fromUserID == userID }
    }

    func isBlocked(_ userID: Int64) -> Bool {
        blocked.contains(userID)
    }

    /// A contact's name: my alias for them, else their name, else @username.
    static func name(_ c: Cordice_V1_Contact) -> String {
        if c.hasAlias, !c.alias.trimmingCharacters(in: .whitespaces).isEmpty { return c.alias }
        return UserInfo(c.user).name
    }

    // MARK: Lifecycle

    func onAuthorized() {
        Task { await reload() }
        Task { await reloadBlocked() }
        Task { await loadMyPresence() }
    }

    func reload() async {
        let client = connection.client
        do {
            let list = try await client.contacts()
            let requests = try? await client.friendRequests()
            for c in list where c.hasUser { users.remember(c.user) }
            contacts = list.filter(\.hasUser)
            if let requests {
                let pendingIn = requests.incoming.filter { $0.status == .pending || $0.status == .unspecified }
                let pendingOut = requests.outgoing.filter { $0.status == .pending || $0.status == .unspecified }
                for r in pendingIn + pendingOut where r.hasUser { users.remember(r.user) }
                incoming = pendingIn
                outgoing = pendingOut
            }
            loaded = true
        } catch {
            loaded = true
        }
    }

    func reloadBlocked() async {
        let client = connection.client
        guard let list = try? await client.blocked() else { return }
        for u in list { users.remember(u) }
        blockedUsers = list
        blocked = Set(list.map(\.id))
    }

    /// The server keeps presence per connection (a new one starts «в сети»), so the status I picked is
    /// remembered here and sent again after every (re)connect; the custom status lives on the server.
    private func loadMyPresence() async {
        let client = connection.client
        let chosen = Self.savedPresence
        if chosen != .online {
            myPresence = chosen
            try? await client.updateStatus(chosen)
        }
        guard let me = connection.myUserID else { return }
        guard let p = try? await client.presence([me]).first else { return }
        if chosen == .online, p.status != .offline && p.status != .unspecified { myPresence = p.status }
        myCustom = Self.live(p.hasCustomStatus ? p.customStatus : nil)
    }

    private static let presenceKey = "cordice.myPresence"

    /// The status picked on «Я» (online when never picked).
    private static var savedPresence: Cordice_V1_PresenceStatus {
        get {
            let raw = UserDefaults.standard.integer(forKey: presenceKey)
            let s = Cordice_V1_PresenceStatus(rawValue: raw) ?? .online
            return MePresenceChoice.allowed.contains(s) ? s : .online
        }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: presenceKey) }
    }

    /// A custom status with neither emoji nor text, or one past its expiry, is no status.
    nonisolated static func live(_ c: Cordice_V1_CustomStatus?) -> Cordice_V1_CustomStatus? {
        guard let c else { return nil }
        let hasEmoji = c.hasEmoji && !c.emoji.trimmingCharacters(in: .whitespaces).isEmpty
        let hasText = c.hasText && !c.text.trimmingCharacters(in: .whitespaces).isEmpty
        guard hasEmoji || hasText else { return nil }
        if c.hasExpiresAtMs, c.expiresAtMs > 0, Date(timeIntervalSince1970: Double(c.expiresAtMs) / 1000) <= Date() { return nil }
        return c
    }

    /// Many updates in a row → one reload.
    private func scheduleReload() {
        reloadTask?.cancel()
        reloadTask = Task {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
            await reload()
        }
    }

    // MARK: Actions

    func sendRequest(_ userID: Int64) async throws {
        try await connection.client.sendFriendRequest(userID)
        await reload()
    }

    func accept(_ r: Cordice_V1_FriendRequest) async throws {
        incoming.removeAll { $0.id == r.id }
        do {
            try await connection.client.acceptFriendRequest(r.id)
        } catch {
            await reload()
            throw error
        }
        await reload()
    }

    func decline(_ r: Cordice_V1_FriendRequest) async throws {
        incoming.removeAll { $0.id == r.id }
        do {
            try await connection.client.declineFriendRequest(r.id)
        } catch {
            await reload()
            throw error
        }
    }

    func cancel(_ r: Cordice_V1_FriendRequest) async throws {
        outgoing.removeAll { $0.id == r.id }
        do {
            try await connection.client.cancelFriendRequest(r.id)
        } catch {
            await reload()
            throw error
        }
    }

    func removeFriend(_ userID: Int64) async throws {
        let before = contacts
        contacts.removeAll { $0.user.id == userID }
        do {
            try await connection.client.removeFriend(userID)
        } catch {
            contacts = before
            throw error
        }
    }

    func setFavorite(_ userID: Int64, _ favorite: Bool) async throws {
        try await connection.client.setFavorite(userID, favorite)
        patch(userID) { $0.favorite = favorite }
    }

    func block(_ userID: Int64) async throws {
        try await connection.client.block(userID)
        blocked.insert(userID)
        Task { await reloadBlocked() }
    }

    func unblock(_ userID: Int64) async throws {
        try await connection.client.unblock(userID)
        blocked.remove(userID)
        blockedUsers.removeAll { $0.id == userID }
    }

    /// Shows the new status at once; if the server says no, the old one comes back and `onError` hears why.
    func setPresence(_ status: Cordice_V1_PresenceStatus, onError: (@MainActor (Error) -> Void)? = nil) {
        let previous = myPresence
        myPresence = status
        Self.savedPresence = status
        let client = connection.client
        Task {
            do {
                try await client.updateStatus(status)
            } catch {
                myPresence = previous
                Self.savedPresence = previous
                onError?(error)
            }
        }
    }

    func setCustom(emoji: String?, text: String?, expiresAtMs: Int64? = nil) async throws {
        try await connection.client.setCustomStatus(emoji: emoji, text: text, expiresAtMs: expiresAtMs)
        let e = emoji?.trimmingCharacters(in: .whitespaces) ?? ""
        let t = text?.trimmingCharacters(in: .whitespaces) ?? ""
        if e.isEmpty && t.isEmpty {
            myCustom = nil
        } else {
            var c = Cordice_V1_CustomStatus()
            if !e.isEmpty { c.emoji = e }
            if !t.isEmpty { c.text = t }
            if let expiresAtMs { c.expiresAtMs = expiresAtMs }
            myCustom = c
        }
    }

    /// Address book → SHA-256 of E.164 phones / lowercase e-mails → who is already in Cordice.
    /// The raw numbers and addresses never leave the phone.
    func importAddressBook(_ digests: [Data]) async throws -> [Cordice_V1_User] {
        let client = connection.client
        var found: [Int64: Cordice_V1_User] = [:]
        var order: [Int64] = []
        for start in stride(from: 0, to: digests.count, by: 500) {
            let chunk = Array(digests[start..<min(digests.count, start + 500)])
            let result = try await client.importContacts(hashes: chunk)
            for u in result.users where found[u.id] == nil && u.id != connection.myUserID {
                found[u.id] = u
                order.append(u.id)
                users.remember(u)
            }
        }
        return order.compactMap { found[$0] }
    }

    // MARK: Live updates

    func apply(_ update: Cordice_V1_Update) {
        switch update.kind {
        case .friendRequest(let u)?:
            let r = u.request
            if r.hasUser { users.remember(r.user) }
            let me = connection.myUserID
            incoming.removeAll { $0.id == r.id }
            outgoing.removeAll { $0.id == r.id }
            if r.status == .pending {
                if r.toUserID == me { incoming.insert(r, at: 0) } else if r.fromUserID == me { outgoing.insert(r, at: 0) }
            }
            if r.status == .accepted { scheduleReload() }
        case .contacts(let u)?:
            if u.removed {
                contacts.removeAll { u.userIds.contains($0.user.id) }
            } else if u.hasFavorite, u.userIds.allSatisfy({ isFriend($0) }) {
                for id in u.userIds { patch(id) { $0.favorite = u.favorite } }
            } else {
                scheduleReload()
            }
        case .block(let u)?:
            if u.blocked {
                blocked.insert(u.userID)
                Task { await reloadBlocked() }
            } else {
                blocked.remove(u.userID)
                blockedUsers.removeAll { $0.id == u.userID }
            }
        case .userStatus(let u)?:
            guard u.userID == connection.myUserID else { return }
            // Shown as it comes (another device of mine may pick one); the remembered pick changes
            // only from this device, so a fresh connection's «в сети» never overwrites it.
            if MePresenceChoice.allowed.contains(u.status) { myPresence = u.status }
            myCustom = Self.live(u.hasCustomStatus ? u.customStatus : nil)
        default:
            break
        }
    }

    func reset() {
        reloadTask?.cancel()
        contacts = []
        incoming = []
        outgoing = []
        blocked = []
        blockedUsers = []
        loaded = false
        myPresence = .online
        myCustom = nil
        Self.savedPresence = .online
    }

    private func patch(_ userID: Int64, _ change: (inout Cordice_V1_Contact) -> Void) {
        guard let i = contacts.firstIndex(where: { $0.user.id == userID }) else { return }
        change(&contacts[i])
    }
}

/// The four statuses a person can pick for themselves (offline / unspecified never come from a pick).
enum MePresenceChoice {
    static let allowed: Set<Cordice_V1_PresenceStatus> = [.online, .idle, .dnd, .invisible]
}

/// «🎮 Играю» for a live custom status (nil when empty or expired) — contacts, profiles, «Я».
func customStatusLine(_ c: Cordice_V1_CustomStatus?) -> String? {
    guard let c = ContactsStore.live(c) else { return nil }
    let parts = [c.hasEmoji ? c.emoji : "", c.hasText ? c.text : ""]
        .map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    return parts.isEmpty ? nil : parts.joined(separator: " ")
}

/// «до 18:30», «до завтра, 08:00», «до 24.10, 09:00» — when my custom status clears (nil: never).
func customStatusUntil(_ c: Cordice_V1_CustomStatus?) -> String? {
    guard let c, c.hasExpiresAtMs, c.expiresAtMs > 0 else { return nil }
    let date = Date(timeIntervalSince1970: Double(c.expiresAtMs) / 1000)
    let cal = Calendar.current
    if cal.isDateInToday(date) { return "до \(RuFormat.time(date))" }
    if cal.isDateInTomorrow(date) { return "до завтра, \(RuFormat.time(date))" }
    let f = DateFormatter()
    f.locale = Locale(identifier: "ru_RU")
    f.dateFormat = "d MMM, HH:mm"
    return "до " + f.string(from: date)
}
