import CordiceKit
import SwiftUI
import UIKit
import UIKit.UIGestureRecognizerSubclass

// Message rows of a conversation (board MF-Chat «Сообщения»): bubbles for DMs / groups, Discord-
// style rows for server channels, service lines, day dividers. Bubbles are content — solid
// `Cd.bubbleIn` / `Cd.bubbleOut`, never glass.

/// What a row can ask the screen to do.
struct ChatRowActions {
    var openMedia: (ChatMessage) -> Void = { _ in }
    var jump: (Int64) -> Void = { _ in }
    var openThread: (ChatMessage) -> Void = { _ in }
    var failed: (ChatMessage) -> Void = { _ in }
    var voters: (ChatMessage, Int) -> Void = { _, _ in }
    var openStory: (Int64) -> Void = { _ in }
    /// Layer 14: a sticker tapped — its set (by id).
    var openStickerSet: (Int64) -> Void = { _ in }
    /// Layer 17: «→A», a voice message as text.
    var openVoiceText: ((ChatMessage) -> Void)?
    /// Layer 17: a quote's moment plays.
    var playVoiceQuote: ((ReplyPreview) -> Void)?
    /// Layer 20: a photo of an album opens in the viewer.
    var openAlbum: ((ChatMessage, Int) -> Void)?
    /// Layer 20: what a long press on one photo of an album asks for.
    var albumAction: ((ChatAlbumAction, ChatMessage, Int) -> Void)?
    /// Layer 20: a photo quote opens the photo zoomed into the area; `photoOf` finds its picture.
    var openPhotoQuote: ((ReplyPreview) -> Void)?
    var photoOf: ((ReplyPreview) -> MediaRef?)?

    /// A voice moment plays, anything else scrolls to the original.
    func tapQuote(_ reply: ReplyPreview) {
        if reply.photo != nil, let openPhotoQuote { openPhotoQuote(reply) } else if reply.voice != nil, let playVoiceQuote { playVoiceQuote(reply) } else { jump(reply.messageID) }
    }
}

/// Russian formatting used only by the chat screens.
enum ChatFormat {
    /// «2,4 МБ».
    static func size(_ bytes: Int64) -> String {
        let b = Double(bytes)
        let text: String
        if b >= 1_000_000_000 { text = String(format: "%.1f ГБ", b / 1e9) }
        else if b >= 1_000_000 { text = String(format: "%.1f МБ", b / 1e6) }
        else if b >= 1000 { text = "\(bytes / 1000) КБ" }
        else { text = "\(bytes) Б" }
        return text.replacingOccurrences(of: ".", with: ",")
    }

    /// «0:42».
    static func duration(ms: Int) -> String {
        let s = max(0, ms / 1000)
        return String(format: "%d:%02d", s / 60, s % 60)
    }

    private static let dayMonth: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ru_RU")
        f.dateFormat = "d MMM, HH:mm"
        return f
    }()

    /// «сегодня в 20:00» / «17 окт., 09:00».
    static func when(_ date: Date) -> String {
        Calendar.current.isDateInToday(date) ? "сегодня в \(RuFormat.time(date))" : dayMonth.string(from: date)
    }

    /// The usual moments: in an hour, this evening, tomorrow morning, in a week.
    static func presetTimes(now: Date = Date()) -> [(String, Date)] {
        let cal = Calendar.current
        func at(_ days: Int, _ hour: Int) -> Date {
            let day = cal.date(byAdding: .day, value: days, to: now) ?? now
            return cal.date(bySettingHour: hour, minute: 0, second: 0, of: day) ?? day
        }
        let todayEvening = at(0, 20)
        let evening = todayEvening.timeIntervalSince(now) > 30 * 60 ? todayEvening : at(1, 20)
        return [
            ("Через час", now.addingTimeInterval(3600)),
            (evening == todayEvening ? "Сегодня вечером" : "Завтра вечером", evening),
            ("Завтра утром", at(1, 9)),
            ("Через неделю", at(7, 9)),
        ]
    }

    /// Text with @mentions as pills and links underlined (tappable through `openURL`).
    /// Built once: creating an `NSDataDetector` / `NSRegularExpression` costs milliseconds, and it
    /// used to happen for every bubble on every draw (the stutter while scrolling up).
    private static let linkDetector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue)
    private static let mentionRegex = try? NSRegularExpression(pattern: "@[A-Za-z0-9_.]{2,32}")

    private final class RichBox {
        let value: AttributedString
        init(_ value: AttributedString) { self.value = value }
    }

    private static let richCache: NSCache<NSString, RichBox> = {
        let cache = NSCache<NSString, RichBox>()
        cache.countLimit = 600
        return cache
    }()

    private final class TextBox {
        let text: Text
        init(_ text: Text) { self.text = text }
    }

    private static let textCache: NSCache<NSString, TextBox> = {
        let c = NSCache<NSString, TextBox>()
        c.countLimit = 600
        return c
    }()

    /// `richEmojiText(rich(...))`, computed once per text / colour / size.
    static func messageText(_ text: String, onAccent: Bool, pointSize: CGFloat) -> Text {
        let key = "\(onAccent ? 1 : 0)|\(Int(pointSize * 10))|\(text)" as NSString
        if let hit = textCache.object(forKey: key) { return hit.text }
        let built = richEmojiText(rich(text, onAccent: onAccent), pointSize: pointSize)
        textCache.setObject(TextBox(built), forKey: key)
        return built
    }

    /// Cached per text: rows re-render often (scrolling, reactions, read marks) and the text rarely changes.
    static func rich(_ text: String, onAccent: Bool) -> AttributedString {
        // Plain text without links or mentions (almost every message): nothing to detect.
        if !text.contains("@") && !text.contains(".") && !text.contains(":") && !text.lowercased().contains("www") {
            return AttributedString(text)
        }
        let key = ((onAccent ? "1|" : "0|") + text) as NSString
        if let hit = richCache.object(forKey: key) { return hit.value }
        let value = buildRich(text, onAccent: onAccent)
        richCache.setObject(RichBox(value), forKey: key)
        return value
    }

    private static func buildRich(_ text: String, onAccent: Bool) -> AttributedString {
        let ns = text as NSString
        var spans: [(NSRange, URL?)] = []
        if let detector = linkDetector {
            for m in detector.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
                spans.append((m.range, m.url))
            }
        }
        if let re = mentionRegex {
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length))
            where !spans.contains(where: { NSIntersectionRange($0.0, m.range).length > 0 }) {
                spans.append((m.range, nil))
            }
        }
        guard !spans.isEmpty else { return AttributedString(text) }
        spans.sort { $0.0.location < $1.0.location }
        var out = AttributedString()
        var cursor = 0
        for (range, url) in spans {
            guard range.location >= cursor else { continue }
            if range.location > cursor {
                out += AttributedString(ns.substring(with: NSRange(location: cursor, length: range.location - cursor)))
            }
            var piece = AttributedString(ns.substring(with: range))
            if let url {
                piece.link = url
                piece[AttributeScopes.SwiftUIAttributes.UnderlineStyleAttribute.self] = .single
                piece.foregroundColor = onAccent ? Color.white : Cd.accentInk
            } else {
                piece.foregroundColor = onAccent ? Color.white : Cd.accentInk
                piece.backgroundColor = onAccent ? Color.white.opacity(0.18) : Cd.accentSoft
                piece.font = Font.onest(16, .semibold)
            }
            out += piece
            cursor = range.location + range.length
        }
        if cursor < ns.length { out += AttributedString(ns.substring(from: cursor)) }
        return out
    }

    /// A message text: mentions / links from `rich` and the emoji drawn from the Twemoji pack
    /// (`pointSize` is the font's size: the pictures are 1.2× it).
    static func richEmojiText(_ rich: AttributedString, pointSize: CGFloat) -> Text {
        let pack = EmojiPack.shared
        let chars = rich.characters
        let side = (pointSize * 1.2).rounded()
        let offset = -(pointSize * 0.24).rounded()
        var result: Text?
        func add(_ piece: Text) {
            if let r = result { result = Text("\(r)\(piece)") } else { result = piece }
        }
        var runStart = chars.startIndex
        var i = chars.startIndex
        while i < chars.endIndex {
            let next = chars.index(after: i)
            if let png = pack.png(of: chars[i]), let img = pack.inlineImage(png: png, side: side) {
                if runStart < i { add(Text(AttributedString(rich[runStart..<i]))) }
                add(Text(Image(uiImage: img).renderingMode(.original)).baselineOffset(offset))
                runStart = next
            }
            i = next
        }
        guard result != nil else { return Text(rich) }
        if runStart < chars.endIndex { add(Text(AttributedString(rich[runStart..<chars.endIndex]))) }
        return result ?? Text(rich)
    }

    private static let nameStem = ["Лев": "Льв", "Павел": "Павл", "Пётр": "Петр", "Петр": "Петр"]
    private static let consonants = Set("бвгджзклмнпрстфхцчшщ")

    private static func isConsonant(_ ch: Character) -> Bool {
        ch.lowercased().first.map { consonants.contains($0) } ?? false
    }

    /// «Алина» → «Алины», «Денис» → «Дениса» (у кого): a best-effort genitive of a first name.
    static func nameGen(_ name: String) -> String {
        let n = name.trimmingCharacters(in: .whitespaces)
        if let stem = nameStem[n] { return stem + "а" }
        guard let last = n.last else { return n }
        let prev = n.dropLast().last?.lowercased().first
        if n.hasSuffix("ия") { return String(n.dropLast()) + "и" }
        if last == "а" { return String(n.dropLast()) + (prev.map { "гкхжшчщ".contains($0) } == true ? "и" : "ы") }
        if last == "я" { return String(n.dropLast()) + "и" }
        if last == "й" || last == "ь" { return String(n.dropLast()) + "я" }
        if isConsonant(last) { return n + "а" }
        return n
    }

    /// «Алина» → «Алине», «Лев» → «Льву» (кому): a best-effort dative of a first name.
    static func nameDat(_ name: String) -> String {
        let n = name.trimmingCharacters(in: .whitespaces)
        if let stem = nameStem[n] { return stem + "у" }
        guard let last = n.last else { return n }
        if n.hasSuffix("ия") { return String(n.dropLast()) + "и" }
        if last == "а" || last == "я" { return String(n.dropLast()) + "е" }
        if last == "й" || last == "ь" { return String(n.dropLast()) + "ю" }
        if isConsonant(last) { return n + "у" }
        return n
    }

    /// The first word of a name («Алина Ким» → «Алина»).
    static func firstName(_ name: String) -> String {
        String(name.split(separator: " ").first ?? Substring(name))
    }
}

