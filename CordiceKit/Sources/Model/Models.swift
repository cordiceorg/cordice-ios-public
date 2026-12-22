import Foundation

/// People colour 1…8 of the design palette (`--p1`…`--p8`). The server stores
/// `avatar_color` 1–8 and the design maps it like web tokens.css:
/// avatar-1 → p7, avatar-2 → p5, avatar-3 → p1, avatar-4 → p6,
/// avatar-5 → p8, avatar-6 → p4, avatar-7 → p2, avatar-8 → p3.
public struct AvatarTone: Hashable, Sendable {
    /// Palette index 1…8.
    public let palette: Int

    public init(serverColor: Int32) {
        let map = [7, 5, 1, 6, 8, 4, 2, 3]
        let n = Int(serverColor)
        palette = map[(n >= 1 && n <= 8) ? n - 1 : 0]
    }

    /// From a palette index already mapped (1…8).
    public init(paletteIndex: Int) {
        palette = (1...8).contains(paletteIndex) ? paletteIndex : 7
    }
}

public struct UserInfo: Identifiable, Hashable, Sendable {
    public let id: Int64
    public var name: String
    public var username: String
    public var tone: AvatarTone
    public var isBot: Bool
    public var isSystem: Bool
    public var avatarURL: URL?
    /// Layer 15: the art drawn behind the person's row (960×160, the interest on the right).
    public var nameplateURL: URL?
    /// Layer 15: the server tag worn next to the name («🔥 AURA»).
    public var tag: UserTag?

    public init(_ u: Cordice_V1_User) {
        id = u.id
        name = u.displayName.isEmpty ? (u.username.isEmpty ? "Без имени" : u.username) : u.displayName
        username = u.username
        tone = AvatarTone(serverColor: u.avatarColor)
        isBot = u.bot
        isSystem = u.system
        avatarURL = u.hasAvatarURL ? URL(string: u.avatarURL) : nil
        nameplateURL = u.hasNameplateURL && !u.nameplateURL.isEmpty ? URL(string: u.nameplateURL) : nil
        tag = u.hasTag && !u.tag.tag.isEmpty ? UserTag(u.tag) : nil
    }

    public var initials: String { RuFormat.initials(name) }
    public var handle: String { username.isEmpty ? "" : "@\(username)" }
}

/// Layer 15: a server's tag as a member wears it (`ServerTag`).
public struct UserTag: Hashable, Sendable {
    public var serverID: Int64
    /// 2–4 letters / digits.
    public var tag: String
    /// One emoji drawn before it (may be empty).
    public var badge: String

    public init(serverID: Int64, tag: String, badge: String) {
        self.serverID = serverID
        self.tag = tag
        self.badge = badge
    }

    public init(_ t: Cordice_V1_ServerTag) {
        serverID = t.serverID
        tag = t.tag
        badge = t.badge
    }
}

public struct ReactionCount: Hashable, Sendable {
    public var emoji: String
    public var count: Int
    public var mine: Bool

    public init(emoji: String, count: Int, mine: Bool) {
        self.emoji = emoji
        self.count = count
        self.mine = mine
    }
}

public struct ReplyPreview: Hashable, Sendable {
    public var messageID: Int64
    public var authorID: Int64?
    public var text: String
    public var deleted: Bool
    /// Layer 17: answers this moment of a voice message.
    public var voice: VoiceQuote?
    /// Layer 20: answers one photo of an album, or an area of it.
    public var photo: PhotoQuote?

    public init(messageID: Int64, authorID: Int64?, text: String, deleted: Bool, voice: VoiceQuote? = nil) {
        self.messageID = messageID
        self.authorID = authorID
        self.text = text
        self.deleted = deleted
        self.voice = voice
    }
}

/// A quoted moment of a voice message (`content_json.voice_quote`, layer 17).
public struct VoiceQuote: Hashable, Sendable {
    public var fromMs: Int
    public var toMs: Int
    public var text: String

    public init(fromMs: Int, toMs: Int, text: String) {
        self.fromMs = fromMs
        self.toMs = toMs
        self.text = text
    }

    public static func parse(json: String?) -> VoiceQuote? {
        guard let json, json.contains("voice_quote"), let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let o = root["voice_quote"] as? [String: Any],
              let from = o["from_ms"] as? Int, let to = o["to_ms"] as? Int, let text = o["text"] as? String,
              from >= 0, to >= from, !text.isEmpty else { return nil }
        return VoiceQuote(fromMs: from, toMs: to, text: text)
    }

    /// Adds the quote to a message's `content_json` (nil stays as it was).
    public static func merge(_ quote: VoiceQuote?, into json: String?) -> String? {
        guard let quote else { return json }
        var root: [String: Any] = [:]
        if let json, let data = json.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = parsed
        }
        root["voice_quote"] = ["from_ms": quote.fromMs, "to_ms": quote.toMs, "text": quote.text] as [String: Any]
        guard let data = try? JSONSerialization.data(withJSONObject: root) else { return json }
        return String(decoding: data, as: UTF8.self)
    }
}

