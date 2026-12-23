import CordiceKit
import SwiftUI

/// «Настройки сервера» (MF-Servers · 02, «Все разделы по группам»): each section shows only
/// with the matching right; the owner also gets «Передать сервер» and «Удалить сервер».
struct ServerSettingsView: View {
    @Environment(AppModel.self) private var app
    let serverID: Int64
    @State private var invites: Int?
    @State private var bans: Int?

    var body: some View {
        if let server = app.servers.server(serverID), let full = app.servers.full(serverID) {
            list(server, full)
        } else if !app.servers.loaded {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            EmptyStateView(mascot: "think", title: "Сервер недоступен")
        }
    }

    private func list(_ server: ServerItem, _ full: Cordice_V1_ServerFull) -> some View {
        let s = app.servers
        let owner = s.isOwner(serverID)
        return List {
            Section {
                HStack(spacing: 14) {
                    Avatar(initials: server.initials, tone: server.tone, size: 56, square: true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(server.name).font(.cdTitle3).foregroundStyle(Cd.ink)
                        Text(owner ? "Вы создатель" : SrvFormat.members(server.memberCount))
                            .font(.cdSubhead)
                            .foregroundStyle(Cd.inkFaint)
                    }
                }
                .padding(.vertical, 4)
            }

            if s.can(serverID, ServerPerm.manageServer) || s.can(serverID, ServerPerm.manageChannels) {
            Section("Сервер") {
                if s.can(serverID, ServerPerm.manageServer) {
                    NavigationLink {
                        ServerOverviewView(serverID: serverID)
                    } label: {
                        Label("Обзор", systemImage: "info.circle")
                    }
                }
                if s.can(serverID, ServerPerm.manageChannels) {
                    NavigationLink {
                        ServerChannelsAdminView(serverID: serverID)
                    } label: {
                        LabeledContent {
                            Text("\(full.channels.count)")
                        } label: {
                            Label("Каналы", systemImage: "number")
                        }
                    }
                }
            }
            }

            if s.can(serverID, ServerPerm.manageServer) {
                Section {
                    Toggle(isOn: Binding(get: { full.server.isPublic }, set: { setPublic($0) })) {
                        Label {
                            VStack(alignment: .leading, spacing: 1) {
                                Text("Каталог сообществ")
                                Text(full.server.isPublic ? "Сервер находят в поиске, вступить может любой" : "Сервер видят только по приглашению")
                                    .font(.cdCaption)
                                    .foregroundStyle(Cd.inkFaint)
                            }
                        } icon: {
                            Image(systemName: "safari")
                        }
                    }
                } header: {
                    Text("Сообщество")
                }
            }

            Section("Люди") {
                NavigationLink {
                    ServerMembersView(serverID: serverID)
                } label: {
                    LabeledContent {
                        Text("\(server.memberCount)")
                    } label: {
                        Label("Участники", systemImage: "person.2")
                    }
                }
                if s.can(serverID, ServerPerm.manageRoles) {
                    NavigationLink {
                        ServerRolesView(serverID: serverID)
                    } label: {
                        LabeledContent {
                            Text("\(full.roles.filter { !$0.isEveryone }.count)")
                        } label: {
                            Label("Роли", systemImage: "shield.lefthalf.filled")
                        }
                    }
                }
                if s.can(serverID, ServerPerm.manageServer) || s.can(serverID, ServerPerm.createInvite) {
                    NavigationLink {
                        ServerInvitesView(serverID: serverID)
                    } label: {
                        LabeledContent {
                            if let invites { Text("\(invites)") }
                        } label: {
                            Label("Приглашения", systemImage: "link")
                        }
                    }
                }
                if s.can(serverID, ServerPerm.banMembers) {
                    NavigationLink {
                        ServerBansView(serverID: serverID)
                    } label: {
                        LabeledContent {
                            if let bans { Text("\(bans)") }
                        } label: {
                            Label("Баны", systemImage: "nosign")
                        }
                    }
                }
            }

            if owner {
                Section {
                    NavigationLink {
                        ServerTransferView(serverID: serverID)
                    } label: {
                        Label("Передать сервер", systemImage: "person.crop.circle.badge.checkmark")
                    }
                    NavigationLink {
                        ServerDeleteView(serverID: serverID)
                    } label: {
                        Label("Удалить сервер", systemImage: "trash")
                            .foregroundStyle(Cd.danger)
                    }
                } header: {
                    Text("Опасная зона")
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Настройки сервера")
        .navigationBarTitleDisplayMode(.large)
        .refreshable {
            await app.servers.refresh(serverID)
            await loadCounts()
        }
        .task(id: serverID) { await loadCounts() }
    }

    private func loadCounts() async {
        let client = app.connection.client
        if app.servers.can(serverID, ServerPerm.createInvite) || app.servers.can(serverID, ServerPerm.manageServer) {
            invites = (try? await client.invites(serverID: serverID))?.count
        }
        if app.servers.can(serverID, ServerPerm.banMembers) {
            bans = (try? await client.bans(serverID: serverID))?.count
        }
    }

    private func setPublic(_ on: Bool) {
        let client = app.connection.client
        Task {
            do {
                _ = try await client.updateServer(serverID, isPublic: on)
                await app.servers.refresh(serverID)
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

// MARK: - Обзор

/// «Обзор»: name, description, public listing, colour (`servers.updateServer`).
struct ServerOverviewView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let serverID: Int64

    @State private var name = ""
    @State private var about = ""
    @State private var isPublic = false
    @State private var color: Int32 = 1
    /// Layer 15: the tag members may wear (2–4 letters / digits) and its emoji.
    @State private var tag = ""
    @State private var tagBadge = ""
    @State private var badgePicker = false
    @State private var loaded = false
    @State private var saving = false

    var body: some View {
        Form {
            Section {
                HStack {
                    Spacer()
                    Avatar(initials: RuFormat.initials(name.isEmpty ? "?" : name), tone: AvatarTone(serverColor: color), size: 88, square: true)
                    Spacer()
                }
                .listRowBackground(Color.clear)
                ServerColorPicker(selection: $color)
                    .listRowBackground(Color.clear)
            }
            Section("Название") {
                TextField("Название сервера", text: $name)
                    .onChange(of: name) { _, v in if v.count > 100 { name = String(v.prefix(100)) } }
            }
            Section {
                TextField("О чём сервер", text: $about, axis: .vertical)
                    .lineLimit(3...8)
                    .onChange(of: about) { _, v in if v.count > 300 { about = String(v.prefix(300)) } }
            } header: {
                Text("Описание")
            } footer: {
                Text("Видно в приглашении и каталоге")
            }
            Section {
                HStack(spacing: 12) {
                    Button {
                        badgePicker = true
                    } label: {
                        Group {
                            if tagBadge.isEmpty {
                                Image(systemName: "face.smiling")
                                    .font(.system(size: 20, weight: .semibold))
                                    .foregroundStyle(Cd.accentInk)
                            } else {
                                EmojiImage(tagBadge, size: 24)
                            }
                        }
                        .frame(width: 36, height: 36)
                        .background(Cd.n3, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Эмодзи тега")
                    TextField("Например, AURA", text: $tag)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                        .onChange(of: tag) { _, v in
                            let clean = String(v.filter { $0.isLetter || $0.isNumber }.prefix(4))
                            if clean != v { tag = clean }
                        }
                    if !tag.isEmpty {
                        ServerTagChip(tag: tag, badge: tagBadge)
                    }
                }
                if !tag.isEmpty || !tagBadge.isEmpty {
                    Button("Убрать тег", role: .destructive) {
                        tag = ""
                        tagBadge = ""
                    }
                }
            } header: {
                Text("Тег сервера")
            } footer: {
                Text(tagInvalid ? "Тег — от 2 до 4 букв или цифр." : "Участники смогут носить его рядом с ником: выбирается в своём профиле.")
            }
        }
        .navigationTitle("Обзор")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if saving {
                    ProgressView()
                } else {
                    Button("Сохранить") { save() }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || !loaded || tagInvalid)
                }
            }
        }
        .sheet(isPresented: $badgePicker) {
            NavigationStack {
                EmojiPicker(onPick: { e in
                    tagBadge = e
                    badgePicker = false
                }, selected: tagBadge.isEmpty ? [] : [tagBadge])
                .navigationTitle("Эмодзи тега")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Отмена") { badgePicker = false }
                    }
                }
            }
            .presentationDetents([.medium, .large])
        }
        .onAppear(perform: fill)
    }

    /// A tag is 2–4 characters (or none at all).
    private var tagInvalid: Bool { !tag.isEmpty && tag.count < 2 }

    private func fill() {
        guard !loaded, let s = app.servers.full(serverID)?.server else { return }
        name = s.name
        about = s.hasDescription_p ? s.description_p : ""
        isPublic = s.isPublic
        color = (1...8).contains(s.avatarColor) ? s.avatarColor : 1
        tag = s.hasTag ? s.tag : ""
        tagBadge = s.hasTagBadge ? s.tagBadge : ""
        loaded = true
    }

    private func save() {
        guard let old = app.servers.full(serverID)?.server else { return }
        let n = name.trimmingCharacters(in: .whitespaces)
        let d = about.trimmingCharacters(in: .whitespacesAndNewlines)
        // No tag — no badge either (empty strings remove both).
        let newTag = tag
        let newBadge = tag.isEmpty ? "" : tagBadge
        let tagChanged = newTag != (old.hasTag ? old.tag : "") || newBadge != (old.hasTagBadge ? old.tagBadge : "")
        let client = app.connection.client
        saving = true
        Task {
            defer { saving = false }
            do {
                _ = try await client.updateServer(
                    serverID,
                    name: n == old.name ? nil : n,
                    description: d == (old.hasDescription_p ? old.description_p : "") ? nil : d,
                    color: color == old.avatarColor ? nil : color,
                    isPublic: isPublic == old.isPublic ? nil : isPublic,
                    tag: tagChanged ? newTag : nil,
                    tagBadge: tagChanged ? newBadge : nil
                )
                await app.servers.refresh(serverID)
                app.showToast("Сохранено")
                dismiss()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

// MARK: - Передать / удалить

/// «Передать сервер»: pick a member, confirm, done — I stay a member.
struct ServerTransferView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let serverID: Int64
    @State private var members: [Cordice_V1_ServerMember]?
    @State private var query = ""
    @State private var target: Cordice_V1_User?
    @State private var confirm = false

    var body: some View {
        List {
            Section {
                ForEach(shown, id: \.user.id) { m in
                    Button {
                        target = m.user
                        confirm = true
                    } label: {
                        HStack(spacing: 12) {
                            Avatar(user: UserInfo(m.user), size: 40)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(m.hasNick ? m.nick : UserInfo(m.user).name).font(.cdHeadline).foregroundStyle(Cd.ink)
                                Text(UserInfo(m.user).handle).font(.cdFootnote).foregroundStyle(Cd.inkFaint)
                            }
                        }
                    }
                    .buttonStyle(.plain)
                }
            } footer: {
                Text("Новый создатель получит все права. Вы останетесь на сервере участником.")
            }
        }
        .overlay {
            if members == nil { ProgressView() }
        }
        .searchable(text: $query, prompt: "Ник или имя")
        .navigationTitle("Передать сервер")
        .navigationBarTitleDisplayMode(.inline)
        .task { members = await ServerMembersLoader.all(app: app, serverID: serverID) }
        .confirmationDialog(
            "Передать сервер \(target.map { UserInfo($0).name } ?? "")?",
            isPresented: $confirm, titleVisibility: .visible
        ) {
            Button("Передать", role: .destructive) { transfer() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Вернуть права сможет только новый создатель.")
        }
    }

    private var shown: [Cordice_V1_ServerMember] {
        let me = app.connection.myUserID
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return (members ?? []).filter { m in
            m.user.id != me && !m.user.bot &&
                (q.isEmpty || m.user.displayName.lowercased().contains(q) || m.user.username.lowercased().contains(q) || (m.hasNick && m.nick.lowercased().contains(q)))
        }
    }

    private func transfer() {
        guard let target else { return }
        let client = app.connection.client
        Task {
            do {
                try await client.transferOwnership(serverID: serverID, to: target.id)
                await app.servers.refresh(serverID)
                app.showToast("Сервер передан")
                dismiss()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

/// «Удалить сервер»: type the name to confirm (board: «Название + …»).
struct ServerDeleteView: View {
    @Environment(AppModel.self) private var app
    let serverID: Int64
    @State private var typed = ""
    @State private var deleting = false

    var body: some View {
        let server = app.servers.server(serverID)
        let name = server?.name ?? ""
        Form {
            Section {
                VStack(spacing: 10) {
                    Image(systemName: "trash.fill")
                        .font(.system(size: 28))
                        .foregroundStyle(Cd.danger)
                        .frame(width: 60, height: 60)
                        .background(Cd.dangerSoft, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                    Text("Удалить «\(name)»?")
                        .font(.cdTitle3)
                        .foregroundStyle(Cd.ink)
                    Text("\(SrvFormat.members(server?.memberCount ?? 0)) потеряют все каналы, сообщения и файлы. Это нельзя отменить.")
                        .font(.cdSubhead)
                        .foregroundStyle(Cd.inkMuted)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            }
            Section("Введите название сервера") {
                TextField(name, text: $typed)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
            Section {
                Button(role: .destructive) {
                    delete()
                } label: {
                    HStack {
                        Spacer()
                        if deleting { ProgressView() } else { Text("Удалить навсегда").font(.cdHeadline) }
                        Spacer()
                    }
                }
                .disabled(typed.trimmingCharacters(in: .whitespaces) != name || name.isEmpty || deleting)
            }
        }
        .navigationTitle("Удалить сервер")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func delete() {
        let client = app.connection.client
        deleting = true
        Task {
            do {
                try await client.deleteServer(serverID)
                app.servers.forget(serverID)
                app.currentPath = []
                app.showToast("Сервер удалён", symbol: "trash.fill")
                await app.servers.reload()
            } catch {
                deleting = false
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}
