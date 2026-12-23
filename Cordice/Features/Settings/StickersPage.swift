import CordiceKit
import PhotosUI
import SwiftUI
import UIKit

/// «Стикеры и эмодзи» (layer 14, Telegram's «Стикеры и эмодзи»): installed sticker and custom-emoji
/// sets (remove by swipe, drag to reorder in «Изменить»), «Найти наборы», and «Мои наборы» — make a
/// set, add pictures from the gallery, remove them, share or delete the set.
struct MeStickersPage: View {
    @Environment(AppModel.self) private var app
    @State private var opened: StickerSetItem?
    @State private var showSearch = false
    @State private var showCreate = false

    private func removePack(_ id: Int64) {
        Task {
            do {
                try await app.stickers.uninstallGifPack(id)
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    var body: some View {
        let store = app.stickers
        List {
            Section {
                Button {
                    showSearch = true
                } label: {
                    MeRowLabel(title: "Найти наборы", symbol: "magnifyingglass", tint: MeTile.blue)
                }
            }
            .meRow()

            Section {
                ForEach(store.sets.filter(\.mine)) { set in
                    NavigationLink {
                        MeStickerSetEditor(setID: set.id)
                    } label: {
                        MeStickerSetRow(set: set)
                    }
                }
                Button {
                    showCreate = true
                } label: {
                    MeRowLabel(title: "Создать набор", symbol: "plus", tint: MeTile.green)
                }
            } header: {
                Text("Мои наборы")
            } footer: {
                Text("Свой набор стикеров или эмодзи: картинки из галереи, ссылка crdc.xyz/addstickers/… — чтобы поделиться.")
            }
            .meRow()

            installed(title: "Стикеры", sets: store.stickerSets, emoji: false)
            installed(title: "Эмодзи", sets: store.emojiSets, emoji: true)

            if !store.gifPacks.isEmpty {
                Section {
                    ForEach(store.gifPacks, id: \.id) { pack in
                        NavigationLink {
                            MeGifPackPage(packID: pack.id)
                        } label: {
                            MeGifPackRow(pack: pack)
                        }
                        .swipeActions(edge: .trailing) {
                            Button(role: .destructive) {
                                removePack(pack.id)
                            } label: {
                                Label("Убрать", systemImage: "trash")
                            }
                        }
                    }
                    .onMove { from, to in
                        Task {
                            do {
                                try await app.stickers.moveGifPacks(from: from, to: to)
                            } catch {
                                app.showToast("Не удалось сохранить порядок", error: true)
                            }
                        }
                    }
                } header: {
                    Text("GIF-наборы")
                } footer: {
                    Text("Наборы GIF во вкладке GIF. Добавить набор — по ссылке crdc.xyz/addgifs/…; свои наборы собираются в веб-версии.")
                }
                .meRow()
            }
        }
        .meListStyle()
        .navigationTitle("Стикеры, эмодзи и GIF")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .primaryAction) { EditButton() }
        }
        .overlay {
            if !store.loaded {
                ProgressView()
            }
        }
        .task { await app.stickers.loadGifPacks() }
        .task { await store.reload() }
        .refreshable { await store.reload() }
        .sheet(item: $opened) { set in
            StickerSetSheet(initial: set)
        }
        .sheet(isPresented: $showSearch) {
            MeStickerSearchSheet()
        }
        .sheet(isPresented: $showCreate) {
            MeStickerCreateSheet()
        }
    }

    @ViewBuilder
    private func installed(title: String, sets: [StickerSetItem], emoji: Bool) -> some View {
        Section {
            if sets.isEmpty && app.stickers.loaded {
                Text(emoji ? "Наборов эмодзи пока нет" : "Наборов стикеров пока нет")
                    .foregroundStyle(Cd.inkFaint)
            }
            ForEach(sets) { set in
                Button {
                    opened = set
                } label: {
                    MeStickerSetRow(set: set)
                }
                .swipeActions(edge: .trailing) {
                    Button(role: .destructive) {
                        remove(set)
                    } label: {
                        Label("Убрать", systemImage: "trash")
                    }
                }
            }
            .onMove { from, to in
                app.stickers.move(kindEmoji: emoji, from: from, to: to) { _ in
                    app.showToast("Не удалось сохранить порядок", error: true)
                }
            }
        } header: {
            Text(title)
        } footer: {
            if !sets.isEmpty {
                Text("Смахните влево, чтобы убрать набор; «Изменить» — чтобы поменять порядок.")
            }
        }
        .meRow()
    }

    private func remove(_ set: StickerSetItem) {
        Task {
            do {
                try await app.stickers.uninstall(set.id)
                app.showToast("Набор «\(set.title)» убран", symbol: "trash")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

/// A set's row: icon, title, «12 стикеров».
private struct MeStickerSetRow: View {
    let set: StickerSetItem

    var body: some View {
        HStack(spacing: 12) {
            StickerSetIcon(set: set, side: 36)
            VStack(alignment: .leading, spacing: 1) {
                Text(set.title)
                    .foregroundStyle(Cd.ink)
                    .lineLimit(1)
                Text(set.countText + (set.official ? " · Cordice" : ""))
                    .font(.cdFootnote)
                    .foregroundStyle(Cd.inkFaint)
            }
            Spacer(minLength: 0)
        }
        .contentShape(Rectangle())
    }
}

// MARK: - Найти наборы

/// Public sets by name (an empty query — the featured ones), with «Добавить».
private struct MeStickerSearchSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var emoji = false
    @State private var found: [StickerSetItem] = []
    @State private var loading = false
    @State private var adding: Set<Int64> = []
    @State private var opened: StickerSetItem?

    var body: some View {
        NavigationStack {
            List {
                Section {
                    Picker("Вид", selection: $emoji) {
                        Text("Стикеры").tag(false)
                        Text("Эмодзи").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                }
                Section {
                    if found.isEmpty && !loading {
                        Text("Ничего не нашлось").foregroundStyle(Cd.inkFaint)
                    }
                    ForEach(found) { set in
                        let installed = app.stickers.isInstalled(set.id)
                        HStack(spacing: 10) {
                            Button {
                                opened = set
                            } label: {
                                MeStickerSetRow(set: set)
                            }
                            .buttonStyle(.plain)
                            if installed {
                                Image(systemName: "checkmark")
                                    .font(.system(size: 15, weight: .semibold))
                                    .foregroundStyle(Cd.success)
                                    .accessibilityLabel("Добавлен")
                            } else {
                                Button {
                                    add(set)
                                } label: {
                                    ZStack {
                                        Text("Добавить").opacity(adding.contains(set.id) ? 0 : 1)
                                        if adding.contains(set.id) { ProgressView().controlSize(.small).tint(.white) }
                                    }
                                    .font(.onest(13.5, .semibold, relativeTo: .footnote))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 14)
                                    .frame(height: 30)
                                    .background(Cd.accent, in: Capsule())
                                }
                                .buttonStyle(.plain)
                                .disabled(adding.contains(set.id))
                            }
                        }
                    }
                } header: {
                    Text(query.trimmingCharacters(in: .whitespaces).isEmpty ? "Популярные" : "Найдено")
                }
                .meRow()
            }
            .meListStyle()
            .overlay { if loading && found.isEmpty { ProgressView() } }
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Название набора")
            .navigationTitle("Найти наборы")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Готово") { dismiss() }
                }
            }
            .task(id: "\(emoji)|\(query)") { await search() }
            .sheet(item: $opened) { set in
                StickerSetSheet(initial: set)
            }
        }
    }

    private func search() async {
        let q = query.trimmingCharacters(in: .whitespacesAndNewlines)
        if !q.isEmpty {
            try? await Task.sleep(nanoseconds: 300_000_000)
            guard !Task.isCancelled else { return }
        }
        loading = true
        let list = (try? await app.connection.client.searchStickerSets(q, emoji: emoji)) ?? []
        guard !Task.isCancelled else { return }
        found = list
        loading = false
    }

    private func add(_ set: StickerSetItem) {
        adding.insert(set.id)
        Task {
            do {
                try await app.stickers.install(set)
                app.showToast("Набор «\(set.title)» добавлен")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
            adding.remove(set.id)
        }
    }
}

// MARK: - Создать набор

/// A new set of mine: title, short name (its link), kind.
private struct MeStickerCreateSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var title = ""
    @State private var shortName = ""
    @State private var emoji = false
    @State private var saving = false
    @State private var error: String?

    private var nameValid: Bool {
        shortName.range(of: "^[A-Za-z][A-Za-z0-9_]{3,31}$", options: .regularExpression) != nil
    }

    private var canSave: Bool {
        nameValid && !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !saving
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("Вид", selection: $emoji) {
                        Text("Стикеры").tag(false)
                        Text("Эмодзи").tag(true)
                    }
                    .pickerStyle(.segmented)
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets())
                } footer: {
                    Text(emoji ? "Эмодзи — маленькие картинки прямо в тексте сообщений." : "Стикеры отправляются отдельным сообщением.")
                }
                Section("Название") {
                    TextField("Например, Мой кот", text: $title)
                }
                .meRow()
                Section {
                    HStack(spacing: 0) {
                        Text(emoji ? "crdc.xyz/addemoji/" : "crdc.xyz/addstickers/")
                            .foregroundStyle(Cd.inkFaint)
                        TextField("my_cat", text: $shortName)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.asciiCapable)
                    }
                } header: {
                    Text("Ссылка")
                } footer: {
                    Text(shortName.isEmpty || nameValid
                        ? "4–32 латинские буквы, цифры и «_», начинается с буквы."
                        : "Только латинские буквы, цифры и «_», 4–32 символа, первая — буква.")
                        .foregroundStyle(shortName.isEmpty || nameValid ? Cd.inkFaint : Cd.danger)
                }
                .meRow()
                if let error {
                    Section {
                        Text(error).foregroundStyle(Cd.danger)
                    }
                    .meRow()
                }
            }
            .scrollContentBackground(.hidden)
            .background(Cd.n1)
            .navigationTitle("Новый набор")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    if saving {
                        ProgressView()
                    } else {
                        Button("Создать") { create() }
                            .disabled(!canSave)
                    }
                }
            }
        }
        .presentationDetents([.large])
    }

    private func create() {
        saving = true
        error = nil
        let name = shortName
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let kind = emoji
        Task {
            do {
                _ = try await app.connection.client.createStickerSet(shortName: name, title: t, emoji: kind)
                await app.stickers.reload()
                app.showToast("Набор создан — добавьте картинки")
                dismiss()
            } catch {
                self.error = userMessage(for: error)
            }
            saving = false
        }
    }
}

