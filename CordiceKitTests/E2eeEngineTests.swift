import XCTest
@testable import CordiceKit

/// The engine (`E2ee`, a port of Android's `E2ee.kt`) end to end on a server in memory: key packages, Welcome,
/// messages both ways, an edit, a refused author, a second device that has to be confirmed.
final class E2eeEngineTests: XCTestCase {
    func testPersonalChatBothWays() async throws {
        let server = FakeServer()
        server.addDm(id: 7, a: 1, b: 2)
        let alice = E2ee(api: server.client(user: 1, device: 11), vault: MemoryVault(), userID: 1, deviceID: 11)
        let bob = E2ee(api: server.client(user: 2, device: 21), vault: MemoryVault(), userID: 2, deviceID: 21)
        try await alice.start()
        try await bob.start()
        XCTAssertFalse(alice.needsLink)

        // Alice writes first: her device makes the chat's group and sends Bob the Welcome.
        let sealed = try await alice.encrypt(conversationID: 7, text: "Привет, Боб", replyTo: nil)
        let msg1 = server.post(conv: 7, author: 1, sealed)
        alice.keepMine(conversationID: 7, message: msg1.id, payload: sealed.payload, atMs: msg1.at, ciphertext: sealed.ciphertext)
        let opened = await bob.open(conversationID: 7, message: msg1.id, author: 1, ciphertext: sealed.ciphertext, commitment: sealed.commitment, tag: nil, atMs: msg1.at)
        XCTAssertEqual(opened?.text, "Привет, Боб")
        XCTAssertEqual(opened?.unreadable, false)
        XCTAssertEqual(alice.plainOf(7, msg1.id)?.text, "Привет, Боб")

        // Bob answers in the same group.
        let reply = try await bob.encrypt(conversationID: 7, text: "Привет!", replyTo: msg1.id)
        let msg2 = server.post(conv: 7, author: 2, reply)
        let back = await alice.open(conversationID: 7, message: msg2.id, author: 2, ciphertext: reply.ciphertext, commitment: reply.commitment, tag: nil, atMs: msg2.at)
        XCTAssertEqual(back?.text, "Привет!")
        XCTAssertEqual(back?.replyTo, msg1.id)

        // An edit replaces the text of that very message.
        let edit = try await alice.encryptEdit(conversationID: 7, message: msg1.id, before: alice.plainOf(7, msg1.id), text: "Привет, Боб!")
        let edited = await bob.open(conversationID: 7, message: msg1.id, author: 1, ciphertext: edit.ciphertext, commitment: edit.commitment, tag: nil, atMs: msg1.at, edited: true)
        XCTAssertEqual(edited?.text, "Привет, Боб!")

        // A message under another author is refused and never shown.
        let forged = try await alice.encrypt(conversationID: 7, text: "это не Боб", replyTo: nil)
        let msg3 = server.post(conv: 7, author: 1, forged)
        let refused = await bob.open(conversationID: 7, message: msg3.id, author: 2, ciphertext: forged.ciphertext, commitment: forged.commitment, tag: nil, atMs: msg3.at)
        XCTAssertEqual(refused?.unreadable, true)
        XCTAssertNotEqual(refused?.text, "это не Боб")

        // Both sides see the same safety number; local search finds the opened text.
        XCTAssertNotNil(alice.safetyNumber(conversationID: 7, peer: 2))
        XCTAssertEqual(alice.safetyNumber(conversationID: 7, peer: 2), bob.safetyNumber(conversationID: 7, peer: 1))
        XCTAssertEqual(bob.search(conversationID: 7, query: "бо").count, 1)
    }

    func testNewDeviceWaitsForConfirmation() async throws {
        let server = FakeServer()
        server.addDm(id: 7, a: 1, b: 2)
        let phone = E2ee(api: server.client(user: 1, device: 11), vault: MemoryVault(), userID: 1, deviceID: 11)
        try await phone.start()
        // A second device of the same account: the account has a device in encrypted chats, so it waits.
        let tablet = E2ee(api: server.client(user: 1, device: 12), vault: MemoryVault(), userID: 1, deviceID: 12)
        try await tablet.start()
        XCTAssertTrue(tablet.needsLink)
        do {
            _ = try await tablet.encrypt(conversationID: 7, text: "x", replyTo: nil)
            XCTFail("an unconfirmed device must not encrypt")
        } catch is E2eeNeedsLink {}

        // The phone scans the tablet's code and says «Это я».
        let qr = try await tablet.requestLink()
        let text = E2eeLinkCode.text(qr)
        XCTAssertEqual(E2eeLinkCode.parse(text), qr)
        XCTAssertEqual(E2eeLinkCode.device(qr).deviceID, 12)
        let linked = try await phone.grantLink(qr)
        XCTAssertEqual(linked.deviceId, 12)
        let ok = try await tablet.checkLink()
        XCTAssertTrue(ok)
        XCTAssertFalse(tablet.needsLink)
    }

