import CryptoKit
import XCTest
@testable import CordiceKit

/// The key leader rules of `cordice-call-v1` (spec §2–3) on `CallKeyEngine`, no network or timers.
final class CallKeyEngineTests: XCTestCase {
    private let room = "conv_42"
    private let t0 = Date(timeIntervalSince1970: 1_800_000_000)

    private func priv(_ n: UInt8) -> Curve25519.KeyAgreement.PrivateKey {
        try! Curve25519.KeyAgreement.PrivateKey(rawRepresentation: Data(repeating: n, count: 32))
    }

    /// An engine whose random keys are 0x01…, 0x02… in order (so tests can tell them apart).
    private func engine(_ user: Int64, _ key: Curve25519.KeyAgreement.PrivateKey) -> CallKeyEngine {
        var n: UInt8 = 0
        return CallKeyEngine(room: room, myUserID: user, privateKey: key, makeKey: {
            n &+= 1
            return Data(repeating: n, count: 32)
        })
    }

    private func member(_ user: Int64, _ joined: Int64, _ key: Curve25519.KeyAgreement.PrivateKey) -> CallMember {
        CallMember(userID: user, joinedAtMs: joined, pubkey: key.publicKey.rawRepresentation)
    }

    private func incoming(_ d: CallKeyDistribution, from user: Int64, _ key: Curve25519.KeyAgreement.PrivateKey, to recipient: Int64) throws -> CallShareIn {
        let s = try XCTUnwrap(d.shares.first { $0.userID == recipient })
        return CallShareIn(epoch: d.epoch.epoch, fromUserID: user, senderPubkey: key.publicKey.rawRepresentation, recipientPubkey: s.recipientPubkey, blob: s.blob)
    }

    // Users: A = 1 (joined first), B = 2, C = 3.
    private lazy var ka = priv(0x11)
    private lazy var kb = priv(0x22)
    private lazy var kc = priv(0x33)

    func testLeaderIsEarliestThenSmallestID() {
        let a = member(1, 500, ka), b = member(2, 100, kb), c = member(3, 100, kc)
        XCTAssertEqual(CallKeyEngine.leader(of: [a, b, c])?.userID, 2)
        XCTAssertEqual(CallKeyEngine.leader(of: [a, c])?.userID, 3)
        XCTAssertNil(CallKeyEngine.leader(of: []))
    }

    func testVoiceStateWithoutKeyIsNotAParticipant() {
        var s = Cordice_V1_VoiceState()
        s.userID = 7
        s.joinedAtMs = 1
        XCTAssertNil(CallMember(s))
        s.callPubkey = kb.publicKey.rawRepresentation
        XCTAssertEqual(CallMember(s)?.userID, 7)
    }

    func testAloneLeaderStartsAtEpochOne() throws {
        var a = engine(1, ka)
        XCTAssertNil(a.leaderStep(), "not a participant before my state with my key arrives")
        _ = a.setMembers([member(1, 100, ka)], now: t0)
        let d = try XCTUnwrap(a.leaderStep())
        XCTAssertEqual(d.epoch.epoch, 1)
        XCTAssertTrue(d.fresh)
        XCTAssertTrue(d.shares.isEmpty)
        XCTAssertEqual(a.current?.key, Data(repeating: 1, count: 32))
        XCTAssertNil(a.leaderStep(), "nothing changed")
    }

    func testJoinRatchetsAndTheNewcomerAcceptsTheShare() throws {
        var a = engine(1, ka)
        var b = engine(2, kb)
        _ = a.setMembers([member(1, 100, ka)], now: t0)
        let first = try XCTUnwrap(a.leaderStep())

        let both = [member(1, 100, ka), member(2, 200, kb)]
        _ = a.setMembers(both, now: t0)
        _ = b.setMembers(both, now: t0)
        XCTAssertNil(b.leaderStep(), "B is not the leader")
        let d = try XCTUnwrap(a.leaderStep())
        XCTAssertEqual(d.epoch.epoch, 2)
        XCTAssertFalse(d.fresh)
        XCTAssertEqual(d.epoch.key, CallCrypto.ratchet(first.epoch.key, room: room, nextEpoch: 2))
        XCTAssertEqual(d.shares.map(\.userID), [2])

        let result = b.receive(try incoming(d, from: 1, ka, to: 2), now: t0)
        XCTAssertEqual(result, .accepted(d.epoch))
        XCTAssertEqual(b.current?.key, a.current?.key)
        XCTAssertEqual(b.current?.emoji, a.current?.emoji, "both sides show the same emoji")
        // The same share again is a replay.
        XCTAssertEqual(b.receive(try incoming(d, from: 1, ka, to: 2), now: t0), .rejected)
    }

    func testReconnectWithNewKeyRatchetsToo() throws {
        var a = engine(1, ka)
        _ = a.setMembers([member(1, 100, ka), member(2, 200, kb)], now: t0)
        _ = try XCTUnwrap(a.leaderStep())
        _ = a.setMembers([member(1, 100, ka), member(2, 200, kc)], now: t0)
        let d = try XCTUnwrap(a.leaderStep())
        XCTAssertFalse(d.fresh)
        XCTAssertEqual(d.shares.first?.recipientPubkey, kc.publicKey.rawRepresentation)
    }