/// A message author's avatar in the dock style: a thin raised n3 ring with the line2 outline.
struct ChatRingAvatar: View {
    var user: UserInfo?
    var size: CGFloat

    var body: some View {
        Group {
            if let user {
                Avatar(user: user, size: size - 4)
            } else {
                Avatar(initials: "?", tone: AvatarTone(serverColor: 0), size: size - 4)
            }
        }
        .frame(width: size, height: size)
        .background(Cd.n3, in: Circle())
        .overlay(Circle().stroke(Cd.line2, lineWidth: 1))
        .shadow(color: .black.opacity(0.18), radius: 2, y: 1)
    }
}

/// «Новые сообщения» above the first message that was unread when the chat opened.
struct ChatNewMessagesLine: View {
    var body: some View {
        HStack(spacing: 12) {
            Rectangle().fill(Cd.accent.opacity(0.45)).frame(height: 1)
            Text("Новые сообщения")
                .font(.onest(12.5, .semibold, relativeTo: .caption))
                .foregroundStyle(Cd.accentInk)
                .fixedSize()
            Rectangle().fill(Cd.accent.opacity(0.45)).frame(height: 1)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 10)
        .accessibilityElement(children: .combine)
    }
}

extension VerticalAlignment {
    private enum ChatBubbleBottom: AlignmentID {
        static func defaultValue(in d: ViewDimensions) -> CGFloat { d[.bottom] }
    }

    /// The bottom of a bubble (the group author's avatar sits level with it, above reactions).
    static let chatBubbleBottom = VerticalAlignment(ChatBubbleBottom.self)
}

/// «Сегодня» between two hairlines.
struct ChatDayDivider: View {
    var text: String

    var body: some View {
        ChatDayPill(text: text)
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
            .accessibilityElement(children: .combine)
    }
}

/// Telegram's date capsule: in the list between days, and floating over it while it scrolls.
struct ChatDayPill: View {
    var text: String

    var body: some View {
        Text(text)
            .font(.onest(13, .semibold, relativeTo: .footnote))
            .foregroundStyle(Cd.inkMuted)
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, 10)
            .padding(.vertical, 4)
            .background(Cd.n3.opacity(0.92), in: Capsule())
    }
}

/// A service line («Алина создала группу») or a call record with its icon.
struct ChatServiceLine: View {
    var message: ChatMessage

