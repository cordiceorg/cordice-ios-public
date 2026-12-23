import CordiceKit
import Foundation
import Observation

/// My servers with their channels (`servers.getServers` + `servers.getServer` each),
/// reloaded after every (re)connect and when the structure changes. Keeps each server's full
/// record too (description, owner, my permissions) for the server screen and its settings.
@MainActor
@Observable
final class ServersStore {
    private(set) var servers: [ServerItem] = []
    /// `ServerFull` by server id: description, owner, roles, my permissions, voice at load time.
    private(set) var fulls: [Int64: Cordice_V1_ServerFull] = [:]
    private(set) var isLoading = false
    private(set) var loaded = false
    private(set) var error: String?

    private let connection: Connection
    @ObservationIgnored private var reloadAgain = false
    @ObservationIgnored private var debounce: Task<Void, Never>?

    init(connection: Connection) {
        self.connection = connection
    }

    func server(_ id: Int64) -> ServerItem? {
        servers.first { $0.id == id }
    }

    func full(_ id: Int64) -> Cordice_V1_ServerFull? {
        fulls[id]
    }

    /// The server and channel of a channel conversation id, if it is one of mine.
    func channel(_ id: Int64) -> ChannelRef? {
        for server in servers {
            if let channel = server.channels.first(where: { $0.id == id }) { return ChannelRef(server: server, channel: channel) }
        }
        return nil
    }

    var totalUnread: Int { servers.reduce(0) { $0 + $1.unreadCount } }

    // MARK: Rights

    func isOwner(_ serverID: Int64) -> Bool {
        guard let me = connection.myUserID, let full = fulls[serverID] else { return false }
        return full.server.ownerID == me
    }

    /// Owner and «Администратор» can do everything; otherwise the bit of my roles.
    func can(_ serverID: Int64, _ permission: UInt64) -> Bool {
        if isOwner(serverID) { return true }
        guard let mine = fulls[serverID]?.myPermissions else { return false }
        return mine & ServerPerm.administrator != 0 || mine & permission != 0
    }

    /// Anything in «Настройки сервера» is open to me.
    func canManage(_ serverID: Int64) -> Bool {
        isOwner(serverID) || ServerPerm.settings.contains { can(serverID, $0) }
    }

    // MARK: Loading

    func reset() {
        servers = []
        fulls = [:]
        loaded = false
        error = nil
        debounce?.cancel()
    }

