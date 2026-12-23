import CordiceKit
import SwiftUI

/// «Я» — the settings root, laid out like Telegram's: my card
/// (cover, avatar, name, @nick · status; «Изменить», «QR», «История»), «Статус», «Мой профиль»,
/// the shortcuts (Избранное, Звонки, Устройства, Папки), the sections, help, and «Выйти»; search on top.
/// Avatar and name open «Мой профиль» (how others see me).
struct MeTab: View {
    @Environment(AppModel.self) private var app
    @State private var showQR = false
    @State private var showStatus = false
    @State private var showLogout = false
    @State private var sessionsCount: Int?
    @State private var query = ""
    @FocusState private var searchFocused: Bool

    var body: some View {
        List {
            Section {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                        .foregroundStyle(Cd.inkFaint)
                    TextField("Поиск в настройках", text: $query)
                        .focused($searchFocused)
                        .submitLabel(.search)
                        .autocorrectionDisabled()
                    if !query.isEmpty {
                        Button {
                            query = ""
                            searchFocused = false
                        } label: {
                            Image(systemName: "xmark.circle.fill").foregroundStyle(Cd.inkFaint)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Очистить поиск")
                    }
                }
            }
            .meRow()

            let q = query.trimmingCharacters(in: .whitespaces)
            if !q.isEmpty {
                let found = MeSearchItem.index(app).filter { $0.matches(q) }
                Section {
                    if found.isEmpty {
                        Text("Ничего не нашлось").foregroundStyle(Cd.inkFaint)
                    }
                    ForEach(found) { item in
                        NavigationLink(value: AppRoute.settings(item.page)) {
                            MeValueLabel(title: item.title, subtitle: item.path)
                        }
                    }
                }
                .meRow()
            } else {
                settings
            }
        }
        .meListStyle()
        .scrollDismissesKeyboard(.immediately)
        // No «Я» title: the card starts the screen under the status bar. The title
        // stays for the back button's menu and VoiceOver.
        .navigationTitle("Профиль")
        .toolbar(.hidden, for: .navigationBar)
        .task { await loadValues() }
        .refreshable { await loadValues() }
        .sheet(isPresented: $showQR) {
            if let me = MeIdentity(app) {
                MeQRSheet(me: me)
                    .presentationDetents([.large])
            }
        }
        .sheet(isPresented: $showStatus) {
            MeStatusSheet()
                .presentationDetents([.medium, .large])
        }
        .sheet(isPresented: $showLogout) {
            MeLogoutSheet()
                .presentationDetents([.medium, .large])
        }
    }

