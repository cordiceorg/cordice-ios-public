import Foundation

/// Layer 14: `stickers.*` and `gifs.*` (proto/cordice/v1/stickers.proto). Sending a sticker or a
/// GIF is `send(media:)` with `InputMedia.sticker_id` / `.gif_id`; pictures are added to my sets
/// over REST (`RestClient.addSticker`).
public extension RpcClient {
    // MARK: stickers.*

    /// My installed sets, in my order, with their stickers (the official ones are installed on the
    /// first call). `emoji`: only custom-emoji packs (true) / only sticker packs (false) / both (nil).
    func myStickerSets(emoji: Bool? = nil) async throws -> [StickerSetItem] {
        var r = Cordice_V1_GetMyStickerSetsRequest()
        if let emoji { r.kind = emoji ? .emoji : .stickers }
        return try await call(.getMySets, r, as: Cordice_V1_StickerSetList.self).sets.map(StickerSetItem.init)
    }

    /// One set with its stickers, by id.
    func stickerSet(id: Int64) async throws -> StickerSetItem {
        var r = Cordice_V1_GetStickerSetRequest()
        r.id = id
        return StickerSetItem(try await call(.getSet, r, as: Cordice_V1_StickerSet.self))
    }

    /// One set with its stickers, by its short name (`crdc.xyz/addstickers/<name>`).
    func stickerSet(shortName: String) async throws -> StickerSetItem {
        var r = Cordice_V1_GetStickerSetRequest()
        r.shortName = shortName
        return StickerSetItem(try await call(.getSet, r, as: Cordice_V1_StickerSet.self))
    }

    /// Public sets matching the query (an empty query — the featured ones); without their stickers.
    func searchStickerSets(_ query: String, emoji: Bool? = nil, limit: Int32 = 30) async throws -> [StickerSetItem] {
        var r = Cordice_V1_SearchStickerSetsRequest()
        r.query = query
        if let emoji { r.kind = emoji ? .emoji : .stickers }
        r.limit = limit
        return try await call(.searchSets, r, as: Cordice_V1_StickerSetList.self).sets.map(StickerSetItem.init)
    }

    func installStickerSet(_ id: Int64) async throws {
        var r = Cordice_V1_StickerSetRef()
        r.setID = id
        _ = try await call(.installSet, r, as: Cordice_V1_Empty.self)
    }

    func uninstallStickerSet(_ id: Int64) async throws {
        var r = Cordice_V1_StickerSetRef()
        r.setID = id
        _ = try await call(.uninstallSet, r, as: Cordice_V1_Empty.self)
    }

    /// My installed sets in this order.
    func reorderStickerSets(_ ids: [Int64]) async throws {
        var r = Cordice_V1_ReorderStickerSetsRequest()
        r.setIds = ids
        _ = try await call(.reorderSets, r, as: Cordice_V1_Empty.self)
    }

    /// Stickers I sent lately, newest first (≤ 20).
    func recentStickers() async throws -> [StickerItem] {
        try await call(.stickersGetRecent, Cordice_V1_GetRecentStickersRequest(), as: Cordice_V1_StickerList.self)
            .stickers.map(StickerItem.init)
    }

    /// Custom emoji by id (for texts that use packs I haven't installed).
    func customEmoji(_ ids: [Int64]) async throws -> [StickerItem] {
        var r = Cordice_V1_GetCustomEmojiRequest()
        r.ids = ids
        return try await call(.getCustomEmoji, r, as: Cordice_V1_StickerList.self).stickers.map(StickerItem.init)
    }

    /// A new set of mine: `shortName` 4–32 latin letters, digits, `_` (starts with a letter).
    func createStickerSet(shortName: String, title: String, emoji: Bool) async throws -> StickerSetItem {
        var r = Cordice_V1_CreateStickerSetRequest()
        r.shortName = shortName
        r.title = title
        r.kind = emoji ? .emoji : .stickers
        return StickerSetItem(try await call(.createSet, r, as: Cordice_V1_StickerSet.self))
    }

    func editStickerSet(_ id: Int64, title: String? = nil, thumbStickerID: Int64? = nil) async throws -> StickerSetItem {
        var r = Cordice_V1_EditStickerSetRequest()
        r.setID = id
        if let title { r.title = title }
        if let thumbStickerID { r.thumbStickerID = thumbStickerID }
        return StickerSetItem(try await call(.editSet, r, as: Cordice_V1_StickerSet.self))
    }

    /// Removes a picture from my set; the set as it is now.
    func removeSticker(_ id: Int64) async throws -> StickerSetItem {
        var r = Cordice_V1_RemoveStickerRequest()
        r.stickerID = id
        return StickerSetItem(try await call(.removeSticker, r, as: Cordice_V1_StickerSet.self))
    }

