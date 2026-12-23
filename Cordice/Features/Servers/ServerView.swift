import CordiceKit
import SwiftUI

/// A server (MF-Servers · 02): the header, «Сервер готов» while the owner is still alone, who is
/// in voice now, channels by category with unread / mention marks, voice rooms with the people
/// inside, «Дальше с новым». The toolbar menu: Пригласить · Уведомления · Настройки, Создать
/// канал / категорию, Мой профиль на сервере, Пожаловаться, Покинуть сервер.
struct ServerView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let serverID: Int64

    @State private var showInvite = false
    @State private var showNotify = false
    @State private var showProfile = false
    @State private var showSearch = false
    @State private var showMembers = false
    @State private var showNewChannel = false
    @State private var askCategory = false
    @State private var categoryName = ""
    @State private var confirmLeave = false
    @State private var showReport = false
    @State private var joinedVoice = 0

    var body: some View {
        Group {
            if let server = app.servers.server(serverID) {
                content(server)
            } else if !app.servers.loaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                EmptyStateView(mascot: "think", title: "Сервер недоступен", message: "Возможно, вас убрали с сервера или его удалили")
            }
        }
        .background(Cd.n1)
        .task(id: serverID) {
            _ = try? await app.calls.loadVoiceStates(serverID: serverID)
        }
        .navigationDestination(isPresented: $showMembers) {
            ServerMembersView(serverID: serverID)
        }
        .navigationDestination(isPresented: $showNotify) {
            ServerNotifyPage(serverID: serverID)
        }
        .navigationDestination(isPresented: $showProfile) {
            ServerProfilePage(serverID: serverID)
        }
        .sheet(isPresented: $showInvite) {
            ServerInviteSheet(serverID: serverID, serverName: app.servers.server(serverID)?.name ?? "")
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showNewChannel) {
            NewServerChannelSheet(
                serverID: serverID,
                categories: (app.servers.full(serverID)?.categories ?? []).sorted { $0.position < $1.position }
            )
        }
        .sheet(isPresented: $showSearch) {
            ServerSearchSheet(serverID: serverID)
        }
        .alert("Новая категория", isPresented: $askCategory) {
            TextField("Название", text: $categoryName)
            Button("Создать") { createCategory() }
            Button("Отмена", role: .cancel) {}
        }
        .confirmationDialog(
            "Покинуть «\(app.servers.server(serverID)?.name ?? "сервер")»?",
            isPresented: $confirmLeave, titleVisibility: .visible
        ) {
            Button("Покинуть", role: .destructive) { leave() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Вернуться можно только по новому приглашению. Ваши сообщения останутся.")
        }
        .confirmationDialog("Пожаловаться на сервер", isPresented: $showReport, titleVisibility: .visible) {
            ForEach(ReportReasons.all, id: \.self) { reason in
                Button(ReportReasons.title(reason)) { report(reason) }
            }
            Button("Отмена", role: .cancel) {}
        }
        .sensoryFeedback(.impact(weight: .medium), trigger: joinedVoice)
    }

    // MARK: Content

    @ViewBuilder
    private func content(_ server: ServerItem) -> some View {
        let full = app.servers.full(serverID)
        let voice = app.calls.voiceStates
        List {
            Section {
                SrvServerHeader(server: server, full: full, inVoice: server.channels.reduce(0) { $0 + (voice[$1.id]?.count ?? 0) })
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))

            if app.servers.isOwner(serverID) && server.memberCount <= 1 {
                Section {
                    SrvReadyCard(
                        server: server,
                        canInvite: app.servers.can(serverID, ServerPerm.createInvite),
                        onInvite: { showInvite = true },
                        onOpen: { open($0, server: server) }
                    )
                }
                .listRowBackground(Cd.n2)
            }

            if let hero = busiestVoice(server, voice) {
                Section {
                    SrvVoiceHeroRow(channel: hero.0, states: hero.1) { join(hero.0, server: server) }
                }
                .listRowBackground(Cd.successSoft)
            }

            ForEach(server.groups) { group in
                Section {
                    ForEach(group.channels) { channel in
                        ServerChannelRow(
                            channel: channel,
                            isPrivate: full?.channels.first(where: { $0.id == channel.id })?.private ?? false,
                            voice: voice[channel.id] ?? []
                        ) {
                            open(channel, server: server)
                        }
                        .listRowBackground(Cd.n2)
                    }
                } header: {
                    if let name = group.name { Text(name) }
                }
            }

            if let next = nextServer() {
                Section {
                    Button {
                        app.openServer(next.id)
                    } label: {
                        SrvNextServerLabel(server: next)
                    }
                    .listRowBackground(Cd.accentSoft)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .overlay {
            if server.channels.isEmpty {
                EmptyStateView(mascot: "think", title: "Нет доступных каналов", message: "Каналы появятся, когда их создадут или дадут вам доступ")
            }
        }
        .refreshable {
            await app.servers.refresh(serverID)
            _ = try? await app.calls.loadVoiceStates(serverID: serverID)
        }
        .navigationTitle(server.name)
        .navigationBarTitleDisplayMode(.large)
        .toolbar { toolbar(server) }
    }

    @ToolbarContentBuilder
    private func toolbar(_ server: ServerItem) -> some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button {
                showSearch = true
            } label: {
                Image(systemName: "magnifyingglass")
            }
            .accessibilityLabel("Поиск по серверу")
        }
        ToolbarItem(placement: .topBarTrailing) {
            Menu {
                Section {
                    if app.servers.can(serverID, ServerPerm.createInvite) {
                        Button { showInvite = true } label: { Label("Пригласить", systemImage: "person.badge.plus") }
                    }
                    Button { showNotify = true } label: { Label("Уведомления", systemImage: "bell") }
                    if app.servers.canManage(serverID) {
                        Button { app.push(.serverSettings(serverID)) } label: { Label("Настройки", systemImage: "gearshape") }
                    }
                }
                if app.servers.can(serverID, ServerPerm.manageChannels) {
                    Section {
                        Button { showNewChannel = true } label: { Label("Создать канал", systemImage: "number") }
                        Button {
                            categoryName = ""
                            askCategory = true
                        } label: {
                            Label("Создать категорию", systemImage: "folder.badge.plus")
                        }
                    }
                }
                Section {
                    Button { showProfile = true } label: { Label("Мой профиль на сервере", systemImage: "person.text.rectangle") }
                    // With settings rights the people list lives in «Настройки».
                    if !app.servers.canManage(serverID) {
                        Button { showMembers = true } label: { Label("Участники", systemImage: "person.2") }
                    }
                }
                if !app.servers.isOwner(serverID) {
                    Section {
                        Button { showReport = true } label: { Label("Пожаловаться", systemImage: "flag") }
                        Button(role: .destructive) { confirmLeave = true } label: {
                            Label("Покинуть сервер", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    }
                }
            } label: {
                Image(systemName: "ellipsis")
            }
            .accessibilityLabel("Меню сервера")
        }
    }

    // MARK: Actions

    private func open(_ channel: ChannelItem, server: ServerItem) {
        switch channel.kind {
        case .voice, .stage:
            join(channel, server: server)
        default:
            app.open(ChatRoute(conversationID: channel.id, title: "#\(channel.name)", kind: .channel, serverID: server.id))
        }
    }

    private func join(_ channel: ChannelItem, server: ServerItem) {
        joinedVoice += 1
        Task {
            _ = try? await app.calls.joinVoiceChannel(serverID: server.id, channelID: channel.id, name: channel.name)
        }
    }

    private func createCategory() {
        let name = categoryName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let client = app.connection.client
        Task {
            do {
                _ = try await client.createCategory(serverID: serverID, name: name)
                await app.servers.refresh(serverID)
                app.showToast("Категория создана")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func leave() {
        let client = app.connection.client
        Task {
            do {
                try await client.leaveServer(serverID)
                dismiss()
                app.servers.forget(serverID)
                await app.servers.reload()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func report(_ reason: Cordice_V1_ReportReason) {
        let client = app.connection.client
        Task {
            do {
                try await client.report(reason: reason, serverID: serverID)
                app.showToast("Жалоба отправлена — спасибо")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    // MARK: Derived

    /// The voice room with the most people (`.fx-hero` «Сейчас в голосе»).
    private func busiestVoice(_ server: ServerItem, _ voice: [Int64: [Cordice_V1_VoiceState]]) -> (ChannelItem, [Cordice_V1_VoiceState])? {
        let rooms = server.channels.filter { $0.kind == .voice || $0.kind == .stage }
        guard let top = rooms.max(by: { (voice[$0.id]?.count ?? 0) < (voice[$1.id]?.count ?? 0) }),
              let states = voice[top.id], !states.isEmpty else { return nil }
        return (top, states)
    }

    /// «Дальше с новым»: another server with mentions or unread.
    private func nextServer() -> ServerItem? {
        func score(_ s: ServerItem) -> Int {
            s.channels.reduce(0) { $0 + $1.mentionCount } * 1000 + s.unreadCount
        }
        return app.servers.servers
            .filter { $0.id != serverID && score($0) > 0 }
            .max { score($0) < score($1) }
    }
}

// MARK: - Pieces

private struct SrvServerHeader: View {
    var server: ServerItem
    var full: Cordice_V1_ServerFull?
    var inVoice: Int

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 14) {
                Avatar(initials: server.initials, tone: server.tone, size: 64, square: true)
                VStack(alignment: .leading, spacing: 4) {
                    if full?.server.isPublic == true {
                        Label("Сообщество", systemImage: "checkmark.seal.fill")
                            .font(.cdCaption)
                            .foregroundStyle(Cd.success)
                    }
                    Text(SrvFormat.members(server.memberCount) + (inVoice > 0 ? " · \(inVoice) в голосе" : ""))
                        .font(.cdSubhead)
                        .foregroundStyle(Cd.inkMuted)
                }
                Spacer(minLength: 0)
            }
            if let full, full.server.hasDescription_p, !full.server.description_p.isEmpty {
                emojiText(full.server.description_p, font: .cdCallout)
                    .foregroundStyle(Cd.ink)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, 4)
        .padding(.bottom, 4)
        .accessibilityElement(children: .combine)
    }
}

/// «Сейчас в голосе · Рейд-1» with the faces and «Зайти».
private struct SrvVoiceHeroRow: View {
    @Environment(AppModel.self) private var app
    var channel: ChannelItem
    var states: [Cordice_V1_VoiceState]
    var join: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 8) {
                Label("Сейчас в голосе · \(channel.name)", systemImage: "speaker.wave.2.fill")
                    .font(.onest(13, .semibold, relativeTo: .footnote))
                    .foregroundStyle(Cd.success)
                    .lineLimit(1)
                HStack(spacing: -8) {
                    ForEach(states.prefix(6), id: \.userID) { s in
                        SrvVoiceFace(userID: s.userID, size: 32, live: s.streaming)
                    }
                }
            }
            Spacer(minLength: 0)
            Button("Зайти", action: join)
                .font(.cdHeadline)
                .buttonStyle(.glassProminent)
                .tint(Cd.success)
        }
        .padding(.vertical, 4)
        .task(id: states.map(\.userID)) { app.users.ensure(states.map(\.userID)) }
    }
}

private struct SrvVoiceFace: View {
    @Environment(AppModel.self) private var app
    var userID: Int64
    var size: CGFloat
    var live = false

    var body: some View {
        let u = app.users.user(userID)
        Avatar(initials: u?.initials ?? "?", tone: u?.tone ?? AvatarTone(paletteIndex: 7), size: size, url: u?.avatarURL)
            .overlay(Circle().stroke(live ? Cd.success : Cd.n2, lineWidth: 2))
    }
}

/// A channel: icon by kind (lock for private), name bold when unread, topic or kind label,
/// the badge; voice rooms list who is inside with the time since the first joined.
private struct ServerChannelRow: View {
    @Environment(AppModel.self) private var app
    var channel: ChannelItem
    var isPrivate: Bool
    var voice: [Cordice_V1_VoiceState]
    var action: () -> Void

    var body: some View {
        let isVoice = channel.kind == .voice || channel.kind == .stage
        let live = isVoice && !voice.isEmpty
        let unread = channel.isTextual && channel.unreadCount > 0
        Button(action: action) {
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Image(systemName: symbol)
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(live ? Cd.success : (unread ? Cd.ink : Cd.inkFaint))
                        .frame(width: 24)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(channel.name)
                            .font(.onest(16, unread || live ? .semibold : .medium, relativeTo: .body))
                            .foregroundStyle(unread || live ? Cd.ink : Cd.inkMuted)
                            .lineLimit(1)
                        if let subtitle {
                            Text(subtitle)
                                .font(.cdCaption)
                                .foregroundStyle(Cd.inkFaint)
                                .lineLimit(1)
                        }
                    }
                    Spacer(minLength: 4)
                    if live, let since = voice.map(\.joinedAtMs).min() {
                        SrvVoiceTimer(sinceMs: since)
                    }
                    if channel.isTextual {
                        UnreadBadge(count: channel.unreadCount, mention: channel.mentionCount > 0)
                    }
                }
                if live {
                    ForEach(voice, id: \.userID) { s in
                        SrvVoiceMemberLine(state: s)
                    }
                }
            }
            .frame(minHeight: 36)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityHint(isVoice ? "Зайти в голосовой канал" : "Открыть канал")
        .task(id: voice.count) {
            if !voice.isEmpty { app.users.ensure(voice.map(\.userID)) }
        }
    }

    private var symbol: String {
        switch channel.kind {
        case .announce: return "megaphone"
        case .forum: return "bubble.left.and.text.bubble.right"
        case .voice: return "speaker.wave.2"
        case .stage: return "dot.radiowaves.left.and.right"
        case .text: return isPrivate ? "lock" : "number"
        }
    }

    private var subtitle: String? {
        let kind: String?
        switch channel.kind {
        case .announce: kind = "Объявления"
        case .forum: kind = "Форум"
        case .stage: kind = "Сцена"
        default: kind = nil
        }
        switch (kind, channel.topic) {
        case let (k?, t?): return "\(k) · \(t)"
        case let (k?, nil): return k
        case let (nil, t?): return t
        default: return nil
        }
    }
}

private struct SrvVoiceMemberLine: View {
    @Environment(AppModel.self) private var app
    var state: Cordice_V1_VoiceState

    var body: some View {
        HStack(spacing: 8) {
            SrvVoiceFace(userID: state.userID, size: 24)
            Text(app.users.user(state.userID)?.name ?? "…")
                .font(.cdSubhead)
                .foregroundStyle(Cd.inkMuted)
                .lineLimit(1)
            Spacer(minLength: 4)
            if state.selfMute || state.serverMute {
                Image(systemName: "mic.slash.fill")
                    .font(.system(size: 12))
                    .foregroundStyle(Cd.inkFaint)
                    .accessibilityLabel("Микрофон выключен")
            }
            if state.streaming {
                Text("LIVE")
                    .font(.onest(10.5, .bold, relativeTo: .caption2))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Cd.danger, in: RoundedRectangle(cornerRadius: 5, style: .continuous))
            }
        }
        .padding(.leading, 34)
    }
}

private struct SrvVoiceTimer: View {
    var sinceMs: Int64

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let s = max(0, Int(context.date.timeIntervalSince1970) - Int(sinceMs / 1000))
            Text(s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60))
                .font(.system(size: 12.5, weight: .bold, design: .monospaced))
                .foregroundStyle(Cd.success)
        }
    }
}

