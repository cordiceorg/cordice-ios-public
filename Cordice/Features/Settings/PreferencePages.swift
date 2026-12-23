import AVFoundation
import Contacts
import CordiceKit
import Photos
import SwiftUI
import UIKit
import UserNotifications

// «Внешний вид», «Данные и память», «О приложении», «Разрешения», «Помощь»
// (Android `ui/settings/Settings.kt`).

// MARK: - Appearance

struct MeAppearancePage: View {
    private enum ThemeChoice: CaseIterable {
        case system, light, dark, amoled

        var title: String {
            switch self {
            case .system: return "Системная"
            case .light: return "Светлая"
            case .dark: return "Тёмная"
            case .amoled: return "AMOLED"
            }
        }
    }

    /// The launch build: system (the default), light and dark — nothing else to tune.
    private static var themeChoices: [ThemeChoice] { Launch.mvp ? [.system, .light, .dark] : ThemeChoice.allCases }

    @Environment(AppModel.self) private var app
    @State private var textScale = Double(Appearance.textScale)
    @State private var bubble = Double(Appearance.bubbleRadius)

    var body: some View {
        List {
            Section {
                preview
                    .listRowInsets(EdgeInsets())
            }
            .listRowBackground(Color.clear)

            Section("Тема") {
                HStack(spacing: 8) {
                    ForEach(Self.themeChoices, id: \.self) { t in
                        themeTile(t)
                    }
                }
                .padding(.vertical, 6)
            }
            .meRow()

            if !Launch.mvp {
                Section("Акцент") {
                    HStack {
                        ForEach(Appearance.accents, id: \.self) { a in
                            accentDot(a)
                            if a != Appearance.accents.last { Spacer(minLength: 0) }
                        }
                    }
                    .padding(.vertical, 6)
                }
                .meRow()
            }

            Section("Текст") {
                VStack(alignment: .leading, spacing: 6) {
                    LabeledContent("Размер текста") {
                        Text("\(Int((16 * textScale).rounded()))").monospacedDigit().foregroundStyle(Cd.inkFaint)
                    }
                    HStack(spacing: 8) {
                        Text("A").font(.system(size: 12)).foregroundStyle(Cd.inkFaint)
                        Slider(value: $textScale, in: 0.85...1.3, step: 0.05, onEditingChanged: { editing in
                            if !editing { commitText() }
                        })
                        .tint(Cd.accent)
                        .accessibilityLabel("Размер текста")
                        Text("A").font(.system(size: 20)).foregroundStyle(Cd.inkFaint)
                    }
                }
                if !Launch.mvp {
                    VStack(alignment: .leading, spacing: 6) {
                        LabeledContent("Скругление пузырей") {
                            Text("\(Int(bubble))").monospacedDigit().foregroundStyle(Cd.inkFaint)
                        }
                        Slider(value: $bubble, in: 6...24, step: 2, onEditingChanged: { editing in
                            if !editing { commitBubble() }
                        })
                        .tint(Cd.accent)
                        .accessibilityLabel("Скругление пузырей")
                    }
                }
            }
            .meRow()

            Section {
                ForEach(DockStyle.allCases) { style in
                    dockStyleRow(style)
                }
                .sensoryFeedback(.selection, trigger: app.dockStyle)
            } header: {
                Text("Нижняя панель")
            } footer: {
                Text("Капсула — своя плавающая панель из иконок. Системная — стандартная панель iOS с подписями.")
            }
            .meRow()

            if !Launch.mvp {
                Section {
                    Picker("Иконки", selection: Binding(
                        get: { Appearance.iconStyle },
                        set: { Appearance.iconStyle = $0; app.appearanceRevision += 1 }
                    )) {
                        ForEach(IconStyle.allCases) { style in
                            Text(style.title).tag(style)
                        }
                    }
                    .pickerStyle(.segmented)
                } header: {
                    Text("Иконки")
                } footer: {
                    Text("Контурные — выбранное залито; залитые — все значки плотные.")
                }
                .meRow()
            }

            Section {
                NavigationLink(value: AppRoute.settings(.dock)) {
                    LabeledContent("Порядок вкладок") {
                        Text(app.dockOrder.map(\.title).joined(separator: " · "))
                            .foregroundStyle(Cd.inkFaint)
                            .lineLimit(1)
                    }
                }
                Picker("Вкладка профиля", selection: Binding(
                    get: { app.profileTabMode == .avatarLabel ? .avatar : app.profileTabMode },
                    set: { app.profileTabMode = $0 }
                )) {
                    ForEach(ProfileTabMode.choices) { mode in
                        Text(mode.title).tag(mode)
                    }
                }
                .pickerStyle(.menu)
            } header: {
                Text("Навигация")
            } footer: {
                Text("В каком порядке вкладки внизу экрана и как выглядит «Я».")
            }
            .meRow()
        }
        .meListStyle()
        .navigationTitle("Внешний вид")
        .navigationBarTitleDisplayMode(.inline)
    }

