import CordiceKit
import SwiftUI
import UIKit

/// «Баны»: who, by whom, why, when — swipe or tap «Разбанить».
struct ServerBansView: View {
    @Environment(AppModel.self) private var app
    let serverID: Int64
    @State private var bans: [Cordice_V1_ServerBan]?
    @State private var query = ""

    var body: some View {
        List {
            ForEach(shown, id: \.user.id) { b in
                let info = UserInfo(b.user)
                HStack(spacing: 12) {
                    Avatar(user: info, size: 42)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(info.username.isEmpty ? info.name : info.username)
                            .font(.cdHeadline)
                            .foregroundStyle(Cd.ink)
                            .lineLimit(1)
                        Text(details(b))
                            .font(.cdFootnote)
                            .foregroundStyle(Cd.inkFaint)
                            .lineLimit(2)
                    }
                    Spacer(minLength: 4)
                    Button("Разбанить") { unban(b) }
                        .font(.onest(13, .semibold, relativeTo: .footnote))
                        .buttonStyle(.bordered)
                }
                .swipeActions {
                    Button("Разбанить") { unban(b) }.tint(Cd.accent)
                }
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if bans == nil {
                ProgressView()
            } else if shown.isEmpty {
                EmptyStateView(mascot: "calm", title: "Банов нет", message: "Здесь появятся те, кого забанили на сервере")
            }
        }
        .searchable(text: $query, prompt: "Поиск по банам")
        .navigationTitle("Баны")
        .navigationBarTitleDisplayMode(.large)
        .task { await load() }
        .refreshable { await load() }
    }

