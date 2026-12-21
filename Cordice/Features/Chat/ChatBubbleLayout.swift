import SwiftUI
import UIKit

// Bubble geometry like Telegram iOS (`ChatMessageBubbleItemNode`, `ChatMessageDateAndStatusNode`).
// The size of a bubble is known before it is drawn and does
// not change by itself: nothing inside is greedy, the bubble hugs its widest part up to a maximum
// counted from the list width, and the time sits at the bubble's bottom-trailing corner.

enum ChatBubbleMetrics {
    /// The most a bubble may take: list ≤ 500 — width − 36; wider — 85 % (≥ 680 — 65 %);
    /// beside a group avatar 38 less.
    static func maxWidth(list w: CGFloat, avatar: Bool) -> CGFloat {
        var m: CGFloat = w <= 500 ? w - 36 : (w >= 680 ? w * 0.65 : w * 0.85)
        if avatar { m -= 38 }
        return max(120, m.rounded(.down))
    }

    /// The box a photo / video is fitted into: 300 × 380 (regular 440 × 440), never wider than the
    /// bubble allows (the media sits 2 pt inside the bubble).
    static func mediaBox(list w: CGFloat, bubbleMax: CGFloat) -> CGSize {
        let base = w > 500 ? CGSize(width: 440, height: 440) : CGSize(width: 300, height: 380)
        return CGSize(width: min(base.width, bubbleMax - 2 * mediaInset), height: base.height)
    }

    /// The media's inset inside a bubble.
    static let mediaInset: CGFloat = 2

    /// A bubble's size change (an edit, a reaction, a transcript): 250 ms, no spring, no overshoot.
    static let resize = Animation.timingCurve(0.2, 0, 0.28, 0.91, duration: 0.25)
}

extension EnvironmentValues {
    /// The width of the message list (a bubble's maximum is counted from it); nil — the window's.
    @Entry var chatListWidth: CGFloat? = nil
}

// MARK: - The bubble's column

/// How a part of a bubble takes part in its width.
enum ChatBubblePart {
    /// Measured at the bubble's maximum and drawn as wide as it is (texts, media, cards).
    case hug
    /// Measured by its ideal one-line width (≤ the maximum), then stretched to the bubble's width:
    /// a quote's plate spans the bubble, but a long quote never widens it past the maximum.
    case fill
    /// The time and status: takes no room of its own, placed at the bubble's trailing edge on the
    /// bottom of the part before it (whose last line reserves the room — `ChatMessageMeta.ghost`).
    case meta
}

private struct ChatBubblePartKey: LayoutValueKey {
    static let defaultValue: ChatBubblePart = .hug
}

extension View {
    /// How this part of a bubble counts in its width (the outermost modifier of the part).
    func chatBubblePart(_ part: ChatBubblePart) -> some View {
        layoutValue(key: ChatBubblePartKey.self, value: part)
    }
}

/// A vertical stack that hugs its widest part, never wider than `maxWidth` (nor than offered),
/// places every part at the leading edge with the final width, and the meta at the trailing edge.
struct ChatBubbleColumn: Layout {
    var maxWidth: CGFloat
    var spacing: CGFloat = 4

    private func width(_ proposed: CGFloat?, _ subviews: Subviews) -> CGFloat {
        let cap = max(0, min(proposed ?? maxWidth, maxWidth))
        var w: CGFloat = 0
        for s in subviews {
            switch s[ChatBubblePartKey.self] {
            case .hug:
                w = max(w, s.sizeThatFits(ProposedViewSize(width: cap, height: nil)).width)
            case .fill, .meta:
                w = max(w, s.sizeThatFits(.unspecified).width)
            }
        }
        return min(cap, w)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let w = width(proposal.width, subviews)
        var h: CGFloat = 0
        var count = 0
        for s in subviews where s[ChatBubblePartKey.self] != .meta {
            h += s.sizeThatFits(ProposedViewSize(width: w, height: nil)).height + (count > 0 ? spacing : 0)
            count += 1
        }
        return CGSize(width: w, height: h)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let w = bounds.width
        var y = bounds.minY
        var lastBottom: CGFloat?
        var count = 0
        for s in subviews {
            if s[ChatBubblePartKey.self] == .meta {
                guard let lastBottom else { continue }
                let size = s.sizeThatFits(.unspecified)
                s.place(at: CGPoint(x: bounds.maxX, y: lastBottom), anchor: .bottomTrailing, proposal: ProposedViewSize(size))
                continue
            }
            if count > 0 { y += spacing }
            let h = s.sizeThatFits(ProposedViewSize(width: w, height: nil)).height
            s.place(at: CGPoint(x: bounds.minX, y: y), anchor: .topLeading, proposal: ProposedViewSize(width: w, height: h))
            y += h
            lastBottom = y
            count += 1
        }
    }
}

// MARK: - Reactions

/// Reaction chips wrapped into rows (Telegram's `ReactionsLayoutInBubble`): as wide as the widest
/// row, never wider than offered nor than `maxWidth`; rows start at the leading edge (or the
/// trailing one, under my bubble-less message). Items of a row are centred vertically.
struct ChatReactionFlow: Layout {
    var spacing: CGFloat = 6
    var maxWidth: CGFloat = .infinity
    var trailing = false

    private struct Row {
        var range: Range<Int>
        var width: CGFloat
        var height: CGFloat
    }

    private func rows(_ limit: CGFloat, _ sizes: [CGSize]) -> [Row] {
        var out: [Row] = []
        var start = 0
        var x: CGFloat = 0
        var h: CGFloat = 0
        for (i, size) in sizes.enumerated() {
            if i > start && x + spacing + size.width > limit + 0.5 {
                out.append(Row(range: start..<i, width: x, height: h))
                start = i
                x = 0
                h = 0
            }
            x += (i > start ? spacing : 0) + size.width
            h = max(h, size.height)
        }
        if start < sizes.count { out.append(Row(range: start..<sizes.count, width: x, height: h)) }
        return out
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        let r = rows(min(proposal.width ?? .infinity, maxWidth), sizes)
        let height = r.reduce(0) { $0 + $1.height } + spacing * CGFloat(max(0, r.count - 1))
        return CGSize(width: r.map(\.width).max() ?? 0, height: height)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { $0.sizeThatFits(.unspecified) }
        var y = bounds.minY
        for row in rows(min(bounds.width, maxWidth), sizes) {
            var x = trailing ? bounds.maxX - row.width : bounds.minX
            for i in row.range {
                let size = sizes[i]
                subviews[i].place(at: CGPoint(x: x, y: y + (row.height - size.height) / 2), anchor: .topLeading, proposal: ProposedViewSize(size))
                x += size.width + spacing
            }
            y += row.height + spacing
        }
    }
}

// MARK: - Invisible room in a text line

/// Transparent pictures of an exact width: set inside a `Text` they reserve room on its last line
/// that is exactly as wide as the fixed-size parts of the meta (icons have fixed point sizes).
@MainActor
enum ChatGhostSpace {
    private static var cache: [CGFloat: UIImage] = [:]

    static func image(_ width: CGFloat) -> UIImage {
        if let hit = cache[width] { return hit }
        let format = UIGraphicsImageRendererFormat.preferred()
        format.opaque = false
        let img = UIGraphicsImageRenderer(size: CGSize(width: width, height: 1), format: format).image { _ in }
        cache[width] = img
        return img
    }

    static func text(_ width: CGFloat) -> Text {
        Text(Image(uiImage: image(width)).renderingMode(.original))
    }
}
