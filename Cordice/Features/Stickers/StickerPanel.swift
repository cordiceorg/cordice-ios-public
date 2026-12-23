import AVFoundation
import CordiceKit
import PhotosUI
import SwiftUI
import UIKit
import UniformTypeIdentifiers

// Layer 14: the composer's «😊» panel (Telegram): Эмодзи · Стикеры · GIF in the keyboard's place
// (`ChatEmojiPanel` sizes it). A search field in any tab brings the keyboard up; the panel is then a
// strip of results above it (`emojiSearchFocused`) and the tab bar hides.

enum ChatPanelTab: String, CaseIterable {
    case emoji
    case stickers
    case gifs

    var title: String {
        switch self {
        case .emoji: return "Эмодзи"
        case .stickers: return "Стикеры"
        case .gifs: return "GIF"
        }
    }
}

struct ChatMediaPanel: View {
    @Environment(AppModel.self) private var app
    let store: ChatStore
    /// A search field of the panel has the keyboard.
    var searching: Bool
    /// A sticker / GIF went out (the chat scrolls to the bottom).
    var onSent: () -> Void
    /// Long press on a sticker → its set.
    var onOpenSet: (Int64) -> Void
    @AppStorage("cordice.panel.tab") private var tabRaw = ChatPanelTab.emoji.rawValue

    /// The launch build has no stickers and GIF: emoji only.
    private var tab: ChatPanelTab {
        Launch.mvp ? .emoji : (ChatPanelTab(rawValue: tabRaw) ?? .emoji)
    }

    private var tabs: [ChatPanelTab] { Launch.mvp ? [.emoji] : ChatPanelTab.allCases }

