import CordiceKit
import Foundation
import Observation

/// Bots per chat (layer 12), like Android `BotRepository`: loaded once per chat with
/// bots.getChatBots, kept fresh by UpdateBotKeyboard. A chat without bots (or a server without
/// layer 12) simply has none.
@MainActor
@Observable
final class BotsStore {
    /// Loaded chats → their bots.
    private(set) var chats: [Int64: [BotInfo]] = [:]
    /// Chats where the reply keyboard is folded away (one-time ones after a press, or by hand).
    private(set) var folded: Set<Int64> = []
    /// The bots of my paperclip menu (Telegram's attachment menu bots), see `loadAttachMenu`.
    private(set) var attachMenu: [AttachMenuBot] = []
    /// Bot profiles by id (the «официальный» mark, terms, privacy) for the Mini App window.
    private(set) var profiles: [Int64: BotInfo] = [:]

    private let connection: Connection
    @ObservationIgnored private var loading: Set<Int64> = []

    init(connection: Connection) {
        self.connection = connection
    }

    func bots(in conversationID: Int64) -> [BotInfo] { chats[conversationID] ?? [] }

    func load(_ conversationID: Int64, force: Bool = false) {
        guard force || chats[conversationID] == nil, !loading.contains(conversationID) else { return }
        loading.insert(conversationID)
        let client = connection.client
        Task {
            // Not a chat with bots / no access / an older server: nothing to show.
            let list = (try? await client.chatBots(conversationID)) ?? []
            chats[conversationID] = list
            loading.remove(conversationID)
        }
    }

    func apply(_ update: Cordice_V1_Update) {
        guard case .botKeyboard(let k)? = update.kind else { return }
        setKeyboard(k.conversationID, botID: k.botID, keyboard: k.hasKeyboard ? chatKeyboardOf(k.keyboard) : nil)
    }

    /// A bot changed the chat's keyboard (nil: removed). A new keyboard unfolds.
    func setKeyboard(_ conversationID: Int64, botID: Int64, keyboard: ChatKeyboard?) {
        guard var list = chats[conversationID] else { return }
        for i in list.indices where list[i].botID == botID { list[i].keyboard = keyboard }
        chats[conversationID] = list
        folded.remove(conversationID)
    }

    func fold(_ conversationID: Int64, _ fold: Bool) {
        if fold { folded.insert(conversationID) } else { folded.remove(conversationID) }
    }

    func press(_ conversationID: Int64, messageID: Int64, data: String) async throws -> CallbackAnswer {
        try await connection.client.pressButton(conversationID: conversationID, messageID: messageID, data: data)
    }

    func webView(_ request: MiniAppRequest) async throws -> WebViewLaunch {
        try await connection.client.requestWebView(request)
    }

    func sendWebViewData(botID: Int64, conversationID: Int64, buttonText: String, data: String) async throws {
        try await connection.client.sendWebViewData(botID: botID, conversationID: conversationID, buttonText: buttonText, data: data)
    }

    /// Loads my paperclip menu's bots (an older server / offline: the list stays as it was).
    func loadAttachMenu() {
        let client = connection.client
        Task {
            if let list = try? await client.attachMenuBots() { attachMenu = list }
        }
    }

    /// Add a bot to my paperclip menu or remove it.
    func toggleAttachMenu(_ botID: Int64, enabled: Bool) async throws {
        try await connection.client.toggleAttachMenuBot(botID: botID, enabled: enabled)
        profiles[botID]?.inAttachMenu = enabled
        loadAttachMenu()
    }

    /// Loads a bot's profile once (the Mini App window and its first-open notice read `profiles`).
    func loadProfile(_ botID: Int64) {
        guard profiles[botID] == nil else { return }
        let client = connection.client
        Task {
            if let info = try? await client.botInfo(botID) { profiles[botID] = info }
        }
    }

    /// The paperclip bots that may be opened in this chat: not in end-to-end encrypted chats,
    /// «Избранное» or the chat with that very bot (its menu button does the same).
    func attachBots(for chat: ChatSummary?) -> [AttachMenuBot] {
        guard let chat, !chat.e2ee, !chat.isSaved else { return [] }
        let type: String
        switch chat.kind {
        case .group: type = "group"
        case .broadcast: type = "channel"
        case .dm:
            guard let peer = chat.peer, !peer.isSystem else { return [] }
            type = peer.isBot ? "bot" : "private"
        default: return []
        }
        return attachMenu.filter { $0.chatTypes.contains(type) && $0.botID != chat.peer?.id }
    }

    func reset() {
        chats = [:]
        folded = []
        loading = []
        attachMenu = []
        profiles = [:]
    }
}