    func deleteStickerSet(_ id: Int64) async throws {
        var r = Cordice_V1_StickerSetRef()
        r.setID = id
        _ = try await call(.deleteSet, r, as: Cordice_V1_Empty.self)
    }

    // MARK: gifs.* («Мои GIF»; new ones go up over REST: `RestClient.uploadGif`)

    /// My saved GIFs, newest first (≤ 200).
    func savedGifs() async throws -> [GifItem] {
        try await call(.gifsGetSaved, Cordice_V1_GetSavedGifsRequest(), as: Cordice_V1_GifList.self).gifs.map(GifItem.init)
    }

    /// Adds a GIF from a message (`MessageMediaGif.gif.id`) to my saved ones.
    func saveGif(_ id: String) async throws -> GifItem {
        var r = Cordice_V1_GifRef()
        r.gifID = id
        return GifItem(try await call(.gifsSave, r, as: Cordice_V1_Gif.self))
    }

    func removeGif(_ id: String) async throws {
        var r = Cordice_V1_GifRef()
        r.gifID = id
        _ = try await call(.gifsRemove, r, as: Cordice_V1_Empty.self)
    }

    // MARK: GIF packs (installed into the GIF panel, like sticker sets)

    /// My installed GIF packs in my order, with their GIFs.
    func installedGifPacks() async throws -> [Cordice_V1_GifPack] {
        try await call(.getMyPacks, Cordice_V1_GetMyGifPacksRequest(), as: Cordice_V1_GifPackList.self).packs
    }

    func installGifPack(_ id: Int64) async throws {
        var r = Cordice_V1_GifPackRef()
        r.packID = id
        _ = try await call(.installPack, r, as: Cordice_V1_Empty.self)
    }

    func uninstallGifPack(_ id: Int64) async throws {
        var r = Cordice_V1_GifPackRef()
        r.packID = id
        _ = try await call(.uninstallPack, r, as: Cordice_V1_Empty.self)
    }

    func reorderGifPacks(_ ids: [Int64]) async throws {
        var r = Cordice_V1_ReorderGifPacksRequest()
        r.packIds = ids
        _ = try await call(.reorderPacks, r, as: Cordice_V1_Empty.self)
    }

    // MARK: Гифотека (cordice-docs/gif-service)

    /// Connected or not, and the links for the attribution line.
    func gifCatalog() async throws -> GifCatalogInfo {
        GifCatalogInfo(try await call(.gifsGetCatalog, Cordice_V1_GetGifCatalogRequest(), as: Cordice_V1_GifCatalog.self))
    }

    /// Catalog search; an empty query is trending.
    func searchGifs(_ query: String, offset: Int = 0) async throws -> (gifs: [CatalogGifItem], next: Int?) {
        var r = Cordice_V1_SearchGifsRequest()
        r.query = query
        r.offset = Int32(offset)
        let list = try await call(.gifsSearch, r, as: Cordice_V1_CatalogGifList.self)
        return (list.gifs.map(CatalogGifItem.init), list.hasNextOffset ? Int(list.nextOffset) : nil)
    }

    /// Our copy of a catalog GIF (the server copies the clip), to send like any other.
    func importGif(_ catalogID: String) async throws -> GifItem {
        var r = Cordice_V1_CatalogGifRef()
        r.catalogID = catalogID
        return GifItem(try await call(.gifsImport, r, as: Cordice_V1_Gif.self))
    }

    /// Publishes one of my own uploads to Гифотека; `pending` — it waits for its moderators.
    func publishGif(
        _ id: String, title: String, tags: [String], nsfw: Bool, aiGenerated: Bool, showName: Bool, acceptTerms: Bool
    ) async throws -> (catalogID: String, pending: Bool) {
        var r = Cordice_V1_PublishGifRequest()
        r.gifID = id
        r.title = title
        r.tags = tags
        r.nsfw = nsfw
        r.aiGenerated = aiGenerated
        r.showName = showName
        r.acceptTerms = acceptTerms
        let res = try await call(.gifsPublish, r, as: Cordice_V1_PublishGifResult.self)
        return (res.catalogID, res.pending)
    }

    /// Reports a catalog GIF to Гифотека's moderators.
    func reportGif(_ catalogID: String, reason: String, comment: String?) async throws {
        var r = Cordice_V1_ReportCatalogGifRequest()
        r.catalogID = catalogID
        r.reason = reason
        if let comment, !comment.isEmpty { r.comment = comment }
        _ = try await call(.gifsReport, r, as: Cordice_V1_Empty.self)
    }
}