    func testLeaveGivesAFreshRandomKey() throws {
        var a = engine(1, ka)
        _ = a.setMembers([member(1, 100, ka), member(2, 200, kb), member(3, 300, kc)], now: t0)
        let before = try XCTUnwrap(a.leaderStep())
        _ = a.setMembers([member(1, 100, ka), member(2, 200, kb)], now: t0)
        let d = try XCTUnwrap(a.leaderStep())
        XCTAssertEqual(d.epoch.epoch, before.epoch.epoch + 1)
        XCTAssertTrue(d.fresh)
        XCTAssertNotEqual(d.epoch.key, CallCrypto.ratchet(before.epoch.key, room: room, nextEpoch: d.epoch.epoch))
        XCTAssertEqual(d.shares.map(\.userID), [2], "the one who left gets nothing")
    }

    func testRekeyFromServerGivesAFreshKeyOnce() throws {
        var a = engine(1, ka)
        _ = a.setMembers([member(1, 100, ka), member(2, 200, kb), member(3, 300, kc)], now: t0)
        _ = try XCTUnwrap(a.leaderStep())
        XCTAssertTrue(a.rekey(userID: 3))
        let d = try XCTUnwrap(a.leaderStep())
        XCTAssertTrue(d.fresh)
        XCTAssertEqual(d.shares.map(\.userID), [2])
        XCTAssertFalse(a.rekey(userID: 3), "already handled: a late rekey for them is ignored")
        XCTAssertNil(a.leaderStep())
    }

    func testJoinAndLeaveInOneBatchIsFresh() throws {
        var a = engine(1, ka)
        _ = a.setMembers([member(1, 100, ka), member(2, 200, kb)], now: t0)
        _ = try XCTUnwrap(a.leaderStep())
        _ = a.setMembers([member(1, 100, ka), member(3, 300, kc)], now: t0)
        let d = try XCTUnwrap(a.leaderStep())
        XCTAssertTrue(d.fresh)
        XCTAssertEqual(d.shares.map(\.userID), [3])
    }

    func testHandoverNewLeaderContinuesFromMaxEpochWithFreshKey() throws {
        var a = engine(1, ka)
        var b = engine(2, kb)
        var c = engine(3, kc)
        let all = [member(1, 100, ka), member(2, 200, kb), member(3, 300, kc)]
        _ = a.setMembers(all, now: t0)
        _ = b.setMembers(all, now: t0)
        _ = c.setMembers(all, now: t0)
        let d1 = try XCTUnwrap(a.leaderStep())
        XCTAssertEqual(b.receive(try incoming(d1, from: 1, ka, to: 2), now: t0), .accepted(d1.epoch))
        XCTAssertEqual(c.receive(try incoming(d1, from: 1, ka, to: 3), now: t0), .accepted(d1.epoch))

        // A leaves: B is the leader now.
        let rest = [member(2, 200, kb), member(3, 300, kc)]
        _ = b.setMembers(rest, now: t0)
        _ = c.setMembers(rest, now: t0)
        XCTAssertNil(c.leaderStep())
        let d2 = try XCTUnwrap(b.leaderStep())
        XCTAssertEqual(d2.epoch.epoch, d1.epoch.epoch + 1)
        XCTAssertTrue(d2.fresh)
        XCTAssertNotEqual(d2.epoch.key, d1.epoch.key)
        XCTAssertEqual(d2.shares.map(\.userID), [3])
        XCTAssertEqual(c.receive(try incoming(d2, from: 2, kb, to: 3), now: t0), .accepted(d2.epoch))
        XCTAssertEqual(c.current?.key, b.current?.key)
    }

    func testNewLeaderShareWithTheSameEpochNumberIsAccepted() throws {
        // C briefly saw B as the leader and took B's epoch 1; then A (the real leader) shows up
        // with its own epoch 1. Epochs are compared per sender, so A's share still counts.
        var a = engine(1, ka)
        var b = engine(2, kb)
        var c = engine(3, kc)
        _ = b.setMembers([member(2, 200, kb), member(3, 300, kc)], now: t0)
        _ = c.setMembers([member(2, 200, kb), member(3, 300, kc)], now: t0)
        let fromB = try XCTUnwrap(b.leaderStep())
        XCTAssertEqual(c.receive(try incoming(fromB, from: 2, kb, to: 3), now: t0), .accepted(fromB.epoch))

        let all = [member(1, 100, ka), member(2, 200, kb), member(3, 300, kc)]
        _ = a.setMembers(all, now: t0)
        _ = c.setMembers(all, now: t0)
        let fromA = try XCTUnwrap(a.leaderStep())
        XCTAssertEqual(fromA.epoch.epoch, 1)
        XCTAssertEqual(c.receive(try incoming(fromA, from: 1, ka, to: 3), now: t0), .accepted(fromA.epoch))
        XCTAssertEqual(c.current?.key, a.current?.key)
    }