    var body: some View {
        VStack(spacing: 0) {
            Group {
                switch tab {
                case .emoji:
                    ChatEmojiTab(store: store, searching: searching)
                case .stickers:
                    ChatStickersTab(onSend: sendSticker, onOpenSet: onOpenSet)
                case .gifs:
                    ChatGifsTab(onSend: sendGif)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            if !searching {
                tabBar
            }
        }
        .sensoryFeedback(.selection, trigger: tabRaw)
        .onAppear { if !Launch.mvp { app.stickers.loadIfNeeded() } }
    }

    /// The panel's only bottom bar (the emoji categories sit at the top of their tab): the three tabs
    /// and, on «Эмодзи», the «стёрка» at the end — like Telegram.
    private var tabBar: some View {
        HStack(spacing: 4) {
            ForEach(tabs, id: \.self) { t in
                let on = t == tab
                Button {
                    withAnimation(Cd.Motion.base) { tabRaw = t.rawValue }
                } label: {
                    Text(t.title)
                        .font(.onest(13.5, .semibold, relativeTo: .footnote))
                        .foregroundStyle(on ? Cd.ink : Cd.inkFaint)
                        .padding(.horizontal, 14)
                        .frame(height: 30)
                        .background(on ? Cd.n5 : Color.clear, in: Capsule())
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
        }
        .frame(maxWidth: .infinity)
        .overlay(alignment: .trailing) {
            if tab == .emoji {
                EmojiBackspaceKey { store.draft = store.draft.droppingLastGrapheme() }
                    .frame(width: 52)
                    .padding(.trailing, 4)
            }
        }
        .padding(.vertical, 4)
        .background(Cd.n3)
    }

    private func sendSticker(_ s: StickerItem) {
        store.sendSticker(s)
        app.stickers.noteSent(s)
        onSent()
    }

    private func sendGif(_ g: GifItem) {
        store.sendGif(g)
        app.stickers.noteSent(g)
        onSent()
    }
}

// MARK: - Эмодзи

/// The Twemoji picker, and my custom-emoji packs behind a strip of their icons under it: a custom
/// emoji goes into the text as its fallback emoji and becomes the picture once sent.
private struct ChatEmojiTab: View {
    @Environment(AppModel.self) private var app
    let store: ChatStore
    var searching: Bool
    /// nil — the Twemoji picker.
    @State private var setID: Int64?

    /// The same ~42 pt cells as the Twemoji grid, as many columns as fit.
    private static let columns = [GridItem(.adaptive(minimum: 42, maximum: 56), spacing: 0)]

    var body: some View {
        // The launch build has no custom emoji packs.
        let sets = Launch.mvp ? [] : app.stickers.emojiSets
        VStack(spacing: 0) {
            // My packs: a slim strip on top, so the panel keeps one bar at the bottom.
            if !sets.isEmpty && !searching {
                strip(sets)
            }
            if let set = sets.first(where: { $0.id == setID }) {
                customGrid(set)
            } else {
                // The «стёрка» is in the panel's bottom bar.
                EmojiPicker(onPick: { e in store.draft += e }, categoriesOnTop: true)
            }
        }
    }

    private func customGrid(_ set: StickerSetItem) -> some View {
        VStack(spacing: 0) {
            HStack {
                Text(set.title.uppercased())
                    .font(.onest(11.5, .bold, relativeTo: .caption2))
                    .tracking(0.5)
                    .foregroundStyle(Cd.inkFaint)
                    .lineLimit(1)
                Spacer(minLength: 8)
                Button {
                    store.draft = store.draft.droppingLastGrapheme()
                } label: {
                    Image(systemName: "delete.left")
                        .font(.system(size: 17, weight: .medium))
                        .foregroundStyle(Cd.inkMuted)
                        .frame(width: 40, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Стереть")
            }
            .padding(.leading, 12)
            .padding(.trailing, 4)
            .padding(.top, 4)
            ScrollView {
                LazyVGrid(columns: Self.columns, spacing: 2) {
                    ForEach(set.stickers) { s in
                        Button {
                            store.insertCustomEmoji(s)
                        } label: {
                            StickerImage(sticker: s, side: 30)
                                .frame(maxWidth: .infinity, minHeight: 42)
                                .contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 6)
                .padding(.bottom, 6)
            }
        }
    }

    private func strip(_ sets: [StickerSetItem]) -> some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                stripButton(on: setID == nil, label: "Эмодзи") {
                    EmojiImage("😀", size: 22)
                } action: {
                    setID = nil
                }
                ForEach(sets) { set in
                    stripButton(on: setID == set.id, label: set.title) {
                        StickerSetIcon(set: set, side: 24)
                    } action: {
                        setID = set.id
                    }
                }
            }
            .padding(.horizontal, 6)
        }
        .frame(height: 36)
    }

    private func stripButton<Icon: View>(on: Bool, label: String, @ViewBuilder icon: () -> Icon, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            icon()
                .frame(width: 40, height: 32)
                .background(on ? Cd.n5 : Color.clear, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
        .accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: - Стикеры

/// «Недавние», then every installed sticker pack (a strip of their icons to jump); search finds my
/// stickers by emoji and new packs (`stickers.searchSets`) with «Добавить». A tap sends at once.
private struct ChatStickersTab: View {
    @Environment(AppModel.self) private var app
    @Environment(\.emojiSearchFocused) private var searchBinding
    var onSend: (StickerItem) -> Void
    var onOpenSet: (Int64) -> Void
    @State private var query = ""
    @State private var found: [StickerSetItem] = []
    @State private var searchingSets = false
    @State private var adding: Set<Int64> = []
    @FocusState private var focused: Bool

    /// As many columns as fit the width (5 on a phone), each cell the same size.
    private static let columns = [GridItem(.adaptive(minimum: 68), spacing: 4)]

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        VStack(spacing: 0) {
            PanelSearchField(placeholder: "Найти стикеры", text: $query, focused: $focused)
            if trimmed.isEmpty {
                browse
            } else {
                results
            }
        }
        .onChange(of: focused) { _, now in searchBinding?.wrappedValue = now }
        .onDisappear { if focused { searchBinding?.wrappedValue = false } }
        .task(id: trimmed) { await searchSets() }
    }

    // Browsing

    @ViewBuilder
    private var browse: some View {
        let store = app.stickers
        if !store.loaded {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        } else if store.stickerSets.isEmpty && store.recent.isEmpty {
            VStack(spacing: 10) {
                Text("Стикеров пока нет")
                    .font(.cdSubhead)
                    .foregroundStyle(Cd.inkFaint)
                Button("Найти наборы") { app.push(.settings(.stickers)) }
                    .font(.cdSubhead.weight(.semibold))
                    .foregroundStyle(Cd.accentInk)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        } else {
            ScrollViewReader { proxy in
                // The packs' strip on top: the panel keeps one bar at the bottom (Эмодзи · Стикеры · GIF).
                VStack(spacing: 0) {
                    strip(proxy)
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 0) {
                            if !store.recent.isEmpty {
                                section(id: "recent", title: "Недавние", stickers: store.recent, setID: nil)
                            }
                            ForEach(store.stickerSets) { set in
                                section(id: "set-\(set.id)", title: set.title, stickers: set.stickers, setID: set.id)
                            }
                        }
                        .padding(.horizontal, 6)
                        .padding(.bottom, 6)
                    }
                }
            }
        }
    }

    private func section(id: String, title: String, stickers: [StickerItem], setID: Int64?) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                if let setID { onOpenSet(setID) }
            } label: {
                Text(title.uppercased())
                    .font(.onest(11.5, .bold, relativeTo: .caption2))
                    .tracking(0.5)
                    .foregroundStyle(Cd.inkFaint)
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.leading, 6)
                    .padding(.top, 10)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(setID == nil)
            .accessibilityAddTraits(.isHeader)
            LazyVGrid(columns: Self.columns, spacing: 4) {
                ForEach(stickers) { s in
                    cell(s)
                }
            }
        }
        .id(id)
    }

    private func cell(_ s: StickerItem) -> some View {
        Button {
            onSend(s)
        } label: {
            StickerImage(sticker: s, side: 60)
                .frame(maxWidth: .infinity)
                .frame(height: 66)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { onSend(s) } label: { Label("Отправить", systemImage: "paperplane") }
            Button { onOpenSet(s.setID) } label: { Label("Открыть набор", systemImage: "square.grid.2x2") }
        }
    }

    private func strip(_ proxy: ScrollViewProxy) -> some View {
        let store = app.stickers
        return ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 4) {
                if !store.recent.isEmpty {
                    Button {
                        withAnimation(Cd.Motion.panel) { proxy.scrollTo("recent", anchor: .top) }
                    } label: {
                        Image(systemName: "clock")
                            .font(.system(size: 17, weight: .medium))
                            .foregroundStyle(Cd.inkMuted)
                            .frame(width: 40, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Недавние")
                }
                ForEach(store.stickerSets) { set in
                    Button {
                        withAnimation(Cd.Motion.panel) { proxy.scrollTo("set-\(set.id)", anchor: .top) }
                    } label: {
                        StickerSetIcon(set: set, side: 26)
                            .frame(width: 40, height: 32)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel(set.title)
                }
                Button {
                    app.push(.settings(.stickers))
                } label: {
                    Image(systemName: "plus")
                        .font(.system(size: 16, weight: .semibold))
                        .foregroundStyle(Cd.inkMuted)
                        .frame(width: 40, height: 32)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Стикеры и эмодзи")
            }
            .padding(.horizontal, 6)
        }
        .frame(height: 38)
    }

    // Search

    /// My stickers whose emoji matches what was typed (an emoji, or text inside a set's title).
    private var mine: [StickerItem] {
        let q = trimmed
        let lower = q.lowercased()
        var out: [StickerItem] = []
        for set in app.stickers.stickerSets {
            if set.title.lowercased().contains(lower) {
                out += set.stickers
            } else {
                out += set.stickers.filter { !$0.emoji.isEmpty && (q.contains($0.emoji) || $0.emoji.contains(q)) }
            }
        }
        var seen = Set<Int64>()
        return out.filter { seen.insert($0.id).inserted }
    }

    private var results: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                let list = mine
                if !list.isEmpty {
                    LazyVGrid(columns: Self.columns, spacing: 4) {
                        ForEach(list) { s in cell(s) }
                    }
                }
                let fresh = found.filter { !app.stickers.isInstalled($0.id) }
                if !fresh.isEmpty {
                    Text("НОВЫЕ НАБОРЫ")
                        .font(.onest(11.5, .bold, relativeTo: .caption2))
                        .tracking(0.5)
                        .foregroundStyle(Cd.inkFaint)
                        .padding(.leading, 6)
                        .padding(.top, 4)
                    ForEach(fresh) { set in
                        StickerSetFoundRow(set: set, adding: adding.contains(set.id), open: { onOpenSet(set.id) }) {
                            add(set)
                        }
                    }
                }
                if list.isEmpty && fresh.isEmpty {
                    Group {
                        if searchingSets {
                            ProgressView()
                        } else {
                            Text("Ничего не нашлось")
                                .font(.cdSubhead)
                                .foregroundStyle(Cd.inkFaint)
                        }
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.top, 24)
                }
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 6)
        }
        .scrollDismissesKeyboard(.immediately)
    }

    private func searchSets() async {
        let q = trimmed
        guard !q.isEmpty else {
            found = []
            return
        }
        searchingSets = true
        try? await Task.sleep(nanoseconds: 300_000_000)
        guard !Task.isCancelled else { return }
        let list = (try? await app.connection.client.searchStickerSets(q, emoji: false)) ?? []
        guard !Task.isCancelled else { return }
        found = list
        searchingSets = false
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

/// A set found by search: icon, title, count, «Добавить».
struct StickerSetFoundRow: View {
    let set: StickerSetItem
    var adding: Bool
    var open: () -> Void
    var add: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: open) {
                HStack(spacing: 10) {
                    StickerSetIcon(set: set, side: 40)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(set.title)
                            .font(.cdSubhead.weight(.semibold))
                            .foregroundStyle(Cd.ink)
                            .lineLimit(1)
                        Text(set.countText)
                            .font(.cdFootnote)
                            .foregroundStyle(Cd.inkFaint)
                    }
                    Spacer(minLength: 0)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            Button(action: add) {
                ZStack {
                    Text("Добавить").opacity(adding ? 0 : 1)
                    if adding { ProgressView().controlSize(.small).tint(.white) }
                }
                .font(.onest(13.5, .semibold, relativeTo: .footnote))
                .foregroundStyle(.white)
                .padding(.horizontal, 14)
                .frame(height: 30)
                .background(Cd.accent, in: Capsule())
            }
            .buttonStyle(.plain)
            .disabled(adding)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
    }
}

// MARK: - GIF

/// The GIF tab. Empty search: «Мои GIF» (`gifs.getSaved`: what I sent, saved or uploaded; a tap
/// sends; «Загрузить GIF» takes a GIF or a short video, `POST /api/v1/gifs`), then Гифотека's
/// trending. Typing searches Гифотека (`gifs.search`), or my GIFs by title when the catalog is not
/// connected. A catalog GIF is copied to our server first (`gifs.import`). Long press: «Удалить из
/// моих», «Опубликовать в Гифотеке» on my own uploads, «Пожаловаться» on catalog GIFs.
private struct ChatGifsTab: View {
    @Environment(AppModel.self) private var app
    @Environment(\.emojiSearchFocused) private var searchBinding
    var onSend: (GifItem) -> Void
    @State private var showPhotos = false
    @State private var photoItem: PhotosPickerItem?
    @State private var showFiles = false
    @State private var uploading = false
    @State private var query = ""
    @State private var found: (query: String, gifs: [CatalogGifItem])?
    @State private var searchFailed = false
    @State private var importing: String?
    @State private var publishing: GifItem?
    @State private var reporting: String?
    @FocusState private var focused: Bool

    private static let columns = Array(repeating: GridItem(.flexible(), spacing: 4), count: 2)

    private var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    private var catalogOn: Bool { app.stickers.catalog?.enabled == true }

    var body: some View {
        let store = app.stickers
        VStack(spacing: 0) {
            PanelSearchField(placeholder: catalogOn ? "Найти GIF в Гифотеке" : "Найти в моих GIF", text: $query, focused: $focused)
            if trimmed.isEmpty { uploadBar }
            Group {
                if !trimmed.isEmpty && catalogOn {
                    searchResults
                } else {
                    let mine = trimmed.isEmpty ? store.savedGifs : store.savedGifs.filter { ($0.title ?? "").localizedCaseInsensitiveContains(trimmed) }
                    if !store.gifsLoaded && mine.isEmpty && store.trending.isEmpty {
                        if store.gifsFailed {
                            message("GIF не загрузились")
                        } else {
                            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                        }
                    } else if mine.isEmpty && (store.trending.isEmpty || !trimmed.isEmpty) && (!trimmed.isEmpty || store.gifPacks.allSatisfy { $0.gifs.isEmpty }) {
                        message(trimmed.isEmpty ? "Здесь будут ваши GIF. Отправьте GIF из галереи или нажмите «Сохранить GIF» на чужом." : "Ничего не нашлось")
                    } else {
                        ScrollView {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                if !mine.isEmpty {
                                    if catalogOn || !store.gifPacks.isEmpty { header("Мои GIF") }
                                    LazyVGrid(columns: Self.columns, spacing: 4) {
                                        ForEach(mine) { g in cell(g) }
                                    }
                                }
                                // Installed GIF packs, in my order («Стикеры и эмодзи → GIF-наборы»).
                                if trimmed.isEmpty {
                                    ForEach(store.gifPacks.filter { !$0.gifs.isEmpty }, id: \.id) { pack in
                                        header(pack.title)
                                        LazyVGrid(columns: Self.columns, spacing: 4) {
                                            ForEach(pack.gifs.map(GifItem.init)) { g in cell(g, saved: false) }
                                        }
                                    }
                                }
                                if catalogOn && trimmed.isEmpty && !store.trending.isEmpty {
                                    header("Популярное в Гифотеке")
                                    LazyVGrid(columns: Self.columns, spacing: 4) {
                                        ForEach(store.trending) { g in catalogCell(g) }
                                    }
                                }
                            }
                            .padding(.horizontal, 6)
                            .padding(.bottom, 6)
                        }
                    }
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            attribution
        }
        .task {
            await app.stickers.loadSavedGifs()
            await app.stickers.loadCatalog()
            await app.stickers.loadGifPacks()
        }
        .task(id: trimmed) { await search() }
        .onChange(of: focused) { _, now in searchBinding?.wrappedValue = now }
        .onDisappear { if focused { searchBinding?.wrappedValue = false } }
        .photosPicker(isPresented: $showPhotos, selection: $photoItem, matching: .any(of: [.images, .videos]))
        .onChange(of: photoItem) { _, item in
            if let item { picked(item) }
        }
        .fileImporter(isPresented: $showFiles, allowedContentTypes: [.gif, .mpeg4Movie, .quickTimeMovie]) { result in
            guard case .success(let url) = result else { return }
            pickedFile(url)
        }
        .sheet(item: $publishing) { g in
            PublishGifSheet(gif: g, catalog: app.stickers.catalog)
        }
        .sheet(isPresented: Binding(get: { reporting != nil }, set: { if !$0 { reporting = nil } })) {
            if let id = reporting { ReportGifSheet(catalogID: id) }
        }
    }

    @ViewBuilder private var searchResults: some View {
        if searchFailed {
            message("Гифотека не отвечает. Попробуйте позже.")
        } else if let found, found.query == trimmed {
            if found.gifs.isEmpty {
                message("Ничего не нашлось")
            } else {
                ScrollView {
                    LazyVGrid(columns: Self.columns, spacing: 4) {
                        ForEach(found.gifs) { g in catalogCell(g) }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 6)
                }
            }
        } else {
            ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    @ViewBuilder private var attribution: some View {
        if catalogOn, let info = app.stickers.catalog {
            HStack(spacing: 4) {
                Text("GIF из \(info.name) ·")
                if let rules = info.rulesURL {
                    Link("Правила", destination: rules)
                }
            }
            .font(.cdCaption)
            .foregroundStyle(Cd.inkFaint)
            .padding(.vertical, 4)
        }
    }

    private func header(_ text: String) -> some View {
        Text(text.uppercased())
            .font(.system(size: 11.5, weight: .bold))
            .foregroundStyle(Cd.inkFaint)
            .padding(.leading, 6)
            .padding(.top, 10)
            .padding(.bottom, 4)
    }

    private func search() async {
        guard catalogOn, !trimmed.isEmpty else { return }
        let q = trimmed
        try? await Task.sleep(for: .milliseconds(300))
        guard !Task.isCancelled else { return }
        searchFailed = false
        do {
            let page = try await app.connection.client.searchGifs(q)
            if !Task.isCancelled { found = (q, page.gifs) }
        } catch {
            if !Task.isCancelled { searchFailed = true }
        }
    }

    private var uploadBar: some View {
        Menu {
            Button { showPhotos = true } label: { Label("Из галереи", systemImage: "photo.on.rectangle") }
            Button { showFiles = true } label: { Label("Из файлов", systemImage: "folder") }
        } label: {
            HStack(spacing: 8) {
                if uploading {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 15, weight: .semibold))
                }
                Text(uploading ? "Загружаем…" : "Загрузить GIF")
                    .font(.cdCallout.weight(.semibold))
            }
            .foregroundStyle(Cd.accentInk)
            .frame(maxWidth: .infinity)
            .frame(height: 38)
            .background(Cd.n4, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .contentShape(Rectangle())
        }
        .disabled(uploading)
        .padding(.horizontal, 10)
        .padding(.vertical, 2)
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(.cdSubhead)
            .foregroundStyle(Cd.inkFaint)
            .multilineTextAlignment(.center)
            .padding(.horizontal, 24)
            .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    /// `saved`: one of «Мои GIF» (it can be removed from them); a pack's GIF can't.
    private func cell(_ g: GifItem, saved: Bool = true) -> some View {
        Button {
            onSend(g)
        } label: {
            GifClipView(gif: g)
                .frame(maxWidth: .infinity)
                .frame(height: 104)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .contextMenu {
            Button { onSend(g) } label: { Label("Отправить", systemImage: "paperplane") }
            if catalogOn && g.mine && g.catalogID == nil {
                Button { publishing = g } label: { Label("Опубликовать в Гифотеке", systemImage: "square.and.arrow.up.on.square") }
            }
            if catalogOn, let id = g.catalogID, !g.mine {
                Button { reporting = id } label: { Label("Пожаловаться", systemImage: "flag") }
            }
            if saved {
                Button(role: .destructive) {
                    remove(g)
                } label: {
                    Label("Удалить из моих", systemImage: "trash")
                }
            }
        }
    }

    private func catalogCell(_ g: CatalogGifItem) -> some View {
        Button {
            send(g)
        } label: {
            GifClipView(gif: g.clip)
                .frame(maxWidth: .infinity)
                .frame(height: 104)
                .overlay(alignment: .bottomTrailing) {
                    if g.aiGenerated {
                        Text("ИИ")
                            .font(.system(size: 10, weight: .bold))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 4)
                            .background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 4))
                            .padding(4)
                    }
                }
                .overlay {
                    if importing == g.catalogID { ProgressView().tint(.white) }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(importing != nil)
        .accessibilityLabel(g.title.isEmpty ? "GIF из Гифотеки" : "GIF «\(g.title)»")
        .contextMenu {
            Button { send(g) } label: { Label("Отправить", systemImage: "paperplane") }
            Button { reporting = g.catalogID } label: { Label("Пожаловаться", systemImage: "flag") }
            if let page = g.pageURL {
                Link(destination: page) { Label("Открыть в Гифотеке", systemImage: "safari") }
            }
        }
    }

    private func send(_ g: CatalogGifItem) {
        guard importing == nil else { return }
        importing = g.catalogID
        Task {
            do {
                onSend(try await app.connection.client.importGif(g.catalogID))
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
            importing = nil
        }
    }

    private func remove(_ g: GifItem) {
        Task {
            do {
                try await app.stickers.removeSaved(g)
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    // Upload

    private func picked(_ item: PhotosPickerItem) {
        photoItem = nil
        uploading = true
        Task {
            let types = item.supportedContentTypes
            var prepared: GifUpload?
            if types.contains(where: { $0.conforms(to: .gif) }) {
                if let data = try? await item.loadTransferable(type: Data.self) {
                    prepared = GifUpload.gif(data)
                }
            } else if types.contains(where: { $0.conforms(to: .movie) }) {
                if let movie = try? await item.loadTransferable(type: ChatPickedMovie.self) {
                    prepared = await GifUpload.video(movie.url)
                }
            } else {
                uploading = false
                app.showToast("Выберите GIF или видео", error: true)
                return
            }
            await upload(prepared)
        }
    }

    private func pickedFile(_ url: URL) {
        uploading = true
        Task {
            let prepared = await GifUpload.file(url)
            await upload(prepared)
        }
    }

    private func upload(_ prepared: GifUpload?) async {
        guard let prepared else {
            uploading = false
            app.showToast("Нужен GIF или видео до 8 МБ", error: true)
            return
        }
        let client = app.connection.client
        do {
            guard let token = await client.credentials?.accessToken else { throw URLError(.userAuthenticationRequired) }
            let gif = try await RestClient(rpcURL: client.url).uploadGif(
                data: prepared.data, contentType: prepared.contentType,
                width: prepared.width, height: prepared.height, accessToken: token
            )
            app.stickers.addSaved(gif)
            app.showToast("GIF добавлен в «Мои GIF»")
        } catch {
            app.showToast(error is RpcError ? userMessage(for: error) : (error.localizedDescription.isEmpty ? "Не загрузилось" : error.localizedDescription), error: true)
        }
        uploading = false
    }
}

/// «Опубликовать в Гифотеке»: title, tags, marks, my name or not, and the catalog's terms.
private struct PublishGifSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let gif: GifItem
    let catalog: GifCatalogInfo?
    @State private var title = ""
    @State private var tags = ""
    @State private var nsfw = false
    @State private var ai = false
    @State private var showName = false
    @State private var accept = false
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Название", text: $title)
                    TextField("Теги через запятую: кот, en:cat", text: $tags)
                        .textInputAutocapitalization(.never)
                } footer: {
                    Text("Гифотека — открытый каталог GIF со своими правилами. Опубликованный GIF смогут найти и отправить все.")
                }
                Section {
                    Toggle("18+ (без откровенных сцен)", isOn: $nsfw)
                    Toggle("Создано нейросетью", isOn: $ai)
                    Toggle("Подписать моим именем", isOn: $showName)
                }
                Section {
                    Toggle("У меня есть права на этот GIF, я принимаю условия и правила Гифотеки и разрешаю хранить копии GIF в переписке", isOn: $accept)
                    if let terms = catalog?.termsURL { Link("Условия Гифотеки", destination: terms) }
                    if let rules = catalog?.rulesURL { Link("Правила Гифотеки", destination: rules) }
                }
            }
            .navigationTitle("В Гифотеку")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Опубликовать") { publish() }.disabled(!accept || busy)
                }
            }
            .onAppear { title = gif.title ?? "" }
        }
    }

    private func publish() {
        busy = true
        Task {
            do {
                let tagList = tags.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
                let r = try await app.connection.client.publishGif(
                    gif.id, title: title.trimmingCharacters(in: .whitespacesAndNewlines), tags: tagList,
                    nsfw: nsfw, aiGenerated: ai, showName: showName, acceptTerms: accept
                )
                app.stickers.published(gifID: gif.id, catalogID: r.catalogID)
                app.showToast(r.pending ? "Отправлено в Гифотеку — появится после проверки" : "Опубликовано в Гифотеке")
                dismiss()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
            busy = false
        }
    }
}

/// «Пожаловаться» on a catalog GIF: a reason and an optional comment, to Гифотека's moderators.
private struct ReportGifSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let catalogID: String
    @State private var reason: String?
    @State private var comment = ""
    @State private var busy = false

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    ForEach(gifReportReasons) { r in
                        Button {
                            reason = r.code
                        } label: {
                            HStack {
                                Text(r.label).foregroundStyle(Cd.ink)
                                Spacer()
                                if reason == r.code { Image(systemName: "checkmark").foregroundStyle(Cd.accentInk) }
                            }
                        }
                    }
                } footer: {
                    Text("Жалоба уйдёт модераторам Гифотеки. Автор не узнает, кто пожаловался.")
                }
                Section {
                    TextField("Комментарий (необязательно)", text: $comment, axis: .vertical)
                }
            }
            .navigationTitle("Пожаловаться")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Отправить") { send() }.disabled(reason == nil || busy)
                }
            }
        }
    }

    private func send() {
        guard let reason else { return }
        busy = true
        Task {
            do {
                let text = comment.trimmingCharacters(in: .whitespacesAndNewlines)
                try await app.connection.client.reportGif(catalogID, reason: reason, comment: text.isEmpty ? nil : String(text.prefix(1000)))
                app.showToast("Спасибо, модераторы Гифотеки посмотрят")
                dismiss()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
            busy = false
        }
    }
}

