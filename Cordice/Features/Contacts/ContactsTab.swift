import CordiceKit
import CryptoKit
import SwiftUI

/// «Контакты» (Android `ContactsTab`): requests, «Найти людей» (nick, phone, address book, QR),
/// invite; who is online; friends A–Я with presence, «Написать» and «Позвонить» on each row.
/// Swipe: write / remove; tap: the profile.
struct ContactsTab: View {
    @Environment(AppModel.self) private var app
    @State private var query = ""
    @State private var showRequests = false
    @State private var showAdd = false
    @State private var removing: Cordice_V1_Contact?

    private var people: [Cordice_V1_Contact] { app.contacts.contacts }

    private var shown: [Cordice_V1_Contact] {
        let q = query.trimmingCharacters(in: .whitespaces).lowercased()
        return people
            .filter { c in
                q.isEmpty || ContactsStore.name(c).lowercased().contains(q) || c.user.username.lowercased().contains(q)
            }
            .sorted { ContactsStore.name($0).localizedCaseInsensitiveCompare(ContactsStore.name($1)) == .orderedAscending }
    }

    private var online: [Cordice_V1_Contact] {
        shown.filter { c in
            switch app.users.status(c.user.id) {
            case .online?, .idle?, .dnd?: return true
            default: return false
            }
        }
    }

    /// Letter sections, «#» for names that don't start with a letter.
    private var groups: [ContactsLetterGroup] {
        var out: [ContactsLetterGroup] = []
        for c in shown {
            let first = ContactsStore.name(c).first.map { String($0).uppercased() } ?? "#"
            let letter = first.first?.isLetter == true ? first : "#"
            if out.last?.letter == letter {
                out[out.count - 1].items.append(c)
            } else if let i = out.firstIndex(where: { $0.letter == letter }) {
                out[i].items.append(c)
            } else {
                out.append(ContactsLetterGroup(letter: letter, items: [c]))
            }
        }
        return out
    }