    /// One request in flight; a reload asked meanwhile runs once after it.
    func reload() async {
        // The launch build has no servers (Android `Community` returns an empty list).
        if Launch.mvp {
            servers = []
            fulls = [:]
            loaded = true
            return
        }
        if isLoading {
            reloadAgain = true
            return
        }
        isLoading = true
        defer { isLoading = false }
        let client = connection.client
        do {
            let list = try await client.getServers()
            let fullList = try await withThrowingTaskGroup(of: Cordice_V1_ServerFull.self) { group in
                for s in list { group.addTask { try await client.getServer(s.id) } }
                var out: [Cordice_V1_ServerFull] = []
                for try await full in group { out.append(full) }
                return out
            }
            let order = Dictionary(list.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            servers = fullList.compactMap { ServerItem($0) }.sorted { (order[$0.id] ?? 0) < (order[$1.id] ?? 0) }
            fulls = Dictionary(fullList.map { ($0.server.id, $0) }, uniquingKeysWith: { _, b in b })
            loaded = true
            error = nil
        } catch {
            self.error = userMessage(for: error)
        }
        if reloadAgain {
            reloadAgain = false
            await reload()
        }
    }

    /// Re-reads one server (after an edit on its settings) without touching the others.
    func refresh(_ serverID: Int64) async {
        let client = connection.client
        guard let full = try? await client.getServer(serverID), let item = ServerItem(full) else { return }
        fulls[serverID] = full
        if let i = servers.firstIndex(where: { $0.id == serverID }) {
            // Keep the live unread marks of the old copy.
            var fresh = item
            for g in fresh.groups.indices {
                for c in fresh.groups[g].channels.indices {
                    if let old = servers[i].channels.first(where: { $0.id == fresh.groups[g].channels[c].id }) {
                        fresh.groups[g].channels[c].unreadCount = old.unreadCount
                        fresh.groups[g].channels[c].mentionCount = old.mentionCount
                    }
                }
            }
            servers[i] = fresh
        } else {
            servers.append(item)
        }
    }

    /// I left / was removed / deleted it: drop it locally right away.
    func forget(_ serverID: Int64) {
        servers.removeAll { $0.id == serverID }
        fulls[serverID] = nil
    }

    func apply(_ update: Cordice_V1_Update, meta: UpdateMeta) {
        if update.changesServerStructure {
            // Structure updates come in bursts (templates, role edits): debounce.
            debounce?.cancel()
            debounce = Task {
                try? await Task.sleep(nanoseconds: 300_000_000)
                guard !Task.isCancelled else { return }
                await reload()
            }
            return
        }
        guard let channelID = meta.channelID ?? update.conversationID, let found = channel(channelID),
              let s = servers.firstIndex(where: { $0.id == found.server.id }) else { return }
        switch update.kind {
        case .newMessage(let u)?:
            let mine = ChatMessage(u.message)?.authorID == connection.myUserID
            if !mine { bump(serverIndex: s, channelID: channelID) { $0.unreadCount += 1 } }
        case .readHistory(let u)?:
            bump(serverIndex: s, channelID: channelID) { channel in
                channel.unreadCount = u.hasUnreadCount ? Int(u.unreadCount) : 0
                if u.hasMentionCount { channel.mentionCount = Int(u.mentionCount) }
            }
        default:
            break
        }
    }

    func markRead(channelID: Int64) {
        guard let found = channel(channelID), let s = servers.firstIndex(where: { $0.id == found.server.id }) else { return }
        bump(serverIndex: s, channelID: channelID) { channel in
            channel.unreadCount = 0
            channel.mentionCount = 0
        }
    }

    private func bump(serverIndex s: Int, channelID: Int64, _ change: (inout ChannelItem) -> Void) {
        for g in servers[s].groups.indices {
            if let c = servers[s].groups[g].channels.firstIndex(where: { $0.id == channelID }) {
                change(&servers[s].groups[g].channels[c])
                return
            }
        }
    }
}

struct ChannelRef {
    var server: ServerItem
    var channel: ChannelItem
}

/// Server permission bits (server `cordice-core/src/permissions.rs`, Android `data/Community.kt`).
enum ServerPerm {
    static let viewChannel: UInt64 = 1 << 0
    static let manageChannels: UInt64 = 1 << 1
    static let manageRoles: UInt64 = 1 << 2
    static let manageServer: UInt64 = 1 << 3
    static let viewAuditLog: UInt64 = 1 << 6
    static let createInvite: UInt64 = 1 << 7
    static let changeNickname: UInt64 = 1 << 8
    static let manageNicknames: UInt64 = 1 << 9
    static let timeoutMembers: UInt64 = 1 << 10
    static let kickMembers: UInt64 = 1 << 11
    static let banMembers: UInt64 = 1 << 12
    static let sendMessages: UInt64 = 1 << 13
    static let createThreads: UInt64 = 1 << 14
    static let attachFiles: UInt64 = 1 << 15
    static let addReactions: UInt64 = 1 << 16
    static let mentionEveryone: UInt64 = 1 << 17
    static let manageMessages: UInt64 = 1 << 18
    static let readHistory: UInt64 = 1 << 20
    static let connect: UInt64 = 1 << 21
    static let speak: UInt64 = 1 << 22
    static let stream: UInt64 = 1 << 23
    static let prioritySpeaker: UInt64 = 1 << 24
    static let muteMembers: UInt64 = 1 << 25
    static let moveMembers: UInt64 = 1 << 26
    static let administrator: UInt64 = 1 << 40

    /// Any of these opens «Настройки сервера».
    static let settings: [UInt64] = [manageServer, manageChannels, manageRoles, kickMembers, banMembers, timeoutMembers, manageNicknames]
}
