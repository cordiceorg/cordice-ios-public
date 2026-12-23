import CordiceKit
import Observation
import SwiftUI
import UIKit
import UserNotifications

// «Уведомления» with chat types, «Серверы» and «Тихие часы» (Android `NotificationsPage`,
// `ServerNotificationsPage`, `QuietHoursPage`).

/// The account's notification settings, shared by «Уведомления и звуки» and its sub-pages:
/// applied at once, saved after a short pause (the time wheels change on every tick).
@MainActor
@Observable
final class MeNotifyModel {
    var settings: Cordice_V1_NotifySettings?
    var failed = false
    @ObservationIgnored private var saved: Cordice_V1_NotifySettings?
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private weak var app: AppModel?

    func load(_ app: AppModel) async {
        self.app = app
        let client = app.connection.client
        do {
            let s = try await client.notifySettings()
            settings = s
            saved = s
            failed = false
        } catch {
            if settings == nil { failed = true }
        }
    }

    /// The server's answer to something other than a save (a reset): the new last-saved state.
    func replace(_ s: Cordice_V1_NotifySettings) {
        saveTask?.cancel()
        settings = s
        saved = s
    }

    func update(_ change: (inout Cordice_V1_NotifySettings) -> Void) {
        guard var s = settings, let app else { return }
        change(&s)
        s.utcOffsetMinutes = Int32(TimeZone.current.secondsFromGMT() / 60)
        settings = s
        saveTask?.cancel()
        let client = app.connection.client
        let toSave = s
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 450_000_000)
            guard !Task.isCancelled else { return }
            do {
                let result = try await client.setNotifySettings(toSave)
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

    static func levelWord(_ l: Cordice_V1_NotifyLevel) -> String {
        switch l {
        case .all: return "Все"
        case .nothing: return "Ничего"
        default: return "Только @"
        }
    }

    static let levels: [(Cordice_V1_NotifyLevel, String, String)] = [
        (.all, "Все сообщения", "Шумно на больших серверах"),
        (.mentions, "Только @упоминания", "Рекомендуем"),
        (.nothing, "Ничего", "Только бейдж"),
    ]
}

/// One chat type of «Уведомления из чатов» (layer 25): its switches in `NotifySettings` and the
/// scope of its exceptions in `account.getNotifyOverrides`.
enum MeChatType: String, CaseIterable, Identifiable {
    case dm
    case group
    case broadcast

    var id: String { rawValue }

    var title: String {
        switch self {
        case .dm: return "Личные чаты"
        case .group: return "Группы"
        case .broadcast: return "Каналы"
        }
    }

    var kind: ChatKind {
        switch self {
        case .dm: return .dm
        case .group: return .group
        case .broadcast: return .broadcast
        }
    }

    var enabled: WritableKeyPath<Cordice_V1_NotifySettings, Bool> {
        switch self {
        case .dm: return \.dmEnabled
        case .group: return \.groupEnabled
        case .broadcast: return \.channelEnabled
        }
    }

    var preview: WritableKeyPath<Cordice_V1_NotifySettings, Bool> {
        switch self {
        case .dm: return \.dmPreview
        case .group: return \.groupPreview
        case .broadcast: return \.channelPreview
        }
    }

    /// The server fills these from layer 25 (older ones leave them absent — the rows are hidden).
    static func known(_ s: Cordice_V1_NotifySettings) -> Bool { s.hasDmEnabled }

    static func isOn(_ s: Cordice_V1_NotifySettings, _ t: MeChatType) -> Bool {
        switch t {
        case .dm: return !s.hasDmEnabled || s.dmEnabled
        case .group: return !s.hasGroupEnabled || s.groupEnabled
        case .broadcast: return !s.hasChannelEnabled || s.channelEnabled
        }
    }