    var body: some View {
        List {
            if query.isEmpty {
                Section {
                    // The launch build: only when someone has sent a request (people are added at once).
                    if !Launch.mvp || !app.contacts.incoming.isEmpty {
                        Button { showRequests = true } label: {
                            HStack(spacing: 12) {
                                ContactsActionIcon(symbol: "person.badge.plus")
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("Заявки в друзья").foregroundStyle(Cd.ink)
                                    Text(requestsSubtitle).font(.cdFootnote).foregroundStyle(Cd.inkFaint).lineLimit(1)
                                }
                                Spacer()
                                UnreadBadge(count: app.contacts.incomingCount)
                            }
                        }
                    }
                    Button { showAdd = true } label: {
                        actionRow("magnifyingglass", "Найти людей", "По нику, номеру или QR-коду")
                    }
                    ShareLink(item: "Я в Cordice — присоединяйтесь: https://app.cordice.org") {
                        actionRow("link", "Пригласить в Cordice", "Ссылка или SMS")
                    }
                }
                .meRow()
            }

            if !online.isEmpty {
                Section {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(alignment: .top, spacing: 14) {
                            ForEach(online, id: \.user.id) { c in
                                Button { app.openDM(with: c.user.id) } label: {
                                    VStack(spacing: 5) {
                                        Avatar(user: UserInfo(c.user), size: 56, presence: app.users.status(c.user.id))
                                        Text(ContactsStore.name(c).split(separator: " ").first.map(String.init) ?? "")
                                            .font(.cdCaption)
                                            .foregroundStyle(Cd.inkMuted)
                                            .lineLimit(1)
                                    }
                                    .frame(width: 62)
                                }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Написать: \(ContactsStore.name(c))")
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.vertical, 8)
                    }
                    .listRowInsets(EdgeInsets())
                } header: {
                    Text("В сети · \(online.count)")
                }
                .meRow()
            }

            ForEach(groups) { group in
                Section(group.letter) {
                    ForEach(group.items, id: \.user.id) { c in
                        row(c)
                    }
                }
                .meRow()
            }

            if app.contacts.loaded && people.isEmpty {
                Section {
                    EmptyStateView(
                        mascot: "point", title: "Контактов пока нет",
                        message: "Найдите друзей по нику — они появятся здесь, когда примут заявку",
                        actionTitle: "Найти людей", action: { showAdd = true }
                    )
                    .frame(minHeight: 320)
                }
                .listRowBackground(Color.clear)
            } else if !query.isEmpty && shown.isEmpty {
                Section {
                    Text("Никого не нашлось. Попробуйте «Найти людей» — там поиск по всему Cordice.")
                        .foregroundStyle(Cd.inkFaint)
                }
                .meRow()
            }
        }
        .meListStyle()
        .navigationTitle("Контакты")
        .navigationBarTitleDisplayMode(.large)
        // Always in the bar's drawer, under the title: with `.automatic` the field started folded
        // and showed up behind the navigation bar (the list's inset didn't count it).
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Поиск среди \(people.count) \(RuFormat.plural(people.count, "контакта", "контактов", "контактов"))")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { showAdd = true } label: { Image(systemName: "person.badge.plus") }
                    .accessibilityLabel("Добавить в друзья")
            }
        }
        .refreshable { await app.contacts.reload() }
        .task(id: people.map(\.user.id)) {
            app.users.loadPresence(people.map(\.user.id))
        }
        .task {
            if !app.contacts.loaded { await app.contacts.reload() }
        }
        .sheet(isPresented: $showRequests) {
            ContactsRequestsSheet()
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showAdd) {
            ContactsFindPeopleSheet()
                .presentationDetents([.large])
        }
        .confirmationDialog(
            "Удалить из друзей?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible,
            presenting: removing
        ) { c in
            Button("Удалить", role: .destructive) { remove(c) }
            Button("Отмена", role: .cancel) {}
        } message: { c in
            Text("\(ContactsStore.name(c)) пропадёт из контактов. Переписка останется.")
        }
    }

    private var requestsSubtitle: String {
        let names = app.contacts.incoming.compactMap { $0.hasUser ? UserInfo($0.user).name : nil }
        return names.isEmpty ? "Новых нет" : names.prefix(2).joined(separator: ", ")
    }

    private func actionRow(_ symbol: String, _ title: String, _ subtitle: String) -> some View {
        HStack(spacing: 12) {
            ContactsActionIcon(symbol: symbol)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).foregroundStyle(Cd.ink)
                Text(subtitle).font(.cdFootnote).foregroundStyle(Cd.inkFaint)
            }
        }
    }

    private func row(_ c: Cordice_V1_Contact) -> some View {
        let id = c.user.id
        let status = app.users.status(id)
        return HStack(spacing: 8) {
            Button { app.push(.user(id, conversationID: nil)) } label: {
                HStack(spacing: 12) {
                    Avatar(user: UserInfo(c.user), size: 46, presence: status)
                    VStack(alignment: .leading, spacing: 2) {
                        HStack(spacing: 4) {
                            emojiText(ContactsStore.name(c), font: .cdHeadline)
                                .foregroundStyle(Cd.ink)
                                .lineLimit(1)
                            if c.favorite {
                                Image(systemName: "star.fill")
                                    .font(.system(size: 11))
                                    .foregroundStyle(Cd.warn)
                                    .accessibilityLabel("Избранный")
                            }
                        }
                        emojiText(line(c), font: .cdFootnote)
                            .foregroundStyle(status == .online ? Cd.success : Cd.inkFaint)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            ContactsRoundButton(symbol: "bubble.left.fill", label: "Написать") { app.openDM(with: id) }
            ContactsRoundButton(symbol: "phone.fill", label: "Позвонить") { call(id) }
        }
        .swipeActions(edge: .leading) {
            Button { app.openDM(with: id) } label: {
                Label("Написать", systemImage: "bubble.left.fill")
            }
            .tint(Cd.accent)
        }
        .swipeActions(edge: .trailing) {
            Button(role: .destructive) { removing = c } label: {
                Label("Удалить", systemImage: "person.badge.minus")
            }
        }
        .contextMenu {
            Button { app.openDM(with: id) } label: { Label("Написать", systemImage: "bubble.left") }
            Button { app.push(.user(id, conversationID: nil)) } label: { Label("Профиль", systemImage: "person.crop.circle") }
            Button(role: .destructive) { removing = c } label: { Label("Удалить из друзей", systemImage: "person.badge.minus") }
        }
    }

    /// «в сети · 🎮 Играю», «был(а) в 14:20».
    private func line(_ c: Cordice_V1_Contact) -> String {
        let id = c.user.id
        var parts: [String] = []
        if let seen = app.users.lastSeenText(id) {
            parts.append(seen)
        } else if !c.user.username.isEmpty {
            parts.append("@\(c.user.username)")
        }
        if let p = app.users.presence[id], p.hasCustomStatus, let custom = customStatusLine(p.customStatus) {
            parts.append(custom)
        }
        return parts.joined(separator: " · ")
    }

    /// The DM with this person (made if missing), then a voice call in it.
    private func call(_ userID: Int64) {
        let client = app.connection.client
        Task {
            do {
                let dm = try await client.createDm(userID: userID)
                app.calls.startCall(conversationID: dm.id, video: false)
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func remove(_ c: Cordice_V1_Contact) {
        Task {
            do {
                try await app.contacts.removeFriend(c.user.id)
                app.showToast("Удалён из друзей")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

/// Friends under one letter.
struct ContactsLetterGroup: Identifiable {
    var letter: String
    var items: [Cordice_V1_Contact]
    var id: String { letter }
}

/// «Написать» / «Позвонить» on a contact row (38 pt circle).
private struct ContactsRoundButton: View {
    var symbol: String
    var label: String
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Cd.accentInk)
                .frame(width: 38, height: 38)
                .background(Cd.accentSoft, in: Circle())
        }
        .buttonStyle(.borderless)
        .accessibilityLabel(label)
    }
}

/// The accent glyph of the top action rows.
struct ContactsActionIcon: View {
    var symbol: String

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(Cd.accentInk)
            .frame(width: 34, height: 34)
            .background(Cd.accentSoft, in: Circle())
            .accessibilityHidden(true)
    }
}

// MARK: - Requests

/// «Заявки»: incoming (accept / decline) and sent (cancel).
struct ContactsRequestsSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var busy: Set<Int64> = []

    var body: some View {
        NavigationStack {
            List {
                let incoming = app.contacts.incoming
                let outgoing = app.contacts.outgoing
                if incoming.isEmpty && outgoing.isEmpty {
                    Section {
                        EmptyStateView(mascot: "calm", title: "Заявок нет", message: "Новые заявки в друзья появятся здесь")
                            .frame(minHeight: 260)
                    }
                    .listRowBackground(Color.clear)
                }
                if !incoming.isEmpty {
                    Section("Входящие · \(incoming.count)") {
                        ForEach(incoming, id: \.id) { r in
                            requestRow(r, subtitle: r.hasUser && !r.user.username.isEmpty ? "@\(r.user.username)" : "хочет дружить") {
                                Button("Принять") { act(r) { try await app.contacts.accept(r) } }
                                    .buttonStyle(.borderedProminent)
                                    .tint(Cd.accent)
                                Button {
                                    act(r) { try await app.contacts.decline(r) }
                                } label: {
                                    Image(systemName: "xmark")
                                }
                                .buttonStyle(.bordered)
                                .tint(Cd.inkMuted)
                                .accessibilityLabel("Отклонить")
                            }
                        }
                    }
                    .meRow()
                }
                if !outgoing.isEmpty {
                    Section("Отправленные") {
                        ForEach(outgoing, id: \.id) { r in
                            requestRow(r, subtitle: "ждёт ответа") {
                                Button("Отменить") { act(r) { try await app.contacts.cancel(r) } }
                                    .buttonStyle(.bordered)
                                    .tint(Cd.ink)
                            }
                        }
                    }
                    .meRow()
                }
            }
            .meListStyle()
            .navigationTitle("Заявки")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Закрыть")
                }
            }
            .task { await app.contacts.reload() }
        }
    }

    private func requestRow<Actions: View>(_ r: Cordice_V1_FriendRequest, subtitle: String, @ViewBuilder actions: () -> Actions) -> some View {
        let otherID = r.fromUserID == app.connection.myUserID ? r.toUserID : r.fromUserID
        let info = r.hasUser ? UserInfo(r.user) : app.users.user(otherID)
        return HStack(spacing: 12) {
            Button {
                dismiss()
                app.push(.user(otherID, conversationID: nil))
            } label: {
                HStack(spacing: 12) {
                    if let info {
                        Avatar(user: info, size: 46)
                    } else {
                        Avatar(initials: "?", tone: AvatarTone(paletteIndex: 7), size: 46)
                    }
                    VStack(alignment: .leading, spacing: 2) {
                        Text(info?.name ?? "Пользователь").font(.cdHeadline).foregroundStyle(Cd.ink).lineLimit(1)
                        Text(subtitle).font(.cdFootnote).foregroundStyle(Cd.inkFaint).lineLimit(1)
                    }
                }
            }
            .buttonStyle(.plain)
            Spacer(minLength: 4)
            if busy.contains(r.id) {
                ProgressView()
            } else {
                actions()
            }
        }
        .font(.cdSubhead.weight(.semibold))
        .onAppear { if !r.hasUser { app.users.ensure([otherID]) } }
    }

    private func act(_ r: Cordice_V1_FriendRequest, _ work: @escaping () async throws -> Void) {
        busy.insert(r.id)
        Task {
            do {
                try await work()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
            busy.remove(r.id)
        }
    }
}

// MARK: - Find people

/// «Найти людей»: by nick (`users.search`), by phone number (a one-number contacts import — the same
/// privacy rules as the address book), from the phone's contacts, or by scanning a profile QR.
struct ContactsFindPeopleSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var results: [Cordice_V1_User] = []
    @State private var note: String?
    @State private var busy = false
    @State private var sending: Set<Int64> = []
    @State private var showImport = false
    @State private var scanning = false
    @FocusState private var focused: Bool

    var body: some View {
        NavigationStack {
            List {
                Section {
                    HStack(spacing: 8) {
                        Image(systemName: "magnifyingglass").foregroundStyle(Cd.inkFaint)
                        TextField("Ник или номер телефона", text: $query)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .focused($focused)
                            .submitLabel(.search)
                            .onSubmit { submit() }
                        if busy { ProgressView().controlSize(.small) }
                    }
                    if let phone {
                        Button { byPhone(phone) } label: {
                            Text("Найти по номеру \(phone)")
                                .font(.cdHeadline)
                                .foregroundStyle(Cd.accentInk)
                        }
                        .disabled(busy)
                    }
                } footer: {
                    if let note { Text(note) }
                }
                .meRow()

                if !results.isEmpty {
                    Section("Люди") {
                        ForEach(results, id: \.id) { u in
                            resultRow(u)
                        }
                    }
                    .meRow()
                }

                Section {
                    Button { showImport = true } label: {
                        HStack(spacing: 12) {
                            ContactsActionIcon(symbol: "person.crop.rectangle.stack")
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Из контактов телефона").foregroundStyle(Cd.ink)
                                Text("Сверим номера, сами контакты не храним").font(.cdFootnote).foregroundStyle(Cd.inkFaint)
                            }
                        }
                    }
                    Button { scanning = true } label: {
                        HStack(spacing: 12) {
                            ContactsActionIcon(symbol: "qrcode.viewfinder")
                            VStack(alignment: .leading, spacing: 2) {
                                Text("Сканировать QR-код").foregroundStyle(Cd.ink)
                                Text("Код из профиля друга").font(.cdFootnote).foregroundStyle(Cd.inkFaint)
                            }
                        }
                    }
                }
                .meRow()
            }
            .meListStyle()
            .navigationTitle("Найти людей")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
            .onAppear { focused = true }
            .task(id: query) { await search() }
            .sheet(isPresented: $showImport) {
                ContactsImportSheet()
                    .presentationDetents([.large])
            }
            .fullScreenCover(isPresented: $scanning) {
                MeLoginScannerView(prompt: "Наведите на QR-код профиля", onLink: { url in profile(from: url) })
            }
        }
    }

    /// The typed text as a phone number (E.164), or nil when it reads as a nick.
    private var phone: String? {
        let t = query.trimmingCharacters(in: .whitespaces)
        guard !t.isEmpty, !t.contains(where: { $0.isLetter || "@_.".contains($0) }) else { return nil }
        return ContactsDigests.normalizePhone(t)
    }

    private var bare: String {
        let t = query.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("@") ? String(t.dropFirst()) : t
    }

    private func resultRow(_ u: Cordice_V1_User) -> some View {
        let info = UserInfo(u)
        return HStack(spacing: 12) {
            Button {
                dismiss()
                app.push(.user(u.id, conversationID: nil))
            } label: {
                HStack(spacing: 12) {
                    Avatar(user: info, size: 44)
                    VStack(alignment: .leading, spacing: 2) {
                        emojiText(info.name, font: .cdHeadline).foregroundStyle(Cd.ink).lineLimit(1)
                        if !info.handle.isEmpty {
                            Text(info.handle).font(.cdFootnote).foregroundStyle(Cd.inkFaint).lineLimit(1)
                        }
                    }
                }
            }
            .buttonStyle(.plain)
            Spacer(minLength: 4)
            stateView(u)
        }
    }

    @ViewBuilder
    private func stateView(_ u: Cordice_V1_User) -> some View {
        if u.id == app.connection.myUserID {
            Text("Это вы").font(.cdFootnote).foregroundStyle(Cd.inkFaint)
        } else if app.contacts.isFriend(u.id) {
            Button("Написать") {
                dismiss()
                app.openDM(with: u.id)
            }
            .font(.cdSubhead.weight(.semibold))
            .buttonStyle(.bordered)
            .tint(Cd.ink)
        } else if app.contacts.outgoingRequest(to: u.id) != nil {
            Text("Отправлена").font(.cdFootnote).foregroundStyle(Cd.inkFaint)
        } else if let r = app.contacts.incomingRequest(from: u.id) {
            Button("Принять") {
                Task {
                    do { try await app.contacts.accept(r) } catch { app.showToast(userMessage(for: error), error: true) }
                }
            }
            .font(.cdSubhead.weight(.semibold))
            .buttonStyle(.borderedProminent)
            .tint(Cd.accent)
        } else if sending.contains(u.id) {
            ProgressView()
        } else {
            Button("Добавить") { send(u.id) }
                .font(.cdSubhead.weight(.semibold))
                .buttonStyle(.borderedProminent)
                .tint(Cd.accent)
        }
    }

    private func search() async {
        note = nil
        guard phone == nil else { return }
        let q = bare
        guard q.count >= 2 else {
            results = []
            busy = false
            return
        }
        try? await Task.sleep(nanoseconds: 400_000_000)
        guard !Task.isCancelled else { return }
        busy = true
        let client = app.connection.client
        let found = (try? await client.searchUsers(q)) ?? []
        guard !Task.isCancelled else { return }
        for u in found { app.users.remember(u) }
        results = found
        note = found.isEmpty ? "Никого не нашли" : nil
        busy = false
    }

    private func submit() {
        if let phone {
            byPhone(phone)
            return
        }
        let q = bare
        guard q.count >= 2, !results.contains(where: { $0.username.lowercased() == q.lowercased() }) else { return }
        let client = app.connection.client
        Task {
            if let u = try? await client.userByUsername(q) {
                app.users.remember(u)
                results = [u]
                note = nil
            }
        }
    }

    /// One number → its SHA-256 → who has it (if they let people find them by number).
    private func byPhone(_ e164: String) {
        busy = true
        let digest = Data(SHA256.hash(data: Data(e164.utf8)))
        Task {
            do {
                let found = try await app.contacts.importAddressBook([digest])
                results = found
                note = found.isEmpty ? "С этим номером никого нет — или человек скрыл номер" : nil
                await app.contacts.reload()
            } catch {
                note = userMessage(for: error)
            }
            busy = false
        }
    }

    /// A profile QR (`crdc.xyz/<nick>`, `cordice.org/@<nick>`, `<nick>.<personal domain>`) →
    /// `links.resolve` → that person in the list.
    private func profile(from url: URL) {
        guard let path = CordiceLinks.path(of: url.absoluteString), !path.hasPrefix("+") else {
            note = "Это не QR-код профиля Cordice"
            return
        }
        busy = true
        let client = app.connection.client
        Task {
            do {
                if case .user(let u)? = try await client.resolveLink(path).kind {
                    app.users.remember(u)
                    results = [u]
                    note = nil
                } else {
                    note = "Это не QR-код профиля Cordice"
                }
            } catch {
                note = "Профиль не найден"
            }
            busy = false
        }
    }

    private func send(_ userID: Int64) {
        sending.insert(userID)
        Task {
            do {
                try await app.contacts.sendRequest(userID)
                app.showToast("Заявка отправлена")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
            sending.remove(userID)
        }
    }
}
