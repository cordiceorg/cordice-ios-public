import Foundation

/// Layer 12: bots and Mini Apps (cordice-docs/bots.md; Android `Api.chatBots` …).
public extension RpcClient {
    /// Every bot in a chat with its keyboard there (a DM with a bot: one).
    func chatBots(_ conversationID: Int64) async throws -> [BotInfo] {
        var r = Cordice_V1_GetChatBotsRequest()
        r.conversationID = conversationID
        return try await call(.getChatBots, r, as: Cordice_V1_BotInfoList.self).bots.map(BotInfo.init)
    }

    /// An inline `callback_data` button: waits ≤ 10 s for the bot's answer.
    func pressButton(conversationID: Int64, messageID: Int64, data: String) async throws -> CallbackAnswer {
        var r = Cordice_V1_PressButtonRequest()
        r.conversationID = conversationID
        r.messageID = messageID
        r.data = data
        return CallbackAnswer(try await call(.pressButton, r, as: Cordice_V1_BotCallbackAnswer.self, timeout: 20))
    }

    /// The signed address to open a Mini App with.
    func requestWebView(_ q: MiniAppRequest) async throws -> WebViewLaunch {
        var r = Cordice_V1_RequestWebViewRequest()
        r.botID = q.botID
        switch q.source {
        case .menu: r.source = .menu
        case .inline: r.source = .inlineButton
        case .keyboard: r.source = .keyboardButton
        case .link: r.source = .link
        case .attachMenu: r.source = .attachMenu
        }
        r.url = q.url
        if let c = q.conversationID { r.conversationID = c }
        if let m = q.messageID { r.messageID = m }
        if let p = q.startParam, !p.isEmpty { r.startParam = p }
        let w = try await call(.requestWebView, r, as: Cordice_V1_WebView.self)
        return WebViewLaunch(url: w.url, queryID: w.hasQueryID ? w.queryID : nil, canSendData: w.canSendData)
    }

    /// The bots in my paperclip menu: added by me, or official ones by default.
    func attachMenuBots() async throws -> [AttachMenuBot] {
        try await call(.getAttachMenuBots, Cordice_V1_GetAttachMenuBotsRequest(), as: Cordice_V1_AttachMenuBotList.self)
            .bots.filter(\.hasBot).map(AttachMenuBot.init)
    }

    /// Add a bot to my paperclip menu or remove it.
    func toggleAttachMenuBot(botID: Int64, enabled: Bool) async throws {
        var r = Cordice_V1_ToggleAttachMenuBotRequest()
        r.botID = botID
        r.enabled = enabled
        _ = try await call(.toggleAttachMenuBot, r, as: Cordice_V1_Empty.self)
    }

    /// The bot's profile (official mark, terms, privacy, paperclip state).
    func botInfo(_ botID: Int64) async throws -> BotInfo {
        var r = Cordice_V1_BotRequest()
        r.botID = botID
        return BotInfo(try await call(.getBotInfo, r, as: Cordice_V1_BotInfo.self))
    }

    /// A Mini App opened from a reply-keyboard button sends data to the bot.
    func sendWebViewData(botID: Int64, conversationID: Int64, buttonText: String, data: String) async throws {
        var r = Cordice_V1_SendWebViewDataRequest()
        r.botID = botID
        r.conversationID = conversationID
        r.buttonText = buttonText
        r.data = data
        _ = try await call(.sendWebViewData, r, as: Cordice_V1_Empty.self)
    }
}