    private var preview: some View {
        let r = CGFloat(bubble)
        let font = Font.custom("Onest-Regular", size: 15 * textScale, relativeTo: .body)
        return VStack(alignment: .leading, spacing: 6) {
            Text("Как вам новый вид?")
                .font(font)
                .foregroundStyle(Cd.ink)
                .padding(.horizontal, 12)
                .padding(.vertical, 8)
                .background(Cd.bubbleIn, in: UnevenRoundedRectangle(topLeadingRadius: r, bottomLeadingRadius: 6, bottomTrailingRadius: r, topTrailingRadius: r, style: .continuous))
            HStack {
                Spacer()
                Text("Идеально 🔥")
                    .font(font)
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .background(Cd.bubbleOut, in: UnevenRoundedRectangle(topLeadingRadius: r, bottomLeadingRadius: r, bottomTrailingRadius: 6, topTrailingRadius: r, style: .continuous))
            }
        }
        .padding(14)
        .background(
            LinearGradient(colors: [Cd.accent.opacity(0.35), Cd.n3], startPoint: .topLeading, endPoint: .bottomTrailing),
            in: RoundedRectangle(cornerRadius: 18, style: .continuous)
        )
        .animation(Cd.Motion.base, value: bubble)
        .accessibilityHidden(true)
    }