    /// The root's sections (hidden while searching).
    @ViewBuilder
    private var settings: some View {
        if let me = MeIdentity(app) {
            Section {
                MeCard(me: me, presence: app.contacts.myPresence, hasStory: !Launch.mvp && app.stories.hasStories(me.id)) { action in
                    switch action {
                    case .profile: app.push(.settings(.profile))
                    case .edit: app.push(.settings(.edit))
                    case .qr: showQR = true
                    case .story: app.storyViewerUser = me.id
                    }
                }
                .listRowInsets(EdgeInsets())
            }
            .meRow()

            Section {
                Button { showStatus = true } label: {
                    MeRowLabel(title: "Статус", symbol: MePresence.symbol(app.contacts.myPresence), tint: MeTile.green, value: statusValue)
                }
                .accessibilityLabel("Статус: \(statusValue)")
                NavigationLink(value: AppRoute.settings(.profile)) {
                    MeRowLabel(title: "Мой профиль", symbol: "person.crop.circle.fill", tint: Cd.accent)
                }
            }
            .meRow()
        }

        Section {
            Button { app.openSaved() } label: {
                MeRowLabel(title: "Избранное", symbol: "bookmark.fill", tint: MeTile.sky)
            }
            // The launch build has no «Звонки» tab to open.
            if !Launch.mvp {
                Button { app.tab = .calls } label: {
                    MeRowLabel(title: "Звонки", symbol: "phone.fill", tint: MeTile.green)
                }
            }
            link(.devices, "Устройства", "laptopcomputer.and.iphone", MeTile.orange, value: sessionsCount.map(String.init))
            // Layer 25: only when the server keeps folders.
            if app.folders.supported {
                link(.folders, "Папки", "folder.fill", MeTile.blue,
                     value: app.folders.folders.isEmpty ? nil : "\(app.folders.folders.count)")
            }
        }
        .meRow()

        Section {
            link(.privacy, "Приватность и защита", "lock.fill", MeTile.gray)
            link(.notifications, "Уведомления", "bell.badge.fill", MeTile.red)
            link(.data, "Память и загрузки", "internaldrive.fill", MeTile.lime)
            link(.appearance, "Внешний вид", "paintbrush.fill", MeTile.pink, value: MeFormat.themeName(app))
            link(.energy, "Экономия энергии", "battery.75percent", MeTile.amber, value: EnergySaver.shared.saving ? "Вкл" : "Выкл")
            // The launch build has no stickers and GIF.
            if !Launch.mvp {
                link(.stickers, "Стикеры, эмодзи и GIF", "face.smiling.inverse", MeTile.orange)
            }
            // Layer 25: shown once a second translation of the app is complete.
            if MeLanguage.offered {
                link(.language, "Язык", "globe", MeTile.violet, value: MeLanguage.name(MeLanguage.current))
            }
        }
        .meRow()

        Section {
            Button { ProblemReportCenter.shared.open() } label: {
                MeRowLabel(title: "Сообщить о проблеме", symbol: "exclamationmark.bubble.fill", tint: MeTile.orange)
            }
            link(.help, "Вопросы и ответы", "questionmark.circle.fill", MeTile.teal)
            link(.legal, "Правовая информация", "doc.text.fill", MeTile.gray)
            link(.about, "О Cordice", "info.circle.fill", MeTile.blue, value: DeviceDescription.appVersion)
        }
        .meRow()

        // The danger section at the bottom: red text, no tile.
        Section {
            Button { showLogout = true } label: {
                Text("Выйти").foregroundStyle(Cd.danger)
            }
        }
        .meRow()
    }

    /// «В сети», «Не беспокоить · 🌴 В отпуске».
    private var statusValue: String {
        let presence = MePresence.title(app.contacts.myPresence)
        guard let line = customStatusLine(ContactsStore.live(app.contacts.myCustom)), !line.isEmpty else { return presence }
        return "\(presence) · \(line)"
    }

    private func link(_ page: SettingsPage, _ title: String, _ symbol: String, _ tint: Color, value: String? = nil) -> some View {
        NavigationLink(value: AppRoute.settings(page)) {
            MeRowLabel(title: title, symbol: symbol, tint: tint, value: value)
        }
    }

    private func loadValues() async {
        if let list = try? await app.connection.client.sessions() { sessionsCount = list.count }
    }
}

/// «Статус» (one row in «Я» instead of four tiles): В сети · Отошёл · Не беспокоить · Невидимка,
/// then my own status (emoji + text). Applies at once; a refused change comes back with a toast.
struct MeStatusSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var custom = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(MePresence.options, id: \.self) { s in
                        Button {
                            app.contacts.setPresence(s) { _ in
                                app.showToast("Не удалось сохранить", error: true)
                            }
                        } label: {
                            HStack(spacing: 12) {
                                Image(systemName: MePresence.symbol(s))
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(MePresence.color(s))
                                    .frame(width: 24)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(MePresence.title(s)).foregroundStyle(Cd.ink)
                                    Text(Self.hint(s)).font(.cdFootnote).foregroundStyle(Cd.inkFaint)
                                }
                                Spacer(minLength: 8)
                                if app.contacts.myPresence == s {
                                    Image(systemName: "checkmark")
                                        .font(.system(size: 15, weight: .semibold))
                                        .foregroundStyle(Cd.accentInk)
                                }
                            }
                            .contentShape(Rectangle())
                        }
                        .accessibilityAddTraits(app.contacts.myPresence == s ? .isSelected : [])
                    }
                }
                .meRow()

                Section {
                    Button { custom = true } label: {
                        MeValueLabel(title: "Свой статус", value: customStatusLine(ContactsStore.live(app.contacts.myCustom)) ?? "Нет")
                    }
                } footer: {
                    Text("Эмодзи и пара слов рядом с именем — видно всем, кто откроет профиль.")
                }
                .meRow()
            }
            .meListStyle()
            .navigationTitle("Статус")
            .navigationBarTitleDisplayMode(.inline)
            .sensoryFeedback(.selection, trigger: app.contacts.myPresence)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
            .sheet(isPresented: $custom) {
                MeCustomStatusSheet()
                    .presentationDetents([.large])
            }
        }
    }

    private static func hint(_ s: Cordice_V1_PresenceStatus) -> String {
        switch s {
        case .idle: return "Видно, что вы отошли"
        case .dnd: return "Видно, что вы заняты"
        case .invisible: return "Для всех вы не в сети"
        default: return "Видно, когда вы здесь"
        }
    }
}

