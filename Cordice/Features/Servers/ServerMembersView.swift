import CordiceKit
import SwiftUI

/// All members of a server, page by page (`members.getMembers`).
enum ServerMembersLoader {
    @MainActor
    static func all(app: AppModel, serverID: Int64) async -> [Cordice_V1_ServerMember] {
        let client = app.connection.client
        var out: [Cordice_V1_ServerMember] = []
        var after: Int64?
        do {
            repeat {
                let page = try await client.members(serverID: serverID, after: after)
                out += page.members
                for m in page.members { app.users.remember(m.user) }
                let next: Int64? = page.hasNextAfter ? page.nextAfter : nil
                if page.members.isEmpty || next == after { break }
                after = next
            } while after != nil && out.count < 5000
        } catch {
            if out.isEmpty { app.showToast(userMessage(for: error), error: true) }
        }
        return out
    }
}

/// Timeout presets (board: 60 с … 1 неделя), seconds.
enum SrvTimeout {
    static let presets: [Int64] = [60, 300, 600, 3600, 86_400, 604_800]

    static func title(_ s: Int64) -> String {
        switch s {
        case 60: return "60 с"
        case 300: return "5 мин"
        case 600: return "10 мин"
        case 3600: return "1 час"
        case 86_400: return "1 день"
        default: return "1 неделя"
        }
    }
}

private struct SrvMemberRef: Identifiable {
    let id: Int64
}

/// «Участники» like Discord's member list (layer 15): a section per hoisted role, then «В сети» /
/// «Не в сети»; names in the role colour (gradient with `color2`), server tags, custom statuses,
/// nameplates behind the rows. Search and a role / newcomers filter on top; a tap opens the member
/// card, swipes moderate (with the rights).
struct ServerMembersView: View {
    @Environment(AppModel.self) private var app
    let serverID: Int64

    @State private var members: [Cordice_V1_ServerMember]?
    @State private var roles: [Cordice_V1_Role] = []
    @State private var query = ""
    @State private var roleFilter: Int64?
    @State private var newOnly = false
    @State private var card: SrvMemberRef?
    @State private var kickTarget: Cordice_V1_ServerMember?
    @State private var banTarget: Cordice_V1_ServerMember?
    @State private var banReason = ""
    @State private var confirmKick = false
    @State private var askBan = false

    private var weekAgo: Int64 { SrvFormat.nowMs - 7 * 86_400_000 }

    var body: some View {
        let sections = SrvMemberGrouping.sections(shown, roles: roles) { SrvMemberGrouping.isOnline(app.users.status($0)) }
        List {
            ForEach(sections) { section in
                Section {
                    ForEach(section.members, id: \.user.id) { m in
                        let info = UserInfo(m.user)
                        Button {
                            card = SrvMemberRef(id: m.user.id)
                        } label: {
                            ServerMemberListRow(member: m, roles: roles)
                        }
                        .buttonStyle(.plain)
                        .listRowInsets(EdgeInsets())
                        .listRowBackground(
                            MemberRowBackground(nameplate: info.nameplateURL, online: SrvMemberGrouping.isOnline(app.users.status(info.id)))
                        )
                        .swipeActions(edge: .trailing, allowsFullSwipe: false) { swipes(m) }
                        .contextMenu {
                            if m.user.id != app.connection.myUserID {
                                Button { app.openDM(with: m.user.id) } label: { Label("Написать", systemImage: "bubble.left") }
                            }
                            Button { app.push(.user(m.user.id, conversationID: nil)) } label: { Label("Профиль", systemImage: "person") }
                        }
                    }
                } header: {
                    Text("\(section.title) — \(section.members.count)")
                        .font(.onest(12, .semibold, relativeTo: .caption))
                        .tracking(0.4)
                        .foregroundStyle(Cd.inkFaint)
                        .textCase(nil)
                        .lineLimit(1)
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(Cd.n1)
        .overlay {
            if members == nil {
                ProgressView()
            } else if shown.isEmpty {
                EmptyStateView(mascot: "think", title: "Никого", message: "Попробуйте другой ник или снимите фильтр")
            }
        }
        .searchable(text: $query, prompt: "Ник или имя")
        .navigationTitle("Участники")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Picker("Фильтр", selection: Binding(get: { filterTag }, set: { setFilter($0) })) {
                        Text("Все").tag(Int64(0))
                        ForEach(roles, id: \.id) { r in
                            Text(r.name).tag(r.id)
                        }
                        Text("Новички").tag(Int64(-1))
                    }
                } label: {
                    Image(systemName: roleFilter == nil && !newOnly ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                }
                .accessibilityLabel("Фильтр")
            }
        }
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $card) { ref in
            ServerMemberCard(serverID: serverID, userID: ref.id, members: members ?? [], roles: roles) {
                Task { await load() }
            }
            .presentationDetents([.medium, .large])
        }
        .confirmationDialog("Выгнать \(kickTarget.map { UserInfo($0.user).name } ?? "")?", isPresented: $confirmKick, titleVisibility: .visible) {
            Button("Выгнать", role: .destructive) { if let m = kickTarget { kick(m) } }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Сможет вернуться по приглашению.")
        }
        .alert("Забанить \(banTarget.map { UserInfo($0.user).name } ?? "")?", isPresented: $askBan) {
            TextField("Причина — увидят модераторы", text: $banReason)
            Button("Забанить", role: .destructive) { if let m = banTarget { ban(m) } }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Не сможет вернуться ни по одной ссылке, пока его не разбанят.")
        }
    }

