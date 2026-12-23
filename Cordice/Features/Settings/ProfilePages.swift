import CordiceKit
import PhotosUI
import SwiftUI
import UIKit

// «Мой профиль», «Изменить профиль», «Юзернейм» (Android `ui/settings/Profile.kt`).

/// «Мой профиль» (board 01): how others see me — cover, a perfect-circle avatar over its edge in a
/// ring, name, @nick · status, my status chip; equal tiles «Изменить» · «QR-код» · «История» ·
/// «Поделиться»; about, the link, stories. «Изменить» top-right. Gifts, decorations,
/// birthday, personal links and the media tabs have no backend yet and are not shown.
struct MeProfilePage: View {
    @Environment(AppModel.self) private var app
    @State private var showStatus = false
    @State private var showQR = false

    var body: some View {
        List {
            if let me = MeIdentity(app) {
                let stories = Launch.mvp ? 0 : (app.stories.stories(of: me.id)?.stories.count ?? 0)
                Section {
                    header(me)
                        .listRowInsets(EdgeInsets())
                }
                .meRow()

                Section {
                    HStack(spacing: 8) {
                        Button { app.push(.settings(.edit)) } label: {
                            MeActionTile(symbol: "pencil", title: "Изменить")
                        }
                        Button { showQR = true } label: {
                            MeActionTile(symbol: "qrcode", title: "QR-код")
                        }
                        if stories > 0 {
                            Button { app.storyViewerUser = me.id } label: {
                                MeActionTile(symbol: "camera.aperture", title: "История")
                            }
                        }
                        ShareLink(item: URL(string: MeFormat.profileLink(me.username)) ?? URL(string: "https://cordice.org")!,
                                  message: Text("Я в Cordice")) {
                            MeActionTile(symbol: "square.and.arrow.up", title: "Поделиться")
                        }
                    }
                    .buttonStyle(.plain)
                    .listRowInsets(EdgeInsets())
                    .listRowBackground(Color.clear)
                }

                Section {
                    if !me.bio.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                        VStack(alignment: .leading, spacing: 2) {
                            emojiText(me.bio, font: .cdBody)
                                .foregroundStyle(Cd.ink)
                                .textSelection(.enabled)
                            Text("О себе").font(.cdFootnote).foregroundStyle(Cd.inkFaint)
                        }
                    }
                    Button {
                        meCopy(MeFormat.profileLink(me.username), app: app, toast: "Ссылка скопирована")
                    } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(CordiceLinks.profileLabel(me.username))
                                .foregroundStyle(Cd.accentInk)
                            Text("Ссылка").font(.cdFootnote).foregroundStyle(Cd.inkFaint)
                        }
                    }
                    if stories > 0 {
                        Button { app.storyViewerUser = me.id } label: {
                            LabeledContent("Сторис") {
                                Text("\(stories)").foregroundStyle(Cd.inkFaint)
                            }
                            .foregroundStyle(Cd.ink)
                        }
                    }
                }
                .meRow()
            }
        }
        .meListStyle()
        .navigationTitle("Профиль")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink(value: AppRoute.settings(.edit)) { Text("Изменить") }
            }
        }
        .sheet(isPresented: $showStatus) {
            MeCustomStatusSheet().presentationDetents([.large])
        }
        .sheet(isPresented: $showQR) {
            if let me = MeIdentity(app) {
                MeQRSheet(me: me).presentationDetents([.large])
            }
        }
    }

    private func header(_ me: MeIdentity) -> some View {
        VStack(spacing: 0) {
            MeCover(url: me.coverURL, tone: me.tone, height: 110)
            Avatar(initials: me.initials, tone: me.tone, size: 96, url: me.avatarURL,
                   presence: app.contacts.myPresence == .invisible ? nil : app.contacts.myPresence)
                .padding(5)
                .background(Cd.n2, in: Circle())
                .fixedSize()
                .padding(.top, -54)
            emojiText(me.name, font: .cdTitle)
                .foregroundStyle(Cd.ink)
                .multilineTextAlignment(.center)
                .padding(.top, 8)
            Text("@\(me.username) · \(MePresence.word(app.contacts.myPresence))")
                .font(.onest(13.5, .regular, relativeTo: .subheadline))
                .foregroundStyle(Cd.inkFaint)
            Button { showStatus = true } label: {
                HStack(spacing: 6) {
                    if let customEmoji {
                        EmojiImage(customEmoji, size: 18)
                    } else {
                        Image(systemName: "face.smiling")
                            .font(.system(size: 15, weight: .semibold))
                            .foregroundStyle(Cd.accentInk)
                    }
                    Text(customText ?? (customEmoji == nil ? "Установить статус" : "Свой статус"))
                        .font(.onest(13.5, .semibold, relativeTo: .subheadline))
                        .foregroundStyle(customText == nil && customEmoji == nil ? Cd.accentInk : Cd.ink)
                        .lineLimit(1)
                    if let until = customStatusUntil(ContactsStore.live(app.contacts.myCustom)) {
                        Text("· \(until)")
                            .font(.onest(12.5, relativeTo: .caption))
                            .foregroundStyle(Cd.inkFaint)
                            .lineLimit(1)
                    }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 6)
                .background(Cd.n3, in: Capsule())
            }
            .buttonStyle(.plain)
            .padding(.top, 10)
            .padding(.bottom, 16)
            .accessibilityLabel(customStatusLine(app.contacts.myCustom).map { "Свой статус: \($0)" } ?? "Установить статус")
        }
        .frame(maxWidth: .infinity)
    }

    private var customEmoji: String? {
        guard let c = ContactsStore.live(app.contacts.myCustom), c.hasEmoji, !c.emoji.isEmpty else { return nil }
        return c.emoji
    }

    private var customText: String? {
        guard let c = ContactsStore.live(app.contacts.myCustom), c.hasText, !c.text.isEmpty else { return nil }
        return c.text
    }
}

