import CordiceKit
import Foundation
import Observation

/// Chat folders (layer 25, `folders.*`): kept on the server, the same
/// on every device; the chat list shows them as chips. `supported` is false until `folders.get`
/// answers (an older server): the list then keeps its built-in filters.
@MainActor
@Observable
final class FoldersStore {
    private(set) var folders: [Cordice_V1_ChatFolder] = []
    private(set) var supported = false
    private(set) var loaded = false

    /// Bits of `ChatFolder.include_types` (`ChatFolderType`).
    enum TypeBit {
        static let contacts: UInt32 = 1
        static let nonContacts: UInt32 = 2
        static let groups: UInt32 = 4
        static let channels: UInt32 = 8
        static let servers: UInt32 = 16
        static let bots: UInt32 = 32

        static let all: [(UInt32, String, String)] = [
            (contacts, "Контакты", "person.crop.circle"),
            (nonContacts, "Не контакты", "person.crop.circle.badge.questionmark"),
            (groups, "Группы", "person.3"),
            (channels, "Каналы", "megaphone"),
            (servers, "Серверы", "square.stack.3d.up"),
            (bots, "Боты", "cpu"),
        ]

        /// What the folder editor offers: the launch build has no servers or bots.
        static var offered: [(UInt32, String, String)] {
            Launch.mvp ? all.filter { $0.0 != servers && $0.0 != bots } : all
        }
    }

    static let maxFolders = 20
    static let maxChats = 100
    static let maxTitle = 12

    private let connection: Connection

    init(connection: Connection) {
        self.connection = connection
    }

    func reset() {
        folders = []
        supported = false
        loaded = false
    }

    func load() async {
        do {
            folders = try await connection.client.folders()
            supported = true
        } catch {
            // UNAVAILABLE / unknown method: an older server — no folders.
        }
        loaded = true
    }

    func folder(_ id: Int64) -> Cordice_V1_ChatFolder? {
        folders.first { $0.id == id }
    }

    @discardableResult
    func save(_ folder: Cordice_V1_ChatFolder) async throws -> Cordice_V1_ChatFolder {
        // As in Telegram: a folder has no emoji icon (an emoji typed into its name stays as typed).
        var folder = folder
        folder.clearEmoji()
        let saved = try await connection.client.saveFolder(folder)
        if let i = folders.firstIndex(where: { $0.id == saved.id }) {
            folders[i] = saved
        } else {
            folders.append(saved)
        }
        return saved
    }

    func delete(_ id: Int64) async throws {
        let before = folders
        folders.removeAll { $0.id == id }
        do {
            try await connection.client.deleteFolder(id)
        } catch {
            folders = before
            throw error
        }
    }

    func move(from source: IndexSet, to destination: Int) async throws {
        let before = folders
        var next = folders
        next.move(fromOffsets: source, toOffset: destination)
        folders = next
        do {
            folders = try await connection.client.reorderFolders(next.map(\.id))
        } catch {
            folders = before
            throw error
        }
    }

    func suggested() async throws -> [Cordice_V1_SuggestedFolder] {
        try await connection.client.suggestedFolders()
    }

    // MARK: Matching

    /// Whether a chat belongs to a folder (Telegram's rules: excluded beats included; pinned and
    /// included chats are always in, unless excluded).
    static func contains(_ f: Cordice_V1_ChatFolder, chat c: ChatSummary, contacts: Set<Int64>) -> Bool {
        if f.excludeIds.contains(c.id) { return false }
        if f.pinnedIds.contains(c.id) || f.includeIds.contains(c.id) { return true }
        if f.excludeMuted && (c.isMuted || c.quietLevel) { return false }
        if f.excludeRead && c.unreadCount == 0 && c.mentionCount == 0 { return false }
        if f.excludeArchived && c.archived { return false }
        let t = f.includeTypes
        switch c.kind {
        case .dm, .secret:
            if c.isSaved { return false }
            if let peer = c.peer, peer.isBot { return t & TypeBit.bots != 0 }
            let isContact = c.peer.map { contacts.contains($0.id) } ?? false
            return t & (isContact ? TypeBit.contacts : TypeBit.nonContacts) != 0
        case .group:
            return t & TypeBit.groups != 0
        case .broadcast:
            return t & TypeBit.channels != 0
        case .channel:
            return false
        }
    }

    /// Server rows have no conversation id: only the «Серверы» type brings them in.
    static func containsServers(_ f: Cordice_V1_ChatFolder) -> Bool {
        f.includeTypes & TypeBit.servers != 0
    }
}
