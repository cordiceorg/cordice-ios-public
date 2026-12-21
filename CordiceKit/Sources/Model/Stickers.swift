import Foundation

// Layer 14: stickers, custom emoji and GIFs (proto/cordice/v1/stickers.proto), like Telegram's.
// Sticker sets are sticker packs (`isEmoji == false`) or custom-emoji packs (small pictures inside
// text); GIFs are my saved clips («Мои GIF», MP4 without sound). Pictures are public https URLs.

/// How a sticker's picture is stored (`StickerFormat`).
public enum StickerKind: Hashable, Sendable {
    /// WebP / PNG: a still picture.
    case still
    /// WebM (VP9 with alpha), loops silently. AVFoundation can't play it: the app shows the emoji.
    case video
    /// A GIF animation.
    case animated

    /// `StickerFormat` raw values: 1 static, 2 video, 3 animated (raw values, so the code does not
    /// depend on how the generator spells `.static`).
    init(raw: Int) {
        switch raw {
        case 2: self = .video
        case 3: self = .animated
        default: self = .still
        }
    }
}

public struct StickerItem: Identifiable, Hashable, Sendable {
    public let id: Int64
    public var setID: Int64
    /// The emoji it stands for (search, the fallback text, «Стикер 😺» in previews).
    public var emoji: String
    public var url: URL?
    public var kind: StickerKind
    public var width: Int
    public var height: Int

    public init(_ s: Cordice_V1_Sticker) {
        id = s.id
        setID = s.setID
        emoji = s.emoji
        url = URL(string: s.url)
        kind = StickerKind(raw: s.format.rawValue)
        width = Int(s.width)
        height = Int(s.height)
    }

    /// Width / height (1 when unknown).
    public var aspect: CGFloat {
        width > 0 && height > 0 ? CGFloat(width) / CGFloat(height) : 1
    }
}

public struct StickerSetItem: Identifiable, Hashable, Sendable {
    public let id: Int64
    public var shortName: String
    public var title: String
    /// A custom-emoji pack (`STICKER_SET_KIND_EMOJI`), else a sticker pack.
    public var isEmoji: Bool
    public var thumbURL: URL?
    public var count: Int
    /// In my picker.
    public var installed: Bool
    /// Made by Cordice (featured).
    public var official: Bool
    public var ownerID: Int64?
    /// My own set (the server says so): pictures can be added / removed, the set deleted.
    public var mine: Bool
    /// Filled by getMySets / getSet; empty in search results.
    public var stickers: [StickerItem]
    /// `https://crdc.xyz/addstickers/<short_name>`.
    public var link: String

    public init(_ s: Cordice_V1_StickerSet) {
        id = s.id
        shortName = s.shortName
        title = s.title.isEmpty ? s.shortName : s.title
        isEmoji = s.kind == .emoji
        thumbURL = s.hasThumbURL ? URL(string: s.thumbURL) : nil
        count = Int(s.count)
        installed = s.installed
        official = s.official
        ownerID = s.hasOwnerID ? s.ownerID : nil
        mine = s.mine
        stickers = s.stickers.map(StickerItem.init)
        link = s.url
    }

    /// The icon: the set's thumb, else its first sticker's picture.
    public var iconURL: URL? { thumbURL ?? stickers.first?.url }

    /// «Добавить 12 стикеров» / «Добавить 5 эмодзи».
    public var addTitle: String {
        let n = max(count, stickers.count)
        if isEmoji { return "Добавить \(n) эмодзи" }
        return "Добавить \(n) \(RuFormat.plural(n, "стикер", "стикера", "стикеров"))"
    }

    /// «12 стикеров» / «5 эмодзи».
    public var countText: String {
        let n = max(count, stickers.count)
        if isEmoji { return "\(n) эмодзи" }
        return "\(n) \(RuFormat.plural(n, "стикер", "стикера", "стикеров"))"
    }
}

public struct GifItem: Identifiable, Hashable, Sendable {
    /// Our id — sent back as `InputMedia.gif_id`, saved with `gifs.save`.
    public let id: String
    /// The clip: MP4 without sound.
    public var url: URL?
    /// A still / small preview for the grid.
    public var previewURL: URL?
    public var width: Int
    public var height: Int
    public var title: String?
    /// Гифотека's id: it came from the catalog, or I published it there.
    public var catalogID: String?
    /// I uploaded it myself (only then it can be published to the catalog).
    public var mine: Bool

    public init(_ g: Cordice_V1_Gif) {
        id = g.id
        url = URL(string: g.url)
        previewURL = g.previewURL.isEmpty ? nil : URL(string: g.previewURL)
        width = Int(g.width)
        height = Int(g.height)
        title = g.hasTitle && !g.title.isEmpty ? g.title : nil
        catalogID = g.hasCatalogID && !g.catalogID.isEmpty ? g.catalogID : nil
        mine = g.mine
    }

    public var aspect: CGFloat {
        width > 0 && height > 0 ? CGFloat(width) / CGFloat(height) : 1
    }
}

/// Гифотека (cordice-docs/gif-service): connected or not, and the links for the attribution line.
public struct GifCatalogInfo: Hashable, Sendable {
    public var enabled: Bool
    public var name: String
    public var siteURL: URL?
    public var rulesURL: URL?
    public var termsURL: URL?

    public init(_ c: Cordice_V1_GifCatalog) {
        enabled = c.enabled
        name = c.name
        siteURL = URL(string: c.siteURL)
        rulesURL = URL(string: c.rulesURL)
        termsURL = URL(string: c.termsURL)
    }
}

