import CordiceKit
import SwiftUI
import UIKit

/// A person (Profile-M, MF-Groups «Профиль»): cover and avatar (story ring), name, @username,
/// presence and status, «Написать · Звонок · Видео» on glass, the friend button, bio, link,
/// mutual friends, shared media and notifications of our DM, block and report.
struct UserProfileView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let userID: Int64
    let conversationID: Int64?

    @State private var fetched: Cordice_V1_User?
    @State private var mutual: [Cordice_V1_User] = []
    @State private var dmID: Int64?
    @State private var busyFriend = false
    @State private var confirmBlock = false
    @State private var confirmRemoveFriend = false
    @State private var confirmClear = false
    @State private var reporting = false

    private var user: Cordice_V1_User? { app.users.raw[userID] ?? fetched }
    private var isMe: Bool { userID == app.connection.myUserID }
    private var blocked: Bool { app.contacts.blocked.contains(userID) }

    var body: some View {
        Group {
            if let user {
                content(user)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task(id: userID) { await load() }
        .sheet(isPresented: $confirmBlock) {
            BlockUserSheet(name: user.map { UserInfo($0).name } ?? "") {
                confirmBlock = false
                toggleBlock()
            }
        }
        .confirmationDialog("Удалить из друзей?", isPresented: $confirmRemoveFriend, titleVisibility: .visible) {
            Button("Удалить из друзей", role: .destructive) { removeFriend() }
            Button("Отмена", role: .cancel) {}
        }
        .confirmationDialog("Удалить чат?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) { clear(forEveryone: true) }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Переписка пропадёт у вас и у собеседника. Это нельзя отменить.")
        }
        .sheet(isPresented: $reporting) {
            UserReportSheet(userID: userID, name: user.map { UserInfo($0).name } ?? "")
                .presentationDetents([.medium, .large])
        }
    }

    // MARK: Content

    private func content(_ user: Cordice_V1_User) -> some View {
        let info = UserInfo(user)
        // Calls go into our DM, so only when there is one (Android); «Написать» opens or starts it.
        let canTalk = !isMe && !user.system && !user.bot && !blocked && dmID != nil
        return List {
            Section {
                UserProfileHeader(user: user, info: info)
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))

            // Opened from our DM (its header): the chat already has «Звонок» / «Видео» in its top bar
            // and «Написать» is where I came from — no duplicates (the web's chat panel), only the friend button.
            if !isMe && (conversationID == nil || (!user.system && !user.bot)) {
                Section {
                    // One row: the tiles and the friend button share a single 8 pt rhythm, no list separator between them.
                    VStack(spacing: 8) {
                        if conversationID == nil {
                            GlassEffectContainer(spacing: 8) {
                                HStack(spacing: 8) {
                                    if !user.system {
                                        ProfileActionTile(symbol: "bubble.left.fill", title: "Написать") { write(user) }
                                    }
                                    if canTalk {
                                        ProfileActionTile(symbol: "phone.fill", title: "Звонок") { call(video: false) }
                                        ProfileActionTile(symbol: "video.fill", title: "Видео") { call(video: true) }
                                    }
                                    ProfileMenuTile(symbol: "ellipsis", title: "Ещё") { moreMenu(user) }
                                }
                            }
                        }
                        if !user.system && !user.bot {
                            friendButton
                        }
                    }
                    .listRowSeparator(.hidden)
                }
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets(top: 4, leading: 0, bottom: 4, trailing: 0))
            }

            aboutSection(user)

            if !mutual.isEmpty || dmID != nil {
                Section("Общее") {
                    if !mutual.isEmpty {
                        NavigationLink {
                            MutualFriendsPage(users: mutual)
                        } label: {
                            ChatPanelRow(icon: "users", title: "Общие друзья", value: "\(mutual.count)", trailing: .none)
                        }
                    }
                    if let dm = dmID, !isMe {
                        Button {
                            app.push(.chatMedia(conversationID: dm))
                        } label: {
                            ChatPanelRow(icon: "images", title: "Медиа, файлы и ссылки")
                        }
                        .buttonStyle(.plain)
                    }
                }
            }

            if let dm = dmID, !isMe {
                ConversationNotifySection(conversationID: dm)
            }

            if !isMe && !user.system {
                Section("Безопасность") {
                    // A bot's chat has neither (the web: `!chat.bot`); either side of a DM may change both.
                    if let dm = dmID, !user.bot {
                        let chat = app.chats.chat(dm)
                        ChatNoForwardsRow(conversationID: dm, on: chat?.noForwards ?? false, canChange: true)
                        ChatAutoDeleteRow(conversationID: dm, ttl: chat?.messageTTL ?? 0, canChange: true)
                    }
                    if blocked {
                        // Undoing a block is harmless: right away, no dialog.
                        Button {
                            toggleBlock()
                        } label: {
                            ChatPanelRow(icon: "prohibit", title: "Разблокировать", trailing: .none)
                        }
                        .buttonStyle(.plain)
                    } else {
                        Button {
                            confirmBlock = true
                        } label: {
                            ChatPanelRow(icon: "prohibit", title: "Заблокировать", trailing: .none, danger: true)
                        }
                        .buttonStyle(.plain)
                        .accessibilityHint("Откроет условия блокировки")
                    }
                    Button {
                        reporting = true
                    } label: {
                        ChatPanelRow(icon: "flag", title: "Пожаловаться", trailing: .none, danger: true)
                    }
                    .buttonStyle(.plain)
                }
            }

            if dmID != nil, !isMe {
                Section {
                    Button {
                        confirmClear = true
                    } label: {
                        ChatPanelRow(icon: "trash", title: "Удалить чат", trailing: .none, danger: true)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await load() }
    }

    /// «О себе» (the web's chat panel): the bio (or that there is none), the username — a tap copies
    /// it, a long press shares the profile link — and since when they are in Cordice. Bots skip the bio.
    @ViewBuilder
    private func aboutSection(_ user: Cordice_V1_User) -> some View {
        let bio = user.hasBio ? user.bio.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        if !user.bot || !user.username.isEmpty || user.createdAtMs > 0 {
            Section(user.bot ? "Юзернейм" : "О себе") {
                if !user.bot {
                    if bio.isEmpty {
                        Text("Пока ничего о себе не рассказал.")
                            .font(.cdBody)
                            .foregroundStyle(Cd.inkFaint)
                    } else {
                        emojiText(bio, font: .cdBody)
                            .foregroundStyle(Cd.ink)
                            .textSelection(.enabled)
                    }
                }
                if !user.username.isEmpty {
                    let link = CordiceLinks.profileURL(user.username)
                    Button {
                        UIPasteboard.general.string = "@\(user.username)"
                        app.showToast("Скопировано: @\(user.username)", symbol: "doc.on.doc.fill")
                    } label: {
                        ChatPanelRow(icon: "at", title: "@\(user.username)", value: "Имя пользователя", trailing: .none)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Копировать юзернейм")
                    .contextMenu {
                        Button {
                            UIPasteboard.general.string = link
                            app.showToast("Ссылка скопирована", symbol: "doc.on.doc.fill")
                        } label: {
                            Label("Копировать ссылку", systemImage: "link")
                        }
                        if let url = URL(string: link) {
                            ShareLink(item: url) {
                                Label("Поделиться профилем", systemImage: "square.and.arrow.up")
                            }
                        }
                    }
                }
                // Layer 25: only when the person's «Номер телефона» / «День рождения» rules let me see them.
                if user.hasPhone, !user.phone.isEmpty {
                    Button {
                        UIPasteboard.general.string = user.phone
                        app.showToast("Номер скопирован", symbol: "doc.on.doc.fill")
                    } label: {
                        ChatPanelRow(icon: "phone", title: MeFormat.phone(user.phone), value: "Телефон", trailing: .none)
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Копировать номер")
                }
                if user.hasBirthday, let text = MeBirthday.text(user.birthday) {
                    HStack(spacing: 14) {
                        Image(systemName: "birthday.cake")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(Cd.inkMuted)
                            .frame(width: 24)
                        Text(text)
                            .font(.cdBody)
                            .foregroundStyle(Cd.ink)
                            .lineLimit(1)
                        Spacer(minLength: 8)
                        Text("День рождения")
                            .font(.cdBody)
                            .foregroundStyle(Cd.inkFaint)
                            .lineLimit(1)
                    }
                    .accessibilityElement(children: .combine)
                }
                if user.createdAtMs > 0 {
                    ChatPanelRow(icon: "identification-badge", title: "В Cordice", value: Self.since(user.createdAtMs), trailing: .none)
                }
            }
        }
    }

    /// «с 12 октября 2025».
    private static func since(_ ms: Int64) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMMM yyyy"
        return "с " + f.string(from: Date(timeIntervalSince1970: TimeInterval(ms) / 1000))
    }

    /// «Ещё»: share the contact, mute our DM, delete the chat, report, block.
    @ViewBuilder
    private func moreMenu(_ user: Cordice_V1_User) -> some View {
        if !user.username.isEmpty {
            ShareLink(item: "\(UserInfo(user).name) в Cordice: \(CordiceLinks.profileURL(user.username))") {
                Label("Поделиться контактом", systemImage: "square.and.arrow.up")
            }
        }
        if let dm = dmID {
            let muted = app.chats.chat(dm)?.isMuted ?? false
            Button {
                setMuted(!muted, conversationID: dm)
            } label: {
                Label(muted ? "Включить звук" : "Без звука", systemImage: muted ? "bell" : "bell.slash")
            }
            Button(role: .destructive) {
                confirmClear = true
            } label: {
                Label("Удалить чат", systemImage: "trash")
            }
        }
        if !user.system {
            Divider()
            Button {
                reporting = true
            } label: {
                Label("Пожаловаться", systemImage: "flag")
            }
            Button(role: blocked ? nil : .destructive) {
                if blocked { toggleBlock() } else { confirmBlock = true }
            } label: {
                Label(blocked ? "Разблокировать" : "Заблокировать", systemImage: blocked ? "hand.raised.slash" : "hand.raised")
            }
        }
    }

    private func setMuted(_ on: Bool, conversationID: Int64) {
        let client = app.connection.client
        Task {
            do {
                try await client.setChatNotify(conversationID: conversationID, level: .all, mutedUntilMs: on ? ConversationNotify.forever : 0)
                await app.chats.reload()
                app.showToast(on ? "Без звука" : "Звук включён", symbol: on ? "bell.slash.fill" : "bell.fill")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    /// Add / request sent / accept / friends (`contacts.*`).
    @ViewBuilder
    private var friendButton: some View {
        let contacts = app.contacts
        if contacts.isFriend(userID) {
            Menu {
                Button("Удалить из друзей", role: .destructive) { confirmRemoveFriend = true }
            } label: {
                friendLabel("Друзья", symbol: "person.crop.circle.badge.checkmark", prominent: false)
            }
        } else if let incoming = contacts.incoming.first(where: { $0.fromUserID == userID }) {
            HStack(spacing: 10) {
                Button {
                    respond(incoming, accept: true)
                } label: {
                    friendLabel("Принять заявку", symbol: "person.crop.circle.badge.plus", prominent: true)
                }
                .buttonStyle(.plain)
                Button {
                    respond(incoming, accept: false)
                } label: {
                    friendLabel("Отклонить", symbol: "xmark", prominent: false)
                }
                .buttonStyle(.plain)
            }
        } else if let outgoing = contacts.outgoingRequest(to: userID) {
            Menu {
                Button("Отменить заявку", role: .destructive) { cancel(outgoing) }
            } label: {
                friendLabel("Заявка отправлена", symbol: "clock", prominent: false)
            }
        } else if !blocked {
            Button {
                addFriend()
            } label: {
                friendLabel("Добавить в друзья", symbol: "person.badge.plus", prominent: true)
            }
            .buttonStyle(.plain)
        }
    }

    private func friendLabel(_ title: String, symbol: String, prominent: Bool) -> some View {
        HStack(spacing: 8) {
            if busyFriend {
                ProgressView().tint(prominent ? .white : Cd.ink)
            } else {
                Image(systemName: symbol)
            }
            Text(title)
        }
        .font(.cdHeadline)
        .foregroundStyle(prominent ? Color.white : Cd.ink)
        .frame(maxWidth: .infinity, minHeight: 48)
        .contentShape(Capsule())
        .cdGlassCapsule(tint: prominent ? Cd.accent : nil, interactive: true)
    }

    // MARK: Loading

    private func load() async {
        let client = app.connection.client
        app.users.loadPresence([userID])
        if let u = try? await client.getUser(userID) {
            app.users.remember(u)
            fetched = u
        }
        if let id = conversationID {
            dmID = id
        } else if let chat = app.chats.chats.first(where: { $0.kind == .dm && $0.peer?.id == userID }) {
            dmID = chat.id
        }
        if !isMe, let list = try? await client.mutualFriends(userID) {
            mutual = list
            app.users.loadPresence(list.map(\.id))
        }
    }

    // MARK: Actions

    /// «Написать»: back to the DM it came from, or the existing DM pushed on top, or a new DM
    /// (`messages.createDm`) then that.
    private func write(_ user: Cordice_V1_User) {
        if let id = conversationID, id == dmID, case .chat(let r)? = app.currentPath.dropLast().last, r.conversationID == id {
            dismiss()
            return
        }
        if let dmID {
            app.push(.chat(ChatRoute(conversationID: dmID, title: app.chats.chat(dmID)?.title ?? UserInfo(user).name, kind: .dm, serverID: nil)))
            return
        }
        let client = app.connection.client
        Task {
            do {
                let c = try await client.createDm(userID: userID)
                dmID = c.id
                await app.chats.reload()
                app.push(.chat(ChatRoute(conversationID: c.id, title: UserInfo(user).name, kind: .dm, serverID: nil)))
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func call(video: Bool) {
        let client = app.connection.client
        Task {
            do {
                let id: Int64
                if let dmID {
                    id = dmID
                } else {
                    let dm = try await client.createDm(userID: userID)
                    id = dm.id
                    dmID = dm.id
                }
                _ = try? await app.calls.startCall(conversationID: id, video: video)
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func friendAction(_ done: String, _ work: @escaping () async throws -> Void) {
        busyFriend = true
        Task {
            defer { busyFriend = false }
            do {
                try await work()
                await app.contacts.reload()
                app.showToast(done)
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func addFriend() {
        let contacts = app.contacts
        friendAction("Заявка отправлена") { [userID] in
            try await contacts.sendRequest(userID)
        }
    }

    private func respond(_ r: Cordice_V1_FriendRequest, accept: Bool) {
        let client = app.connection.client
        friendAction(accept ? "Теперь вы друзья" : "Заявка отклонена") {
            if accept { try await client.acceptFriendRequest(r.id) } else { try await client.declineFriendRequest(r.id) }
        }
    }

    private func cancel(_ r: Cordice_V1_FriendRequest) {
        let client = app.connection.client
        friendAction("Заявка отменена") {
            try await client.cancelFriendRequest(r.id)
        }
    }

    private func removeFriend() {
        let client = app.connection.client
        friendAction("Удалён(а) из друзей") { [userID] in
            try await client.removeFriend(userID)
        }
    }

    private func toggleBlock() {
        let contacts = app.contacts
        let wasBlocked = blocked
        Task {
            do {
                if wasBlocked {
                    try await contacts.unblock(userID)
                    app.showToast("Разблокирован(а)")
                } else {
                    try await contacts.block(userID)
                    app.showToast("Заблокирован(а)", symbol: "hand.raised.fill")
                }
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func clear(forEveryone: Bool) {
        guard let dmID else { return }
        let client = app.connection.client
        Task {
            do {
                try await client.clearHistory(conversationID: dmID, forEveryone: forEveryone)
                await app.chats.reload()
                app.showToast("История очищена")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

/// Cover, the avatar over its edge (story ring when there are stories), name, @username ·
/// presence, the custom status chip.
private struct UserProfileHeader: View {
    @Environment(AppModel.self) private var app
    var user: Cordice_V1_User
    var info: UserInfo

    var body: some View {
        let stories = !Launch.mvp && app.stories.hasStories(user.id)
        let unseen = stories && app.stories.hasUnseen(user.id)
        let presence = app.users.presence[user.id]
        let seen = app.users.lastSeenText(user.id)
        let cs = ContactsStore.live(presence?.hasCustomStatus == true ? presence?.customStatus : nil)
        let csEmoji = cs.flatMap { $0.hasEmoji && !$0.emoji.isEmpty ? $0.emoji : nil }
        let csText = cs.flatMap { $0.hasText && !$0.text.isEmpty ? $0.text : nil }
        ProfileHeaderCard(
            name: info.name,
            initials: info.initials,
            tone: info.tone,
            avatarURL: info.avatarURL,
            coverURL: user.hasCoverURL ? URL(string: user.coverURL) : nil,
            presence: app.users.status(user.id),
            subtitle: [info.handle, seen ?? ""].filter { !$0.isEmpty }.joined(separator: " · "),
            subtitleColor: seen == "в сети" ? Cd.success : Cd.inkFaint,
            storyUnseen: stories ? unseen : nil,
            onAvatarTap: stories ? { app.storyViewerUser = user.id } : nil
        ) {
            if user.bot {
                Text("бот")
                    .font(.cdCaption)
                    .foregroundStyle(Cd.accentInk)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Cd.accentSoft, in: Capsule())
                    .padding(.top, 6)
            }
            if csEmoji != nil || csText != nil {
                ProfileStatusChip(emoji: csEmoji, text: csText)
            }
        }
        .padding(.bottom, 4)
    }
}

/// «Общие друзья»: the people we both know, as rows (from the profile's «Общее»).
private struct MutualFriendsPage: View {
    @Environment(AppModel.self) private var app
    var users: [Cordice_V1_User]

    var body: some View {
        List(users, id: \.id) { u in
            let info = UserInfo(u)
            Button {
                app.push(.user(u.id, conversationID: nil))
            } label: {
                HStack(spacing: 12) {
                    Avatar(user: info, size: 40, presence: app.users.status(u.id))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(info.name).font(.cdBody.weight(.medium)).foregroundStyle(Cd.ink).lineLimit(1)
                        if !info.handle.isEmpty {
                            Text(info.handle).font(.cdFootnote).foregroundStyle(Cd.inkFaint).lineLimit(1)
                        }
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .meListStyle()
        .navigationTitle("Общие друзья")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// «Пожаловаться»: a reason, optional details, and «также заблокировать».
private struct UserReportSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let userID: Int64
    let name: String
    @State private var reason: Cordice_V1_ReportReason = .spam
    @State private var details = ""
    @State private var alsoBlock = false
    @State private var sending = false

    var body: some View {
        NavigationStack {
            Form {
                Section("Причина") {
                    Picker("Причина", selection: $reason) {
                        ForEach(ReportReasons.all, id: \.self) { r in
                            Text(ReportReasons.title(r)).tag(r)
                        }
                    }
                    .pickerStyle(.inline)
                    .labelsHidden()
                }
                Section {
                    TextField("Что случилось (необязательно)", text: $details, axis: .vertical)
                        .lineLimit(2...5)
                } footer: {
                    Text("Жалобу увидит команда Cordice. \(name) не узнает, кто пожаловался.")
                }
                if !app.contacts.blocked.contains(userID) {
                    Section {
                        Toggle("Также заблокировать", isOn: $alsoBlock)
                    }
                }
            }
            .navigationTitle("Пожаловаться")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if sending {
                        ProgressView()
                    } else {
                        Button("Отправить") { send() }
                    }
                }
            }
        }
    }

    private func send() {
        let client = app.connection.client
        let contacts = app.contacts
        let d = details
        let r = reason
        let block = alsoBlock
        sending = true
        Task {
            defer { sending = false }
            do {
                try await client.report(reason: r, userID: userID, details: d)
                if block { try? await contacts.block(userID) }
                app.showToast("Жалоба отправлена — спасибо")
                dismiss()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}
