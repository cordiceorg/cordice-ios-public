import CordiceKit
import Observation
import SwiftUI

// «Приватность»: security first (two-step, passcode, passkeys,
// sign-in e-mail), then who sees and who may — each rule on its own screen with ticks and, from
// layer 25, «Всегда разрешать» / «Никогда не разрешать»; 18+ (with the birthday), «Удалить аккаунт,
// если меня нет», permissions of this iPhone and «Удалить аккаунт» at the bottom.

/// The account's privacy settings, shared by «Приватность» and the rule screens: applied at once,
/// saved after a short pause; a refused save puts the last saved value back with a toast.
@MainActor
@Observable
final class MePrivacyModel {
    var settings: Cordice_V1_PrivacySettings?
    var failed = false
    @ObservationIgnored private var saved: Cordice_V1_PrivacySettings?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private(set) weak var app: AppModel?

    func load(_ app: AppModel) async {
        self.app = app
        do {
            let s = try await app.connection.client.privacy()
            settings = s
            saved = s
            failed = false
        } catch {
            if settings == nil { failed = true }
        }
    }

    func update(_ change: (inout Cordice_V1_PrivacySettings) -> Void) {
        guard var s = settings, let app else { return }
        change(&s)
        settings = s
        saveTask?.cancel()
        let client = app.connection.client
        let toSave = s
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 350_000_000)
            guard !Task.isCancelled else { return }
            do {
                let result = try await client.setPrivacy(toSave)
                guard let self, !Task.isCancelled else { return }
                self.settings = result
                self.saved = result
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.settings = self.saved
                app.showToast("Не удалось сохранить", error: true)
            }
        }
    }

    /// Replaces a rule's exception lists (layer 25); the answer is the whole settings.
    func setExceptions(_ rule: Cordice_V1_PrivacyRule, allow: [Int64], deny: [Int64]) async -> Bool {
        guard let app else { return false }
        do {
            let result = try await app.connection.client.setPrivacyExceptions(rule: rule, allow: allow, deny: deny)
            settings = result
            saved = result
            return true
        } catch {
            app.showToast(userMessage(for: error), error: true)
            return false
        }
    }

    func exceptions(_ rule: Cordice_V1_PrivacyRule, allow: Bool) -> [Cordice_V1_PrivacyException] {
        (settings?.exceptions ?? []).filter { $0.rule == rule && $0.allow == allow }
    }

    static func word(_ a: Cordice_V1_PrivacyAudience) -> String {
        switch a {
        case .contacts: return "Мои контакты"
        case .nobody: return "Никто"
        default: return "Все"
        }
    }

    static func word(_ p: Cordice_V1_FriendRequestPolicy) -> String {
        switch p {
        case .friendsOfFriends: return "Друзья друзей"
        case .sharedServers: return "С общих серверов"
        case .nobody: return "Никто"
        default: return "Все"
        }
    }

    static func value(_ a: Cordice_V1_PrivacyAudience) -> Cordice_V1_PrivacyAudience {
        a == .unspecified ? .everyone : a
    }

    /// «Мои контакты (−2, +1)»: the audience and how many exceptions change it.
    func summary(_ rule: MePrivacyRule) -> String {
        guard let s = settings else { return "" }
        let base = Self.word(Self.value(s[keyPath: rule.keyPath]))
        guard let r = rule.exceptions else { return base }
        let minus = exceptions(r, allow: false).count
        let plus = exceptions(r, allow: true).count
        let parts = [minus > 0 ? "−\(minus)" : nil, plus > 0 ? "+\(plus)" : nil].compactMap { $0 }
        return parts.isEmpty ? base : "\(base) (\(parts.joined(separator: ", ")))"
    }
}

/// One privacy rule (`PrivacySettings` field) and the words its screen uses.
struct MePrivacyRule: Identifiable, Hashable {
    let id: String
    /// The row in «Приватность».
    let title: String
    /// The section over the ticks: «Кто видит, когда я в сети».
    let question: String
    let footer: String
    let keyPath: WritableKeyPath<Cordice_V1_PrivacySettings, Cordice_V1_PrivacyAudience>
    /// The rule's exception lists (layer 25); nil — the rule takes none.
    var exceptions: Cordice_V1_PrivacyRule? = nil
    var audiences: [Cordice_V1_PrivacyAudience] = [.everyone, .contacts, .nobody]
    /// Layer 25: shown only when the server fills the field (an older server leaves it unspecified).
    var layer25 = false