public enum DeliveryState: Hashable, Sendable {
    case sending
    case sent
    case failed
}

public enum MediaKind: Hashable, Sendable {
    case photo
    case video
    case voice
    /// Layer 13: a video message («кружок») — square, ≤ 60 s, drawn as a circle.
    case round
    case audio
    case file
}

/// A file in a message: what to draw and how to fetch it (`localFile` while it is being sent).
public struct MediaRef: Hashable, Sendable {
    public var kind: MediaKind
    public var fileID: Int64
    public var reference: Data
    public var contentType: String
    public var size: Int64
    public var width: Int
    public var height: Int
    public var durationMs: Int
    public var waveform: Data?
    public var filename: String?
    public var localFile: URL?
    /// Layer 22: smaller copies the server made of a photo (`Photo.sizes`: "m" 320, "x" 800,
    /// "y" 1280, "w" 2560 by the long side), largest first; empty from an older server.
    public var sizes: [MediaSize] = []
    /// Layer 22: a video's / document's preview (`Document.thumbs`, "m" ≤ 320 px JPEG).
    public var thumbs: [MediaSize] = []
    /// Layer 22: the moov is at the start — the video plays from its URL while it downloads.
    public var streamable = false

    /// A video message: the layer-13 flag, or — from a server that drops it — what the apps send as
    /// one: a square video ≤ 60 s named round.mp4 (Android `ChatRepository.isRound`).
    static func isRound(_ doc: Cordice_V1_Document) -> Bool {
        if doc.round { return true }
        return doc.contentType.hasPrefix("video/") && doc.filename.hasPrefix("round") && doc.width > 0 &&
            doc.width == doc.height && doc.durationMs > 0 && doc.durationMs <= 60_500
    }

    /// A video or a video message («кружок»): both play in the viewer.
    public var isMovie: Bool { kind == .video || kind == .round }

    public init(
        kind: MediaKind, fileID: Int64, reference: Data, contentType: String, size: Int64,
        width: Int = 0, height: Int = 0, durationMs: Int = 0, waveform: Data? = nil, filename: String? = nil, localFile: URL? = nil
    ) {
        self.kind = kind
        self.fileID = fileID
        self.reference = reference
        self.contentType = contentType
        self.size = size
        self.width = width
        self.height = height
        self.durationMs = durationMs
        self.waveform = waveform
        self.filename = filename
        self.localFile = localFile
    }

    init?(_ media: Cordice_V1_MessageMedia) {
        switch media.kind {
        case .photo(let p)?:
            let ph = p.photo
            self.init(kind: .photo, fileID: ph.fileID, reference: ph.fileReference, contentType: ph.contentType, size: ph.size,
                      width: Int(ph.width), height: Int(ph.height))
            sizes = ph.sizes.compactMap(MediaSize.init)
        case .document(let d)?:
            let doc = d.document
            let kind: MediaKind
            if doc.voice { kind = .voice }
            else if Self.isRound(doc) { kind = .round }
            else if doc.contentType.hasPrefix("image/") { kind = .photo }
            else if doc.contentType.hasPrefix("video/") { kind = .video }
            else if doc.contentType.hasPrefix("audio/") { kind = .audio }
            else { kind = .file }
            self.init(
                kind: kind, fileID: doc.fileID, reference: doc.fileReference, contentType: doc.contentType, size: doc.size,
                width: doc.hasWidth ? Int(doc.width) : 0, height: doc.hasHeight ? Int(doc.height) : 0,
                durationMs: doc.hasDurationMs ? Int(doc.durationMs) : 0,
                waveform: doc.hasWaveform ? doc.waveform : nil, filename: doc.hasFilename ? doc.filename : nil
            )
            thumbs = doc.thumbs.compactMap(MediaSize.init)
            streamable = doc.streamable
        case .sticker?, .gif?, nil:
            // Layer 14: stickers and GIFs are public pictures, not files (`ChatMessage.sticker` / `.gif`).
            return nil
        }
    }
}

public extension MediaRef {
    /// Layer 22: the copy to draw at `pixels` on the long side — the smallest server size that is
    /// at least that big, else the original (`nil`; every size is smaller than it). `nil` too when
    /// the server made none (older server, E2EE, a document).
    func sizeType(forPixels pixels: Int) -> String? {
        guard kind == .photo, !sizes.isEmpty else { return nil }
        let fitting = sizes.filter { max($0.width, $0.height) >= pixels }
        return fitting.min { max($0.width, $0.height) < max($1.width, $1.height) }?.type
    }

    /// Layer 22: the poster of a video / video message ("m" first).
    var posterType: String? {
        (thumbs.first { $0.type == "m" } ?? thumbs.first)?.type
    }

