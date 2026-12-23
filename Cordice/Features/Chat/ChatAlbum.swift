import CordiceKit
import PhotosUI
import SwiftUI
import UIKit

// Layer 20: albums (web `AlbumActions.tsx`, Android `AlbumUi.kt`). One photo of an album has its own
// actions (a long press): reply to it or to an area of it, save, forward just it, drop it from my
// album; a sent album can be edited — photos removed, added, reordered, the caption changed. The
// viewer selects an area of a photo to quote, and a quote of an area opens the photo zoomed into it.

enum ChatAlbumLimits {
    /// The most photos one album holds (the server's limit).
    static let max = 10
}

/// How many photos each row of an album shows (rows of two and three, like Telegram).
func albumRows(_ n: Int) -> [Int] {
    switch n {
    case 0, 1: return [n]
    case 2: return [2]
    case 3: return [1, 2]
    case 4: return [2, 2]
    default:
        let threes = (n - 2 * ((3 - n % 3) % 3)) / 3
        let twos = (n - threes * 3) / 2
        return Array(repeating: 2, count: twos) + Array(repeating: 3, count: threes)
    }
}

/// The photos of a message as the viewer pages them: an album, or its one photo.
func photosOf(_ m: ChatMessage) -> [MediaRef] {
    m.album.isEmpty ? [m.media].compactMap { $0 } : m.album
}

/// What one photo of an album can be asked to do (its long-press menu).
enum ChatAlbumAction {
    case reply, selectArea, save, forward, edit, drop
}

/// The album in a bubble: a tap opens the photo, a long press its own menu. Telegram's mosaic in
/// short: the whole grid is as wide as one photo would be; each row is as tall as its photos'
/// proportions make it (within limits), and each photo as wide as its share of the row. Every size
/// comes from the message, so nothing changes when the pictures load.
struct ChatAlbumGrid: View {
    let message: ChatMessage
    var width: CGFloat = ChatVisualMedia.maxWidth
    var radius: CGFloat
    var mine: Bool
    var open: (Int) -> Void
    var act: (ChatAlbumAction, Int) -> Void

    static let gap: CGFloat = 2

    /// A photo's width / height, from the message (a square when unknown), kept sane.
    static func ratio(_ m: MediaRef) -> CGFloat {
        guard m.width > 0, m.height > 0 else { return 1 }
        return min(2.5, max(0.5, CGFloat(m.width) / CGFloat(m.height)))
    }

    /// The photos' widths in a row of `total`: shares by proportion, the last one takes what
    /// rounding left, so the row is exactly `total`.
    static func widths(_ ratios: [CGFloat], total: CGFloat) -> [CGFloat] {
        let room = total - gap * CGFloat(max(0, ratios.count - 1))
        let sum = max(0.01, ratios.reduce(0, +))
        var out: [CGFloat] = []
        var used: CGFloat = 0
        for (k, r) in ratios.enumerated() {
            let w: CGFloat = k == ratios.count - 1 ? room - used : (room * r / sum).rounded(.down)
            out.append(max(1, w))
            used += w
        }
        return out
    }

    /// A row's height: as tall as its photos' proportions make it, 70…¾ of the width.
    static func rowHeight(_ ratios: [CGFloat], total: CGFloat) -> CGFloat {
        let room = total - gap * CGFloat(max(0, ratios.count - 1))
        let sum = max(0.01, ratios.reduce(0, +))
        return min(total * 0.75, max(70, (room / sum).rounded()))
    }

    var body: some View {
        let rows = albumRows(message.album.count)
        VStack(spacing: Self.gap) {
            ForEach(Array(rows.enumerated()), id: \.offset) { r, inRow in
                let start = rows.prefix(r).reduce(0, +)
                let indices = Array(start..<min(start + inRow, message.album.count))
                let ratios = indices.map { Self.ratio(message.album[$0]) }
                let widths = Self.widths(ratios, total: width)
                let height = Self.rowHeight(ratios, total: width)
                HStack(spacing: Self.gap) {
                    ForEach(Array(indices.enumerated()), id: \.element) { k, i in
                        tile(i)
                            .frame(width: widths[k], height: height)
                            .clipped()
                    }
                }
            }
        }
        .frame(width: width)
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }

    private func tile(_ i: Int) -> some View {
        let media = message.album[i]
        let n = message.album.count
        return ZStack {
            Rectangle().fill(Cd.n4)
            if media.isMovie { ChatVideoThumbnail(media: media) } else { MediaImage(media: media, auto: true) }
            if media.isMovie {
                Image(systemName: "play.fill")
                    .font(.system(size: 14, weight: .bold))
                    .foregroundStyle(.white)
                    .frame(width: 34, height: 34)
                    .background(Color.black.opacity(0.5), in: Circle())
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .clipped()
        .chatGallerySource(message, i)
        .contentShape(Rectangle())
        .onTapGesture { open(i) }
        .contextMenu {
            Text(PhotoQuote(index: i).label(count: n))
            if message.delivery == .sent {
                Button { act(.reply, i) } label: { Label("Ответить на это фото", systemImage: "arrowshape.turn.up.left") }
                if !media.isMovie {
                    Button { act(.selectArea, i) } label: { Label("Выделить и ответить", systemImage: "viewfinder") }
                }
                Button { act(.save, i) } label: { Label("Сохранить", systemImage: "square.and.arrow.down") }
                if n > 1 {
                    Button { act(.forward, i) } label: { Label("Переслать это фото", systemImage: "arrowshape.turn.up.right") }
                }
                if mine {
                    Button { act(.edit, i) } label: { Label("Изменить альбом", systemImage: "pencil") }
                    if n > 1 {
                        Button(role: .destructive) { act(.drop, i) } label: { Label("Убрать из альбома", systemImage: "trash") }
                    }
                }
            }
        }
        .accessibilityLabel(PhotoQuote(index: i).label(count: n))
        .accessibilityAddTraits(.isButton)
    }
}

/// «Изменить альбом»: remove, add (up to ten), reorder by dragging, the caption.
struct ChatEditAlbumSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    let store: ChatStore
    let message: ChatMessage
    @State private var items: [ChatStore.AlbumEditItem] = []
    @State private var caption = ""
    @State private var picks: [PhotosPickerItem] = []
    @State private var saving = false

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        HStack(spacing: 12) {
                            Text("\(i + 1)")
                                .font(.onest(13, .bold, relativeTo: .caption))
                                .foregroundStyle(.white)
                                .frame(width: 22, height: 22)
                                .background(Cd.accent, in: Circle())
                            thumb(item)
                                .frame(width: 56, height: 56)
                                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                            Text(PhotoQuote(index: i).label(count: items.count))
                                .font(.onest(15, relativeTo: .body))
                        }
                    }
                    .onMove { items.move(fromOffsets: $0, toOffset: $1) }
                    .onDelete { offsets in if items.count - offsets.count >= 1 { items.remove(atOffsets: offsets) } }
                    if items.count < ChatAlbumLimits.max {
                        PhotosPicker(selection: $picks, maxSelectionCount: ChatAlbumLimits.max - items.count, matching: .images) {
                            Label("Добавить фото", systemImage: "plus")
                        }
                    }
                } footer: {
                    Text(items.count >= ChatAlbumLimits.max ? "До \(ChatAlbumLimits.max) фото — уберите одно, чтобы добавить другое" : "Перетащите, чтобы поменять порядок; смахните, чтобы убрать")
                }
                Section("Подпись") {
                    TextField("Подпись", text: $caption, axis: .vertical)
                }
            }
            .environment(\.editMode, .constant(.active))
            .navigationTitle("Изменить альбом")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Отмена") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Сохранить") { save() }.disabled(items.isEmpty || saving)
                }
            }
        }
        .onAppear {
            items = photosOf(message).map { .kept($0) }
            caption = message.text
        }
        .onChange(of: picks) { _, now in
            guard !now.isEmpty else { return }
            Task {
                for p in now {
                    guard let data = try? await p.loadTransferable(type: Data.self) else { continue }
                    let url = ChatMediaPrep.tempURL(ext: "jpg")
                    guard (try? data.write(to: url)) != nil else { continue }
                    let file = ChatMediaPrep.photo(ChatPickedItem(url: url, isVideo: false), compress: true)
                    if items.count < ChatAlbumLimits.max { items.append(.added(file)) }
                }
                picks = []
            }
        }
    }

    @ViewBuilder
    private func thumb(_ item: ChatStore.AlbumEditItem) -> some View {
        switch item {
        case .kept(let r): MediaImage(media: r)
        case .added(let f):
            if let img = UIImage(contentsOfFile: f.url.path) { Image(uiImage: img).resizable().scaledToFill() } else { Color.gray }
        }
    }

    private func save() {
        saving = true
        Task {
            do {
                try await store.editAlbum(message, items: items, caption: caption)
                app.showToast("Альбом изменён", symbol: "checkmark")
                dismiss()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
            saving = false
        }
    }
}

/// A photo quote's picture: the area answered (or the whole photo), cut from the original.
struct ChatPhotoQuoteThumb: View {
    let media: MediaRef?
    let quote: PhotoQuote

    var body: some View {
        let r = quote.rect ?? [0, 0, 1, 1]
        let ratio = media.map { $0.width > 0 && $0.height > 0 ? Double($0.width) / Double($0.height) : 1 } ?? 1
        let aspect = min(2, max(0.5, r[2] * ratio / r[3]))
        let h: CGFloat = 36
        let w = h * aspect
        ZStack(alignment: .topLeading) {
            Rectangle().fill(Cd.n4)
            if let media {
                MediaImage(media: media, contentMode: .fit)
                    .frame(width: w / r[2], height: h / r[3])
                    .offset(x: -w / r[2] * r[0], y: -h / r[3] * r[1])
            }
        }
        .frame(width: w, height: h, alignment: .topLeading)
        .clipShape(RoundedRectangle(cornerRadius: 5, style: .continuous))
    }
}

/// Saves a photo of a message to the photo library.
@MainActor
func saveAlbumPhoto(_ media: MediaRef, app: AppModel) async {
    do {
        let image: UIImage
        if let local = media.localFile, let img = UIImage(contentsOfFile: local.path) {
            image = img
        } else {
            image = try await MediaCache.shared.image(media, client: app.connection.client)
        }
        UIImageWriteToSavedPhotosAlbum(image, nil, nil, nil)
        app.showToast("Сохранено в Фото", symbol: "checkmark")
    } catch {
        app.showToast("Не получилось сохранить", error: true)
    }
}