    var body: some View {
        HStack(spacing: 6) {
            if let call = message.call {
                let missed = call.reason == "missed" || call.reason == "cancelled" || call.reason == "declined"
                Image(systemName: call.video ? "video.fill" : "phone.fill")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(missed ? Cd.danger : Cd.success)
            }
            emojiText(message.text.isEmpty ? "Служебное сообщение" : message.text, font: .onest(13, .medium, relativeTo: .footnote), size: 13)
                .foregroundStyle(Cd.inkMuted)
                .multilineTextAlignment(.center)
            if let call = message.call {
                if call.durationS > 0 {
                    Text(ChatFormat.duration(ms: call.durationS * 1000))
                        .font(.onest(11.5, relativeTo: .caption2))
                        .foregroundStyle(Cd.inkFaint)
                }
                Text(RuFormat.time(message.createdAt))
                    .font(.onest(11.5, relativeTo: .caption2))
                    .foregroundStyle(Cd.inkFaint)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 6)
        .background(Cd.n3, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .frame(maxWidth: .infinity)
        .padding(.vertical, 6)
        .accessibilityElement(children: .combine)
    }
}

/// «изменено 22:38 ✓✓» inside a bubble (Telegram's `ChatMessageDateAndStatusNode`, 11 pt). The
/// status sits in a slot of a fixed width (the double check's): clock → check → two checks never
/// change the meta's width, so nothing moves when a message is delivered or read.
struct ChatMessageMeta: View {
    var message: ChatMessage
    var mine: Bool
    var read: Bool
    var tint: Color

    /// The status slot (the double check: two 10 pt checks 4.5 pt apart) and the bell's.
    static let statusWidth: CGFloat = 17
    static let bellWidth: CGFloat = 11
    static let spacing: CGFloat = 3
    /// The least room between the last word and the time.
    static let gap: CGFloat = 6
    static let font = Font.onest(11, .medium, relativeTo: .caption2)

    var body: some View {
        HStack(spacing: Self.spacing) {
            if message.silent {
                Image(systemName: "bell.slash.fill").font(.system(size: 9))
                    .frame(width: Self.bellWidth)
            }
            Text((message.edited ? "изменено\u{00A0}" : "") + RuFormat.time(message.createdAt)).monospacedDigit()
            if mine {
                Group {
                    switch message.delivery {
                    case .sending:
                        Image(systemName: "clock").font(.system(size: 10, weight: .semibold))
                    case .failed:
                        Image(systemName: "xmark").font(.system(size: 10, weight: .bold)).foregroundStyle(Cd.danger)
                    case .sent:
                        if read {
                            ZStack(alignment: .leading) {
                                Image(systemName: "checkmark")
                                Image(systemName: "checkmark").offset(x: 4.5)
                            }
                            .font(.system(size: 10, weight: .bold))
                        } else {
                            Image(systemName: "checkmark").font(.system(size: 10, weight: .bold))
                        }
                    }
                }
                .frame(width: Self.statusWidth, alignment: .leading)
                .contentTransition(.symbolEffect(.replace))
                .accessibilityLabel(message.delivery == .sending ? "Отправляется" : message.delivery == .failed ? "Не отправлено" : (read ? "Прочитано" : "Отправлено"))
            }
        }
        .font(Self.font)
        .foregroundStyle(tint)
        .lineLimit(1)
        .fixedSize()
    }

    /// Invisible room at the end of a message text, exactly as wide as the meta plus the gap before
    /// it: the meta is drawn over it (at the bubble's trailing edge) when it fits on the last line,
    /// otherwise the whole ghost wraps and the meta gets a line of its own. The time is set in the
    /// meta's own font (scaled with Dynamic Type, monospaced digits); the icons have fixed sizes, so
    /// their room is a transparent picture of their exact width. Word joiners keep it in one piece.
    @MainActor
    static func ghost(_ m: ChatMessage, mine: Bool) -> Text {
        let joiner = Text(verbatim: "\u{2060}")
        var lead = gap
        if m.silent { lead += bellWidth + spacing }
        let time = Text(verbatim: (m.edited ? "изменено\u{00A0}" : "") + RuFormat.time(m.createdAt))
            .font(font)
            .monospacedDigit()
            .foregroundStyle(Color.clear)
        let head = Text("\(ChatGhostSpace.text(lead))\(joiner)\(time)")
        guard mine else { return head }
        return Text("\(head)\(joiner)\(ChatGhostSpace.text(spacing + statusWidth))")
    }

    /// The same room as a string (the chat list's preview line, where an inline picture won't do).
    static func placeholder(_ m: ChatMessage, mine: Bool) -> String {
        // Trailing whitespace hangs past the line end and reserves nothing, so the room for the
        // ticks / bell is held by real (invisible) glyphs, never by spaces at the end.
        var s = "\u{2003}\u{2003}"
        if m.silent { s += "MM" }
        // A no-break space: «изменено 22:38 ✓✓» moves to its own line as a whole.
        if m.edited { s += "изменено\u{00A0}" }
        s += RuFormat.time(m.createdAt)
        if mine { s += "MMM" }
        return s
    }
}

/// A reply's quote: a 3 pt bar, the author and one line. Never greedy by itself: in a bubble it is
/// measured by its one line (≤ the bubble's maximum, then cut with «…») and its plate is stretched
/// to the bubble's width by the bubble (`ChatBubblePart.fill`).
struct ChatQuote: View {
    var author: String
    var text: String
    var onAccent: Bool
    var symbol: String? = nil
    var voice: VoiceQuote? = nil
    /// Layer 20: a photo quote — the picture cut from the original (`photoMedia`).
    var photo: PhotoQuote? = nil
    var photoMedia: MediaRef? = nil
    /// Room kept at the end (the deck's counter sits there).
    var trailingInset: CGFloat = 8

    var body: some View {
        let bar = onAccent ? Color.white.opacity(0.85) : Cd.accentInk
        HStack(spacing: 8) {
            RoundedRectangle(cornerRadius: 1.5).fill(bar).frame(width: 3)
            if let photo {
                ChatPhotoQuoteThumb(media: photoMedia, quote: photo)
            }
            if let symbol {
                Image(systemName: symbol).font(.system(size: 14, weight: .semibold)).foregroundStyle(bar)
            }
            VStack(alignment: .leading, spacing: 1) {
                emojiText(author, font: .onest(13, .semibold, relativeTo: .footnote), size: 13)
                    .foregroundStyle(bar)
                    .lineLimit(1)
                HStack(spacing: 4) {
                    if let voice {
                        Image(systemName: "play.fill").font(.system(size: 9)).foregroundStyle(bar)
                        Text("\(ChatFormat.duration(ms: voice.fromMs)) – \(ChatFormat.duration(ms: voice.toMs))")
                            .font(.onest(12, .semibold, relativeTo: .caption))
                            .foregroundStyle(bar)
                            .lineLimit(1)
                            .fixedSize()
                    }
                    emojiText(text, font: .onest(13, relativeTo: .footnote), size: 13)
                        .foregroundStyle(onAccent ? Color.white.opacity(0.85) : Cd.inkMuted)
                        .lineLimit(1)
                }
            }
        }
        .padding(.vertical, 4)
        .padding(.trailing, trailingInset)
        // Its ideal width is its content's (one line); offered more, the plate fills it.
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(onAccent ? Color.white.opacity(0.14) : Cd.ink.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .fixedSize(horizontal: false, vertical: true)
        .contentShape(Rectangle())
    }
}

/// Reaction pills; mine outlined in the accent. A tap toggles. Inside a bubble (Telegram, the web's
/// `.cd-bubble .cd-reaction`) they sit on a wash of the bubble's own colour: on my accent bubble a
/// translucent white, mine a stronger white with a white edge. Telegram's chips: 30 pt high, the
/// emoji 20, 11 pt sides, the count 11 medium, 6 pt apart; they wrap into rows.
struct ChatReactionsStrip: View {
    enum Surface {
        /// Under a bubble-less message (sticker, video message, a server feed row).
        case plain
        /// Inside an incoming bubble.
        case bubble
        /// Inside my accent bubble.
        case onAccent
    }

    static let chipHeight: CGFloat = 30

    var reactions: [ReactionCount]
    var surface: Surface = .plain
    /// The rows are never wider than this.
    var maxWidth: CGFloat = .infinity
    /// Rows start at the trailing edge (under my bubble-less message).
    var trailing = false
    /// The meta whose room the last row keeps (the bubble draws it at its trailing edge).
    var reserve: ChatMessageMeta? = nil
    var enabled = true
    var toggle: (String) -> Void

    var body: some View {
        ChatReactionFlow(spacing: 6, maxWidth: maxWidth, trailing: trailing) {
            ForEach(reactions, id: \.emoji) { r in
                Button { toggle(r.emoji) } label: {
                    HStack(spacing: 4) {
                        EmojiImage(r.emoji, size: 20)
                        Text("\(r.count)")
                            .font(.onest(11, .medium, relativeTo: .caption2))
                            .monospacedDigit()
                            .contentTransition(.numericText())
                            .foregroundStyle(ink(r.mine))
                    }
                    .padding(.horizontal, 11)
                    .frame(height: Self.chipHeight)
                    .background(fill(r.mine), in: Capsule())
                    .overlay(Capsule().stroke(edge(r.mine), lineWidth: 1))
                    .fixedSize()
                }
                .buttonStyle(.plain)
                .allowsHitTesting(enabled)
                .accessibilityLabel("\(r.emoji) \(r.count)")
            }
            if let reserve {
                reserve
                    .frame(height: Self.chipHeight)
                    .padding(.trailing, 3)
                    .hidden()
                    .accessibilityHidden(true)
            }
        }
    }

    private func ink(_ mine: Bool) -> Color {
        switch surface {
        case .onAccent: return .white
        case .plain, .bubble: return mine ? Cd.accentInk : Cd.inkMuted
        }
    }

    private func fill(_ mine: Bool) -> Color {
        switch surface {
        case .plain: return mine ? Cd.accentSoft : Cd.n3
        case .bubble: return mine ? Cd.accentSoft : Cd.ink.opacity(0.08)
        case .onAccent: return Color.white.opacity(mine ? 0.3 : 0.16)
        }
    }

    private func edge(_ mine: Bool) -> Color {
        guard mine else { return .clear }
        return surface == .onAccent ? Color.white.opacity(0.55) : Cd.accent
    }
}

/// Under a message with a thread: «💬 12 ответов · 22:40» — opens it.
struct ChatThreadChip: View {
    @Environment(AppModel.self) private var app
    var thread: ThreadSummary
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 4) {
                HStack(spacing: -5) {
                    ForEach(thread.participants.prefix(3), id: \.self) { id in
                        if let u = app.users.user(id) {
                            Avatar(user: u, size: 18).overlay(Circle().stroke(Cd.n1, lineWidth: 1.5))
                        }
                    }
                }
                Image(systemName: "bubble.left.and.text.bubble.right")
                    .font(.system(size: 12, weight: .semibold))
                    .padding(.leading, 2)
                Text("\(thread.replies) \(RuFormat.plural(thread.replies, "ответ", "ответа", "ответов"))" + (thread.lastReplyAt.map { " · " + RuFormat.listTime($0) } ?? ""))
                    .font(.onest(13, .semibold, relativeTo: .footnote))
            }
            .foregroundStyle(Cd.accentInk)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Cd.n3, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        }
        .buttonStyle(.plain)
        .onAppear { app.users.ensure(thread.participants) }
    }
}