private struct SrvNextServerLabel: View {
    var server: ServerItem

    private var what: String {
        let hot = server.channels
            .filter { $0.isTextual && ($0.mentionCount > 0 || $0.unreadCount > 0) }
            .max { ($0.mentionCount, $0.unreadCount) < ($1.mentionCount, $1.unreadCount) }
        guard let hot else { return "\(server.unreadCount) новых" }
        return hot.mentionCount > 0 ? "@ в # \(hot.name)" : "# \(hot.name) · \(hot.unreadCount)"
    }

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "arrow.down")
                .font(.system(size: 16, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 34, height: 34)
                .background(Cd.accent, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text("ДАЛЬШЕ С НОВЫМ")
                    .font(.cdCaption2)
                    .tracking(0.55)
                    .foregroundStyle(Cd.accentInk)
                Text("\(server.name) · \(what)")
                    .font(.onest(14.5, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(Cd.ink)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            Image(systemName: "chevron.right")
                .foregroundStyle(Cd.accentInk)
        }
    }
}

/// Search in a server's channels (`messages.search` with `server_id`).
private struct ServerSearchSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let serverID: Int64
    @State private var query = ""
    @State private var results: [ChatMessage] = []
    @State private var searching = false

    var body: some View {
        NavigationStack {
            List(results) { m in
                Button {
                    open(m)
                } label: {
                    resultRow(m)
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
            .overlay {
                if searching && results.isEmpty {
                    ProgressView()
                } else if results.isEmpty {
                    if query.trimmingCharacters(in: .whitespaces).count >= 2 {
                        EmptyStateView(mascot: "think", title: "Ничего не нашлось", message: "Попробуйте другое слово")
                    } else {
                        EmptyStateView(symbol: "magnifyingglass", title: "Поиск по серверу", message: "Сообщения во всех каналах, которые вы видите")
                    }
                }
            }
            .navigationTitle(titleText)
            .navigationBarTitleDisplayMode(.inline)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Слово или фраза")
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово") { dismiss() }
                }
            }
            .task(id: query) { await search() }
        }
    }

    private var titleText: String {
        guard let server = app.servers.server(serverID) else { return "Поиск" }
        return "Поиск по «\(server.name)»"
    }

    private func resultRow(_ m: ChatMessage) -> some View {
        let author = app.users.user(m.authorID)
        let channel = app.servers.server(serverID)?.channels.first { $0.id == m.conversationID }
        return HStack(alignment: .top, spacing: 10) {
            Avatar(initials: author?.initials ?? "?", tone: author?.tone ?? AvatarTone(paletteIndex: 7), size: 36, url: author?.avatarURL)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(app.users.name(m.authorID)) · # \(channel?.name ?? "")")
                    .font(.cdHeadline)
                    .foregroundStyle(Cd.ink)
                    .lineLimit(1)
                Text(m.preview)
                    .font(.cdSubhead)
                    .foregroundStyle(Cd.inkMuted)
                    .lineLimit(2)
                Text(RuFormat.listTime(m.createdAt))
                    .font(.cdCaption)
                    .foregroundStyle(Cd.inkFaint)
            }
        }
        .padding(.vertical, 4)
        .contentShape(Rectangle())
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else {
            results = []
            return
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard !Task.isCancelled else { return }
        searching = true
        defer { searching = false }
        do {
            let found = try await app.connection.client.searchMessages(serverID: serverID, query: q, limit: 30)
            guard !Task.isCancelled else { return }
            results = found.messages.compactMap { ChatMessage($0) }
            app.users.ensure(results.compactMap(\.authorID))
        } catch {
            if !Task.isCancelled { results = [] }
        }
    }

    private func open(_ m: ChatMessage) {
        let name = app.servers.server(serverID)?.channels.first { $0.id == m.conversationID }?.name ?? ""
        dismiss()
        app.open(ChatRoute(conversationID: m.conversationID, title: "#\(name)", kind: .channel, serverID: serverID))
    }
}

