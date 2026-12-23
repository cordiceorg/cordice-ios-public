import CordiceKit
import SwiftUI

/// Which calls the list shows (board «Звонки»): Все · Входящие · Исходящие · Пропущенные.
enum CallsFilter: Int, CaseIterable {
    case all
    case incoming
    case outgoing
    case missed

    var title: String {
        switch self {
        case .all: return "Все"
        case .incoming: return "Входящие"
        case .outgoing: return "Исходящие"
        case .missed: return "Пропущенные"
        }
    }
}

/// «Звонки»: Все · Входящие · Исходящие · Пропущенные; on «Все» who is in voice right now on my
/// servers, then recent calls (missed in red). A tap calls back; swipe for «Написать»; the context
/// menu has the rest.
struct CallsTab: View {
    @Environment(AppModel.self) private var app
    @State private var filter: CallsFilter = .all

    var body: some View {
        let calls = app.calls
        let entries: [Cordice_V1_CallHistoryEntry] = {
            switch filter {
            case .all: return calls.history
            case .incoming: return calls.history.filter { !$0.outgoing }
            case .outgoing: return calls.history.filter(\.outgoing)
            case .missed: return calls.history.filter(\.missed)
            }
        }()
        let live = liveRooms
        let missedCount = calls.history.filter(\.missed).count
        List {
            // Same chips as the chat folders: they scroll instead of squeezing on narrow phones.
            NavChips(
                items: CallsFilter.allCases.map { NavChip(id: $0.rawValue, title: $0.title, count: $0 == .missed ? missedCount : 0) },
                selected: Binding(get: { filter.rawValue }, set: { filter = CallsFilter(rawValue: $0) ?? .all })
            )
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            if filter == .all && !live.isEmpty {
                Section {
                    ForEach(live, id: \.channelID) { room in
                        CallsLiveRow(serverID: room.serverID, channelID: room.channelID, states: room.states)
                    }
                } header: {
                    SectionLabel(text: "Сейчас в голосе")
                }
            }
            if !entries.isEmpty {
                Section {
                    ForEach(entries, id: \.call.id) { entry in
                        CallsHistoryRow(entry: entry)
                    }
                } header: {
                    SectionLabel(text: "Недавние")
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Cd.n1)
        .overlay {
            if calls.historyLoaded && entries.isEmpty && (filter != .all || live.isEmpty) {
                switch filter {
                case .incoming:
                    EmptyStateView(symbol: "phone.arrow.down.left", title: "Входящих нет", message: "Звонки вам появятся здесь")
                case .outgoing:
                    EmptyStateView(symbol: "phone.arrow.up.right", title: "Исходящих нет", message: "Позвоните другу — звонок появится здесь")
                case .missed:
                    EmptyStateView(symbol: "checkmark.circle", title: "Пропущенных нет", message: "Если не успеете ответить, звонок появится здесь")
                case .all:
                    EmptyStateView(symbol: "phone", title: "Нет звонков", message: "Позвоните другу — история появится здесь")
                }
            } else if !calls.historyLoaded {
                ProgressView()
            }
        }
        .navigationTitle("Звонки")
        .refreshable {
            await app.calls.reloadHistory()
            for server in app.servers.servers { app.calls.loadVoiceStates(serverID: server.id) }
        }
        .task {
            if !calls.historyLoaded { await app.calls.reloadHistory() }
            for server in app.servers.servers { app.calls.loadVoiceStates(serverID: server.id) }
        }
        .onAppear { if app.tab == .calls { app.calls.markSeen() } }
        .onChange(of: calls.missedUnseen) { _, n in
            if n > 0 && app.tab == .calls { app.calls.markSeen() }
        }
        .onChange(of: app.servers.servers.count) { _, _ in
            for server in app.servers.servers { app.calls.loadVoiceStates(serverID: server.id) }
        }
    }

    private struct LiveRoom {
        var serverID: Int64
        var channelID: Int64
        var states: [Cordice_V1_VoiceState]
    }

    /// Voice channels of my servers with people in them, the busiest first.
    private var liveRooms: [LiveRoom] {
        app.calls.voiceStates.compactMap { channelID, states -> LiveRoom? in
            guard !states.isEmpty, let ref = app.servers.channel(channelID) else { return nil }
            return LiveRoom(serverID: ref.server.id, channelID: channelID, states: states)
        }
        .sorted { $0.states.count == $1.states.count ? $0.channelID < $1.channelID : $0.states.count > $1.states.count }
    }
}

/// «Сервер · канал», how long, who is there; «Войти» joins, a tap opens the server.
private struct CallsLiveRow: View {
    @Environment(AppModel.self) private var app
    var serverID: Int64
    var channelID: Int64
    var states: [Cordice_V1_VoiceState]

    var body: some View {
        let server = app.servers.server(serverID)
        let channel = app.servers.channel(channelID)?.channel
        let name = channel?.name ?? "голос"
        let here = app.calls.activeConversationID == channelID
        let since = Date(ms: states.map(\.joinedAtMs).min() ?? 0)
        let streamer = states.first(where: \.streaming).flatMap { app.users.user($0.userID) }
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                if let server {
                    Avatar(initials: RuFormat.initials(server.name), tone: server.tone, size: 36, square: true)
                }
                VStack(alignment: .leading, spacing: 2) {
                    Text("\(server?.name ?? "Сервер") · \(name)")
                        .font(.onest(15, .semibold, relativeTo: .headline))
                        .foregroundStyle(Cd.ink)
                        .lineLimit(1)
                    HStack(spacing: 5) {
                        Image(systemName: "speaker.wave.2.fill").font(.system(size: 11))
                        Text(since, style: .timer).monospacedDigit()
                        if let streamer {
                            Text("· \(streamer.name) стримит").lineLimit(1)
                        }
                    }
                    .font(.onest(12.5, .medium, relativeTo: .caption))
                    .foregroundStyle(Cd.success)
                }
            }
            HStack(spacing: 10) {
                HStack(spacing: -8) {
                    ForEach(states.prefix(4), id: \.userID) { s in
                        Group {
                            if let u = app.users.user(s.userID) {
                                Avatar(user: u, size: 30)
                            } else {
                                Avatar(initials: "…", tone: AvatarTone(paletteIndex: 7), size: 30)
                            }
                        }
                        .padding(2)
                        .background(Cd.n3, in: Circle())
                    }
                }
                Text("\(states.count) \(RuFormat.plural(states.count, "участник", "участника", "участников"))")
                    .font(.onest(13, .medium, relativeTo: .footnote))
                    .foregroundStyle(Cd.inkMuted)
                Spacer()
                Button(here ? "Вы здесь" : "Войти") {
                    if here {
                        app.calls.openActive()
                    } else {
                        app.calls.joinVoiceChannel(serverID: serverID, channelID: channelID, name: name)
                    }
                }
                .font(.onest(14, .semibold, relativeTo: .subheadline))
                .buttonStyle(.borderedProminent)
                .tint(Cd.success)
            }
        }
        .padding(12)
        .background(
            LinearGradient(colors: [Cd.success.opacity(0.13), Cd.n3], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 20, style: .continuous)
        )
        .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).stroke(Cd.success.opacity(0.26), lineWidth: 1))
        .contentShape(Rectangle())
        .onTapGesture { app.openServer(serverID) }
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        .listRowInsets(EdgeInsets(top: 4, leading: 12, bottom: 4, trailing: 12))
        .onAppear { app.users.ensure(states.map(\.userID)) }
    }
}