/// A DM / group bubble row: alignment, the bubble, thread chip, reactions, the failed mark.
struct ChatBubbleRow: View {
    @Environment(AppModel.self) private var app
    @Environment(\.chatListWidth) private var listWidth
    let message: ChatMessage
    let store: ChatStore
    var showAuthor: Bool
    var tail: Bool
    var interactive = true
    var actions = ChatRowActions()
    /// Groups: incoming bubbles leave room for the author's avatar…
    var avatarSlot = false
    /// …shown at the last bubble of a run.
    var showAvatar = false
    /// A jump to this message: the bubble (not the row) flashes, like Telegram.
    var flash = false
    /// The first bubble of a run (its top corner on the speaker's side stays round).
    var first = true
    /// Select mode: an incoming row slides right by this to make room for the check (mine stay put).
    /// A slide, never a narrower bubble; capped by the room beside the bubble.
    var selectShift: CGFloat = 0
    @State private var bubbleWidth: CGFloat = 0

    var body: some View {
        let mine = store.isMine(message)
        // Telegram: the bubble's maximum is counted from the list width, not from what is left of
        // the row — so nothing beside it (the select check, the failed mark) ever narrows it.
        let bubbleMax = ChatBubbleMetrics.maxWidth(list: listWidth ?? ChatScreenInsets.width, avatar: avatarSlot && !mine)
        let bare = ChatBubble.isBare(message, showAuthor: showAuthor)
        HStack(alignment: .chatBubbleBottom, spacing: 6) {
            if mine { Spacer(minLength: 0) }
            if avatarSlot && !mine {
                if showAvatar {
                    ChatRingAvatar(user: message.authorID.flatMap { app.users.user($0) }, size: 34)
                        .onTapGesture {
                            // A group member: not the DM the profile came from (that one is found by the profile).
                            if interactive, let id = message.authorID { app.push(.user(id, conversationID: nil)) }
                        }
                        .accessibilityHidden(true)
                } else {
                    Color.clear.frame(width: 34, height: 1)
                }
            }
            VStack(alignment: mine ? .trailing : .leading, spacing: 4) {
                ChatBubble(message: message, store: store, mine: mine, showAuthor: showAuthor, tail: tail, interactive: interactive, actions: actions, maxWidth: bubbleMax, flash: flash, first: first)
                    .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { w in
                        if !mine { bubbleWidth = w }
                    }
                    .alignmentGuide(.chatBubbleBottom) { d in d[.bottom] }
                // What hangs under the bubble stays in select mode too (only inert), so the row's
                // height doesn't change when it opens.
                // Layer 12: the bot's buttons under its message.
                if let keyboard = message.inlineKeyboard {
                    ChatInlineKeyboard(message: message, keyboard: keyboard)
                        .allowsHitTesting(interactive)
                }
                // The launch build has no threads and no channel comments.
                if !Launch.mvp, let thread = message.thread {
                    ChatThreadChip(thread: thread) { if interactive { actions.openThread(message) } }
                }
                // Inside the bubble when there is one (Telegram); under a sticker / video message /
                // a photo without a caption, at the bubble's edge.
                if !message.reactions.isEmpty, bare {
                    ChatReactionsStrip(reactions: message.reactions, maxWidth: bubbleMax, trailing: mine, enabled: interactive) {
                        store.toggleReaction($0, on: message)
                    }
                }
            }
            if message.delivery == .failed {
                Button { actions.failed(message) } label: {
                    Image(systemName: "exclamationmark.circle.fill")
                        .font(.system(size: 20))
                        .foregroundStyle(Cd.danger)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Не отправлено — что сделать")
                .padding(.bottom, 2)
            }
            if !mine { Spacer(minLength: 0) }
        }
        // The list pads rows by 10: an incoming row may slide 6 into it, never off the screen.
        .offset(x: mine ? 0 : min(selectShift, max(0, spareWidth(list: listWidth ?? ChatScreenInsets.width) + 6)))
    }

    /// The room on the right of an incoming bubble (the row is the list width less its 10 pt pads).
    private func spareWidth(list: CGFloat) -> CGFloat {
        list - 20 - (avatarSlot ? 40 : 0) - (message.delivery == .failed ? 26 : 0) - bubbleWidth
    }
}

/// The bubble itself (`.cd-bubble`): mine in the accent, theirs on n3, Telegram's corners and tail,
/// the time at the bubble's bottom-trailing corner (on the last line of the text or of the
/// reactions when it fits, else on a line of its own) and reactions inside at the bottom.
/// It hugs its widest part and is never wider than `maxWidth` (`ChatBubbleColumn`).
struct ChatBubble: View {
    @Environment(AppModel.self) private var app
    @Environment(\.chatListWidth) private var listWidth
    let message: ChatMessage
    let store: ChatStore
    var mine: Bool
    var showAuthor: Bool
    var tail: Bool
    var interactive: Bool
    var actions: ChatRowActions
    /// The bubble's maximum width (`ChatBubbleMetrics.maxWidth`).
    var maxWidth: CGFloat
    var flash = false
    var first = true