    /// Layer 22 (`UpdateFileVariants`): the server finished this file's preview / faststart.
    mutating func apply(_ u: Cordice_V1_UpdateFileVariants) {
        guard u.fileID == fileID else { return }
        let fresh = u.thumbs.compactMap(MediaSize.init)
        if !fresh.isEmpty { thumbs = fresh }
        if u.streamable { streamable = true }
        if u.size > 0 { size = u.size }
    }
}

/// Layer 22: one server-made picture of a file (TL PhotoSize).
public struct MediaSize: Hashable, Sendable {
    public var type: String
    public var width: Int
    public var height: Int
    public var size: Int64

    public init(type: String, width: Int, height: Int, size: Int64) {
        self.type = type
        self.width = width
        self.height = height
        self.size = size
    }

    init?(_ p: Cordice_V1_PhotoSize) {
        guard !p.type.isEmpty else { return nil }
        self.init(type: p.type, width: Int(p.width), height: Int(p.height), size: p.size)
    }
}

/// Layer 7: a poll (`content_json.poll`) with its results; `chosen` is nil when the update didn't say.
public struct Poll: Hashable, Sendable {
    public var question: String
    public var options: [String]
    public var multiple: Bool
    public var anonymous: Bool
    public var closed: Bool
    public var counts: [Int]
    public var voters: Int
    public var chosen: [Int]?

    public init?(json: String?) {
        guard let json, let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let p = root["poll"] as? [String: Any], let opts = p["options"] as? [Any] else { return nil }
        question = p["question"] as? String ?? ""
        options = opts.map { o in (o as? [String: Any])?["text"] as? String ?? "\(o)" }
        multiple = p["multiple"] as? Bool ?? false
        anonymous = p["anonymous"] as? Bool ?? false
        closed = p["closed"] as? Bool ?? false
        let r = p["results"] as? [String: Any]
        counts = (r?["counts"] as? [Int]) ?? Array(repeating: 0, count: options.count)
        voters = r?["voters"] as? Int ?? 0
        chosen = r?["chosen"] as? [Int]
    }

    /// `content_json` for `messages.send` (same shape as web / Android).
    public static func contentJSON(question: String, options: [String], multiple: Bool, anonymous: Bool) -> String {
        let poll: [String: Any] = [
            "question": question.trimmingCharacters(in: .whitespacesAndNewlines),
            "options": options.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty },
            "multiple": multiple,
            "anonymous": anonymous,
        ]
        let data = (try? JSONSerialization.data(withJSONObject: ["poll": poll])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    public var total: Int { counts.reduce(0, +) }
}

/// A shared place (`content_json.location`): where the sender stood (with `accuracy`, metres) or
/// a point they picked on the map (with a `title` / `address` when it was a found place).
public struct SharedLocation: Hashable, Sendable {
    public var latitude: Double
    public var longitude: Double
    public var accuracy: Double?
    public var title: String?
    public var address: String?

    public init(latitude: Double, longitude: Double, accuracy: Double? = nil, title: String? = nil, address: String? = nil) {
        self.latitude = latitude
        self.longitude = longitude
        self.accuracy = accuracy
        self.title = title
        self.address = address
    }

