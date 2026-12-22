import CryptoKit
import Foundation

/// User-facing texts of the E2EE layer (Russian, «вы»; the same words as Android `CoreText`).
public enum E2eeText {
    public static let beforeSignIn = "🔒 Отправлено до входа на этом устройстве"
    public static let rejected = "⚠️ Сообщение отклонено: оно не прошло проверку шифрования"
    public static let altered = "⚠️ Сообщение не прошло проверку подлинности"
    public static let noChatKeys = "На этом устройстве ещё нет ключей этого чата. Если вы вошли заново, попросите админа группы выдать их"
    public static let deviceNotConfirmed = "Это устройство ещё не подтверждено для зашифрованных чатов: подтвердите его на другом своём устройстве"
    public static let encryptionMissing = "Шифрование недоступно: библиотека шифрования не загрузилась. Сообщения в зашифрованных чатах не отправляются — обновите или переустановите Cordice"
    public static let encryptionStarting = "Шифрование ещё запускается — попробуйте через секунду"
    public static let encrypted = "🔒 Зашифрованное сообщение"
}

/// The chat's group is not here yet and this device may not make it (a group whose owner hasn't).
public struct E2eeNotReady: LocalizedError { public var errorDescription: String? { E2eeText.noChatKeys } }
/// This device waits for an old device of the account to confirm it.
public struct E2eeNeedsLink: LocalizedError { public var errorDescription: String? { E2eeText.deviceNotConfirmed } }
/// The engine isn't running yet (signed in a moment ago, or offline at start).
public struct E2eeNotStarted: LocalizedError { public var errorDescription: String? { E2eeText.encryptionStarting } }

enum B64 {
    static func enc(_ d: Data) -> String { d.base64EncodedString() }
    static func dec(_ s: String) -> Data? { Data(base64Encoded: s) }
}

/// Which ciphertext a kept plaintext was read from (§3.2): the first 12 bytes of its SHA-256, base64 (as the web keeps it).
public func e2eeFingerprint(_ ciphertext: Data) -> String {
    B64.enc(Data(SHA256.hash(data: ciphertext).prefix(12)))
}

/// A forward's label (`fw`, §3.3): the original author's name, their user id and the original time (ms).
public struct E2eeForward: Equatable, Sendable {
    public var name: String
    public var user: Int64?
    public var atMs: Int64?

    public init(name: String, user: Int64? = nil, atMs: Int64? = nil) {
        self.name = name
        self.user = user
        self.atMs = atMs
    }

    var json: [String: Any] {
        var o: [String: Any] = ["n": name]
        if let user { o["u"] = String(user) }
        if let atMs { o["at"] = atMs }
        return o
    }

    /// A malformed label refuses the whole message.
    static func from(_ o: [String: Any]) -> E2eeForward? {
        guard let n = o["n"] as? String, !n.isEmpty, n.count <= 128 else { return nil }
        var user: Int64?
        if let raw = o["u"] {
            guard let s = raw as? String, s.count <= 20, s.allSatisfy(\.isASCIIDigit), let u = Int64(s) else { return nil }
            user = u
        }
        var at: Int64?
        if let raw = o["at"] {
            guard let a = E2eeJSON.int(raw), a > 0 else { return nil }
            at = a
        }
        return E2eeForward(name: n, user: user, atMs: at)
    }
}

/// Layer 26: a contact inside an encrypted message (`ct`).
public struct E2eeContact: Equatable, Sendable {
    public var user: Int64
    public var name: String
    public var username: String?

    public init(user: Int64, name: String, username: String? = nil) {
        self.user = user
        self.name = name
        self.username = username
    }

    var json: [String: Any] {
        var o: [String: Any] = ["u": String(user), "n": name]
        if let username { o["h"] = username }
        return o
    }

    static func from(_ o: [String: Any]) -> E2eeContact? {
        guard let s = o["u"] as? String, s.count <= 20, s.allSatisfy(\.isASCIIDigit), let u = Int64(s), u > 0 else { return nil }
        guard let n = o["n"] as? String, !n.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, n.count <= 128 else { return nil }
        var h: String?
        if let raw = o["h"] {
            guard let s = raw as? String, (1...32).contains(s.count),
                  s.unicodeScalars.allSatisfy({ CharacterSet.alphanumerics.contains($0) && $0.isASCII || $0 == "." || $0 == "_" }) else { return nil }
            h = s
        }
        return E2eeContact(user: u, name: n, username: h)
    }
}

/// The payload inside an encrypted message (JSON v1, the same on every client) and what this device keeps with it.
public struct E2eePayload: Equatable, Sendable {
    public var text: String
    public var kf: String?
    public var replyTo: Int64?
    /// Attachments (§3.1): encrypted files on the server and their keys.
    public var files: [E2eeFile] = []
    /// An edit (§3.2): the message whose text this replaces.
    public var edits: Int64?
    public var forward: E2eeForward?
    public var contact: E2eeContact?
    /// Kept on this device only.
    public var cx: String?
    public var commitment: String?
    public var tag: String?
    public var author: Int64?
    public var atMs: Int64?
    /// This device can't show it: sent before it joined, refused by the core, or altered.
    public var unreadable = false