    static func == (a: MePrivacyRule, b: MePrivacyRule) -> Bool { a.id == b.id }
    func hash(into h: inout Hasher) { h.combine(id) }

    static let lastSeen = MePrivacyRule(
        id: "lastSeen", title: "В сети и время захода", question: "Кто видит, когда я в сети",
        footer: "Остальные увидят примерное время: «был недавно», «на этой неделе» или «давно».",
        keyPath: \.lastSeen, exceptions: .lastSeen)
    static let showPhone = MePrivacyRule(
        id: "showPhone", title: "Номер телефона", question: "Кто видит мой номер",
        footer: "Номер виден в профиле тем, кому вы разрешили.",
        keyPath: \.showPhone, exceptions: .showPhone, layer25: true)
    static let findByPhone = MePrivacyRule(
        id: "phone", title: "Номер телефона", question: "Кто найдёт меня по номеру",
        footer: "По умолчанию — мои контакты. Найти вас по нику можно всегда.",
        keyPath: \.findByPhone)
    static let email = MePrivacyRule(
        id: "email", title: "Почта", question: "Кто найдёт меня по почте",
        footer: "Сама почта никому не показывается — только помогает найти вас.",
        keyPath: \.findByEmail)
    static let photo = MePrivacyRule(
        id: "photo", title: "Фото профиля", question: "Кто видит моё фото",
        footer: "Остальные увидят буквы имени вместо фото и обложки.",
        keyPath: \.profilePhoto, exceptions: .profilePhoto, layer25: true)
    static let about = MePrivacyRule(
        id: "about", title: "О себе", question: "Кто видит «О себе»",
        footer: "Остальные не увидят этот текст в вашем профиле.",
        keyPath: \.about, exceptions: .about, layer25: true)
    static let birthday = MePrivacyRule(
        id: "birthday", title: "День рождения", question: "Кто видит мой день рождения",
        footer: "Год можно скрыть в «Изменить профиль → День рождения».",
        keyPath: \.birthday, exceptions: .birthday, layer25: true)
    static let forwards = MePrivacyRule(
        id: "forwards", title: "Пересылка сообщений", question: "Чья пересылка ведёт ко мне",
        footer: "Когда остальные пересылают ваши сообщения, там будет только имя — без ссылки на профиль.",
        keyPath: \.forwards, exceptions: .forwards, layer25: true)
    static let calls = MePrivacyRule(
        id: "calls", title: "Звонки", question: "Кто может мне звонить",
        footer: "Остальные не смогут вам позвонить.",
        keyPath: \.calls, exceptions: .calls)
    static let voice = MePrivacyRule(
        id: "voice", title: "Голосовые и кружки", question: "Кто может присылать голосовые и кружки",
        footer: "Остальные смогут писать вам только текстом.",
        keyPath: \.voiceMessages, exceptions: .voiceMessages, layer25: true)
    static let messages = MePrivacyRule(
        id: "messages", title: "Сообщения", question: "Кто может написать мне первым",
        footer: "Остальные не смогут начать с вами личный чат. В группах и на серверах писать можно, как обычно.",
        keyPath: \.messages, exceptions: .messages, audiences: [.everyone, .contacts], layer25: true)
    static let groups = MePrivacyRule(
        id: "groups", title: "Группы и серверы", question: "Кто может добавлять меня в группы",
        footer: "Остальные не смогут добавить вас сами.",
        keyPath: \.groups, exceptions: .groups)
}

struct MePrivacyPage: View {
    @Environment(AppModel.self) private var app
    @State private var model = MePrivacyModel()
    @State private var twoFactor: Bool?
    @State private var passkeys: Int?
    @State private var identities = MeIdentities()
    /// Layer 25: «Удалить аккаунт, если меня нет» (months); nil — not answered (hidden).
    @State private var accountTtl: Int32?
    /// Layer 21: «мне есть 18» and whether «18+» is allowed in this app (changed only on the web / desktop).
    @State private var content: Cordice_V1_ContentSettings?
    @State private var askAge = false

