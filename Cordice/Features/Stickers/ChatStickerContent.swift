import CordiceKit
import SwiftUI
import UIKit

// Layer 14 in the chat: stickers and GIFs without a bubble, custom emoji inside texts.

/// A sticker message (no bubble, like a video message): the picture ~180 pt, the time under it.
/// A tap opens its set.
struct ChatStickerContent: View {
    let message: ChatMessage
    let sticker: StickerItem
    var mine: Bool
    var read: Bool
    var showMeta = true
    var side: CGFloat = 180
    var onTap: () -> Void

    var body: some View {
        VStack(alignment: mine ? .trailing : .leading, spacing: 4) {
            StickerImage(sticker: sticker, side: side)
                .contentShape(Rectangle())
                .onTapGesture(perform: onTap)
                .accessibilityAddTraits(.isButton)
                .accessibilityHint("Открыть набор")
            if showMeta {
                ChatMessageMeta(message: message, mine: mine, read: read, tint: message.delivery == .failed ? Cd.danger : Cd.inkFaint)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Cd.n3.opacity(0.85), in: Capsule())
            }
        }
    }
}

/// A GIF message: the clip with rounded corners, ≤ 260 pt wide keeping its aspect, looping
/// silently while on screen, a small «GIF» badge; a tap pauses / plays.
struct ChatGifContent: View {
    let gif: GifItem
    var maxWidth: CGFloat = 260
    var radius: CGFloat = 14
    /// False in the context menu's preview: a still.
    var interactive = true
    /// «Экономия заряда → Автозапуск GIF» off: starts paused, a tap plays.
    @State private var paused = !EnergySaver.shared.gifAutoplay

    var body: some View {
        let size = Self.size(gif, maxWidth: maxWidth)
        GifClipView(gif: gif, paused: paused || !interactive)
            .frame(width: size.width, height: size.height)
            .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
            .overlay(alignment: .topLeading) {
                Text("GIF")
                    .font(.onest(11, .bold, relativeTo: .caption2))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(Color.black.opacity(0.45), in: Capsule())
                    .padding(8)
                    .allowsHitTesting(false)
            }
            .overlay {
                if paused {
                    Image(systemName: "play.fill")
                        .font(.system(size: 20, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 50, height: 50)
                        .background(Color.black.opacity(0.45), in: Circle())
                        .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onTapGesture { if interactive { paused.toggle() } }
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(paused ? "Нажмите — продолжить" : "Нажмите — пауза")
    }

    /// Up to `maxWidth` wide in its own aspect; very tall clips are held to 320 pt high.
    static func size(_ gif: GifItem, maxWidth: CGFloat) -> CGSize {
        let aspect = max(0.3, min(3, gif.aspect))
        var w = maxWidth
        var h = w / aspect
        if h > 320 {
            h = 320
            w = h * aspect
        }
        return CGSize(width: w.rounded(), height: max(80, h.rounded()))
    }
}

// MARK: - Custom emoji in texts

extension ChatFormat {
    /// A message's custom emoji that still stand where they were put: in range, and showing the
    /// sticker's emoji when its picture is known (an edit may have moved the text under them).
    @MainActor static func customRanges(_ m: ChatMessage, stickers: StickersStore) -> [(range: Range<String.Index>, id: Int64)] {
        var out: [(range: Range<String.Index>, id: Int64)] = []
        // The launch build has no custom emoji: the fallback emoji stays as text.
        guard !Launch.mvp else { return out }
        var end = m.text.startIndex
        for r in m.customEmoji {
            guard let range = r.range(in: m.text), range.lowerBound >= end else { continue }
            if let known = stickers.customEmoji(r.id), !known.emoji.isEmpty, String(m.text[range]) != known.emoji { continue }
            out.append((range, r.id))
            end = range.upperBound
        }
        return out
    }

    /// Jumbo: only 1–3 emoji, custom ones counted too.
    @MainActor static func isJumbo(_ m: ChatMessage, stickers: StickersStore) -> Bool {
        guard !m.customEmoji.isEmpty else { return EmojiPack.shared.isJumbo(m.text) }
        let ranges = customRanges(m, stickers: stickers)
        guard !ranges.isEmpty else { return EmojiPack.shared.isJumbo(m.text) }
        var count = ranges.count
        var rest = ""
        var cursor = m.text.startIndex
        for r in ranges {
            rest += m.text[cursor..<r.range.lowerBound]
            cursor = r.range.upperBound
        }
        rest += m.text[cursor...]
        let pack = EmojiPack.shared
        for ch in rest where !ch.isWhitespace {
            guard pack.png(of: ch) != nil else { return false }
            count += 1
        }
        return count <= 3
    }

    /// A message text with mentions / links (`rich`), Twemoji, and its custom emoji drawn as their
    /// pictures (~1.25× the font) once loaded — until then (and for packs that can't be drawn) the
    /// fallback emoji.
    @MainActor static func messageText(_ m: ChatMessage, onAccent: Bool, pointSize: CGFloat, stickers: StickersStore) -> Text {
        // No custom emoji (almost every message): the cached plain path.
        guard !m.customEmoji.isEmpty else { return messageText(m.text, onAccent: onAccent, pointSize: pointSize) }
        let styled = Self.rich(m.text, onAccent: onAccent)
        let ranges = customRanges(m, stickers: stickers)
        guard !ranges.isEmpty else { return richEmojiText(styled, pointSize: pointSize) }
        let side = (pointSize * 1.25).rounded()
        let offset = -(pointSize * 0.28).rounded()
        var result: Text?
        func add(_ piece: Text) {
            if let r = result { result = Text("\(r)\(piece)") } else { result = piece }
        }
        func slice(_ a: String.Index, _ b: String.Index) -> AttributedString? {
            guard a < b, let lo = AttributedString.Index(a, within: styled), let hi = AttributedString.Index(b, within: styled) else { return nil }
            return AttributedString(styled[lo..<hi])
        }
        var cursor = m.text.startIndex
        for r in ranges {
            if let before = slice(cursor, r.range.lowerBound) { add(richEmojiText(before, pointSize: pointSize)) }
            if let img = stickers.inlineImage(r.id, side: side) {
                add(Text(Image(uiImage: img).renderingMode(.original)).baselineOffset(offset))
            } else if let fallback = slice(r.range.lowerBound, r.range.upperBound) {
                add(richEmojiText(fallback, pointSize: pointSize))
            }
            cursor = r.range.upperBound
        }
        if let after = slice(cursor, m.text.endIndex) { add(richEmojiText(after, pointSize: pointSize)) }
        return result ?? richEmojiText(styled, pointSize: pointSize)
    }
}

private struct CustomEmojiLoader: ViewModifier {
    let ids: [Int64]
    let stickers: StickersStore

    func body(content: Content) -> some View {
        if ids.isEmpty {
            content
        } else {
            content.task(id: ids) { stickers.ensureEmoji(ids) }
        }
    }
}

extension View {
    /// Resolves and loads the pictures of a message's custom emoji (batched by the store).
    func customEmojiLoader(_ m: ChatMessage, stickers: StickersStore) -> some View {
        modifier(CustomEmojiLoader(ids: Launch.mvp ? [] : m.customEmoji.map(\.id), stickers: stickers))
    }
}
