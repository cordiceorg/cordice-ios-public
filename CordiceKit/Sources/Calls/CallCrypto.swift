import CryptoKit
import Foundation

/// The cryptography of `cordice-call-v1` (cordice-docs/security/calls-e2ee.md), pure and stateless:
/// key shares (X25519 → HKDF-SHA256 → AES-256-GCM), the forward ratchet, the LiveKit passphrase,
/// the data-message envelope and the 4-emoji check. Checked against
/// cordice-protocol/vectors/calls-e2ee-vectors.json in `CallCryptoTests`, same file as web and Android.
public enum CallCrypto {
    public static let protocolName = "cordice-call-v1"
    /// `GetVoiceTokenRequest.e2ee_version` this client speaks.
    public static let version: UInt32 = 1
    /// LiveKit key provider parameters (the same on every platform).
    public static let ratchetSalt = "LKFrameEncryptionKey"
    public static let ratchetWindowSize: Int32 = 8
    public static let failureTolerance: Int32 = -1
    public static let keyRingSize: Int32 = 16

    public enum Failure: Error, Equatable {
        case badKey
        case badBlob
        case badEnvelope
    }

    // MARK: Keys

    /// A fresh ephemeral X25519 pair (one per room connection; never leaves memory).
    public static func newKeyPair() -> Curve25519.KeyAgreement.PrivateKey {
        Curve25519.KeyAgreement.PrivateKey()
    }

    /// 32 random bytes from the system CSPRNG (a new epoch key).
    public static func randomKey() -> Data {
        SymmetricKey(size: .bits256).withUnsafeBytes { Data($0) }
    }

    /// 12 random bytes for AES-GCM.
    public static func randomNonce() -> Data {
        AES.GCM.Nonce().withUnsafeBytes { Data($0) }
    }

    // MARK: Key share (spec §3)

    /// `HKDF(X25519(sk_S, pk_R), salt = pk_S ‖ pk_R, info = "cordice-call-v1|<room>|<epoch>")`.
    /// `mine` is either side: the sender wraps with (sk_S, pk_R), the recipient unwraps with (sk_R, pk_S).
    public static func wrapKey(
        mine: Curve25519.KeyAgreement.PrivateKey, theirs: Data,
        senderPub: Data, recipientPub: Data, room: String, epoch: UInt32
    ) throws -> SymmetricKey {
        guard theirs.count == 32, senderPub.count == 32, recipientPub.count == 32 else { throw Failure.badKey }
        let peer = try Curve25519.KeyAgreement.PublicKey(rawRepresentation: theirs)
        let shared = try mine.sharedSecretFromKeyAgreement(with: peer)
        return shared.hkdfDerivedSymmetricKey(
            using: SHA256.self,
            salt: senderPub + recipientPub,
            sharedInfo: Data("\(protocolName)|\(room)|\(epoch)".utf8),
            outputByteCount: 32
        )
    }

    public static func shareAAD(room: String, epoch: UInt32, senderUser: Int64, recipientUser: Int64) -> Data {
        Data("\(protocolName)|share|\(room)|\(epoch)|\(senderUser)|\(recipientUser)".utf8)
    }

    /// The leader wraps the epoch key for one participant: `nonce(12) ‖ ciphertext(32) ‖ tag(16)`.
    public static func wrapShare(
        epochKey: Data, sender: Curve25519.KeyAgreement.PrivateKey, senderUser: Int64,
        recipientPub: Data, recipientUser: Int64, room: String, epoch: UInt32,
        nonce: Data = randomNonce()
    ) throws -> Data {
        guard epochKey.count == 32 else { throw Failure.badKey }
        let senderPub = sender.publicKey.rawRepresentation
        let key = try wrapKey(mine: sender, theirs: recipientPub, senderPub: senderPub, recipientPub: recipientPub, room: room, epoch: epoch)
        let aad = shareAAD(room: room, epoch: epoch, senderUser: senderUser, recipientUser: recipientUser)
        return try seal(epochKey, key: key, nonce: nonce, aad: aad)
    }

    /// A participant opens a share addressed to it. Throws if anything does not match.
    public static func unwrapShare(
        blob: Data, recipient: Curve25519.KeyAgreement.PrivateKey, recipientUser: Int64,
        senderPub: Data, senderUser: Int64, room: String, epoch: UInt32
    ) throws -> Data {
        let recipientPub = recipient.publicKey.rawRepresentation
        let key = try wrapKey(mine: recipient, theirs: senderPub, senderPub: senderPub, recipientPub: recipientPub, room: room, epoch: epoch)
        let aad = shareAAD(room: room, epoch: epoch, senderUser: senderUser, recipientUser: recipientUser)
        let plain = try open(blob, key: key, aad: aad)
        guard plain.count == 32 else { throw Failure.badBlob }
        return plain
    }