    var body: some View {
        List {
            Section {
                NavigationLink(value: AppRoute.settings(.twoFactor)) {
                    MeRowLabel(title: "Двухэтапная защита", symbol: "checkmark.shield.fill", tint: MeTile.green,
                               value: twoFactor.map { $0 ? "Вкл" : "Выкл" })
                }
                NavigationLink(value: AppRoute.settings(.passcode)) {
                    MeRowLabel(title: "Код-пароль", symbol: "lock.rectangle.fill", tint: MeTile.orange,
                               value: PasscodeLock.shared.isSet ? "Вкл" : "Выкл")
                }
                NavigationLink {
                    MePasskeysPage { passkeys = $0 }
                } label: {
                    MeRowLabel(title: "Ключи доступа", symbol: "person.badge.key.fill", tint: MeTile.blue,
                               value: passkeys.map { $0 == 0 ? "Нет" : "\($0)" })
                }
                if identities.list != nil {
                    NavigationLink {
                        MeIdentityChangePage(kind: .email, current: identities.email) {
                            Task { await identities.load(app) }
                        }
                    } label: {
                        MeRowLabel(title: "Почта для входа", symbol: "envelope.fill", tint: MeTile.sky,
                                   value: identities.email.map(MeIdentities.maskedEmail) ?? "Добавить")
                    }
                }
            } header: {
                Text("Безопасность")
            }
            .meRow()

            if let s = model.settings {
                Section {
                    rule(.lastSeen)
                    NavigationLink {
                        MePrivacyRulePage(rule: has(.showPhone, s) ? .showPhone : .findByPhone,
                                          second: has(.showPhone, s) ? .findByPhone : nil, model: model)
                    } label: {
                        MeValueLabel(title: "Номер телефона", value: model.summary(has(.showPhone, s) ? .showPhone : .findByPhone))
                    }
                    rule(.email)
                    if has(.photo, s) { rule(.photo) }
                    if has(.about, s) { rule(.about) }
                    if has(.birthday, s) { rule(.birthday) }
                    if has(.forwards, s) { rule(.forwards) }
                } header: {
                    Text("Кто видит")
                }
                .meRow()

                Section {
                    if has(.messages, s) { rule(.messages) }
                    rule(.calls)
                    if has(.voice, s) { rule(.voice) }
                    rule(.groups)
                    NavigationLink {
                        MeFriendRequestsPage(model: model)
                    } label: {
                        MeValueLabel(title: "Заявки в друзья", value: MePrivacyModel.word(s.friendRequests))
                    }
                    NavigationLink(value: AppRoute.settings(.blocked)) {
                        MeValueLabel(title: "Заблокированные", value: app.contacts.blocked.isEmpty ? "Нет" : "\(app.contacts.blocked.count)")
                    }
                } header: {
                    Text("Кто может")
                } footer: {
                    if has(.messages, s) {
                        Text("В каждом правиле можно добавить исключения — кому всегда можно и кому никогда.")
                    }
                }
                .meRow()
            } else if model.failed {
                Section {
                    MeRetryRow(title: "Кто видит и кто может") { Task { await model.load(app) } }
                }
                .meRow()
            } else {
                Section { MeLoadingRow() }
                    .meRow()
            }

            if let cs = content {
                Section {
                    if cs.adultConfirmed {
                        MeValueLabel(title: "Возраст", value: "Подтверждено 18+")
                    } else {
                        Button { askAge = true } label: {
                            Text("Мне есть 18").foregroundStyle(Cd.accentInk)
                        }
                    }
                    MeValueLabel(title: "Пространства 18+ на iPhone", value: cs.showAgeRestricted ? "Показываются" : "Скрыты")
                } header: {
                    Text("Контент 18+")
                } footer: {
                    Text("Возраст подтверждается датой рождения. По правилам App Store пространства «18+» в приложении для iOS скрыты — включить их можно только в веб-версии или на компьютере. Порнография запрещена во всех публичных пространствах.")
                }
                .meRow()
            }

            if let months = accountTtl {
                Section {
                    NavigationLink {
                        MeAccountTtlPage(months: months) { accountTtl = $0 }
                    } label: {
                        MeValueLabel(title: "Если меня нет", value: MeAccountTtlPage.word(months))
                    }
                } header: {
                    Text("Удалить аккаунт сам")
                } footer: {
                    Text("Если вы долго не заходите, аккаунт удалится вместе с сообщениями и контактами.")
                }
                .meRow()
            }

            Section {
                NavigationLink(value: AppRoute.settings(.permissions)) {
                    MeRowLabel(title: "Разрешения", symbol: "hand.raised.fill", tint: MeTile.teal, subtitle: "Уведомления, микрофон, камера, контакты")
                }
            } header: {
                Text("На этом iPhone")
            }
            .meRow()

            Section {
                NavigationLink(value: AppRoute.settings(.delete)) {
                    Text("Удалить аккаунт").foregroundStyle(Cd.danger)
                }
            }
            .meRow()
        }
        .meListStyle()
        .navigationTitle("Приватность и защита")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .onReceive(NotificationCenter.default.publisher(for: .cordiceSettingsChanged)) { n in
            guard let kind = n.userInfo?["kind"] as? String else { return }
            if kind == "privacy" { Task { await model.load(app) } }
            if kind == "account" { Task { accountTtl = (try? await app.connection.client.accountTtl()) ?? accountTtl } }
            if kind == "profile" { Task { await identities.load(app) } }
        }
        .sheet(isPresented: $askAge) {
            MeAdultBirthdaySheet { content = $0 }
        }
    }