    public init?(json: String?) {
        guard let json, json.contains("\"location\""), let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let l = root["location"] as? [String: Any],
              let lat = (l["lat"] as? NSNumber)?.doubleValue, let lng = (l["lng"] as? NSNumber)?.doubleValue,
              (-90...90).contains(lat), (-180...180).contains(lng) else { return nil }
        latitude = lat
        longitude = lng
        accuracy = (l["accuracy"] as? NSNumber)?.doubleValue
        title = (l["title"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        address = (l["address"] as? String).flatMap { $0.isEmpty ? nil : $0 }
    }

    /// `content_json` for `messages.send` (same shape as Android).
    public var contentJSON: String {
        var l: [String: Any] = ["lat": latitude, "lng": longitude]
        if let accuracy { l["accuracy"] = Int(accuracy.rounded()) }
        if let title, !title.isEmpty { l["title"] = title }
        if let address, !address.isEmpty { l["address"] = address }
        let data = (try? JSONSerialization.data(withJSONObject: ["location": l])) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }

    /// «41.31108, 69.24056» — when there is no address.
    public var coordinates: String {
        String(format: "%.5f, %.5f", locale: Locale(identifier: "en_US_POSIX"), latitude, longitude)
    }
}

/// Layer 8: the thread under a message.
public struct ThreadSummary: Hashable, Sendable {
    public var title: String
    public var replies: Int
    public var lastReplyAt: Date?
    public var participants: [Int64]
    public var archived: Bool

    public init(title: String, replies: Int, lastReplyAt: Date?, participants: [Int64], archived: Bool) {
        self.title = title
        self.replies = replies
        self.lastReplyAt = lastReplyAt
        self.participants = participants
        self.archived = archived
    }
}

/// A finished call, from its service message (`content_json.call`).
public struct CallRecord: Hashable, Sendable {
    public var id: Int64
    public var video: Bool
    /// "ended" | "missed" | "declined" | "busy" | "cancelled"
    public var reason: String
    public var durationS: Int
    public var callerID: Int64

    public init?(json: String?) {
        guard let json, let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let c = root["call"] as? [String: Any] else { return nil }
        func int64(_ k: String) -> Int64 { (c[k] as? NSNumber)?.int64Value ?? Int64(c[k] as? String ?? "") ?? 0 }
        id = int64("id")
        video = c["video"] as? Bool ?? false
        reason = c["reason"] as? String ?? "ended"
        durationS = Int(int64("duration_s"))
        callerID = int64("caller_id")
    }
}

public struct ChatMessage: Identifiable, Hashable, Sendable {
    /// Server id; optimistic messages use a negative local id until confirmed.
    public var id: Int64
    public var conversationID: Int64
    public var authorID: Int64?
    public var text: String
    /// «Фото», «Голосовое сообщение», «Файл · report.pdf»… (media is not rendered in v1).
    public var attachment: String?
    public var isService: Bool
    public var isEncrypted: Bool
    public var createdAt: Date
    public var edited: Bool
    public var replyToID: Int64?
    public var reply: ReplyPreview?
    /// Layer 19: the other messages answered at once (after `reply`, in chat order).
    public var replies: [ReplyPreview] = []
    /// Layer 20: every photo and video of an album (`media` is the first); empty for one photo.
    public var album: [MediaRef] = []
    /// Only on the composer's reply (layer 20): answering this photo of the album, or an area of it.
    public var photoQuote: PhotoQuote?
    /// Only on the composer's reply: answering this moment of the voice message, not all of it.
    public var voiceQuote: VoiceQuote?
    public var forwarded: Bool
    public var reactions: [ReactionCount]
    public var nonce: String?
    public var delivery: DeliveryState
    public var media: MediaRef?
    public var poll: Poll?
    /// A shared place (map preview in the bubble).
    public var location: SharedLocation?
    public var thread: ThreadSummary?
    /// Layer 8: this message is a reply inside the thread under that message.
    public var threadRootID: Int64?
    public var silent: Bool
    public var pinned: Bool
    public var call: CallRecord?
    public var forwardFromUserID: Int64?
    /// Layer 25: the author hides the link to themselves — only their name, no profile.
    public var forwardFromName: String?
    public var storyReply: Cordice_V1_StoryRef?
    /// Upload share 0…1 while a file is being sent.
    public var progress: Double?
    /// Layer 12: buttons under a bot's message.
    public var inlineKeyboard: InlineKeyboard?
    /// Layer 12: sent through this bot's Mini App («через @бот»).
    public var viaBotID: Int64?
    /// A bot's card (title, big line, caption), drawn instead of the text, which is its fallback.
    public var card: BotCard?
    /// Layer 14: a sticker (drawn without a bubble).
    public var sticker: StickerItem?
    /// Layer 14: a GIF (an MP4 loop without a bubble).
    public var gif: GifItem?
    /// Layer 14: custom emoji in the text (`content_json.custom_emoji`).
    public var customEmoji: [CustomEmojiRange]
    /// Layer 21: the sender hid the photo / video under a spoiler (blurred until tapped).
    public var spoiler = false
    /// Layer 21: Cordice marked it sensitive — the media is blurred with this text until tapped.
    public var sensitive: String?
    /// Layer 21: Cordice withheld it — only this text is shown (the server sent nothing else).
    public var withheld: String?

    /// The bot behind the message's buttons: the author, or the bot whose Mini App sent it.
    public var botID: Int64? { viaBotID ?? authorID }

    public init(
        id: Int64, conversationID: Int64, authorID: Int64?, text: String, createdAt: Date,
        replyToID: Int64? = nil, nonce: String? = nil, delivery: DeliveryState = .sent
    ) {
        self.id = id
        self.conversationID = conversationID
        self.authorID = authorID
        self.text = text
        attachment = nil
        isService = false
        isEncrypted = false
        self.createdAt = createdAt
        edited = false
        self.replyToID = replyToID
        reply = nil
        forwarded = false
        reactions = []
        self.nonce = nonce
        self.delivery = delivery
        media = nil
        poll = nil
        location = nil
        thread = nil
        threadRootID = nil
        silent = false
        pinned = false
        call = nil
        forwardFromUserID = nil
        forwardFromName = nil
        storyReply = nil
        progress = nil
        inlineKeyboard = nil
        viaBotID = nil
        sticker = nil
        gif = nil
        customEmoji = []
    }

    /// nil for `MessageEmpty` (deleted or hidden) and unknown constructors.
    public init?(_ message: Cordice_V1_Message) {
        switch message.kind {
        case .regular(let m)?:
            self.init(
                id: m.id, conversationID: m.conversationID, authorID: m.hasAuthorID ? m.authorID : nil,
                text: m.hasBody ? m.body : "", createdAt: Date(ms: m.createdAtMs),
                replyToID: m.hasReplyToID ? m.replyToID : nil, nonce: m.hasNonce ? m.nonce : nil
            )
            edited = m.hasEditedAtMs
            forwarded = m.hasFwdFrom
            reactions = m.reactions.map { ReactionCount(emoji: $0.emoji, count: Int($0.count), mine: $0.me) }
            if m.hasReplyTo {
                let r = m.replyTo
                let fallback = r.hasMediaType ? Self.replyFallback(r.mediaType) : ""
                reply = ReplyPreview(
                    messageID: r.messageID, authorID: r.hasAuthorID ? r.authorID : nil,
                    text: r.hasText ? r.text : fallback, deleted: r.deleted
                )
                if let v = VoiceQuote.parse(json: m.hasContentJson ? m.contentJson : nil) {
                    reply?.text = v.text
                    reply?.voice = v
                }
                if let p = PhotoQuote.parse(json: m.hasContentJson ? m.contentJson : nil) {
                    reply?.photo = p
                    if reply?.text.isEmpty ?? true { reply?.text = p.label(count: 1) }
                }
            }
            if m.album.count > 1 { album = m.album.compactMap(MediaRef.init) }
            replies = m.extraReplies.map { r in
                ReplyPreview(
                    messageID: r.messageID, authorID: r.hasAuthorID ? r.authorID : nil,
                    text: r.hasText ? r.text : (r.hasMediaType ? Self.replyFallback(r.mediaType) : ""), deleted: r.deleted
                )
            }
            if m.hasCiphertext && !m.hasBody {
                // E2EE: the text this device opened (E2eeLookup), or a placeholder until it does.
                if let p = E2eeLookup.plain?(m.conversationID, m.id) {
                    text = p.text
                    isEncrypted = p.unreadable
                    if !p.unreadable {
                        if let r = p.replyTo { replyToID = r }
                        if let fw = p.forward {
                            forwarded = true
                            forwardFromName = fw.name
                            forwardFromUserID = fw.user
                        }
                        if let label = E2eeLookup.label(files: p.files, contact: p.contact) { attachment = label }
                    }
                } else {
                    isEncrypted = true
                    text = E2eeText.encrypted
                }
            }
            if m.hasMedia {
                attachment = Self.describe(m.media)
                media = MediaRef(m.media)
                switch m.media.kind {
                case .sticker(let s)?: sticker = StickerItem(s.sticker)
                case .gif(let g)?: gif = GifItem(g.gif)
                default: break
                }
            }
            poll = Poll(json: m.hasContentJson ? m.contentJson : nil)
            customEmoji = CustomEmojiRange.parse(json: m.hasContentJson ? m.contentJson : nil)
            if poll != nil && text.isEmpty { attachment = "Опрос" }
            location = SharedLocation(json: m.hasContentJson ? m.contentJson : nil)
            if let location, text.isEmpty { attachment = location.title ?? "Геопозиция" }
            if m.hasThread {
                let t = m.thread
                thread = ThreadSummary(
                    title: t.title, replies: Int(t.replyCount), lastReplyAt: t.hasLastReplyAtMs ? Date(ms: t.lastReplyAtMs) : nil,
                    participants: t.participantIds, archived: t.archived
                )
            }
            threadRootID = m.hasThreadRootID ? m.threadRootID : nil
            silent = m.hasSilent && m.silent
            pinned = m.hasPinned && m.pinned
            forwardFromUserID = m.hasFwdFrom && m.fwdFrom.hasFromUserID ? m.fwdFrom.fromUserID : nil
            forwardFromName = m.hasFwdFrom && m.fwdFrom.hasFromName && !m.fwdFrom.fromName.isEmpty ? m.fwdFrom.fromName : nil
            storyReply = m.hasStoryReply ? m.storyReply : nil
            inlineKeyboard = m.hasInlineKeyboard ? inlineKeyboardOf(m.inlineKeyboard) : nil
            viaBotID = m.hasViaBotID ? m.viaBotID : nil
            card = m.hasCard ? BotCard(m.card) : nil
            // Layer 21: the sender's spoiler; Cordice's label (blur) or withholding (only the reason).
            spoiler = (m.hasMedia && m.media.spoiler) || m.album.contains { $0.spoiler }
                || (m.hasContentJson && m.contentJson.contains("\"spoiler\":true"))
            if m.hasRestriction {
                let r = m.restriction
                if r.reason == "sensitive" {
                    sensitive = r.text
                } else {
                    withheld = r.text
                    text = ""
                    attachment = nil
                    media = nil
                    album = []
                    sticker = nil
                    gif = nil
                    poll = nil
                    location = nil
                    inlineKeyboard = nil
                }
            }
        case .service(let m)?:
            self.init(
                id: m.id, conversationID: m.conversationID, authorID: m.hasAuthorID ? m.authorID : nil,
                text: m.hasBody ? m.body : "", createdAt: Date(ms: m.createdAtMs)
            )
            isService = true
            call = CallRecord(json: m.hasContentJson ? m.contentJson : nil)
            if text.isEmpty, call != nil { text = "Звонок" }
        default:
            return nil
        }
    }

    private static func describe(_ media: Cordice_V1_MessageMedia) -> String {
        switch media.kind {
        case .photo?:
            return "Фото"
        case .document(let d)?:
            let doc = d.document
            if doc.voice { return "Голосовое сообщение" }
            if MediaRef.isRound(doc) { return "Видеосообщение" }
            if doc.contentType.hasPrefix("image/") { return "Фото" }
            if doc.contentType.hasPrefix("video/") { return "Видео" }
            return doc.hasFilename ? "Файл · \(doc.filename)" : "Файл"
        case .sticker(let s)?:
            return Self.stickerLabel(s.sticker.emoji)
        case .gif?:
            return "GIF"
        case nil:
            return "Вложение"
        }
    }

    /// «Стикер 😺» (chat list, reply bar, pins).
    public static func stickerLabel(_ emoji: String) -> String {
        emoji.isEmpty ? "Стикер" : "Стикер \(emoji)"
    }

    /// A reply quote of a message without text: what its media is.
    private static func replyFallback(_ type: String) -> String {
        switch type {
        case "photo": return "Фото"
        case "sticker": return "Стикер"
        case "gif": return "GIF"
        case "location": return "Геопозиция"
        default: return "Файл"
        }
    }

    public var isLocal: Bool { id < 0 }

    /// One line for the chat list / reply bar.
    public var preview: String {
        let body = text.replacingOccurrences(of: "\n", with: " ").trimmingCharacters(in: .whitespaces)
        if let attachment { return body.isEmpty ? attachment : "\(attachment) · \(body)" }
        return body
    }
}

public enum ChatKind: Hashable, Sendable {
    case dm
    case group
    case secret
    case broadcast
    case channel
}

/// One row of the chat list.
public struct ChatSummary: Identifiable, Hashable, Sendable {
    public let id: Int64
    public var kind: ChatKind
    public var title: String
    public var tone: AvatarTone
    public var peer: UserInfo?
    public var memberCount: Int
    public var serverID: Int64?
    public var e2ee: Bool
    public var createdAt: Date
    public var lastMessageID: Int64?
    public var lastMessage: ChatMessage?
    public var unreadCount: Int
    public var mentionCount: Int
    /// Layer 18: unread posts that matched my important-posts rule (a muted chat).
    public var importantCount: Int
    /// «Только упоминания» / «Ничего» (sound is `mutedUntil`).
    public var quietLevel: Bool
    public var lastReadMessageID: Int64
    public var readOutboxMaxID: Int64
    public var mutedUntil: Date?
    /// Layer 10: the DM with myself («Избранное»).
    public var isSaved: Bool
    public var avatarURL: URL?
    public var about: String?
    public var noForwards: Bool
    /// Layer 11: messages delete themselves after this many seconds (0 — never).
    public var messageTTL: Int
    public var ownerID: Int64?
    public var myRole: Cordice_V1_MemberRole
    /// Layer 25: pinned in my list (0 = first); nil — not pinned (`dialogs.setPinned`).
    public var pinnedPosition: Int?
    /// Layer 25: in my archive (`dialogs.setArchived`).
    public var archived: Bool

    /// nil for server channels (they live in their servers, not in the list).
    public init?(_ c: Cordice_V1_Conversation, myUserID: Int64? = nil) {
        switch c.kind {
        case .dm: kind = .dm
        case .group: kind = .group
        case .secret: kind = .secret
        case .broadcast: kind = .broadcast
        default: return nil
        }
        id = c.id
        peer = c.hasPeerUser ? UserInfo(c.peerUser) : nil
        isSaved = kind == .dm && myUserID != nil && peer?.id == myUserID
        avatarURL = isSaved ? nil : (peer?.avatarURL ?? (c.hasAvatarURL ? URL(string: c.avatarURL) : nil))
        about = c.hasAbout && !c.about.isEmpty ? c.about : nil
        noForwards = c.noForwards
        messageTTL = Int(c.messageTtlSeconds)
        ownerID = c.hasOwnerID ? c.ownerID : nil
        myRole = c.membership.role
        switch kind {
        case .dm where isSaved:
            title = "Избранное"
            tone = AvatarTone(paletteIndex: 6)
        case .dm:
            title = peer?.name ?? (c.hasTitle ? c.title : "Личные сообщения")
            tone = peer?.tone ?? AvatarTone(serverColor: c.avatarColor)
        case .broadcast:
            title = c.hasTitle && !c.title.isEmpty ? c.title : "Канал"
            tone = AvatarTone(serverColor: c.avatarColor)
        default:
            title = c.hasTitle && !c.title.isEmpty ? c.title : "Группа"
            tone = AvatarTone(serverColor: c.avatarColor)
        }
        memberCount = Int(c.memberCount)
        serverID = c.hasServerID ? c.serverID : nil
        e2ee = c.e2Ee
        createdAt = Date(ms: c.createdAtMs)
        lastMessageID = c.hasLastMessageID ? c.lastMessageID : nil
        lastMessage = nil
        let m = c.membership
        lastReadMessageID = m.lastReadMessageID
        // Layer 3 counts on the server; older servers: a dot when the last message is past the marker.
        if m.hasUnreadCount {
            unreadCount = Int(m.unreadCount)
        } else if let last = lastMessageID, last > m.lastReadMessageID {
            unreadCount = 1
        } else {
            unreadCount = 0
        }
        mentionCount = m.hasMentionCount ? Int(m.mentionCount) : 0
        importantCount = m.hasImportantCount ? Int(m.importantCount) : 0
        quietLevel = m.muteLevel == .mentions || m.muteLevel == .all
        readOutboxMaxID = m.hasReadOutboxMaxID ? m.readOutboxMaxID : 0
        mutedUntil = m.hasMutedUntilMs ? Date(ms: m.mutedUntilMs) : nil
        pinnedPosition = m.hasPinnedPosition ? Int(m.pinnedPosition) : nil
        archived = m.archived
    }

    public var isPinned: Bool { pinnedPosition != nil }

    public var sortDate: Date { lastMessage?.createdAt ?? createdAt }
    public var initials: String { RuFormat.initials(title) }
    public var isMuted: Bool { (mutedUntil ?? .distantPast) > Date() }
    /// Layer 18: not every post is heard here, so an important-posts rule makes sense (not end-to-end).
    public var importantApplies: Bool { !e2ee && kind != .dm && kind != .secret && (isMuted || quietLevel) }

    public var subtitle: String? {
        switch kind {
        case .group, .secret:
            return "\(memberCount) \(RuFormat.plural(memberCount, "участник", "участника", "участников"))"
        case .broadcast:
            return "\(memberCount) \(RuFormat.plural(memberCount, "подписчик", "подписчика", "подписчиков"))"
        case .dm, .channel:
            return nil
        }
    }
}

public struct ChannelItem: Identifiable, Hashable, Sendable {
    public enum Kind: Hashable, Sendable {
        case text
        case announce
        case voice
        case stage
        case forum
    }

    public let id: Int64
    public var serverID: Int64
    public var name: String
    public var topic: String?
    public var kind: Kind
    public var categoryID: Int64?
    public var position: Int
    public var unreadCount: Int
    public var mentionCount: Int
    /// Snowflake: its top bits are the time of the channel's last message.
    public var lastMessageID: Int64?

    public init(_ c: Cordice_V1_Channel) {
        id = c.id
        serverID = c.serverID
        name = c.name
        topic = c.hasTopic && !c.topic.isEmpty ? c.topic : nil
        switch c.type {
        case .voice: kind = .voice
        case .stage: kind = .stage
        case .forum: kind = .forum
        case .announce: kind = .announce
        default: kind = .text
        }
        categoryID = c.hasCategoryID ? c.categoryID : nil
        position = Int(c.position)
        unreadCount = c.hasUnreadCount ? Int(c.unreadCount) : 0
        mentionCount = c.hasMentionCount ? Int(c.mentionCount) : 0
        lastMessageID = c.hasLastMessageID ? c.lastMessageID : nil
    }

    /// Text-like channels open as a chat (voice rooms need LiveKit — later).
    public var isTextual: Bool { kind == .text || kind == .announce || kind == .forum }
}

public struct ChannelGroup: Identifiable, Hashable, Sendable {
    /// 0 = channels without a category.
    public let id: Int64
    public var name: String?
    public var channels: [ChannelItem]
}

public struct ServerItem: Identifiable, Hashable, Sendable {
    public let id: Int64
    public var name: String
    public var tone: AvatarTone
    public var memberCount: Int
    public var groups: [ChannelGroup]

    public init?(_ full: Cordice_V1_ServerFull) {
        guard full.hasServer else { return nil }
        let s = full.server
        id = s.id
        name = s.name
        tone = AvatarTone(serverColor: s.avatarColor)
        memberCount = Int(s.memberCount)
        let channels = full.channels.map(ChannelItem.init).sorted { $0.position < $1.position }
        let categories = full.categories.sorted { $0.position < $1.position }
        var groups: [ChannelGroup] = []
        let loose = channels.filter { ch in !categories.contains(where: { $0.id == ch.categoryID }) }
        if !loose.isEmpty { groups.append(ChannelGroup(id: 0, name: nil, channels: loose)) }
        for category in categories {
            let inside = channels.filter { $0.categoryID == category.id }
            if !inside.isEmpty { groups.append(ChannelGroup(id: category.id, name: category.name, channels: inside)) }
        }
        self.groups = groups
    }

    public var initials: String { RuFormat.initials(name) }
    public var channels: [ChannelItem] { groups.flatMap(\.channels) }
    public var unreadCount: Int { channels.reduce(0) { $0 + $1.unreadCount } }
}

/// Layer 18: keywords and post kinds of a muted chat that still come with sound.
public struct ImportantRule: Hashable, Sendable {
    public var keywords: [String]
    public var kinds: [String]

    public init(keywords: [String] = [], kinds: [String] = []) {
        self.keywords = keywords
        self.kinds = kinds
    }

    public var isEmpty: Bool { keywords.isEmpty && kinds.isEmpty }

    /// «2 слова · 3 типа», «Не заданы», «…» while loading.
    public static func summary(_ rule: ImportantRule?) -> String {
        guard let rule else { return "…" }
        func pl(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
            n % 10 == 1 && n % 100 != 11 ? one : (2...4).contains(n % 10) && !(12...14).contains(n % 100) ? few : many
        }
        var parts: [String] = []
        if !rule.keywords.isEmpty { parts.append("\(rule.keywords.count) \(pl(rule.keywords.count, "слово", "слова", "слов"))") }
        if !rule.kinds.isEmpty { parts.append("\(rule.kinds.count) \(pl(rule.kinds.count, "тип", "типа", "типов"))") }
        return parts.isEmpty ? "Не заданы" : parts.joined(separator: " · ")
    }

    /// Words of a post worth offering as keywords: 3+ letters, lower-case, no repeats, no bare numbers.
    public static func suggestions(from text: String, limit: Int = 12) -> [String] {
        var out: [String] = []
        for w in text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber }).map(String.init) {
            guard w.count >= 3, !w.allSatisfy(\.isNumber), !out.contains(w) else { continue }
            out.append(w)
            if out.count == limit { break }
        }
        return out
    }
}

/// Layer 20: a reply to one photo of an album (0-based), maybe to an area of it: x, y, w, h in 0…1.
public struct PhotoQuote: Hashable, Sendable {
    public var index: Int
    public var rect: [Double]?

