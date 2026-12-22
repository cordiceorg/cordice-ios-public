import XCTest
@testable import CordiceKit

/// The E2EE core (cordice-crypto, linked as Vendor/CordiceE2eeFFI.xcframework) through its Swift bindings: two devices
/// of two people make a personal chat's group, and a message goes from one to the other.
final class E2eeCoreTests: XCTestCase {
    func testPostQuantumSuite() {
        // X-Wing + ML-DSA-44 (draft-ietf-mls-pq-ciphersuites), the same suite the web and Android publish.
        XCTAssertEqual(cipherSuite(), 0x0052)
    }

    func testPersonalChatRoundTrip() throws {
        let conv: Int64 = 42
        let alice = try MlsDevice.create(userId: 1, deviceId: 11)
        let bob = try MlsDevice.create(userId: 2, deviceId: 21)
        let bobPackage = try XCTUnwrap(bob.keyPackages(n: 1).first)

        let commit = try alice.createGroup(
            conversationId: conv,
            claimedKps: [MlsClaimed(device: MlsMember(userId: 2, deviceId: 21), keyPackage: bobPackage)],
            allowedUsers: [1, 2],
            stateJson: personalState(a: 1, b: 2)
        )
        let welcome = try XCTUnwrap(commit.welcome)
        guard case .joined = try bob.join(conversationId: conv, welcome: welcome, allowedUsers: [1, 2]) else {
            return XCTFail("Bob did not join")
        }
        XCTAssertEqual(Set(try bob.members(conversationId: conv)), [MlsMember(userId: 1, deviceId: 11), MlsMember(userId: 2, deviceId: 21)])

        let text = "Привет"
        let kf = frankingKey()
        let commitment = frankingCommitment(kf: kf, conversationId: conv, senderUserId: 1, text: text)
        let sealed = try alice.encrypt(conversationId: conv, body: Data(text.utf8), commitment: commitment)
        let opened = try bob.decrypt(conversationId: conv, ciphertext: sealed.ciphertext, expectedSenderUser: 1)
        XCTAssertEqual(String(decoding: opened.body, as: UTF8.self), text)
        XCTAssertEqual(opened.commitment, commitment)
        XCTAssertTrue(frankingVerify(kf: kf, conversationId: conv, senderUserId: 1, text: text, commitment: opened.commitment))

        // The same safety number on both sides.
        XCTAssertEqual(try alice.safetyNumber(conversationId: conv, a: 1, b: 2), try bob.safetyNumber(conversationId: conv, a: 2, b: 1))

        // Under another author: refused, never shown.
        let again = try alice.encrypt(conversationId: conv, body: Data("x".utf8), commitment: commitment)
        XCTAssertThrowsError(try bob.decrypt(conversationId: conv, ciphertext: again.ciphertext, expectedSenderUser: 3)) { error in
            guard case MlsError.Rejected = error else { return XCTFail("expected a refusal, got \(error)") }
        }

        // The state survives a snapshot.
        let restored = try MlsDevice.restore(snapshot: try bob.snapshot())
        XCTAssertTrue(try restored.hasGroup(conversationId: conv))
    }
}