    /// A layer-25 rule the server knows (it fills the field).
    private func has(_ r: MePrivacyRule, _ s: Cordice_V1_PrivacySettings) -> Bool {
        !r.layer25 || s[keyPath: r.keyPath] != .unspecified
    }

    private func rule(_ r: MePrivacyRule) -> some View {
        NavigationLink {
            MePrivacyRulePage(rule: r, model: model)
        } label: {
            MeValueLabel(title: r.title, value: model.summary(r))
        }
    }

    private func load() async {
        let client = app.connection.client
        async let tf = try? client.twoFactor()
        async let cs = try? client.contentSettings()
        async let ttl = try? client.accountTtl()
        async let keys = try? MePasskeys.list(app)
        await model.load(app)
        await identities.load(app)
        await app.contacts.reloadBlocked()
        twoFactor = await tf?.enabled
        content = await cs
        accountTtl = await ttl
        if let list = await keys { passkeys = list.count }
    }
}

/// One rule: «Все / Мои контакты / Никто» with ticks and what it means, then «Всегда разрешать» /
/// «Никогда не разрешать» (only the list that changes something). «В сети и время захода» also holds
/// «Отметки о прочтении»; «Номер телефона» has a second rule (who finds me by it) under the first.
struct MePrivacyRulePage: View {
    let rule: MePrivacyRule
    var second: MePrivacyRule? = nil
    @Bindable var model: MePrivacyModel

    var body: some View {
        List {
            if let s = model.settings {
                audienceSection(rule, s)

                if let r = rule.exceptions, exceptionsKnown(s) {
                    let current = MePrivacyModel.value(s[keyPath: rule.keyPath])
                    Section {
                        if current != .everyone {
                            NavigationLink {
                                MePrivacyExceptionsPage(rule: r, allow: true, title: rule.title, model: model)
                            } label: {
                                MeValueLabel(title: "Всегда разрешать", value: count(r, allow: true, s))
                            }
                        }
                        if current != .nobody {
                            NavigationLink {
                                MePrivacyExceptionsPage(rule: r, allow: false, title: rule.title, model: model)
                            } label: {
                                MeValueLabel(title: "Никогда не разрешать", value: count(r, allow: false, s))
                            }
                        }
                    } header: {
                        Text("Исключения")
                    } footer: {
                        Text("Исключения важнее правила выше. Заблокированным нельзя ничего.")
                    }
                    .meRow()
                }

                if let second {
                    audienceSection(second, s)
                }

                if rule == .lastSeen {
                    Section {
                        Toggle("Отметки о прочтении", isOn: Binding(
                            get: { !s.hasReadReceipts || s.readReceipts },
                            set: { v in model.update { $0.readReceipts = v } }
                        ))
                        .tint(Cd.accent)
                    } footer: {
                        Text("Если выключить, собеседники не увидят, что вы прочитали, — и вы не увидите их отметки.")
                    }
                    .meRow()
                }
            } else {
                Section { MeLoadingRow() }
                    .meRow()
            }
        }
        .meListStyle()
        .animation(Cd.Motion.base, value: model.settings)
        .navigationTitle(rule.title)
        .navigationBarTitleDisplayMode(.inline)
    }

