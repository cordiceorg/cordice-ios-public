import CordiceKit
import Foundation
import Observation
import UIKit

/// Layer 14: my sticker and custom-emoji sets, recent stickers, my saved GIFs, and the custom emoji seen in
/// texts (Android `StickerRepository`). Loaded once per sign-in (`stickers.getMySets` also installs
/// the official sets the first time); the picker and the settings page change it in place.
@MainActor
@Observable
final class StickersStore {
    /// Installed sets (both kinds) in my order.
    private(set) var sets: [StickerSetItem] = []
    private(set) var loaded = false
    private(set) var recent: [StickerItem] = []
    /// «Мои GIF», newest first (`gifs.getSaved`; sending, saving and uploading put one on top).
    private(set) var savedGifs: [GifItem] = []
    /// `gifs.getSaved` answered at least once since sign-in.
    private(set) var gifsLoaded = false
    /// The last `gifs.getSaved` failed (and nothing is shown yet).
    private(set) var gifsFailed = false
    /// Installed GIF packs in my order (`gifs.getMyPacks`): sections of the GIF panel.
    private(set) var gifPacks: [Cordice_V1_GifPack] = []
    /// Гифотека; nil — not asked yet; `enabled == false` — not connected (only «Мои GIF»).
    private(set) var catalog: GifCatalogInfo?
    /// Гифотека's trending (an empty search), under «Мои GIF».
    private(set) var trending: [CatalogGifItem] = []
    /// Custom emoji pictures ready to draw inside text, by sticker id.
    private(set) var emojiImages: [Int64: UIImage] = [:]

    private let connection: Connection
    /// Every custom emoji I know (installed emoji sets + `stickers.getCustomEmoji`).
    @ObservationIgnored private var known: [Int64: StickerItem] = [:]
    @ObservationIgnored private var pending: Set<Int64> = []
    @ObservationIgnored private var asked: Set<Int64> = []
    @ObservationIgnored private var batch: Task<Void, Never>?
    @ObservationIgnored private var loadingImages: Set<Int64> = []
    @ObservationIgnored private var loading: Task<Void, Never>?
    @ObservationIgnored private let inline = NSCache<NSString, UIImage>()

    init(connection: Connection) {
        self.connection = connection
    }

    var stickerSets: [StickerSetItem] { sets.filter { !$0.isEmoji } }
    var emojiSets: [StickerSetItem] { sets.filter(\.isEmoji) }

    func isInstalled(_ setID: Int64) -> Bool { sets.contains { $0.id == setID } }

    /// First use after sign-in (the picker, a custom emoji in a text, the settings page).
    func loadIfNeeded() {
        guard !loaded, loading == nil else { return }
        loading = Task { await reload() }
    }

    func reload() async {
        let client = connection.client
        async let mine = try? client.myStickerSets()
        async let recentList = try? client.recentStickers()
        if let list = await mine {
            sets = list
            loaded = true
            remember(list.filter(\.isEmoji).flatMap(\.stickers))
        }
        if let r = await recentList { recent = r }
        loading = nil
    }

    func loadSavedGifs() async {
        do {
            savedGifs = try await connection.client.savedGifs()
            gifsLoaded = true
            gifsFailed = false
        } catch {
            gifsFailed = !gifsLoaded
        }
    }

    func loadGifPacks() async {
        if let packs = try? await connection.client.installedGifPacks() { gifPacks = packs }
    }

    /// Adds a pack (opened by its crdc.xyz/addgifs link) to the GIF panel, first.
    func installGifPack(_ pack: Cordice_V1_GifPack) async throws {
        try await connection.client.installGifPack(pack.id)
        var item = pack
        item.installed = true
        gifPacks.removeAll { $0.id == pack.id }
        gifPacks.insert(item, at: 0)
    }

    /// Removes a pack from the GIF panel; it comes back if the server says no.
    func uninstallGifPack(_ id: Int64) async throws {
        let before = gifPacks
        gifPacks.removeAll { $0.id == id }
        do {
            try await connection.client.uninstallGifPack(id)
        } catch {
            gifPacks = before
            throw error
        }
    }

    func moveGifPacks(from source: IndexSet, to destination: Int) async throws {
        let before = gifPacks
        gifPacks.move(fromOffsets: source, toOffset: destination)
        do {
            try await connection.client.reorderGifPacks(gifPacks.map(\.id))
        } catch {
            gifPacks = before
            throw error
        }
    }

    /// Asks once whether Гифотека is connected, then its trending; failures leave only «Мои GIF».
    func loadCatalog() async {
        guard catalog == nil else { return }
        guard let info = try? await connection.client.gifCatalog() else {
            catalog = GifCatalogInfo(Cordice_V1_GifCatalog())
            return
        }
        catalog = info
        if info.enabled, let page = try? await connection.client.searchGifs("") { trending = page.gifs }
    }

    /// My GIF went to Гифотека: it carries the catalog id now.
    func published(gifID: String, catalogID: String) {
        guard let i = savedGifs.firstIndex(where: { $0.id == gifID }) else { return }
        savedGifs[i].catalogID = catalogID
    }

    /// A GIF that was just uploaded or saved goes on top of «Мои GIF».
    func addSaved(_ gif: GifItem) {
        savedGifs.removeAll { $0.id == gif.id }
        savedGifs.insert(gif, at: 0)
        if savedGifs.count > 200 { savedGifs.removeLast(savedGifs.count - 200) }
    }