    static func previewOn(_ s: Cordice_V1_NotifySettings, _ t: MeChatType) -> Bool {
        switch t {
        case .dm: return !s.hasDmPreview || s.dmPreview
        case .group: return !s.hasGroupPreview || s.groupPreview
        case .broadcast: return !s.hasChannelPreview || s.channelPreview
        }
    }
}

/// «Уведомления»: the iPhone permission, chats by type with their
/// exceptions (layer 25), servers, quiet hours, what a push shows, and «Сбросить все уведомления».
struct MeNotificationsPage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var model = MeNotifyModel()
    @State private var systemStatus: UNAuthorizationStatus?
    /// Exceptions per chat type (layer 25); nil — not loaded / an older server.
    @State private var exceptions: [MeChatType: Int] = [:]
    @State private var confirmReset = false

    var body: some View {
        List {
            Section {
                systemRow
            } header: {
                Text("На этом iPhone")
            } footer: {
                if systemStatus == .denied {
                    Text("Уведомления выключены в настройках iOS — сообщения и звонки не будут приходить, пока приложение закрыто.")
                }
            }
            .meRow()

            if let s = model.settings {
                Section {
                    if MeChatType.known(s) {
                        ForEach(MeChatType.allCases) { t in
                            NavigationLink {
                                MeChatTypeNotifyPage(type: t, model: model)
                            } label: {
                                MeValueLabel(title: t.title, value: typeValue(t, s))
                            }
                        }
                    }
                    // The launch build has no servers.
                    if !Launch.mvp {
                        NavigationLink(value: AppRoute.settings(.notificationsServers)) {
                            MeValueLabel(title: "Серверы", value: MeNotifyModel.levelWord(s.serverDefaultLevel))
                        }
                    }
                } header: {
                    Text("Из чатов")
                }
                .meRow()

                Section {
                    NavigationLink(value: AppRoute.settings(.quietHours)) {
                        MeValueLabel(title: "Тихие часы", value: s.dndEnabled ? MeFormat.hours(s) : "Выкл")
                    }
                }
                .meRow()

                Section {
                    Toggle(isOn: Binding(
                        get: { !(model.settings ?? s).hidePreview },
                        set: { v in model.update { $0.hidePreview = !v } }
                    )) {
                        MeValueLabel(title: "Текст сообщения", subtitle: "Иначе — только «Новое сообщение»")
                    }
                    .tint(Cd.accent)
                    Toggle(isOn: Binding(
                        get: { (model.settings ?? s).skipMobileWhenDesktop },
                        set: { v in model.update { $0.skipMobileWhenDesktop = v } }
                    )) {
                        MeValueLabel(title: "Тише, когда я за компьютером", subtitle: "Не дублировать на телефон, пока вы в сети на десктопе")
                    }
                    .tint(Cd.accent)
                    Button {
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
                    } label: {
                        MeValueLabel(title: "Звук и баннеры", subtitle: "Настройки iOS для Cordice")
                    }
                } header: {
                    Text("Что в уведомлении")
                } footer: {
                    // Who sees the text on the way to the phone.
                    Text("Чтобы доставить уведомление на телефон, мы передаём его через Google (Android) или Apple (iOS). Если текст включён, они видят имя отправителя и начало сообщения.")
                }
                .meRow()

                if MeChatType.known(s) {
                    Section {
                        Button { confirmReset = true } label: {
                            Text("Сбросить все уведомления").foregroundStyle(Cd.danger)
                        }
                    } footer: {
                        Text("Все чаты и серверы снова звучат по умолчанию, исключения удалятся. Тихие часы останутся.")
                    }
                    .meRow()
                }
            } else if model.failed {
                Section {
                    MeRetryRow(title: "Уведомления") { Task { await model.load(app) } }
                }
                .meRow()
            } else {
                Section { MeLoadingRow() }
                    .meRow()
            }
        }
        .meListStyle()
        .navigationTitle("Уведомления")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await refreshSystem()
            await model.load(app)
            await loadExceptions()
        }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refreshSystem() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: .cordiceSettingsChanged)) { n in
            guard (n.userInfo?["kind"] as? String) == "notify" else { return }
            Task {
                await model.load(app)
                await loadExceptions()
            }
        }
        .confirmationDialog("Сбросить все уведомления?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Сбросить", role: .destructive) { reset() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Личные чаты, группы и каналы снова с уведомлениями и текстом, свои настройки чатов и серверов удалятся.")
        }
    }

    /// «Вкл», «Выкл, 2 исключения».
    private func typeValue(_ t: MeChatType, _ s: Cordice_V1_NotifySettings) -> String {
        let base = MeChatType.isOn(s, t) ? "Вкл" : "Выкл"
        guard let n = exceptions[t], n > 0 else { return base }
        return "\(base), \(n) \(RuFormat.plural(n, "исключение", "исключения", "исключений"))"
    }

    private func loadExceptions() async {
        guard let s = model.settings, MeChatType.known(s) else { return }
        let client = app.connection.client
        guard let all = try? await client.notifyOverrides(scope: "all") else { return }
        var counts: [MeChatType: Int] = [:]
        for o in all {
            if let t = MeChatType(rawValue: o.scope) { counts[t, default: 0] += 1 }
        }
        exceptions = counts
    }

    private func reset() {
        let client = app.connection.client
        Task {
            do {
                model.replace(try await client.resetNotifySettings())
                exceptions = [:]
                app.showToast("Уведомления сброшены")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    @ViewBuilder
    private var systemRow: some View {
        switch systemStatus {
        case .some(.notDetermined):
            Button {
                Task {
                    _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
                    await refreshSystem()
                }
            } label: {
                MeRowLabel(title: "Разрешить уведомления", symbol: "bell.badge.fill", tint: MeTile.red, value: "Не спрошено")
            }
        case .some(.denied):
            Button {
                if let url = URL(string: UIApplication.openNotificationSettingsURLString) { openURL(url) }
            } label: {
                MeRowLabel(title: "Уведомления", symbol: "bell.slash.fill", tint: MeTile.gray, value: "Выключены")
            }
        case .none:
            MeRowLabel(title: "Уведомления", symbol: "bell.badge.fill", tint: MeTile.red, value: "…")
        default:
            MeRowLabel(title: "Уведомления", symbol: "bell.badge.fill", tint: MeTile.red, value: "Разрешены")
        }
    }

    private func refreshSystem() async {
        let s = await UNUserNotificationCenter.current().notificationSettings()
        systemStatus = s.authorizationStatus
    }
}

/// «Личные чаты» / «Группы» / «Каналы» (layer 25): show notifications, show the text, and the chats
/// with a level of their own («Исключения») — tap one to change it, «Добавить исключение» picks a chat.
struct MeChatTypeNotifyPage: View {
    let type: MeChatType
    @Bindable var model: MeNotifyModel

    @Environment(AppModel.self) private var app
    @State private var overrides: [Cordice_V1_NotifyOverride]?
    @State private var pick: Int64?
    @State private var adding = false
    @State private var confirmClear = false

    var body: some View {
        List {
            if let s = model.settings {
                Section {
                    Toggle("Показывать уведомления", isOn: Binding(
                        get: { MeChatType.isOn(model.settings ?? s, type) },
                        set: { v in model.update { $0[keyPath: type.enabled] = v } }
                    ))
                    .tint(Cd.accent)
                    Toggle("Текст сообщения", isOn: Binding(
                        get: { MeChatType.previewOn(model.settings ?? s, type) },
                        set: { v in model.update { $0[keyPath: type.preview] = v } }
                    ))
                    .tint(Cd.accent)
                    .disabled(!MeChatType.isOn(model.settings ?? s, type))
                } footer: {
                    Text("Чаты из «Исключений» звучат по-своему, что бы ни было выбрано здесь.")
                }
                .meRow()
            }

            Section {
                Button { adding = true } label: {
                    Label("Добавить исключение", systemImage: "plus.circle.fill")
                        .foregroundStyle(Cd.accentInk)
                }
                if let overrides {
                    ForEach(overrides, id: \.scopeID) { o in
                        Button { pick = o.scopeID } label: {
                            HStack(spacing: 12) {
                                chatAvatar(o.scopeID)
                                Text(app.chats.chat(o.scopeID)?.title ?? "Чат")
                                    .foregroundStyle(Cd.ink)
                                    .lineLimit(1)
                                Spacer(minLength: 8)
                                Text(word(o))
                                    .foregroundStyle(Cd.inkFaint)
                                    .lineLimit(1)
                            }
                        }
                        .swipeActions {
                            Button("Убрать", role: .destructive) { clear([o.scopeID]) }
                        }
                    }
                } else {
                    MeLoadingRow()
                }
            } header: {
                Text("Исключения")
            } footer: {
                if overrides?.isEmpty == false {
                    Text("Смахните влево, чтобы чат снова звучал как все \(type.title.lowercased()).")
                }
            }
            .meRow()

            if let overrides, !overrides.isEmpty {
                Section {
                    Button { confirmClear = true } label: {
                        Text("Удалить все исключения").foregroundStyle(Cd.danger)
                    }
                }
                .meRow()
            }
        }
        .meListStyle()
        .navigationTitle(type.title)
        .navigationBarTitleDisplayMode(.inline)
        .task { await reload() }
        .confirmationDialog(
            app.chats.chat(pick ?? 0)?.title ?? "Чат",
            isPresented: Binding(get: { pick != nil }, set: { if !$0 { pick = nil } }),
            titleVisibility: .visible,
            presenting: pick
        ) { id in
            ForEach(ConversationNotify.levels, id: \.self) { l in
                Button(ConversationNotify.title(l)) { set(id, l) }
            }
            Button("Без звука до включения") { set(id, nil, mute: ConversationNotify.forever) }
            if overrides?.contains(where: { $0.scopeID == id }) == true {
                Button("Как у всех", role: .destructive) { clear([id]) }
            }
            Button("Отмена", role: .cancel) {}
        }
        .confirmationDialog("Удалить все исключения?", isPresented: $confirmClear, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) { clear(overrides?.map(\.scopeID) ?? []) }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Все \(type.title.lowercased()) будут звучать одинаково — как выбрано выше.")
        }
        .sheet(isPresented: $adding) {
            MeChatPickerSheet(kind: type.kind, exclude: Set(overrides?.map(\.scopeID) ?? [])) { id in
                // Let the sheet go before the level dialog shows.
                Task {
                    try? await Task.sleep(nanoseconds: 500_000_000)
                    pick = id
                }
            }
        }
    }

    @ViewBuilder
    private func chatAvatar(_ id: Int64) -> some View {
        if let c = app.chats.chat(id) {
            Avatar(chat: c, size: 32)
        } else {
            Avatar(initials: "?", tone: AvatarTone(paletteIndex: 7), size: 32)
        }
    }

    private func word(_ o: Cordice_V1_NotifyOverride) -> String {
        if let muted = ConversationNotify.mutedText(o.hasMutedUntilMs ? o.mutedUntilMs : nil) {
            return "Без звука \(muted)"
        }
        return ConversationNotify.title(o.level)
    }

    private func reload() async {
        let client = app.connection.client
        do {
            overrides = try await client.notifyOverrides(scope: type.rawValue)
        } catch {
            if overrides == nil { overrides = [] }
            app.showToast(userMessage(for: error), error: true)
        }
    }

    private func clear(_ ids: [Int64]) {
        let client = app.connection.client
        Task {
            do {
                for id in ids { try await client.clearChatNotify(conversationID: id) }
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
            await reload()
        }
    }

    private func set(_ id: Int64, _ level: Cordice_V1_NotifyLevel?, mute: Int64? = nil) {
        let client = app.connection.client
        let current = overrides?.first(where: { $0.scopeID == id })
        let lvl = level ?? current?.level ?? .all
        Task {
            do {
                try await client.setChatNotify(conversationID: id, level: lvl == .unspecified ? .all : lvl, mutedUntilMs: mute ?? 0)
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
            await reload()
        }
    }
}

/// Picks one chat of a kind (for a notification exception), with search by title.
struct MeChatPickerSheet: View {
    let kind: ChatKind
    var exclude: Set<Int64> = []
    var onPick: (Int64) -> Void

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    var body: some View {
        let q = query.trimmingCharacters(in: .whitespaces)
        let chats = app.chats.chats.filter { $0.kind == kind && !$0.isSaved && !exclude.contains($0.id) }
            .filter { q.isEmpty || $0.title.localizedCaseInsensitiveContains(q) }
        NavigationStack {
            List {
                if chats.isEmpty {
                    Text(q.isEmpty ? "Здесь пока нет чатов" : "Ничего не нашлось")
                        .foregroundStyle(Cd.inkFaint)
                }
                ForEach(chats) { c in
                    Button {
                        dismiss()
                        onPick(c.id)
                    } label: {
                        HStack(spacing: 12) {
                            Avatar(chat: c, size: 36)
                            Text(c.title).foregroundStyle(Cd.ink).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                    }
                }
                .meRow()
            }
            .meListStyle()
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Поиск чатов")
            .navigationTitle("Добавить исключение")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
            }
        }
    }
}

/// «Серверы · Уведомления»: the default for new servers and the servers with their own setting.
struct MeServerNotificationsPage: View {
    @Environment(AppModel.self) private var app
    @State private var model = MeNotifyModel()
    @State private var overrides: [Cordice_V1_NotifyOverride] = []
    @State private var pick: ServerItem?

    var body: some View {
        List {
            if let s = model.settings {
                Section("По умолчанию для новых серверов") {
                    let current: Cordice_V1_NotifyLevel = {
                        let v = (model.settings ?? s).serverDefaultLevel
                        return v == .unspecified ? .mentions : v
                    }()
                    ForEach(MeNotifyModel.levels.indices, id: \.self) { i in
                        let level = MeNotifyModel.levels[i]
                        MeCheckRow(title: level.1, subtitle: level.2, selected: current == level.0) {
                            model.update { $0.serverDefaultLevel = level.0 }
                        }
                    }
                }
                .meRow()

                let own = overrides.compactMap { o -> (ServerItem, Cordice_V1_NotifyOverride)? in
                    app.servers.server(o.scopeID).map { ($0, o) }
                }
                if !own.isEmpty {
                    Section("Свои настройки") {
                        ForEach(own, id: \.0.id) { pair in
                            Button { pick = pair.0 } label: {
                                HStack(spacing: 12) {
                                    Avatar(initials: pair.0.initials, tone: pair.0.tone, size: 32, square: true)
                                    emojiText(pair.0.name, font: .cdBody)
                                        .foregroundStyle(Cd.ink)
                                        .lineLimit(1)
                                    Spacer(minLength: 8)
                                    Text(word(pair.1))
                                        .font(.cdCallout)
                                        .foregroundStyle(Cd.inkFaint)
                                        .lineLimit(1)
                                }
                            }
                        }
                    }
                    .meRow()
                }
            } else {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
                    .meRow()
            }
        }
        .meListStyle()
        .navigationTitle("Серверы")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await model.load(app)
            await reload()
        }
        .confirmationDialog(pick?.name ?? "", isPresented: Binding(get: { pick != nil }, set: { if !$0 { pick = nil } }), titleVisibility: .visible, presenting: pick) { server in
            ForEach(MeNotifyModel.levels.indices, id: \.self) { i in
                let level = MeNotifyModel.levels[i]
                Button(level.1) { set(server, level.0) }
            }
            Button("Отмена", role: .cancel) {}
        }
    }

    private func word(_ o: Cordice_V1_NotifyOverride) -> String {
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        if o.hasMutedUntilMs, o.mutedUntilMs > now {
            return "Без звука до \(RuFormat.time(Date(ms: o.mutedUntilMs)))"
        }
        return MeNotifyModel.levelWord(o.level)
    }

    private func reload() async {
        let client = app.connection.client
        if let list = try? await client.notifyOverrides() {
            overrides = list.filter { $0.scope == "server" }
        }
    }

    private func set(_ server: ServerItem, _ level: Cordice_V1_NotifyLevel) {
        let client = app.connection.client
        Task {
            do {
                try await client.setServerNotify(serverID: server.id, level: level)
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
            await reload()
        }
    }
}

/// «Тихие часы»: schedule, days and who still gets through.
struct MeQuietHoursPage: View {
    @Environment(AppModel.self) private var app
    @State private var model = MeNotifyModel()

    private static let days = ["Пн", "Вт", "Ср", "Чт", "Пт", "Сб", "Вс"]

    var body: some View {
        List {
            if let s = model.settings {
                Section {
                    Toggle("Включить по расписанию", isOn: Binding(
                        get: { (model.settings ?? s).dndEnabled },
                        set: { v in model.update { $0.dndEnabled = v } }
                    ))
                    .tint(Cd.accent)
                    if s.dndEnabled {
                        DatePicker("С", selection: timeBinding(\.dndStartMinute, s), displayedComponents: .hourAndMinute)
                        DatePicker("До", selection: timeBinding(\.dndEndMinute, s), displayedComponents: .hourAndMinute)
                    }
                }
                .meRow()

                if s.dndEnabled {
                    Section("Дни") {
                        daysRow(s)
                    }
                    .meRow()

                    Section("Всё равно беспокоить") {
                        Toggle("Пропускать избранных", isOn: Binding(
                            get: { (model.settings ?? s).dndAllowFavorites },
                            set: { v in model.update { $0.dndAllowFavorites = v } }
                        ))
                        .tint(Cd.accent)
                        Toggle("Пропускать звонки", isOn: Binding(
                            get: { (model.settings ?? s).dndAllowCalls },
                            set: { v in model.update { $0.dndAllowCalls = v } }
                        ))
                        .tint(Cd.accent)
                    }
                    .meRow()
                }
            } else {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
                    .meRow()
            }
        }
        .meListStyle()
        .navigationTitle("Тихие часы")
        .navigationBarTitleDisplayMode(.inline)
        .animation(Cd.Motion.panel, value: model.settings?.dndEnabled)
        .task { await model.load(app) }
    }

    private func daysRow(_ s: Cordice_V1_NotifySettings) -> some View {
        let mask = (model.settings ?? s).dndDays
        return HStack(spacing: 6) {
            ForEach(0..<7, id: \.self) { i in
                let on = mask == 0 || (mask >> Int32(i)) & 1 == 1
                Button {
                    model.update { x in
                        let cur: Int32 = x.dndDays == 0 ? 0b1111111 : x.dndDays
                        x.dndDays = cur ^ (Int32(1) << Int32(i))
                    }
                } label: {
                    Text(Self.days[i])
                        .font(.cdFootnote.weight(.semibold))
                        .foregroundStyle(on ? .white : Cd.inkMuted)
                        .frame(maxWidth: .infinity, minHeight: 36)
                        .background(on ? Cd.accent : Cd.n3, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityLabel(Self.days[i])
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .padding(.vertical, 4)
    }

    private func timeBinding(_ kp: WritableKeyPath<Cordice_V1_NotifySettings, Int32>, _ s: Cordice_V1_NotifySettings) -> Binding<Date> {
        Binding(
            get: {
                let m = Int((model.settings ?? s)[keyPath: kp])
                return Calendar.current.date(bySettingHour: m / 60, minute: m % 60, second: 0, of: Date()) ?? Date()
            },
            set: { date in
                let c = Calendar.current.dateComponents([.hour, .minute], from: date)
                let minutes = Int32((c.hour ?? 0) * 60 + (c.minute ?? 0))
                model.update { $0[keyPath: kp] = minutes }
            }
        )
    }
}
