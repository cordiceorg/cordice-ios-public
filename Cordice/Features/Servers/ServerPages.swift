import CordiceKit
import SwiftUI

/// «Уведомления» of a server (board MF-Servers): mute for a while, the level, and per-channel
/// levels («Свои для каналов»). The current values come from `account.getNotifyOverrides`.
struct ServerNotifyPage: View {
    @Environment(AppModel.self) private var app
    let serverID: Int64

    @State private var level: Cordice_V1_NotifyLevel = .all
    @State private var mutedUntil: Int64 = 0
    @State private var channelLevels: [Int64: Cordice_V1_NotifyLevel] = [:]
    @State private var loaded = false

    private static let mutes: [(String, Int64)] = [
        ("На 15 минут", 900_000), ("На 1 час", 3_600_000), ("На 8 часов", 28_800_000), ("На сутки", 86_400_000),
    ]

    private var textChannels: [ChannelItem] {
        (app.servers.server(serverID)?.channels ?? []).filter(\.isTextual)
    }

    var body: some View {
        Form {
            Section {
                Menu {
                    ForEach(Self.mutes.indices, id: \.self) { i in
                        Button(Self.mutes[i].0) { mute(SrvFormat.nowMs + Self.mutes[i].1) }
                    }
                    Button("Пока не включу") { mute(ConversationNotify.forever) }
                    if mutedUntil > SrvFormat.nowMs {
                        Divider()
                        Button("Не глушить") { mute(0) }
                    }
                } label: {
                    LabeledContent {
                        Text(mutedText)
                    } label: {
                        Label("Заглушить сервер", systemImage: "bell.slash")
                            .foregroundStyle(Cd.ink)
                    }
                }
                .disabled(!loaded)
            } footer: {
                Text("Можно на 15 мин, 1 час, 8 часов, сутки или пока не включите.")
            }

            Section("Уведомлять о") {
                Picker("Уровень", selection: Binding(get: { level }, set: { setLevel($0) })) {
                    ForEach(ConversationNotify.levels, id: \.self) { l in
                        Text(ConversationNotify.title(l)).tag(l)
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
                .disabled(!loaded)
            }

            Section("Свои для каналов") {
                ForEach(textChannels.filter { channelLevels[$0.id] != nil }) { ch in
                    Menu {
                        levelButtons(ch)
                    } label: {
                        LabeledContent {
                            Text(Self.short(channelLevels[ch.id] ?? .all))
                        } label: {
                            Label(ch.name, systemImage: "number")
                                .foregroundStyle(Cd.ink)
                        }
                    }
                }
                let rest = textChannels.filter { channelLevels[$0.id] == nil }
                if !rest.isEmpty {
                    Menu {
                        ForEach(rest) { ch in
                            Menu("# \(ch.name)") { levelButtons(ch) }
                        }
                    } label: {
                        Label("Добавить канал", systemImage: "plus")
                    }
                    .disabled(!loaded)
                }
            }
        }
        .navigationTitle("Уведомления")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 0) {
                    Text("Уведомления").font(.cdHeadline)
                    Text(app.servers.server(serverID)?.name ?? "").font(.cdCaption).foregroundStyle(Cd.inkFaint)
                }
            }
        }
        .task { await load() }
    }

    @ViewBuilder
    private func levelButtons(_ ch: ChannelItem) -> some View {
        ForEach(ConversationNotify.levels, id: \.self) { l in
            Button {
                setChannel(ch, l)
            } label: {
                if channelLevels[ch.id] == l {
                    Label(ConversationNotify.title(l), systemImage: "checkmark")
                } else {
                    Text(ConversationNotify.title(l))
                }
            }
        }
    }

    private var mutedText: String {
        if mutedUntil <= SrvFormat.nowMs { return "Нет" }
        if mutedUntil > SrvFormat.nowMs + 365 * 86_400_000 { return "Пока не включите" }
        return "до \(SrvFormat.dayTime(mutedUntil))"
    }

    private static func short(_ l: Cordice_V1_NotifyLevel) -> String {
        switch l {
        case .mentions: return "Только @"
        case .nothing: return "Ничего"
        default: return "Все"
        }
    }

    private func load() async {
        let client = app.connection.client
        let ids = Set(textChannels.map(\.id))
        if let overrides = try? await client.notifyOverrides() {
            if let mine = overrides.first(where: { $0.scope == "server" && $0.scopeID == serverID }) {
                level = mine.level == .unspecified ? .all : mine.level
                mutedUntil = mine.hasMutedUntilMs ? mine.mutedUntilMs : 0
            } else if let settings = try? await client.notifySettings(), settings.serverDefaultLevel != .unspecified {
                level = settings.serverDefaultLevel
            }
            var map: [Int64: Cordice_V1_NotifyLevel] = [:]
            for o in overrides where o.scope == "channel" && ids.contains(o.scopeID) && o.level != .unspecified {
                map[o.scopeID] = o.level
            }
            channelLevels = map
        }
        loaded = true
    }

    private func setLevel(_ new: Cordice_V1_NotifyLevel) {
        guard new != level else { return }
        let old = level
        level = new
        let client = app.connection.client
        Task {
            do {
                try await client.setServerNotify(serverID: serverID, level: new)
            } catch {
                level = old
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func mute(_ until: Int64) {
        let old = mutedUntil
        mutedUntil = until
        let client = app.connection.client
        Task {
            do {
                try await client.setServerNotify(serverID: serverID, mutedUntilMs: until)
                app.showToast(until == 0 ? "Звук включён" : "Сервер заглушён", symbol: until == 0 ? "bell.fill" : "bell.slash.fill")
            } catch {
                mutedUntil = old
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func setChannel(_ ch: ChannelItem, _ l: Cordice_V1_NotifyLevel) {
        let old = channelLevels[ch.id]
        channelLevels[ch.id] = l
        let client = app.connection.client
        Task {
            do {
                try await client.setChatNotify(conversationID: ch.id, level: l)
            } catch {
                channelLevels[ch.id] = old
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

/// «Профиль на сервере»: a nickname only for this server; «Сбросить к основному профилю».
struct ServerProfilePage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let serverID: Int64

    @State private var nick = ""
    @State private var current: String?
    @State private var roles: [Cordice_V1_Role] = []
    @State private var saving = false

    var body: some View {
        let me = app.meUser.map(UserInfo.init)
        let serverName = app.servers.server(serverID)?.name ?? ""
        let shown = nick.trimmingCharacters(in: .whitespaces).isEmpty ? (me?.name ?? "") : nick
        Form {
            Section {
                VStack(spacing: 6) {
                    if let me {
                        Avatar(initials: RuFormat.initials(shown.isEmpty ? "?" : shown), tone: me.tone, size: 80, url: me.avatarURL)
                    }
                    emojiText(shown, font: .cdTitle2)
                        .foregroundStyle(Cd.ink)
                        .lineLimit(1)
                        .padding(.top, 4)
                    if let handle = me?.handle, !handle.isEmpty {
                        Text(handle).font(.cdSubhead).foregroundStyle(Cd.inkFaint)
                    }
                    if app.servers.isOwner(serverID) || !roles.isEmpty {
                        HStack(spacing: 6) {
                            if app.servers.isOwner(serverID) {
                                Text("Создатель")
                                    .font(.onest(11, .semibold, relativeTo: .caption2))
                                    .foregroundStyle(Cd.accentInk)
                                    .padding(.horizontal, 7)
                                    .padding(.vertical, 2)
                                    .background(Cd.accentSoft, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                            }
                            ForEach(roles.prefix(3), id: \.id) { ServerRoleChip(role: $0) }
                        }
                        .padding(.top, 4)
                    }
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
            } footer: {
                Text("Ник видят только на сервере «\(serverName)». Везде остальное — как в основном профиле.")
                    .frame(maxWidth: .infinity)
                    .multilineTextAlignment(.center)
            }
            Section {
                TextField(me?.name ?? "Ник", text: $nick)
                    .onChange(of: nick) { _, v in if v.count > 32 { nick = String(v.prefix(32)) } }
            } header: {
                Text("Ник на сервере")
            } footer: {
                HStack {
                    Text("Остальным серверам не покажется")
                    Spacer()
                    Text("\(nick.count)/32").monospacedDigit()
                }
            }
            if let current, !current.isEmpty {
                Section {
                    Button("Сбросить к основному профилю", role: .destructive) { save(nil) }
                }
            }
        }
        .navigationTitle("Профиль на сервере")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if saving {
                    ProgressView()
                } else {
                    Button("Сохранить") { save(nick.trimmingCharacters(in: .whitespaces)) }
                        .disabled(current == nil || nick.trimmingCharacters(in: .whitespaces) == (current ?? "").trimmingCharacters(in: .whitespaces))
                }
            }
        }
        .task { await load() }
    }

    private func load() async {
        guard let me = app.connection.myUserID else { return }
        let client = app.connection.client
        if let page = try? await client.members(serverID: serverID, after: me - 1, limit: 1),
           let m = page.members.first(where: { $0.user.id == me }) {
            current = m.hasNick ? m.nick : ""
            nick = current ?? ""
            if let all = try? await client.roles(serverID: serverID) {
                roles = all.filter { m.roleIds.contains($0.id) && !$0.isEveryone }.sorted { $0.position > $1.position }
            }
        } else {
            current = ""
        }
    }

    private func save(_ value: String?) {
        guard let me = app.connection.myUserID else { return }
        let client = app.connection.client
        let v = (value?.isEmpty ?? true) ? nil : value
        saving = true
        Task {
            defer { saving = false }
            do {
                try await client.setNickname(serverID: serverID, userID: me, nick: v)
                app.showToast(v == nil ? "Ник сброшен" : "Ник сохранён")
                dismiss()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}