/// The card at the top of «Я»: cover, the avatar (a perfect circle in a ring of the card colour,
/// over the cover's edge), name, @nick · status, and «Изменить» · «QR» · «История».
private struct MeCard: View {
    enum Action {
        case profile
        case edit
        case qr
        case story
    }

    var me: MeIdentity
    var presence: Cordice_V1_PresenceStatus
    var hasStory: Bool
    var onAction: (Action) -> Void

    var body: some View {
        VStack(spacing: 0) {
            MeCover(url: me.coverURL, tone: me.tone, height: 96)
            Button { onAction(.profile) } label: {
                Avatar(initials: me.initials, tone: me.tone, size: 96, url: me.avatarURL,
                       presence: presence == .invisible ? nil : presence)
                    .padding(5)
                    .background(Cd.n2, in: Circle())
                    .fixedSize()
            }
            .buttonStyle(.plain)
            .padding(.top, -54)
            .accessibilityLabel("Мой профиль")
            Button { onAction(.profile) } label: {
                VStack(spacing: 2) {
                    emojiText(me.name, font: .cdTitle)
                        .foregroundStyle(Cd.ink)
                        .multilineTextAlignment(.center)
                    Text("@\(me.username) · \(MePresence.word(presence))")
                        .font(.onest(13, .medium, relativeTo: .footnote))
                        .foregroundStyle(Cd.inkFaint)
                }
                .padding(.horizontal, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .padding(.top, 8)
            HStack(spacing: 6) {
                small("pencil", "Изменить") { onAction(.edit) }
                small("qrcode", "QR") { onAction(.qr) }
                if hasStory { small("camera.aperture", "История") { onAction(.story) } }
            }
            .padding(.top, 12)
            .padding(.bottom, 16)
        }
        .frame(maxWidth: .infinity)
    }

    private func small(_ symbol: String, _ title: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol)
                .font(.onest(13.5, .semibold, relativeTo: .footnote))
                .foregroundStyle(Cd.ink)
                .padding(.horizontal, 12)
                .frame(height: 34)
                .background(Cd.n4, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
    }
}

/// «Уже уходите?»: «Очистить кэш» first (how much it frees), then «Выйти» with a confirmation.
/// The board also offers a second account, a passcode and a new number — none exist yet.
struct MeLogoutSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var cache: Int64?
    @State private var confirm = false
    @State private var signingOut = false

    var body: some View {
        VStack(spacing: 0) {
            Mascot(name: "dizzy", size: 120)
                .padding(.top, 20)
            Text("Уже уходите?")
                .font(.cdTitle)
                .foregroundStyle(Cd.ink)
            Text("Может, подойдёт одно из этого:")
                .font(.cdSubhead)
                .foregroundStyle(Cd.inkFaint)
                .padding(.top, 4)
                .padding(.bottom, 14)
            Button {
                dismiss()
                app.push(.settings(.data))
            } label: {
                HStack(spacing: 12) {
                    MeIconTile(symbol: "internaldrive.fill", color: MeTile.lime)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Очистить кэш").font(.cdBody).foregroundStyle(Cd.ink)
                        Text(cache.flatMap { $0 > 0 ? "Освободит \(MeFormat.bytes($0))" : nil } ?? "Освободит место на телефоне")
                            .font(.cdFootnote)
                            .foregroundStyle(Cd.inkFaint)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.system(size: 13, weight: .semibold))
                        .foregroundStyle(Cd.ink4)
                }
                .padding(14)
                .background(Cd.n3, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Spacer(minLength: 14)
            SecondaryButton(title: signingOut ? "Выходим…" : "Выйти", role: .destructive) { confirm = true }
                .disabled(signingOut)
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity)
        .task {
            let media = MediaCache.shared.diskUsage()
            cache = media + Int64(URLCache.shared.currentDiskUsage)
        }
        .alert("Выйти из аккаунта?", isPresented: $confirm) {
            Button("Выйти", role: .destructive) {
                signingOut = true
                Task {
                    await app.signOut()
                    signingOut = false
                }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("На этом телефоне удалятся чаты из кэша. Войти снова — по номеру и коду.")
        }
    }
}

/// «Мой QR-код»: the profile link (`CordiceLinks`, crdc.xyz/nick) on a white card; «Сканировать» (a sign-in code) · «Ссылка».
struct MeQRSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    var me: MeIdentity
    @State private var scanning = false

    private var link: String { MeFormat.profileLink(me.username) }

    private var firstName: String {
        me.name.split(separator: " ").first.map(String.init) ?? "@\(me.username)"
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 20) {
                Spacer(minLength: 0)
                VStack(spacing: 10) {
                    Avatar(initials: me.initials, tone: me.tone, size: 60, url: me.avatarURL)
                    Text("@\(me.username)")
                        .font(.onest(19, .bold, relativeTo: .title3))
                        .foregroundStyle(Color(hex: 0x5952D2))
                    QRCodeView(text: link)
                        .frame(width: 240, height: 240)
                    Text("Наведите камеру — откроется профиль \(firstName) в Cordice")
                        .font(.cdFootnote)
                        .foregroundStyle(Color(hex: 0x55546E))
                        .multilineTextAlignment(.center)
                }
                .padding(20)
                .background(.white, in: RoundedRectangle(cornerRadius: 26, style: .continuous))
                .padding(.horizontal, 28)

                GlassEffectContainer(spacing: 10) {
                    HStack(spacing: 10) {
                        // «Сканировать»: a sign-in code from a computer (cordice://login?token=…).
                        Button {
                            scanning = true
                        } label: {
                            Label("Сканировать", systemImage: "qrcode.viewfinder")
                                .font(.cdHeadline)
                                .frame(maxWidth: .infinity, minHeight: 50)
                        }
                        .buttonStyle(.glass)
                        ShareLink(item: URL(string: link) ?? URL(string: "https://cordice.org")!,
                                  message: Text("Я в Cordice")) {
                            Label("Ссылка", systemImage: "link")
                                .font(.cdHeadline)
                                .frame(maxWidth: .infinity, minHeight: 50)
                        }
                        .buttonStyle(.glassProminent)
                        .tint(Cd.accent)
                    }
                }
                .padding(.horizontal, 28)
                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Cd.accentSoft.ignoresSafeArea())
            .navigationTitle("Мой QR-код")
            .navigationBarTitleDisplayMode(.inline)
            .fullScreenCover(isPresented: $scanning) {
                MeLoginScannerView(
                    onLink: { url in
                        dismiss()
                        Task {
                            try? await Task.sleep(nanoseconds: 600_000_000)
                            app.handle(url: url)
                        }
                    },
                    onLogin: { dismiss() }
                )
            }
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    Button { dismiss() } label: { Image(systemName: "xmark") }
                        .accessibilityLabel("Закрыть")
                }
            }
        }
    }
}

