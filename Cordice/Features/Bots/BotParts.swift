import CordiceKit
import SwiftUI
import UIKit

// Layer 12 (cordice-docs/bots.md): what a chat with bots shows — buttons under messages, the empty-chat card
// and «Начать», the menu button, «/» commands and the reply keyboard. Android `ui/bots/BotParts.kt`.

/// The chat's bots for the composer: commands, the menu button, the keyboard.
struct ChatBotBar: Equatable {
    let conversationID: Int64
    let bots: [BotInfo]
    let folded: Bool

    var commands: [BotCommand] { bots.flatMap(\.commands) }
    var keyboard: ChatKeyboard? { activeKeyboard(of: bots) }
    var reply: ReplyKeyboard? { keyboard?.replyKeyboard }
    /// The bot whose menu button opens its Mini App, with the button.
    var app: (bot: BotInfo, text: String, url: String)? {
        for b in bots { if case .webApp(let text, let url) = b.menu { return (b, text, url) } }
        return nil
    }
    /// The reply keyboard is up (instead of the system one).
    var keyboardOpen: Bool { reply != nil && !folded }

    static func == (a: ChatBotBar, b: ChatBotBar) -> Bool {
        a.conversationID == b.conversationID && a.bots == b.bots && a.folded == b.folded
    }
}

extension AppModel {
    /// A bot's name for headers and dialogs.
    func botName(_ id: Int64?) -> String {
        guard let id, let u = users.user(id) else { return "Бот" }
        return u.name.isEmpty ? (u.username.isEmpty ? "Бот" : u.username) : u.name
    }

    /// A bot's @username («через @бот»).
    func botHandle(_ id: Int64) -> String {
        guard let u = users.user(id), !u.username.isEmpty else { return "бот" }
        return u.username
    }

    /// The first time a bot's Mini App opens, «{name} — стороннее приложение» asks first;
    /// after «Открыть» that app opens straight away.
    func openMiniApp(_ request: MiniAppRequest) {
        // The official mark, terms and privacy for the window and the first-open notice.
        bots.loadProfile(request.botID)
        if MiniAppConsent.acknowledged(request.botID) {
            miniApp = request
        } else {
            miniAppNotice = request
        }
    }

    /// «Открыть» on the first-open notice.
    func confirmMiniApp(_ request: MiniAppRequest) {
        MiniAppConsent.acknowledge(request.botID)
        miniAppNotice = nil
        miniApp = request
    }
}

/// The words of the first-open notice: whose app it is (third party or partner) and what it receives.
enum MiniAppNoticeText {
    static func title(_ r: MiniAppRequest, profile: BotInfo?) -> String {
        profile?.official == true ? "\(r.title) — сервис партнёра" : "\(r.title) — стороннее приложение"
    }

    static func message(_ r: MiniAppRequest, profile: BotInfo?) -> String {
        let official = profile?.official == true
        var s = official
            ? "«\(r.title)» работает отдельно от Cordice, по своим условиям. Открывая его, вы передаёте ему имя, @username и id"
            : "Оно получит ваше имя, @username и id"
        s += r.source == .attachMenu ? ", а в личном чате — имя и id собеседника." : "."
        s += " Номер телефона и почту — не получит."
        if !official { s += " Cordice не проверяет сторонние приложения." }
        return s
    }

    /// Only https links from a bot's settings are offered.
    static func link(_ s: String?) -> URL? {
        guard let s, let u = URL(string: s), u.scheme == "https" else { return nil }
        return u
    }
}

/// Mini Apps the person agreed to open (by bot id), kept on this device.
enum MiniAppConsent {
    private static let key = "cordice.miniApp.acknowledged"

    static func acknowledged(_ botID: Int64) -> Bool {
        (UserDefaults.standard.stringArray(forKey: key) ?? []).contains(String(botID))
    }

    static func acknowledge(_ botID: Int64) {
        var list = UserDefaults.standard.stringArray(forKey: key) ?? []
        guard !list.contains(String(botID)) else { return }
        list.append(String(botID))
        UserDefaults.standard.set(list, forKey: key)
    }
}

