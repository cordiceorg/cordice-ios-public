import CordiceKit
import SwiftUI

/// The chips of the search (board «Поиск», Android `KINDS`): Всё · Люди · Сообщения · Серверы · Файлы.
enum SearchKind: Int, CaseIterable, Identifiable {
    case all
    case people
    case messages
    case servers
    case files

    var id: Int { rawValue }

    var title: String {
        switch self {
        case .all: return "Всё"
        case .people: return "Люди"
        case .messages: return "Сообщения"
        case .servers: return "Серверы"
        case .files: return "Файлы"
        }
    }
}

/// «Быстро»: one tap — a filter over every chat and readable channel (Android `Quick`).
enum SearchQuick: CaseIterable, Identifiable {
    case mentions
    case media
    case files
    case links
    case pinned
    case music

    var id: Self { self }

    var title: String {
        switch self {
        case .mentions: return "Мои упоминания"
        case .media: return "Фото и видео"
        case .files: return "Файлы"
        case .links: return "Ссылки"
        case .pinned: return "Закреплённое"
        case .music: return "Музыка"
        }
    }

    var symbol: String {
        switch self {
        case .mentions: return "at"
        case .media: return "photo.on.rectangle"
        case .files: return "doc"
        case .links: return "link"
        case .pinned: return "pin"
        case .music: return "music.note"
        }
    }

    /// The hits are attachments: the title shows the file name.
    var isMedia: Bool { self == .media || self == .files || self == .music }
}

/// A found message and where it is («Алина Ким», «Дайс-клуб · # общий»).
struct SearchMessageHit: Identifiable {
    var id: String { "\(message.conversationID):\(message.id)" }
    var message: ChatMessage
    var place: String
}

/// One of my servers that matched (by name, or by the name of `channel`).
struct SearchServerHit: Identifiable {
    var id: Int64 { server.id }
    var server: ServerItem
    var channel: ChannelItem?
}

/// The search of «Чаты» (Android `SearchScreen`), shown in place of the list while the chat list's
/// search field is active: recent chats and servers and quick filters with nothing typed; then
/// people, servers (mine and public) and messages everywhere. «Серверы» with nothing typed is the
/// catalog with «Войти по ссылке» and «Сканировать QR».
struct SearchPanel: View {
    @Environment(AppModel.self) private var app
    @Binding var query: String
    @Binding var kind: SearchKind
    @State private var quick: SearchQuick?
    @State private var people: [Cordice_V1_User] = []
    @State private var publicServers: [Cordice_V1_ServerPreview] = []
    @State private var byNick: Cordice_V1_User?
    @State private var hits: [SearchMessageHit]?
    @State private var joining: Int64?
    @State private var joinShown = false
    @State private var invite = ""
    @State private var scanning = false

    /// The query as the server wants it: trimmed, without «@», lower case.
    private var q: String {
        var s = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("@") { s.removeFirst() }
        return s.lowercased()
    }

