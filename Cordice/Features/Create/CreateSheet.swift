import CordiceKit
import SwiftUI

/// «Создать» (the ✎ in the chat list, board «Создать»): a chat, a group, a server, a story, joining
/// by a link or a QR code, «Избранное» (Android `CreateSheet`). «Канал» (broadcast) is hidden: the
/// server can't create one yet. Shown as a sheet with detents by `MainView`.
struct CreateSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var joinShown = false
    @State private var invite = ""
    @State private var scanning = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    NavigationLink {
                        CreateNewMessageView()
                    } label: {
                        CreateItemLabel(symbol: "square.and.pencil", tile: Cd.accent, title: "Новый чат", sub: "Человек по @нику")
                    }
                    Button {
                        app.showCreate = false
                        app.push(.newGroup)
                    } label: {
                        CreateItemLabel(symbol: "person.2.fill", tile: Color(dark: 0x2F8353, light: 0x2F8353), title: "Группа", sub: "До 1000 человек, админы и закрепы")
                    }
                    // The launch build has no servers and no stories.
                    if !Launch.mvp {
                        Button {
                            app.showCreate = false
                            app.push(.newServer)
                        } label: {
                            CreateItemLabel(symbol: "cube.fill", tile: Color(dark: 0xA7544F, light: 0xA7544F), title: "Сервер", sub: "Каналы, голос, роли, тысячи участников")
                        }
                        Button {
                            app.showCreate = false
                            // The composer is a full-screen cover on the root: open it once the sheet is gone.
                            Task {
                                try? await Task.sleep(nanoseconds: 450_000_000)
                                app.showStoryComposer = true
                            }
                        } label: {
                            CreateItemLabel(symbol: "camera.fill", tile: Cd.pulse, title: "История", sub: "Фото или видео на сутки")
                        }
                    }
                }
                Section {
                    Button {
                        invite = ""
                        joinShown = true
                    } label: {
                        CreateItemLabel(symbol: "link", tile: Cd.n4, tint: Cd.ink, title: "Войти по ссылке", sub: "crdc.xyz/+код")
                    }
                    Button {
                        scanning = true
                    } label: {
                        CreateItemLabel(symbol: "qrcode.viewfinder", tile: Cd.n4, tint: Cd.ink, title: "Сканировать QR", sub: Launch.mvp ? "Профиль, приглашение или вход на компьютере" : "Друг, сервер или вход на компьютере")
                    }
                    Button {
                        app.showCreate = false
                        app.openSaved()
                    } label: {
                        CreateItemLabel(symbol: "bookmark.fill", tile: Cd.color(AvatarTone(paletteIndex: 6)), title: "Избранное", sub: "Сообщения, фото и ссылки для себя")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("Создать")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Закрыть")
                }
            }
            .alert("Войти по ссылке", isPresented: $joinShown) {
                TextField("Ссылка или код", text: $invite)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button("Вступить") { join() }
                Button("Отмена", role: .cancel) {}
            } message: {
                Text("Например, crdc.xyz/+abc123")
            }
            .fullScreenCover(isPresented: $scanning) {
                // A sign-in code asks to confirm the computer, an invite joins, a profile opens.
                MeLoginScannerView(
                    prompt: "Наведите камеру на QR-код",
                    onLink: { url in
                        app.showCreate = false
                        Task {
                            try? await Task.sleep(nanoseconds: 450_000_000)
                            app.handle(url: url)
                        }
                    },
                    onLogin: { app.showCreate = false }
                )
            }
        }
    }

    /// «crdc.xyz/+abc123», «+abc123», «app.cordice.org/i/abc123» or just «abc123» (`CordiceLinks.inviteCode`)
    /// → the root's confirmation (server, members, «Вступить») once the sheet is gone.
    private func join() {
        guard let code = CordiceLinks.inviteCode(invite) else { return }
        app.showCreate = false
        Task {
            try? await Task.sleep(nanoseconds: 450_000_000)
            app.openInvite(code: code)
        }
    }

    /// Android `errorText`: «not found» reads as a typo.
    static func errorText(_ error: Error) -> String {
        let text = userMessage(for: error)
        let lower = "\(error)".lowercased()
        if lower.contains("not_found") || lower.contains("notfound") || lower.contains("invalid") {
            return "Не нашли — проверьте написание"
        }
        return text
    }
}