    /// Exceptions are a layer-25 feature: shown when the server knows the new rules (it fills them).
    private func exceptionsKnown(_ s: Cordice_V1_PrivacySettings) -> Bool {
        s.messages != .unspecified
    }

    private func count(_ r: Cordice_V1_PrivacyRule, allow: Bool, _ s: Cordice_V1_PrivacySettings) -> String {
        let n = s.exceptions.filter { $0.rule == r && $0.allow == allow }.count
        return n == 0 ? "Добавить" : "\(n)"
    }

    private func audienceSection(_ r: MePrivacyRule, _ s: Cordice_V1_PrivacySettings) -> some View {
        let current = MePrivacyModel.value(s[keyPath: r.keyPath])
        return Section {
            ForEach(r.audiences, id: \.self) { a in
                MeCheckRow(title: MePrivacyModel.word(a), selected: current == a) {
                    model.update { $0[keyPath: r.keyPath] = a }
                }
            }
        } header: {
            Text(r.question)
        } footer: {
            Text(r.footer)
        }
        .meRow()
    }
}

/// «Всегда разрешать» / «Никогда не разрешать» of one rule: the people, «Добавить» (contacts and
/// search), swipe to remove. Saved with `account.setPrivacyExceptions` (both lists at once).
struct MePrivacyExceptionsPage: View {
    let rule: Cordice_V1_PrivacyRule
    let allow: Bool
    let title: String
    @Bindable var model: MePrivacyModel

    @Environment(AppModel.self) private var app
    @State private var adding = false
    @State private var picked: [Cordice_V1_User] = []
    @State private var busy = false

    var body: some View {
        let list = model.exceptions(rule, allow: allow)
        List {
            Section {
                Button {
                    picked = []
                    adding = true
                } label: {
                    Label("Добавить", systemImage: "plus.circle.fill")
                        .foregroundStyle(Cd.accentInk)
                }
                ForEach(list, id: \.userID) { e in
                    row(e)
                        .swipeActions {
                            Button("Убрать", role: .destructive) { remove(e.userID) }
                        }
                }
            } footer: {
                Text(allow
                     ? "Этим людям правило «\(title)» всегда разрешает, что бы ни было выбрано выше."
                     : "Этим людям правило «\(title)» никогда не разрешает, что бы ни было выбрано выше.")
            }
            .meRow()
        }
        .meListStyle()
        .disabled(busy)
        .navigationTitle(allow ? "Всегда разрешать" : "Никогда не разрешать")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $adding) {
            NavigationStack {
                GroupPeoplePicker(picked: $picked, exclude: Set(list.map(\.userID)))
                    .navigationTitle(allow ? "Всегда разрешать" : "Никогда не разрешать")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .cancellationAction) {
                            Button("Отмена") { adding = false }
                        }
                        ToolbarItem(placement: .confirmationAction) {
                            Button(picked.isEmpty ? "Добавить" : "Добавить · \(picked.count)") {
                                let ids = picked.map(\.id)
                                adding = false
                                add(ids)
                            }
                            .disabled(picked.isEmpty)
                        }
                    }
            }
        }
    }

    private func row(_ e: Cordice_V1_PrivacyException) -> some View {
        HStack(spacing: 12) {
            if e.hasUser {
                let info = UserInfo(e.user)
                Avatar(user: info, size: 36)
                VStack(alignment: .leading, spacing: 1) {
                    Text(info.name).foregroundStyle(Cd.ink).lineLimit(1)
                    if !info.handle.isEmpty {
                        Text(info.handle).font(.cdFootnote).foregroundStyle(Cd.inkFaint).lineLimit(1)
                    }
                }
            } else {
                Text("Удалённый аккаунт").foregroundStyle(Cd.inkFaint)
            }
            Spacer(minLength: 0)
        }
    }

    private func save(allowIDs: [Int64], denyIDs: [Int64]) {
        busy = true
        Task {
            _ = await model.setExceptions(rule, allow: allowIDs, deny: denyIDs)
            busy = false
        }
    }

    private func add(_ ids: [Int64]) {
        var allowIDs = model.exceptions(rule, allow: true).map(\.userID)
        var denyIDs = model.exceptions(rule, allow: false).map(\.userID)
        // One person sits in one list: adding here takes them out of the other.
        if allow {
            denyIDs.removeAll { ids.contains($0) }
            allowIDs += ids.filter { !allowIDs.contains($0) }
        } else {
            allowIDs.removeAll { ids.contains($0) }
            denyIDs += ids.filter { !denyIDs.contains($0) }
        }
        save(allowIDs: allowIDs, denyIDs: denyIDs)
    }

    private func remove(_ id: Int64) {
        var allowIDs = model.exceptions(rule, allow: true).map(\.userID)
        var denyIDs = model.exceptions(rule, allow: false).map(\.userID)
        allowIDs.removeAll { $0 == id }
        denyIDs.removeAll { $0 == id }
        save(allowIDs: allowIDs, denyIDs: denyIDs)
    }
}