    // MARK: Ratchet, media, data keys (spec §4–6)

    /// `HKDF(ikm, salt = "", info)`, 32 bytes.
    public static func hkdf(_ ikm: Data, info: String) -> Data {
        HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: ikm),
            salt: Data(),
            info: Data(info.utf8),
            outputByteCount: 32
        ).withUnsafeBytes { Data($0) }
    }

    /// `K_{e+1}` from `K_e` (a new participant cannot go back to `K_e`).
    public static func ratchet(_ key: Data, room: String, nextEpoch: UInt32) -> Data {
        hkdf(key, info: "\(protocolName)|ratchet|\(room)|\(nextEpoch)")
    }

    public static func mediaKey(_ key: Data, room: String, epoch: UInt32) -> Data {
        hkdf(key, info: "\(protocolName)|media|\(room)|\(epoch)")
    }

    /// The string handed to LiveKit's shared-key provider: base64url of the media key without `=`.
    public static func livekitPassphrase(_ key: Data, room: String, epoch: UInt32) -> String {
        base64url(mediaKey(key, room: room, epoch: epoch))
    }

    /// Slot in LiveKit's key ring.
    public static func keyIndex(epoch: UInt32) -> Int32 {
        Int32(epoch % UInt32(keyRingSize))
    }

    public static func dataKey(_ key: Data, room: String, epoch: UInt32) -> Data {
        hkdf(key, info: "\(protocolName)|data|\(room)|\(epoch)")
    }

    // MARK: Data envelope (spec §6)

    static let envelopeMagic = Data("CDC1".utf8)

    public static func dataAAD(room: String, epoch: UInt32, identity: String) -> Data {
        Data("\(protocolName)|data|\(room)|\(epoch)|\(identity)".utf8)
    }

    /// `"CDC1" ‖ epoch (BE32) ‖ nonce(12) ‖ AES-256-GCM(data_key, nonce, payload, aad)`.
    public static func sealData(
        _ payload: Data, epochKey: Data, epoch: UInt32, room: String, identity: String,
        nonce: Data = randomNonce()
    ) throws -> Data {
        let key = SymmetricKey(data: dataKey(epochKey, room: room, epoch: epoch))
        let body = try seal(payload, key: key, nonce: nonce, aad: dataAAD(room: room, epoch: epoch, identity: identity))
        return envelopeMagic + bigEndian(epoch) + body
    }

    /// The epoch a packet claims (nil: not a `CDC1` packet).
    public static func envelopeEpoch(_ packet: Data) -> UInt32? {
        let bytes = [UInt8](packet)
        guard bytes.count >= 4 + 4 + 12 + 16, Data(bytes[0..<4]) == envelopeMagic else { return nil }
        return bytes[4..<8].reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }

    /// Opens a packet with the key of the epoch it names (`keyFor` returns nil for an unknown epoch).
    public static func openData(_ packet: Data, room: String, identity: String, keyFor: (UInt32) -> Data?) throws -> Data {
        guard let epoch = envelopeEpoch(packet), let epochKey = keyFor(epoch) else { throw Failure.badEnvelope }
        let key = SymmetricKey(data: dataKey(epochKey, room: room, epoch: epoch))
        return try open(Data(packet.dropFirst(8)), key: key, aad: dataAAD(room: room, epoch: epoch, identity: identity))
    }

    // MARK: Emoji check (spec §7)

    /// `SHA-256("cordice-call-v1|sas|<room>|" ‖ epoch BE32 ‖ sorted unique pubkeys)`.
    public static func sasHash(room: String, epoch: UInt32, pubkeys: [Data]) -> Data {
        var input = Data("\(protocolName)|sas|\(room)|".utf8)
        input.append(bigEndian(epoch))
        for key in sortedUnique(pubkeys) { input.append(key) }
        return Data(SHA256.hash(data: input))
    }

    public static func sasEmoji(room: String, epoch: UInt32, pubkeys: [Data]) -> [String] {
        let h = [UInt8](sasHash(room: room, epoch: epoch, pubkeys: pubkeys))
        return (0..<4).map { emoji[Int(h[$0])] }
    }

    /// Byte-wise ascending, duplicates removed.
    static func sortedUnique(_ keys: [Data]) -> [Data] {
        var seen = Set<Data>()
        return keys.filter { seen.insert($0).inserted }.sorted { $0.lexicographicallyPrecedes($1) }
    }

    // MARK: Helpers

    static func seal(_ plain: Data, key: SymmetricKey, nonce: Data, aad: Data) throws -> Data {
        let box = try AES.GCM.seal(plain, using: key, nonce: AES.GCM.Nonce(data: nonce), authenticating: aad)
        return nonce + box.ciphertext + box.tag
    }

    static func open(_ blob: Data, key: SymmetricKey, aad: Data) throws -> Data {
        guard blob.count >= 12 + 16 else { throw Failure.badBlob }
        let bytes = [UInt8](blob)
        let box = try AES.GCM.SealedBox(
            nonce: AES.GCM.Nonce(data: Data(bytes[0..<12])),
            ciphertext: Data(bytes[12..<(bytes.count - 16)]),
            tag: Data(bytes[(bytes.count - 16)...])
        )
        return try AES.GCM.open(box, using: key, authenticating: aad)
    }

    static func bigEndian(_ v: UInt32) -> Data {
        Data([UInt8(v >> 24 & 0xff), UInt8(v >> 16 & 0xff), UInt8(v >> 8 & 0xff), UInt8(v & 0xff)])
    }

    public static func base64url(_ data: Data) -> String {
        data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }

    /// The 256 emoji of the check, in the fixed order of the vectors file (`emoji`).
    public static let emoji: [String] = [
        "🐀", "🐁", "🐂", "🐃", "🐄", "🐅", "🐆", "🐇", "🐈", "🐉", "🐊", "🐋", "🐌", "🐍", "🐎", "🐏",
        "🐐", "🐑", "🐒", "🐓", "🐔", "🐕", "🐖", "🐗", "🐘", "🐙", "🐚", "🐛", "🐜", "🐝", "🐞", "🐟",
        "🐠", "🐡", "🐢", "🐣", "🐤", "🐥", "🐦", "🐧", "🐨", "🐩", "🐪", "🐫", "🐬", "🐭", "🐮", "🐯",
        "🐰", "🐱", "🐲", "🐳", "🐴", "🐵", "🐶", "🐷", "🐸", "🐹", "🐺", "🐻", "🐼", "🐽", "🐾", "👀",
        "👂", "👃", "👄", "👅", "👆", "👇", "👈", "👉", "👊", "👋", "👌", "👍", "👎", "👏", "👐", "👑",
        "👒", "👓", "👔", "👕", "👖", "👗", "👘", "👙", "👚", "👛", "👜", "👝", "👞", "👟", "👠", "👡",
        "👢", "👣", "👤", "👥", "👦", "👧", "👨", "👩", "👪", "👫", "👬", "👭", "👮", "👯", "👰", "👱",
        "👲", "👳", "👴", "👵", "👶", "👷", "👸", "👹", "👺", "👻", "👼", "👽", "👾", "👿", "💀", "💁",
        "💂", "💃", "💄", "💅", "💆", "💇", "💈", "💉", "💊", "💋", "💌", "💍", "💎", "💏", "💐", "💑",
        "💒", "💓", "💔", "💕", "💖", "💗", "💘", "💙", "💚", "💛", "💜", "💝", "💞", "💟", "💠", "💡",
        "💢", "💣", "💤", "💥", "💦", "💧", "💨", "💩", "💪", "💫", "💬", "💭", "💮", "💯", "💰", "💱",
        "💲", "💳", "💴", "💵", "💶", "💷", "💸", "💹", "💺", "💻", "💼", "💽", "💾", "💿", "📀", "📁",
        "📂", "📃", "📄", "📅", "📆", "📇", "📈", "📉", "📊", "📋", "📌", "📍", "📎", "📏", "📐", "📑",
        "📒", "📓", "📔", "📕", "📖", "📗", "📘", "📙", "📚", "📛", "📜", "📝", "📞", "📟", "📠", "📡",
        "📢", "📣", "📤", "📥", "📦", "📧", "📨", "📩", "📪", "📫", "📬", "📭", "📮", "📯", "📰", "📱",
        "📲", "📳", "📴", "📵", "📶", "📷", "📹", "📺", "📻", "📼", "🌰", "🌱", "🌲", "🌳", "🌴", "🌵",
    ]
}
