import CryptoKit
import Foundation

/// One attachment inside an encrypted message (`E2eePayload.f`, cordice-docs/security/e2ee-chats.md §3.1): the server
/// keeps only the file's ciphertext; its key, digest, type, name and the rest travel inside the MLS message.
public struct E2eeFile: Equatable, Sendable {
    public var id: Int64
    /// `photo`, `video`, `voice` or `file`.
    public var kind: String
    /// The file key, base64 (32 bytes).
    public var key: String
    /// SHA-256 of the ciphertext, base64.
    public var digest: String
    public var mime: String
    /// Plaintext size, bytes.
    public var size: Int64
    public var name: String?
    public var width: Int?
    public var height: Int?
    public var durationMs: Int?
    /// Voice: loudness 0–255 per slice, base64.
    public var waveform: String?
    /// Photo / video: a JPEG preview, base64 (long side ≤ 96 px).
    public var thumb: String?

    public init(
        id: Int64, kind: String, key: String, digest: String, mime: String, size: Int64, name: String? = nil,
        width: Int? = nil, height: Int? = nil, durationMs: Int? = nil, waveform: String? = nil, thumb: String? = nil
    ) {
        self.id = id
        self.kind = kind
        self.key = key
        self.digest = digest
        self.mime = mime
        self.size = size
        self.name = name
        self.width = width
        self.height = height
        self.durationMs = durationMs
        self.waveform = waveform
        self.thumb = thumb
    }

    public static let kinds: Set<String> = ["photo", "video", "voice", "file"]

    var json: [String: Any] {
        var o: [String: Any] = ["id": String(id), "as": kind, "k": key, "d": digest, "m": mime, "s": size]
        if let name { o["n"] = name }
        if let width { o["w"] = width }
        if let height { o["h"] = height }
        if let durationMs { o["ms"] = durationMs }
        if let waveform { o["wf"] = waveform }
        if let thumb { o["th"] = thumb }
        return o
    }

    /// An attachment as it came out of a decrypted message; nil — malformed (the message is refused).
    static func of(_ o: [String: Any]) -> E2eeFile? {
        guard let ids = o["id"] as? String, (1...20).contains(ids.count), ids.allSatisfy({ $0.isASCII && $0.isNumber }), let id = Int64(ids),
              let kind = o["as"] as? String, kinds.contains(kind),
              let key = o["k"] as? String, let digest = o["d"] as? String, let mime = o["m"] as? String,
              let size = E2eeJSON.int(o["s"]), size > 0 else { return nil }
        var f = E2eeFile(id: id, kind: kind, key: key, digest: digest, mime: mime, size: size)
        func str(_ k: String) -> String?? {
            guard let raw = o[k] else { return .some(nil) }
            guard let s = raw as? String else { return nil }
            return .some(s)
        }
        func num(_ k: String) -> Int?? {
            guard let raw = o[k] else { return .some(nil) }
            guard let n = raw as? NSNumber, CFGetTypeID(n as CFTypeRef) != CFBooleanGetTypeID(), n.doubleValue.isFinite, n.doubleValue >= 0 else { return nil }
            return .some(Int(clamping: n.int64Value))
        }
        guard let n = str("n"), let w = num("w"), let h = num("h"), let ms = num("ms"), let wf = str("wf"), let th = str("th") else { return nil }
        f.name = n
        f.width = w
        f.height = h
        f.durationMs = ms
        f.waveform = wf
        f.thumb = th
        return f
    }

    /// 1–10 attachments; several only as an album of photos and videos.
    static func list(from a: [Any]) -> [E2eeFile]? {
        guard a.count <= E2eeFiles.maxFiles else { return nil }
        var list: [E2eeFile] = []
        for item in a {
            guard let o = item as? [String: Any], let f = of(o) else { return nil }
            list.append(f)
        }
        if list.count > 1 && !list.allSatisfy({ $0.kind == "photo" || $0.kind == "video" }) { return nil }
        return list
    }
}

/// A file that doesn't match what its message says (size, digest, a chunk that doesn't open): never shown.
public struct E2eeFileDamaged: Error { public let why: String }

/// Files of end-to-end encrypted chats (`cordice-file-v1`, the same as web `features/e2ee/files.ts` and Android
/// `E2eeFiles`): each file gets its own random 256-bit key and is encrypted in 64 KiB chunks with AES-256-GCM; the
/// nonce of chunk i is i (11 bytes, big-endian) and a last-chunk flag, so chunks can't be reordered, dropped or cut off.
public enum E2eeFiles {
    public static let chunk = 65_536
    public static let tagSize = 16
    public static let maxFiles = 10

    public struct Sealed: Sendable {
        public let key: Data
        public let digest: Data
    }

    /// How big the ciphertext of `size` plaintext bytes is.
    public static func cipherSize(_ size: Int64) -> Int64 {
        size + Int64(tagSize) * max(1, (size + Int64(chunk) - 1) / Int64(chunk))
    }

    static func nonce(_ i: Int64, last: Bool) throws -> AES.GCM.Nonce {
        var n = [UInt8](repeating: 0, count: 12)
        var x = UInt64(i)
        for p in stride(from: 10, through: 0, by: -1) {
            n[p] = UInt8(x & 0xff)
            x >>= 8
        }
        n[11] = last ? 1 : 0
        return try AES.GCM.Nonce(data: n)
    }