/// A file ready for `POST /api/v1/gifs`: a GIF as is, an MP4 as is when it fits, any other video
/// (the gallery's MOV) re-encoded to MP4 and cut to 30 s.
struct GifUpload {
    var data: Data
    var contentType: String
    var width: Int?
    var height: Int?

    static let maxBytes = 8 * 1024 * 1024
    static let maxSeconds: Double = 30

    static func gif(_ data: Data) -> GifUpload? {
        guard data.starts(with: Array("GIF8".utf8)), data.count <= maxBytes else { return nil }
        let image = UIImage(data: data)
        let w = image.map { Int($0.size.width * $0.scale) }
        let h = image.map { Int($0.size.height * $0.scale) }
        return GifUpload(data: data, contentType: "image/gif", width: w, height: h)
    }

    /// A file from the Files picker (security-scoped): a GIF or a video.
    static func file(_ picked: URL) async -> GifUpload? {
        let scoped = picked.startAccessingSecurityScopedResource()
        defer { if scoped { picked.stopAccessingSecurityScopedResource() } }
        let target = ChatMediaPrep.tempURL(ext: picked.pathExtension.isEmpty ? "bin" : picked.pathExtension)
        guard (try? FileManager.default.copyItem(at: picked, to: target)) != nil else { return nil }
        if let head = try? FileHandle(forReadingFrom: target), let first = try? head.read(upToCount: 4) {
            try? head.close()
            if first.starts(with: Array("GIF8".utf8)) {
                guard let data = try? Data(contentsOf: target) else { return nil }
                return gif(data)
            }
        }
        return await video(target)
    }