private struct MeActionTile: View {
    var symbol: String
    var title: String

    var body: some View {
        VStack(spacing: 5) {
            Image(systemName: symbol)
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Cd.accentInk)
                .frame(height: 22)
            Text(title)
                .font(.onest(12.5, .semibold, relativeTo: .caption))
                .foregroundStyle(Cd.ink)
                .lineLimit(1)
                .minimumScaleFactor(0.7)
        }
        .padding(.horizontal, 4)
        .frame(maxWidth: .infinity, minHeight: 62)
        .background(Cd.n2, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .contentShape(Rectangle())
    }
}

// MARK: - Edit profile

/// «Изменить профиль»: cover, photo, name (≤ 28), username, about (≤ 380), phone and e-mail
/// (changed with codes), decorations, and «Выйти» at the bottom.
struct MeEditProfilePage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var bio = ""
    @State private var filled = false
    @State private var saving = false
    @State private var uploading: Bool?
    @State private var pickerTarget: Bool?
    @State private var showPicker = false
    @State private var picked: PhotosPickerItem?
    @State private var identities = MeIdentities()
    @State private var showLogout = false

    var body: some View {
        Form {
            if let me = MeIdentity(app) {
                Section {
                    photos(me)
                        .listRowInsets(EdgeInsets())
                }
                .meRow()

                Section {
                    TextField("Имя", text: $name)
                        .textContentType(.name)
                        .onChange(of: name) { _, v in if v.count > 28 { name = String(v.prefix(28)) } }
                } header: {
                    Text("Имя")
                } footer: {
                    Text("Осталось \(28 - name.count)")
                }
                .meRow()

                Section {
                    NavigationLink(value: AppRoute.settings(.username)) {
                        Text("@\(me.username)").foregroundStyle(Cd.ink)
                    }
                } header: {
                    Text("Юзернейм")
                } footer: {
                    Text(CordiceLinks.profileLabel(me.username))
                }
                .meRow()

                Section {
                    TextField("Пара слов о себе", text: $bio, axis: .vertical)
                        .lineLimit(3...6)
                        .onChange(of: bio) { _, v in if v.count > 380 { bio = String(v.prefix(380)) } }
                } header: {
                    Text("О себе")
                } footer: {
                    Text("Видно всем, кто откроет профиль. Осталось \(380 - bio.count).")
                }
                .meRow()

                if identities.list != nil {
                    Section {
                        NavigationLink {
                            MeBirthdayPage(current: identities.birthday, hideYear: identities.birthdayHideYear) { identities.apply($0) }
                        } label: {
                            MeValueLabel(title: "День рождения", value: identities.birthday.flatMap(MeBirthday.text) ?? "Указать")
                        }
                    } footer: {
                        Text("Кто видит день рождения — в «Приватности».")
                    }
                    .meRow()
                }

                Section {
                    if identities.list != nil {
                        NavigationLink {
                            MeIdentityChangePage(kind: .phone, current: identities.phone) {
                                Task { await identities.load(app) }
                            }
                        } label: {
                            MeValueLabel(title: "Номер телефона", value: identities.phone.map(MeFormat.phone) ?? "Добавить")
                        }
                        NavigationLink {
                            MeIdentityChangePage(kind: .email, current: identities.email) {
                                Task { await identities.load(app) }
                            }
                        } label: {
                            MeValueLabel(title: "Почта", value: identities.email.map(MeIdentities.maskedEmail) ?? "Добавить")
                        }
                    } else if identities.failed {
                        MeRetryRow(title: "Номер и почта") { Task { await identities.load(app) } }
                    } else {
                        MeLoadingRow()
                    }
                } header: {
                    Text("Вход")
                } footer: {
                    Text("На них приходят коды для входа. Кто найдёт вас по номеру и почте — в «Приватности».")
                }
                .meRow()

                // The launch build has no servers: no nameplate or server tag.
                if !Launch.mvp {
                    Section {
                        NavigationLink {
                            MeNameplatePage()
                        } label: {
                            LabeledContent {
                                Text(app.meUser.map(UserInfo.init)?.nameplateURL == nil ? "Нет" : "Надета")
                            } label: {
                                Label("Плашка имени", systemImage: "rectangle.inset.filled")
                            }
                        }
                        NavigationLink {
                            MeServerTagPage()
                        } label: {
                            LabeledContent {
                                if let tag = app.meUser.map(UserInfo.init)?.tag {
                                    ServerTagChip(tag)
                                } else {
                                    Text("Нет")
                                }
                            } label: {
                                Label("Тег сервера", systemImage: "tag")
                            }
                        }
                    } header: {
                        Text("Оформление")
                    } footer: {
                        Text("Так вас видят в списках участников серверов.")
                    }
                    .meRow()
                }

                Section {
                    Button { showLogout = true } label: {
                        Text("Выйти").foregroundStyle(Cd.danger)
                    }
                }
                .meRow()
            }
        }
        .meListStyle()
        .task { await identities.load(app) }
        .sheet(isPresented: $showLogout) {
            MeLogoutSheet()
                .presentationDetents([.medium, .large])
        }
        .navigationTitle("Профиль")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if saving {
                    ProgressView()
                } else {
                    Button("Готово", action: save)
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || uploading != nil || !changed)
                }
            }
        }
        .onAppear {
            guard !filled else { return }
            filled = true
            if let u = app.meUser {
                name = u.displayName
                bio = u.hasBio ? u.bio : ""
            } else if let p = app.me {
                name = p.name
            }
        }
        .photosPicker(isPresented: $showPicker, selection: $picked, matching: .images)
        .onChange(of: picked) { _, item in
            guard let item, let cover = pickerTarget else { return }
            picked = nil
            upload(item, cover: cover)
        }
    }

    /// Name or about differ from what the server has (photos save at once).
    private var changed: Bool {
        guard let u = app.meUser else { return true }
        return name.trimmingCharacters(in: .whitespaces) != u.displayName
            || bio.trimmingCharacters(in: .whitespacesAndNewlines) != (u.hasBio ? u.bio : "")
    }

    private func photos(_ me: MeIdentity) -> some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                MeCover(url: me.coverURL, tone: me.tone, height: 120)
                Menu {
                    Button {
                        pickerTarget = true
                        showPicker = true
                    } label: {
                        Label("Выбрать из галереи", systemImage: "photo.on.rectangle")
                    }
                    if me.coverURL != nil {
                        Button(role: .destructive) { clear(cover: true) } label: {
                            Label("Удалить обложку", systemImage: "trash")
                        }
                    }
                } label: {
                    HStack(spacing: 5) {
                        if uploading == true { ProgressView().controlSize(.mini).tint(.white) } else { Image(systemName: "camera.fill") }
                        Text("Обложка")
                    }
                    .font(.cdFootnote.weight(.semibold))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 6)
                    .background(.black.opacity(0.35), in: Capsule())
                }
                .padding(.top, 12)
                .disabled(uploading != nil)
                .accessibilityLabel("Обложка")
            }
            Menu {
                Button {
                    pickerTarget = false
                    showPicker = true
                } label: {
                    Label("Выбрать из галереи", systemImage: "photo.on.rectangle")
                }
                Button {
                    app.push(.settings(.emojiAvatar))
                } label: {
                    Label("Аватар из эмодзи", systemImage: "face.smiling")
                }
                if me.avatarURL != nil {
                    Button(role: .destructive) { clear(cover: false) } label: {
                        Label("Удалить фото", systemImage: "trash")
                    }
                }
            } label: {
                ZStack {
                    Avatar(initials: me.initials, tone: me.tone, size: 92, url: me.avatarURL)
                    Circle().fill(.black.opacity(0.35)).frame(width: 92, height: 92)
                    if uploading == false {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "camera.fill")
                            .font(.system(size: 24, weight: .semibold))
                            .foregroundStyle(.white)
                    }
                }
                .padding(4)
                .background(Cd.n2, in: Circle())
            }
            .padding(.top, -48)
            .padding(.bottom, 14)
            .disabled(uploading != nil)
            .accessibilityLabel("Фото профиля")
        }
        .frame(maxWidth: .infinity)
    }

    private func save() {
        saving = true
        let client = app.connection.client
        let newName = name.trimmingCharacters(in: .whitespaces)
        let newBio = bio.trimmingCharacters(in: .whitespacesAndNewlines)
        Task {
            do {
                let user = try await client.updateProfile(displayName: newName, bio: newBio)
                app.setMe(user)
                app.showToast("Профиль сохранён")
                saving = false
                dismiss()
            } catch {
                saving = false
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func upload(_ item: PhotosPickerItem, cover: Bool) {
        uploading = cover
        let client = app.connection.client
        Task {
            do {
                guard let raw = try await item.loadTransferable(type: Data.self) else { throw MePhotoError.notImage }
                let squashed = await Task.detached(priority: .userInitiated) { MeImageSquash.jpeg(from: raw, cover: cover) }.value
                guard let jpeg = squashed else { throw MePhotoError.notImage }
                let rest = RestClient(rpcURL: client.url)
                try await client.withAccessToken { try await rest.putPicture(cover: cover, data: jpeg, contentType: "image/jpeg", accessToken: $0) }
                let me = try await client.getMe()
                app.setMe(me.user)
                app.showToast(cover ? "Обложка обновлена" : "Фото обновлено")
            } catch let e as MePhotoError {
                app.showToast(e.text, error: true)
            } catch {
                // The reason, not only «не загрузилось»: too big, no network, the server's words.
                app.showToast("Фото не загрузилось: " + userMessage(for: error), error: true)
            }
            uploading = nil
        }
    }

    private func clear(cover: Bool) {
        uploading = cover
        let client = app.connection.client
        Task {
            do {
                let rest = RestClient(rpcURL: client.url)
                try await client.withAccessToken { try await rest.clearPicture(cover: cover, accessToken: $0) }
                let me = try await client.getMe()
                app.setMe(me.user)
            } catch {
                app.showToast("Не получилось удалить: " + userMessage(for: error), error: true)
            }
            uploading = nil
        }
    }
}

private enum MePhotoError: Error {
    case notImage
    case noSession

    var text: String {
        switch self {
        case .notImage: return "Это не картинка"
        case .noSession: return "Нет сеанса — войдите снова"
        }
    }
}

/// Center-crops (square for a photo, 3:1 for a cover), scales down and encodes JPEG under the limit
/// (Android `squash`).
enum MeImageSquash {
    static func jpeg(from data: Data, cover: Bool) -> Data? {
        guard let image = UIImage(data: data) else { return nil }
        let aspect: CGFloat = cover ? 3 : 1
        // Size in pixels, orientation applied.
        let w = image.size.width * image.scale
        let h = image.size.height * image.scale
        guard w > 0, h > 0 else { return nil }
        let k = min(w / aspect, h)
        let cropW = aspect * k
        let cropH = k
        let maxW: CGFloat = cover ? 1500 : 640
        let outW = min(cropW, maxW).rounded()
        let outH = (outW / aspect).rounded()
        let f = outW / cropW
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: outW, height: outH), format: format)
        let out = renderer.image { _ in
            let drawW = w * f
            let drawH = h * f
            image.draw(in: CGRect(x: -(w - cropW) / 2 * f, y: -(h - cropH) / 2 * f, width: drawW, height: drawH))
        }
        let limit = cover ? 3 * 1024 * 1024 : 1024 * 1024
        var quality: CGFloat = 0.9
        while true {
            guard let jpeg = out.jpegData(compressionQuality: quality) else { return nil }
            if jpeg.count <= limit || quality <= 0.4 { return jpeg }
            quality -= 0.1
        }
    }
}