    func testFileRoundTrip() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let plain = dir.appendingPathComponent("plain")
        let bytes = Data((0..<(E2eeFiles.chunk * 2 + 123)).map { UInt8($0 % 251) })
        try bytes.write(to: plain)
        let sealedURL = dir.appendingPathComponent("sealed")
        let s = try E2eeFiles.seal(plain, to: sealedURL)
        let size = try XCTUnwrap(FileManager.default.attributesOfItem(atPath: sealedURL.path)[.size] as? NSNumber).int64Value
        XCTAssertEqual(size, E2eeFiles.cipherSize(Int64(bytes.count)))
        let f = E2eeFile(id: 1, kind: "file", key: s.key.base64EncodedString(), digest: s.digest.base64EncodedString(), mime: "application/octet-stream", size: Int64(bytes.count))
        let out = dir.appendingPathComponent("out")
        try E2eeFiles.open(sealedURL, file: f, to: out)
        XCTAssertEqual(try Data(contentsOf: out), bytes)

        // A changed byte: the digest no longer matches, nothing is left behind.
        var damaged = try Data(contentsOf: sealedURL)
        damaged[10] ^= 1
        try damaged.write(to: sealedURL)
        XCTAssertThrowsError(try E2eeFiles.open(sealedURL, file: f, to: out))
        XCTAssertFalse(FileManager.default.fileExists(atPath: out.path))
    }

    func testPayloadWire() throws {
        let p = E2eePayload(text: "hi", kf: "a2Y=", replyTo: 5, forward: E2eeForward(name: "Алина", user: 3, atMs: 10), contact: E2eeContact(user: 9, name: "Боб", username: "bob"))
        let back = try XCTUnwrap(E2eePayload.parse(p.wire()))
        XCTAssertEqual(back.text, "hi")
        XCTAssertEqual(back.replyTo, 5)
        XCTAssertEqual(back.forward, E2eeForward(name: "Алина", user: 3, atMs: 10))
        XCTAssertEqual(back.contact?.username, "bob")
        XCTAssertNil(E2eePayload.parse(#"{"v":1,"t":"x","f":[{"id":"1"}]}"#), "a malformed attachment refuses the message")
        XCTAssertEqual(E2eeReactionSet.parse(E2eeReactionSet.wire(message: 4, emoji: ["👍", "🔥"]), message: 4), ["👍", "🔥"])
        XCTAssertNil(E2eeReactionSet.parse(E2eeReactionSet.wire(message: 4, emoji: ["👍"]), message: 5))
    }
}

// MARK: - A server and a vault in memory

private final class FakeServer: @unchecked Sendable {
    struct Posted { let id: Int64; let at: Int64 }
    private let lock = NSLock()
    private var conversations: [Int64: Cordice_V1_Conversation] = [:]
    private var packages: [Int64: [Int64: [Data]]] = [:] // user → device → packages
    private var lastResort: [Int64: [Int64: Data]] = [:]
    private var queues: [Int64: [Cordice_V1_MlsMessage]] = [:] // device → queue
    private var seq: Int64 = 0

    func addDm(id: Int64, a: Int64, b: Int64) {
        var c = Cordice_V1_Conversation()
        c.id = id
        c.kind = .dm
        c.e2ee = true
        var ma = Cordice_V1_ConversationMember()
        ma.user.id = a
        var mb = Cordice_V1_ConversationMember()
        mb.user.id = b
        c.members = [ma, mb]
        locked { conversations[id] = c }
    }

    func post(conv: Int64, author: Int64, _ s: E2ee.Sealed) -> Posted {
        locked {
            seq += 1
            conversations[conv]?.lastMessageID = seq
            return Posted(id: seq, at: 1_700_000_000_000 + seq)
        }
    }

    func client(user: Int64, device: Int64) -> Client { Client(server: self, user: user, device: device) }

    fileprivate func locked<T>(_ f: () throws -> T) rethrows -> T {
        lock.lock()
        defer { lock.unlock() }
        return try f()
    }

    struct Client: E2eeServer {
        let server: FakeServer
        let user: Int64
        let device: Int64

        func e2eeConversation(_ id: Int64) async throws -> Cordice_V1_Conversation {
            try server.locked {
                guard let c = server.conversations[id] else { throw RpcError(code: 404, type: "NOT_FOUND", message: "", method: "conversations.get") }
                return c
            }
        }

        func e2eeKeyPackageCount() async throws -> Int64 {
            server.locked { Int64(server.packages[user]?[device]?.count ?? 0) }
        }

        func e2eeUploadKeyPackages(suite: Int32, packages: [Data], lastResort: Data?) async throws {
            server.locked {
                if let lastResort {
                    server.packages[user, default: [:]][device] = []
                    server.lastResort[user, default: [:]][device] = lastResort
                }
                server.packages[user, default: [:]][device, default: []] += packages
            }
        }

        func e2eeClaimKeyPackages(userID: Int64, deviceIDs: [Int64]) async throws -> [Cordice_V1_ClaimedKeyPackage] {
            server.locked {
                let devices = Set((server.packages[userID] ?? [:]).keys).union((server.lastResort[userID] ?? [:]).keys)
                return devices.sorted().filter { deviceIDs.isEmpty || deviceIDs.contains($0) }.compactMap { d -> Cordice_V1_ClaimedKeyPackage? in
                    var k = Cordice_V1_ClaimedKeyPackage()
                    k.deviceID = d
                    if var list = server.packages[userID]?[d], !list.isEmpty {
                        k.data = list.removeFirst()
                        server.packages[userID]?[d] = list
                    } else if let lr = server.lastResort[userID]?[d] {
                        k.data = lr
                        k.lastResort = true
                    } else {
                        return nil
                    }
                    return k
                }
            }
        }

        func e2eeDevices(userID: Int64) async throws -> [Int64] {
            server.locked { Set((server.packages[userID] ?? [:]).keys).union((server.lastResort[userID] ?? [:]).keys).sorted() }
        }

        func e2eeSendMls(conversationID: Int64, kind: Cordice_V1_MlsKind, epoch: Int64?, toDevices: [Int64], payload: Data) async throws {
            server.locked {
                for d in toDevices {
                    server.seq += 1
                    var m = Cordice_V1_MlsMessage()
                    m.id = server.seq
                    if conversationID != 0 { m.conversationID = conversationID }
                    m.senderUserID = user
                    m.senderDeviceID = device
                    m.kind = kind
                    if let epoch { m.epoch = epoch }
                    m.payload = payload
                    server.queues[d, default: []].append(m)
                }
            }
        }

        func e2eeFetchMls(limit: UInt32) async throws -> [Cordice_V1_MlsMessage] {
            server.locked { Array((server.queues[device] ?? []).prefix(Int(limit))) }
        }

        func e2eeAckMls(upTo: Int64) async throws {
            server.locked { server.queues[device]?.removeAll { $0.id <= upTo } }
        }

        func e2eeOnline() async -> Bool { true }
    }
}

private final class MemoryVault: E2eeVault, @unchecked Sendable {
    private let lock = NSLock()
    private var state: Data?
    private var plain: [String: String] = [:]
    private var extra: [String: String] = [:]
    private var renewed: [Int64: Int64] = [:]
    private var old: [Int64: Data] = [:]
    private var changed: [Int64: [Int64]] = [:]

    private func locked<T>(_ f: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return f() }

    func loadState() -> Data? { locked { state } }
    func saveState(_ snapshot: Data) { locked { state = snapshot } }
    func loadPlain(conversationID: Int64, messageID: Int64) -> String? { locked { plain["\(conversationID):\(messageID)"] } }
    func savePlain(conversationID: Int64, messageID: Int64, json: String) { locked { plain["\(conversationID):\(messageID)"] = json } }
    func allPlain(conversationID: Int64?) -> [(Int64, Int64, String)] {
        locked {
            plain.compactMap { k, v -> (Int64, Int64, String)? in
                let p = k.split(separator: ":").compactMap { Int64($0) }
                guard p.count == 2, conversationID == nil || p[0] == conversationID else { return nil }
                return (p[0], p[1], v)
            }
        }
    }
    func loadExtra(conversationID: Int64, key: String) -> String? { locked { extra["\(conversationID):\(key)"].flatMap { $0.isEmpty ? nil : $0 } } }
    func saveExtra(conversationID: Int64, key: String, json: String) { locked { extra["\(conversationID):\(key)"] = json } }
    func renewedAt(conversationID: Int64) -> Int64? { locked { renewed[conversationID] } }
    func setRenewedAt(conversationID: Int64, atMs: Int64) { locked { renewed[conversationID] = atMs } }
    func loadOldState(conversationID: Int64) -> Data? { locked { old[conversationID] } }
    func saveOldState(conversationID: Int64, snapshot: Data, renew: Bool) { locked { old[conversationID] = snapshot } }
    func dropOldStates() {}
    func loadChangedKeys() -> [Int64: [Int64]] { locked { changed } }
    func saveChangedKeys(_ byChat: [Int64: [Int64]]) { locked { changed = byChat } }
    func wipe() { locked { state = nil; plain = [:]; extra = [:] } }
}