    /// A video: sent as is when it is an MP4 that already fits, else made into one.
    static func video(_ url: URL) async -> GifUpload? {
        let asset = AVURLAsset(url: url)
        let seconds = (try? await asset.load(.duration)).map(CMTimeGetSeconds) ?? 0
        var width: Int?
        var height: Int?
        if let track = try? await asset.loadTracks(withMediaType: .video).first,
           let size = try? await track.load(.naturalSize) {
            let transform = (try? await track.load(.preferredTransform)) ?? .identity
            let r = CGRect(origin: .zero, size: size).applying(transform)
            width = Int(abs(r.width).rounded())
            height = Int(abs(r.height).rounded())
        }
        let bytes = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? Int.max
        if url.pathExtension.lowercased() == "mp4", seconds > 0, seconds <= maxSeconds, bytes <= maxBytes,
           let data = try? Data(contentsOf: url) {
            return GifUpload(data: data, contentType: "video/mp4", width: width, height: height)
        }
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset960x540) else { return nil }
        export.timeRange = CMTimeRange(
            start: .zero,
            duration: CMTime(seconds: seconds > 0 ? min(seconds, maxSeconds) : maxSeconds, preferredTimescale: 600)
        )
        let out = ChatMediaPrep.tempURL(ext: "mp4")
        do {
            try await export.export(to: out, as: .mp4)
        } catch {
            return nil
        }
        guard let data = try? Data(contentsOf: out), data.count <= maxBytes else { return nil }
        return GifUpload(data: data, contentType: "video/mp4", width: width, height: height)
    }
}

// MARK: - Shared

/// The search field at the top of the sticker tab (same look as the emoji picker's).
private struct PanelSearchField: View {
    var placeholder: String
    @Binding var text: String
    var focused: FocusState<Bool>.Binding

    var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(Cd.inkFaint)
            TextField(placeholder, text: $text)
                .focused(focused)
                .font(.cdCallout)
                .foregroundStyle(Cd.ink)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !text.isEmpty {
                Button {
                    text = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Cd.inkFaint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Очистить")
            }
        }
        .padding(.horizontal, 12)
        .frame(height: 38)
        .background(Cd.n4, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
    }
}
