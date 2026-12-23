import CordiceKit
import SwiftUI

// «Удаление аккаунта», «Заблокированные», «Устройства»
// (Android `ui/settings/Settings.kt`).

// MARK: - Delete account

struct MeDeleteAccountPage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var state: Cordice_V1_AccountDeletionState?
    @State private var challenge: Cordice_V1_ActionCodeSent?
    @State private var code = ""
    @State private var error: String?
    @State private var busy = false
    @State private var confirm = false

    var body: some View {
        List {
            Section {
                VStack(spacing: 12) {
                    Image(systemName: "trash.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(Cd.danger)
                        .frame(width: 72, height: 72)
                        .background(Cd.dangerSoft, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                    if let scheduled = state?.hasDeletion == true ? state?.deletion : nil {
                        Text("Аккаунт удалится \(MeFormat.when(scheduled.scheduledForMs).lowercased()). Передумали — отмените, всё останется как было.")
                            .font(.cdCallout)
                            .foregroundStyle(Cd.ink)
                            .multilineTextAlignment(.center)
                    } else {
                        Text(warning)
                            .font(.cdCallout)
                            .foregroundStyle(Cd.ink)
                            .multilineTextAlignment(.center)
                    }
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .meRow()

            if state == nil {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
                    .meRow()
            } else if state?.hasDeletion == true {
                Section {
                    Button {
                        cancelDeletion()
                    } label: {
                        HStack {
                            Text("Отменить удаление").foregroundStyle(Cd.accentInk)
                            Spacer()
                            if busy { ProgressView() }
                        }
                    }
                    .disabled(busy)
                }
                .meRow()
            } else if let ch = challenge {
                Section {
                    TextField("Код", text: $code)
                        .keyboardType(.numberPad)
                        .textContentType(.oneTimeCode)
                        .font(.onest(22, .semibold, relativeTo: .title2))
                        .multilineTextAlignment(.center)
                        .onChange(of: code) { _, v in
                            let digits = String(v.filter(\.isNumber).prefix(8))
                            if digits != v { code = digits }
                            error = nil
                        }
                } header: {
                    Text("Код из \(ch.destinationMasked)")
                } footer: {
                    if let error { Text(error).foregroundStyle(Cd.danger) }
                }
                .meRow()

                Section {
                    Button(role: .destructive) { confirm = true } label: {
                        HStack {
                            Text("Удалить через \(graceText)").foregroundStyle(Cd.danger)
                            Spacer()
                            if busy { ProgressView() }
                        }
                    }
                    .disabled(code.count < 4 || busy)
                }
                .meRow()
            } else {
                Section {
                    Button(role: .destructive) { requestCode() } label: {
                        HStack {
                            Text("Удалить через \(graceText)").foregroundStyle(Cd.danger)
                            Spacer()
                            if busy { ProgressView() }
                        }
                    }
                    .disabled(busy)
                } footer: {
                    if let error {
                        Text(error).foregroundStyle(Cd.danger)
                    } else {
                        Text("Сначала пришлём код подтверждения. \(graceText) на передумать.")
                    }
                }
                .meRow()
            }
        }
        .meListStyle()
        .navigationTitle("Удаление аккаунта")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .alert("Удалить аккаунт?", isPresented: $confirm) {
            Button("Удалить", role: .destructive) { schedule() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text(warning)
        }
    }

    /// The server's grace period (`AccountDeletionState.grace_days`, 14 today; 14 when absent).
    private var graceDays: Int {
        let days = Int(state?.graceDays ?? 0)
        return days > 0 ? days : 14
    }

    /// «14 дней».
    private var graceText: String {
        "\(graceDays) \(RuFormat.plural(graceDays, "день", "дня", "дней"))"
    }

    /// The warning about what deleting the account removes and what stays.
    private var warning: String {
        "Через \(graceText) аккаунт удалится навсегда: профиль, контакты, номер и почта. Если войдёте раньше, удаление отменится.\n\n"
            + "Ваши сообщения в чатах с другими людьми останутся у них с подписью «Удалённый аккаунт». Если хотите их убрать, удалите их до удаления аккаунта.\n\n"
            + "Копии в резервных копиях исчезнут ещё через 30 дней."
    }

    private func load() async {
        let client = app.connection.client
        state = (try? await client.deletionState()) ?? Cordice_V1_AccountDeletionState()
    }

    private func requestCode() {
        busy = true
        let client = app.connection.client
        Task {
            do {
                challenge = try await client.requestDeletionCode()
                error = nil
            } catch {
                self.error = userMessage(for: error)
            }
            busy = false
        }
    }

    private func schedule() {
        guard let ch = challenge else { return }
        busy = true
        let client = app.connection.client
        let value = code
        Task {
            do {
                _ = try await client.scheduleDeletion(challengeID: ch.challengeID, code: value)
                challenge = nil
                code = ""
                await load()
            } catch {
                self.error = "Код не подошёл"
            }
            busy = false
        }
    }

    private func cancelDeletion() {
        busy = true
        let client = app.connection.client
        Task {
            do {
                try await client.cancelDeletion()
                app.showToast("Удаление отменено")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
            await load()
            busy = false
        }
    }
}

// MARK: - Blocked

struct MeBlockedPage: View {
    @Environment(AppModel.self) private var app
    @State private var loading = true
    @State private var adding = false
    @State private var nick = ""

    var body: some View {
        List {
            let list = app.contacts.blockedUsers
            if loading && list.isEmpty {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
                    .meRow()
            } else if list.isEmpty {
                Section {
                    addButton
                }
                .meRow()
            } else {
                Section {
                    ForEach(list, id: \.id) { u in
                        let info = UserInfo(u)
                        HStack(spacing: 12) {
                            Avatar(user: info, size: 40)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(info.name).font(.cdHeadline).foregroundStyle(Cd.ink).lineLimit(1)
                                if !info.handle.isEmpty {
                                    Text(info.handle).font(.cdFootnote).foregroundStyle(Cd.inkFaint).lineLimit(1)
                                }
                            }
                            Spacer()
                            Button("Разблокировать") { unblock(u.id) }
                                .font(.cdFootnote.weight(.semibold))
                                .buttonStyle(.bordered)
                                .tint(Cd.ink)
                        }
                        .swipeActions {
                            Button("Разблокировать") { unblock(u.id) }
                                .tint(Cd.accent)
                        }
                    }
                    addButton
                }
                .meRow()
            }
            Section {
            } footer: {
                Text("Заблокированные не могут писать, звонить, видеть ваш статус и сторис. Они не узнают об этом.")
            }
        }
        .meListStyle()
        .navigationTitle("Заблокированные")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await app.contacts.reloadBlocked()
            loading = false
        }
        .alert("Заблокировать", isPresented: $adding) {
            TextField("@ник", text: $nick)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
            Button("Заблокировать", role: .destructive) { blockByNick() }
            Button("Отмена", role: .cancel) {}
        }
    }

    private var addButton: some View {
        Button {
            nick = ""
            adding = true
        } label: {
            Text("Заблокировать…").foregroundStyle(Cd.accentInk)
        }
    }

    private func blockByNick() {
        var name = nick.trimmingCharacters(in: .whitespaces)
        if name.hasPrefix("@") { name.removeFirst() }
        guard name.count >= 2 else { return }
        let client = app.connection.client
        Task {
            do {
                let user = try await client.userByUsername(name)
                app.users.remember(user)
                try await app.contacts.block(user.id)
                await app.contacts.reloadBlocked()
                app.showToast("Заблокирован")
            } catch {
                app.showToast("Не нашли такого человека", error: true)
            }
        }
    }

    private func unblock(_ id: Int64) {
        Task {
            do {
                try await app.contacts.unblock(id)
                app.showToast("Разблокирован")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

// MARK: - Devices

struct MeDevicesPage: View {
    @Environment(AppModel.self) private var app
    @State private var sessions: [Cordice_V1_Session]?
    /// Layer 25: sessions unused this long end by themselves; 0 — an older server (hidden).
    @State private var ttlDays: Int32 = 0
    @State private var card: MeSessionItem?
    @State private var confirmAll = false
    @State private var scanning = false

    var body: some View {
        List {
            Section {
                Button { scanning = true } label: {
                    MeRowLabel(title: "Связать устройство", symbol: "qrcode.viewfinder", tint: MeTile.violet,
                               subtitle: "Компьютер или браузер по QR-коду")
                }
            }
            .meRow()

            if let list = sessions {
                let mine = list.first(where: \.current)
                // Layer 24: this sign-in still waits for «Это вы?» from another device (or 7 days).
                if mine?.unconfirmed == true {
                    Section {
                        Text("Этот вход ещё не подтверждён. Подтвердите его на устройстве, где вы уже вошли, или подождите 7 дней. До этого отсюда нельзя завершать другие сеансы и менять настройки безопасности.")
                            .font(.cdFootnote)
                            .foregroundStyle(Cd.inkMuted)
                    }
                    .meRow()
                }
                let others = list.filter { !$0.current }.sorted { $0.lastSeenAtMs > $1.lastSeenAtMs }
                if mine != nil || !others.isEmpty {
                    Section("Это устройство") {
                        if let mine { MeSessionRow(session: mine) }
                        if !others.isEmpty {
                            Button(role: .destructive) { confirmAll = true } label: {
                                Text("Завершить другие сеансы").foregroundStyle(Cd.danger)
                            }
                        }
                    }
                    .meRow()
                }
                if !others.isEmpty {
                    Section("Активные сеансы") {
                        ForEach(others, id: \.id) { s in
                            Button { card = MeSessionItem(session: s) } label: { MeSessionRow(session: s) }
                                .swipeActions {
                                    Button("Завершить", role: .destructive) { reset(s) }
                                }
                        }
                    }
                    .meRow()
                }
                if ttlDays > 0 {
                    Section {
                        ForEach(Self.ttlChoices, id: \.0) { choice in
                            MeCheckRow(title: choice.1, selected: ttlDays == choice.0) { setTtl(choice.0) }
                        }
                    } header: {
                        Text("Завершать сеанс, если им не пользуются")
                    } footer: {
                        Text("Устройство, на котором Cordice не открывали столько времени, выйдет из аккаунта само.")
                    }
                    .meRow()
                }
            } else {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
                    .meRow()
            }
        }
        .meListStyle()
        .navigationTitle("Устройства")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .sheet(item: $card) { item in
            MeSessionCard(session: item.session, onReset: { reset(item.session) }, onConfirm: { confirm(item.session) })
                .presentationDetents([.medium, .large])
        }
        .fullScreenCover(isPresented: $scanning) {
            MeLoginScannerView()
        }
        .onReceive(NotificationCenter.default.publisher(for: .cordiceSettingsChanged)) { n in
            if (n.userInfo?["kind"] as? String) == "sessions" { Task { await load() } }
        }
        .confirmationDialog("Завершить другие сеансы?", isPresented: $confirmAll, titleVisibility: .visible) {
            Button("Завершить", role: .destructive) { resetOthers() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Выйдете везде, кроме этого телефона.")
        }
    }

    private static let ttlChoices: [(Int32, String)] = [(7, "Неделя"), (30, "Месяц"), (90, "3 месяца"), (180, "6 месяцев")]

    private func setTtl(_ days: Int32) {
        guard days != ttlDays else { return }
        let before = ttlDays
        ttlDays = days
        let client = app.connection.client
        Task {
            do {
                try await client.setSessionTtl(days: days)
            } catch {
                ttlDays = before
                app.showToast("Не удалось сохранить", error: true)
            }
        }
    }

    private func load() async {
        let client = app.connection.client
        do {
            let list = try await client.sessionList()
            sessions = list.sessions
            ttlDays = list.sessionTtlDays
        } catch {
            if sessions == nil { sessions = [] }
            app.showToast(userMessage(for: error), error: true)
        }
    }

    private func reset(_ s: Cordice_V1_Session) {
        card = nil
        let client = app.connection.client
        Task {
            do {
                if s.unconfirmed { try await client.confirmSession(s.id, confirmed: false) } else { try await client.resetSession(s.id) }
                sessions?.removeAll { $0.id == s.id }
                app.showToast("Сеанс завершён")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    /// «Да, это я» (layer 24).
    private func confirm(_ s: Cordice_V1_Session) {
        card = nil
        let client = app.connection.client
        Task {
            do {
                try await client.confirmSession(s.id, confirmed: true)
                await load()
                app.showToast("Вход подтверждён")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func resetOthers() {
        let client = app.connection.client
        Task {
            do {
                try await client.resetOtherSessions()
                sessions = sessions?.filter(\.current)
                app.showToast("Другие сеансы завершены")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

private struct MeSessionItem: Identifiable {
    let session: Cordice_V1_Session
    var id: Int64 { session.id }
}

enum MePlatform {
    /// «Cordice для Android», «Firefox», «Cordice Desktop» — from the platform and the User-Agent.
    static func app(_ s: Cordice_V1_Session) -> String? {
        let ua = s.hasUserAgent ? s.userAgent : ""
        if s.platform == .android { return "Cordice для Android" }
        if s.platform == .ios { return "Cordice для iOS" }
        if ua.range(of: "Electron", options: .caseInsensitive) != nil || ua.range(of: "Tauri", options: .caseInsensitive) != nil { return "Cordice Desktop" }
        if ua.contains("Firefox/") { return "Firefox" }
        if ua.contains("Edg/") { return "Edge" }
        if ua.contains("OPR/") { return "Opera" }
        if ua.contains("Chrome/") { return "Chrome" }
        if ua.contains("Safari/") { return "Safari" }
        if s.platform == .web { return "Веб-версия" }
        return nil
    }

    static func color(_ p: Cordice_V1_Platform) -> Color {
        switch p {
        case .android: return Color(hex: 0x2FA85F)
        case .ios: return Color(hex: 0x14A3A3)
        case .web: return Color(hex: 0xD9558F)
        default: return Color(hex: 0x7B61E8)
        }
    }

    static func symbol(_ p: Cordice_V1_Platform) -> String {
        switch p {
        case .web: return "globe"
        case .android, .ios: return "iphone"
        default: return "desktopcomputer"
        }
    }
}

private struct MeSessionRow: View {
    var session: Cordice_V1_Session

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: MePlatform.symbol(session.platform))
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 36, height: 36)
                .background(MePlatform.color(session.platform), in: Circle())
            VStack(alignment: .leading, spacing: 2) {
                Text(session.deviceName.isEmpty ? "Устройство" : session.deviceName)
                    .font(.cdHeadline)
                    .foregroundStyle(Cd.ink)
                    .lineLimit(1)
                Text(whereText)
                    .font(.cdFootnote)
                    .foregroundStyle(session.current ? Cd.success : Cd.inkFaint)
                    .lineLimit(1)
                if session.unconfirmed && !session.current {
                    Text("Новый вход — это вы?")
                        .font(.cdFootnote.weight(.semibold))
                        .foregroundStyle(Cd.warn)
                }
            }
            Spacer(minLength: 0)
        }
        .accessibilityElement(children: .combine)
    }

    private var whereText: String {
        var parts: [String] = []
        if let app = MePlatform.app(session) { parts.append(app) }
        if session.hasIpCity, !session.ipCity.isEmpty { parts.append(session.ipCity) }
        parts.append(session.current ? "в сети" : RuFormat.listTime(Date(ms: session.lastSeenAtMs)))
        return parts.joined(separator: " · ")
    }
}

private struct MeSessionCard: View {
    @Environment(\.dismiss) private var dismiss
    var session: Cordice_V1_Session
    var onReset: () -> Void
    var onConfirm: () -> Void = {}

    var body: some View {
        NavigationStack {
            List {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: MePlatform.symbol(session.platform))
                            .font(.system(size: 28, weight: .semibold))
                            .foregroundStyle(.white)
                            .frame(width: 64, height: 64)
                            .background(MePlatform.color(session.platform), in: Circle())
                        Text(session.deviceName.isEmpty ? "Устройство" : session.deviceName)
                            .font(.cdTitle3)
                            .foregroundStyle(Cd.ink)
                            .multilineTextAlignment(.center)
                        Text(MeFormat.when(session.lastSeenAtMs))
                            .font(.cdFootnote)
                            .foregroundStyle(Cd.inkFaint)
                    }
                    .frame(maxWidth: .infinity)
                }
                .listRowBackground(Color.clear)

                Section {
                    if let app = MePlatform.app(session) {
                        LabeledContent("Приложение", value: app)
                    }
                    LabeledContent("Вход", value: MeFormat.when(session.createdAtMs))
                    if session.hasIp, !session.ip.isEmpty {
                        LabeledContent("IP-адрес", value: session.ip)
                    }
                    if session.hasIpCity, !session.ipCity.isEmpty {
                        LabeledContent("Местоположение", value: session.ipCity)
                    }
                } footer: {
                    Text("Местоположение — по IP, может быть неточным.")
                }
                .meRow()

                if !session.current {
                    Section {
                        if session.unconfirmed {
                            Button("Да, это я") {
                                dismiss()
                                onConfirm()
                            }
                        }
                        Button(session.unconfirmed ? "Нет, завершить сеанс" : "Завершить сеанс", role: .destructive) {
                            dismiss()
                            onReset()
                        }
                        .foregroundStyle(Cd.danger)
                    }
                    .meRow()
                }
            }
            .meListStyle()
            .navigationTitle("Сеанс")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Закрыть")
                }
            }
        }
    }
}