/// Buttons under a bot's message: a press goes to the bot and its answer comes back as a toast /
/// dialog / link; links ask first; Mini App buttons open the app; «copy» buttons copy.
struct ChatInlineKeyboard: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    let message: ChatMessage
    let keyboard: InlineKeyboard

    @State private var busy: String?
    @State private var alert: String?
    @State private var link: String?

    var body: some View {
        VStack(spacing: 4) {
            ForEach(Array(keyboard.enumerated()), id: \.offset) { i, row in
                HStack(spacing: 4) {
                    ForEach(Array(row.enumerated()), id: \.offset) { j, b in
                        button(b, key: "\(i):\(j)")
                    }
                }
            }
        }
        .frame(maxWidth: 300)
        .alert(app.botName(message.botID), isPresented: Binding(get: { alert != nil }, set: { if !$0 { alert = nil } })) {
            Button("ОК", role: .cancel) {}
        } message: {
            Text(alert ?? "")
        }
        .alert("Открыть ссылку?", isPresented: Binding(get: { link != nil }, set: { if !$0 { link = nil } }), presenting: link) { url in
            Button("Отмена", role: .cancel) {}
            Button("Открыть") { if let u = URL(string: url) { openURL(u) } }
        } message: { url in
            Text(url)
        }
        .sensoryFeedback(.selection, trigger: busy)
    }

    private func button(_ b: InlineButton, key: String) -> some View {
        Button {
            press(b, key: key)
        } label: {
            HStack(spacing: 6) {
                emojiText(b.text, font: .onest(14, .semibold, relativeTo: .subheadline), size: 14)
                    .foregroundStyle(Cd.ink)
                    .lineLimit(1)
                if busy == key {
                    ProgressView().controlSize(.mini).tint(Cd.accentInk)
                } else if let symbol = symbol(b.action) {
                    Image(systemName: symbol)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Cd.inkFaint)
                }
            }
            .padding(.horizontal, 10)
            .frame(maxWidth: .infinity, minHeight: 40)
            .background(Cd.n3, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(message.isLocal || (busy != nil && busy != key))
    }

    private func symbol(_ a: InlineAction) -> String? {
        switch a {
        case .url: return "arrow.up.right"
        case .webApp: return "square.grid.2x2"
        case .copy: return "doc.on.doc"
        case .callback: return nil
        }
    }

    private func press(_ b: InlineButton, key: String) {
        let botID = message.botID ?? 0
        switch b.action {
        case .callback(let data):
            guard busy == nil else { return }
            busy = key
            let bots = app.bots
            Task {
                do {
                    let a = try await bots.press(message.conversationID, messageID: message.id, data: data)
                    if let t = a.text, a.alert { alert = t } else if let t = a.text { app.showToast(t, symbol: "bubble.left.fill") }
                    if let u = a.url { link = u }
                } catch {
                    app.showToast(userMessage(for: error), error: true)
                }
                busy = nil
            }
        case .url(let u):
            link = u
        case .webApp(let u):
            app.openMiniApp(MiniAppRequest(botID: botID, title: app.botName(botID), source: .inline, url: u, conversationID: message.conversationID, messageID: message.id))
        case .copy(let t):
            UIPasteboard.general.string = t
            app.showToast("Скопировано")
        }
    }
}

/// The empty chat with a bot: who it is and what it does (its description).
struct BotIntroView: View {
    @Environment(AppModel.self) private var app
    let botID: Int64
    let info: BotInfo?