    private var shown: [Cordice_V1_ServerBan] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return (bans ?? []).filter { q.isEmpty || $0.user.displayName.lowercased().contains(q) || $0.user.username.lowercased().contains(q) }
    }

    private func details(_ b: Cordice_V1_ServerBan) -> String {
        var parts: [String] = []
        if b.hasBannedBy {
            parts.append(app.users.user(b.bannedBy)?.name.components(separatedBy: " ").first ?? "Модератор")
        }
        if b.hasReason, !b.reason.trimmingCharacters(in: .whitespaces).isEmpty { parts.append(b.reason) }
        parts.append(SrvFormat.dayMonth(b.createdAtMs))
        return parts.joined(separator: " · ")
    }

    private func load() async {
        do {
            let list = try await app.connection.client.bans(serverID: serverID)
            bans = list
            app.users.ensure(list.compactMap { $0.hasBannedBy ? $0.bannedBy : nil })
        } catch {
            if bans == nil { bans = [] }
            app.showToast(userMessage(for: error), error: true)
        }
    }

    private func unban(_ b: Cordice_V1_ServerBan) {
        let client = app.connection.client
        Task {
            do {
                try await client.unban(serverID: serverID, userID: b.user.id)
                bans?.removeAll { $0.user.id == b.user.id }
                app.showToast("\(UserInfo(b.user).name) разбанен(а)")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

/// «Приглашения»: links with uses / limit and time left; share, copy, revoke, «Создать».
struct ServerInvitesView: View {
    @Environment(AppModel.self) private var app
    let serverID: Int64
    @State private var invites: [Cordice_V1_Invite]?
    @State private var creating = false
    @State private var revokeTarget: Cordice_V1_Invite?
    @State private var confirmRevoke = false

    var body: some View {
        let name = app.servers.server(serverID)?.name ?? ""
        List {
            Section {
                ForEach(invites ?? [], id: \.code) { inv in
                    row(inv)
                        .contextMenu {
                            if let url = URL(string: SrvFormat.link(inv)) {
                                ShareLink(item: url, message: Text("Заходите на «\(name)» в Cordice")) {
                                    Label("Поделиться", systemImage: "square.and.arrow.up")
                                }
                            }
                            Button {
                                UIPasteboard.general.string = SrvFormat.link(inv)
                                app.showToast("Ссылка скопирована", symbol: "doc.on.doc.fill")
                            } label: {
                                Label("Копировать", systemImage: "doc.on.doc")
                            }
                            Button(role: .destructive) {
                                revokeTarget = inv
                                confirmRevoke = true
                            } label: {
                                Label("Отозвать", systemImage: "xmark.circle")
                            }
                        }
                        .swipeActions {
                            Button(role: .destructive) {
                                revokeTarget = inv
                                confirmRevoke = true
                            } label: {
                                Label("Отозвать", systemImage: "xmark.circle")
                            }
                        }
                }
            } footer: {
                Text("Видно, кто пригласил и сколько людей пришло. Отозванная ссылка перестаёт работать сразу.")
            }
        }
        .listStyle(.insetGrouped)
        .overlay {
            if invites == nil {
                ProgressView()
            } else if invites?.isEmpty == true {
                EmptyStateView(mascot: "point", title: "Ссылок нет", message: "Создайте приглашение — его можно отправить куда угодно")
            }
        }
        .navigationTitle("Приглашения")
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            if app.servers.can(serverID, ServerPerm.createInvite) {
                ToolbarItem(placement: .topBarTrailing) {
                    Button("Создать") { creating = true }
                }
            }
        }
        .task { await load() }
        .refreshable { await load() }
        .sheet(isPresented: $creating) {
            NewServerInviteSheet(serverID: serverID) { _ in
                Task { await load() }
            }
            .presentationDetents([.large])
        }
        .confirmationDialog("Отозвать ссылку?", isPresented: $confirmRevoke, titleVisibility: .visible) {
            Button("Отозвать", role: .destructive) { if let inv = revokeTarget { revoke(inv) } }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("По ней больше никто не войдёт.")
        }
    }

    private func row(_ inv: Cordice_V1_Invite) -> some View {
        let who: String? = !inv.hasInviterID ? nil
            : (inv.inviterID == app.connection.myUserID ? "Вы" : app.users.user(inv.inviterID)?.name.components(separatedBy: " ").first)
        let channel = channelName(inv)
        return HStack(spacing: 12) {
            VStack(alignment: .leading, spacing: 2) {
                Text(SrvFormat.shortLink(inv))
                    .font(.system(.subheadline, design: .monospaced).weight(.bold))
                    .foregroundStyle(Cd.ink)
                    .lineLimit(1)
                Text([who, channel, SrvFormat.dayMonth(inv.createdAtMs)].compactMap { $0 }.joined(separator: " · "))
                    .font(.cdFootnote)
                    .foregroundStyle(Cd.inkFaint)
            }
            Spacer(minLength: 4)
            VStack(alignment: .trailing, spacing: 2) {
                Text("\(inv.uses) / \(inv.maxUses > 0 ? "\(inv.maxUses)" : "∞")")
                    .font(.cdHeadline)
                    .foregroundStyle(Cd.ink)
                    .monospacedDigit()
                Text(SrvFormat.left(inv))
                    .font(.cdCaption)
                    .foregroundStyle(Cd.inkFaint)
            }
        }
        .padding(.vertical, 2)
    }

    private func channelName(_ inv: Cordice_V1_Invite) -> String? {
        guard inv.hasChannelID, let server = app.servers.server(serverID) else { return nil }
        guard let ch = server.channels.first(where: { $0.id == inv.channelID }) else { return nil }
        return "# \(ch.name)"
    }

    private func load() async {
        do {
            let list = try await app.connection.client.invites(serverID: serverID)
            invites = list.sorted { $0.createdAtMs > $1.createdAtMs }
            app.users.ensure(list.compactMap { $0.hasInviterID ? $0.inviterID : nil })
        } catch {
            if invites == nil { invites = [] }
            app.showToast(userMessage(for: error), error: true)
        }
    }

    private func revoke(_ inv: Cordice_V1_Invite) {
        let client = app.connection.client
        Task {
            do {
                try await client.revokeInvite(serverID: serverID, code: inv.code)
                invites?.removeAll { $0.code == inv.code }
                app.showToast("Ссылка отозвана")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

/// «Новое приглашение»: expiry, uses, temporary membership, channel → the link to share.
struct NewServerInviteSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let serverID: Int64
    var onCreated: (Cordice_V1_Invite) -> Void

    private static let ages: [UInt32] = [1800, 3600, 21_600, 43_200, 86_400, 604_800, 0]
    private static let uses: [Int32] = [1, 5, 10, 25, 50, 100, 0]

    @State private var age: UInt32 = 604_800
    @State private var maxUses: Int32 = 0
    @State private var temporary = false
    @State private var channelID: Int64 = 0
    @State private var busy = false
    @State private var created: Cordice_V1_Invite?

    var body: some View {
        NavigationStack {
            Form {
                if let created {
                    Section {
                        VStack(spacing: 14) {
                            QRCodeView(text: SrvFormat.link(created)).frame(maxWidth: 200)
                            Text(SrvFormat.shortLink(created))
                                .font(.system(.body, design: .monospaced).weight(.semibold))
                                .textSelection(.enabled)
                        }
                        .frame(maxWidth: .infinity)
                        .listRowBackground(Color.clear)
                    }
                    Section {
                        if let url = URL(string: SrvFormat.link(created)) {
                            ShareLink(item: url, message: Text("Заходите на «\(app.servers.server(serverID)?.name ?? "")» в Cordice")) {
                                Label("Поделиться", systemImage: "square.and.arrow.up")
                            }
                        }
                        Button {
                            UIPasteboard.general.string = SrvFormat.link(created)
                            app.showToast("Ссылка скопирована", symbol: "doc.on.doc.fill")
                        } label: {
                            Label("Копировать", systemImage: "doc.on.doc")
                        }
                    }
                } else {
                    Section("Срок") {
                        Picker("Срок", selection: $age) {
                            ForEach(Self.ages, id: \.self) { a in Text(Self.ageTitle(a)).tag(a) }
                        }
                    }
                    Section("Сколько раз") {
                        Picker("Сколько раз", selection: $maxUses) {
                            ForEach(Self.uses, id: \.self) { u in Text(u == 0 ? "∞" : "\(u)").tag(u) }
                        }
                    }
                    Section {
                        Toggle("Временное членство", isOn: $temporary)
                    } footer: {
                        Text("Выйдет после голоса, если не дать роль")
                    }
                    if let server = app.servers.server(serverID), server.channels.filter({ $0.kind == .text }).count > 1 {
                        Section("Канал") {
                            Picker("Канал", selection: $channelID) {
                                ForEach(server.channels.filter { $0.kind == .text }) { ch in
                                    Text("# \(ch.name)").tag(ch.id)
                                }
                            }
                        }
                    }
                    Section {
                        Text(summary)
                            .font(.cdFootnote)
                            .foregroundStyle(Cd.inkFaint)
                    }
                }
            }
            .navigationTitle("Новое приглашение")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(created == nil ? "Отмена" : "Готово") { dismiss() }
                }
                if created == nil {
                    ToolbarItem(placement: .confirmationAction) {
                        if busy {
                            ProgressView()
                        } else {
                            Button("Создать ссылку") { create() }
                        }
                    }
                }
            }
        }
        .onAppear {
            // The server's system channel, else the first text channel (as on Android).
            guard channelID == 0, let server = app.servers.server(serverID) else { return }
            let texts = server.channels.filter { $0.kind == .text }
            let system = app.servers.full(serverID)?.server
            if let system, system.hasSystemChannelID, texts.contains(where: { $0.id == system.systemChannelID }) {
                channelID = system.systemChannelID
            } else {
                channelID = texts.first?.id ?? 0
            }
        }
    }

    private static func ageTitle(_ a: UInt32) -> String {
        switch a {
        case 1800: return "30 мин"
        case 3600: return "1 час"
        case 21_600: return "6 часов"
        case 43_200: return "12 часов"
        case 86_400: return "1 день"
        case 604_800: return "7 дней"
        case 2_592_000: return "30 дней"
        default: return "Никогда"
        }
    }

    private var summary: String {
        let when = age == 0 ? "не истечёт" : "действует \(Self.ageTitle(age))"
        let count = maxUses == 0 ? "без лимита входов" : "до \(maxUses) \(RuFormat.plural(Int(maxUses), "входа", "входов", "входов"))"
        return "Ссылка \(when), \(count)."
    }

    private func create() {
        let client = app.connection.client
        busy = true
        Task {
            defer { busy = false }
            do {
                let inv = try await client.createInvite(
                    serverID: serverID, channelID: channelID == 0 ? nil : channelID,
                    maxAgeSec: age, maxUses: maxUses, temporary: temporary
                )
                created = inv
                onCreated(inv)
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}