/// A tile with an icon, a title and a line under it.
private struct CreateItemLabel: View {
    var symbol: String
    var tile: Color
    var tint: Color = .white
    var title: String
    var sub: String

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: symbol)
                .font(.system(size: 19, weight: .semibold))
                .foregroundStyle(tint)
                .frame(width: 40, height: 40)
                .background(tile, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            VStack(alignment: .leading, spacing: 1) {
                Text(title).font(.cdHeadline).foregroundStyle(Cd.ink)
                Text(sub).font(.cdFootnote).foregroundStyle(Cd.inkFaint).lineLimit(2)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 2)
        .contentShape(Rectangle())
    }
}

/// «Новый чат»: «Избранное», contacts, then anyone by name or @nick; a tap opens the DM.
struct CreateNewMessageView: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var found: [Cordice_V1_User] = []
    @State private var searching = false

    private var q: String {
        var s = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("@") { s.removeFirst() }
        return s.lowercased()
    }

    var body: some View {
        List {
            if q.isEmpty {
                Section {
                    Button {
                        app.showCreate = false
                        app.openSaved()
                    } label: {
                        HStack(spacing: 12) {
                            Avatar(initials: "", tone: AvatarTone(paletteIndex: 6), size: 40, saved: true)
                            Text("Избранное").font(.cdHeadline).foregroundStyle(Cd.ink)
                            Spacer(minLength: 0)
                        }
                        .contentShape(Rectangle())
                    }
                }
            }
            let contacts = matchingContacts
            if !contacts.isEmpty {
                Section(q.isEmpty ? "Контакты" : "В контактах") {
                    ForEach(contacts, id: \.user.id) { contact in
                        person(contact.user)
                    }
                }
            }
            let others = found.filter { user in
                user.id != app.connection.myUserID && !contacts.contains(where: { $0.user.id == user.id })
            }
            if !others.isEmpty {
                Section("Все в Cordice") {
                    ForEach(others, id: \.id) { user in
                        person(user)
                    }
                }
            }
            if !q.isEmpty && contacts.isEmpty && others.isEmpty {
                Section {
                    if searching {
                        ProgressView().frame(maxWidth: .infinity)
                    } else if q.count >= 2 {
                        Text("Никого не нашли — проверьте написание")
                            .font(.cdSubhead)
                            .foregroundStyle(Cd.inkFaint)
                    }
                }
            }
            if q.isEmpty && contacts.isEmpty {
                Section {
                    Text("Найдите человека по @нику или имени")
                        .font(.cdSubhead)
                        .foregroundStyle(Cd.inkFaint)
                }
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Новый чат")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Имя или @ник")
        .task(id: q) { await search(q) }
    }

    private var matchingContacts: [Cordice_V1_Contact] {
        let all = app.contacts.contacts.filter { $0.hasUser && $0.user.id != app.connection.myUserID }
        let list = q.isEmpty ? all : all.filter {
            $0.user.displayName.lowercased().contains(q) || $0.user.username.lowercased().contains(q)
                || ($0.hasAlias && $0.alias.lowercased().contains(q))
        }
        return list.sorted { UserInfo($0.user).name.localizedCaseInsensitiveCompare(UserInfo($1.user).name) == .orderedAscending }
    }

    private func person(_ user: Cordice_V1_User) -> some View {
        let info = UserInfo(user)
        return Button {
            app.showCreate = false
            app.openDM(with: user.id)
        } label: {
            HStack(spacing: 12) {
                Avatar(user: info, size: 40, presence: app.users.status(user.id))
                VStack(alignment: .leading, spacing: 1) {
                    Text(info.name).font(.cdHeadline).foregroundStyle(Cd.ink).lineLimit(1)
                    if !info.handle.isEmpty {
                        Text(info.handle).font(.cdFootnote).foregroundStyle(Cd.inkFaint).lineLimit(1)
                    }
                }
                Spacer(minLength: 0)
            }
            .contentShape(Rectangle())
        }
        .accessibilityLabel("Написать \(info.name)")
    }

    private func search(_ q: String) async {
        found = []
        guard q.count >= 2 else {
            searching = false
            return
        }
        searching = true
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard !Task.isCancelled else { return }
        let client = app.connection.client
        var users = (try? await client.searchUsers(q)) ?? []
        guard !Task.isCancelled else { return }
        // An exact @nick the search did not list.
        if users.isEmpty, q.count >= 3, q.allSatisfy({ $0.isLetter || $0.isNumber || $0 == "_" || $0 == "." }),
           let user = try? await client.userByUsername(q) {
            users = [user]
        }
        guard !Task.isCancelled else { return }
        for user in users { app.users.remember(user) }
        found = users
        searching = false
        app.users.loadPresence(users.map(\.id))
    }
}
