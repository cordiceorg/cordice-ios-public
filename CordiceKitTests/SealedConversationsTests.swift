import XCTest
@testable import CordiceKit

final class SealedConversationsTests: XCTestCase {
    private var directory: URL!
    private var saved: SealedConversations!

    override func setUp() {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("sealed-\(UUID().uuidString)", isDirectory: true)
        saved = SealedConversations.shared
    }

    override func tearDown() {
        SealedConversations.shared = saved
        try? FileManager.default.removeItem(at: directory)
    }

    func testMarksAreKeptPerAccountAcrossLaunches() {
        let a = SealedConversations(directory: directory)
        a.use(account: 5)
        XCTAssertFalse(a.contains(42))
        a.seal(42)
        a.seal(0)
        XCTAssertTrue(a.contains(42))
        XCTAssertFalse(a.contains(0))

        let b = SealedConversations(directory: directory)
        b.use(account: 5)
        XCTAssertTrue(b.contains(42))
        b.use(account: 6)
        XCTAssertFalse(b.contains(42))
    }

    func testMarksBeforeSignInJoinTheAccount() {
        let a = SealedConversations(directory: directory)
        a.seal(7)
        a.use(account: 5)
        XCTAssertTrue(a.contains(7))
        let b = SealedConversations(directory: directory)
        b.use(account: 5)
        XCTAssertTrue(b.contains(7))
    }

    func testUnreadableFileClosesEveryChat() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: directory.appendingPathComponent("5.json"))
        let a = SealedConversations(directory: directory)
        a.use(account: 5)
        XCTAssertTrue(a.contains(1))
        XCTAssertTrue(a.contains(99))
        // A new mark does not overwrite the broken file with a short list.
        a.seal(3)
        XCTAssertEqual(try Data(contentsOf: directory.appendingPathComponent("5.json")), Data("not json".utf8))
    }

    func testSignOutErasesTheAccountsMarks() {
        let a = SealedConversations(directory: directory)
        a.use(account: 5)
        a.seal(42)
        a.erase()
        XCTAssertFalse(a.contains(42))
        let b = SealedConversations(directory: directory)
        b.use(account: 5)
        XCTAssertFalse(b.contains(42))
    }

    func testContentCallsNameTheirChat() {
        var send = Cordice_V1_SendMessageRequest()
        send.conversationID = 7
        XCTAssertEqual(SealedConversations.target(of: send), 7)

        var edit = Cordice_V1_EditMessageRequest()
        edit.conversationID = 8
        XCTAssertEqual(SealedConversations.target(of: edit), 8)

        var react = Cordice_V1_ReactRequest()
        react.conversationID = 9
        XCTAssertEqual(SealedConversations.target(of: react), 9)

        var forward = Cordice_V1_ForwardMessagesRequest()
        forward.fromConversationID = 1
        forward.toConversationID = 10
        XCTAssertEqual(SealedConversations.target(of: forward), 10)

        var upload = Cordice_V1_InitUploadRequest()
        upload.conversationID = 11
        XCTAssertEqual(SealedConversations.target(of: upload), 11)

        var history = Cordice_V1_GetHistoryRequest()
        history.conversationID = 12
        XCTAssertNil(SealedConversations.target(of: history))
    }

    /// Seen encrypted, then the app restarts and the server says e2ee=false: nothing is sent.
    func testRestartWithServerSayingPlainSendsNothing() async {
        let first = SealedConversations(directory: directory)
        first.use(account: 5)
        first.seal(42)

        // Restart: a new set from the same files, the client signs in as the same account.
        SealedConversations.shared = SealedConversations(directory: directory)
        let transport = RecordingTransport()
        let client = RpcClient(
            options: RpcOptions(
                url: URL(string: "wss://example.invalid/rpc")!,
                client: ClientInfo(appVersion: "test", deviceModel: "XCTest", systemVersion: "17.0")
            ),
            credentials: Credentials(accessToken: "access", refreshToken: "refresh", userID: 5),
            transport: { _ in transport }
        )

        var c = Cordice_V1_Conversation()
        c.id = 42
        c.kind = .group
        c.title = "Группа"
        c.e2Ee = false
        XCTAssertEqual(ChatSummary(c)?.e2ee, true)

        do {
            _ = try await client.send(conversationID: 42, body: "hello", nonce: "n")
            XCTFail("sent into a sealed chat")
        } catch let e as RpcError {
            XCTAssertEqual(e.type, RpcError.ClientType.sealed)
        } catch {
            XCTFail("unexpected \(error)")
        }
        XCTAssertFalse(transport.methods.contains("messages.send"))
        await client.close()
    }
}

/// Records the methods that would go out; never opens, so nothing is answered.
private final class RecordingTransport: RpcTransport, @unchecked Sendable {
    let events: AsyncStream<TransportEvent>
    private let sink: AsyncStream<TransportEvent>.Continuation
    private let lock = NSLock()
    private var _methods: [String] = []
    var methods: [String] { lock.withLock { _methods } }

    init() {
        (events, sink) = AsyncStream.makeStream(of: TransportEvent.self)
    }

    func start() {}

    func send(_ data: Data) {
        guard let frame = try? FrameCodec.decode(data) else { return }
        for item in FrameCodec.items(frame) {
            if case .request(let r)? = item.kind { lock.withLock { _methods.append(r.method) } }
        }
    }

    func close(code: Int) {
        sink.yield(.closed(code: code))
        sink.finish()
    }
}
