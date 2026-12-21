import CryptoKit
import XCTest
@testable import CordiceKit

/// `cordice-call-v1` against cordice-protocol/vectors/calls-e2ee-vectors.json (bundled by project.yml) —
/// the same file the web and Android tests read.
final class CallCryptoTests: XCTestCase {
    private var v: [String: Any] = [:]

    override func setUpWithError() throws {
        let url = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "calls-e2ee-vectors", withExtension: "json"))
        v = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(contentsOf: url)) as? [String: Any])
    }

    private func section(_ name: String) throws -> [String: Any] {
        try XCTUnwrap(v[name] as? [String: Any])
    }

    private func hex(_ s: Any?) throws -> Data {
        let str = try XCTUnwrap(s as? String)
        var out = Data()
        var i = str.startIndex
        while i < str.endIndex {
            let j = str.index(i, offsetBy: 2)
            out.append(try XCTUnwrap(UInt8(str[i..<j], radix: 16)))
            i = j
        }
        return out
    }

    private func key(_ s: Any?) throws -> Curve25519.KeyAgreement.PrivateKey {
        try Curve25519.KeyAgreement.PrivateKey(rawRepresentation: hex(s))
    }

    private func u32(_ s: Any?) throws -> UInt32 { UInt32(try XCTUnwrap(s as? Int)) }

    func testLiveKitParameters() throws {
        let lk = try section("livekit")
        XCTAssertEqual(lk["key_ring_size"] as? Int, Int(CallCrypto.keyRingSize))
        XCTAssertEqual(lk["ratchet_window_size"] as? Int, Int(CallCrypto.ratchetWindowSize))
        XCTAssertEqual(lk["ratchet_salt"] as? String, CallCrypto.ratchetSalt)
        XCTAssertEqual(lk["failure_tolerance"] as? Int, Int(CallCrypto.failureTolerance))
        XCTAssertEqual(lk["shared_key"] as? Bool, true)
        XCTAssertEqual(v["version"] as? Int, Int(CallCrypto.version))
    }

    func testEmojiTable() throws {
        XCTAssertEqual(v["emoji"] as? [String], CallCrypto.emoji)
        XCTAssertEqual(CallCrypto.emoji.count, 256)
    }

    func testX25519() throws {
        let x = try section("x25519")
        let leader = try key(x["leader_private"])
        let recipient = try key(x["recipient_private"])
        let third = try key(x["third_private"])
        XCTAssertEqual(leader.publicKey.rawRepresentation, try hex(x["leader_public"]))
        XCTAssertEqual(recipient.publicKey.rawRepresentation, try hex(x["recipient_public"]))
        XCTAssertEqual(third.publicKey.rawRepresentation, try hex(x["third_public"]))
        let shared = try leader.sharedSecretFromKeyAgreement(with: recipient.publicKey)
        XCTAssertEqual(shared.withUnsafeBytes { Data($0) }, try hex(x["shared_secret"]))
    }

    func testShareWrapAndUnwrap() throws {
        let x = try section("x25519")
        let s = try section("share")
        let leader = try key(x["leader_private"])
        let recipient = try key(x["recipient_private"])
        let room = try XCTUnwrap(s["room"] as? String)
        let epoch = try u32(s["epoch"])
        let senderUser = try XCTUnwrap(Int64(XCTUnwrap(s["sender_user"] as? String)))
        let recipientUser = try XCTUnwrap(Int64(XCTUnwrap(s["recipient_user"] as? String)))
        let epochKey = try hex(s["epoch_key"])
        let leaderPub = leader.publicKey.rawRepresentation
        let recipientPub = recipient.publicKey.rawRepresentation

        XCTAssertEqual(leaderPub + recipientPub, try hex(s["salt"]))
        let wrap = try CallCrypto.wrapKey(mine: leader, theirs: recipientPub, senderPub: leaderPub, recipientPub: recipientPub, room: room, epoch: epoch)
        XCTAssertEqual(wrap.withUnsafeBytes { Data($0) }, try hex(s["wrap_key"]))
        XCTAssertEqual(
            CallCrypto.shareAAD(room: room, epoch: epoch, senderUser: senderUser, recipientUser: recipientUser),
            Data(try XCTUnwrap(s["aad_utf8"] as? String).utf8)
        )

        let blob = try CallCrypto.wrapShare(
            epochKey: epochKey, sender: leader, senderUser: senderUser,
            recipientPub: recipientPub, recipientUser: recipientUser, room: room, epoch: epoch,
            nonce: hex(s["nonce"])
        )
        XCTAssertEqual(blob, try hex(s["blob"]))
        XCTAssertEqual(blob.count, 60)

        let opened = try CallCrypto.unwrapShare(
            blob: blob, recipient: recipient, recipientUser: recipientUser,
            senderPub: leaderPub, senderUser: senderUser, room: room, epoch: epoch
        )
        XCTAssertEqual(opened, epochKey)

        // Any other epoch, sender or recipient id fails the tag.
        XCTAssertThrowsError(try CallCrypto.unwrapShare(blob: blob, recipient: recipient, recipientUser: recipientUser, senderPub: leaderPub, senderUser: senderUser, room: room, epoch: epoch + 1))
        XCTAssertThrowsError(try CallCrypto.unwrapShare(blob: blob, recipient: recipient, recipientUser: recipientUser, senderPub: leaderPub, senderUser: senderUser + 1, room: room, epoch: epoch))
        let third = try key(x["third_private"])
        XCTAssertThrowsError(try CallCrypto.unwrapShare(blob: blob, recipient: third, recipientUser: recipientUser, senderPub: leaderPub, senderUser: senderUser, room: room, epoch: epoch))
    }

    func testRatchet() throws {
        let r = try section("ratchet")
        let room = try XCTUnwrap(r["room"] as? String)
        XCTAssertEqual(try u32(r["to_epoch"]), try u32(r["from_epoch"]) + 1)
        XCTAssertEqual(CallCrypto.ratchet(try hex(r["prev_key"]), room: room, nextEpoch: try u32(r["to_epoch"])), try hex(r["next_key"]))
    }

    func testMediaKeyAndPassphrase() throws {
        let m = try section("media")
        let room = try XCTUnwrap(m["room"] as? String)
        let epoch = try u32(m["epoch"])
        let k = try hex(m["epoch_key"])
        XCTAssertEqual(CallCrypto.mediaKey(k, room: room, epoch: epoch), try hex(m["media_key"]))
        let passphrase = CallCrypto.livekitPassphrase(k, room: room, epoch: epoch)
        XCTAssertEqual(passphrase, m["livekit_passphrase_b64url"] as? String)
        XCTAssertEqual(passphrase.count, 43)
        XCTAssertEqual(Int(CallCrypto.keyIndex(epoch: epoch)), m["key_index"] as? Int)
        XCTAssertEqual(CallCrypto.keyIndex(epoch: 17), 1)
    }

    func testDataEnvelope() throws {
        let d = try section("data")
        let room = try XCTUnwrap(d["room"] as? String)
        let epoch = try u32(d["epoch"])
        let identity = try XCTUnwrap(d["sender_identity"] as? String)
        let k = try hex(d["epoch_key"])
        let plain = Data(try XCTUnwrap(d["plaintext_utf8"] as? String).utf8)
        XCTAssertEqual(CallCrypto.dataKey(k, room: room, epoch: epoch), try hex(d["data_key"]))
        XCTAssertEqual(CallCrypto.dataAAD(room: room, epoch: epoch, identity: identity), Data(try XCTUnwrap(d["aad_utf8"] as? String).utf8))

        let packet = try CallCrypto.sealData(plain, epochKey: k, epoch: epoch, room: room, identity: identity, nonce: hex(d["nonce"]))
        XCTAssertEqual(packet, try hex(d["envelope"]))
        XCTAssertEqual(CallCrypto.envelopeEpoch(packet), epoch)

        XCTAssertEqual(try CallCrypto.openData(packet, room: room, identity: identity) { $0 == epoch ? k : nil }, plain)
        // Another sender identity, an unknown epoch, a packet without CDC1: dropped.
        XCTAssertThrowsError(try CallCrypto.openData(packet, room: room, identity: "1002") { _ in k })
        XCTAssertThrowsError(try CallCrypto.openData(packet, room: room, identity: identity) { _ in nil })
        XCTAssertThrowsError(try CallCrypto.openData(Data("{\"t\":\"sound\"}".utf8), room: room, identity: identity) { _ in k })
    }

    func testSas() throws {
        let s = try section("sas")
        let room = try XCTUnwrap(s["room"] as? String)
        let epoch = try u32(s["epoch"])
        let keys = try XCTUnwrap(s["pubkeys"] as? [String]).map { try hex($0) }
        XCTAssertEqual(CallCrypto.sasHash(room: room, epoch: epoch, pubkeys: keys), try hex(s["sha256"]))
        // Order and duplicates do not matter.
        let shuffled = [keys[2], keys[0], keys[1], keys[0]]
        XCTAssertEqual(CallCrypto.sasHash(room: room, epoch: epoch, pubkeys: shuffled), try hex(s["sha256"]))
        XCTAssertEqual(CallCrypto.sasEmoji(room: room, epoch: epoch, pubkeys: shuffled), s["emoji"] as? [String])
        let indices = try XCTUnwrap(s["indices"] as? [Int])
        XCTAssertEqual(indices.map { CallCrypto.emoji[$0] }, s["emoji"] as? [String])
    }
}
