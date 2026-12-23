import CordiceKit
import SwiftUI

/// «Роли» (MF-Servers · 03): higher in the list = more senior, with member counts; @everyone at
/// the bottom with the default rights. Create, edit (Вид · Права · Участники), delete.
struct ServerRolesView: View {
    @Environment(AppModel.self) private var app
    let serverID: Int64
    @State private var roles: [Cordice_V1_Role]?
    @State private var members: [Cordice_V1_ServerMember] = []
    @State private var askName = false
    @State private var newName = ""

    var body: some View {
        List {
            Section {
                ForEach(regular, id: \.id) { r in
                    NavigationLink {
                        ServerRoleEditor(serverID: serverID, role: r, members: members) { Task { await load() } }
                    } label: {
                        HStack(spacing: 12) {
                            Image(systemName: "shield.lefthalf.filled")
                                .foregroundStyle(SrvRoleColor.color(r))
                                .frame(width: 24)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(r.name).font(.cdHeadline).foregroundStyle(Cd.ink)
                                let n = members.filter { $0.roleIds.contains(r.id) }.count
                                if r.permissions & ServerPerm.administrator != 0 {
                                    Text("Администратор · \(SrvFormat.members(n))").font(.cdCaption).foregroundStyle(Cd.danger)
                                } else {
                                    Text(SrvFormat.members(n)).font(.cdCaption).foregroundStyle(Cd.inkFaint)
                                }
                            }
                        }
                    }
                }
            } footer: {
                Text("Роли выше в списке главнее. Цвет ника — от самой высокой роли с цветом.")
            }
            if let everyone {
                Section {
                    NavigationLink {
                        ServerRoleEditor(serverID: serverID, role: everyone, members: members) { Task { await load() } }
                    } label: {
                        VStack(alignment: .leading, spacing: 1) {
                            Text("@everyone").font(.cdHeadline).foregroundStyle(Cd.ink)
                            Text("Права всех участников по умолчанию").font(.cdCaption).foregroundStyle(Cd.inkFaint)
                        }
                    }
                }
            }
            Section {
                Button {
                    newName = ""
                    askName = true
                } label: {
                    Label("Создать роль", systemImage: "plus")
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay { if roles == nil { ProgressView() } }
        .navigationTitle("Роли")
        .navigationBarTitleDisplayMode(.large)
        .task { await load() }
        .refreshable { await load() }
        .alert("Новая роль", isPresented: $askName) {
            TextField("Название", text: $newName)
            Button("Создать") { create() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Цвет и права настроите следом")
        }
    }

    private var regular: [Cordice_V1_Role] {
        (roles ?? []).filter { !$0.isEveryone }.sorted { $0.position > $1.position }
    }

    private var everyone: Cordice_V1_Role? {
        roles?.first { $0.isEveryone }
    }

    private func load() async {
        do {
            roles = try await app.connection.client.roles(serverID: serverID)
        } catch {
            if roles == nil { roles = [] }
            app.showToast(userMessage(for: error), error: true)
        }
        members = await ServerMembersLoader.all(app: app, serverID: serverID)
    }

    private func create() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard !name.isEmpty else { return }
        let client = app.connection.client
        Task {
            do {
                _ = try await client.createRole(serverID: serverID, name: name)
                await load()
                await app.servers.refresh(serverID)
                app.showToast("Роль «\(name)» создана")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

/// One right in the editor.
private struct SrvRight: Identifiable {
    let bit: UInt64
    let title: String
    var sub: String? = nil
    var id: UInt64 { bit }
}

private struct SrvRightGroup: Identifiable {
    let title: String
    let rights: [SrvRight]
    var id: String { title }
}

/// A role: name, colour, display flags and rights by group, «Администратор» apart (board 03).
struct ServerRoleEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let serverID: Int64
    let role: Cordice_V1_Role
    var members: [Cordice_V1_ServerMember] = []
    var onChanged: () -> Void

    @State private var tab = 0
    @State private var holders: Set<Int64> = []
    @State private var addingMembers = false
    @State private var addQuery = ""
    @State private var name = ""
    @State private var color: Int32 = 0
    /// Layer 15: the gradient's second colour (0 — one colour).
    @State private var color2: Int32 = 0
    @State private var hoist = false
    @State private var mentionable = false
    @State private var permissions: UInt64 = 0
    @State private var filled = false
    @State private var saving = false
    @State private var confirmDelete = false
    @State private var query = ""

    private static let groups: [SrvRightGroup] = [
        SrvRightGroup(title: "Общие", rights: [
            SrvRight(bit: ServerPerm.viewChannel, title: "Смотреть каналы"),
            SrvRight(bit: ServerPerm.manageChannels, title: "Управлять каналами", sub: "Создавать, менять и удалять"),
            SrvRight(bit: ServerPerm.manageRoles, title: "Управлять ролями", sub: "Только ниже своей"),
            SrvRight(bit: ServerPerm.manageServer, title: "Управлять сервером", sub: "Название, описание, приглашения"),
            SrvRight(bit: ServerPerm.viewAuditLog, title: "Смотреть журнал аудита"),
        ]),
        SrvRightGroup(title: "Участники", rights: [
            SrvRight(bit: ServerPerm.createInvite, title: "Создавать приглашения"),
            SrvRight(bit: ServerPerm.changeNickname, title: "Менять свой ник"),
            SrvRight(bit: ServerPerm.manageNicknames, title: "Менять ники другим"),
            SrvRight(bit: ServerPerm.timeoutMembers, title: "Тайм-аут"),
            SrvRight(bit: ServerPerm.kickMembers, title: "Выгонять"),
            SrvRight(bit: ServerPerm.banMembers, title: "Банить"),
        ]),
        SrvRightGroup(title: "Текст", rights: [
            SrvRight(bit: ServerPerm.sendMessages, title: "Писать сообщения"),
            SrvRight(bit: ServerPerm.addReactions, title: "Ставить реакции"),
            SrvRight(bit: ServerPerm.readHistory, title: "Читать историю"),
            SrvRight(bit: ServerPerm.createThreads, title: "Создавать треды"),
            SrvRight(bit: ServerPerm.attachFiles, title: "Прикреплять файлы"),
            SrvRight(bit: ServerPerm.mentionEveryone, title: "Упоминать @everyone"),
            SrvRight(bit: ServerPerm.manageMessages, title: "Удалять чужие сообщения"),
        ]),
        SrvRightGroup(title: "Голос", rights: [
            SrvRight(bit: ServerPerm.connect, title: "Подключаться"),
            SrvRight(bit: ServerPerm.speak, title: "Говорить"),
            SrvRight(bit: ServerPerm.stream, title: "Видео и демонстрация"),
            SrvRight(bit: ServerPerm.prioritySpeaker, title: "Приоритетный голос"),
            SrvRight(bit: ServerPerm.muteMembers, title: "Отключать микрофоны другим"),
            SrvRight(bit: ServerPerm.moveMembers, title: "Перемещать между каналами"),
        ]),
    ]

    var body: some View {
        Form {
            if !role.isEveryone {
                Section {
                    Picker("Раздел", selection: $tab) {
                        Text("Вид").tag(0)
                        Text("Права").tag(1)
                        Text("Участники").tag(2)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
            }
            switch role.isEveryone ? 1 : tab {
            case 0: lookSections
            case 1: rightsSections
            default: membersSection
            }
        }
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: tab == 2 ? "Поиск участников" : "Поиск прав")
        .navigationTitle(role.isEveryone ? "@everyone" : role.name)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text(role.isEveryone ? "@everyone" : (name.isEmpty ? role.name : name)).font(.cdHeadline).lineLimit(1)
                    Text(role.isEveryone ? "Права по умолчанию" : SrvFormat.members(holders.count))
                        .font(.cdCaption)
                        .foregroundStyle(Cd.inkFaint)
                }
            }
            ToolbarItem(placement: .confirmationAction) {
                if saving {
                    ProgressView()
                } else {
                    Button("Сохранить") { save() }
                        .disabled(!role.isEveryone && name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
        .confirmationDialog("Удалить роль «\(role.name)»?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) { delete() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Участники останутся на сервере, но потеряют её права.")
        }
        .sheet(isPresented: $addingMembers) { addMembersSheet }
        .onAppear(perform: fill)
        .onChange(of: tab) { _, _ in query = "" }
    }

    // MARK: Вид

    @ViewBuilder
    private var lookSections: some View {
        Section("Название") {
            TextField("Название роли", text: $name)
                .onChange(of: name) { _, v in if v.count > 100 { name = String(v.prefix(100)) } }
        }
        Section {
            colorRow($color, allowNone: true)
            if color != 0 {
                Toggle("Градиент", isOn: Binding(
                    get: { color2 != 0 },
                    set: { on in color2 = on ? Self.secondColor(for: color) : 0 }
                ))
                if color2 != 0 {
                    colorRow($color2, allowNone: false)
                }
            }
        } header: {
            Text("Цвет")
        } footer: {
            if color != 0 {
                Text(color2 != 0 ? "Ник переливается слева направо от первого цвета ко второму." : "Включите градиент, чтобы ник переливался двумя цветами.")
            }
        }
        Section("Отображение") {
            Toggle("Показывать отдельно в списке", isOn: $hoist)
            Toggle("Можно упоминать @\(name.isEmpty ? role.name : name)", isOn: $mentionable)
        }
        Section("Как выглядит") {
            let me = app.meUser.map(UserInfo.init)
            HStack(spacing: 10) {
                if let me {
                    Avatar(user: me, size: 36)
                }
                VStack(alignment: .leading, spacing: 1) {
                    HStack(spacing: 6) {
                        Text(me?.name ?? "Вы")
                            .font(.cdHeadline)
                            .foregroundStyle(SrvRoleColor.style(color: color, color2: color2) ?? AnyShapeStyle(Cd.ink))
                        if let tag = me?.tag { ServerTagChip(tag) }
                    }
                    Text("Так ник выглядит в чате и в списке участников").font(.cdSubhead).foregroundStyle(Cd.inkMuted)
                }
            }
            .padding(.vertical, 2)
        }
        Section {
            Button("Удалить роль", role: .destructive) { confirmDelete = true }
        }
    }

    /// The preset circles; `allowNone` adds «без цвета» (the gradient's second colour has none).
    private func colorRow(_ selection: Binding<Int32>, allowNone: Bool) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 10) {
                ForEach(SrvRoleColor.presets.filter { allowNone || $0 != 0 }, id: \.self) { value in
                    Button {
                        selection.wrappedValue = value
                    } label: {
                        ZStack {
                            Circle()
                                .fill(SrvRoleColor.color(value) ?? Cd.n4)
                                .frame(width: 30, height: 30)
                            if value == 0 {
                                Image(systemName: "slash.circle").foregroundStyle(Cd.inkFaint)
                            }
                        }
                        .overlay(Circle().stroke(Cd.ink, lineWidth: selection.wrappedValue == value ? 2.5 : 0).padding(-3))
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(value == 0 ? "Без цвета" : "Цвет")
                    .accessibilityAddTraits(selection.wrappedValue == value ? .isSelected : [])
                }
            }
            .padding(.vertical, 6)
            .padding(.horizontal, 4)
        }
    }

    /// A pleasant second colour to start the gradient with: the next preset after the first.
    private static func secondColor(for first: Int32) -> Int32 {
        let list = SrvRoleColor.presets.filter { $0 != 0 }
        guard let i = list.firstIndex(of: first) else { return list.first ?? 0x7B61E8 }
        return list[(i + 1) % list.count]
    }

    // MARK: Права

    @ViewBuilder
    private var rightsSections: some View {
        ForEach(filteredGroups) { group in
            Section(group.title) {
                ForEach(group.rights) { right in
                    Toggle(isOn: bit(right.bit)) {
                        VStack(alignment: .leading, spacing: 1) {
                            Text(right.title)
                            if let sub = right.sub {
                                Text(sub).font(.cdCaption).foregroundStyle(Cd.inkFaint)
                            }
                        }
                    }
                }
            }
        }
        if !role.isEveryone && (query.isEmpty || "администратор".contains(query.trimmingCharacters(in: .whitespaces).lowercased())) {
            Section {
                Toggle(isOn: bit(ServerPerm.administrator)) {
                    Text("Администратор").foregroundStyle(Cd.danger)
                }
                .tint(Cd.danger)
            } header: {
                Text("Опасно")
            } footer: {
                Text("Все права и обход ограничений каналов. Давайте только тем, кому доверяете как себе.")
            }
        }
    }

    // MARK: Участники

    private var membersSection: some View {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let list = members.filter { holders.contains($0.user.id) && Self.matches($0, q) }
        return Section {
            Button {
                addingMembers = true
            } label: {
                Label("Добавить участников", systemImage: "person.badge.plus")
            }
            ForEach(list, id: \.user.id) { m in
                memberLine(m)
                    .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                        Button(role: .destructive) {
                            setHolder(m, false)
                        } label: {
                            Label("Убрать", systemImage: "minus.circle")
                        }
                    }
            }
        } footer: {
            if !list.isEmpty { Text("Смахните влево, чтобы убрать роль.") }
        }
    }

    private var addMembersSheet: some View {
        let q = addQuery.trimmingCharacters(in: .whitespaces).lowercased()
        let rest = members.filter { !holders.contains($0.user.id) && Self.matches($0, q) }
        return NavigationStack {
            List(rest, id: \.user.id) { m in
                Button {
                    setHolder(m, true)
                } label: {
                    memberLine(m).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .listStyle(.plain)
            .searchable(text: $addQuery, placement: .navigationBarDrawer(displayMode: .always), prompt: "Поиск участников")
            .navigationTitle("Добавить участников")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { addingMembers = false }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }

    private func memberLine(_ m: Cordice_V1_ServerMember) -> some View {
        let info = UserInfo(m.user)
        return HStack(spacing: 12) {
            Avatar(user: info, size: 38)
            VStack(alignment: .leading, spacing: 1) {
                emojiText(m.hasNick && !m.nick.isEmpty ? m.nick : info.name, font: .cdHeadline)
                    .foregroundStyle(Cd.ink)
                    .lineLimit(1)
                if !info.handle.isEmpty {
                    Text(info.handle).font(.cdCaption).foregroundStyle(Cd.inkFaint)
                }
            }
            Spacer(minLength: 0)
        }
    }

    private static func matches(_ m: Cordice_V1_ServerMember, _ q: String) -> Bool {
        q.isEmpty || m.user.displayName.lowercased().contains(q) || m.user.username.lowercased().contains(q) || (m.hasNick && m.nick.lowercased().contains(q))
    }

    private func setHolder(_ m: Cordice_V1_ServerMember, _ on: Bool) {
        let id = m.user.id
        if on { holders.insert(id) } else { holders.remove(id) }
        let client = app.connection.client
        Task {
            do {
                try await client.setMemberRole(serverID: serverID, userID: id, roleID: role.id, on: on)
                onChanged()
            } catch {
                if on { holders.remove(id) } else { holders.insert(id) }
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private var filteredGroups: [SrvRightGroup] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        guard !q.isEmpty else { return Self.groups }
        return Self.groups.compactMap { g in
            let rights = g.rights.filter { $0.title.lowercased().contains(q) || ($0.sub?.lowercased().contains(q) ?? false) }
            return rights.isEmpty ? nil : SrvRightGroup(title: g.title, rights: rights)
        }
    }

    private func bit(_ b: UInt64) -> Binding<Bool> {
        Binding(
            get: { permissions & b != 0 },
            set: { on in
                if on { permissions |= b } else { permissions &= ~b }
            }
        )
    }

    private func fill() {
        guard !filled else { return }
        name = role.name
        color = role.color
        color2 = role.hasColor2 ? role.color2 : 0
        hoist = role.hoist
        mentionable = role.mentionable
        permissions = role.permissions
        holders = Set(members.filter { $0.roleIds.contains(role.id) }.map(\.user.id))
        filled = true
    }

    /// No first colour — no gradient either.
    private var effectiveColor2: Int32 { color == 0 ? 0 : color2 }

    private func save() {
        let client = app.connection.client
        let n = name.trimmingCharacters(in: .whitespaces)
        let everyone = role.isEveryone
        saving = true
        Task {
            defer { saving = false }
            do {
                _ = try await client.updateRole(
                    serverID: serverID, roleID: role.id,
                    name: everyone || n == role.name ? nil : n,
                    color: everyone || color == role.color ? nil : color,
                    color2: everyone || effectiveColor2 == (role.hasColor2 ? role.color2 : 0) ? nil : effectiveColor2,
                    hoist: everyone || hoist == role.hoist ? nil : hoist,
                    mentionable: everyone || mentionable == role.mentionable ? nil : mentionable,
                    permissions: permissions == role.permissions ? nil : permissions
                )
                onChanged()
                await app.servers.refresh(serverID)
                app.showToast("Роль сохранена")
                dismiss()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func delete() {
        let client = app.connection.client
        Task {
            do {
                try await client.deleteRole(serverID: serverID, roleID: role.id)
                onChanged()
                await app.servers.refresh(serverID)
                app.showToast("Роль удалена", symbol: "trash.fill")
                dismiss()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}