/// One call: who, ↙ / ↗ (red when missed), what and how long, when. A tap calls back.
private struct CallsHistoryRow: View {
    @Environment(AppModel.self) private var app
    var entry: Cordice_V1_CallHistoryEntry

    var body: some View {
        let c = entry.call
        let chat = app.chats.chat(c.conversationID)
        let title = entry.hasTitle && !entry.title.isEmpty ? entry.title
            : (entry.hasPeer ? UserInfo(entry.peer).name : (chat?.title ?? "Чат"))
        Button {
            app.calls.startCall(conversationID: c.conversationID, video: c.video)
        } label: {
            HStack(spacing: 12) {
                avatar(title: title, chat: chat)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(title)
                            .font(.onest(16, .semibold, relativeTo: .headline))
                            .foregroundStyle(entry.missed ? Cd.danger : Cd.ink)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text(RuFormat.listTime(Date(ms: c.startedAtMs)))
                            .font(.onest(12, .medium, relativeTo: .caption))
                            .foregroundStyle(Cd.inkFaint)
                    }
                    HStack(spacing: 5) {
                        Image(systemName: entry.outgoing ? "arrow.up.right" : "arrow.down.left")
                            .font(.system(size: 12, weight: .bold))
                            .foregroundStyle(entry.missed ? Cd.danger : Cd.success)
                        Text(subtitle(chat: chat))
                            .font(.cdSubhead)
                            .foregroundStyle(Cd.inkFaint)
                            .lineLimit(1)
                    }
                }
                Image(systemName: c.video ? "video.fill" : "phone.fill")
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(Cd.accentInk)
                    .frame(width: 38, height: 38)
                    .background(Cd.accentSoft, in: Circle())
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(title), \(subtitle(chat: chat))")
        .accessibilityHint("Перезвонить")
        .listRowBackground(Color.clear)
        .listRowSeparator(.hidden)
        .swipeActions(edge: .trailing) {
            Button {
                app.openChat(c.conversationID)
            } label: {
                Label("Написать", systemImage: "bubble.left.fill")
            }
            .tint(Cd.accent)
        }
        .contextMenu {
            Button {
                app.calls.startCall(conversationID: c.conversationID, video: false)
            } label: {
                Label("Позвонить", systemImage: "phone")
            }
            Button {
                app.calls.startCall(conversationID: c.conversationID, video: true)
            } label: {
                Label("Видеозвонок", systemImage: "video")
            }
            Button {
                app.openChat(c.conversationID)
            } label: {
                Label("Написать", systemImage: "bubble.left")
            }
            if !entry.isGroup && entry.hasPeer {
                Button {
                    app.push(.user(entry.peer.id, conversationID: c.conversationID))
                } label: {
                    Label("Профиль", systemImage: "person.crop.circle")
                }
            }
        }
    }