    public init(index: Int, rect: [Double]? = nil) {
        self.index = index
        self.rect = rect
    }

    /// «Фото 3 из 5» / «Фрагмент фото».
    public func label(count: Int) -> String {
        switch (rect != nil, count > 1) {
        case (true, true): return "Фрагмент фото \(index + 1) из \(count)"
        case (true, false): return "Фрагмент фото"
        case (false, true): return "Фото \(index + 1) из \(count)"
        case (false, false): return "Фото"
        }
    }

    public static func parse(json: String?) -> PhotoQuote? {
        guard let json, json.contains("photo_quote"), let data = json.data(using: .utf8),
              let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let o = root["photo_quote"] as? [String: Any], let index = o["index"] as? Int, index >= 0 else { return nil }
        let r = ["x", "y", "w", "h"].map { (o[$0] as? NSNumber)?.doubleValue ?? -1 }
        let ok = r.allSatisfy { (0...1).contains($0) } && r[2] > 0 && r[3] > 0
        return PhotoQuote(index: index, rect: ok ? r : nil)
    }

    /// Adds the quote to a message's `content_json` (nil stays as it was).
    public static func merge(_ quote: PhotoQuote?, into json: String?) -> String? {
        guard let quote else { return json }
        var root: [String: Any] = [:]
        if let json, let data = json.data(using: .utf8),
           let parsed = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            root = parsed
        }
        var o: [String: Any] = ["index": quote.index]
        if let r = quote.rect, r.count == 4 { o["x"] = r[0]; o["y"] = r[1]; o["w"] = r[2]; o["h"] = r[3] }
        root["photo_quote"] = o
        guard let data = try? JSONSerialization.data(withJSONObject: root) else { return json }
        return String(decoding: data, as: UTF8.self)
    }
}

public extension ChatMessage {
    /// The message shows this file (its media or a photo / video of its album).
    func carries(fileID: Int64) -> Bool {
        media?.fileID == fileID || album.contains { $0.fileID == fileID }
    }

    /// Layer 22 (`UpdateFileVariants`): new preview / faststart for every copy of `file_id` in this
    /// message (the media and the album). False when the message has no such file.
    @discardableResult
    mutating func apply(_ u: Cordice_V1_UpdateFileVariants) -> Bool {
        var changed = false
        if media?.fileID == u.fileID {
            media?.apply(u)
            changed = true
        }
        for i in album.indices where album[i].fileID == u.fileID {
            album[i].apply(u)
            changed = true
        }
        return changed
    }
}
