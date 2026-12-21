import Foundation

// Layer 12: bots like Telegram's (cordice-docs/bots.md). Same shapes as Android `org.cordice.core.store.Bots`.

/// What pressing a button under a bot's message does.
public enum InlineAction: Hashable, Sendable {
    /// bots.pressButton: the bot answers with a toast / alert / link.
    case callback(String)
    /// Opens the link (asks first).
    case url(String)
    /// Opens the bot's Mini App (bots.requestWebView, INLINE_BUTTON).
    case webApp(String)
    /// Copies the text.
    case copy(String)
}

public struct InlineButton: Hashable, Sendable {
    public var text: String
    public var action: InlineAction
}

/// Rows of buttons under a message (`MessageRegular.inline_keyboard`); unknown kinds are left out.
public typealias InlineKeyboard = [[InlineButton]]

public func inlineKeyboardOf(_ k: Cordice_V1_InlineKeyboard) -> InlineKeyboard? {
    let rows: InlineKeyboard = k.rows.map { row in
        row.buttons.compactMap { b -> InlineButton? in
            switch b.action {
            case .callbackData(let d)?: return InlineButton(text: b.text, action: .callback(d))
            case .url(let u)?: return InlineButton(text: b.text, action: .url(u))
            case .webAppURL(let u)?: return InlineButton(text: b.text, action: .webApp(u))
            case .copyText(let t)?: return InlineButton(text: b.text, action: .copy(t))
            case nil: return nil
            }
        }
    }.filter { !$0.isEmpty }
    return rows.isEmpty ? nil : rows
}

/// A reply-keyboard button: its text is sent, or it opens a Mini App.
public struct KeyboardButton: Hashable, Sendable {
    public var text: String
    public var webAppURL: String?
}

/// The keyboard a bot left in a chat.
public enum ChatKeyboard: Hashable, Sendable {
    case reply(ReplyKeyboard)
    /// «Force reply»: the answer goes to the bot's message.
    case force(botID: Int64, messageID: Int64, placeholder: String?)

    public var botID: Int64 {
        switch self {
        case .reply(let r): return r.botID
        case .force(let b, _, _): return b
        }
    }

    /// The message that set it.
    public var messageID: Int64 {
        switch self {
        case .reply(let r): return r.messageID
        case .force(_, let m, _): return m
        }
    }

    public var placeholder: String? {
        switch self {
        case .reply(let r): return r.placeholder
        case .force(_, _, let p): return p
        }
    }

    public var replyKeyboard: ReplyKeyboard? {
        if case .reply(let r) = self { return r }
        return nil
    }
}

public struct ReplyKeyboard: Hashable, Sendable {
    public var botID: Int64
    public var messageID: Int64
    public var rows: [[KeyboardButton]]
    /// Fit the height to the buttons (else as tall as the system keyboard).
    public var resize: Bool
    /// Fold away after a press.
    public var oneTime: Bool
    public var persistent: Bool
    public var placeholder: String?
}

public func chatKeyboardOf(_ k: Cordice_V1_BotKeyboard) -> ChatKeyboard? {
    switch k.kind {
    case .keyboard(let r)?:
        let rows = r.rows.map { row in row.buttons.map { KeyboardButton(text: $0.text, webAppURL: $0.hasWebAppURL ? $0.webAppURL : nil) } }.filter { !$0.isEmpty }
        return .reply(ReplyKeyboard(
            botID: k.botID, messageID: k.messageID, rows: rows, resize: r.resize, oneTime: r.oneTime,
            persistent: r.persistent, placeholder: r.hasPlaceholder ? r.placeholder : nil
        ))
    case .forceReply(let f)?:
        return .force(botID: k.botID, messageID: k.messageID, placeholder: f.hasPlaceholder ? f.placeholder : nil)
    case nil:
        return nil
    }
}

public struct BotCommand: Hashable, Sendable, Identifiable {
    public var botID: Int64
    public var command: String
    public var description: String
    public var id: String { "\(botID)/\(command)" }
}

/// The button left of the input: the bot's main Mini App, or the list of commands.
public enum BotMenuButton: Hashable, Sendable {
    case commands
    case webApp(text: String, url: String)
}

/// A bot as a chat shows it: the empty-chat card, «/» commands, the menu button, its keyboard here.
public struct BotInfo: Hashable, Sendable, Identifiable {
    public var botID: Int64
    public var description: String
    public var about: String
    public var commands: [BotCommand]
    public var menu: BotMenuButton
    public var keyboard: ChatKeyboard?
    /// Chat types of the paperclip menu: private | bot | group | channel (empty: not there).
    public var attachMenu: [String]
    /// The «официальный» mark (set by Cordice staff): a partner service.
    public var official: Bool
    public var termsURL: String?
    public var privacyURL: String?
    /// In my paperclip menu now.
    public var inAttachMenu: Bool
    public var id: Int64 { botID }