/// «Заявки в друзья»: Cordice's own four choices.
struct MeFriendRequestsPage: View {
    @Bindable var model: MePrivacyModel

    /// The launch build has no servers: no «С общих серверов».
    private static let policies: [Cordice_V1_FriendRequestPolicy] = Launch.mvp
        ? [.everyone, .friendsOfFriends, .nobody]
        : [.everyone, .friendsOfFriends, .sharedServers, .nobody]

    var body: some View {
        List {
            if let s = model.settings {
                let current = s.friendRequests == .unspecified ? .everyone : s.friendRequests
                Section {
                    ForEach(Self.policies, id: \.self) { p in
                        MeCheckRow(title: MePrivacyModel.word(p), selected: current == p) {
                            model.update { $0.friendRequests = p }
                        }
                    }
                } header: {
                    Text("Кто может прислать заявку")
                } footer: {
                    Text("Остальные не смогут прислать вам заявку.")
                }
                .meRow()
            }
        }
        .meListStyle()
        .navigationTitle("Заявки в друзья")
        .navigationBarTitleDisplayMode(.inline)
    }
}

/// «Удалить аккаунт сам → Если меня нет»: 1, 3, 6 or 12 months (layer 25, `account.setAccountTtl`).
struct MeAccountTtlPage: View {
    @State var months: Int32
    var onChange: (Int32) -> Void

    @Environment(AppModel.self) private var app
    @State private var busy = false

    static let choices: [Int32] = [1, 3, 6, 12]

    static func word(_ m: Int32) -> String {
        m == 12 ? "Через год" : "Через \(m) \(RuFormat.plural(Int(m), "месяц", "месяца", "месяцев"))"
    }

    var body: some View {
        List {
            Section {
                ForEach(Self.choices, id: \.self) { m in
                    MeCheckRow(title: Self.word(m), selected: months == m) { set(m) }
                }
            } header: {
                Text("Удалить аккаунт, если меня нет")
            } footer: {
                Text("За неделю до этого придёт предупреждение на почту и в чат «Cordice». Потом удаление запланируется на 14 дней — войдёте, и оно отменится.")
            }
            .meRow()
        }
        .meListStyle()
        .disabled(busy)
        .navigationTitle("Если меня нет")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func set(_ m: Int32) {
        guard m != months else { return }
        let before = months
        months = m
        busy = true
        let client = app.connection.client
        Task {
            do {
                let saved = try await client.setAccountTtl(months: m)
                months = saved
                onChange(saved)
            } catch {
                months = before
                app.showToast("Не удалось сохранить", error: true)
            }
            busy = false
        }
    }
}