    var body: some View {
        let failed = message.delivery == .failed
        let onAccent = mine && !failed
        let ink: Color = onAccent ? .white : Cd.ink
        let faint: Color = onAccent ? Color.white.opacity(0.75) : Cd.inkFaint
        let visual = message.media.flatMap { ($0.kind == .photo || $0.kind == .video) ? $0 : nil }
        let audio = message.media.flatMap { ($0.kind == .voice || $0.kind == .audio) ? $0 : nil }
        let file = message.media.flatMap { $0.kind == .file ? $0 : nil }
        // Layer 13: a video message — a circle without a bubble, the time under it.
        let round = message.media.flatMap { $0.kind == .round ? $0 : nil }
        // Layer 14: a sticker / a GIF — no bubble either (a GIF with a caption keeps one).
        let sticker = message.sticker
        let gif = message.gif
        let picture = visual != nil || round != nil || sticker != nil || gif != nil
        let bare = Self.isBare(message, showAuthor: showAuthor)
        // A picture without a bubble is rounded on all four corners (no tail corner).
        let shape = bubbleShape(tail: tail && !bare)
        // Media inside a bubble: 2 pt in, the bubble's radius − 1; bare, the picture is the bubble.
        let inset: CGFloat = bare ? 0 : ChatBubbleMetrics.mediaInset
        let mediaRadius = max(4, Appearance.bubbleRadius - 1)
        let pictureRadius = bare ? Appearance.bubbleRadius : mediaRadius
        let box = ChatBubbleMetrics.mediaBox(list: listWidth ?? ChatScreenInsets.width, bubbleMax: maxWidth)
        let gifWidth = min(260, box.width)
        let read = store.isRead(message)
        let meta = ChatMessageMeta(message: message, mine: mine, read: read, tint: faint)
        // Where the time goes: over a picture without a caption; into the last row of reactions
        // inside the bubble; at the end of the text; else in its own corner (voice, file, poll).
        let reactionsInside = !bare && !message.reactions.isEmpty
        let metaOverPicture = message.text.isEmpty && picture
        let metaAfterReactions = reactionsInside && !metaOverPicture
        let metaAfterText = !message.text.isEmpty && !metaAfterReactions
        let metaCorner = message.text.isEmpty && !picture && !reactionsInside
        // With a photo / album / GIF / map the bubble is as wide as it: the caption wraps to it.
        let mediaWidth: CGFloat? = {
            if message.album.count > 1 { return box.width }
            if let visual { return ChatVisualMedia.displaySize(visual, box: box).width }
            if let gif, !bare { return ChatGifContent.size(gif, maxWidth: gifWidth).width }
            if message.location != nil { return min(ChatLocationContent.size.width, maxWidth - 2 * inset) }
            return nil
        }()
        let textFirst = !showAuthor && message.viaBotID == nil && !message.forwarded && message.reply == nil
            && message.storyReply == nil && message.withheld == nil && message.media == nil
            && sticker == nil && gif == nil && message.poll == nil && message.location == nil

        ChatBubbleColumn(maxWidth: mediaWidth ?? (maxWidth - 2 * inset), spacing: 4) {
            if showAuthor {
                // The author's name opens their profile (Telegram).
                // The web's `.ch-who`: 14/18 semibold in the accent ink.
                emojiText(app.users.name(message.authorID), font: .onest(14, .semibold, relativeTo: .footnote), size: 14)
                    .foregroundStyle(Cd.accentInk)
                    .lineLimit(1)
                    .padding(.horizontal, 9)
                    .padding(.top, 4)
                    .contentShape(Rectangle())
                    .onTapGesture {
                        if interactive, let id = message.authorID { app.push(.user(id, conversationID: nil)) }
                    }
                    .accessibilityAddTraits(interactive && message.authorID != nil ? .isButton : [])
                    .accessibilityHint(interactive && message.authorID != nil ? "Открыть профиль" : "")
            }
            // Layer 12: sent through a bot's Mini App.
            if let via = message.viaBotID {
                Text("через @\(app.botHandle(via))")
                    .font(.onest(12, .medium, relativeTo: .caption))
                    .foregroundStyle(onAccent ? Color.white.opacity(0.8) : Cd.inkFaint)
                    .lineLimit(1)
                    .padding(.horizontal, 9)
                    .padding(.top, showAuthor ? 0 : 4)
            }
            if message.forwarded {
                // «Переслано от …» opens that person's profile (Telegram).
                VStack(alignment: .leading, spacing: 0) {
                    Text("Переслано от")
                        .font(.onest(12, relativeTo: .caption))
                        .foregroundStyle(onAccent ? Color.white.opacity(0.75) : Cd.inkFaint)
                        .lineLimit(1)
                    emojiText(message.forwardFromUserID.map { app.users.name($0) } ?? message.forwardFromName ?? "Участник", font: .onest(13, .semibold, relativeTo: .footnote), size: 13)
                        .foregroundStyle(onAccent ? .white : Cd.accentInk)
                        .lineLimit(1)
                }
                .padding(.horizontal, 9)
                .padding(.top, showAuthor ? 0 : 4)
                .contentShape(Rectangle())
                .onTapGesture { openForwarded() }
                .accessibilityElement(children: .combine)
                .accessibilityAddTraits(interactive && message.forwardFromUserID != nil ? .isButton : [])
                .accessibilityHint(interactive && message.forwardFromUserID != nil ? "Открыть профиль" : "")
                .onAppear { if let id = message.forwardFromUserID { app.users.ensure([id]) } }
            }
            if let reply = message.reply, !message.replies.isEmpty {
                ChatQuoteDeck(quotes: [reply] + message.replies, onAccent: onAccent) { id in if interactive { actions.jump(id) } }
                    .padding(.horizontal, 6)
                    .padding(.top, 6)
                    .chatBubblePart(.fill)
            } else if let reply = message.reply {
                ChatQuote(
                    author: reply.authorID.map { app.users.name($0) } ?? "Сообщение",
                    text: reply.deleted ? "Сообщение удалено" : (reply.text.isEmpty ? "Сообщение" : reply.text),
                    onAccent: onAccent, voice: reply.voice, photo: reply.photo, photoMedia: reply.photo != nil ? actions.photoOf?(reply) : nil
                )
                .onTapGesture { if interactive { actions.tapQuote(reply) } }
                .padding(.horizontal, 6)
                .padding(.top, 6)
                .chatBubblePart(.fill)
            }
            // The launch build has no stories: a story reply shows as a plain message.
            if !Launch.mvp, let story = message.storyReply {
                ChatQuote(author: app.users.name(story.ownerID), text: "История", onAccent: onAccent, symbol: "circle.dashed")
                    .onTapGesture { if interactive { actions.openStory(story.ownerID) } }
                    .padding(.horizontal, 6)
                    .padding(.top, 6)
                    .chatBubblePart(.fill)
            }
            if let why = message.withheld {
                ChatWithheld(text: why, tint: faint)
            }
            if message.album.count > 1 {
                ChatVeil(active: message.spoiler || message.sensitive != nil, label: message.sensitive, radius: mediaRadius) {
                    ChatAlbumGrid(message: message, width: box.width, radius: mediaRadius, mine: mine && !message.isLocal) { i in
                        if interactive { actions.openAlbum?(message, i) }
                    } act: { a, i in
                        if interactive { actions.albumAction?(a, message, i) }
                    }
                }
            } else if let visual {
                ChatVeil(active: message.spoiler || message.sensitive != nil, label: message.sensitive, radius: pictureRadius) {
                    ChatVisualMedia(message: message, media: visual, radius: pictureRadius, box: box)
                        .chatGallerySource(message, 0)
                        .overlay(alignment: .bottomTrailing) {
                            if message.text.isEmpty {
                                ChatMessageMeta(message: message, mine: mine, read: read, tint: .white)
                                    .padding(.horizontal, 6)
                                    .padding(.vertical, 2)
                                    .background(Color.black.opacity(0.4), in: Capsule())
                                    .padding(6)
                            }
                        }
                        .onTapGesture { if interactive { actions.openMedia(message) } }
                }
            }
            if let round {
                VStack(alignment: .trailing, spacing: 4) {
                    ChatRoundContent(message: message, media: round, interactive: interactive)
                    if let open = actions.openVoiceText, !message.isLocal {
                        ChatVoiceTextButton(onAccent: false) { open(message) }
                    }
                    if message.text.isEmpty {
                        ChatMessageMeta(message: message, mine: mine, read: read, tint: failed ? Cd.danger : Cd.inkFaint)
                            .padding(.horizontal, 6)
                            .padding(.vertical, 1)
                            .background(Cd.n3.opacity(0.85), in: Capsule())
                    }
                }
                .padding(bare ? 0 : 2)
            }
            if let sticker {
                ChatStickerContent(message: message, sticker: sticker, mine: mine, read: read, showMeta: message.text.isEmpty) {
                    if interactive { actions.openStickerSet(sticker.setID) }
                }
                .padding(bare ? 0 : 2)
            }
            if let gif {
                ChatGifContent(gif: gif, maxWidth: gifWidth, radius: bare ? 14 : mediaRadius, interactive: interactive)
                    .overlay(alignment: .bottomTrailing) {
                        if message.text.isEmpty {
                            ChatMessageMeta(message: message, mine: mine, read: read, tint: .white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 2)
                                .background(Color.black.opacity(0.4), in: Capsule())
                                .padding(6)
                                .allowsHitTesting(false)
                        }
                    }
            }
            if let poll = message.poll {
                ChatPollContent(message: message, poll: poll, store: store, onAccent: onAccent, interactive: interactive) { option in
                    actions.voters(message, option)
                }
                .padding(.horizontal, 10)
                .padding(.top, 6)
            }
            if let place = message.location {
                ChatLocationContent(message: message, place: place, onAccent: onAccent, radius: mediaRadius, interactive: interactive)
            }
            if let audio {
                ChatVoiceContent(message: message, media: audio, onAccent: onAccent, openText: actions.openVoiceText)
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
            }
            if let file {
                ChatFileContent(message: message, media: file, onAccent: onAccent)
                    .padding(.horizontal, 6)
                    .padding(.top, 4)
            }
            // A bot's card (title, big line, caption) instead of its fallback text.
            if let card = message.card {
                ChatBotCard(card: card, onAccent: onAccent)
                    .padding(.horizontal, 9)
                    .padding(.top, textFirst ? 5 : 2)
            }
            if !message.text.isEmpty, message.card == nil {
                let jumbo = ChatFormat.isJumbo(message, stickers: app.stickers)
                let size: CGFloat = jumbo
                    ? UIFontMetrics(forTextStyle: .largeTitle).scaledValue(for: 34 * Appearance.textScale)
                    : EmojiFontSize.pointSize(of: .cdBody)
                // The ghost keeps the meta's room on the last line (or wraps whole onto its own).
                let ghost: Text = metaAfterText ? ChatMessageMeta.ghost(message, mine: mine) : Text(verbatim: "")
                Text("\(ChatFormat.messageText(message, onAccent: onAccent, pointSize: size, stickers: app.stickers))\(ghost)")
                    .font(jumbo ? .onest(34, relativeTo: .largeTitle) : .cdBody)
                    .italic(message.isEncrypted)
                    .foregroundStyle(ink)
                    .tint(onAccent ? .white : Cd.accentInk)
                    .fixedSize(horizontal: false, vertical: true)
                    // Telegram: 11 pt at the sides, 7 above (when the text opens the bubble), 6 below.
                    .padding(.horizontal, 9)
                    .padding(.top, textFirst ? 5 : 2)
                    .padding(.bottom, 4)
                    .customEmojiLoader(message, stickers: app.stickers)
            }
            if metaAfterText {
                meta
                    .padding(.trailing, 9)
                    .padding(.bottom, 3)
                    .chatBubblePart(.meta)
            }
            if reactionsInside {
                ChatReactionsStrip(
                    reactions: message.reactions, surface: onAccent ? .onAccent : .bubble,
                    reserve: metaAfterReactions ? meta : nil, enabled: interactive
                ) {
                    store.toggleReaction($0, on: message)
                }
                .padding(.horizontal, 6)
                .padding(.top, message.text.isEmpty ? 2 : 0)
                .padding(.bottom, 4)
            }
            if metaAfterReactions {
                meta
                    .frame(height: ChatReactionsStrip.chipHeight)
                    .padding(.trailing, 9)
                    .padding(.bottom, 4)
                    .chatBubblePart(.meta)
            }
        }
        .padding(inset)
        // Voice / file / poll without a caption or reactions: the meta in its own corner.
        .overlay(alignment: .bottomTrailing) {
            if metaCorner {
                meta
                    .padding(.trailing, 11)
                    .padding(.bottom, 7)
            }
        }
        .padding(.bottom, metaCorner ? 16 : 0)
        .background(bare ? Color.clear : (failed ? Cd.dangerSoft : (mine ? Cd.bubbleOut : Cd.bubbleIn)), in: shape)
        .overlay { if failed && !bare { shape.stroke(Cd.danger, lineWidth: 1) } }
        .overlay {
            if flash {
                shape.fill(mine ? Color.black.opacity(0.22) : Cd.accent.opacity(0.24))
                    .allowsHitTesting(false)
                    .transition(.opacity)
            }
        }
        .clipShape(shape)
        .opacity(message.delivery == .sending && message.progress == nil ? 0.75 : 1)
        // Only a failed bubble reacts to a tap as a whole (links, players and polls keep theirs).
        .simultaneousGesture(TapGesture().onEnded { actions.failed(message) }, including: interactive && failed ? .all : .subviews)
        // A bubble changes size only when its content does (a reaction, an edit): one 250 ms move
        // of its bounds, no spring. Delivery / read marks never resize it (the status slot is fixed).
        .animation(ChatBubbleMetrics.resize, value: message.reactions)
        .animation(ChatBubbleMetrics.resize, value: message.text)
        .accessibilityElement(children: .contain)
    }