    @ViewBuilder
    private func avatar(title: String, chat: ChatSummary?) -> some View {
        if entry.hasPeer && !entry.isGroup {
            Avatar(user: UserInfo(entry.peer), size: 48)
        } else if let chat {
            Avatar(chat: chat, size: 48)
        } else {
            Avatar(initials: RuFormat.initials(title), tone: AvatarTone(paletteIndex: 7), size: 48)
        }
    }

    /// «Пропущенный», «Отклонён», «Видео · 12 мин»…
    private func subtitle(chat: ChatSummary?) -> String {
        let c = entry.call
        let what: String
        if entry.missed {
            what = "Пропущенный"
        } else if c.endReason == .declined {
            what = "Отклонён"
        } else if c.endReason == .busy {
            what = "Занято"
        } else if entry.outgoing && (c.endReason == .missed || c.endReason == .cancelled) {
            what = "Без ответа"
        } else if c.video {
            what = "Видео"
        } else if entry.isGroup {
            let n = chat?.memberCount ?? 0
            what = n > 0 ? "Групповой · \(n) участн." : "Групповой"
        } else {
            what = entry.outgoing ? "Исходящий" : "Входящий"
        }
        let seconds = Int((entry.hasDurationMs ? entry.durationMs : 0) / 1000)
        return seconds > 0 ? "\(what) · \(Self.durationText(seconds))" : what
    }

    private static func durationText(_ s: Int) -> String {
        if s >= 3600 { return "\(s / 3600) ч \(s / 60 % 60) мин" }
        if s >= 60 { return "\(s / 60) мин" }
        return "\(s) с"
    }
}
