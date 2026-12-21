import SwiftUI
import UIKit

/// One emoji picture (Twemoji); falls back to the system glyph when the pack doesn't have it.
struct EmojiImage: View {
    let emoji: String
    let size: CGFloat

    init(_ emoji: String, size: CGFloat) {
        self.emoji = emoji
        self.size = size
    }

    var body: some View {
        if let img = EmojiPack.shared.image(emoji: emoji) {
            Image(uiImage: img)
                .resizable()
                .interpolation(.medium)
                .frame(width: size, height: size)
                .accessibilityLabel(Text(verbatim: emoji))
        } else {
            Text(verbatim: emoji)
                .font(.system(size: size * 0.82))
                .lineLimit(1)
                .minimumScaleFactor(0.5)
                .frame(width: size, height: size)
        }
    }
}

/// Text with Twemoji pictures inline (messages, chat list previews, names, statuses). The emoji are
/// sized from `font` (Cordice presets `.cdBody`, `.cdSubhead`… and the system text styles are
/// recognised; for any other font pass the point size with `emojiText(_:font:size:)`).
/// Modifiers like `.foregroundStyle` / `.lineLimit` on the result apply to the text pieces.
func emojiText(_ s: String, font: Font) -> Text {
    emojiText(s, font: font, size: EmojiFontSize.pointSize(of: font))
}

/// `emojiText` with an explicit point size of the font (the emoji are drawn at 1.2× it).
func emojiText(_ s: String, font: Font, size pointSize: CGFloat) -> Text {
    let pack = EmojiPack.shared
    let segments = pack.segments(s)
    guard segments.contains(where: { if case .emoji = $0 { return true } else { return false } }) else {
        return Text(verbatim: s).font(font)
    }
    let side = (pointSize * 1.2).rounded()
    let offset = -(pointSize * 0.24).rounded()
    var result: Text?
    for segment in segments {
        let piece: Text
        switch segment {
        case .text(let t):
            piece = Text(verbatim: t).font(font)
        case .emoji(let e, let png):
            if let img = pack.inlineImage(png: png, side: side) {
                piece = Text(Image(uiImage: img).renderingMode(.original)).baselineOffset(offset)
            } else {
                piece = Text(verbatim: e).font(font)
            }
        }
        if let r = result {
            result = Text("\(r)\(piece)")
        } else {
            result = piece
        }
    }
    return result ?? Text(verbatim: s).font(font)
}

/// The point size behind a `Font` (SwiftUI doesn't expose it): the app presets and the system text
/// styles, scaled by Dynamic Type like the fonts themselves.
enum EmojiFontSize {
    private static let presets: [(font: Font, size: CGFloat, style: UIFont.TextStyle)] = [
        (.cdLargeTitle, 30, .largeTitle), (.cdDisplay, 28, .largeTitle), (.cdTitle, 22, .title1),
        (.cdTitle2, 20, .title2), (.cdTitle3, 17, .title3), (.cdHeadline, 16, .headline),
        (.cdBody, 16, .body), (.cdCallout, 15, .callout), (.cdSubhead, 14, .subheadline),
        (.cdFootnote, 13, .footnote), (.cdCaption, 12, .caption1), (.cdCaption2, 11, .caption2),
    ]

    private static let system: [(font: Font, style: UIFont.TextStyle)] = [
        (.largeTitle, .largeTitle), (.title, .title1), (.title2, .title2), (.title3, .title3),
        (.headline, .headline), (.body, .body), (.callout, .callout), (.subheadline, .subheadline),
        (.footnote, .footnote), (.caption, .caption1), (.caption2, .caption2),
    ]

    static func pointSize(of font: Font) -> CGFloat {
        for p in presets where p.font == font {
            return UIFontMetrics(forTextStyle: p.style).scaledValue(for: p.size * Appearance.textScale)
        }
        for s in system where s.font == font {
            return UIFont.preferredFont(forTextStyle: s.style).pointSize
        }
        return UIFontMetrics(forTextStyle: .body).scaledValue(for: 16 * Appearance.textScale)
    }
}