    public init(_ b: Cordice_V1_BotInfo) {
        botID = b.botID
        description = b.description_p
        about = b.about
        commands = b.commands.map { BotCommand(botID: b.botID, command: $0.command, description: $0.description_p) }
        if b.hasMenuButton, case .webApp(let w)? = b.menuButton.kind {
            menu = .webApp(text: w.text, url: w.url)
        } else {
            menu = .commands
        }
        keyboard = b.hasKeyboard ? chatKeyboardOf(b.keyboard) : nil
        attachMenu = b.attachMenu
        official = b.official
        termsURL = b.hasTermsURL && !b.termsURL.isEmpty ? b.termsURL : nil
        privacyURL = b.hasPrivacyURL && !b.privacyURL.isEmpty ? b.privacyURL : nil
        inAttachMenu = b.inAttachMenu
    }
}

/// A bot's card on a message (`MessageRegular.card`): title, one big line, caption.
public struct BotCard: Hashable, Sendable {
    public var title: String?
    public var value: String
    public var caption: String?
    /// default | success | warning | danger: the caption's colour.
    public var style: String

    public init(_ c: Cordice_V1_BotCard) {
        title = c.hasTitle && !c.title.isEmpty ? c.title : nil
        value = c.value
        caption = c.hasCaption && !c.caption.isEmpty ? c.caption : nil
        style = c.style.isEmpty ? "default" : c.style
    }
}

/// A bot in my paperclip menu (Telegram's attachment menu bots).
public struct AttachMenuBot: Hashable, Sendable, Identifiable {
    public var botID: Int64
    public var name: String
    public var username: String
    public var avatarURL: String?
    public var avatarColor: Int32
    public var chatTypes: [String]
    public var official: Bool
    public var byDefault: Bool
    public var id: Int64 { botID }

    public init(_ b: Cordice_V1_AttachMenuBot) {
        botID = b.bot.id
        name = b.bot.displayName
        username = b.bot.username
        avatarURL = b.bot.hasAvatarURL ? b.bot.avatarURL : nil
        avatarColor = b.bot.avatarColor
        chatTypes = b.chatTypes
        official = b.official
        byDefault = b.byDefault
    }
}

/// The bot's answer to a button press: nothing set — it didn't answer in time.
public struct CallbackAnswer: Sendable {
    public var text: String?
    public var alert: Bool
    public var url: String?

    public init(_ a: Cordice_V1_BotCallbackAnswer) {
        text = a.hasText ? a.text : nil
        alert = a.alert
        url = a.hasURL ? a.url : nil
    }
}

/// A signed Mini App address (launch parameters in the fragment).
public struct WebViewLaunch: Sendable {
    public var url: String
    public var queryID: String?
    public var canSendData: Bool
}

/// What to open: a bot's Mini App from a button, the menu or a link.
public struct MiniAppRequest: Hashable, Sendable, Identifiable {
    /// `attachMenu`: the paperclip — the bot's main app in a chat it need not be in (initData.receiver).
    public enum Source: Sendable { case menu, inline, keyboard, link, attachMenu }
    public var botID: Int64
    public var title: String
    public var source: Source
    /// The button's address (menu / link: may be empty — the bot's main app).
    public var url: String
    public var conversationID: Int64?
    public var messageID: Int64?
    /// Keyboard buttons: their text goes back with sendData.
    public var buttonText: String?
    public var startParam: String?
    /// Opening another app (or the same one again) replaces the open one.
    public var id = UUID()

    public init(botID: Int64, title: String, source: Source, url: String = "", conversationID: Int64? = nil, messageID: Int64? = nil, buttonText: String? = nil, startParam: String? = nil) {
        self.botID = botID
        self.title = title
        self.source = source
        self.url = url
        self.conversationID = conversationID
        self.messageID = messageID
        self.buttonText = buttonText
        self.startParam = startParam
    }
}

/// Bot commands matching what is typed after «/» (all of them when `draft` is nil: the menu button).
public func matchCommands(_ cmds: [BotCommand], draft: String?) -> [BotCommand] {
    guard let draft else { return cmds }
    guard draft.hasPrefix("/") else { return [] }
    let q = String(draft.dropFirst()).lowercased()
    guard q.allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_") }) else { return [] }
    return cmds.filter { $0.command.hasPrefix(q) }
}

/// The keyboard a bot left in the chat (the newest wins if there are several bots).
public func activeKeyboard(of bots: [BotInfo]) -> ChatKeyboard? {
    bots.compactMap(\.keyboard).max { $0.messageID < $1.messageID }
}
