import CordiceKit
import PhotosUI
import SwiftUI
import UIKit

/// «Инфо группы» (board «MF-Groups»): the Telegram-like card (photo over the cover, name,
/// «N участников · частная группа»), Звук · Поиск · Звонок · Ещё, the description, shared media,
/// the members with their roles. Admins get «Изменить» (name, description, «Запретить
/// копирование», администраторы) and the member actions. Invite links, join requests, permissions
/// and the action log have no backend for groups and are not shown.
struct GroupInfoView: View {
    @Environment(AppModel.self) private var app
    let conversationID: Int64

    @State private var conv: Cordice_V1_Conversation?
    @State private var failed: String?
    @State private var editing = false
    @State private var adding = false
    @State private var searching = false
    @State private var pickingPhoto = false
    @State private var photoItem: PhotosPickerItem?
    @State private var localPhoto: UIImage?
    @State private var uploading = false
    @State private var confirmLeave = false
    @State private var confirmClear = false
    @State private var removeTarget: Cordice_V1_ConversationMember?
    @State private var confirmRemove = false

    var body: some View {
        Group {
            if let conv {
                content(conv)
            } else if let failed {
                EmptyStateView(symbol: "wifi.exclamationmark", title: "Не загрузилось", message: failed, actionTitle: "Повторить") {
                    Task { await load() }
                }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task(id: conversationID) { await load() }
        .photosPicker(isPresented: $pickingPhoto, selection: $photoItem, matching: .images)
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            upload(item)
        }
        .navigationDestination(isPresented: $editing) {
            GroupEditPage(conversationID: conversationID) { Task { await load() } }
        }
        .sheet(isPresented: $adding) {
            GroupAddMembersSheet(conversationID: conversationID, already: Set(conv?.members.map(\.user.id) ?? [])) {
                Task { await load() }
            }
        }
        .sheet(isPresented: $searching) {
            GroupSearchSheet(conversationID: conversationID, title: title, kind: isBroadcast ? .broadcast : .group)
        }
        .confirmationDialog("Покинуть «\(title)»?", isPresented: $confirmLeave, titleVisibility: .visible) {
            Button("Покинуть", role: .destructive) { leave(clear: false) }
            Button("Покинуть и очистить у себя", role: .destructive) { leave(clear: true) }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Вернуться можно только по приглашению. История останется у других участников.")
        }
        .confirmationDialog("Очистить историю?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Очистить", role: .destructive) { clearHistory() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Только у вас — у остальных сообщения останутся.")
        }
        .confirmationDialog(
            "Удалить \(removeTarget.map { UserInfo($0.user).name } ?? "") из группы?",
            isPresented: $confirmRemove, titleVisibility: .visible
        ) {
            Button("Удалить", role: .destructive) { if let m = removeTarget { remove(m) } }
            Button("Отмена", role: .cancel) {}
        }
    }

    // MARK: Derived

    private var isBroadcast: Bool { conv?.kind == .broadcast }

    private var title: String {
        guard let conv else { return "Группа" }
        if conv.hasTitle, !conv.title.isEmpty { return conv.title }
        return app.chats.chat(conversationID)?.title ?? (isBroadcast ? "Канал" : "Группа")
    }

    private var myRole: Cordice_V1_MemberRole {
        guard let conv else { return .member }
        if let me = app.connection.myUserID, let mine = conv.members.first(where: { $0.user.id == me }) { return mine.role }
        return conv.hasMembership ? conv.membership.role : .member
    }

    private var isAdmin: Bool { myRole == .owner || myRole == .admin }

    private var muted: Bool { app.chats.chat(conversationID)?.isMuted ?? false }

    private func canRemove(_ m: Cordice_V1_ConversationMember) -> Bool {
        guard m.user.id != app.connection.myUserID, m.role != .owner else { return false }
        return myRole == .owner || (myRole == .admin && m.role != .admin)
    }

    // MARK: Content

    private func content(_ conv: Cordice_V1_Conversation) -> some View {
        let members = GroupRoles.sorted(conv.members)
        return List {
            Section {
                VStack(spacing: 12) {
                    ProfileHeaderCard(
                        name: title,
                        initials: RuFormat.initials(title),
                        tone: AvatarTone(serverColor: conv.avatarColor),
                        avatarURL: conv.hasAvatarURL ? URL(string: conv.avatarURL) : nil,
                        square: true,
                        subtitle: isBroadcast
                            ? "\(conv.memberCount) \(RuFormat.plural(Int(conv.memberCount), "подписчик", "подписчика", "подписчиков")) · канал"
                            : "\(SrvFormat.members(Int(conv.memberCount))) · частная группа",
                        localAvatar: localPhoto,
                        avatarBusy: uploading,
                        onAvatarTap: isAdmin ? { pickingPhoto = true } : nil
                    )
                    actions
                }
            }
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 0, leading: 0, bottom: 0, trailing: 0))

            if conv.hasAbout, !conv.about.isEmpty {
                Section("Описание") {
                    emojiText(conv.about, font: .cdBody)
                        .foregroundStyle(Cd.ink)
                        .textSelection(.enabled)
                }
            }

            Section {
                Button {
                    app.push(.chatMedia(conversationID: conversationID))
                } label: {
                    Label("Медиа, файлы, ссылки и голосовые", systemImage: "photo.on.rectangle.angled")
                }
            }

            Section {
                if isAdmin {
                    Button {
                        adding = true
                    } label: {
                        Label(isBroadcast ? "Добавить подписчиков" : "Добавить участников", systemImage: "person.badge.plus")
                    }
                }
                ForEach(members, id: \.user.id) { m in
                    memberRow(m)
                }
            } header: {
                Text("\(isBroadcast ? "Подписчики" : "Участники") · \(conv.memberCount)")
            }
        }
        .listStyle(.insetGrouped)
        .refreshable { await load() }
        .toolbar {
            if isAdmin {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Изменить") { editing = true }
                }
            }
        }
        .task(id: members.count) {
            for m in members { app.users.remember(m.user) }
            app.users.loadPresence(members.map(\.user.id))
        }
    }

    /// Звук · Поиск · Звонок · Ещё — equal tiles.
    private var actions: some View {
        GlassEffectContainer(spacing: 8) {
            HStack(spacing: 8) {
                if muted {
                    ProfileActionTile(symbol: "bell.slash.fill", title: "Без звука") { setNotify(.all, until: 0) }
                } else {
                    ProfileMenuTile(symbol: "bell.fill", title: "Звук") {
                        Button("На 1 час") { setNotify(.all, until: SrvFormat.nowMs + 3_600_000) }
                        Button("На 8 часов") { setNotify(.all, until: SrvFormat.nowMs + 28_800_000) }
                        Button("На 2 дня") { setNotify(.all, until: SrvFormat.nowMs + 172_800_000) }
                        Button("До включения") { setNotify(.all, until: ConversationNotify.forever) }
                        Divider()
                        Button {
                            setNotify(.mentions, until: 0)
                        } label: {
                            Label("Только @упоминания", systemImage: "at")
                        }
                    }
                }
                ProfileActionTile(symbol: "magnifyingglass", title: "Поиск") { searching = true }
                // The launch build has no group calls.
                if !isBroadcast && !Launch.mvp {
                    ProfileActionTile(symbol: "phone.fill", title: "Звонок") { call() }
                }
                ProfileMenuTile(symbol: "ellipsis", title: "Ещё") {
                    Button {
                        confirmClear = true
                    } label: {
                        Label("Очистить историю", systemImage: "trash")
                    }
                    Button(role: .destructive) {
                        confirmLeave = true
                    } label: {
                        Label(isBroadcast ? "Покинуть канал" : "Покинуть группу", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                }
            }
        }
    }

    private func memberRow(_ m: Cordice_V1_ConversationMember) -> some View {
        let info = UserInfo(m.user)
        let me = m.user.id == app.connection.myUserID
        let seen = app.users.lastSeenText(m.user.id)
        return Button {
            if !me { app.push(.user(m.user.id, conversationID: nil)) }
        } label: {
            HStack(spacing: 12) {
                Avatar(user: info, size: 40, presence: app.users.status(m.user.id))
                VStack(alignment: .leading, spacing: 1) {
                    emojiText(me ? "\(info.name) (вы)" : info.name, font: .cdHeadline)
                        .foregroundStyle(Cd.ink)
                        .lineLimit(1)
                    if let seen {
                        Text(seen)
                            .font(.cdCaption)
                            .foregroundStyle(seen == "в сети" ? Cd.success : Cd.inkFaint)
                    }
                }
                Spacer(minLength: 4)
                if let label = GroupRoles.label(m.role) {
                    Text(label).font(.cdCaption).foregroundStyle(Cd.inkFaint)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .swipeActions(edge: .trailing, allowsFullSwipe: false) {
            if canRemove(m) {
                Button(role: .destructive) {
                    removeTarget = m
                    confirmRemove = true
                } label: {
                    Label("Удалить", systemImage: "person.badge.minus")
                }
            }
            if myRole == .owner && !me && m.role != .owner {
                Button {
                    setAdmin(m, m.role != .admin)
                } label: {
                    Label(m.role == .admin ? "Разжаловать" : "Админ", systemImage: "shield")
                }
                .tint(Cd.success)
            }
        }
        .contextMenu {
            if !me {
                Button { app.push(.user(m.user.id, conversationID: nil)) } label: { Label("Профиль", systemImage: "person") }
                Button { app.openDM(with: m.user.id) } label: { Label("Написать", systemImage: "bubble.left") }
            }
            if myRole == .owner && !me && m.role != .owner {
                Button { setAdmin(m, m.role != .admin) } label: {
                    Label(m.role == .admin ? "Разжаловать" : "Назначить админом", systemImage: "shield")
                }
            }
            if canRemove(m) {
                Button(role: .destructive) {
                    removeTarget = m
                    confirmRemove = true
                } label: {
                    Label("Удалить из группы", systemImage: "person.badge.minus")
                }
            }
        }
    }

    // MARK: Actions

    private func load() async {
        do {
            conv = try await app.connection.client.getConversation(conversationID)
            failed = nil
        } catch {
            if conv == nil { failed = userMessage(for: error) }
        }
    }

    private func perform(_ done: String?, _ work: @escaping (RpcClient) async throws -> Void) {
        let client = app.connection.client
        Task {
            do {
                try await work(client)
                if let done { app.showToast(done) }
                await load()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func setAdmin(_ m: Cordice_V1_ConversationMember, _ admin: Bool) {
        perform(admin ? "Назначен админом" : "Больше не админ") { [conversationID] client in
            try await client.setGroupAdmin(conversationID: conversationID, userID: m.user.id, admin: admin)
        }
    }

    private func remove(_ m: Cordice_V1_ConversationMember) {
        perform("Удалён(а) из группы") { [conversationID] client in
            try await client.removeGroupMember(conversationID: conversationID, userID: m.user.id)
        }
    }

    private func setNotify(_ level: Cordice_V1_NotifyLevel, until: Int64) {
        let client = app.connection.client
        Task {
            do {
                try await client.setChatNotify(conversationID: conversationID, level: level, mutedUntilMs: until)
                await app.chats.reload()
                if level == .mentions {
                    app.showToast("Только @упоминания", symbol: "at")
                } else {
                    app.showToast(until == 0 ? "Звук включён" : "Без звука", symbol: until == 0 ? "bell.fill" : "bell.slash.fill")
                }
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func call() {
        Task { _ = try? await app.calls.startCall(conversationID: conversationID, video: false) }
    }

    private func upload(_ item: PhotosPickerItem) {
        uploading = true
        Task {
            if let image = await GroupPhoto.apply(item, conversationID: conversationID, app: app) {
                localPhoto = image
            }
            uploading = false
            photoItem = nil
        }
    }

    private func clearHistory() {
        perform("История очищена") { [conversationID] client in
            try await client.clearHistory(conversationID: conversationID, forEveryone: false)
        }
        Task { await app.chats.reload() }
    }

    private func leave(clear: Bool) {
        let client = app.connection.client
        Task {
            do {
                if clear { try? await client.clearHistory(conversationID: conversationID, forEveryone: false) }
                try await client.leaveGroup(conversationID: conversationID)
                app.currentPath = []
                await app.chats.reload()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

/// Roles of a group: order and labels.
enum GroupRoles {
    static func rank(_ r: Cordice_V1_MemberRole) -> Int {
        switch r {
        case .owner: return 0
        case .admin: return 1
        default: return 2
        }
    }

    static func label(_ r: Cordice_V1_MemberRole) -> String? {
        switch r {
        case .owner: return "создатель"
        case .admin: return "админ"
        default: return nil
        }
    }

    static func sorted(_ list: [Cordice_V1_ConversationMember]) -> [Cordice_V1_ConversationMember] {
        list.sorted {
            rank($0.role) != rank($1.role) ? rank($0.role) < rank($1.role) : UserInfo($0.user).name < UserInfo($1.user).name
        }
    }
}

extension GroupPhoto {
    /// A picked photo → square JPEG → uploaded as the group photo; the image on success.
    @MainActor
    static func apply(_ item: PhotosPickerItem, conversationID: Int64, app: AppModel) async -> UIImage? {
        guard let data = try? await item.loadTransferable(type: Data.self), let jpeg = squareJPEG(data) else {
            app.showToast("Не получилось открыть фото", error: true)
            return nil
        }
        do {
            try await upload(jpeg, conversationID: conversationID, client: app.connection.client)
            app.showToast("Фото обновлено")
            await app.chats.reload()
            return UIImage(data: jpeg)
        } catch {
            app.showToast(userMessage(for: error), error: true)
            return nil
        }
    }
}

/// «Изменить группу»: photo, name with the counter, description; the type (always private —
/// public groups have no backend) with «Запрет пересылки» and «Автоудаление»; Администраторы · Участники.
private struct GroupEditPage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let conversationID: Int64
    var onChanged: () -> Void

    @State private var conv: Cordice_V1_Conversation?
    @State private var title = ""
    @State private var about = ""
    @State private var noForwards = false
    @State private var ttl = 0
    @State private var filled = false
    @State private var saving = false
    @State private var photoItem: PhotosPickerItem?
    @State private var localPhoto: UIImage?
    @State private var uploading = false

    var body: some View {
        Form {
            Section {
                PhotosPicker(selection: $photoItem, matching: .images) {
                    ZStack {
                        if let localPhoto {
                            Image(uiImage: localPhoto)
                                .resizable()
                                .scaledToFill()
                                .frame(width: 84, height: 84)
                                .clipShape(RoundedRectangle(cornerRadius: 26, style: .continuous))
                        } else if let conv {
                            Avatar(
                                initials: RuFormat.initials(conv.title), tone: AvatarTone(serverColor: conv.avatarColor), size: 84, square: true,
                                url: conv.hasAvatarURL ? URL(string: conv.avatarURL) : nil
                            )
                        }
                        RoundedRectangle(cornerRadius: 26, style: .continuous)
                            .fill(.black.opacity(0.35))
                            .frame(width: 84, height: 84)
                        if uploading {
                            ProgressView().tint(.white)
                        } else {
                            Image(systemName: "camera.fill")
                                .font(.system(size: 22, weight: .semibold))
                                .foregroundStyle(.white)
                        }
                    }
                }
                .buttonStyle(.plain)
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .accessibilityLabel("Сменить фото")
            }
            Section {
                TextField("Название группы", text: $title)
                    .onChange(of: title) { _, v in if v.count > 64 { title = String(v.prefix(64)) } }
            } header: {
                Text("Название")
            } footer: {
                Text("\(title.count)/64").frame(maxWidth: .infinity, alignment: .trailing)
            }
            Section("Описание") {
                TextField("О чём группа", text: $about, axis: .vertical)
                    .lineLimit(2...6)
                    .onChange(of: about) { _, v in if v.count > 255 { about = String(v.prefix(255)) } }
            }
            Section {
                LabeledContent {
                    Text("Частная")
                } label: {
                    Label("Тип группы", systemImage: "lock")
                }
                // Same rows and dialogs as a DM's profile (the web: «Same row in group panels»): what
                // affects everyone goes through a sheet with its conditions.
                ChatNoForwardsRow(conversationID: conversationID, on: noForwards, canChange: true) { on in
                    noForwards = on
                    onChanged()
                }
                ChatAutoDeleteRow(conversationID: conversationID, ttl: ttl, canChange: true) { value in
                    ttl = value
                    onChanged()
                }
            }
            if let conv {
                Section {
                    NavigationLink {
                        GroupAdminsPage(conversationID: conversationID, onChanged: onChanged)
                    } label: {
                        LabeledContent {
                            Text("\(conv.members.filter { $0.role == .owner || $0.role == .admin }.count)")
                        } label: {
                            Label("Администраторы", systemImage: "shield")
                        }
                    }
                    Button {
                        dismiss()
                    } label: {
                        LabeledContent {
                            Text("\(conv.memberCount)")
                        } label: {
                            Label("Участники", systemImage: "person.2")
                        }
                    }
                    .foregroundStyle(Cd.ink)
                }
            }
        }
        .navigationTitle("Изменить")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if saving {
                    ProgressView()
                } else {
                    Button("Готово") { save() }
                        .disabled(title.trimmingCharacters(in: .whitespaces).isEmpty || conv == nil)
                }
            }
        }
        .task { await load() }
        .onChange(of: photoItem) { _, item in
            guard let item else { return }
            uploading = true
            Task {
                if let image = await GroupPhoto.apply(item, conversationID: conversationID, app: app) {
                    localPhoto = image
                    onChanged()
                }
                uploading = false
                photoItem = nil
            }
        }
    }

    private func load() async {
        guard let c = try? await app.connection.client.getConversation(conversationID) else { return }
        conv = c
        if !filled {
            title = c.hasTitle ? c.title : ""
            about = c.hasAbout ? c.about : ""
            noForwards = c.noForwards
            ttl = Int(c.messageTtlSeconds)
            filled = true
        }
    }

    private func save() {
        guard let conv else { return }
        let t = title.trimmingCharacters(in: .whitespaces)
        let a = about.trimmingCharacters(in: .whitespacesAndNewlines)
        let oldTitle = conv.hasTitle ? conv.title : ""
        let oldAbout = conv.hasAbout ? conv.about : ""
        guard t != oldTitle || a != oldAbout else {
            dismiss()
            return
        }
        let client = app.connection.client
        saving = true
        Task {
            defer { saving = false }
            do {
                _ = try await client.editGroup(conversationID: conversationID, title: t == oldTitle ? nil : t, about: a == oldAbout ? nil : a)
                onChanged()
                await app.chats.reload()
                dismiss()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

/// «Администраторы»: the creator and admins; the creator adds and demotes them.
private struct GroupAdminsPage: View {
    @Environment(AppModel.self) private var app
    let conversationID: Int64
    var onChanged: () -> Void

    @State private var conv: Cordice_V1_Conversation?
    @State private var adding = false
    @State private var demoteTarget: Cordice_V1_ConversationMember?
    @State private var confirmDemote = false

    private var amOwner: Bool {
        guard let conv, let me = app.connection.myUserID else { return false }
        return conv.members.first { $0.user.id == me }?.role == .owner
    }

    var body: some View {
        let admins = GroupRoles.sorted((conv?.members ?? []).filter { $0.role == .owner || $0.role == .admin })
        List {
            Section {
                ForEach(admins, id: \.user.id) { m in
                    let info = UserInfo(m.user)
                    let isOwner = m.role == .owner
                    HStack(spacing: 12) {
                        Avatar(user: info, size: 40, presence: app.users.status(m.user.id))
                        VStack(alignment: .leading, spacing: 1) {
                            emojiText(info.name, font: .cdHeadline).foregroundStyle(Cd.ink).lineLimit(1)
                            Text(isOwner ? "Создатель" : "Админ").font(.cdCaption).foregroundStyle(Cd.inkFaint)
                        }
                    }
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        if amOwner && !isOwner {
                            Button(role: .destructive) {
                                demoteTarget = m
                                confirmDemote = true
                            } label: {
                                Label("Разжаловать", systemImage: "shield.slash")
                            }
                        }
                    }
                    .contextMenu {
                        if amOwner && !isOwner {
                            Button(role: .destructive) {
                                demoteTarget = m
                                confirmDemote = true
                            } label: {
                                Label("Разжаловать", systemImage: "shield.slash")
                            }
                        }
                    }
                }
                if amOwner {
                    Button {
                        adding = true
                    } label: {
                        Label("Добавить администратора", systemImage: "person.badge.plus")
                    }
                }
            } footer: {
                Text("Админы помогают управлять группой: меняют название и описание, добавляют и удаляют участников.")
            }
        }
        .listStyle(.insetGrouped)
        .overlay { if conv == nil { ProgressView() } }
        .navigationTitle("Администраторы")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $adding) {
            NavigationStack {
                let rest = (conv?.members ?? []).filter { $0.role != .owner && $0.role != .admin }
                List {
                    if rest.isEmpty {
                        Text("Все участники уже админы.").font(.cdSubhead).foregroundStyle(Cd.inkFaint)
                    }
                    ForEach(rest, id: \.user.id) { m in
                        Button {
                            adding = false
                            setAdmin(m, true)
                        } label: {
                            HStack(spacing: 12) {
                                Avatar(user: UserInfo(m.user), size: 40, presence: app.users.status(m.user.id))
                                VStack(alignment: .leading, spacing: 1) {
                                    emojiText(UserInfo(m.user).name, font: .cdHeadline).foregroundStyle(Cd.ink).lineLimit(1)
                                    if let seen = app.users.lastSeenText(m.user.id) {
                                        Text(seen).font(.cdCaption).foregroundStyle(seen == "в сети" ? Cd.success : Cd.inkFaint)
                                    }
                                }
                                Spacer()
                            }
                            .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .listStyle(.insetGrouped)
                .navigationTitle("Добавить администратора")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Отмена") { adding = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .confirmationDialog(
            "Разжаловать \(demoteTarget.map { UserInfo($0.user).name.components(separatedBy: " ").first ?? "" } ?? "")?",
            isPresented: $confirmDemote, titleVisibility: .visible
        ) {
            Button("Разжаловать", role: .destructive) { if let m = demoteTarget { setAdmin(m, false) } }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Останется в группе обычным участником.")
        }
    }

    private func load() async {
        if let c = try? await app.connection.client.getConversation(conversationID) {
            conv = c
            app.users.loadPresence(c.members.map(\.user.id))
        }
    }

    private func setAdmin(_ m: Cordice_V1_ConversationMember, _ admin: Bool) {
        let client = app.connection.client
        Task {
            do {
                try await client.setGroupAdmin(conversationID: conversationID, userID: m.user.id, admin: admin)
                app.showToast(admin ? "Назначен админом" : "Больше не админ")
                onChanged()
                await load()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

/// «Поиск» from group info: messages of this group by words; a tap opens the chat.
private struct GroupSearchSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let conversationID: Int64
    let title: String
    let kind: ChatKind
    @State private var query = ""
    @State private var results: [ChatMessage] = []
    @State private var searching = false

    var body: some View {
        NavigationStack {
            List(results) { m in
                Button {
                    dismiss()
                    app.open(ChatRoute(conversationID: conversationID, title: title, kind: kind, serverID: nil))
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            emojiText(app.users.name(m.authorID), font: .cdHeadline)
                                .foregroundStyle(Cd.ink)
                                .lineLimit(1)
                            emojiText(m.preview, font: .cdSubhead)
                                .foregroundStyle(Cd.inkMuted)
                                .lineLimit(2)
                        }
                        Spacer(minLength: 6)
                        Text(RuFormat.listTime(m.createdAt))
                            .font(.cdCaption)
                            .foregroundStyle(Cd.inkFaint)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
            .overlay {
                if searching && results.isEmpty {
                    ProgressView()
                } else if results.isEmpty && query.trimmingCharacters(in: .whitespaces).count >= 2 {
                    EmptyStateView(mascot: "think", title: "Ничего не нашлось", message: "Попробуйте другие слова")
                }
            }
            .navigationTitle("Поиск по группе")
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
            let found = try await app.connection.client.searchMessages(conversationID: conversationID, query: q, limit: 40)
            guard !Task.isCancelled else { return }
            results = found.messages.compactMap { ChatMessage($0) }
            app.users.ensure(results.compactMap(\.authorID))
        } catch {
            if !Task.isCancelled { results = [] }
        }
    }
}

/// «Добавить участников»: the people picker minus those already inside.
private struct GroupAddMembersSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let conversationID: Int64
    let already: Set<Int64>
    var onAdded: () -> Void
    @State private var picked: [Cordice_V1_User] = []
    @State private var busy = false

    var body: some View {
        NavigationStack {
            GroupPeoplePicker(picked: $picked, exclude: already)
                .navigationTitle("Добавить участников")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Отмена") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        if busy {
                            ProgressView()
                        } else {
                            Button(picked.isEmpty ? "Добавить" : "Добавить · \(picked.count)") { add() }
                                .disabled(picked.isEmpty)
                        }
                    }
                }
        }
    }

    private func add() {
        let client = app.connection.client
        let ids = picked.map(\.id)
        busy = true
        Task {
            defer { busy = false }
            do {
                try await client.addGroupMembers(conversationID: conversationID, userIDs: ids)
                app.showToast(ids.count == 1 ? "Участник добавлен" : "Участники добавлены")
                onAdded()
                dismiss()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}