    /// A picture alone (photo / video / video message / sticker / GIF without a caption, quote or
    /// author line) stands without a bubble.
    static func isBare(_ message: ChatMessage, showAuthor: Bool) -> Bool {
        let m = message.media
        let picture = m?.kind == .photo || m?.kind == .video || m?.kind == .round || message.sticker != nil || message.gif != nil
        return picture && message.text.isEmpty && message.reply == nil && !message.forwarded && !showAuthor && message.storyReply == nil
    }

    private func openForwarded() {
        guard interactive, let id = message.forwardFromUserID else { return }
        app.push(.user(id, conversationID: nil))
    }

    /// Telegram's corners: «Скругление пузырей» (16 by default) outside a run, half of it where
    /// bubbles of one run meet on the speaker's side, and the last one ends in the tail.
    private func bubbleShape(tail: Bool) -> ChatBubbleShape {
        ChatBubbleShape(mine: mine, radius: Appearance.bubbleRadius, mergedTop: !first, mergedBottom: !self.tail, tail: tail)
    }
}

/// A Telegram bubble: big corners, smaller ones (half) on the speaker's side where it meets the
/// next bubble of the same run, and on the last one a tail that curls out of the bottom corner on
/// the speaker's side (6 pt past the frame, into the row's padding).
struct ChatBubbleShape: Shape {
    var mine: Bool
    var radius: CGFloat
    var mergedTop = false
    var mergedBottom = false
    var tail = false

