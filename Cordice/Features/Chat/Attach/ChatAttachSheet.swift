import CordiceKit
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// The tabs of the attach sheet, left to right (Telegram: Галерея · Файл · Локация · Опрос · Аудио).
enum ChatAttachTab: String, CaseIterable, Identifiable {
    case gallery, file, location, poll, audio

    var id: String { rawValue }

    var title: String {
        switch self {
        case .gallery: return "Галерея"
        case .file: return "Файл"
        case .location: return "Локация"
        case .poll: return "Опрос"
        case .audio: return "Аудио"
        }
    }

    func symbol(selected: Bool) -> String {
        switch self {
        case .gallery: return selected ? "photo.fill.on.rectangle.fill" : "photo.on.rectangle"
        case .file: return selected ? "doc.fill" : "doc"
        case .location: return selected ? "mappin.circle.fill" : "mappin.circle"
        case .poll: return "chart.bar.xaxis"
        case .audio: return selected ? "music.note.list" : "music.note"
        }
    }
}

/// «+» in the composer: a sheet up to half the screen (pulls up to full) with a grabber, a header
/// (× · title · search) and a floating glass tab bar at the bottom; switching tabs keeps it open.
/// The composer sends what it hands back (it owns the reply, the draft and the upload).
struct ChatAttachSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    /// The draft goes along as the caption (as with the system picker before).
    var initialCaption: String
    var allowPoll: Bool
    var onSendMedia: ([ChatPickedItem], String, Bool) -> Void
    var onSendFile: (URL, MediaKind) -> Void
    var onSendLocation: (SharedLocation) -> Void
    /// Closes the sheet and opens «Новый опрос».
    var onPoll: () -> Void
    /// Paperclip bots this chat allows (Telegram's attachment menu bots): after the built-in tabs.
    var bots: [AttachMenuBot] = []
    /// Closes the sheet and opens that bot's Mini App in this chat.
    var onBot: (AttachMenuBot) -> Void = { _ in }

    @State private var tab: ChatAttachTab = .gallery
    @State private var detent: PresentationDetent = .medium
    @State private var library = ChatPhotoLibrary()
    @State private var picked: [String] = []
    @State private var caption = ""
    @State private var searching = false
    @State private var query = ""
    @State private var preSend: ChatPreSendBatch?
    @State private var exporting = false
    @State private var showSystemPhotos = false
    @State private var systemItems: [PhotosPickerItem] = []
    @State private var importing = false
    /// Read in the importer's completion: its binding may clear `importing` first.
    @State private var importKind: MediaKind = .file
    @State private var showScanner = false
    @State private var showCamera = false
    @FocusState private var searchFocused: Bool

    private var tabs: [ChatAttachTab] {
        ChatAttachTab.allCases.filter { $0 != .poll || allowPoll }
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        .safeAreaInset(edge: .bottom, spacing: 0) { bottomBar }
        .overlay {
            if exporting && picked.isEmpty {
                ProgressView().tint(Cd.ink).padding(18).cdGlass(Circle())
            }
        }
        .presentationBackground(Cd.n1)
        .presentationDetents([.medium, .large], selection: $detent)
        .presentationDragIndicator(.visible)
        .onAppear { caption = initialCaption }
        .onChange(of: tab) { _, _ in
            searching = false
            query = ""
        }
        .photosPicker(isPresented: $showSystemPhotos, selection: $systemItems, maxSelectionCount: 10, selectionBehavior: .ordered, matching: .any(of: [.images, .videos]))
        .onChange(of: systemItems) { _, items in
            if !items.isEmpty { loadSystem(items) }
        }
        .fileImporter(isPresented: $importing, allowedContentTypes: importKind == .audio ? [.audio] : [.item]) { result in
            guard case .success(let url) = result else { return }
            sendFile(url, kind: importKind)
        }
        .fullScreenCover(isPresented: $showScanner) {
            ChatDocumentScanner { url in
                showScanner = false
                if let url { sendFile(url, kind: .file) }
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(isPresented: $showCamera) {
            ChatCameraPicker { item in
                showCamera = false
                if let item { preSend = ChatPreSendBatch(items: [item]) }
            }
            .ignoresSafeArea()
        }
        .fullScreenCover(item: $preSend) { batch in
            ChatPreSendView(batch: batch, initialCaption: caption) { items, text, compress in
                preSend = nil
                onSendMedia(items, text, compress)
                dismiss()
            }
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            GlassIconButton(symbol: "xmark", label: "Закрыть", size: 40) { dismiss() }
            Spacer(minLength: 0)
            if searching {
                searchField
            } else {
                title
                Spacer(minLength: 0)
            }
            if tab == .gallery || searching {
                // Keeps the title centred (as wide as the button on the left).
                Color.clear.frame(width: searching ? 0 : 40, height: 40)
            } else {
                GlassIconButton(symbol: "magnifyingglass", label: "Поиск", size: 40) {
                    searching = true
                    searchFocused = true
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 8)
        .animation(Cd.Motion.base, value: searching)
    }

    @ViewBuilder
    private var title: some View {
        if tab == .gallery, library.access.canRead, library.albums.count > 1 {
            Menu {
                Picker("Альбом", selection: Binding(get: { library.album?.id }, set: { id in
                    if let a = library.albums.first(where: { $0.id == id }) { library.select(a) }
                })) {
                    ForEach(library.albums) { a in
                        Text("\(a.title) · \(a.count)").tag(Optional(a.id))
                    }
                }
            } label: {
                HStack(spacing: 5) {
                    Text(library.album?.title ?? "Недавние")
                        .font(.onest(17, .semibold, relativeTo: .headline))
                        .foregroundStyle(Cd.ink)
                        .lineLimit(1)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Cd.inkFaint)
                }
                .contentShape(Rectangle())
            }
            .accessibilityLabel("Альбом: \(library.album?.title ?? "Недавние")")
        } else {
            Text(tab == .gallery ? "Недавние" : tab.title)
                .font(.onest(17, .semibold, relativeTo: .headline))
                .foregroundStyle(Cd.ink)
                .accessibilityAddTraits(.isHeader)
        }
    }

    private var searchField: some View {
        HStack(spacing: 8) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(Cd.inkFaint)
            TextField(tab == .location ? "Найти место или адрес" : "Найти по имени", text: $query)
                .font(.cdBody)
                .foregroundStyle(Cd.ink)
                .tint(Cd.accent)
                .focused($searchFocused)
                .submitLabel(.search)
                .autocorrectionDisabled()
            Button("Отмена") {
                searching = false
                query = ""
            }
            .font(.onest(15, .medium, relativeTo: .subheadline))
            .foregroundStyle(Cd.accentInk)
        }
        .padding(.leading, 14)
        .padding(.trailing, 12)
        .frame(height: 40)
        .cdGlassCapsule()
        .transition(.opacity)
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        switch tab {
        case .gallery:
            ChatAttachGallery(library: library, picked: $picked, cameraPaused: showCamera || preSend != nil) {
                showCamera = true
            } onOpen: { id in
                openPreview(from: id)
            } onSystemPicker: {
                showSystemPhotos = true
            }
        case .file, .audio:
            ChatAttachFiles(audio: tab == .audio, query: query) {
                showSystemPhotos = true
            } onFiles: {
                importKind = tab == .audio ? .audio : .file
                importing = true
            } onScan: {
                showScanner = true
            } onRecent: { url, kind in
                sendFile(url, kind: kind)
            }
        case .location:
            ChatAttachLocation(query: query, searching: searching) { place in
                onSendLocation(place)
                dismiss()
            } onSearchDone: {
                searching = false
                query = ""
            }
        case .poll:
            Color.clear
        }
    }

    // MARK: Bottom bar

    @ViewBuilder
    private var bottomBar: some View {
        Group {
            if tab == .gallery && !picked.isEmpty {
                sendBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if !searchFocused {
                tabBar
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .animation(Cd.Motion.panel, value: picked.isEmpty)
    }

    @Namespace private var tabPill

    private var tabBar: some View {
        HStack(spacing: 0) {
            ForEach(tabs) { t in
                let on = t == tab
                Button {
                    if t == .poll {
                        onPoll()
                    } else {
                        withAnimation(Cd.Motion.bouncy) { tab = t }
                    }
                } label: {
                    VStack(spacing: 3) {
                        Image(systemName: t.symbol(selected: on))
                            .font(.system(size: 19, weight: .semibold))
                            .frame(height: 24)
                        Text(t.title)
                            .font(.onest(11, .semibold, relativeTo: .caption2))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(on ? Cd.accentInk : Cd.ink)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .background {
                        if on {
                            Capsule()
                                .fill(Cd.ink.opacity(0.09))
                                .matchedGeometryEffect(id: "pill", in: tabPill)
                        }
                    }
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(t.title)
                .accessibilityAddTraits(on ? .isSelected : [])
            }
            // Paperclip bots: the bot's avatar opens its Mini App (Telegram's attachment menu).
            ForEach(bots.prefix(3)) { b in
                Button {
                    onBot(b)
                } label: {
                    VStack(spacing: 3) {
                        ZStack {
                            Circle().fill(Cd.accent)
                            if let s = b.avatarURL, let url = URL(string: s) {
                                AsyncImage(url: url) { img in img.resizable().scaledToFill() } placeholder: { Color.clear }
                                    .clipShape(Circle())
                            } else {
                                Text(String(b.name.trimmingCharacters(in: .whitespaces).prefix(1)).uppercased())
                                    .font(.onest(11, .bold, relativeTo: .caption2))
                                    .foregroundStyle(.white)
                            }
                        }
                        .frame(width: 24, height: 24)
                        Text(b.name)
                            .font(.onest(11, .semibold, relativeTo: .caption2))
                            .lineLimit(1)
                            .minimumScaleFactor(0.8)
                    }
                    .foregroundStyle(Cd.ink)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 7)
                    .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(b.name), мини-приложение")
            }
        }
        .padding(5)
        .cdGlassCapsule()
        .sensoryFeedback(.selection, trigger: tab)
    }

    /// Photos picked in the grid: the caption and «send» take the tab bar's place (Telegram).
    private var sendBar: some View {
        HStack(spacing: 8) {
            TextField("Подпись", text: $caption, axis: .vertical)
                .lineLimit(1...4)
                .font(.cdBody)
                .foregroundStyle(Cd.ink)
                .tint(Cd.accent)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .frame(minHeight: 48)
                .cdGlass(RoundedRectangle(cornerRadius: 24, style: .continuous))
            Button {
                sendPicked()
            } label: {
                ZStack {
                    if exporting {
                        ProgressView().tint(.white)
                    } else {
                        Image(systemName: "arrow.up")
                            .font(.system(size: 18, weight: .bold))
                            .foregroundStyle(.white)
                    }
                }
                .frame(width: 48, height: 48)
                .overlay(alignment: .topTrailing) {
                    Text("\(picked.count)")
                        .font(.onest(12, .bold, relativeTo: .caption2))
                        .monospacedDigit()
                        .foregroundStyle(Cd.accentInk)
                        .padding(.horizontal, 6)
                        .frame(minWidth: 20, minHeight: 20)
                        .background(Color.white, in: Capsule())
                        .offset(x: 4, y: -4)
                }
                .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .cdGlass(Circle(), tint: Cd.accent, interactive: true)
            .disabled(exporting)
            .accessibilityLabel("Отправить: \(picked.count)")
        }
    }

    // MARK: Actions

    private func sendPicked() {
        guard !exporting else { return }
        exporting = true
        Task {
            let items = await library.export(picked)
            exporting = false
            guard !items.isEmpty else {
                app.showToast("Не получилось открыть выбранное", error: true)
                return
            }
            onSendMedia(items, caption, true)
            dismiss()
        }
    }

    /// A tap on a photo: it and the rest of the selection open large in «Перед отправкой».
    private func openPreview(from id: String) {
        guard !exporting else { return }
        let ids = picked.contains(id) ? [id] + picked.filter { $0 != id } : [id]
        exporting = true
        Task {
            let items = await library.export(ids)
            exporting = false
            if items.isEmpty {
                app.showToast("Не получилось открыть фото", error: true)
            } else {
                preSend = ChatPreSendBatch(items: items)
            }
        }
    }

    private func loadSystem(_ items: [PhotosPickerItem]) {
        exporting = true
        Task {
            let loaded = await ChatPhotoLibrary.load(items)
            systemItems = []
            exporting = false
            if loaded.isEmpty {
                app.showToast("Не получилось открыть выбранное", error: true)
            } else {
                preSend = ChatPreSendBatch(items: loaded)
            }
        }
    }

    private func sendFile(_ url: URL, kind: MediaKind) {
        onSendFile(url, kind)
        dismiss()
    }
}
