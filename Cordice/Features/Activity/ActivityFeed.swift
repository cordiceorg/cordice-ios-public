import CordiceKit
import SwiftUI

/// «Ко мне» (the bell in «Чаты», Android `MentionsScreen`): mentions, replies to me and reactions
/// to my messages from groups and servers — never DMs, a DM is a chat of its own. New ones first
/// on a tinted background («Новое · N»), then «Реакции», then «Раньше».
struct MentionsView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        let activity = app.activity
        let all = activity.visible(isDirect: isDirect)
        let reactions = all.filter { $0.kind == .reaction }
        let fresh = all.filter { $0.fresh && $0.kind != .reaction }
        let older = all.filter { !$0.fresh && $0.kind != .reaction }
        List {
            if !activity.loaded {
                Group {
                    if let error = activity.error, !activity.isLoading {
                        EmptyStateView(symbol: "wifi.exclamationmark", title: "Не загрузилось", message: error, actionTitle: "Повторить") {
                            Task { await app.activity.load() }
                        }
                    } else {
                        ProgressView()
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 40)
                    }
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            } else if all.isEmpty {
                EmptyStateView(mascot: "think", title: "Здесь соберутся @упоминания", message: "Упоминания, ответы и реакции из групп и серверов")
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            } else {
                if !fresh.isEmpty {
                    label("Новое · \(fresh.count)")
                    ForEach(fresh) { row($0) }
                }
                if !reactions.isEmpty {
                    label("Реакции")
                    ForEach(reactions) { row($0) }
                }
                if !older.isEmpty {
                    label("Раньше")
                    ForEach(older) { row($0) }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Cd.n1)
        .navigationTitle("Ко мне")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text("Ко мне")
                        .font(.onest(16.5, .bold, relativeTo: .headline))
                        .foregroundStyle(Cd.ink)
                    Text("Упоминания, ответы и реакции")
                        .font(.onest(12, .medium, relativeTo: .caption))
                        .foregroundStyle(Cd.inkFaint)
                        .lineLimit(1)
                }
            }
        }
        .refreshable { await app.activity.load() }
        .task {
            await app.activity.load()
            app.activity.markRead()
        }
    }

    private func isDirect(_ conversationID: Int64) -> Bool {
        guard let chat = app.chats.chat(conversationID) else { return false }
        return chat.kind == .dm || chat.kind == .secret
    }

    private func label(_ text: String) -> some View {
        SectionLabel(text: text)
            .padding(.top, 10)
            .listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 4, trailing: 18))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    private func row(_ item: ActivityStore.Item) -> some View {
        Button {
            app.push(.chat(app.route(for: item.conversationID)))
        } label: {
            ActivityMentionRow(item: item)
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets(top: 2, leading: 8, bottom: 2, trailing: 8))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
    }
}

/// «Алина упомянул тебя в # общий», «Тимур ответил тебе», «Макс и ещё 2 · 🔥».
struct ActivityMentionRow: View {
    @Environment(AppModel.self) private var app
    let item: ActivityStore.Item

    var body: some View {
        let who = app.users.user(item.fromUserID)
        HStack(alignment: .top, spacing: 12) {
            Group {
                if let who {
                    Avatar(user: who, size: 44)
                } else {
                    Avatar(initials: RuFormat.initials(app.users.name(item.fromUserID)), tone: AvatarTone(paletteIndex: 7), size: 44)
                }
            }
            VStack(alignment: .leading, spacing: 2) {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    headline
                        .foregroundStyle(Cd.ink)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Text(RuFormat.listTime(item.date))
                        .font(.onest(12, .medium, relativeTo: .caption))
                        .monospacedDigit()
                        .foregroundStyle(Cd.inkFaint)
                }
                emojiText(sub, font: .onest(13.5, .regular, relativeTo: .footnote))
                    .foregroundStyle(Cd.inkFaint)
                    .lineLimit(2)
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 10)
        .background(
            item.fresh && item.kind != .reaction ? Cd.accentSoft.opacity(0.55) : Color.clear,
            in: RoundedRectangle(cornerRadius: 14, style: .continuous)
        )
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }

    /// `# name` when the message is in a server channel.
    private var channelName: String? { app.servers.channel(item.conversationID)?.channel.name }

    /// The chat or server the message is in.
    private var place: String {
        if let server = app.servers.channel(item.conversationID)?.server { return server.name }
        if let serverID = item.serverID, let server = app.servers.server(serverID) { return server.name }
        return app.chats.chat(item.conversationID)?.title ?? "Чат"
    }

    private var headline: Text {
        let name = app.users.name(item.fromUserID)
        let first = name.split(separator: " ").first.map(String.init) ?? name
        let regular = Font.onest(14.5, .regular, relativeTo: .subheadline)
        let bold = Font.onest(14.5, .bold, relativeTo: .subheadline)
        let who = Text(first).font(bold)
        switch item.kind {
        case .reaction:
            let more = item.others > 0 ? " и ещё \(item.others)" : ""
            return who + Text(more + " · ").font(regular) + emojiText(item.emoji ?? "❤️", font: regular)
        case .reply:
            return who + Text(" ответил тебе").font(regular)
        case .mention:
            return who + Text(" упомянул тебя в ").font(regular) + emojiText(channelName.map { "# \($0)" } ?? place, font: bold)
        }
    }

    private var sub: String {
        let m = item.message
        let text = m.text.isEmpty ? (m.attachment ?? "") : m.text.replacingOccurrences(of: "\n", with: " ")
        let quote = "«\(text)»"
        if item.kind == .reaction { return "на \(quote)" }
        let name = app.users.name(item.fromUserID)
        if channelName != nil || (item.kind == .reply && place != name) { return "\(quote) · \(place)" }
        return quote
    }
}
