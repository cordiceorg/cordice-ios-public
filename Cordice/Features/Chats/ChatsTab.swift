import CordiceKit
import SwiftUI

/// The built-in filters over the list for a server without chat folders (Android `Folder`): Все ·
/// Личные · Группы · Серверы (the launch build: Все · Личные · Группы · Каналы). With layer-25 folders (`FoldersStore`) the chips are «Все» + my
/// folders instead. «Ко мне» is not a folder — it is the bell in the toolbar.
enum ChatsFolder: Int, CaseIterable, Identifiable {
    case all
    case dms
    case groups
    case servers
    /// The launch build's fourth filter instead of «Серверы»: channels (broadcasts).
    case channels

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .all: return "Все"
        case .dms: return "Личные"
        case .groups: return "Группы"
        case .servers: return "Серверы"
        case .channels: return "Каналы"
        }
    }
}

/// A row of the unified list: a chat (DM / group) or a server.
private enum ChatsEntry: Identifiable {
    case chat(ChatSummary)
    case server(ServerItem, Date?)

    var id: String {
        switch self {
        case .chat(let c): return "c\(c.id)"
        case .server(let s, _): return "s\(s.id)"
        }
    }

    var date: Date {
        switch self {
        case .chat(let c): return c.sortDate
        case .server(let s, let at): return at ?? ChatsEntry.snowflakeDate(s.channels.compactMap(\.lastMessageID).max() ?? s.id)
        }
    }

    /// Ids are snowflakes: the creation time sits in the top bits (Android `snowflakeMs`).
    static func snowflakeDate(_ id: Int64) -> Date {
        id <= 0 ? .distantPast : Date(ms: (id >> 22) + 1_767_225_600_000)
    }
}

/// «Чаты» (Telegram-like top): the large title with the stories row and a big search field under
/// it. Scrolling folds them away — the search field into the bar (native `.searchable` drawer), the
/// stories into a stack of three avatars next to the title (tap → back up). The bell is «Ко мне»
/// (mentions, replies, reactions from groups and servers), ✎ is «Создать». Then the folders and
/// chats and servers together, newest first. Swipe right — «Прочитано», left — sound and delete.
struct ChatsTab: View {
    @Environment(AppModel.self) private var app
    /// The chip: 0 — «Все»; a `ChatsFolder` raw value (built-in filters) or a folder id (layer 25).
    @State private var selection = 0
    @State private var pendingDelete: ChatSummary?
    @State private var feedback = 0
    @State private var query = ""
    @State private var searching = false
    @State private var searchKind: SearchKind = .all
    /// The stories row has scrolled away: the stack shows next to the title.
    @State private var storiesFolded = false
    /// The chat whose long-press preview + actions are showing.
    @State private var pressed: ChatSummary?
    @State private var pressedAt = Date.distantPast