    func path(in rect: CGRect) -> Path {
        let w = rect.width
        let h = rect.height
        let big = min(radius, w / 2, h / 2)
        let small = min(max(4, radius / 2), big)
        // Drawn for the right side (mine); mirrored for theirs.
        let topOuter = mergedTop ? small : big
        let bottomOuter = mergedBottom ? small : big
        var p = Path()
        p.move(to: CGPoint(x: big, y: 0))
        p.addLine(to: CGPoint(x: w - topOuter, y: 0))
        p.addArc(tangent1End: CGPoint(x: w, y: 0), tangent2End: CGPoint(x: w, y: topOuter), radius: topOuter)
        if tail && h >= 20 {
            p.addLine(to: CGPoint(x: w, y: h - 16))
            p.addCurve(to: CGPoint(x: w + 6, y: h), control1: CGPoint(x: w, y: h - 6), control2: CGPoint(x: w + 2, y: h - 1.5))
            p.addCurve(to: CGPoint(x: w - 12, y: h - 2.5), control1: CGPoint(x: w + 0.5, y: h + 0.5), control2: CGPoint(x: w - 7, y: h))
            p.addQuadCurve(to: CGPoint(x: w - 20, y: h), control: CGPoint(x: w - 15, y: h))
        } else {
            p.addLine(to: CGPoint(x: w, y: h - bottomOuter))
            p.addArc(tangent1End: CGPoint(x: w, y: h), tangent2End: CGPoint(x: w - bottomOuter, y: h), radius: bottomOuter)
        }
        p.addLine(to: CGPoint(x: big, y: h))
        p.addArc(tangent1End: CGPoint(x: 0, y: h), tangent2End: CGPoint(x: 0, y: h - big), radius: big)
        p.addLine(to: CGPoint(x: 0, y: big))
        p.addArc(tangent1End: CGPoint(x: 0, y: 0), tangent2End: CGPoint(x: big, y: 0), radius: big)
        p.closeSubpath()
        if !mine {
            p = p.applying(CGAffineTransform(a: -1, b: 0, c: 0, d: 1, tx: w, ty: 0))
        }
        return p.offsetBy(dx: rect.minX, dy: rect.minY)
    }
}

/// A server channel row (`.msg`): avatar + name + time on the first of a run; a message that
/// mentions me gets the orange wash with a bar on the left.
struct ChatFeedRow: View {
    @Environment(AppModel.self) private var app
    let message: ChatMessage
    let store: ChatStore
    var head: Bool
    var interactive = true
    var actions = ChatRowActions()

    var body: some View {
        let author = app.users.user(message.authorID)
        let mine = store.isMine(message)
        let mentionsMe = !mine && Self.mentions(message.text, username: app.connection.myUsername)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .top, spacing: 12) {
                if head {
                    ChatRingAvatar(user: author, size: 40)
                        .onTapGesture {
                            if interactive, let id = message.authorID { app.push(.user(id, conversationID: nil)) }
                        }
                } else {
                    Color.clear.frame(width: 40, height: 1)
                }
                VStack(alignment: .leading, spacing: 4) {
                    if head {
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            // Discord's rhythm (the web's --type-name / --type-time): the name 16 medium, the time 12.
                            emojiText(mine ? (app.me?.name ?? "Вы") : app.users.name(message.authorID), font: .onest(16, .medium, relativeTo: .body), size: 16)
                                .foregroundStyle(Cd.ink)
                                .lineLimit(1)
                                .onTapGesture {
                                    if interactive, !mine, let id = message.authorID { app.push(.user(id, conversationID: nil)) }
                                }
                            if author?.isBot == true {
                                Text("БОТ")
                                    .font(.onest(10, .bold, relativeTo: .caption2))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 5)
                                    .padding(.vertical, 1)
                                    .background(Cd.accent, in: RoundedRectangle(cornerRadius: 4))
                            }
                            Text(RuFormat.time(message.createdAt))
                                .font(.cdCaption)
                                .foregroundStyle(Cd.inkFaint)
                        }
                    }
                    if message.forwarded {
                        HStack(spacing: 4) {
                            Text("Переслано от")
                                .font(.onest(12.5, relativeTo: .caption))
                                .foregroundStyle(Cd.inkFaint)
                            emojiText(message.forwardFromUserID.map { app.users.name($0) } ?? message.forwardFromName ?? "Участник", font: .onest(12.5, .semibold, relativeTo: .caption), size: 12.5)
                                .foregroundStyle(Cd.accentInk)
                                .lineLimit(1)
                        }
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if interactive, let id = message.forwardFromUserID { app.push(.user(id, conversationID: nil)) }
                        }
                        .accessibilityElement(children: .combine)
                        .accessibilityAddTraits(message.forwardFromUserID != nil ? .isButton : [])
                        .onAppear { if let id = message.forwardFromUserID { app.users.ensure([id]) } }
                    }
                    if let reply = message.reply, !message.replies.isEmpty {
                        ChatQuoteDeck(quotes: [reply] + message.replies, onAccent: false) { id in if interactive { actions.jump(id) } }
                    } else if let reply = message.reply {
                        ChatQuote(
                            author: reply.authorID.map { app.users.name($0) } ?? "Сообщение",
                            text: reply.deleted ? "Сообщение удалено" : (reply.text.isEmpty ? "Сообщение" : reply.text),
                            onAccent: false, voice: reply.voice, photo: reply.photo, photoMedia: reply.photo != nil ? actions.photoOf?(reply) : nil
                        )
                        .onTapGesture { if interactive { actions.tapQuote(reply) } }
                    }
                    if let media = message.media {
                        switch media.kind {
                        case .photo, .video:
                            if message.album.count > 1 {
                                ChatAlbumGrid(message: message, radius: 14, mine: message.authorID == app.connection.myUserID && !message.isLocal) { i in
                                    if interactive { actions.openAlbum?(message, i) }
                                } act: { a, i in
                                    if interactive { actions.albumAction?(a, message, i) }
                                }
                            } else {
                                ChatVisualMedia(message: message, media: media, radius: 14)
                                    .chatGallerySource(message, 0)
                                    .onTapGesture { if interactive { actions.openMedia(message) } }
                            }
                        case .round:
                            ChatRoundContent(message: message, media: media, size: 200, interactive: interactive)
                            if let open = actions.openVoiceText, !message.isLocal {
                                ChatVoiceTextButton(onAccent: false) { open(message) }
                            }
                        case .voice, .audio:
                            ChatVoiceContent(message: message, media: media, onAccent: false, openText: actions.openVoiceText)
                        case .file:
                            ChatFileContent(message: message, media: media, onAccent: false)
                        }
                    }
                    if let sticker = message.sticker {
                        ChatStickerContent(message: message, sticker: sticker, mine: mine, read: false, showMeta: false, side: 160) {
                            if interactive { actions.openStickerSet(sticker.setID) }
                        }
                    }
                    if let gif = message.gif {
                        ChatGifContent(gif: gif, radius: 14, interactive: interactive)
                    }
                    if let poll = message.poll {
                        ChatPollContent(message: message, poll: poll, store: store, onAccent: false, interactive: interactive) { actions.voters(message, $0) }
                            .padding(.vertical, 4)
                    }
                    if let place = message.location {
                        ChatLocationContent(message: message, place: place, onAccent: false, radius: 12, interactive: interactive)
                            .padding(.vertical, 4)
                    }
                    if !message.text.isEmpty {
                        let jumbo = ChatFormat.isJumbo(message, stickers: app.stickers)
                        let size: CGFloat = UIFontMetrics(forTextStyle: jumbo ? .largeTitle : .body)
                            .scaledValue(for: (jumbo ? 34 : 16) * Appearance.textScale)
                        Text("\(ChatFormat.messageText(message, onAccent: false, pointSize: size, stickers: app.stickers))\(Text(message.edited ? " (изменено)" : "").font(.cdCaption).foregroundStyle(Cd.inkFaint))")
                            .font(jumbo ? .onest(34, relativeTo: .largeTitle) : .cdBody)
                            .lineSpacing(2)
                            .italic(message.isEncrypted)
                            .foregroundStyle(message.delivery == .failed ? Cd.danger : Cd.ink)
                            .tint(Cd.accentInk)
                            .fixedSize(horizontal: false, vertical: true)
                            .customEmojiLoader(message, stickers: app.stickers)
                    }
                    if message.delivery == .sending {
                        Text("отправляется…").font(.cdCaption).foregroundStyle(Cd.inkFaint)
                    } else if message.delivery == .failed {
                        Button("Не отправлено · нажмите, чтобы повторить") { actions.failed(message) }
                            .font(.cdCaption)
                            .foregroundStyle(Cd.danger)
                            .buttonStyle(.plain)
                    }
                    if !Launch.mvp, interactive, let thread = message.thread {
                        ChatThreadChip(thread: thread) { actions.openThread(message) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background {
                if mentionsMe {
                    HStack(spacing: 0) {
                        Rectangle().fill(Cd.pulse).frame(width: 2)
                        Cd.pulseSoft
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                }
            }
            if interactive, !message.reactions.isEmpty {
                ChatReactionsStrip(reactions: message.reactions) { store.toggleReaction($0, on: message) }
                    .padding(.leading, 60)
            }
        }
        .padding(.top, head ? 8 : 0)
    }

    static func mentions(_ text: String, username: String?) -> Bool {
        if text.contains("@everyone") || text.contains("@here") { return true }
        guard let username, !username.isEmpty else { return false }
        return text.range(of: "@\(username)", options: .caseInsensitive) != nil
    }
}

// MARK: - Swipe to reply

/// Drag a message left, as in Telegram: it follows the finger 1:1 up to the mark (45 pt for an
/// incoming message, 60 pt for an outgoing one), then resists like rubber (capped at 180 pt); a
/// heavy tap when the mark is crossed, the reply arrow fades and grows in and pops at the mark;
/// released past the mark — reply. A UIKit pan that locks its direction after 2 pt, so vertical
/// scrolling stays intact. The whole row width takes the swipe, and the row moves only sideways.
struct ChatSwipeToReply: ViewModifier {
    var enabled: Bool
    var outgoing: Bool = false
    var action: () -> Void
    @State private var offset: CGFloat = 0
    @State private var armed = false