// MARK: - Username

/// «Юзернейм»: checked 600 ms after typing — checking, taken (with suggestions), free.
struct MeUsernamePage: View {
    private enum Check: Equatable {
        case idle
        case checking
        case taken
        case free
        case problem(String)
    }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var filled = false
    @State private var check: Check = .idle
    @State private var suggestions: [String] = []
    @State private var saving = false
    @FocusState private var focused: Bool

    private var current: String { app.meUser?.username ?? app.me?.username ?? "" }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 2) {
                    Text("@").foregroundStyle(Cd.inkFaint)
                    TextField("username", text: $name)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.asciiCapable)
                        .focused($focused)
                        .onChange(of: name) { _, v in
                            let clean = String(v.lowercased().filter { ch in
                                ch.isASCII && (ch.isLetter || ch.isNumber || ch == "." || ch == "_")
                            }.prefix(32))
                            if clean != v { name = clean }
                        }
                    Spacer(minLength: 4)
                    switch check {
                    case .checking:
                        ProgressView().controlSize(.small)
                    case .taken, .problem:
                        Image(systemName: "xmark.circle.fill").foregroundStyle(Cd.danger)
                    case .free:
                        Image(systemName: "checkmark.circle.fill").foregroundStyle(Cd.success)
                    case .idle:
                        EmptyView()
                    }
                }
            } header: {
                Text("Юзернейм")
            } footer: {
                VStack(alignment: .leading, spacing: 8) {
                    switch check {
                    case .checking: Text("Проверяем…")
                    case .taken: Text("Этот юзернейм занят").foregroundStyle(Cd.danger)
                    case .free: Text("Свободен · \(CordiceLinks.profileLabel(name))").foregroundStyle(Cd.success)
                    case .problem(let p): Text(p).foregroundStyle(Cd.danger)
                    case .idle: EmptyView()
                    }
                    Text("Юзернейм — по нему вас находят без номера. 2–32 символа: латиница, цифры, точка и подчёркивание.")
                }
            }
            .meRow()

            if check == .taken && !suggestions.isEmpty {
                Section("Свободные варианты") {
                    ForEach(suggestions, id: \.self) { s in
                        Button("@\(s)") { name = s }
                            .foregroundStyle(Cd.accentInk)
                    }
                }
                .meRow()
            }
        }
        .meListStyle()
        .navigationTitle("Юзернейм")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if saving {
                    ProgressView()
                } else {
                    Button("Готово", action: save).disabled(check != .free)
                }
            }
        }
        .onAppear {
            guard !filled else { return }
            filled = true
            name = current
            focused = true
        }
        .task(id: name) { await runCheck() }
    }

    private func runCheck() async {
        guard filled, !name.isEmpty, name != current else {
            check = .idle
            return
        }
        check = .checking
        try? await Task.sleep(nanoseconds: 600_000_000)
        guard !Task.isCancelled else { return }
        let client = app.connection.client
        let asked = name
        do {
            let r = try await client.checkUsername(asked, displayName: nil)
            guard asked == name else { return }
            suggestions = r.suggestions
            if r.hasAvailable && r.available {
                check = .free
            } else if r.hasProblem, !r.problem.localizedCaseInsensitiveContains("занят"), !r.problem.localizedCaseInsensitiveContains("taken") {
                check = .problem(r.problem)
            } else {
                check = .taken
            }
        } catch {
            if !Task.isCancelled { check = .idle }
        }
    }

    private func save() {
        saving = true
        let client = app.connection.client
        let value = name
        Task {
            do {
                let user = try await client.updateProfile(username: value)
                app.setMe(user)
                saving = false
                dismiss()
            } catch {
                saving = false
                check = .problem(userMessage(for: error))
            }
        }
    }
}

