import CordiceKit
import SwiftUI

/// One chat of the list (Android `ChatRow`): avatar with presence, the name, time, the last
/// message (with its author in groups) or who is typing, the unread / @ badge or my read ticks.
struct ChatsChatRow: View {
    @Environment(AppModel.self) private var app
    let chat: ChatSummary

    var body: some View {
        let unread = chat.unreadCount > 0
        HStack(spacing: 12) {
            Avatar(chat: chat, size: 52, presence: chat.isSaved ? nil : app.users.status(chat.peer?.id))
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 5) {
                    if chat.e2ee || chat.kind == .secret {
                        Image(systemName: "lock.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Cd.success)
                    }
                    // One weight for every name, as in Telegram: the badge says «unread», not the font.
                    emojiText(chat.title, font: .onest(16, .semibold, relativeTo: .headline))
                        .foregroundStyle(chat.isMuted ? Cd.inkMuted : Cd.ink)
                        .lineLimit(1)
                    if chat.peer?.isBot == true, !chat.isSaved { Tag(text: "бот") }
                    if chat.peer?.isSystem == true, !chat.isSaved { Tag(text: "Cordice") }
                    if chat.isMuted {
                        Image(systemName: "bell.slash.fill")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Cd.inkFaint)
                            .accessibilityLabel("Без звука")
                    }
                    Spacer(minLength: 8)
                    Text(RuFormat.listTime(chat.sortDate))
                        .font(.onest(13, .medium, relativeTo: .caption))
                        .monospacedDigit()
                        .foregroundStyle(Cd.inkFaint)
                        // A long name truncates, never the time.
                        .fixedSize()
                }
                HStack(alignment: .center, spacing: 8) {
                    preview
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    trailing
                }
            }
        }
        .frame(minHeight: 72)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var trailing: some View {
        if chat.mentionCount > 0 {
            UnreadBadge(count: 0, mention: true)
        } else if chat.unreadCount > 0 && chat.isMuted && chat.importantCount > 0 {
            // Layer 18: a muted chat stays grey, its important posts stand out.
            HStack(spacing: 4) {
                Image(systemName: "bell.fill").font(.system(size: 12)).foregroundStyle(Cd.accentInk)
                UnreadBadge(count: chat.importantCount)
            }
            .accessibilityLabel("Важных постов: \(chat.importantCount)")
        } else if chat.unreadCount > 0 {
            UnreadBadge(count: chat.unreadCount, muted: chat.isMuted)
        } else if let message = chat.lastMessage, isMine(message), !message.isLocal, !message.isService, !chat.isSaved {
            ChatsReadTicks(read: chat.readOutboxMaxID >= message.id)
        }
    }

    private func isMine(_ message: ChatMessage) -> Bool {
        message.authorID != nil && message.authorID == app.connection.myUserID
    }

    /// «печатает…» in accent; «Черновик: …»; «Вы: …» / «Алина: …» before the text in groups; emoji as Twemoji.
    private var preview: Text {
        let font = Font.onest(15, .regular, relativeTo: .subheadline)
        if let typing = app.chats.typingText(for: chat.id, isGroup: !ChatsTab.isDirect(chat)) {
            return Text(typing).font(font).foregroundStyle(Cd.accentInk)
        }
        // As in Telegram: what I typed and did not send, «Черновик:» in red.
        if let draft = app.drafts.text(chat.id) {
            let line = draft.split(whereSeparator: \.isNewline).joined(separator: " ")
            return emojiText("Черновик: ", font: font).foregroundStyle(Cd.danger)
                + emojiText(line, font: font).foregroundStyle(Cd.inkFaint)
        }
        guard let message = chat.lastMessage else {
            let empty = chat.isSaved ? "Сохраняйте сюда сообщения, фото и ссылки" : (chat.subtitle ?? " ")
            return emojiText(empty, font: font).foregroundStyle(Cd.inkFaint)
        }
        let who: String?
        if isMine(message) && !message.isService && !chat.isSaved {
            who = "Вы"
        } else if !ChatsTab.isDirect(chat) && !message.isService, let author = message.authorID {
            who = app.users.name(author).split(separator: " ").first.map(String.init)
        } else {
            who = nil
        }
        let body = emojiText(message.preview.isEmpty ? "Сообщение" : message.preview, font: font).foregroundStyle(Cd.inkFaint)
        guard let who else { return body }
        return emojiText("\(who): ", font: font).foregroundStyle(Cd.inkMuted) + body
    }
}

/// ✓ sent, ✓✓ read by the other side — after my last message.
struct ChatsReadTicks: View {
    var read: Bool

    var body: some View {
        HStack(spacing: -6) {
            Image(systemName: "checkmark")
            if read { Image(systemName: "checkmark") }
        }
        .font(.system(size: 11.5, weight: .bold))
        .foregroundStyle(Cd.accentInk)
        .accessibilityLabel(read ? "Прочитано" : "Отправлено")
    }
}