    /// Telegram's `swipeOffset`: 45 pt for incoming, 60 pt for outgoing messages.
    private var limit: CGFloat { outgoing ? 60 : 45 }

    func body(content: Content) -> some View {
        content
            .offset(x: offset)
            .background(alignment: .trailing) {
                let share = min(1, -offset / limit)
                if share > 0 {
                    Image(systemName: "arrowshape.turn.up.left.fill")
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.white)
                        .frame(width: 33, height: 33)
                        .background(armed ? Cd.accent : Color.black.opacity(0.28), in: Circle())
                        .scaleEffect(armed ? 1 : 0.4 + 0.5 * share)
                        .opacity(share)
                        .animation(.spring(response: 0.25, dampingFraction: 0.5), value: armed)
                        .padding(.trailing, 8)
                }
            }
            // The empty part of the row (beside a short bubble) catches the swipe too.
            .contentShape(Rectangle())
            .gesture(ChatReplyPan(enabled: enabled, onChange: { dx in
                let next = -Self.rubberBand(max(0, -dx), start: limit)
                offset = next
                armed = -next >= limit
            }, onEnd: {
                if armed { action() }
                armed = false
                withAnimation(.spring(response: 0.35, dampingFraction: 0.8)) { offset = 0 }
            }))
            .sensoryFeedback(.impact(weight: .heavy), trigger: armed) { _, now in now }
    }

    /// 1:1 up to `start`, then Telegram's banding: `start + (1 − 1 / (x·0.4/600 + 1))·600`, ≤ 180.
    static func rubberBand(_ distance: CGFloat, start: CGFloat) -> CGFloat {
        guard distance > start else { return distance }
        let range: CGFloat = 600
        let banded = distance - start
        return min(180, start + (1 - 1 / (banded * 0.4 / range + 1)) * range)
    }
}

private struct ChatReplyPan: UIGestureRecognizerRepresentable {
    var enabled: Bool
    var onChange: (CGFloat) -> Void
    var onEnd: () -> Void

    func makeUIGestureRecognizer(context: Context) -> ChatLeftwardPan {
        let pan = ChatLeftwardPan()
        pan.isEnabled = enabled
        return pan
    }

    func updateUIGestureRecognizer(_ recognizer: ChatLeftwardPan, context: Context) {
        recognizer.isEnabled = enabled
    }

    func handleUIGestureRecognizerAction(_ recognizer: ChatLeftwardPan, context: Context) {
        switch recognizer.state {
        case .began, .changed:
            onChange(recognizer.leftwardTranslation)
        case .ended, .cancelled, .failed:
            onEnd()
        default:
            break
        }
    }
}

/// A pan that decides within 2 pt, like Telegram's `ChatSwipeToReplyRecognizer`: rightward or
/// mostly vertical — it gives up and the chat scrolls; leftward and mostly sideways — it takes the
/// touch. The translation is counted from the touch-down point, so the row follows the finger 1:1.
final class ChatLeftwardPan: UIPanGestureRecognizer {
    private var start: CGPoint?
    private var validated = false
    private(set) var leftwardTranslation: CGFloat = 0

    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        start = touches.first?.location(in: nil)
        validated = false
        leftwardTranslation = 0
        super.touchesBegan(touches, with: event)
    }

    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard let start, let point = touches.first?.location(in: nil) else {
            super.touchesMoved(touches, with: event)
            return
        }
        let dx = point.x - start.x
        let dy = point.y - start.y
        if !validated {
            // Under 2 pt either way nothing is decided yet.
            guard max(abs(dx), abs(dy)) > 2 else { return }
            guard dx < 0, abs(dy) * 2 < abs(dx) else {
                state = .failed
                return
            }
            validated = true
        }
        leftwardTranslation = dx
        super.touchesMoved(touches, with: event)
        if state == .possible { state = .began }
    }

    /// Direction lock: the list's scrolling waits until this pan has given up (within 2 pt, as soon
    /// as the finger goes vertical). A sideways swipe then never scrolls the chat, so the row doesn't
    /// jump up and down under the finger while it is dragged.
    override func shouldBeRequiredToFail(by otherGestureRecognizer: UIGestureRecognizer) -> Bool {
        if otherGestureRecognizer is UIPanGestureRecognizer, otherGestureRecognizer.view is UIScrollView {
            return true
        }
        return super.shouldBeRequiredToFail(by: otherGestureRecognizer)
    }

    override func reset() {
        super.reset()
        start = nil
        validated = false
        leftwardTranslation = 0
    }
}