// MARK: - Мой набор

/// One of my sets: its pictures (long press — «Сделать обложкой» / «Удалить»), «Добавить картинку»
/// from the gallery (squeezed to ≤ 512 px PNG; a GIF up to 1 MB goes as is), the emoji it stands for,
/// rename, share, delete.
struct MeStickerSetEditor: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let setID: Int64
    @State private var set: StickerSetItem?
    @State private var photo: PhotosPickerItem?
    @State private var pending: StickerUpload?
    @State private var uploading = false
    @State private var renaming = false
    @State private var newTitle = ""
    @State private var confirmDelete = false
    @State private var failed = false

    var body: some View {
        List {
            if let set {
                Section {
                    let side: CGFloat = set.isEmoji ? 40 : 70
                    if set.stickers.isEmpty {
                        Text("Пока пусто — добавьте первую картинку")
                            .foregroundStyle(Cd.inkFaint)
                    } else {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: side + 8), spacing: 8)], spacing: 8) {
                            ForEach(set.stickers) { s in
                                StickerImage(sticker: s, side: side)
                                    .frame(height: side + 8)
                                    .contextMenu {
                                        Button {
                                            makeThumb(s)
                                        } label: {
                                            Label("Сделать обложкой", systemImage: "photo")
                                        }
                                        Button(role: .destructive) {
                                            remove(s)
                                        } label: {
                                            Label("Удалить", systemImage: "trash")
                                        }
                                    }
                            }
                        }
                        .padding(.vertical, 6)
                    }
                    PhotosPicker(selection: $photo, matching: .images) {
                        HStack(spacing: 12) {
                            MeIconTile(symbol: "plus", color: MeTile.green)
                            Text(uploading ? "Загружаем…" : "Добавить картинку")
                                .foregroundStyle(Cd.accentInk)
                            Spacer(minLength: 0)
                            if uploading { ProgressView() }
                        }
                    }
                    .disabled(uploading)
                } header: {
                    Text(set.countText)
                } footer: {
                    Text("Картинка уменьшится до 512 px и сохранится в PNG (до 512 КБ); GIF — до 1 МБ. Удерживайте картинку, чтобы удалить её или сделать обложкой.")
                }
                .meRow()

                Section {
                    Button {
                        newTitle = set.title
                        renaming = true
                    } label: {
                        MeRowLabel(title: "Переименовать", symbol: "pencil", tint: MeTile.gray, value: set.title)
                    }
                    if let url = URL(string: set.link), !set.link.isEmpty {
                        ShareLink(item: url) {
                            MeRowLabel(title: "Поделиться ссылкой", symbol: "square.and.arrow.up", tint: MeTile.blue)
                        }
                    }
                }
                .meRow()

                Section {
                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        HStack(spacing: 12) {
                            MeIconTile(symbol: "trash", color: MeTile.red)
                            Text("Удалить набор").foregroundStyle(Cd.danger)
                        }
                    }
                }
                .meRow()
            }
        }
        .meListStyle()
        .overlay {
            if set == nil {
                if failed {
                    ContentUnavailableView("Набор не открылся", systemImage: "exclamationmark.triangle")
                } else {
                    ProgressView()
                }
            }
        }
        .navigationTitle(set?.title ?? "Набор")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .onChange(of: photo) { _, item in
            if let item { prepare(item) }
        }
        .sheet(item: $pending) { upload in
            StickerEmojiChooser { emoji in
                pending = nil
                send(upload, emoji: emoji)
            }
            .presentationDetents([.medium, .large])
        }
        .alert("Название набора", isPresented: $renaming) {
            TextField("Название", text: $newTitle)
            Button("Сохранить") { rename() }
            Button("Отмена", role: .cancel) {}
        }
        .confirmationDialog("Удалить набор «\(set?.title ?? "")»?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Удалить", role: .destructive) { deleteSet() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Он пропадёт у всех, кто его добавил. Отправленные стикеры останутся в чатах.")
        }
    }

    private func load() async {
        do {
            set = try await app.connection.client.stickerSet(id: setID)
        } catch {
            failed = true
        }
    }

    private func apply(_ updated: StickerSetItem) {
        set = updated
        app.stickers.replace(updated)
    }

    private func prepare(_ item: PhotosPickerItem) {
        photo = nil
        Task {
            guard let data = try? await item.loadTransferable(type: Data.self) else {
                app.showToast("Картинка не открылась", error: true)
                return
            }
            let made = await Task.detached(priority: .userInitiated) { StickerUpload.make(from: data) }.value
            guard let made else {
                app.showToast("Картинка слишком большая или не открылась", error: true)
                return
            }
            pending = made
        }
    }

    private func send(_ upload: StickerUpload, emoji: String) {
        uploading = true
        let client = app.connection.client
        Task {
            do {
                guard let token = await client.credentials?.accessToken else { throw URLError(.userAuthenticationRequired) }
                try await RestClient(rpcURL: client.url).addSticker(
                    setID: setID, emoji: emoji, data: upload.data, contentType: upload.contentType,
                    width: upload.width, height: upload.height, accessToken: token
                )
                apply(try await client.stickerSet(id: setID))
                app.showToast("Картинка добавлена")
            } catch {
                app.showToast(error is RpcError ? userMessage(for: error) : (error.localizedDescription.isEmpty ? "Не загрузилось" : error.localizedDescription), error: true)
            }
            uploading = false
        }
    }

    private func remove(_ s: StickerItem) {
        Task {
            do {
                apply(try await app.connection.client.removeSticker(s.id))
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func makeThumb(_ s: StickerItem) {
        Task {
            do {
                apply(try await app.connection.client.editStickerSet(setID, thumbStickerID: s.id))
                app.showToast("Обложка набора обновлена")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func rename() {
        let t = newTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, t != set?.title else { return }
        Task {
            do {
                apply(try await app.connection.client.editStickerSet(setID, title: t))
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func deleteSet() {
        Task {
            do {
                try await app.connection.client.deleteStickerSet(setID)
                app.stickers.forget(setID)
                app.showToast("Набор удалён", symbol: "trash")
                dismiss()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

/// A picture ready for `POST …/stickers`: PNG ≤ 512 px (iOS can't encode WebP), or a GIF as is.
struct StickerUpload: Identifiable {
    let id = UUID()
    var data: Data
    var contentType: String
    var width: Int
    var height: Int

    static let maxStatic = 512 * 1024
    static let maxGif = 1024 * 1024

    /// nil when it isn't a picture or can't be made small enough.
    static func make(from raw: Data) -> StickerUpload? {
        guard let image = UIImage(data: raw), image.size.width > 0, image.size.height > 0 else { return nil }
        let pxW = image.size.width * image.scale
        let pxH = image.size.height * image.scale
        // An animated GIF that already fits goes as is.
        if raw.starts(with: Array("GIF8".utf8)), raw.count <= maxGif, max(pxW, pxH) <= 512 {
            return StickerUpload(data: raw, contentType: "image/gif", width: Int(pxW), height: Int(pxH))
        }
        for edge in [512, 448, 384, 320, 256] as [CGFloat] {
            let k = min(1, edge / max(pxW, pxH))
            let size = CGSize(width: max(1, (pxW * k).rounded()), height: max(1, (pxH * k).rounded()))
            let format = UIGraphicsImageRendererFormat()
            format.scale = 1
            format.opaque = false
            let out = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
            if let png = out.pngData(), png.count <= maxStatic {
                return StickerUpload(data: png, contentType: "image/png", width: Int(size.width), height: Int(size.height))
            }
        }
        return nil
    }
}

/// «Какой эмодзи подходит?»: the emoji a new picture stands for (search, previews, the text of
/// custom emoji).
private struct StickerEmojiChooser: View {
    var onPick: (String) -> Void

    var body: some View {
        NavigationStack {
            EmojiPicker(onPick: onPick)
                .navigationTitle("Какой эмодзи подходит?")
                .navigationBarTitleDisplayMode(.inline)
        }
    }
}

/// A GIF pack in «Стикеры и эмодзи»: its icon, title and how many GIFs.
private struct MeGifPackRow: View {
    let pack: Cordice_V1_GifPack

    var body: some View {
        HStack(spacing: 12) {
            Group {
                if pack.hasThumbURL, let url = URL(string: pack.thumbURL) {
                    RemoteImage(url: url, animated: false, maxPixel: 120) { Rectangle().fill(Cd.n4) }
                } else {
                    Image(systemName: "photo.stack").foregroundStyle(Cd.inkFaint)
                }
            }
            .frame(width: 40, height: 40)
            .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text(pack.title).foregroundStyle(Cd.ink).lineLimit(1)
                Text("\(pack.count) GIF").font(.cdFootnote).foregroundStyle(Cd.inkFaint)
            }
        }
    }
}

/// One installed GIF pack: its GIFs, «Поделиться» (the crdc.xyz/addgifs link) and «Убрать из GIF».
private struct MeGifPackPage: View {
    let packID: Int64

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 3)

    var body: some View {
        let pack = app.stickers.gifPacks.first { $0.id == packID }
        List {
            if let pack {
                Section {
                    LazyVGrid(columns: Self.columns, spacing: 4) {
                        ForEach(pack.gifs.map(GifItem.init)) { g in
                            GifClipView(gif: g)
                                .frame(height: 90)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                        }
                    }
                    .padding(.vertical, 6)
                }
                .meRow()

                Section {
                    if let url = URL(string: pack.url), !pack.url.isEmpty {
                        ShareLink(item: url) {
                            Text("Поделиться ссылкой").foregroundStyle(Cd.accentInk)
                        }
                    }
                    Button {
                        Task {
                            do {
                                try await app.stickers.uninstallGifPack(pack.id)
                                dismiss()
                            } catch {
                                app.showToast(userMessage(for: error), error: true)
                            }
                        }
                    } label: {
                        Text("Убрать из GIF").foregroundStyle(Cd.danger)
                    }
                }
                .meRow()
            }
        }
        .meListStyle()
        .navigationTitle(pack?.title ?? "GIF-набор")
        .navigationBarTitleDisplayMode(.inline)
    }
}