/// A server in the list (Android `ServerRow`): hot channels as tags, people in voice, badges.
struct ChatsServerRow: View {
    @Environment(AppModel.self) private var app
    let server: ServerItem
    var lastActivity: Date?

    var body: some View {
        let mentions = server.channels.reduce(0) { $0 + $1.mentionCount }
        let unread = server.unreadCount
        let quiet = mentions == 0 && unread == 0
        HStack(spacing: 12) {
            Avatar(initials: server.initials, tone: server.tone, size: 52, square: true)
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    emojiText(server.name, font: .onest(16, quiet ? .semibold : .bold, relativeTo: .headline))
                        .foregroundStyle(quiet ? Cd.inkMuted : Cd.ink)
                        .lineLimit(1)
                    Spacer(minLength: 8)
                    if let lastActivity {
                        Text(RuFormat.listTime(lastActivity))
                            .font(.onest(12.5, .medium, relativeTo: .caption))
                            .monospacedDigit()
                            .foregroundStyle(Cd.inkFaint)
                            .fixedSize()
                    }
                }
                HStack(spacing: 8) {
                    tags.frame(maxWidth: .infinity, alignment: .leading)
                    if mentions > 0 {
                        UnreadBadge(count: 0, mention: true)
                    } else if unread > 0 {
                        UnreadBadge(count: unread, muted: true)
                    }
                }
            }
        }
        .frame(minHeight: 72)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var tags: some View {
        let textual = server.channels.filter(\.isTextual)
        let hot = textual
            .filter { $0.mentionCount > 0 || $0.unreadCount > 0 }
            .sorted { ($0.mentionCount, $0.unreadCount) > ($1.mentionCount, $1.unreadCount) }
        let rooms = server.channels.filter { $0.kind == .voice || $0.kind == .stage }
        let voice = rooms.reduce(0) { $0 + (app.calls.voiceStates[$1.id]?.count ?? 0) }
        // Only voice going on: «Night Drive · 6»; next to hot channels just the count.
        let busiest = rooms.max { (app.calls.voiceStates[$0.id]?.count ?? 0) < (app.calls.voiceStates[$1.id]?.count ?? 0) }
        let shown = Array(hot.prefix(voice > 0 ? 2 : 3))
        if shown.isEmpty && voice == 0 {
            Text("\(server.memberCount) участн. · \(textual.count) канал.")
                .font(.onest(14.5, .regular, relativeTo: .subheadline))
                .foregroundStyle(Cd.inkFaint)
                .lineLimit(1)
        } else {
            HStack(spacing: 5) {
                ForEach(shown) { channel in
                    if channel.mentionCount > 0 {
                        Tag(text: "# \(channel.name) @", color: Cd.pulse, background: Cd.pulseSoft)
                    } else {
                        Tag(text: "# \(channel.name) \(channel.unreadCount)", color: Cd.inkMuted, background: Cd.n4)
                    }
                }
                if voice > 0 {
                    let room = shown.isEmpty ? busiest?.name : nil
                    Tag(text: room.map { "\($0) · \(voice)" } ?? "\(voice)", color: Cd.success, background: Cd.successSoft, symbol: "speaker.wave.2.fill")
                }
            }
            .lineLimit(1)
        }
    }
}

/// A small label: «бот», «# общий 3», people in voice.
struct Tag: View {
    var text: String
    var color: Color = Cd.accentInk
    var background: Color = Cd.accentSoft
    var symbol: String? = nil