    func testShareFromNonLeaderIsNeverAccepted() throws {
        var a = engine(1, ka)
        var b = engine(2, kb)
        var c = engine(3, kc)
        let all = [member(1, 100, ka), member(2, 200, kb), member(3, 300, kc)]
        _ = b.setMembers(all, now: t0)
        _ = c.setMembers(all, now: t0)
        // B pretends to be the leader (it is not: A joined first).
        _ = b.setMembers([member(2, 200, kb), member(3, 300, kc)], now: t0)
        let forged = try XCTUnwrap(b.leaderStep())
        let share = try incoming(forged, from: 2, kb, to: 3)
        XCTAssertEqual(c.receive(share, now: t0), .buffered)
        XCTAssertNil(c.current)
        XCTAssertNil(c.setMembers(all, now: t0.addingTimeInterval(1)), "rechecked: still not the leader")
        c.expirePending(now: t0.addingTimeInterval(4))
        XCTAssertFalse(c.hasPending)
        XCTAssertNil(c.current)

        // The leader's key but the wrong sender key in the update (a server swap): not accepted.
        _ = a.setMembers(all, now: t0)
        let real = try XCTUnwrap(a.leaderStep())
        var swapped = try incoming(real, from: 1, ka, to: 3)
        swapped.senderPubkey = kb.publicKey.rawRepresentation
        XCTAssertNotEqual(c.receive(swapped, now: t0), .accepted(real.epoch))
        XCTAssertNil(c.current)
    }

    func testShareForAnotherKeyOrTamperedIsRejected() throws {
        var a = engine(1, ka)
        var c = engine(3, kc)
        let all = [member(1, 100, ka), member(3, 300, kc)]
        _ = a.setMembers(all, now: t0)
        _ = c.setMembers(all, now: t0)
        let d = try XCTUnwrap(a.leaderStep())
        var wrongRecipient = try incoming(d, from: 1, ka, to: 3)
        wrongRecipient.recipientPubkey = kb.publicKey.rawRepresentation
        XCTAssertEqual(c.receive(wrongRecipient, now: t0), .rejected)
        var tampered = try incoming(d, from: 1, ka, to: 3)
        tampered.blob[20] ^= 0x01
        XCTAssertEqual(c.receive(tampered, now: t0), .rejected)
        var otherEpoch = try incoming(d, from: 1, ka, to: 3)
        otherEpoch.epoch += 1
        XCTAssertEqual(c.receive(otherEpoch, now: t0), .rejected)
        XCTAssertNil(c.current)
        XCTAssertEqual(c.receive(try incoming(d, from: 1, ka, to: 3), now: t0), .accepted(d.epoch))
    }

    func testEarlyShareWaitsForTheVoiceState() throws {
        var a = engine(1, ka)
        var b = engine(2, kb)
        let both = [member(1, 100, ka), member(2, 200, kb)]
        _ = a.setMembers(both, now: t0)
        _ = b.setMembers([member(2, 200, kb)], now: t0)
        let d = try XCTUnwrap(a.leaderStep())
        XCTAssertEqual(b.receive(try incoming(d, from: 1, ka, to: 2), now: t0), .buffered)
        XCTAssertEqual(b.setMembers(both, now: t0.addingTimeInterval(1)), d.epoch)
        XCTAssertEqual(b.current?.key, d.epoch.key)
    }

    func testEarlyShareExpiresAfterThreeSeconds() throws {
        var a = engine(1, ka)
        var b = engine(2, kb)
        let both = [member(1, 100, ka), member(2, 200, kb)]
        _ = a.setMembers(both, now: t0)
        _ = b.setMembers([member(2, 200, kb)], now: t0)
        let d = try XCTUnwrap(a.leaderStep())
        XCTAssertEqual(b.receive(try incoming(d, from: 1, ka, to: 2), now: t0), .buffered)
        XCTAssertNil(b.setMembers(both, now: t0.addingTimeInterval(3.5)))
        XCTAssertNil(b.current)
    }

    func testDataMessagesRoundTripAndKeepRecentEpochs() throws {
        var a = engine(1, ka)
        var b = engine(2, kb)
        let both = [member(1, 100, ka), member(2, 200, kb)]
        _ = a.setMembers(both, now: t0)
        _ = b.setMembers(both, now: t0)
        XCTAssertNil(a.sealData(Data("x".utf8)), "nothing is sent before the first key")
        let d = try XCTUnwrap(a.leaderStep())
        _ = b.receive(try incoming(d, from: 1, ka, to: 2), now: t0)
        let packet = try XCTUnwrap(a.sealData(Data("{\"t\":\"sound\"}".utf8)))
        XCTAssertEqual(b.openData(packet, identity: "1"), Data("{\"t\":\"sound\"}".utf8))
        XCTAssertNil(b.openData(packet, identity: "2"), "the identity is bound")
        XCTAssertNil(b.openData(Data("{\"t\":\"sound\"}".utf8), identity: "1"), "plaintext is dropped")
    }
}