    var body: some View {
        List {
            NavChips(
                // The launch build has no servers: no «Серверы» tab.
                items: SearchKind.allCases.filter { !(Launch.mvp && $0 == .servers) }.map { NavChip(id: $0.rawValue, title: $0.title) },
                selected: Binding(
                    get: { quick == nil ? kind.rawValue : -1 },
                    set: { kind = SearchKind(rawValue: $0) ?? .all; quick = nil }
                )
            )
            .listRowInsets(EdgeInsets())
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            content
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Cd.n1)
        .scrollDismissesKeyboard(.immediately)
        .task(id: "\(q)|\(kind.rawValue)") { await searchPeopleAndServers(q, kind: kind) }
        .task(id: "\(q)|\(kind.rawValue)|\(quick.map { "\($0)" } ?? "")") { await searchMessages(q, kind: kind, quick: quick) }
        .alert("Войти по ссылке", isPresented: $joinShown) {
            TextField("Ссылка или код", text: $invite)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Вступить") { joinInvite() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Например, crdc.xyz/+abc123")
        }
        .fullScreenCover(isPresented: $scanning) {
            MeLoginScannerView(prompt: "Наведите камеру на QR-код")
        }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if quick != nil || kind == .files {
            filtered
        } else if !Launch.mvp && q.isEmpty && kind == .servers {
            catalog
        } else if q.isEmpty {
            start
        } else {
            results
        }
    }

    /// A quick filter or «Файлы»: the hits as they come, newest first.
    @ViewBuilder
    private var filtered: some View {
        let title = quick?.title ?? "Файлы"
        if let hits {
            if hits.isEmpty {
                Group {
                    if q.isEmpty {
                        EmptyStateView(mascot: "calm", title: "Пока пусто", message: "Здесь появится «\(title.lowercased())» из всех чатов и серверов")
                    } else {
                        EmptyStateView(mascot: "think", title: "Ничего не нашлось", message: "Попробуйте по-другому написать")
                    }
                }
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
            } else {
                label("\(title) · \(hits.count)")
                ForEach(hits) { hit in
                    hitRow(hit, media: quick?.isMedia ?? true)
                }
            }
        } else {
            spinner
        }
    }

    /// «Серверы» with nothing typed: an invite or a QR, then the catalog.
    @ViewBuilder
    private var catalog: some View {
        VStack(spacing: 0) {
            SearchActionRow(symbol: "link", title: "Войти по ссылке", sub: "crdc.xyz/+код") {
                invite = ""
                joinShown = true
            }
            Rectangle().fill(Cd.line).frame(height: 1).padding(.leading, 58)
            SearchActionRow(symbol: "qrcode.viewfinder", title: "Сканировать QR", sub: "Приглашение на сервер или друг") {
                scanning = true
            }
        }
        .background(Cd.n2, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .listRowInsets(EdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 14))
        .listRowSeparator(.hidden)
        .listRowBackground(Color.clear)
        let pub = matchingPublicServers
        if !pub.isEmpty {
            label("Каталог")
            ForEach(pub, id: \.id) { server in
                publicServerRow(server)
            }
        } else if publicServers.isEmpty && joining == nil {
            EmptyStateView(mascot: "point", title: "Найдите своё сообщество", message: "Ищите по названию или войдите по приглашению")
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        }
    }

    /// No query yet: «Недавние» (chats and servers I opened last), then «Быстро».
    @ViewBuilder
    private var start: some View {
        let recent = recentPlaces
        if !recent.isEmpty && kind != .messages {
            label("Недавние")
            HStack(alignment: .top, spacing: recent.count >= 4 ? 0 : 18) {
                ForEach(recent) { place in
                    Button {
                        open(place)
                    } label: {
                        VStack(spacing: 6) {
                            placeAvatar(place)
                            emojiText(place.title.split(separator: " ").first.map(String.init) ?? place.title,
                                      font: .onest(12.5, .medium, relativeTo: .caption))
                                .foregroundStyle(Cd.inkMuted)
                                .lineLimit(1)
                        }
                        .frame(width: 62)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(place.title)
                    if recent.count >= 4 && place.id != recent.last?.id { Spacer(minLength: 0) }
                }
            }
            .padding(.horizontal, 16)
            .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
        if kind == .all || kind == .messages {
            label("Быстро")
            let rows = stride(from: 0, to: SearchQuick.allCases.count, by: 2).map { Array(SearchQuick.allCases[$0..<min($0 + 2, SearchQuick.allCases.count)]) }
            VStack(spacing: 8) {
                ForEach(rows.indices, id: \.self) { i in
                    HStack(spacing: 8) {
                        ForEach(rows[i]) { item in
                            SearchQuickTile(symbol: item.symbol, title: item.title) { quick = item }
                        }
                    }
                }
            }
            .listRowInsets(EdgeInsets(top: 4, leading: 14, bottom: 4, trailing: 14))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        }
        if kind == .people {
            EmptyStateView(mascot: "point", title: "Люди и чаты", message: "Ищите по имени или @нику — даже тех, с кем вы ещё не переписывались")
                .listRowSeparator(.hidden)
                .listRowBackground(Color.clear)
        }
    }

    @ViewBuilder
    private var results: some View {
        let chatHits = matchingChats
        let contactHits = matchingContacts
        let serverPeople = matchingPeople(chats: chatHits, contacts: contactHits)
        let nick = nickHit(contacts: contactHits)
        let serverHits = matchingServers
        let publicHits = matchingPublicServers
        let messageHits = (kind == .all || kind == .messages) ? (hits ?? []) : []

        if !chatHits.isEmpty || !contactHits.isEmpty || !serverPeople.isEmpty || nick != nil {
            label("Люди и чаты")
            ForEach(chatHits) { chat in
                Button {
                    openChat(chat)
                } label: {
                    SearchHitRow(title: mark(chat.title), sub: AttributedString(chatSub(chat))) {
                        Avatar(chat: chat, size: 44, presence: chat.isSaved ? nil : app.users.status(chat.peer?.id))
                    }
                }
                .searchRowStyle()
            }
            ForEach(contactHits, id: \.user.id) { contact in
                personRow(contact.user, note: "контакт")
            }
            ForEach(serverPeople, id: \.id) { user in
                personRow(user, note: "написать")
            }
            if let nick {
                personRow(nick, note: "написать")
            }
        }
        if !serverHits.isEmpty || !publicHits.isEmpty {
            label("Серверы")
            ForEach(serverHits) { hit in
                Button {
                    if let channel = hit.channel {
                        app.open(ChatRoute(conversationID: channel.id, title: "#\(channel.name)", kind: .channel, serverID: hit.server.id))
                    } else {
                        app.openServer(hit.server.id)
                    }
                } label: {
                    SearchHitRow(
                        title: mark(hit.server.name),
                        sub: hit.channel.map { mark("# \($0.name)") }
                            ?? AttributedString("\(hit.server.memberCount) \(RuFormat.plural(hit.server.memberCount, "участник", "участника", "участников"))")
                    ) {
                        Avatar(initials: hit.server.initials, tone: hit.server.tone, size: 44, square: true)
                    }
                }
                .searchRowStyle()
            }
            ForEach(publicHits, id: \.id) { server in
                publicServerRow(server)
            }
        }
        if !messageHits.isEmpty {
            label("Сообщения · \(messageHits.count)")
            ForEach(messageHits) { hit in
                hitRow(hit, media: false)
            }
        }
        let nothing = chatHits.isEmpty && contactHits.isEmpty && serverPeople.isEmpty && nick == nil
            && serverHits.isEmpty && publicHits.isEmpty && messageHits.isEmpty
        if nothing && (hits != nil || !(kind == .all || kind == .messages)) {
            EmptyStateView(
                mascot: "think", title: "Ничего не нашлось",
                message: "Попробуйте по-другому написать или поищите по нику: @имя"
            )
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
            ShareLink(item: "Я в Cordice — присоединяйтесь: https://app.cordice.org") {
                Text("Пригласить по ссылке")
                    .font(.cdHeadline)
                    .foregroundStyle(Cd.accentInk)
                    .frame(maxWidth: .infinity)
            }
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
        } else if nothing {
            spinner
        }
    }

    // MARK: Rows

    private func hitRow(_ hit: SearchMessageHit, media: Bool) -> some View {
        let m = hit.message
        let direct = app.chats.chat(m.conversationID).map(ChatsTab.isDirect) ?? false
        let author = app.users.name(m.authorID).split(separator: " ").first.map(String.init) ?? ""
        let place = hit.place.components(separatedBy: " · ").last ?? hit.place
        let title = direct ? hit.place : "\(author) · \(place)"
        let text = media ? mediaTitle(m) : (m.text.isEmpty ? mediaTitle(m) : m.text.replacingOccurrences(of: "\n", with: " "))
        return Button {
            openMessage(m)
        } label: {
            SearchHitRow(title: AttributedString(title), sub: media ? AttributedString(text) : mark(text), trailing: RuFormat.listTime(m.createdAt)) {
                authorAvatar(m.authorID, size: 44)
            }
        }
        .searchRowStyle()
    }

    private func personRow(_ user: Cordice_V1_User, note: String) -> some View {
        let info = UserInfo(user)
        let sub = [info.handle.isEmpty ? nil : info.handle, note].compactMap { $0 }.joined(separator: " · ")
        return HStack(spacing: 8) {
            Button {
                app.users.remember(user)
                app.openDM(with: user.id)
            } label: {
                SearchHitRow(title: mark(info.name), sub: mark(sub)) {
                    Avatar(user: info, size: 44, presence: app.users.status(user.id))
                }
            }
            .buttonStyle(.plain)
            Button {
                app.users.remember(user)
                app.push(.user(user.id, conversationID: nil))
            } label: {
                Image(systemName: "person.crop.circle")
                    .font(.system(size: 17, weight: .medium))
                    .foregroundStyle(Cd.accentInk)
                    .frame(width: 38, height: 38)
                    .background(Cd.accentSoft, in: Circle())
            }
            .buttonStyle(.borderless)
            .accessibilityLabel("Профиль: \(info.name)")
        }
        .searchRowInsets()
    }

    private func publicServerRow(_ server: Cordice_V1_ServerPreview) -> some View {
        let tone = AvatarTone(serverColor: server.avatarColor)
        let count = Int(server.memberCount)
        var sub = "\(count) \(RuFormat.plural(count, "участник", "участника", "участников"))"
        if server.hasDescription_p, !server.description_p.trimmingCharacters(in: .whitespaces).isEmpty {
            sub += " · \(server.description_p)"
        }
        return HStack(spacing: 8) {
            SearchHitRow(title: mark(server.name), sub: AttributedString(sub)) {
                Avatar(initials: RuFormat.initials(server.name), tone: tone, size: 44, square: true)
            }
            Button {
                join(server.id)
            } label: {
                ZStack {
                    Text("Вступить").opacity(joining == server.id ? 0 : 1)
                    if joining == server.id { ProgressView().controlSize(.small).tint(.white) }
                }
                .font(.onest(13.5, .semibold, relativeTo: .footnote))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: 34)
                .background(Cd.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            }
            .buttonStyle(.borderless)
            .disabled(joining != nil)
        }
        .searchRowInsets()
    }

    @ViewBuilder
    private func authorAvatar(_ id: Int64?, size: CGFloat) -> some View {
        if let user = app.users.user(id) {
            Avatar(user: user, size: size)
        } else {
            Avatar(initials: RuFormat.initials(app.users.name(id)), tone: AvatarTone(paletteIndex: 7), size: size)
        }
    }

    @ViewBuilder
    private func placeAvatar(_ place: SearchRecentPlace) -> some View {
        switch place.kind {
        case .chat(let chat):
            Avatar(chat: chat, size: 52, presence: chat.isSaved ? nil : app.users.status(chat.peer?.id))
        case .server(let server):
            Avatar(initials: server.initials, tone: server.tone, size: 52, square: true)
        }
    }

    private func label(_ text: String) -> some View {
        SectionLabel(text: text)
            .padding(.top, 8)
            .listRowInsets(EdgeInsets(top: 4, leading: 18, bottom: 4, trailing: 18))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    private var spinner: some View {
        ProgressView()
            .frame(maxWidth: .infinity)
            .padding(.vertical, 30)
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }

    // MARK: Matching

    private var peopleOn: Bool { kind == .all || kind == .people }
    private var serversOn: Bool { !Launch.mvp && (kind == .all || kind == .servers) }

    /// The launch build has no bots: a chat with one is not found.
    private var searchableChats: [ChatSummary] {
        Launch.mvp ? app.chats.chats.filter { $0.peer?.isBot != true } : app.chats.chats
    }

    /// The last five chats and servers with activity.
    private var recentPlaces: [SearchRecentPlace] {
        let chats = searchableChats.filter { $0.peer?.isSystem != true }.map {
            SearchRecentPlace(kind: .chat($0), date: $0.sortDate)
        }
        let servers = (Launch.mvp ? [] : app.servers.servers).map { server in
            SearchRecentPlace(kind: .server(server), date: server.channels.compactMap { app.chats.channelActivity[$0.id] }.max() ?? .distantPast)
        }
        return Array((chats + servers).sorted { $0.date > $1.date }.prefix(5))
    }

    private var matchingChats: [ChatSummary] {
        guard peopleOn else { return [] }
        return searchableChats.filter { chat in
            chat.title.lowercased().contains(q) || (chat.peer?.username.lowercased().contains(q) ?? false)
        }
    }

    private var matchingContacts: [Cordice_V1_Contact] {
        guard peopleOn else { return [] }
        let dmPeers = Set(app.chats.chats.compactMap { $0.peer?.id })
        return app.contacts.contacts.filter { c in
            c.hasUser && !dmPeers.contains(c.user.id)
                && (c.user.displayName.lowercased().contains(q) || c.user.username.lowercased().contains(q))
        }
    }

    private func matchingPeople(chats: [ChatSummary], contacts: [Cordice_V1_Contact]) -> [Cordice_V1_User] {
        guard peopleOn else { return [] }
        var known = Set(chats.compactMap { $0.peer?.id })
        known.formUnion(contacts.map(\.user.id))
        if let me = app.connection.myUserID { known.insert(me) }
        return people.filter { !known.contains($0.id) }
    }

    private func nickHit(contacts: [Cordice_V1_Contact]) -> Cordice_V1_User? {
        guard peopleOn, people.isEmpty, let user = byNick, user.id != app.connection.myUserID else { return nil }
        let dmPeers = Set(app.chats.chats.compactMap { $0.peer?.id })
        guard !dmPeers.contains(user.id), !contacts.contains(where: { $0.user.id == user.id }) else { return nil }
        return user
    }

    /// My servers by name or by a channel's name.
    private var matchingServers: [SearchServerHit] {
        guard serversOn else { return [] }
        return app.servers.servers.compactMap { server -> SearchServerHit? in
            if server.name.lowercased().contains(q) { return SearchServerHit(server: server, channel: nil) }
            if let channel = server.channels.first(where: { $0.isTextual && $0.name.lowercased().contains(q) }) {
                return SearchServerHit(server: server, channel: channel)
            }
            return nil
        }
    }

    private var matchingPublicServers: [Cordice_V1_ServerPreview] {
        guard serversOn else { return [] }
        return publicServers.filter { !$0.joined && app.servers.server($0.id) == nil }
    }

    private func chatSub(_ chat: ChatSummary) -> String {
        if chat.isSaved { return "сообщения для себя" }
        if ChatsTab.isDirect(chat) {
            if let peer = chat.peer, !peer.username.isEmpty { return "@\(peer.username)" }
            return "личный чат"
        }
        if chat.kind == .broadcast { return "канал · \(chat.memberCount) подп." }
        return "группа · \(chat.memberCount) \(RuFormat.plural(chat.memberCount, "участник", "участника", "участников"))"
    }

    private func mediaTitle(_ message: ChatMessage) -> String {
        if let name = message.media?.filename, !name.isEmpty { return name }
        if let attachment = message.attachment { return attachment }
        return message.text.isEmpty ? "Вложение" : message.text
    }

    /// The query highlighted in accent.
    private func mark(_ text: String) -> AttributedString {
        var s = AttributedString(text)
        guard !q.isEmpty, let range = s.range(of: q, options: .caseInsensitive) else { return s }
        s[range].foregroundColor = Cd.accentInk
        s[range].backgroundColor = Cd.accentSoft
        return s
    }

    // MARK: Requests

    private func searchPeopleAndServers(_ q: String, kind: SearchKind) async {
        people = []
        publicServers = []
        byNick = nil
        let client = app.connection.client
        if !Launch.mvp && q.isEmpty && kind == .servers {
            publicServers = (try? await client.searchPublicServers(nil, limit: 30)) ?? []
            return
        }
        guard q.count >= 2 else { return }
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard !Task.isCancelled else { return }
        let foundPeople = (try? await client.searchUsers(q)) ?? []
        guard !Task.isCancelled else { return }
        for user in foundPeople { app.users.remember(user) }
        people = foundPeople
        // The launch build has no public servers to find.
        var foundServers: [Cordice_V1_ServerPreview] = []
        if !Launch.mvp { foundServers = (try? await client.searchPublicServers(q)) ?? [] }
        guard !Task.isCancelled else { return }
        publicServers = foundServers
        // An exact @nick when the server search found nobody.
        if foundPeople.isEmpty, q.count >= 3, q.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." }) {
            let user = try? await client.userByUsername(q)
            guard !Task.isCancelled else { return }
            if let user { app.users.remember(user) }
            byNick = user
        }
    }

    private func searchMessages(_ q: String, kind: SearchKind, quick: SearchQuick?) async {
        hits = nil
        let files = kind == .files
        let wantText = q.count >= 2 && (kind == .all || kind == .messages)
        if quick == nil && !files && !wantText { return }
        if quick == nil { try? await Task.sleep(nanoseconds: 400_000_000) }
        guard !Task.isCancelled else { return }
        let client = app.connection.client
        let text: String? = q.isEmpty ? nil : q
        var found: [ChatMessage]
        do {
            let result: Cordice_V1_MessageSearchResult
            switch quick {
            case .mentions?: result = try await client.searchEverywhere(text, hasMention: true)
            case .media?: result = try await client.searchEverywhere(text, mediaKind: .photoVideo, hasMention: false)
            case .files?: result = try await client.searchEverywhere(text, mediaKind: .file, hasMention: false)
            case .links?: result = try await client.searchEverywhere(text, hasMention: false, hasLink: true)
            case .pinned?: result = try await client.searchEverywhere(text, hasMention: false, pinned: true)
            case .music?: result = try await client.searchEverywhere(text, mediaKind: .music, hasMention: false)
            case nil:
                result = try await client.searchEverywhere(text, mediaKind: files ? .file : .unspecified, hasMention: false)
            }
            found = result.messages.compactMap { ChatMessage($0) }
        } catch {
            guard quick == nil, !files, !Task.isCancelled else {
                if !Task.isCancelled { hits = [] }
                return
            }
            // Older servers: one chat / server at a time, the recent ones together.
            let chatIDs = app.chats.chats.filter { !$0.e2ee }.prefix(12).map(\.id)
            let serverIDs = app.servers.servers.prefix(6).map(\.id)
            let raw = await withTaskGroup(of: [Cordice_V1_Message].self) { group in
                for id in chatIDs {
                    group.addTask { (try? await client.searchMessages(conversationID: id, query: q, limit: 5).messages) ?? [] }
                }
                for id in serverIDs {
                    group.addTask { (try? await client.searchMessages(serverID: id, query: q, limit: 5).messages) ?? [] }
                }
                var all: [Cordice_V1_Message] = []
                for await list in group { all += list }
                return all
            }
            found = Array(raw.compactMap { ChatMessage($0) }.sorted { $0.createdAt > $1.createdAt }.prefix(40))
        }
        guard !Task.isCancelled else { return }
        app.users.ensure(found.compactMap(\.authorID))
        hits = found.map { SearchMessageHit(message: $0, place: place(of: $0.conversationID)) }
    }

    private func place(of conversationID: Int64) -> String {
        if let chat = app.chats.chat(conversationID) { return chat.title }
        if let ref = app.servers.channel(conversationID) { return "\(ref.server.name) · # \(ref.channel.name)" }
        return "Чат"
    }

    // MARK: Actions

    private func openChat(_ chat: ChatSummary) {
        app.open(ChatRoute(conversationID: chat.id, title: chat.title, kind: chat.kind, serverID: nil))
    }

    private func open(_ place: SearchRecentPlace) {
        switch place.kind {
        case .chat(let chat): openChat(chat)
        case .server(let server): app.openServer(server.id)
        }
    }

    private func openMessage(_ message: ChatMessage) {
        app.openChat(message.conversationID)
    }

    private func join(_ id: Int64) {
        joining = id
        let client = app.connection.client
        Task {
            do {
                _ = try await client.joinPublicServer(id)
                await app.servers.reload()
                app.openServer(id)
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
            joining = nil
        }
    }

    /// The link or code → the root's confirmation (server, members, «Вступить»).
    private func joinInvite() {
        guard let code = CordiceLinks.inviteCode(invite) else { return }
        app.openInvite(code: code)
    }
}

/// A chat or a server of «Недавние».
struct SearchRecentPlace: Identifiable {
    enum Kind {
        case chat(ChatSummary)
        case server(ServerItem)
    }

    var kind: Kind
    var date: Date

    var id: String {
        switch kind {
        case .chat(let c): return "c\(c.id)"
        case .server(let s): return "s\(s.id)"
        }
    }

    var title: String {
        switch kind {
        case .chat(let c): return c.title
        case .server(let s): return s.name
        }
    }
}

// MARK: - Parts

extension View {
    fileprivate func searchRowStyle() -> some View {
        self
            .buttonStyle(.plain)
            .searchRowInsets()
    }

    fileprivate func searchRowInsets() -> some View {
        self
            .listRowInsets(EdgeInsets(top: 0, leading: 14, bottom: 0, trailing: 14))
            .listRowSeparator(.hidden)
            .listRowBackground(Color.clear)
    }
}

/// Avatar, a title (emoji as Twemoji) and a line under it, an optional time on the right (66 pt).
struct SearchHitRow<Leading: View>: View {
    var title: AttributedString
    var sub: AttributedString
    var trailing: String? = nil
    @ViewBuilder var avatar: () -> Leading

    var body: some View {
        HStack(spacing: 12) {
            avatar()
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 8) {
                    Text(title)
                        .font(.cdTitle3)
                        .foregroundStyle(Cd.ink)
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    if let trailing {
                        Text(trailing)
                            .font(.onest(12, .medium, relativeTo: .caption))
                            .monospacedDigit()
                            .foregroundStyle(Cd.inkFaint)
                    }
                }
                Text(sub)
                    .font(.cdSubhead)
                    .foregroundStyle(Cd.inkFaint)
                    .lineLimit(1)
            }
        }
        .frame(minHeight: 66)
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// `.fx-qs span`: 48 pt on n3, the icon in the accent.
private struct SearchQuickTile: View {
    var symbol: String
    var title: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 8) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(Cd.accentInk)
                    .frame(width: 20)
                Text(title)
                    .font(.onest(14, .semibold, relativeTo: .subheadline))
                    .foregroundStyle(Cd.ink)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(Cd.n3, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
            .contentShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// A row of the «Серверы» card: a tile, a title and a line, a chevron.
private struct SearchActionRow: View {
    var symbol: String
    var title: String
    var sub: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: symbol)
                    .font(.system(size: 16, weight: .semibold))
                    .foregroundStyle(Cd.accentInk)
                    .frame(width: 34, height: 34)
                    .background(Cd.n4, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.onest(15.5, .semibold, relativeTo: .body)).foregroundStyle(Cd.ink)
                    Text(sub).font(.cdFootnote).foregroundStyle(Cd.inkFaint)
                }
                Spacer(minLength: 0)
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
