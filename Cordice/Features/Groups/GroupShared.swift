import CordiceKit
import SwiftUI
import UIKit

/// Notification level and mute of one chat (group, DM, broadcast).
enum ConversationNotify {
    static let levels: [Cordice_V1_NotifyLevel] = [.all, .mentions, .nothing]
    /// «До включения»: far enough to mean forever (1 Jan 2100).
    static let forever: Int64 = 4_102_444_800_000
    static let mutes: [Int64] = [3_600_000, 28_800_000, 86_400_000]

    static func title(_ level: Cordice_V1_NotifyLevel) -> String {
        switch level {
        case .mentions: return "Только @упоминания"
        case .nothing: return "Ничего"
        default: return "Все сообщения"
        }
    }

    static func muteTitle(_ ms: Int64) -> String {
        switch ms {
        case 3_600_000: return "На 1 час"
        case 28_800_000: return "На 8 часов"
        default: return "На 1 день"
        }
    }

    /// The member mute level (server: all → none, mentions → mentions, nothing → all).
    static func level(_ mute: Cordice_V1_MuteLevel) -> Cordice_V1_NotifyLevel {
        switch mute {
        case .mentions: return .mentions
        case .all: return .nothing
        default: return .all
        }
    }

    static func mutedText(_ until: Int64?) -> String? {
        guard let until, until > SrvFormat.nowMs else { return nil }
        if until >= forever - 86_400_000 * 365 { return "до включения" }
        return "до \(SrvFormat.dayTime(until))"
    }
}

/// «Уведомления» rows for a chat: the level picker and «Без звука» on 1 h / 8 h / 1 day / forever.
struct ConversationNotifySection: View {
    @Environment(AppModel.self) private var app
    let conversationID: Int64
    @State private var level: Cordice_V1_NotifyLevel = .all
    @State private var mutedUntil: Int64?
    @State private var loaded = false
    @State private var importantRule: ImportantRule?
    @State private var importantOpen = false

    /// Layer 18: a rule makes sense when not every post is heard (not in end-to-end chats or DMs).
    private var importantApplies: Bool {
        guard let s = app.chats.chat(conversationID), !s.e2ee, s.kind != .dm, s.kind != .secret else { return false }
        return level != .all || ConversationNotify.mutedText(mutedUntil) != nil
    }

    var body: some View {
        // Quick personal choices: a value + ⌃⌄, a menu in place (the web's chat panel rule).
        Section("Уведомления") {
            Menu {
                Picker("Уведомления", selection: Binding(get: { level }, set: { apply(level: $0, mutedUntil: nil) })) {
                    ForEach(ConversationNotify.levels, id: \.self) { l in
                        Text(ConversationNotify.title(l)).tag(l)
                    }
                }
            } label: {
                ChatPanelRow(icon: "bell", title: "Уведомлять о", value: ConversationNotify.title(level), trailing: .menu)
            }
            .buttonStyle(.plain)
            .disabled(!loaded)

            Menu {
                ForEach(ConversationNotify.mutes, id: \.self) { ms in
                    Button(ConversationNotify.muteTitle(ms)) { apply(level: level, mutedUntil: SrvFormat.nowMs + ms) }
                }
                Button("До включения") { apply(level: level, mutedUntil: ConversationNotify.forever) }
                if ConversationNotify.mutedText(mutedUntil) != nil {
                    Divider()
                    Button("Включить звук") { apply(level: level, mutedUntil: 0) }
                }
            } label: {
                ChatPanelRow(icon: "bell-slash", title: "Без звука", value: ConversationNotify.mutedText(mutedUntil) ?? "Выкл", trailing: .menu)
            }
            .buttonStyle(.plain)
            .disabled(!loaded)

            if importantApplies {
                Button {
                    importantOpen = true
                } label: {
                    LabeledContent {
                        Text(ImportantRule.summary(importantRule)).foregroundStyle(Cd.inkFaint)
                    } label: {
                        Label("Важные посты", systemImage: "bell.badge").foregroundStyle(Cd.ink)
                    }
                }
            }
        }
        .task(id: conversationID) { await load() }
        .sheet(isPresented: $importantOpen, onDismiss: { Task { await loadRule() } }) {
            ChatImportantSheet(conversationID: conversationID, chatName: app.chats.chat(conversationID)?.title ?? "", postText: "")
        }
    }