    public init(
        text: String, kf: String? = nil, replyTo: Int64? = nil, files: [E2eeFile] = [], edits: Int64? = nil,
        forward: E2eeForward? = nil, contact: E2eeContact? = nil, cx: String? = nil, commitment: String? = nil,
        tag: String? = nil, author: Int64? = nil, atMs: Int64? = nil, unreadable: Bool = false
    ) {
        self.text = text
        self.kf = kf
        self.replyTo = replyTo
        self.files = files
        self.edits = edits
        self.forward = forward
        self.contact = contact
        self.cx = cx
        self.commitment = commitment
        self.tag = tag
        self.author = author
        self.atMs = atMs
        self.unreadable = unreadable
    }

    private var wireObject: [String: Any] {
        var o: [String: Any] = ["v": 1, "t": text]
        if let kf { o["kf"] = kf }
        if let replyTo { o["r"] = String(replyTo) }
        if let edits { o["e"] = String(edits) }
        if !files.isEmpty { o["f"] = files.map(\.json) }
        if let forward { o["fw"] = forward.json }
        if let contact { o["ct"] = contact.json }
        return o
    }

    /// What goes inside the ciphertext.
    public func wire() -> String { E2eeJSON.string(wireObject) }

    /// What this device keeps.
    public func stored() -> String {
        var o = wireObject
        if let cx { o["cx"] = cx }
        if let commitment { o["fc"] = commitment }
        if let tag { o["ft"] = tag }
        if let author { o["a"] = String(author) }
        if let atMs { o["at"] = atMs }
        if unreadable { o["u"] = true }
        return E2eeJSON.string(o)
    }

    public static func parse(_ json: String) -> E2eePayload? {
        guard let o = E2eeJSON.object(json), E2eeJSON.int(o["v"]) == 1, let t = o["t"] as? String else { return nil }
        var p = E2eePayload(text: t)
        if let raw = o["e"] {
            guard let s = raw as? String, let e = Int64(s) else { return nil }
            p.edits = e
        }
        if let raw = o["f"] {
            guard let a = raw as? [Any], let files = E2eeFile.list(from: a) else { return nil }
            p.files = files
        }
        if let raw = o["fw"] {
            guard let f = (raw as? [String: Any]).flatMap(E2eeForward.from) else { return nil }
            p.forward = f
        }
        if let raw = o["ct"] {
            guard let c = (raw as? [String: Any]).flatMap(E2eeContact.from) else { return nil }
            p.contact = c
        }
        p.kf = (o["kf"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        p.replyTo = (o["r"] as? String).flatMap { Int64($0) }
        p.cx = (o["cx"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        p.commitment = (o["fc"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        p.tag = (o["ft"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        p.author = (o["a"] as? String).flatMap { Int64($0) }
        p.atMs = E2eeJSON.int(o["at"])
        p.unreadable = (o["u"] as? Bool) ?? false
        return p
    }
}

/// My whole set of reactions on a message (§3.2), JSON v1: `{"v":1,"re":"<message>","s":[…]}`.
public enum E2eeReactionSet {
    public static let max = 3

    public static func wire(message: Int64, emoji: [String]) -> String {
        E2eeJSON.string(["v": 1, "re": String(message), "s": Array(emoji.suffix(max))])
    }

    /// The set if it is one (no `t`: it can't pass for a message) for `message`; else nil.
    public static func parse(_ json: String, message: Int64) -> [String]? {
        guard let o = E2eeJSON.object(json), E2eeJSON.int(o["v"]) == 1, o["t"] == nil,
              o["re"] as? String == String(message), let a = o["s"] as? [Any], a.count <= max else { return nil }
        var out: [String] = []
        for e in a {
            guard let s = e as? String, !s.isEmpty, s.count <= 32 else { return nil }
            if !out.contains(s) { out.append(s) }
        }
        return out
    }
}

enum E2eeJSON {
    static func string(_ o: Any) -> String {
        guard let d = try? JSONSerialization.data(withJSONObject: o, options: [.withoutEscapingSlashes]) else { return "{}" }
        return String(decoding: d, as: UTF8.self)
    }

    static func object(_ s: String) -> [String: Any]? {
        (try? JSONSerialization.jsonObject(with: Data(s.utf8))) as? [String: Any]
    }

    /// A whole number from JSON (NSNumber, not a Bool).
    static func int(_ v: Any?) -> Int64? {
        guard let n = v as? NSNumber, CFGetTypeID(n as CFTypeRef) != CFBooleanGetTypeID() else { return nil }
        let d = n.doubleValue
        guard d.isFinite, d == d.rounded(), abs(d) <= 9_007_199_254_740_991 else { return nil }
        return n.int64Value
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}