    var body: some View {
        ScrollViewReader { proxy in
            Group {
                if searching || !query.isEmpty {
                    SearchPanel(query: $query, kind: $searchKind)
                } else {
                    list
                }
            }
            .navigationTitle("Чаты")
            .navigationBarTitleDisplayMode(.large)
            .searchable(
                text: $query,
                isPresented: $searching,
                placement: .navigationBarDrawer(displayMode: .automatic),
                prompt: "Поиск"
            )
            .onChange(of: searching) { _, on in
                if !on { searchKind = .all }
            }
            .toolbar {
                if !Launch.mvp && storiesFolded && !searching && !stackPeople.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        ChatsStoriesStack(people: stackPeople) {
                            withAnimation(Cd.Motion.panel) { proxy.scrollTo(ChatsTab.storiesRowID, anchor: .top) }
                        }
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        app.push(.mentions)
                    } label: {
                        ChatsBell(count: inboxCount)
                    }
                    .accessibilityLabel(inboxCount > 0 ? "Ко мне, \(inboxCount)" : "Ко мне")
                }
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        app.showCreate = true
                    } label: {
                        Image(systemName: "square.and.pencil")
                    }
                    .accessibilityLabel("Создать")
                }
            }
        }
        .overlay {
            // Looked up live: the preview follows new messages while it is open.
            if let snapshot = pressed {
                let chat = app.chats.chat(snapshot.id) ?? snapshot
                ChatsPressOverlay(
                    card: ChatsPreviewCard(
                        chat: chat,
                        status: statusLine(chat),
                        lines: previewLines(chat),
                        presence: app.users.status(chat.peer?.id),
                        myID: app.connection.myUserID,
                        client: app.connection.client,
                        users: app.users
                    ),
                    actions: pressActions(chat)
                ) {
                    withAnimation(Cd.Motion.panel) { pressed = nil }
                }
                .transition(.opacity)
            }
        }
        .onChange(of: peerIDs) { _, ids in
            app.users.loadPresence(ids)
        }
        .task(id: mentionKey) {
            // The bell follows the mention counters; a minute-long refresh catches reactions.
            await app.activity.load()
        }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                guard !Task.isCancelled else { return }
                await app.activity.load()
            }
        }
        .confirmationDialog(
            deleteTitle(pendingDelete),
            isPresented: Binding(get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }),
            titleVisibility: .visible,
            presenting: pendingDelete
        ) { chat in
            deleteButtons(chat)
            Button("Отмена", role: .cancel) {}
        } message: { chat in
            Text(deleteMessage(chat))
        }
        .sensoryFeedback(.success, trigger: feedback)
    }

    static let storiesRowID = "chats.stories"

    // MARK: List

    private var list: some View {
        List {
            if ConnectionStatusText.text(for: app.connectionState) != nil {
                ConnectionStatusText()
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            // The launch build has no stories.
            if !Launch.mvp {
                StoriesStrip()
                    .id(Self.storiesRowID)
                    .listRowInsets(EdgeInsets())
                    .listRowSeparator(.hidden)
                    .listRowBackground(Color.clear)
            }
            Section {
                content
            } header: {
                if chips.count > 1 {
                    NavChips(items: chips, selected: $selection)
                        .background(Cd.n1)
                        .textCase(nil)
                        .listRowInsets(EdgeInsets())
                        .contextMenu {
                            if app.folders.supported {
                                Button("Настроить папки", systemImage: "folder") { app.push(.settings(.folders)) }
                            }
                        }
                }
            }
            .listSectionSeparator(.hidden)
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Cd.n1)
        .animation(Cd.Motion.panel, value: selection)
        // A folder deleted elsewhere: back to «Все».
        .onChange(of: app.folders.folders.map(\.id)) { _, ids in
            if app.folders.supported, selection != 0, !ids.contains(Int64(selection)) { selection = 0 }
        }
        .onScrollGeometryChange(for: Bool.self) { geometry in
            geometry.contentOffset.y + geometry.contentInsets.top > 84
        } action: { _, folded in
            withAnimation(Cd.Motion.panel) { storiesFolded = folded }
        }
        .refreshable {
            await app.chats.reload()
            await app.servers.reload()
            await app.activity.load()
        }
    }

    @ViewBuilder
    private var content: some View {
        if !app.chats.loaded {
            ProgressView()
                .frame(maxWidth: .infinity)
                .padding(.vertical, 40)
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        } else {
            let rows = entries
            if selection == 0 && !archivedChats.isEmpty {
                Button {
                    app.push(.archive)
                } label: {
                    ChatsArchiveRow(count: archivedChats.count, unread: archivedChats.filter { $0.unreadCount > 0 }.count)
                }
                .chatsRowStyle()
            }
            ForEach(rows) { entry in
                switch entry {
                case .chat(let chat):
                    chatRow(chat)
                case .server(let server, let at):
                    Button {
                        app.openServer(server.id)
                    } label: {
                        ChatsServerRow(server: server, lastActivity: at)
                    }
                    .chatsRowStyle()
                }
            }
            if rows.isEmpty && !serversOnly {
                Group {
                    if app.chats.chats.isEmpty && app.servers.servers.isEmpty {
                        ChatsWelcome()
                    } else {
                        EmptyStateView(mascot: "calm", title: "Здесь пусто", message: "В этой папке пока нет чатов")
                    }
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            }
            if serversOnly {
                Button {
                    // «Найти сообщество» → the search on «Серверы»: catalog, invite link, QR.
                    searchKind = .servers
                    searching = true
                } label: {
                    ChatsFindCommunityRow()
                }
                .chatsRowStyle()
            }
        }
    }

    private func chatRow(_ chat: ChatSummary) -> some View {
        Button {
            // Releasing the finger after a long press must not also open the chat.
            if Date().timeIntervalSince(pressedAt) < 1.5 { return }
            app.open(ChatRoute(conversationID: chat.id, title: chat.title, kind: chat.kind, serverID: nil))
        } label: {
            ChatsChatRow(chat: chat)
                .overlay(alignment: .topTrailing) {
                    if chat.isPinned && selection == 0 {
                        Image(systemName: "pin.fill")
                            .font(.system(size: 10, weight: .semibold))
                            .foregroundStyle(Cd.inkFaint)
                            .rotationEffect(.degrees(45))
                            .padding(.top, 2)
                            .accessibilityLabel("Закреплён")
                    }
                }
        }
        .chatsRowStyle()
        .swipeActions(edge: .leading, allowsFullSwipe: true) {
            if chat.unreadCount > 0 || chat.mentionCount > 0 {
                Button {
                    markRead(chat)
                } label: {
                    Label("Прочитано", systemImage: "envelope.open.fill")
                }
                .tint(Cd.accent)
            }
            if dialogsSupported {
                Button {
                    togglePin(chat)
                } label: {
                    Label(chat.isPinned ? "Открепить" : "Закрепить", systemImage: chat.isPinned ? "pin.slash.fill" : "pin.fill")
                }
                .tint(Cd.success)
            }
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            Button {
                pendingDelete = chat
            } label: {
                Label(deleteShort(chat), systemImage: chat.kind == .dm || chat.kind == .secret ? "trash.fill" : "rectangle.portrait.and.arrow.right")
            }
            .tint(Cd.danger)
            if dialogsSupported && !chat.isSaved {
                Button {
                    archive(chat, true)
                } label: {
                    Label("В архив", systemImage: "archivebox.fill")
                }
                .tint(Cd.warn)
            }
            if !chat.isSaved {
                Button {
                    toggleMute(chat)
                } label: {
                    Label(chat.isMuted ? "Со звуком" : "Без звука", systemImage: chat.isMuted ? "bell.fill" : "bell.slash.fill")
                }
                .tint(Cd.ink4)
            }
        }
        // Own long-press instead of `.contextMenu`: the system preview cannot be scrolled.
        .simultaneousGesture(
            LongPressGesture(minimumDuration: 0.4).onEnded { _ in
                pressedAt = Date()
                withAnimation(Cd.Motion.panel) { pressed = chat }
            }
        )
    }

    private func pressActions(_ chat: ChatSummary) -> [ChatsPressAction] {
        var list: [ChatsPressAction] = [
            .init(title: "Открыть", symbol: "bubble.left.and.bubble.right") {
                app.open(ChatRoute(conversationID: chat.id, title: chat.title, kind: chat.kind, serverID: nil))
            }
        ]
        if chat.unreadCount > 0 || chat.mentionCount > 0 {
            list.append(.init(title: "Прочитано", symbol: "envelope.open") { markRead(chat) })
        }
        if !chat.isSaved {
            list.append(.init(title: chat.isMuted ? "Включить звук" : "Без звука", symbol: chat.isMuted ? "bell" : "bell.slash") { toggleMute(chat) })
        }
        if dialogsSupported {
            list.append(.init(title: chat.isPinned ? "Открепить" : "Закрепить", symbol: chat.isPinned ? "pin.slash" : "pin") { togglePin(chat) })
            if !chat.isSaved {
                list.append(.init(title: "В архив", symbol: "archivebox") { archive(chat, true) })
            }
        }
        if let peer = chat.peer, !chat.isSaved {
            list.append(.init(title: "Профиль", symbol: "person.crop.circle") { app.push(.user(peer.id, conversationID: chat.id)) })
        } else if chat.kind == .group || chat.kind == .broadcast {
            list.append(.init(title: "О группе", symbol: "info.circle") { app.push(.group(chat.id)) })
        }
        list.append(.init(title: deleteShort(chat), symbol: "trash", destructive: true) { pendingDelete = chat })
        return list
    }

    // MARK: Data

    private var peerIDs: [Int64] {
        app.chats.chats.compactMap { $0.isSaved ? nil : $0.peer?.id }
    }

    /// Pins and archive come with folders (layer 25 servers).
    private var dialogsSupported: Bool { app.folders.supported }

    private var archivedChats: [ChatSummary] {
        dialogsSupported ? listed.filter(\.archived) : []
    }

    /// The chats the list shows: the launch build has no bots, a chat with one is not listed.
    private var listed: [ChatSummary] {
        Launch.mvp ? app.chats.chats.filter { $0.peer?.isBot != true } : app.chats.chats
    }

    /// The launch build has no servers.
    private var listedServers: [ServerItem] {
        Launch.mvp ? [] : app.servers.servers
    }

    private var contactIDs: Set<Int64> {
        Set(app.contacts.contacts.filter(\.hasUser).map(\.user.id))
    }

    private var selectedFolder: Cordice_V1_ChatFolder? {
        guard app.folders.supported, selection != 0 else { return nil }
        return app.folders.folder(Int64(selection))
    }

    /// Only servers are listed: «Серверы» of the built-in filters, or a folder of only that type.
    private var serversOnly: Bool {
        if let f = selectedFolder { return f.includeTypes == FoldersStore.TypeBit.servers && f.includeIds.isEmpty && f.pinnedIds.isEmpty }
        return !app.folders.supported && selection == ChatsFolder.servers.rawValue
    }

    private var entries: [ChatsEntry] {
        let all = listed
        let serverRows: () -> [ChatsEntry] = { listedServers.map { .server($0, lastActivity($0)) } }
        // Layer 25 folders.
        if let f = selectedFolder {
            let contacts = contactIDs
            let inside = all.filter { FoldersStore.contains(f, chat: $0, contacts: contacts) }
            let pinned = f.pinnedIds.compactMap { id in inside.first { $0.id == id } }
            let rest: [ChatsEntry] = inside.filter { !f.pinnedIds.contains($0.id) }.map { .chat($0) }
                + (FoldersStore.containsServers(f) ? serverRows() : [])
            return pinned.map { .chat($0) } + rest.sorted { $0.date > $1.date }
        }
        if app.folders.supported || selection == ChatsFolder.all.rawValue {
            // «Все»: the archive has its own row; pinned chats first, in my order.
            let visible = dialogsSupported ? all.filter { !$0.archived } : all
            let pinned = dialogsSupported ? app.chats.pinned(archived: false) : []
            let rest: [ChatsEntry] = visible.filter { !pinned.map(\.id).contains($0.id) }.map { .chat($0) } + serverRows()
            return pinned.map { .chat($0) } + rest.sorted { $0.date > $1.date }
        }
        // Built-in filters (a server without folders).
        let legacy = ChatsFolder(rawValue: selection) ?? .all
        let chats: [ChatsEntry] = all.filter { chat in
            switch legacy {
            case .all: return true
            case .dms: return Self.isDirect(chat)
            case .groups: return !Self.isDirect(chat) && !(Launch.mvp && chat.kind == .broadcast)
            case .servers: return false
            case .channels: return chat.kind == .broadcast
            }
        }.map { .chat($0) }
        let servers: [ChatsEntry] = legacy == .servers ? serverRows() : []
        return (chats + servers).sorted { $0.date > $1.date }
    }

    /// «Все» + my folders (layer 25, with unread counts), or the built-in filters; «Серверы @» when a
    /// server waits for me.
    private var chips: [NavChip] {
        let chats = listed
        let servers = listedServers
        if app.folders.supported {
            guard !app.folders.folders.isEmpty else { return [] }
            let contacts = contactIDs
            return [NavChip(id: 0, title: "Все")] + app.folders.folders.map { f in
                let unread = chats.filter { FoldersStore.contains(f, chat: $0, contacts: contacts) && $0.unreadCount > 0 && !$0.isMuted }.count
                let title = f.hasEmoji && !f.emoji.isEmpty ? "\(f.emoji) \(f.title)" : f.title
                return NavChip(id: Int(f.id), title: title, count: unread)
            }
        }
        let serverMentions = servers.reduce(0) { $0 + Self.mentions($1) }
        let serverChip = serverMentions > 0
            ? NavChip(id: ChatsFolder.servers.rawValue, title: ChatsFolder.servers.title, mention: true)
            : NavChip(id: ChatsFolder.servers.rawValue, title: ChatsFolder.servers.title,
                      count: servers.filter { $0.unreadCount > 0 || Self.mentions($0) > 0 }.count)
        return [
            NavChip(id: ChatsFolder.all.rawValue, title: ChatsFolder.all.title),
            NavChip(id: ChatsFolder.dms.rawValue, title: ChatsFolder.dms.title,
                    count: chats.filter { Self.isDirect($0) && $0.unreadCount > 0 && !$0.isMuted }.count),
            NavChip(id: ChatsFolder.groups.rawValue, title: ChatsFolder.groups.title,
                    count: chats.filter { !Self.isDirect($0) && !(Launch.mvp && $0.kind == .broadcast) && $0.unreadCount > 0 && !$0.isMuted }.count),
            Launch.mvp
                ? NavChip(id: ChatsFolder.channels.rawValue, title: ChatsFolder.channels.title,
                          count: chats.filter { $0.kind == .broadcast && $0.unreadCount > 0 && !$0.isMuted }.count)
                : serverChip,
        ]
    }

    /// The bell's number: unseen mentions, replies and reactions from groups and servers.
    private var inboxCount: Int {
        let chats = app.chats
        return app.activity.badge { id in
            guard let chat = chats.chat(id) else { return false }
            return Self.isDirect(chat)
        }
    }

    /// Reloads «Ко мне» when the mention counters of groups and servers move.
    private var mentionKey: Int {
        let groups = app.chats.chats.filter { !Self.isDirect($0) }.reduce(0) { $0 + $1.mentionCount }
        let servers = app.servers.servers.reduce(0) { $0 + Self.mentions($1) }
        return groups * 31 + servers
    }

    /// Up to three people with stories for the folded stack — unseen first, not me.
    private var stackPeople: [Cordice_V1_UserStories] {
        let me = app.connection.myUserID
        return Array(app.stories.ordered.filter { $0.user.id != me }.prefix(3))
    }

    private func lastActivity(_ server: ServerItem) -> Date? {
        server.channels.compactMap { app.chats.channelActivity[$0.id] }.max()
    }

    static func isDirect(_ chat: ChatSummary) -> Bool {
        chat.kind == .dm || chat.kind == .secret
    }

    static func mentions(_ server: ServerItem) -> Int {
        server.channels.reduce(0) { $0 + $1.mentionCount }
    }

    private func statusLine(_ chat: ChatSummary) -> String? {
        if chat.isSaved { return "Сообщения для себя" }
        if let peer = chat.peer { return app.users.lastSeenText(peer.id) ?? peer.handle }
        return chat.subtitle
    }

    private func previewLines(_ chat: ChatSummary) -> [String] {
        guard let message = chat.lastMessage else { return [] }
        let mine = message.authorID != nil && message.authorID == app.connection.myUserID
        let who = mine ? "Вы" : (Self.isDirect(chat) || message.isService ? nil : app.users.name(message.authorID))
        let text = message.preview
        return [who.map { "\($0): \(text)" } ?? text]
    }

    // MARK: Actions

    private func markRead(_ chat: ChatSummary) {
        run { try await app.chats.markReadOnServer(chat.id) }
    }

    private func togglePin(_ chat: ChatSummary) {
        let pin = !chat.isPinned
        run {
            try await app.chats.setPinned(chat.id, pin)
        }
    }

    private func archive(_ chat: ChatSummary, _ archived: Bool) {
        run {
            try await app.chats.setArchived([chat.id], archived)
            app.showToast(archived ? "Чат в архиве" : "Чат вернулся из архива", symbol: "archivebox.fill")
        }
    }

    private func toggleMute(_ chat: ChatSummary) {
        let muted = !chat.isMuted
        run {
            try await app.chats.setMuted(chat.id, muted)
            app.showToast(muted ? "Без звука" : "Звук включён", symbol: muted ? "bell.slash.fill" : "bell.fill")
        }
    }

    private func run(_ operation: @escaping @MainActor () async throws -> Void) {
        Task {
            do {
                try await operation()
                feedback += 1
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func firstName(_ chat: ChatSummary) -> String {
        chat.title.split(separator: " ").first.map(String.init) ?? chat.title
    }

    private func deleteShort(_ chat: ChatSummary) -> String {
        if chat.isSaved { return "Очистить" }
        return Self.isDirect(chat) ? "Удалить" : "Покинуть"
    }

    private func deleteTitle(_ chat: ChatSummary?) -> String {
        guard let chat else { return "" }
        if chat.isSaved { return "Очистить «Избранное»?" }
        if Self.isDirect(chat) { return "Удалить чат с \(chat.title)?" }
        return "Покинуть «\(chat.title)»?"
    }

    private func deleteMessage(_ chat: ChatSummary) -> String {
        if chat.isSaved { return "Все сохранённые сообщения пропадут." }
        if Self.isDirect(chat) { return "История переписки пропадёт. Отменить это нельзя." }
        return "Вернуться можно только по приглашению. История останется у других участников."
    }

    @ViewBuilder
    private func deleteButtons(_ chat: ChatSummary) -> some View {
        if chat.isSaved {
            Button("Очистить", role: .destructive) {
                run { try await app.chats.deleteChat(chat.id, forEveryone: false) }
            }
        } else if Self.isDirect(chat) {
            Button("Удалить у меня", role: .destructive) {
                run { try await app.chats.deleteChat(chat.id, forEveryone: false) }
            }
            Button("Удалить у меня и у \(firstName(chat))", role: .destructive) {
                run { try await app.chats.deleteChat(chat.id, forEveryone: true) }
            }
        } else {
            Button("Покинуть", role: .destructive) {
                run { try await app.chats.leave(chat.id) }
            }
        }
    }
}

extension View {
    /// A list row of the chat list: flat on the background, full-width tap target.
    func chatsRowStyle() -> some View {
        self
            .buttonStyle(.plain)
            .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

// MARK: - Empty states

/// «Привет, Макс!» — the very first chat list of a new account (MF-Start «Добро пожаловать»).
private struct ChatsWelcome: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        VStack(spacing: 0) {
            Mascot(name: "wave", size: 150)
            Text(greeting)
                .font(.onest(24, .bold, relativeTo: .title))
                .foregroundStyle(Cd.ink)
                .padding(.top, 8)
            Text("Тут пока пусто — давайте это исправим")
                .font(.cdSubhead)
                .foregroundStyle(Cd.inkMuted)
                .multilineTextAlignment(.center)
                .padding(.top, 4)
                .padding(.bottom, 16)
            VStack(spacing: 0) {
                row("bubble.left.fill", tile: Cd.accent, title: "Написать другу", sub: "Найдите по @нику или имени")
                Rectangle().fill(Cd.line).frame(height: 1).padding(.leading, 58)
                row("plus", tile: Cd.success, title: Launch.mvp ? "Создать группу или канал" : "Создать группу или сервер", sub: "Для друзей, семьи или сообщества")
            }
            .background(Cd.n2, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .padding(.horizontal, 4)
        .padding(.vertical, 18)
        .frame(maxWidth: .infinity)
    }

    private var greeting: String {
        let first = app.me?.name.split(separator: " ").first.map(String.init)
        if let first, !first.isEmpty { return "Привет, \(first)!" }
        return "Привет!"
    }

    private func row(_ symbol: String, tile: Color, title: String, sub: String) -> some View {
        Button {
            app.showCreate = true
        } label: {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(tile, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.onest(15.5, .semibold, relativeTo: .body)).foregroundStyle(Cd.ink)
                    Text(sub).font(.cdFootnote).foregroundStyle(Cd.inkFaint)
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(Cd.inkFaint)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 11)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}

/// «Архив» on top of «Все»: how many chats are there and how many have something new.
private struct ChatsArchiveRow: View {
    var count: Int
    var unread: Int

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "archivebox.fill")
                .font(.system(size: 20, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: 52, height: 52)
                .background(Cd.ink4, in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text("Архив").font(.cdTitle3).foregroundStyle(Cd.ink)
                Text("\(count) \(RuFormat.plural(count, "чат", "чата", "чатов"))").font(.cdSubhead).foregroundStyle(Cd.inkFaint)
            }
            Spacer(minLength: 0)
            if unread > 0 {
                UnreadBadge(count: unread, muted: true)
            }
        }
        .frame(minHeight: 72)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// The last row of «Серверы»: join by an invite or make your own.
private struct ChatsFindCommunityRow: View {
    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "safari.fill")
                .font(.system(size: 21, weight: .medium))
                .foregroundStyle(Cd.success)
                .frame(width: 52, height: 52)
                .background(Cd.n3, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("Найти сообщество").font(.cdTitle3).foregroundStyle(Cd.ink)
                Text("Каталог, приглашение, QR").font(.cdSubhead).foregroundStyle(Cd.inkFaint)
            }
            Spacer(minLength: 0)
        }
        .frame(minHeight: 72)
        .contentShape(Rectangle())
    }
}

// MARK: - Top bar

/// The bell of «Ко мне» with the count of unseen mentions / replies / reactions.
private struct ChatsBell: View {
    var count: Int

    var body: some View {
        Image(systemName: "bell")
            .overlay(alignment: .topTrailing) {
                if count > 0 {
                    Text(count > 99 ? "99+" : "\(count)")
                        .font(.onest(10, .bold, relativeTo: .caption2))
                        .monospacedDigit()
                        .foregroundStyle(.white)
                        .padding(.horizontal, 4)
                        .frame(minWidth: 16, minHeight: 16)
                        .background(Cd.accent, in: Capsule())
                        .offset(x: 9, y: -7)
                        .contentTransition(.numericText())
                }
            }
            .animation(Cd.Motion.base, value: count)
    }
}

/// The folded stories: up to three overlapping avatars in rings (unseen first, on top), next to
/// the title once the row has scrolled away. A tap scrolls back up, which unfolds the row.
private struct ChatsStoriesStack: View {
    var people: [Cordice_V1_UserStories]
    var onTap: () -> Void

    var body: some View {
        Button(action: onTap) {
            ZStack(alignment: .leading) {
                ForEach(Array(people.enumerated().reversed()), id: \.element.user.id) { index, us in
                    ring(us)
                        .offset(x: CGFloat(index) * 16)
                }
            }
            .frame(width: 30 + CGFloat(max(0, people.count - 1)) * 16, height: 30, alignment: .leading)
        }
        .buttonStyle(.plain)
        .transition(.scale(scale: 0.5, anchor: .leading).combined(with: .opacity))
        .accessibilityLabel("Истории")
    }

    private func ring(_ us: Cordice_V1_UserStories) -> some View {
        Avatar(user: UserInfo(us.user), size: 24)
            .padding(1.5)
            .background(Cd.n1, in: Circle())
            .padding(1.5)
            .background(
                us.hasUnseen_p
                    ? AnyShapeStyle(LinearGradient(colors: [Cd.accent, Cd.pulse], startPoint: .topLeading, endPoint: .bottomTrailing))
                    : AnyShapeStyle(Cd.n5),
                in: Circle()
            )
    }
}