    /// «Капсула» / «Системная»: the name, what it is, a tick on the chosen one (applies at once).
    private func dockStyleRow(_ style: DockStyle) -> some View {
        let on = app.dockStyle == style
        return Button {
            app.dockStyle = style
        } label: {
            HStack(spacing: 12) {
                PhIcon(style == .capsule ? "squares-four" : "house", size: 22)
                    .foregroundStyle(on ? Cd.accentInk : Cd.inkMuted)
                    .frame(width: 26)
                VStack(alignment: .leading, spacing: 1) {
                    Text(style.title)
                        .font(.cdBody.weight(.medium))
                        .foregroundStyle(Cd.ink)
                    Text(style.subtitle)
                        .font(.cdFootnote)
                        .foregroundStyle(Cd.inkFaint)
                }
                Spacer(minLength: 8)
                if on {
                    Image(systemName: "checkmark")
                        .font(.system(size: 15, weight: .bold))
                        .foregroundStyle(Cd.accentInk)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private var currentTheme: ThemeChoice {
        switch app.appearance {
        case .system: return .system
        case .light: return .light
        case .dark: return Appearance.amoled ? .amoled : .dark
        }
    }

    private func themeTile(_ t: ThemeChoice) -> some View {
        let on = currentTheme == t
        return Button {
            switch t {
            case .system: app.appearance = .system; Appearance.amoled = false
            case .light: app.appearance = .light; Appearance.amoled = false
            case .dark: app.appearance = .dark; Appearance.amoled = false
            case .amoled: app.appearance = .dark; Appearance.amoled = true
            }
            app.appearanceRevision += 1
        } label: {
            VStack(spacing: 6) {
                ZStack(alignment: .bottom) {
                    swatch(t)
                    HStack {
                        Capsule().fill(t == .light ? Color(hex: 0xD6D3D0) : Color(hex: 0x4F4D4A)).frame(width: 26, height: 6)
                        Spacer()
                        Capsule().fill(Cd.accent).frame(width: 20, height: 6)
                    }
                    .padding(8)
                }
                .frame(height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 12, style: .continuous)
                        .stroke(on ? Cd.accent : Cd.line2, lineWidth: on ? 2 : 1)
                )
                Text(t.title)
                    .font(.cdCaption)
                    .foregroundStyle(on ? Cd.ink : Cd.inkMuted)
                    .lineLimit(1)
                    .minimumScaleFactor(0.8)
            }
            .frame(maxWidth: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(t.title)
        .accessibilityAddTraits(on ? .isSelected : [])
        .sensoryFeedback(.selection, trigger: on)
    }

    @ViewBuilder
    private func swatch(_ t: ThemeChoice) -> some View {
        switch t {
        case .system:
            LinearGradient(stops: [
                .init(color: Color(hex: 0xF4F3F2), location: 0.5),
                .init(color: Color(hex: 0x191817), location: 0.5),
            ], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .light: Color(hex: 0xF4F3F2)
        case .dark: Color(hex: 0x191817)
        case .amoled: Color.black
        }
    }

    private func accentDot(_ a: UInt32) -> some View {
        let on = Appearance.accent == a
        let color = a == 0 ? Color(hex: 0x6462DC) : Color(hex: a)
        return Button {
            Appearance.accent = a
            app.appearanceRevision += 1
        } label: {
            Circle()
                .fill(color)
                .frame(width: on ? 26 : 34, height: on ? 26 : 34)
                .frame(width: 34, height: 34)
                .overlay(Circle().stroke(on ? Cd.ink : .clear, lineWidth: 2))
        }
        .buttonStyle(.plain)
        .accessibilityLabel(a == 0 ? "Акцент по умолчанию" : "Акцент")
        .accessibilityAddTraits(on ? .isSelected : [])
    }

    private func commitText() {
        let value = CGFloat((textScale * 20).rounded() / 20)
        guard value != Appearance.textScale else { return }
        Appearance.textScale = value
        app.appearanceRevision += 1
    }

    private func commitBubble() {
        let value = CGFloat(bubble)
        guard value != Appearance.bubbleRadius else { return }
        Appearance.bubbleRadius = value
        app.appearanceRevision += 1
    }
}

// MARK: - Data and storage

private struct MeStorageBucket: Identifiable {
    var title: String
    var color: Color
    var bytes: Int64
    var id: String { title }
}

/// Where the phone's space goes, by kind (board «MF-Settings-2 · Данные и память»).
struct MeDataPage: View {
    @Environment(AppModel.self) private var app
    @State private var buckets: [MeStorageBucket]?
    @State private var grow: CGFloat = 0
    @State private var confirm = false

    private var total: Int64 { buckets?.reduce(0) { $0 + $1.bytes } ?? 0 }

    var body: some View {
        @Bindable var downloads = MediaAutoDownload.shared
        List {
            Section {
                ZStack {
                    Circle().stroke(Cd.n3, lineWidth: 20)
                    ForEach(arcs()) { arc in
                        Circle()
                            .trim(from: arc.from * grow, to: max(arc.from * grow, arc.to * grow - 0.006))
                            .stroke(arc.color, style: StrokeStyle(lineWidth: 20, lineCap: .butt))
                            .rotationEffect(.degrees(-90))
                    }
                    VStack(spacing: 2) {
                        Text(buckets == nil ? "…" : MeFormat.bytes(total))
                            .font(.cdTitle)
                            .foregroundStyle(Cd.ink)
                            .contentTransition(.numericText())
                        Text("Cordice на телефоне")
                            .font(.cdCaption)
                            .foregroundStyle(Cd.inkFaint)
                    }
                }
                .frame(width: 196, height: 196)
                .padding(10)
                .frame(maxWidth: .infinity)
            }
            .listRowBackground(Color.clear)

            if let buckets {
                Section {
                    ForEach(buckets) { b in
                        VStack(alignment: .leading, spacing: 7) {
                            HStack(spacing: 8) {
                                RoundedRectangle(cornerRadius: 2).fill(b.color).frame(width: 9, height: 9)
                                Text(b.title).foregroundStyle(Cd.ink)
                                Spacer()
                                Text(MeFormat.bytes(b.bytes)).font(.cdCallout).foregroundStyle(Cd.inkMuted)
                            }
                            GeometryReader { geo in
                                ZStack(alignment: .leading) {
                                    Capsule().fill(Cd.n4)
                                    Capsule().fill(b.color)
                                        .frame(width: geo.size.width * share(b) * grow)
                                }
                            }
                            .frame(height: 4)
                        }
                        .padding(.vertical, 4)
                        .accessibilityElement(children: .combine)
                    }
                }
                .meRow()
            }

            Section {
                Button(role: .destructive) { confirm = true } label: {
                    Text(total > 0 ? "Очистить кэш · \(MeFormat.bytes(total))" : "Очистить кэш")
                        .foregroundStyle(total > 0 ? Cd.danger : Cd.inkFaint)
                }
                .disabled(total == 0)
            } footer: {
                Text("Медиа удалятся с телефона, но останутся в облаке — их можно скачать снова.")
            }
            .meRow()

            Section {
                ForEach(MediaAutoDownload.keepChoices, id: \.0) { choice in
                    MeCheckRow(title: choice.1, selected: downloads.keepDays == choice.0) {
                        downloads.keepDays = choice.0
                        downloads.trimIfNeeded()
                        Task {
                            try? await Task.sleep(nanoseconds: 400_000_000)
                            await load()
                        }
                    }
                }
            } header: {
                Text("Хранить скачанное")
            } footer: {
                Text("Фото, видео и файлы, скачанные раньше, удалятся с телефона, когда откроете Cordice. В облаке они останутся.")
            }
            .meRow()

            Section {
                Toggle("Через мобильную сеть", isOn: $downloads.photosCellular)
                    .tint(Cd.accent)
                Toggle("Через Wi-Fi", isOn: $downloads.photosWifi)
                    .tint(Cd.accent)
                if !downloads.isDefault {
                    Button("Сбросить настройки автозагрузки") { downloads.reset() }
                        .foregroundStyle(Cd.accentInk)
                }
            } header: {
                Text("Загружать фото сами")
            } footer: {
                Text("Если выключено, фото в чатах показываются с отметкой загрузки и скачиваются, когда вы их открываете. Видео, файлы и голосовые и так скачиваются только по нажатию.")
            }
            .meRow()

            Section {
                NavigationLink(value: AppRoute.settings(.player)) {
                    MeValueLabel(title: "Голосовые и кружки", subtitle: "Подряд, поднести к уху, скорость, мини-кружок")
                }
            } header: {
                Text("Воспроизведение")
            }
            .meRow()

            Section {
                NavigationLink {
                    ProxyPage()
                } label: {
                    MeValueLabel(title: "Прокси", value: AppSettings.proxy.map { $0.kind == .socks ? "SOCKS5" : "HTTP" } ?? "Выключен")
                }
            } header: {
                Text("Соединение")
            } footer: {
                Text("Если Cordice заблокирован или не открывается — подключение через свой прокси.")
            }
            .meRow()
        }
        .meListStyle()
        .navigationTitle("Память и загрузки")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .confirmationDialog("Очистить кэш?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Очистить", role: .destructive) { clear() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Фото, видео и файлы из чатов скачаются снова, когда понадобятся.")
        }
    }

    private func share(_ b: MeStorageBucket) -> CGFloat {
        total > 0 ? CGFloat(b.bytes) / CGFloat(total) : 0
    }

    private struct Arc: Identifiable {
        var id: String
        var from: CGFloat
        var to: CGFloat
        var color: Color
    }

    /// The ring's segments, one per non-empty bucket.
    private func arcs() -> [Arc] {
        guard let buckets, total > 0 else { return [] }
        var start: CGFloat = 0
        var out: [Arc] = []
        for b in buckets where b.bytes > 0 {
            let end = start + CGFloat(b.bytes) / CGFloat(total)
            out.append(Arc(id: b.title, from: start, to: end, color: b.color))
            start = end
        }
        return out
    }

    private func load() async {
        let other = Int64(URLCache.shared.currentDiskUsage)
        let media = MediaCache.shared.diskUsage()
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("media", isDirectory: true)
        let sizes = await Task.detached(priority: .utility) { MeStorageScan.scan(dir) }.value
        // Whatever the scan missed (files written meanwhile) counts as «Файлы».
        let scanned = sizes.video + sizes.photo + sizes.voice + sizes.music + sizes.files
        let files = sizes.files + max(0, media - scanned)
        grow = 0
        buckets = [
            // Board order: Видео, Фото, Музыка, Файлы, Голосовые, Прочее.
            MeStorageBucket(title: "Видео", color: Color(hex: 0x2F80ED), bytes: sizes.video),
            MeStorageBucket(title: "Фото", color: Color(hex: 0x2FA85F), bytes: sizes.photo),
            MeStorageBucket(title: "Музыка", color: Color(hex: 0x7B61E8), bytes: sizes.music),
            MeStorageBucket(title: "Файлы", color: Color(hex: 0xF08A24), bytes: files),
            MeStorageBucket(title: "Голосовые", color: Color(hex: 0xD8569A), bytes: sizes.voice),
            MeStorageBucket(title: "Прочее", color: Color(hex: 0x8A8784), bytes: other),
        ]
        withAnimation(.easeOut(duration: 0.7)) { grow = 1 }
    }

    private func clear() {
        MediaCache.shared.clear()
        URLCache.shared.removeAllCachedResponses()
        app.showToast("Кэш очищен")
        Task { await load() }
    }
}

private enum MeStorageScan {
    struct Sizes: Sendable {
        var video: Int64 = 0
        var photo: Int64 = 0
        var voice: Int64 = 0
        var music: Int64 = 0
        var files: Int64 = 0
    }

    static func scan(_ dir: URL) -> Sizes {
        var s = Sizes()
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey]
        guard let e = FileManager.default.enumerator(at: dir, includingPropertiesForKeys: keys) else { return s }
        for case let url as URL in e {
            guard let v = try? url.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            let size = Int64(v.fileSize ?? 0)
            switch url.pathExtension.lowercased() {
            case "mp4", "mov", "m4v", "webm", "mkv", "3gp": s.video += size
            case "jpg", "jpeg", "png", "heic", "gif", "webp": s.photo += size
            case "ogg", "opus": s.voice += size
            case "mp3", "m4a", "aac", "flac", "wav": s.music += size
            default: s.files += size
            }
        }
        return s
    }
}

// MARK: - About

struct MeAboutPage: View {
    var body: some View {
        List {
            Section {
                VStack(spacing: 6) {
                    Mascot(name: "happy", size: 96)
                    Text("Cordice")
                        .font(.cdDisplay)
                        .foregroundStyle(Cd.ink)
                    Text("Версия \(DeviceDescription.appVersion) · iOS")
                        .font(.cdFootnote)
                        .foregroundStyle(Cd.inkFaint)
                        .textSelection(.enabled)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 8)
            }
            .listRowBackground(Color.clear)

            Section {
                Link(destination: URL(string: "https://cordice.org")!) {
                    LabeledContent("Сайт") { Text("cordice.org").foregroundStyle(Cd.inkFaint) }
                        .foregroundStyle(Cd.ink)
                }
                Link(destination: URL(string: "https://app.cordice.org")!) {
                    LabeledContent("Веб-версия") { Text("app.cordice.org").foregroundStyle(Cd.inkFaint) }
                        .foregroundStyle(Cd.ink)
                }
                NavigationLink(value: AppRoute.settings(.legal)) {
                    Text("Правовая информация")
                        .foregroundStyle(Cd.ink)
                }
            } footer: {
                Text("Сделано в Ташкенте · Vincendo")
                    .frame(maxWidth: .infinity)
                    .padding(.top, 12)
            }
            .meRow()
        }
        .meListStyle()
        .navigationTitle("О Cordice")
        .navigationBarTitleDisplayMode(.inline)
    }
}

// MARK: - Permissions

private enum MePermState {
    case granted
    case partial
    case denied
    case notAsked

    var text: String {
        switch self {
        case .granted: return "Разрешено"
        case .partial: return "Частично"
        case .denied: return "Запрещено"
        case .notAsked: return "Разрешить"
        }
    }

    var color: Color {
        switch self {
        case .granted: return Cd.success
        case .partial, .notAsked: return Cd.warn
        case .denied: return Cd.danger
        }
    }
}

private enum MePermKind: CaseIterable {
    case notifications, microphone, camera, photos, contacts

    var title: String {
        switch self {
        case .notifications: return "Уведомления"
        case .microphone: return "Микрофон"
        case .camera: return "Камера"
        case .photos: return "Фото"
        case .contacts: return "Контакты"
        }
    }

    var subtitle: String {
        switch self {
        case .notifications: return "Сообщения, звонки, @"
        case .microphone: return "Звонки и голосовые"
        case .camera: return "Видеозвонки, сторис и вход по QR"
        case .photos: return "Сохранять фото и видео из чатов"
        case .contacts: return "Найти друзей"
        }
    }

    var symbol: String {
        switch self {
        case .notifications: return "bell.badge.fill"
        case .microphone: return "mic.fill"
        case .camera: return "camera.fill"
        case .photos: return "photo.fill"
        case .contacts: return "person.crop.circle.fill"
        }
    }

    var tint: Color {
        switch self {
        case .notifications: return MeTile.red
        case .microphone: return MeTile.green
        case .camera: return MeTile.gray
        case .photos: return MeTile.amber
        case .contacts: return MeTile.violet
        }
    }
}

/// «Разрешения» (MF-System): what Cordice may use, asked only when needed; here all in one place.
struct MePermissionsPage: View {
    @Environment(\.openURL) private var openURL
    @Environment(\.scenePhase) private var scenePhase
    @State private var states: [MePermKind: MePermState] = [:]

    var body: some View {
        List {
            Section {
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "questionmark.circle.fill").foregroundStyle(Cd.accentInk)
                    Text("Мы просим доступ только в момент, когда он нужен, и объясняем зачем. Здесь — всё в одном месте.")
                        .font(.cdSubhead)
                        .foregroundStyle(Cd.ink)
                }
            }
            .listRowBackground(Cd.accentSoft)

            Section {
                ForEach(MePermKind.allCases, id: \.self) { kind in
                    Button { tap(kind) } label: {
                        HStack(spacing: 12) {
                            MeIconTile(symbol: kind.symbol, color: kind.tint)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(kind.title).foregroundStyle(Cd.ink)
                                Text(kind.subtitle).font(.cdFootnote).foregroundStyle(Cd.inkFaint)
                            }
                            Spacer()
                            if let state = states[kind] {
                                Text(state.text)
                                    .font(.cdCaption.weight(.semibold))
                                    .foregroundStyle(state.color)
                                    .padding(.horizontal, 8)
                                    .padding(.vertical, 4)
                                    .background(state.color.opacity(0.15), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                            }
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            } footer: {
                Text("Фото и файлы выбираются через системное окно — для отправки отдельный доступ к галерее не нужен.")
            }
            .meRow()

            Section {
                Button {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                } label: {
                    Text("Открыть настройки iOS").foregroundStyle(Cd.accentInk)
                }
            }
            .meRow()
        }
        .meListStyle()
        .navigationTitle("Разрешения")
        .navigationBarTitleDisplayMode(.inline)
        .task { await refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refresh() } }
        }
    }

    private func refresh() async {
        var s: [MePermKind: MePermState] = [:]
        let n = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
        switch n {
        case .authorized, .ephemeral: s[.notifications] = .granted
        case .provisional: s[.notifications] = .partial
        case .denied: s[.notifications] = .denied
        case .notDetermined: s[.notifications] = .notAsked
        @unknown default: s[.notifications] = .notAsked
        }
        switch AVAudioApplication.shared.recordPermission {
        case .granted: s[.microphone] = .granted
        case .denied: s[.microphone] = .denied
        case .undetermined: s[.microphone] = .notAsked
        @unknown default: s[.microphone] = .notAsked
        }
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized: s[.camera] = .granted
        case .denied, .restricted: s[.camera] = .denied
        case .notDetermined: s[.camera] = .notAsked
        @unknown default: s[.camera] = .notAsked
        }
        switch PHPhotoLibrary.authorizationStatus(for: .readWrite) {
        case .authorized: s[.photos] = .granted
        case .limited: s[.photos] = .partial
        case .denied, .restricted: s[.photos] = .denied
        case .notDetermined: s[.photos] = .notAsked
        @unknown default: s[.photos] = .notAsked
        }
        switch CNContactStore.authorizationStatus(for: .contacts) {
        case .authorized: s[.contacts] = .granted
        case .limited: s[.contacts] = .partial
        case .denied, .restricted: s[.contacts] = .denied
        case .notDetermined: s[.contacts] = .notAsked
        @unknown default: s[.contacts] = .notAsked
        }
        states = s
    }

    private func tap(_ kind: MePermKind) {
        guard states[kind] == .notAsked else {
            if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
            return
        }
        Task {
            switch kind {
            case .notifications:
                _ = try? await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .badge, .sound])
            case .microphone:
                _ = await AVAudioApplication.requestRecordPermission()
            case .camera:
                _ = await AVCaptureDevice.requestAccess(for: .video)
            case .photos:
                _ = await PHPhotoLibrary.requestAuthorization(for: .readWrite)
            case .contacts:
                _ = try? await CNContactStore().requestAccess(for: .contacts)
            }
            await refresh()
        }
    }
}

// MARK: - Help

/// «Частые вопросы»: the questions people ask most, answered right here, then «Сообщить о проблеме».
struct MeHelpPage: View {
    @State private var query = ""
    @State private var shakeToReport = AppSettings.shakeToReport
    @State private var expanded: Set<Int> = []

