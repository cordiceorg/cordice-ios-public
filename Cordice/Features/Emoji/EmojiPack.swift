import Foundation
import UIKit

/// The emoji pack (Discord-like, the same as Android `ui/emoji/Emoji.kt`): every Unicode emoji drawn
/// with Twemoji pictures from the bundle folder `Emoji` (`emoji.tsv`, `text-default.txt`,
/// `png/<codepoints>.png`, built by `scripts/gen-emoji.py`), so emoji look the same everywhere —
/// picker, reactions, messages, previews, names and statuses.
///
/// `EmojiPack.shared` reads the pack once (lazily, thread-safe); call `EmojiPack.preload()` early
/// (app start) so the first chat doesn't pay for it on the main thread.
final class EmojiPack: @unchecked Sendable {
    struct Item {
        let category: String
        let text: String
        let png: String
        /// Russian and English search words, lower case.
        let keywords: String
        /// Five skin tones (🏻…🏿) when the emoji has them: (text, png).
        let tones: [(text: String, png: String)]
    }

    /// One piece of a text: plain text or one emoji with its picture.
    enum Segment {
        case text(String)
        case emoji(String, png: String)
    }

    /// Discord's order and names.
    static let categories: [(key: String, title: String)] = [
        ("people", "Люди"), ("nature", "Природа"), ("food", "Еда и напитки"), ("activities", "Занятия"),
        ("travel", "Путешествия"), ("objects", "Предметы"), ("symbols", "Символы"), ("flags", "Флаги"),
    ]

    static let shared = EmojiPack()

    /// Loads the pack in the background (cheap to call again).
    static func preload() {
        Task.detached(priority: .utility) { _ = EmojiPack.shared }
    }

    let items: [Item]
    private let byText: [String: String]
    private let textDefault: Set<UInt32>
    private let pngDir: URL?
    private let cache = NSCache<NSString, UIImage>()

    private init() {
        cache.countLimit = 1200
        let base = Bundle.main.url(forResource: "Emoji", withExtension: nil)
        pngDir = base?.appendingPathComponent("png", isDirectory: true)
        var map: [String: String] = [:]
        map.reserveCapacity(8192)
        var list: [Item] = []
        list.reserveCapacity(2000)
        var defaults = Set<UInt32>()
        if let base {
            // Every picture by its code points (Twemoji drops U+FE0F outside ZWJ sequences).
            let pngPath = base.appendingPathComponent("png", isDirectory: true).path
            let files = (try? FileManager.default.contentsOfDirectory(atPath: pngPath)) ?? []
            for file in files where file.hasSuffix(".png") {
                let name = String(file.dropLast(4))
                if let text = EmojiPack.text(fromCodepoints: name) { map[text] = name }
            }
            if let tsv = try? String(contentsOf: base.appendingPathComponent("emoji.tsv"), encoding: .utf8) {
                for line in tsv.components(separatedBy: .newlines) where !line.isEmpty {
                    let p = line.components(separatedBy: "\t")
                    if p.count < 5 { continue }
                    var tones: [(text: String, png: String)] = []
                    let toneField = p[4].trimmingCharacters(in: .whitespaces)
                    if !toneField.isEmpty {
                        for t in toneField.components(separatedBy: " ") where !t.isEmpty {
                            guard let colon = t.lastIndex(of: ":") else { continue }
                            let text = String(t[..<colon])
                            let png = String(t[t.index(after: colon)...])
                            tones.append((text, png))
                            map[text] = png
                        }
                    }
                    list.append(Item(category: p[0], text: p[1], png: p[2], keywords: p[3].lowercased(), tones: tones))
                    map[p[1]] = p[2]
                }
            }
            if let txt = try? String(contentsOf: base.appendingPathComponent("text-default.txt"), encoding: .utf8) {
                for code in txt.components(separatedBy: .whitespacesAndNewlines) {
                    if let v = UInt32(code, radix: 16) { defaults.insert(v) }
                }
            }
        }
        byText = map
        items = list
        textDefault = defaults
    }

    private static func text(fromCodepoints name: String) -> String? {
        var scalars = String.UnicodeScalarView()
        for part in name.split(separator: "-") {
            guard let v = UInt32(part, radix: 16), let s = Unicode.Scalar(v) else { return nil }
            scalars.append(s)
        }
        return scalars.isEmpty ? nil : String(scalars)
    }

    var isEmpty: Bool { byText.isEmpty }

    // MARK: - Lookup