    var body: some View {
        HStack(spacing: 3) {
            if let symbol {
                Image(systemName: symbol).font(.system(size: 9.5, weight: .bold))
            }
            Text(text)
                .font(.onest(11.5, .semibold, relativeTo: .caption2))
                .lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(background, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}

/// The long-press preview of a chat: who it is and the last message.
struct ChatsPreviewCard: View {
    let chat: ChatSummary
    var status: String?
    /// Shown until the recent messages arrive (the last message of the row).
    var lines: [String]
    var presence: Cordice_V1_PresenceStatus?
    var myID: Int64?
    var client: RpcClient
    var users: UserDirectory

    @State private var recent: [ChatMessage]?

    private var direct: Bool { chat.kind == .dm || chat.kind == .secret }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 12) {
                Avatar(chat: chat, size: 44, presence: presence)
                VStack(alignment: .leading, spacing: 2) {
                    emojiText(chat.title, font: .cdHeadline)
                        .foregroundStyle(Cd.ink)
                        .lineLimit(1)
                    if let status {
                        Text(status)
                            .font(.cdFootnote)
                            .foregroundStyle(Cd.inkFaint)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            if let recent, !recent.isEmpty {
                // Opens at the newest message; scroll up for older ones.
                ScrollView {
                  VStack(spacing: 5) {
                    ForEach(recent) { message in
                        if message.isService || message.call != nil {
                            ChatServiceLine(message: message).padding(.vertical, -3)
                        } else {
                            bubble(message)
                        }
                    }
                  }
                }
                .defaultScrollAnchor(.bottom)
                .scrollBounceBehavior(.basedOnSize)
                .frame(maxHeight: 440)
            } else if recent == nil, !lines.isEmpty {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in
                    emojiText(line, font: .cdCallout)
                        .foregroundStyle(Cd.ink)
                        .lineLimit(6)
                        .padding(.horizontal, 12)
                        .padding(.vertical, 8)
                        .background(Cd.n3, in: RoundedRectangle(cornerRadius: Cd.Radius.bubble, style: .continuous))
                }
            } else {
                Text("Сообщений пока нет")
                    .font(.cdSubhead)
                    .foregroundStyle(Cd.inkFaint)
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Cd.n1, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
        .task(id: chat.lastMessageID) { await load() }
        .task {
            // Safety net if the list update lags behind: re-read every few seconds while open.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                await load()
            }
        }
    }

    /// Like the bubble in the chat: author, voice player or text with the time and ticks in the corner.
    private func bubble(_ message: ChatMessage) -> some View {
        let mine = message.authorID != nil && message.authorID == myID
        let who = (mine || direct || message.isService) ? nil : users.name(message.authorID)
        let read = mine && !message.isLocal && chat.readOutboxMaxID >= message.id
        let tint: Color = mine ? Color.white.opacity(0.75) : Cd.inkFaint
        let audio = message.media.flatMap { ($0.kind == .voice || $0.kind == .audio) ? $0 : nil }
        let body = message.text.trimmingCharacters(in: .whitespacesAndNewlines)
        // Photos, files…: the label («Фото», «Файл · report.pdf») stands in for the content.
        let text = audio != nil ? body : [message.attachment, body].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
        return HStack(spacing: 0) {
            if mine { Spacer(minLength: 40) }
            VStack(alignment: .leading, spacing: 4) {
                if let who {
                    Text(who)
                        .font(.cdCaption)
                        .foregroundStyle(Cd.accentInk)
                        .lineLimit(1)
                }
                if let audio {
                    ChatVoiceContent(message: message, media: audio, onAccent: mine)
                }
                if !text.isEmpty {
                    ZStack(alignment: .bottomTrailing) {
                        Text("\(emojiText(text, font: .cdCallout))\(Text(ChatMessageMeta.placeholder(message, mine: mine)).font(.onest(11, .medium)).foregroundStyle(Color.clear))")
                            .foregroundStyle(mine ? Color.white : Cd.ink)
                            .fixedSize(horizontal: false, vertical: true)
                        if audio == nil {
                            ChatMessageMeta(message: message, mine: mine, read: read, tint: tint).offset(y: 1)
                        }
                    }
                }
                if audio != nil {
                    ChatMessageMeta(message: message, mine: mine, read: read, tint: tint)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(mine ? Cd.bubbleOut : Cd.bubbleIn, in: RoundedRectangle(cornerRadius: Cd.Radius.bubble, style: .continuous))
            if !mine { Spacer(minLength: 40) }
        }
    }

    /// Reads history only: opening the preview never marks the chat as read.
    private func load() async {
        do {
            let page = try await client.getHistory(conversationID: chat.id, limit: 40)
            let list = page.messages.compactMap { ChatMessage($0) }.filter { $0.threadRootID == nil }.sorted { $0.id < $1.id }
            users.ensure(list.compactMap(\.authorID))
            recent = Array(list.suffix(40))
        } catch {
            recent = nil
        }
    }
}

struct ChatsPressAction: Identifiable {
    var title: String
    var symbol: String
    var destructive = false
    var run: () -> Void
    var id: String { title }
}

/// Long-press on a chat: a dimmed screen, the scrollable preview and the actions under it.
struct ChatsPressOverlay: View {
    var card: ChatsPreviewCard
    var actions: [ChatsPressAction]
    var dismiss: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.55)
                .background(.ultraThinMaterial)
                .ignoresSafeArea()
                .onTapGesture(perform: dismiss)
            VStack(alignment: .leading, spacing: 10) {
                card
                    .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                VStack(spacing: 0) {
                    ForEach(actions) { a in
                        if a.destructive { Divider().padding(.horizontal, 16) }
                        Button {
                            dismiss()
                            a.run()
                        } label: {
                            HStack(spacing: 14) {
                                Image(systemName: a.symbol).frame(width: 24)
                                Text(a.title)
                                Spacer(minLength: 0)
                            }
                            .font(.cdBody)
                            .foregroundStyle(a.destructive ? Cd.danger : Cd.ink)
                            .padding(.horizontal, 18)
                            .frame(height: 46)
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .frame(width: 250)
                .background(Cd.n2, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
            }
            .padding(.horizontal, 20)
        }
    }
}