    private static let faq: [(String, String)] = [
        ("Не приходят уведомления", "Проверьте «Я → Приватность → Разрешения»: уведомления должны быть разрешены. Ещё загляните в «Я → Уведомления» — не включены ли тихие часы, и в режим фокусировки iOS."),
        ("Как перенести чаты на новый телефон", "Ничего переносить не нужно: чаты хранятся в облаке. Войдите по номеру или почте — история подтянется сама."),
        ("Взломали аккаунт", "Откройте «Я → Устройства» и завершите все сеансы, кроме этого. Потом включите двухэтапную защиту в «Я → Приватность» и проверьте почту и номер в «Изменить профиль»."),
        ("Кто видит мой номер", "Найти вас по номеру могут те, кому вы разрешили в «Я → Приватность → Номер телефона». По умолчанию — только ваши контакты. По @нику вас находят всегда."),
        ("Как войти на компьютере", "Откройте app.cordice.org или Cordice для компьютера, выберите вход по QR и отсканируйте код в «Я → Устройства → Связать устройство»."),
    ]

    private var shown: [Int] {
        let q = query.trimmingCharacters(in: .whitespaces)
        return Self.faq.indices.filter { i in
            q.isEmpty || Self.faq[i].0.localizedCaseInsensitiveContains(q) || Self.faq[i].1.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        List {
            Section {
                VStack(spacing: 6) {
                    Mascot(name: "wave", size: 120)
                    Text("Чем помочь?")
                        .font(.cdTitle)
                        .foregroundStyle(Cd.ink)
                }
                .frame(maxWidth: .infinity)
            }
            .listRowBackground(Color.clear)

            Section("Вопросы и ответы") {
                if shown.isEmpty {
                    Text("Ничего не нашлось — попробуйте другими словами")
                        .foregroundStyle(Cd.inkFaint)
                }
                ForEach(shown, id: \.self) { i in
                    DisclosureGroup(isExpanded: Binding(
                        get: { expanded.contains(i) },
                        set: { if $0 { expanded.insert(i) } else { expanded.remove(i) } }
                    )) {
                        Text(Self.faq[i].1)
                            .font(.cdSubhead)
                            .foregroundStyle(Cd.inkMuted)
                            .padding(.vertical, 4)
                    } label: {
                        Text(Self.faq[i].0)
                            .font(.cdBody.weight(.medium))
                            .foregroundStyle(Cd.ink)
                    }
                    .tint(Cd.inkFaint)
                }
            }
            .meRow()

            // Crowd testing (cordice-docs/crowd-testing.md): a ticket in the helpdesk's «Баги».
            Section {
                Button { ProblemReportCenter.shared.open() } label: {
                    MeRowLabel(title: "Сообщить о проблеме", symbol: "exclamationmark.bubble.fill", tint: MeTile.red, subtitle: "Со снимком экрана и журналом приложения")
                }
                Toggle(isOn: Binding(get: { shakeToReport }, set: { shakeToReport = $0; AppSettings.shakeToReport = $0 })) {
                    MeRowLabel(title: "Встряхнуть, чтобы сообщить", symbol: "iphone.gen3.radiowaves.left.and.right", tint: MeTile.gray)
                }
            }
            .meRow()

        }
        .meListStyle()
        .navigationTitle("Вопросы и ответы")
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Опишите проблему")
    }
}

// MARK: - Dock order

/// «Порядок вкладок»: a live preview of the dock, then the tabs as rows — drag by the handle.
struct MeDockOrderPage: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        List {
            Section {
                Group {
                    if app.dockStyle == .capsule {
                        CapsuleDock(order: app.dockOrder, avatarImage: nil, badge: { _ in 0 }, preview: true)
                            .padding(.horizontal, 20)
                            .padding(.vertical, 14)
                            .animation(Cd.Motion.bouncy, value: app.dockOrder)
                            .accessibilityHidden(true)
                    } else {
                        MeDockPreview(order: app.dockOrder, mode: app.profileTabMode)
                    }
                }
                .listRowInsets(EdgeInsets())
            }
            .listRowBackground(Color.clear)