    /// `gifs.remove`; the GIF leaves the grid at once and comes back if the server says no.
    func removeSaved(_ gif: GifItem) async throws {
        let before = savedGifs
        savedGifs.removeAll { $0.id == gif.id }
        do {
            try await connection.client.removeGif(gif.id)
        } catch {
            savedGifs = before
            throw error
        }
    }

    /// «Сохранить GIF» on a message: `gifs.save`, then on top of «Мои GIF».
    func save(gifID: String) async throws {
        let gif = try await connection.client.saveGif(gifID)
        addSaved(gif)
    }

    // MARK: Sets

    func install(_ set: StickerSetItem) async throws {
        try await connection.client.installStickerSet(set.id)
        var item = set
        if set.stickers.isEmpty, let full = try? await connection.client.stickerSet(id: set.id) { item = full }
        item.installed = true
        sets.removeAll { $0.id == item.id }
        // Telegram puts a newly added set first.
        sets.insert(item, at: 0)
        if item.isEmoji { remember(item.stickers) }
    }

    func uninstall(_ setID: Int64) async throws {
        try await connection.client.uninstallStickerSet(setID)
        sets.removeAll { $0.id == setID }
    }

    /// Moves a set within its kind (the server keeps one order for both kinds). The list moves at
    /// once; if the server says no, the old order comes back and `onError` gets the reason.
    func move(kindEmoji: Bool, from source: IndexSet, to destination: Int, onError: @escaping @MainActor (Error) -> Void) {
        let before = sets
        var group = sets.filter { $0.isEmoji == kindEmoji }
        let others = sets.filter { $0.isEmoji != kindEmoji }
        group.move(fromOffsets: source, toOffset: destination)
        sets = kindEmoji ? others + group : group + others
        let ids = sets.map(\.id)
        let client = connection.client
        Task { [weak self] in
            do {
                try await client.reorderStickerSets(ids)
            } catch {
                // Only roll back if nothing else moved the list meanwhile.
                if let self, self.sets.map(\.id) == ids { self.sets = before }
                onError(error)
            }
        }
    }

    /// A set changed elsewhere (my own set edited on the settings page).
    func replace(_ set: StickerSetItem) {
        if let i = sets.firstIndex(where: { $0.id == set.id }) {
            var item = set
            item.installed = true
            sets[i] = item
        }
        if set.isEmoji { remember(set.stickers) }
    }

    func forget(_ setID: Int64) {
        sets.removeAll { $0.id == setID }
    }

    // MARK: Sent

    func noteSent(_ sticker: StickerItem) {
        recent.removeAll { $0.id == sticker.id }
        recent.insert(sticker, at: 0)
        if recent.count > 20 { recent.removeLast(recent.count - 20) }
    }

    /// Sending a GIF adds it to my saved ones (the server does the same).
    func noteSent(_ gif: GifItem) {
        addSaved(gif)
    }

    // MARK: Custom emoji in texts

    func customEmoji(_ id: Int64) -> StickerItem? { known[id] }

    /// The ids of a message's custom emoji: resolves unknown ones (one batched
    /// `stickers.getCustomEmoji`) and loads their pictures.
    func ensureEmoji(_ ids: [Int64]) {
        loadIfNeeded()
        for id in ids {
            if let s = known[id] {
                loadImage(s)
            } else if !asked.contains(id) {
                pending.insert(id)
            }
        }
        guard !pending.isEmpty, batch == nil else { return }
        batch = Task { [weak self] in
            // Gather the ids of every row that appears in the same moment.
            try? await Task.sleep(nanoseconds: 60_000_000)
            await self?.flush()
        }
    }

    private func flush() async {
        let ids = Array(pending.prefix(100))
        pending.subtract(ids)
        asked.formUnion(ids)
        if !ids.isEmpty, let list = try? await connection.client.customEmoji(ids) {
            remember(list)
            for s in list { loadImage(s) }
        }
        batch = nil
        if !pending.isEmpty { ensureEmoji([]) }
    }

    private func remember(_ list: [StickerItem]) {
        for s in list { known[s.id] = s }
    }

    private func loadImage(_ s: StickerItem) {
        guard emojiImages[s.id] == nil, !loadingImages.contains(s.id), s.kind != .video, let url = s.url else { return }
        loadingImages.insert(s.id)
        Task {
            if let img = await RemoteImageCache.shared.image(url, maxPixel: 144) { emojiImages[s.id] = img }
            loadingImages.remove(s.id)
        }
    }

    /// The picture of custom emoji `id` at `side` points, for `Text(Image(uiImage:))` (which draws
    /// an image at its own size); nil until it has loaded.
    func inlineImage(_ id: Int64, side: CGFloat) -> UIImage? {
        guard let full = emojiImages[id], let cg = full.cgImage else { return nil }
        let side = max(8, (side * 2).rounded() / 2)
        let key = "\(id)@\(side)" as NSString
        if let hit = inline.object(forKey: key) { return hit }
        let longest = CGFloat(max(cg.width, cg.height))
        let img = UIImage(cgImage: cg, scale: longest / side, orientation: .up)
        inline.setObject(img, forKey: key)
        return img
    }

    func reset() {
        sets = []
        loaded = false
        recent = []
        savedGifs = []
        gifPacks = []
        gifsLoaded = false
        gifsFailed = false
        catalog = nil
        trending = []
        emojiImages = [:]
        known = [:]
        pending = []
        asked = []
        batch?.cancel()
        batch = nil
        loading?.cancel()
        loading = nil
        loadingImages = []
        inline.removeAllObjects()
    }
}
