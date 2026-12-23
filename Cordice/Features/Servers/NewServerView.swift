import CordiceKit
import SwiftUI
import UIKit

/// «Создайте свой сервер» (MF-Servers · 01): template → for whom → name and colour → invite
/// friends. Every step is real: the template seeds the channels on the server, the invite is a
/// real 7-day link, «Пригласить» sends it in a DM.
struct NewServerView: View {
    @Environment(AppModel.self) private var app

    private enum Step: Int {
        case template, audience, name, invite
    }

    @State private var step: Step = .template
    @State private var template: Cordice_V1_ServerTemplate = .blank
    @State private var isPublic = false
    @State private var name = ""
    @State private var color: Int32 = 7
    @State private var busy = false
    @State private var created: Cordice_V1_ServerFull?
    @State private var link: String?
    @State private var invited: Set<Int64> = []
    @State private var askInvite = false
    @State private var inviteCode = ""
    @State private var friendQuery = ""
    @FocusState private var nameFocused: Bool

    private static let templates: [Cordice_V1_ServerTemplate] = [.friends, .study, .community, .team]

    var body: some View {
        Form {
            switch step {
            case .template: templateStep
            case .audience: audienceStep
            case .name: nameStep
            case .invite: inviteStep
            }
        }
        .animation(Cd.Motion.panel, value: step)
        .navigationTitle(title)
        .navigationBarTitleDisplayMode(.large)
        .navigationBarBackButtonHidden(step != .template)
        .toolbar {
            if step == .audience || step == .name {
                ToolbarItem(placement: .topBarLeading) {
                    Button {
                        step = step == .name ? .audience : .template
                    } label: {
                        Label("Назад", systemImage: "chevron.backward")
                    }
                }
            }
            if step == .invite, let id = created?.server.id {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { app.openServer(id) }
                }
            }
        }
        .sensoryFeedback(.selection, trigger: step)
        .alert("Войти на сервер", isPresented: $askInvite) {
            TextField("Ссылка или код приглашения", text: $inviteCode)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Войти") { joinByInvite() }
            Button("Отмена", role: .cancel) {}
        }
    }

    /// «Войти на сервер» by an invite link or code → the root's confirmation (server, members, «Вступить»).
    private func joinByInvite() {
        guard let code = CordiceLinks.inviteCode(inviteCode) else { return }
        app.openInvite(code: code)
    }

    private var title: String {
        switch step {
        case .template: return "Новый сервер"
        case .audience: return "Для кого сервер?"
        case .name: return "Название и цвет"
        case .invite: return "Позовите друзей"
        }
    }

    // MARK: Steps

    @ViewBuilder
    private var templateStep: some View {
        Section {
            VStack(spacing: 8) {
                Mascot(name: "d20", size: 96)
                Text("Создайте свой сервер")
                    .font(.cdTitle)
                    .foregroundStyle(Cd.ink)
                Text("Место для своих: каналы, голос, роли. Начните с шаблона — поменять можно всё.")
                    .font(.cdSubhead)
                    .foregroundStyle(Cd.inkMuted)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
        }
        Section {
            pick(.blank, emoji: "✨", title: "Создать свой", sub: "С чистого листа")
        }
        Section("Шаблоны") {
            ForEach(Self.templates, id: \.self) { t in
                pick(t, emoji: Self.emoji(t), title: Self.title(t), sub: Self.sub(t))
            }
        }
        Section {
            Button {
                app.push(.discover)
            } label: {
                Label("Найти открытый сервер", systemImage: "globe")
            }
            Button {
                inviteCode = ""
                askInvite = true
            } label: {
                Label("Есть приглашение? Войти на сервер", systemImage: "link")
            }
        }
    }

    private func pick(_ t: Cordice_V1_ServerTemplate, emoji: String, title: String, sub: String) -> some View {
        Button {
            template = t
            step = .audience
        } label: {
            HStack(spacing: 12) {
                EmojiImage(emoji, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.cdHeadline).foregroundStyle(Cd.ink)
                    Text(sub).font(.cdFootnote).foregroundStyle(Cd.inkFaint)
                }
                Spacer()
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(Cd.ink4)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var audienceStep: some View {
        Section {
            audience(public: false, emoji: "🫶", title: "Для меня и друзей", sub: "Небольшой, все друг друга знают")
            audience(public: true, emoji: "🌍", title: "Для сообщества", sub: "Открытый, с модерацией и правилами")
        } footer: {
            Text("Подскажем каналы и настройки. Ответ видите только вы.")
        }
    }

    private func audience(public value: Bool, emoji: String, title: String, sub: String) -> some View {
        Button {
            isPublic = value
            step = .name
            nameFocused = true
        } label: {
            HStack(spacing: 12) {
                EmojiImage(emoji, size: 28)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).font(.cdHeadline).foregroundStyle(Cd.ink)
                    Text(sub).font(.cdFootnote).foregroundStyle(Cd.inkFaint)
                }
                Spacer()
                if isPublic == value { Image(systemName: "checkmark").foregroundStyle(Cd.accentInk) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private var nameStep: some View {
        Section {
            HStack {
                Spacer()
                Avatar(initials: RuFormat.initials(name.isEmpty ? "?" : name), tone: AvatarTone(serverColor: color), size: 88, square: true)
                Spacer()
            }
            .listRowBackground(Color.clear)
            ServerColorPicker(selection: $color)
                .listRowBackground(Color.clear)
        } footer: {
            Text("Их увидят в списке чатов и в приглашениях")
                .frame(maxWidth: .infinity)
        }
        Section {
            TextField("Ночной рейд", text: $name)
                .focused($nameFocused)
                .submitLabel(.done)
                .onSubmit(create)
                .onChange(of: name) { _, v in if v.count > 100 { name = String(v.prefix(100)) } }
        } header: {
            Text("Название сервера")
        } footer: {
            HStack {
                Text("Создавая сервер, вы соглашаетесь с правилами сообщества Cordice.")
                Spacer()
                Text("\(name.count)/100").monospacedDigit()
            }
        }
        Section {
            PrimaryButton(title: "Создать сервер", isLoading: busy, isEnabled: !name.trimmingCharacters(in: .whitespaces).isEmpty, action: create)
                .listRowBackground(Color.clear)
                .listRowInsets(EdgeInsets())
        }
    }

    @ViewBuilder
    private var inviteStep: some View {
        Section {
            VStack(spacing: 6) {
                if let created, let item = ServerItem(created) {
                    Avatar(initials: item.initials, tone: item.tone, size: 72, square: true)
                }
                Text("Позовите друзей")
                    .font(.cdTitle2)
                    .foregroundStyle(Cd.ink)
                    .multilineTextAlignment(.center)
                Text("На «\(created?.server.name ?? name)» станет живо, когда придут свои")
                    .font(.cdSubhead)
                    .foregroundStyle(Cd.inkMuted)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .listRowBackground(Color.clear)
        }
        if let link {
            Section {
                Label {
                    Text(link.hasPrefix("https://") ? String(link.dropFirst(8)) : link)
                        .font(.system(.body, design: .monospaced).weight(.semibold))
                        .textSelection(.enabled)
                } icon: {
                    Image(systemName: "link")
                }
                Button {
                    UIPasteboard.general.string = link
                    app.showToast("Ссылка скопирована", symbol: "doc.on.doc.fill")
                } label: {
                    Label("Копировать", systemImage: "doc.on.doc")
                }
                if let url = URL(string: link) {
                    ShareLink(item: url, message: Text("Заходите на «\(created?.server.name ?? name)» в Cordice")) {
                        Label("Поделиться", systemImage: "square.and.arrow.up")
                    }
                }
            } footer: {
                Text("Ссылка действует 7 дней")
            }
            let friends = app.contacts.contacts.filter(\.hasUser).map(\.user)
            let q = friendQuery.trimmingCharacters(in: .whitespaces).lowercased()
            let shown = friends.filter { q.isEmpty || $0.displayName.lowercased().contains(q) || $0.username.lowercased().contains(q) }
            if !friends.isEmpty {
                Section("Друзья") {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Cd.inkFaint)
                        TextField("Поиск друзей", text: $friendQuery)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                        if !friendQuery.isEmpty {
                            Button {
                                friendQuery = ""
                            } label: {
                                Image(systemName: "xmark.circle.fill").foregroundStyle(Cd.inkFaint)
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Очистить")
                        }
                    }
                    ForEach(shown, id: \.id) { u in
                        let info = UserInfo(u)
                        let sent = invited.contains(u.id)
                        HStack(spacing: 12) {
                            Avatar(user: info, size: 40, presence: app.users.status(u.id))
                            VStack(alignment: .leading, spacing: 1) {
                                emojiText(info.name, font: .cdHeadline).foregroundStyle(Cd.ink).lineLimit(1)
                                if let seen = app.users.lastSeenText(u.id) {
                                    Text(seen).font(.cdCaption).foregroundStyle(seen == "в сети" ? Cd.success : Cd.inkFaint)
                                }
                            }
                            Spacer()
                            Button(sent ? "Отправлено" : "Пригласить") { invite(u.id, link: link) }
                                .font(.onest(13, .semibold, relativeTo: .footnote))
                                .buttonStyle(.borderedProminent)
                                .tint(sent ? Cd.n4 : Cd.accent)
                                .foregroundStyle(sent ? Cd.inkMuted : .white)
                                .disabled(sent)
                        }
                    }
                }
                .onAppear { app.users.loadPresence(friends.map(\.id)) }
            }
        }
    }

    // MARK: Actions

    private func create() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty, !busy else { return }
        let client = app.connection.client
        busy = true
        Task {
            defer { busy = false }
            do {
                let full = try await client.createServer(name: n, template: template, isPublic: isPublic, color: color)
                created = full
                await app.servers.reload()
                if let inv = try? await client.createInvite(serverID: full.server.id) {
                    link = SrvFormat.link(inv)
                }
                step = .invite
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func invite(_ userID: Int64, link: String) {
        let client = app.connection.client
        let serverName = created?.server.name ?? name
        invited.insert(userID)
        Task {
            do {
                let dm = try await client.createDm(userID: userID)
                _ = try await client.send(conversationID: dm.id, body: "Приглашаю на мой сервер «\(serverName)»: \(link)", nonce: UUID().uuidString)
            } catch {
                invited.remove(userID)
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    // MARK: Templates

    private static func emoji(_ t: Cordice_V1_ServerTemplate) -> String {
        switch t {
        case .friends: return "👥"
        case .study: return "📚"
        case .community: return "🎨"
        case .team: return "💼"
        default: return "✨"
        }
    }

    private static func title(_ t: Cordice_V1_ServerTemplate) -> String {
        switch t {
        case .friends: return "Друзья"
        case .study: return "Учёба"
        case .community: return "Клуб по интересам"
        case .team: return "Команда"
        default: return "Создать свой"
        }
    }

    private static func sub(_ t: Cordice_V1_ServerTemplate) -> String {
        switch t {
        case .friends: return "Болтовня, мемы, голос"
        case .study: return "Предметы, домашка, созвоны"
        case .community: return "Музыка, кино, творчество"
        case .team: return "Задачи, созвоны, документы"
        default: return "С чистого листа"
        }
    }
}