            Section {
                ForEach(app.dockOrder, id: \.self) { tab in
                    HStack(spacing: 12) {
                        PhIcon(tab.ph, size: 22)
                            .foregroundStyle(Cd.accentInk)
                            .frame(width: 24)
                        Text(tab.title)
                            .font(.onest(15, .semibold, relativeTo: .body))
                            .foregroundStyle(Cd.ink)
                    }
                }
                .onMove { from, to in
                    var order = app.dockOrder
                    order.move(fromOffsets: from, toOffset: to)
                    app.dockOrder = order
                }
            } footer: {
                Text("Перетащите строку за ручку справа.")
            }
            .meRow()
        }
        .meListStyle()
        .environment(\.editMode, .constant(.active))
        .navigationTitle("Порядок вкладок")
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: app.dockOrder)
    }
}

/// The dock as it will look: the tabs in order on a glass capsule, «Я» per «Вкладка профиля».
private struct MeDockPreview: View {
    @Environment(AppModel.self) private var app
    var order: [MainTab]
    var mode: ProfileTabMode

    var body: some View {
        HStack(spacing: 0) {
            ForEach(order, id: \.self) { tab in
                VStack(spacing: 3) {
                    icon(tab)
                        .frame(height: 24)
                    if tab != .me {
                        Text(tab.title)
                            .font(.onest(10.5, .semibold, relativeTo: .caption2))
                            .foregroundStyle(tab == .chats ? Cd.accentInk : Cd.inkMuted)
                    }
                }
                .frame(maxWidth: .infinity, minHeight: 48)
            }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
        .cdGlassCapsule()
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
        .animation(Cd.Motion.bouncy, value: order)
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private func icon(_ tab: MainTab) -> some View {
        if tab == .me && mode != .iconLabel, let me = MeIdentity(app) {
            Avatar(initials: me.initials, tone: me.tone, size: 24, url: me.avatarURL)
        } else {
            Image(systemName: tab == .me ? "person.fill" : tab.symbol)
                .font(.system(size: 18, weight: .semibold))
                .foregroundStyle(tab == .chats ? Cd.accentInk : Cd.inkMuted)
        }
    }
}

/// «Прокси»: every connection of the app goes through it (SOCKS5 or HTTP, a login when it asks). When
/// the server's own address doesn't answer, the app also tries the same server through Cloudflare.
struct ProxyPage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var kind: NetworkProxy.Kind?
    @State private var host = ""
    @State private var port = "1080"
    @State private var user = ""
    @State private var password = ""

    private var draft: NetworkProxy? {
        guard let kind else { return nil }
        return NetworkProxy(kind: kind, host: host.trimmingCharacters(in: .whitespaces), port: Int(port) ?? 0, user: user, password: password)
    }

    private var valid: Bool {
        guard let d = draft else { return true }
        return !d.host.isEmpty && (1...65535).contains(d.port)
    }

    var body: some View {
        List {
            Section {
                MeCheckRow(title: "Без прокси", selected: kind == nil) { kind = nil }
                MeCheckRow(title: "SOCKS5", selected: kind == .socks) { kind = .socks }
                MeCheckRow(title: "HTTP", selected: kind == .http) { kind = .http }
            } header: {
                Text("Тип")
            }
            .meRow()
            if kind != nil {
                Section {
                    TextField("Адрес: proxy.example.org", text: $host)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    TextField("Порт: 1080", text: $port).keyboardType(.numberPad)
                    TextField("Логин (если нужен)", text: $user)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                    SecureField("Пароль (если нужен)", text: $password)
                } header: {
                    Text("Сервер прокси")
                } footer: {
                    if !valid {
                        Text("Укажите адрес и порт от 1 до 65535.")
                    } else {
                        Text("Пароль хранится в защищённом хранилище iOS (Связка ключей) только на этом телефоне.")
                    }
                }
                .meRow()
            }
            Section {
            } footer: {
                Text("Если основной адрес не отвечает, Cordice сам пробует запасной — тот же сервер через Cloudflare.")
            }
        }
        .meListStyle()
        .animation(Cd.Motion.panel, value: kind)
        .navigationTitle("Прокси")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Готово") {
                    let now = app.applyProxy(draft)
                    app.showToast(now ? "Прокси применён" : "Прокси заработает после перезапуска Cordice", symbol: "network")
                    dismiss()
                }
                .disabled(!valid || draft == AppSettings.proxy)
            }
        }
        .onAppear {
            guard let p = AppSettings.proxy else { return }
            kind = p.kind
            host = p.host
            port = String(p.port)
            user = p.user
            password = p.password
        }
    }
}