    /// The picture name for an emoji sequence, if the pack has it.
    func png(for seq: String) -> String? {
        if let p = byText[seq] { return p }
        let stripped = String(String.UnicodeScalarView(seq.unicodeScalars.filter { $0.value != 0xFE0F }))
        return stripped == seq ? nil : byText[stripped]
    }

    /// The picture for one user-visible character when it is an emoji (plain letters, digits, ©, ™
    /// without U+FE0F stay text). Swift's `Character` is a whole grapheme: ZWJ sequences, flags,
    /// keycaps and skin tones are one character.
    func png(of ch: Character) -> String? {
        let scalars = ch.unicodeScalars
        guard let first = scalars.first else { return nil }
        let v = first.value
        if v < 0x2000 && v != 0xA9 && v != 0xAE {
            // Keycaps: 1️⃣ #️⃣ *️⃣
            let keycapBase = (0x30...0x39).contains(v) || v == 0x23 || v == 0x2A
            guard keycapBase, scalars.count > 1 else { return nil }
        }
        guard let p = png(for: String(ch)) else { return nil }
        if scalars.count == 1 && textDefault.contains(v) { return nil }
        return p
    }

    /// The text split into plain runs and emoji.
    func segments(_ s: String) -> [Segment] {
        var out: [Segment] = []
        var buf = ""
        for ch in s {
            if let p = png(of: ch) {
                if !buf.isEmpty { out.append(.text(buf)); buf = "" }
                out.append(.emoji(String(ch), png: p))
            } else {
                buf.append(ch)
            }
        }
        if !buf.isEmpty { out.append(.text(buf)) }
        return out
    }

    func containsEmoji(_ s: String) -> Bool {
        s.contains { png(of: $0) != nil }
    }

    /// True when the text is only 1…3 emoji (shown large, like Discord's jumbo emoji).
    func isJumbo(_ text: String) -> Bool {
        var count = 0
        for ch in text where !ch.isWhitespace {
            guard png(of: ch) != nil else { return false }
            count += 1
            if count > 3 { return false }
        }
        return count > 0
    }

    // MARK: - Pictures

    /// The picture (72 px) for a png name.
    func image(png: String) -> UIImage? {
        let key = png as NSString
        if let img = cache.object(forKey: key) { return img }
        guard let dir = pngDir,
              let img = UIImage(contentsOfFile: dir.appendingPathComponent(png + ".png").path) else { return nil }
        cache.setObject(img, forKey: key)
        return img
    }

    /// The picture for an emoji string (nil when it isn't in the pack).
    func image(emoji: String) -> UIImage? {
        guard let p = png(for: emoji) else { return nil }
        return image(png: p)
    }

    /// The picture with a point size of `side` (for `Text(Image(uiImage:))`, which draws images
    /// at their own size).
    func inlineImage(png: String, side: CGFloat) -> UIImage? {
        let side = max(8, (side * 2).rounded() / 2)
        let key = "\(png)@\(side)" as NSString
        if let img = cache.object(forKey: key) { return img }
        guard let full = image(png: png), let cg = full.cgImage else { return nil }
        let img = UIImage(cgImage: cg, scale: CGFloat(cg.width) / side, orientation: .up)
        cache.setObject(img, forKey: key)
        return img
    }

    // MARK: - Recents and skin tone (UserDefaults)

    private static let toneKey = "cordice.emoji.tone"
    private static let recentKey = "cordice.emoji.recent"

    /// 0 = default yellow, 1…5 = 🏻…🏿.
    static var storedTone: Int { UserDefaults.standard.integer(forKey: toneKey) }

    static func chooseTone(_ t: Int) {
        UserDefaults.standard.set(t, forKey: toneKey)
    }

    /// Most recent first, at most 32.
    static var storedRecents: [String] {
        UserDefaults.standard.stringArray(forKey: recentKey) ?? []
    }

    static func used(_ e: String) {
        let list = Array(([e] + storedRecents.filter { $0 != e }).prefix(32))
        UserDefaults.standard.set(list, forKey: recentKey)
    }

    /// The item with the chosen skin tone applied (if it has tones): (text, png).
    static func withTone(_ item: Item, tone: Int) -> (text: String, png: String) {
        if (1...5).contains(tone) && item.tones.count == 5 { return item.tones[tone - 1] }
        return (item.text, item.png)
    }
}

extension String {
    /// The text without its last user-visible character — a whole emoji (ZWJ sequence, flag, skin
    /// tone) or one letter (the picker's backspace).
    func droppingLastGrapheme() -> String {
        isEmpty ? self : String(dropLast())
    }
}