    // MARK: Filter

    private var filterTag: Int64 { newOnly ? -1 : (roleFilter ?? 0) }

    private func setFilter(_ tag: Int64) {
        newOnly = tag == -1
        roleFilter = tag > 0 ? tag : nil
    }

    private var shown: [Cordice_V1_ServerMember] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return (members ?? []).filter { m in
            let matches = q.isEmpty || m.user.displayName.lowercased().contains(q) || m.user.username.lowercased().contains(q) ||
                (m.hasNick && m.nick.lowercased().contains(q))
            let role = roleFilter.map { m.roleIds.contains($0) } ?? true
            return matches && role && (!newOnly || m.joinedAtMs >= weekAgo)
        }
        .sorted { $0.joinedAtMs > $1.joinedAtMs }
    }

    // MARK: Moderation

    private func canModerate(_ m: Cordice_V1_ServerMember) -> Bool {
        m.user.id != app.connection.myUserID && m.user.id != app.servers.full(serverID)?.server.ownerID
    }

    @ViewBuilder
    private func swipes(_ m: Cordice_V1_ServerMember) -> some View {
        if canModerate(m) {
            if app.servers.can(serverID, ServerPerm.banMembers) {
                Button {
                    banTarget = m
                    banReason = ""
                    askBan = true
                } label: {
                    Label("Забанить", systemImage: "nosign")
                }
                .tint(Cd.danger)
            }
            if app.servers.can(serverID, ServerPerm.kickMembers) {
                Button {
                    kickTarget = m
                    confirmKick = true
                } label: {
                    Label("Выгнать", systemImage: "door.left.hand.open")
                }
                .tint(Cd.pulse)
            }
            if app.servers.can(serverID, ServerPerm.timeoutMembers) {
                Button {
                    card = SrvMemberRef(id: m.user.id)
                } label: {
                    Label("Тайм-аут", systemImage: "clock")
                }
                .tint(Cd.warn)
            }
        }
    }

    private func load() async {
        let client = app.connection.client
        if let list = try? await client.roles(serverID: serverID) {
            roles = list.filter { !$0.isEveryone }.sorted { $0.position > $1.position }
        }
        members = await ServerMembersLoader.all(app: app, serverID: serverID)
        if let members { app.users.loadPresence(members.map(\.user.id)) }
    }

    private func kick(_ m: Cordice_V1_ServerMember) {
        let client = app.connection.client
        Task {
            do {
                try await client.kick(serverID: serverID, userID: m.user.id)
                members?.removeAll { $0.user.id == m.user.id }
                app.showToast("\(UserInfo(m.user).name) выгнан(а)")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func ban(_ m: Cordice_V1_ServerMember) {
        let client = app.connection.client
        let reason = banReason
        Task {
            do {
                try await client.ban(serverID: serverID, userID: m.user.id, reason: reason)
                members?.removeAll { $0.user.id == m.user.id }
                app.showToast("\(UserInfo(m.user).name) забанен(а)", symbol: "nosign")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

/// The member card: roles (toggled right here), server nickname, write / profile, timeout,
/// kick, ban — each only with the right for it.
private struct ServerMemberCard: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let serverID: Int64
    let userID: Int64
    let members: [Cordice_V1_ServerMember]
    let roles: [Cordice_V1_Role]
    var onChanged: () -> Void

    @State private var held: Set<Int64> = []
    @State private var nick = ""
    @State private var timeoutUntil: Int64?
    @State private var confirmKick = false
    @State private var askBan = false
    @State private var banReason = ""
    @State private var filled = false

    private var member: Cordice_V1_ServerMember? { members.first { $0.user.id == userID } }

    var body: some View {
        NavigationStack {
            Group {
                if let member { form(member) } else { EmptyStateView(mascot: "think", title: "Участник ушёл с сервера") }
            }
            .navigationTitle("Участник")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Готово") { dismiss() }
                }
            }
        }
        .onAppear(perform: fill)
    }

    private func fill() {
        guard !filled, let member else { return }
        held = Set(member.roleIds)
        nick = member.hasNick ? member.nick : ""
        timeoutUntil = member.hasTimeoutUntilMs ? member.timeoutUntilMs : nil
        filled = true
    }

    private func form(_ m: Cordice_V1_ServerMember) -> some View {
        let info = UserInfo(m.user)
        let me = userID == app.connection.myUserID
        let protected = me || userID == app.servers.full(serverID)?.server.ownerID
        let s = app.servers
        let timed = (timeoutUntil ?? 0) > SrvFormat.nowMs
        return Form {
            Section {
                HStack(spacing: 14) {
                    Avatar(user: info, size: 56, presence: app.users.status(userID))
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 6) {
                            emojiText(m.hasNick && !m.nick.isEmpty ? m.nick : info.name, font: .cdTitle3)
                                .foregroundStyle(SrvRoleColor.nameStyle(Array(held), roles: roles) ?? AnyShapeStyle(Cd.ink))
                                .lineLimit(1)
                            if let tag = info.tag { ServerTagChip(tag) }
                        }
                        Text([info.handle, "на сервере с \(SrvFormat.monthYear(m.joinedAtMs))"].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.cdFootnote)
                            .foregroundStyle(Cd.inkFaint)
                        if timed, let until = timeoutUntil {
                            Text("Тайм-аут до \(SrvFormat.dayTime(until))").font(.cdFootnote).foregroundStyle(Cd.warn)
                        }
                    }
                }
                .padding(.vertical, 4)
            }

            if !roles.isEmpty {
                Section("Роли") {
                    ForEach(roles, id: \.id) { r in
                        if s.can(serverID, ServerPerm.manageRoles) {
                            Button {
                                toggle(r)
                            } label: {
                                HStack {
                                    Circle().fill(SrvRoleColor.color(r)).frame(width: 10, height: 10)
                                    Text(r.name).foregroundStyle(Cd.ink)
                                    Spacer()
                                    if held.contains(r.id) {
                                        Image(systemName: "checkmark").foregroundStyle(Cd.accentInk)
                                    }
                                }
                            }
                        } else if held.contains(r.id) {
                            HStack {
                                Circle().fill(SrvRoleColor.color(r)).frame(width: 10, height: 10)
                                Text(r.name)
                            }
                        }
                    }
                }
            }

            if s.can(serverID, ServerPerm.manageNicknames) || (me && s.can(serverID, ServerPerm.changeNickname)) {
                Section {
                    TextField("Ник на сервере", text: $nick)
                    Button("Сохранить ник") { saveNick() }
                } header: {
                    Text("Ник на сервере")
                } footer: {
                    Text("Остальным серверам он не покажется")
                }
            }

            Section {
                if !me {
                    Button {
                        dismiss()
                        app.openDM(with: userID)
                    } label: {
                        Label("Написать", systemImage: "bubble.left")
                    }
                }
                Button {
                    dismiss()
                    app.push(.user(userID, conversationID: nil))
                } label: {
                    Label("Профиль", systemImage: "person")
                }
            }

            if !protected && (s.can(serverID, ServerPerm.timeoutMembers) || s.can(serverID, ServerPerm.kickMembers) || s.can(serverID, ServerPerm.banMembers)) {
                Section {
                    if s.can(serverID, ServerPerm.timeoutMembers) {
                        if timed {
                            Button { setTimeout(nil) } label: { Label("Снять тайм-аут", systemImage: "clock.badge.checkmark") }
                        } else {
                            Menu {
                                ForEach(SrvTimeout.presets, id: \.self) { sec in
                                    Button(SrvTimeout.title(sec)) { setTimeout(SrvFormat.nowMs + sec * 1000) }
                                }
                            } label: {
                                Label("Тайм-аут", systemImage: "clock")
                            }
                        }
                    }
                    if s.can(serverID, ServerPerm.kickMembers) {
                        Button(role: .destructive) { confirmKick = true } label: { Label("Выгнать", systemImage: "door.left.hand.open") }
                    }
                    if s.can(serverID, ServerPerm.banMembers) {
                        Button(role: .destructive) {
                            banReason = ""
                            askBan = true
                        } label: {
                            Label("Забанить", systemImage: "nosign")
                        }
                    }
                } footer: {
                    Text("Тайм-аут: не сможет писать, реагировать и говорить в голосе.")
                }
            }
        }
        .confirmationDialog("Выгнать \(info.name)?", isPresented: $confirmKick, titleVisibility: .visible) {
            Button("Выгнать", role: .destructive) { kick() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Сможет вернуться по приглашению.")
        }
        .alert("Забанить \(info.username.isEmpty ? info.name : info.username)?", isPresented: $askBan) {
            TextField("Причина — увидят модераторы", text: $banReason)
            Button("Забанить", role: .destructive) { ban() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Не сможет вернуться ни по одной ссылке, пока его не разбанят.")
        }
    }

    // MARK: Actions

    private func run(_ done: String?, close: Bool = false, _ work: @escaping (RpcClient) async throws -> Void) {
        let client = app.connection.client
        Task {
            do {
                try await work(client)
                if let done { app.showToast(done) }
                onChanged()
                if close { dismiss() }
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func toggle(_ r: Cordice_V1_Role) {
        let on = !held.contains(r.id)
        if on { held.insert(r.id) } else { held.remove(r.id) }
        let client = app.connection.client
        Task {
            do {
                try await client.setMemberRole(serverID: serverID, userID: userID, roleID: r.id, on: on)
                onChanged()
            } catch {
                if on { held.remove(r.id) } else { held.insert(r.id) }
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func saveNick() {
        let value = nick.trimmingCharacters(in: .whitespaces)
        run(value.isEmpty ? "Ник сброшен" : "Ник сохранён") { [serverID, userID] client in
            try await client.setNickname(serverID: serverID, userID: userID, nick: value.isEmpty ? nil : value)
        }
    }

    private func setTimeout(_ until: Int64?) {
        let client = app.connection.client
        Task {
            do {
                let m = try await client.timeout(serverID: serverID, userID: userID, untilMs: until)
                timeoutUntil = m.hasTimeoutUntilMs ? m.timeoutUntilMs : until
                app.showToast(until == nil ? "Тайм-аут снят" : "Тайм-аут выдан", symbol: "clock.fill")
                onChanged()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func kick() {
        run("Участник выгнан", close: true) { [serverID, userID] client in
            try await client.kick(serverID: serverID, userID: userID)
        }
    }

    private func ban() {
        let reason = banReason
        run("Участник забанен", close: true) { [serverID, userID] client in
            try await client.ban(serverID: serverID, userID: userID, reason: reason)
        }
    }
}