/// «Сервер «…» готов!» — the first steps from the board while the owner is still alone there.
private struct SrvReadyCard: View {
    var server: ServerItem
    var canInvite: Bool
    var onInvite: () -> Void
    var onOpen: (ChannelItem) -> Void

    var body: some View {
        let text = server.channels.filter { $0.kind == .text }.sorted { $0.position < $1.position }.first
        let voice = server.channels.filter { $0.kind == .voice }.sorted { $0.position < $1.position }.first
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Avatar(initials: server.initials, tone: server.tone, size: 40, square: true)
                VStack(alignment: .leading, spacing: 1) {
                    Text("Сервер «\(server.name)» готов!")
                        .font(.cdHeadline)
                        .foregroundStyle(Cd.ink)
                        .lineLimit(1)
                    Text("Пара шагов — и тут станет живо")
                        .font(.cdFootnote)
                        .foregroundStyle(Cd.inkFaint)
                }
            }
            .padding(.bottom, 4)
            if canInvite {
                row("person.badge.plus", Cd.accent, "Пригласить друзей", "Ссылка на 7 дней", action: onInvite)
            }
            if let text {
                row("bubble.left.fill", Color(hex: 0x2FA85F), "Первое сообщение", "Поздоровайтесь в # \(text.name)") { onOpen(text) }
            }
            if let voice {
                row("speaker.wave.2.fill", Color(hex: 0x3B82F6), "Голосовой канал", "Зайдите и позовите остальных") { onOpen(voice) }
            }
        }
        .padding(.vertical, 6)
    }

    private func row(_ symbol: String, _ tile: Color, _ title: String, _ sub: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(tile, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.cdHeadline).foregroundStyle(Cd.ink)
                    Text(sub).font(.cdFootnote).foregroundStyle(Cd.inkFaint).lineLimit(1)
                }
                Spacer(minLength: 4)
                Image(systemName: "chevron.right")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(Cd.ink4)
            }
            .padding(.vertical, 4)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