// MARK: - Emoji avatar

/// «Аватар из эмодзи»: a background and an emoji — no photo; uploaded as an ordinary picture
/// (640×640 JPEG, the Twemoji picture in the middle).
struct MeEmojiAvatarPage: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var emoji = "🎲"
    @State private var back = MeEmojiAvatarPage.backs[0]
    @State private var busy = false
    @State private var error: String?

    static let backs: [UInt32] = [0x6462DC, 0x2F80ED, 0x14A3A3, 0x2FA85F, 0xE0A526, 0xF08A24, 0xE5484D, 0xD8569A]

    var body: some View {
        List {
            Section {
                ZStack {
                    Circle().fill(Color(hex: back))
                    EmojiImage(emoji, size: 76)
                }
                .frame(width: 132, height: 132)
                .frame(maxWidth: .infinity)
                .padding(.vertical, 6)
                .animation(Cd.Motion.base, value: back)
                if let error {
                    Text(error)
                        .font(.cdFootnote)
                        .foregroundStyle(Cd.danger)
                        .frame(maxWidth: .infinity)
                }
            }
            .listRowBackground(Color.clear)

            Section("Фон") {
                HStack {
                    ForEach(Self.backs, id: \.self) { color in
                        let on = color == back
                        Button { back = color } label: {
                            Circle()
                                .fill(Color(hex: color))
                                .frame(width: on ? 26 : 34, height: on ? 26 : 34)
                                .frame(width: 34, height: 34)
                                .overlay {
                                    if on { Circle().stroke(Cd.ink, lineWidth: 2) }
                                }
                        }
                        .buttonStyle(.plain)
                        .accessibilityAddTraits(on ? .isSelected : [])
                        if color != Self.backs.last { Spacer(minLength: 0) }
                    }
                }
                .padding(.vertical, 4)
                .sensoryFeedback(.selection, trigger: back)
            }
            .meRow()

            Section("Эмодзи") {
                EmojiPicker(onPick: { emoji = $0 }, selected: [emoji])
                    .frame(height: 360)
                    .listRowInsets(EdgeInsets())
            }
            .meRow()
        }
        .meListStyle()
        .navigationTitle("Аватар из эмодзи")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if busy {
                    ProgressView()
                } else {
                    Button("Готово") { save() }
                }
            }
        }
    }

    private func save() {
        busy = true
        error = nil
        let client = app.connection.client
        let jpeg = Self.render(emoji: emoji, back: back)
        Task {
            do {
                guard let jpeg else { throw MeEmojiAvatarError.noEmoji }
                let rest = RestClient(rpcURL: client.url)
                try await client.withAccessToken { try await rest.putPicture(cover: false, data: jpeg, contentType: "image/jpeg", accessToken: $0) }
                let me = try await client.getMe()
                app.setMe(me.user)
                app.showToast("Фото обновлено")
                busy = false
                dismiss()
            } catch let e as MeEmojiAvatarError {
                error = e == .noEmoji ? "Нет такого эмодзи" : "Нет сеанса — войдите снова"
                busy = false
            } catch {
                self.error = userMessage(for: error)
                busy = false
            }
        }
    }

    /// A 640×640 JPEG: `back` filled, the Twemoji picture of `emoji` in the middle (58 %).
    static func render(emoji: String, back: UInt32) -> Data? {
        guard let picture = EmojiPack.shared.image(emoji: emoji) else { return nil }
        let side: CGFloat = 640
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        format.opaque = true
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side), format: format)
        let image = renderer.image { context in
            UIColor(Color(hex: back)).setFill()
            context.fill(CGRect(x: 0, y: 0, width: side, height: side))
            let inner = side * 0.58
            let left = (side - inner) / 2
            picture.draw(in: CGRect(x: left, y: left, width: inner, height: inner))
        }
        return image.jpegData(compressionQuality: 0.9)
    }
}

private enum MeEmojiAvatarError: Error {
    case noEmoji
    case noSession
}