/// «Свой статус»: emoji + text (≤ 60 — the server's limit), when to clear
/// (30 мин · 1 час · 4 часа · До утра · Сегодня · Не очищать). Saved with `account.setCustomStatus`;
/// «Убрать статус» sends both empty (the server clears it).
struct MeCustomStatusSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var emoji = "💬"
    @State private var text = ""
    @State private var clear = 3
    @State private var busy = false
    @FocusState private var focused: Bool

    @State private var picker = false

    private static let clears = ["30 мин", "1 час", "4 часа", "До утра", "Сегодня", "Не очищать"]
    private static let maxLength = 60

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 10) {
                        // Tap the emoji to pick any from the full pack.
                        Button {
                            focused = false
                            withAnimation(Cd.Motion.panel) { picker.toggle() }
                        } label: {
                            EmojiImage(emoji, size: 24)
                                .frame(width: 34, height: 34)
                                .background(picker ? Cd.accentSoft : Color.clear, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Эмодзи")
                        TextField("Чем заняты?", text: $text)
                            .focused($focused)
                            .submitLabel(.done)
                            .onChange(of: text) { _, v in if v.count > Self.maxLength { text = String(v.prefix(Self.maxLength)) } }
                        Text("\(text.count)/\(Self.maxLength)")
                            .font(.cdCaption)
                            .foregroundStyle(Cd.inkFaint)
                            .monospacedDigit()
                    }
                }
                .meRow()

                if picker {
                    Section {
                        EmojiPicker(onPick: { e in
                            emoji = e
                            withAnimation(Cd.Motion.panel) { picker = false }
                        }, selected: [emoji])
                        .frame(height: 340)
                        .listRowInsets(EdgeInsets())
                    }
                    .meRow()
                }

                Section {
                    Picker("Очистить через", selection: $clear) {
                        ForEach(Self.clears.indices, id: \.self) { i in
                            Text(Self.clears[i]).tag(i)
                        }
                    }
                    .pickerStyle(.menu)
                }
                .meRow()

                if ContactsStore.live(app.contacts.myCustom) != nil {
                    Section {
                        Button("Убрать статус", role: .destructive) { save(remove: true) }
                            .foregroundStyle(Cd.danger)
                    }
                    .meRow()
                }
            }
            .meListStyle()
            .navigationTitle("Свой статус")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if busy {
                        ProgressView()
                    } else {
                        Button("Сохранить") { save(remove: false) }
                            .disabled(text.trimmingCharacters(in: .whitespaces).isEmpty)
                    }
                }
            }
            .onAppear {
                if let c = ContactsStore.live(app.contacts.myCustom) {
                    if c.hasEmoji, !c.emoji.isEmpty { emoji = c.emoji }
                    if c.hasText { text = String(c.text.prefix(Self.maxLength)) }
                    // A status without an expiry was set «Не очищать».
                    if !c.hasExpiresAtMs || c.expiresAtMs <= 0 { clear = 5 }
                }
            }
        }
    }

    private var expiresAtMs: Int64? {
        let now = Date()
        let cal = Calendar.current
        let date: Date?
        switch clear {
        case 0: date = now.addingTimeInterval(30 * 60)
        case 1: date = now.addingTimeInterval(60 * 60)
        case 2: date = now.addingTimeInterval(4 * 60 * 60)
        case 3:
            // «До утра»: 8:00 — today's if it is still night, else tomorrow's.
            let today8 = cal.date(bySettingHour: 8, minute: 0, second: 0, of: now) ?? now
            if today8 > now {
                date = today8
            } else {
                let tomorrow = cal.date(byAdding: .day, value: 1, to: now) ?? now
                date = cal.date(bySettingHour: 8, minute: 0, second: 0, of: tomorrow)
            }
        case 4: date = cal.date(bySettingHour: 23, minute: 59, second: 0, of: now)
        default: date = nil
        }
        return date.map { Int64($0.timeIntervalSince1970 * 1000) }
    }

    private func save(remove: Bool) {
        busy = true
        let until = expiresAtMs
        Task {
            do {
                if remove {
                    try await app.contacts.setCustom(emoji: nil, text: nil)
                } else {
                    try await app.contacts.setCustom(emoji: emoji, text: text.trimmingCharacters(in: .whitespaces), expiresAtMs: until)
                }
                dismiss()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
            busy = false
        }
    }
}