    /// Encrypts `plain` into `out` under a fresh key → the key and the SHA-256 of the ciphertext.
    public static func seal(_ plain: URL, to out: URL) throws -> Sealed {
        try seal(plain, to: out, key: SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) })
    }

    /// Under a given key: tests only (a cross-client vector).
    static func seal(_ plain: URL, to out: URL, key: Data) throws -> Sealed {
        let size = Int64((try FileManager.default.attributesOfItem(atPath: plain.path)[.size] as? NSNumber)?.int64Value ?? 0)
        let count = max(1, (size + Int64(chunk) - 1) / Int64(chunk))
        let input = try FileHandle(forReadingFrom: plain)
        defer { try? input.close() }
        FileManager.default.createFile(atPath: out.path, contents: nil)
        let output = try FileHandle(forWritingTo: out)
        defer { try? output.close() }
        let k = SymmetricKey(data: key)
        var sha = SHA256()
        for i in 0..<count {
            let want = Int(min(Int64(chunk), size - i * Int64(chunk)))
            let piece = want > 0 ? (try input.read(upToCount: want) ?? Data()) : Data()
            let box = try AES.GCM.seal(piece, using: k, nonce: try nonce(i, last: i == count - 1))
            let c = box.ciphertext + box.tag
            sha.update(data: c)
            try output.write(contentsOf: c)
        }
        return Sealed(key: key, digest: Data(sha.finalize()))
    }

    /// Checks a downloaded ciphertext against its attachment and decrypts it into `out`. Throws `E2eeFileDamaged` on any
    /// mismatch; `out` is then deleted, so nothing of such a file is ever shown.
    public static func open(_ cipherFile: URL, file f: E2eeFile, to out: URL) throws {
        do {
            let length = Int64((try FileManager.default.attributesOfItem(atPath: cipherFile.path)[.size] as? NSNumber)?.int64Value ?? -1)
            guard length == cipherSize(f.size) else { throw E2eeFileDamaged(why: "size") }
            guard let want = B64.dec(f.digest) else { throw E2eeFileDamaged(why: "digest") }
            var sha = SHA256()
            let check = try FileHandle(forReadingFrom: cipherFile)
            while let d = try check.read(upToCount: chunk), !d.isEmpty { sha.update(data: d) }
            try? check.close()
            guard Data(sha.finalize()) == want else { throw E2eeFileDamaged(why: "digest") }
            guard let keyData = B64.dec(f.key), keyData.count == 32 else { throw E2eeFileDamaged(why: "key") }
            let key = SymmetricKey(data: keyData)
            let count = max(1, (f.size + Int64(chunk) - 1) / Int64(chunk))
            let input = try FileHandle(forReadingFrom: cipherFile)
            defer { try? input.close() }
            FileManager.default.createFile(atPath: out.path, contents: nil)
            let output = try FileHandle(forWritingTo: out)
            defer { try? output.close() }
            for i in 0..<count {
                let len = Int(min(Int64(chunk + tagSize), length - i * Int64(chunk + tagSize)))
                guard let piece = try input.read(upToCount: len), piece.count == len, len >= tagSize else { throw E2eeFileDamaged(why: "chunk \(i)") }
                let box: AES.GCM.SealedBox
                let p: Data
                do {
                    box = try AES.GCM.SealedBox(nonce: try nonce(i, last: i == count - 1), ciphertext: piece.prefix(len - tagSize), tag: piece.suffix(tagSize))
                    p = try AES.GCM.open(box, using: key)
                } catch {
                    throw E2eeFileDamaged(why: "chunk \(i)")
                }
                try output.write(contentsOf: p)
            }
        } catch {
            try? FileManager.default.removeItem(at: out)
            throw error
        }
    }
}

/// The code a new device shows so an old device of the same account confirms it (§3.5), the same as web
/// `linkCode.ts` and Android `LinkCode`: the core's 52-byte link request as text for a QR code or for copying.
public enum E2eeLinkCode {
    private static let prefix = "cordice-link:"
    private static let magic: [UInt8] = [0x43, 0x52, 0x51, 0x31] // "CRQ1"
    private static let length = 52

    public static func text(_ qr: Data) -> String {
        prefix + qr.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    public static func looksLike(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix(prefix)
    }

    public static func parse(_ text: String) -> Data? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard t.hasPrefix(prefix) else { return nil }
        var s = String(t.dropFirst(prefix.count)).replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        while s.count % 4 != 0 { s += "=" }
        guard let b = Data(base64Encoded: s), b.count == length, Array(b.prefix(4)) == magic else { return nil }
        return b
    }

    /// Whose device asks: the user and device ids in the code (big-endian, after the magic).
    public static func device(_ qr: Data) -> (userID: Int64, deviceID: Int64) {
        let bytes = [UInt8](qr)
        func be(_ at: Int) -> Int64 {
            var v: UInt64 = 0
            for i in 0..<8 { v = (v << 8) | UInt64(bytes[at + i]) }
            return Int64(bitPattern: v)
        }
        return (be(4), be(12))
    }
}