    private func load() async {
        if let summary = app.chats.chat(conversationID), let until = summary.mutedUntil {
            mutedUntil = Int64(until.timeIntervalSince1970 * 1000)
        }
        guard let conv = try? await app.connection.client.getConversation(conversationID) else {
            loaded = true
            return
        }
        if conv.hasMembership {
            level = ConversationNotify.level(conv.membership.muteLevel)
            mutedUntil = conv.membership.hasMutedUntilMs ? conv.membership.mutedUntilMs : nil
        }
        loaded = true
        await loadRule()
    }

    private func loadRule() async {
        importantRule = try? await app.connection.client.importantRule(conversationID: conversationID)
    }

    private func apply(level new: Cordice_V1_NotifyLevel, mutedUntil until: Int64?) {
        let oldLevel = level
        let oldMute = mutedUntil
        level = new
        if let until { mutedUntil = until == 0 ? nil : until }
        let client = app.connection.client
        Task {
            do {
                // A level change keeps the current mute (the server replaces both).
                try await client.setChatNotify(conversationID: conversationID, level: new, mutedUntilMs: until ?? oldMute)
                if let until { app.showToast(until == 0 ? "Звук включён" : "Без звука", symbol: until == 0 ? "bell.fill" : "bell.slash.fill") }
                await app.chats.reload()
            } catch {
                level = oldLevel
                mutedUntil = oldMute
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

/// A picked photo → a square 640 px JPEG (Android `squareJpeg`), and its upload.
enum GroupPhoto {
    static func squareJPEG(_ data: Data, side: CGFloat = 640) -> Data? {
        guard let image = UIImage(data: data), image.size.width > 0, image.size.height > 0 else { return nil }
        let edge = min(side, min(image.size.width * image.scale, image.size.height * image.scale))
        let target = CGSize(width: edge, height: edge)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let out = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            let k = max(target.width / image.size.width, target.height / image.size.height)
            let size = CGSize(width: image.size.width * k, height: image.size.height * k)
            image.draw(in: CGRect(x: (target.width - size.width) / 2, y: (target.height - size.height) / 2, width: size.width, height: size.height))
        }
        return out.jpegData(compressionQuality: 0.88)
    }

    static func upload(_ jpeg: Data, conversationID: Int64, client: RpcClient) async throws {
        guard let token = await client.credentials?.accessToken else { throw URLError(.userAuthenticationRequired) }
        try await RestClient(rpcURL: client.url).putGroupPhoto(conversationID: conversationID, jpeg: jpeg, accessToken: token)
    }
}

/// People to pick: friends first, then anyone by @username / name (`users.search`), the picked
/// ones as removable chips on top.
struct GroupPeoplePicker: View {
    @Environment(AppModel.self) private var app
    @Binding var picked: [Cordice_V1_User]
    var exclude: Set<Int64> = []
    @State private var query = ""
    @State private var found: [Cordice_V1_User] = []
    /// A bot about to be picked: «Бот будет видеть все сообщения» first.
    @State private var botAsk: Cordice_V1_User?

    var body: some View {
        let friends = app.contacts.contacts.filter(\.hasUser).map(\.user).filter { !exclude.contains($0.id) }
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        let shownFriends = friends.filter { q.isEmpty || $0.displayName.lowercased().contains(q) || $0.username.lowercased().contains(q) }
        let friendIDs = Set(friends.map(\.id))
        let others = found.filter { !friendIDs.contains($0.id) && !exclude.contains($0.id) && $0.id != app.connection.myUserID }
        List {
            if !picked.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 14) {
                            ForEach(picked, id: \.id) { u in
                                Button {
                                    picked.removeAll { $0.id == u.id }
                                } label: {
                                    VStack(spacing: 4) {
                                        Avatar(user: UserInfo(u), size: 52)
                                            .overlay(alignment: .topTrailing) {
                                                Image(systemName: "xmark.circle.fill")
                                                    .symbolRenderingMode(.palette)
                                                    .foregroundStyle(Cd.ink, Cd.n5)
                                                    .font(.system(size: 18))
                                                    .offset(x: 3, y: -3)
                                            }
                                        Text(UserInfo(u).name.components(separatedBy: " ").first ?? "")
                                            .font(.cdCaption)
                                            .foregroundStyle(Cd.inkMuted)
                                            .lineLimit(1)
                                    }
                                    .frame(width: 60)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Убрать \(UserInfo(u).name)")
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    .listRowInsets(EdgeInsets(top: 0, leading: 12, bottom: 0, trailing: 12))
                }
            }
            Section {
                if shownFriends.isEmpty && q.isEmpty {
                    Text("В контактах пока никого — найдите людей по @username через поиск.")
                        .font(.cdSubhead)
                        .foregroundStyle(Cd.inkFaint)
                }
                ForEach(shownFriends, id: \.id) { row($0) }
            } header: {
                Text("Друзья")
            }
            if !others.isEmpty {
                Section("Все в Cordice") {
                    ForEach(others, id: \.id) { row($0) }
                }
            }
        }
        .listStyle(.insetGrouped)
        .animation(Cd.Motion.base, value: picked.map(\.id))
        .searchable(text: $query, prompt: "Поиск людей")
        .task(id: query) { await search() }
        .onAppear { app.users.loadPresence(friends.map(\.id)) }
        .sensoryFeedback(.selection, trigger: picked.count)
        .alert(
            "Бот будет видеть все сообщения",
            isPresented: Binding(get: { botAsk != nil }, set: { if !$0 { botAsk = nil } }),
            presenting: botAsk
        ) { bot in
            Button("Добавить") {
                if !picked.contains(where: { $0.id == bot.id }) { picked.append(bot) }
                botAsk = nil
            }
            Button("Отмена", role: .cancel) { botAsk = nil }
        } message: { bot in
            Text("Бот «\(UserInfo(bot).name)» принадлежит стороннему разработчику, не Cordice. Он получит все сообщения этого чата. Добавляйте только ботов, которым доверяете.")
        }
    }

    private func row(_ u: Cordice_V1_User) -> some View {
        let info = UserInfo(u)
        let on = picked.contains { $0.id == u.id }
        return Button {
            if on {
                picked.removeAll { $0.id == u.id }
            } else if u.bot {
                botAsk = u
            } else {
                picked.append(u)
            }
        } label: {
            HStack(spacing: 12) {
                Avatar(user: info, size: 44, presence: app.users.status(u.id))
                VStack(alignment: .leading, spacing: 1) {
                    Text(info.name).font(.cdHeadline).foregroundStyle(Cd.ink).lineLimit(1)
                    let seen = app.users.lastSeenText(u.id)
                    Text(seen ?? info.handle)
                        .font(.cdCaption)
                        .foregroundStyle(seen == "в сети" ? Cd.success : Cd.inkFaint)
                }
                Spacer()
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    // The empty mark stays an outline under «Иконки: Залитые» (root `.symbolVariant(.fill)`).
                    .symbolVariant(.none)
                    .font(.system(size: 24))
                    .foregroundStyle(on ? Cd.accent : Cd.n6)
                    .contentTransition(.symbolEffect(.replace))
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespaces)
        guard q.count >= 2 else {
            found = []
            return
        }
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard !Task.isCancelled else { return }
        if let users = try? await app.connection.client.searchUsers(q) {
            guard !Task.isCancelled else { return }
            for u in users { app.users.remember(u) }
            found = users.filter { !$0.bot && !$0.system }
        }
    }
}