/// A Гифотека result, shown straight from the catalog's media site. `clip` draws it like a saved GIF.
public struct CatalogGifItem: Identifiable, Hashable, Sendable {
    public var id: String { catalogID }
    public let catalogID: String
    public var title: String
    public var aiGenerated: Bool
    public var author: String?
    public var pageURL: URL?
    public var clip: GifItem

    public init(_ g: Cordice_V1_CatalogGif) {
        catalogID = g.catalogID
        title = g.title
        aiGenerated = g.aiGenerated
        author = g.hasAuthor && !g.author.isEmpty ? g.author : nil
        pageURL = URL(string: g.pageURL)
        var gif = Cordice_V1_Gif()
        gif.id = "c:" + g.catalogID
        gif.url = g.url
        gif.previewURL = g.previewURL
        gif.width = g.width
        gif.height = g.height
        if !g.title.isEmpty { gif.title = g.title }
        clip = GifItem(gif)
    }
}

/// One of Гифотека's report reasons (its code and how we say it).
public struct GifReportReason: Identifiable, Hashable, Sendable {
    public var id: String { code }
    public let code: String
    public let label: String
}

/// Гифотека's report reasons.
public let gifReportReasons: [GifReportReason] = [
    ("minors", "Несовершеннолетние"), ("extremism", "Терроризм или экстремизм"), ("non_consensual", "Интимное без согласия"),
    ("threats", "Угрозы насилием"), ("hate", "Ненависть"), ("violence", "Жестокость"), ("sexual", "Откровенный контент"),
    ("missing_nsfw", "Нет пометки «18+»"), ("missing_ai", "Нет пометки «создано ИИ»"), ("copyright", "Нарушены мои авторские права"),
    ("spam", "Спам или реклама"), ("other", "Другое"),
].map { GifReportReason(code: $0.0, label: $0.1) }

/// One custom emoji inside a message text (`content_json.custom_emoji`): the fallback emoji at
/// `offset`/`length` (UTF-16 units) is drawn as the picture of sticker `id`.
///
/// Ids are snowflakes above 2^53, so they are written as JSON strings (the web client can't hold
/// them as numbers); a number is accepted when reading.
public struct CustomEmojiRange: Hashable, Sendable {
    public var offset: Int
    public var length: Int
    public var id: Int64

    public init(offset: Int, length: Int, id: Int64) {
        self.offset = offset
        self.length = length
        self.id = id
    }

    /// The ranges in a message's `content_json` (empty when none / malformed).
    public static func parse(json: String?) -> [CustomEmojiRange] {
        guard let json, json.contains("custom_emoji"), let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let list = root["custom_emoji"] as? [Any] else { return [] }
        func int64(_ v: Any?) -> Int64? {
            if let s = v as? String { return Int64(s) }
            if let n = v as? NSNumber { return n.int64Value }
            return nil
        }
        let ranges: [CustomEmojiRange] = list.compactMap { item in
            guard let o = item as? [String: Any], let offset = int64(o["offset"]), let length = int64(o["length"]),
                  let id = int64(o["id"]), offset >= 0, length > 0, id != 0 else { return nil }
            return CustomEmojiRange(offset: Int(offset), length: Int(length), id: id)
        }
        return ranges.sorted { $0.offset < $1.offset }
    }

    /// `content_json` with these ranges merged into `json` (whatever the client already sends);
    /// `json` unchanged when there are none.
    public static func merge(_ ranges: [CustomEmojiRange], into json: String?) -> String? {
        guard !ranges.isEmpty else { return json }
        var root: [String: Any] = [:]
        if let json, let data = json.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = parsed
        }
        root["custom_emoji"] = ranges.map { ["offset": $0.offset, "length": $0.length, "id": String($0.id)] as [String: Any] }
        guard let data = try? JSONSerialization.data(withJSONObject: root) else { return json }
        return String(decoding: data, as: UTF8.self)
    }

    /// The ranges of custom emoji the person inserted (in insertion order) as they stand in the
    /// final `text`: each one is looked for after the previous one; an emoji that was edited away
    /// is dropped. Offsets are UTF-16 (what the server and the web count).
    public static func locate(_ inserted: [(emoji: String, id: Int64)], in text: String) -> [CustomEmojiRange] {
        let utf16 = Array(text.utf16)
        var cursor = 0
        var out: [CustomEmojiRange] = []
        for item in inserted {
            let needle = Array(item.emoji.utf16)
            guard !needle.isEmpty, needle.count <= utf16.count else { continue }
            var found: Int?
            var i = cursor
            while i + needle.count <= utf16.count {
                if utf16[i] == needle[0] && Array(utf16[i..<(i + needle.count)]) == needle {
                    found = i
                    break
                }
                i += 1
            }
            guard let at = found else { continue }
            out.append(CustomEmojiRange(offset: at, length: needle.count, id: item.id))
            cursor = at + needle.count
        }
        return out
    }

    /// This range in `text` as String indices (nil when it falls outside or splits a character).
    public func range(in text: String) -> Range<String.Index>? {
        let u = text.utf16
        guard offset >= 0, length > 0, offset + length <= u.count else { return nil }
        let a = u.index(u.startIndex, offsetBy: offset)
        let b = u.index(a, offsetBy: length)
        guard let lower = a.samePosition(in: text), let upper = b.samePosition(in: text) else { return nil }
        return lower..<upper
    }
}