    var body: some View {
        VStack(spacing: 10) {
            if let u = app.users.user(botID) {
                Avatar(user: u, size: 72)
            }
            emojiText(app.botName(botID), font: .onest(19, .bold, relativeTo: .title3), size: 19)
                .foregroundStyle(Cd.ink)
            Text(info?.description.isEmpty == false ? info!.description : "Нажмите «Начать», чтобы бот ответил.")
                .font(.cdSubhead)
                .foregroundStyle(Cd.inkMuted)
                .multilineTextAlignment(.center)
        }
        .padding(30)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Instead of the composer in an empty chat with a bot: «Начать» sends /start.
struct BotStartBar: View {
    var onStart: () -> Void

    var body: some View {
        Button(action: onStart) {
            Text("Начать")
                .font(.cdHeadline)
                .frame(maxWidth: .infinity, minHeight: 50)
        }
        .buttonStyle(.glassProminent)
        .tint(Cd.accent)
    }
}

/// The menu button left of the input: the bot's main Mini App, or the commands list.
struct BotMenuButtonView: View {
    @Environment(AppModel.self) private var app
    let bar: ChatBotBar
    let commandsOpen: Bool
    var onCommands: () -> Void

    var body: some View {
        if let a = bar.app {
            Button {
                app.openMiniApp(MiniAppRequest(botID: a.bot.botID, title: app.botName(a.bot.botID), source: .menu, url: a.url, conversationID: bar.conversationID))
            } label: {
                HStack(spacing: 6) {
                    Image(systemName: "square.grid.2x2.fill").font(.system(size: 13, weight: .semibold))
                    Text(a.text.isEmpty ? "Открыть" : a.text)
                        .font(.onest(14.5, .semibold, relativeTo: .subheadline))
                        .lineLimit(1)
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(maxWidth: 150, minHeight: 44)
            }
            .buttonStyle(.plain)
            .cdGlass(Capsule(), tint: Cd.accent, interactive: true)
            .accessibilityLabel(a.text)
        } else if !bar.commands.isEmpty {
            // A slash, not an icon: it is what the commands start with.
            Button(action: onCommands) {
                Text("/")
                    .font(.onest(20, .bold, relativeTo: .title3))
                    .foregroundStyle(commandsOpen ? Cd.accentInk : Cd.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .cdGlass(Circle(), tint: commandsOpen ? Cd.accentSoft : nil, interactive: true)
            .accessibilityLabel("Команды бота")
        }
    }
}

/// Bot commands for «/» and the menu button: tap one to send it.
struct BotCommandList: View {
    let commands: [BotCommand]
    var onPick: (BotCommand) -> Void

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                ForEach(commands) { c in
                    Button {
                        onPick(c)
                    } label: {
                        HStack(spacing: 10) {
                            Text("/\(c.command)")
                                .font(.onest(15, .semibold, relativeTo: .body))
                                .foregroundStyle(Cd.accentInk)
                            emojiText(c.description, font: .onest(14, relativeTo: .subheadline), size: 14)
                                .foregroundStyle(Cd.inkFaint)
                                .lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 14)
                        .padding(.vertical, 10)
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(maxHeight: 260)
        .fixedSize(horizontal: false, vertical: true)
        .cdGlassPanel(radius: 20)
    }
}

/// The bot's keyboard instead of the usual one: a text button sends its text, a Mini App button opens it.
struct ReplyKeyboardPanel: View {
    @Environment(AppModel.self) private var app
    let conversationID: Int64
    let keyboard: ReplyKeyboard
    /// The system keyboard's height: a keyboard without «resize» takes it.
    let height: CGFloat
    var onSend: (String) -> Void

    var body: some View {
        let tall = !keyboard.resize
        let n = CGFloat(max(1, keyboard.rows.count))
        let rowH = tall ? min(72, max(44, (height - 16 - 6 * (n - 1)) / n)) : 46
        ScrollView {
            VStack(spacing: 6) {
                ForEach(Array(keyboard.rows.enumerated()), id: \.offset) { _, row in
                    HStack(spacing: 6) {
                        ForEach(Array(row.enumerated()), id: \.offset) { _, b in
                            Button {
                                press(b)
                            } label: {
                                HStack(spacing: 6) {
                                    if b.webAppURL != nil {
                                        Image(systemName: "square.grid.2x2").font(.system(size: 13, weight: .semibold)).foregroundStyle(Cd.accentInk)
                                    }
                                    emojiText(b.text, font: .onest(14.5, .medium, relativeTo: .subheadline), size: 14.5)
                                        .foregroundStyle(Cd.ink)
                                        .lineLimit(2)
                                        .multilineTextAlignment(.center)
                                }
                                .padding(.horizontal, 8)
                                .frame(maxWidth: .infinity, minHeight: rowH, maxHeight: rowH)
                                .background(Cd.n4, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .contentShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            .padding(8)
        }
        .scrollBounceBehavior(.basedOnSize)
        .frame(height: tall ? height : min(320, (rowH + 6) * n + 10))
        .frame(maxWidth: .infinity)
        .background { Cd.n2.ignoresSafeArea(.container, edges: .bottom) }
        .sensoryFeedback(.selection, trigger: keyboard.messageID)
    }

    private func press(_ b: KeyboardButton) {
        if let url = b.webAppURL {
            app.openMiniApp(MiniAppRequest(botID: keyboard.botID, title: app.botName(keyboard.botID), source: .keyboard, url: url, conversationID: conversationID, buttonText: b.text))
        } else {
            onSend(b.text)
        }
        if keyboard.oneTime { app.bots.fold(conversationID, true) }
    }
}

/// A bot's card on a message (`MessageRegular.card`): e.g. «Перевод · 25 USDT · Готово». The text of
/// the message is its fallback for clients without cards, so the card replaces it in the bubble.
struct ChatBotCard: View {
    let card: BotCard
    let onAccent: Bool

    private var captionColor: Color {
        if onAccent { return Color.white.opacity(0.8) }
        switch card.style {
        case "success": return Cd.success
        case "warning": return Cd.warn
        case "danger": return Cd.danger
        default: return Cd.inkFaint
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if let title = card.title {
                Text(title)
                    .font(.onest(13, .medium, relativeTo: .footnote))
                    .foregroundStyle(onAccent ? Color.white.opacity(0.8) : Cd.inkFaint)
                    .lineLimit(1)
            }
            Text(card.value)
                .font(.onest(26, .bold, relativeTo: .title))
                .monospacedDigit()
                .foregroundStyle(onAccent ? Color.white : Cd.ink)
                .lineLimit(2)
            if let caption = card.caption {
                Text(caption)
                    .font(.onest(14, .medium, relativeTo: .subheadline))
                    .foregroundStyle(captionColor)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
    }
}
