import XCTest
@testable import CordiceKit

/// An in-memory server: answers the handshake and a few methods, records what came in.
private final class FakeServer: @unchecked Sendable {
    private let lock = NSLock()
    private var _methods: [String] = []
    private var _layers: [UInt32] = []
    private var _acks: [UInt64] = []
    private var transport: FakeTransport?
    /// Layers above this are refused with LAYER_INVALID (like an older server).
    var maxLayer: UInt32 = 99

    private var _refreshes = 0
    var methods: [String] { lock.withLock { _methods } }
    var refreshes: Int { lock.withLock { _refreshes } }
    var layers: [UInt32] { lock.withLock { _layers } }
    var acks: [UInt64] { lock.withLock { _acks } }

    func makeTransport() -> RpcTransport {
        let t = FakeTransport(server: self)
        lock.withLock { transport = t }
        return t
    }

    func push(_ frame: Cordice_V1_RpcFrame) {
        lock.withLock { transport }?.deliver(frame)
    }

    fileprivate func handle(_ frame: Cordice_V1_RpcFrame, via t: FakeTransport) {
        for item in FrameCodec.items(frame) {
            switch item.kind {
            case .request(let r)?:
                lock.withLock { _methods.append(r.method) }
                t.deliver(response(to: r))
            case .ack(let a)?:
                lock.withLock { _acks.append(contentsOf: a.ids) }
            default:
                break
            }
        }
    }

    private func response(to r: Cordice_V1_RpcRequest) -> Cordice_V1_RpcFrame {
        var response = Cordice_V1_RpcResponse()
        response.id = r.id
        switch r.method {
        case "rpc.initConnection":
            let req = (try? Cordice_V1_InitConnectionRequest(serializedBytes: r.payload)) ?? .init()
            lock.withLock { _layers.append(req.layer) }
            if req.layer > maxLayer {
                var e = Cordice_V1_RpcError()
                e.code = 400
                e.type = "LAYER_INVALID"
                e.message = "Слой \(req.layer) не поддерживается: сервер принимает слои 1–\(maxLayer). Обновите приложение"
                response.error = e
            } else {
                var cfg = Cordice_V1_ConnectionConfig()
                cfg.layer = req.layer
                cfg.pingIntervalMs = 30_000
                response.result = (try? cfg.serializedBytes()) ?? Data()
            }
        case "auth.importAuthorization":
            var ok = Cordice_V1_AuthorizedConnection()
            ok.user = Self.user
            ok.pts = 100
            response.result = (try? ok.serializedBytes()) ?? Data()
        case "auth.refresh":
            // A new access token each time, valid for an hour (`access_expires_at_ms`).
            let n = lock.withLock { _refreshes += 1; return _refreshes }
            var ok = Cordice_V1_AuthorizationSuccess()
            ok.accessToken = "access-\(n)"
            ok.accessExpiresAtMs = Int64(Date().timeIntervalSince1970 * 1000) + 3_600_000
            ok.refreshToken = "refresh-\(n)"
            ok.user = Self.user
            var auth = Cordice_V1_Authorization()
            auth.success = ok
            response.result = (try? auth.serializedBytes()) ?? Data()
        case "users.getUser":
            response.result = (try? Self.user.serializedBytes()) ?? Data()
        default:
            var e = Cordice_V1_RpcError()
            e.code = 404
            e.type = "NOT_FOUND"
            e.message = "Нет такого метода"
            response.error = e
        }
        var frame = Cordice_V1_RpcFrame()
        frame.response = response
        return frame
    }

    static var user: Cordice_V1_User {
        var u = Cordice_V1_User()
        u.id = 5
        u.username = "alina"
        u.displayName = "Алина"
        return u
    }
}

private final class FakeTransport: RpcTransport, @unchecked Sendable {
    let events: AsyncStream<TransportEvent>
    private let sink: AsyncStream<TransportEvent>.Continuation
    private unowned let server: FakeServer

    init(server: FakeServer) {
        self.server = server
        let (stream, continuation) = AsyncStream.makeStream(of: TransportEvent.self)
        events = stream
        sink = continuation
    }

    func start() { sink.yield(.opened) }

    func send(_ data: Data) {
        guard let frame = try? FrameCodec.decode(data) else { return }
        server.handle(frame, via: self)
    }

    func close(code: Int) {
        sink.yield(.closed(code: code))
        sink.finish()
    }

    func deliver(_ frame: Cordice_V1_RpcFrame) {
        if let data = try? FrameCodec.encode(frame, threshold: 0) { sink.yield(.message(data)) }
    }
}

final class RpcClientTests: XCTestCase {
    private func makeClient(_ server: FakeServer, signedIn: Bool = true) -> RpcClient {
        let options = RpcOptions(
            url: URL(string: "wss://example.invalid/rpc")!,
            client: ClientInfo(appVersion: "test", deviceModel: "XCTest", systemVersion: "17.0")
        )
        let credentials = signedIn ? Credentials(accessToken: "access", refreshToken: "refresh", userID: 5) : nil
        return RpcClient(options: options, credentials: credentials, transport: { _ in server.makeTransport() })
    }

    func testHandshakeThenCall() async throws {
        let server = FakeServer()
        let client = makeClient(server)
        let user = try await client.getUser(5)
        XCTAssertEqual(user.displayName, "Алина")
        XCTAssertEqual(server.methods, ["rpc.initConnection", "auth.importAuthorization", "users.getUser"])
        let state = await client.state
        XCTAssertEqual(state, .ready)
        await client.close()
    }

    func testSignedOutSkipsImportAuthorization() async throws {
        let server = FakeServer()
        let client = makeClient(server, signedIn: false)
        _ = try await client.getUser(5)
        XCTAssertEqual(server.methods, ["rpc.initConnection", "users.getUser"])
        await client.close()
    }

    func testOlderServerGetsItsMaxLayer() async throws {
        let server = FakeServer()
        server.maxLayer = 4
        let client = makeClient(server)
        _ = try await client.getUser(5)
        XCTAssertEqual(server.layers, [SchemaLayer.client, 4])
        await client.close()
    }

    func testServerErrorsSurface() async throws {
        let server = FakeServer()
        let client = makeClient(server)
        do {
            _ = try await client.getServers()
            XCTFail("expected an error")
        } catch let e as RpcError {
            XCTAssertEqual(e.type, "NOT_FOUND")
            XCTAssertEqual(e.message, "Нет такого метода")
        }
        await client.close()
    }

    func testUpdatesAreAckedAndDelivered() async throws {
        let server = FakeServer()
        let client = makeClient(server)
        _ = try await client.getUser(5)

        var message = Cordice_V1_MessageRegular()
        message.id = 900
        message.conversationID = 42
        message.body = "привет"
        var wrapped = Cordice_V1_Message()
        wrapped.regular = message
        var newMessage = Cordice_V1_UpdateNewMessage()
        newMessage.message = wrapped
        var update = Cordice_V1_Update()
        update.newMessage = newMessage
        var frame = Cordice_V1_UpdateFrame()
        frame.seq = 1
        frame.pts = 101
        frame.ptsCount = 1
        frame.update = update
        var outer = Cordice_V1_RpcFrame()
        outer.update = frame

        let received = Task { () -> (Cordice_V1_Update, UpdateMeta)? in
            for await event in client.events {
                if case .update(let u, let meta) = event { return (u, meta) }
            }
            return nil
        }
        server.push(outer)
        let timeout = Task {
            try await Task.sleep(nanoseconds: 3_000_000_000)
            received.cancel()
        }
        let result = await received.value
        timeout.cancel()
        let (u, meta) = try XCTUnwrap(result)
        XCTAssertEqual(u.newMessage.message.regular.body, "привет")
        XCTAssertEqual(meta.pts, 101)
        XCTAssertFalse(meta.fromDifference)

        // The ack goes out with the next flush.
        for _ in 0..<50 where server.acks.isEmpty {
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        XCTAssertEqual(server.acks, [1])
        await client.close()
    }

    // MARK: REST tokens

    /// Live socket, a token of unknown age (from the keychain): two REST calls at once, one auth.refresh.
    func testTwoCallsOnStaleTokenShareOneRefresh() async throws {
        let server = FakeServer()
        let client = makeClient(server)
        _ = try await client.getUser(5)
        async let a = client.freshAccessToken()
        async let b = client.freshAccessToken()
        let (ta, tb) = try await (a, b)
        XCTAssertEqual(ta, "access-1")
        XCTAssertEqual(tb, "access-1")
        XCTAssertEqual(server.refreshes, 1)
        // Fresh now: no second refresh.
        _ = try await client.freshAccessToken()
        XCTAssertEqual(server.refreshes, 1)
        await client.close()
    }

    /// The term comes from the server: an hour from now is fresh, 56 minutes on it is not.
    func testTermFromServerResponse() async throws {
        let server = FakeServer()
        let client = makeClient(server)
        _ = try await client.freshAccessToken()
        let now = Date()
        let freshNow = await client.tokenIsStale(now: now)
        let staleLater = await client.tokenIsStale(now: now.addingTimeInterval(56 * 60))
        XCTAssertFalse(freshNow)
        XCTAssertTrue(staleLater)
        await client.close()
    }

    /// Two calls rejected with 401 together: one refresh, both repeated once with the new token.
    func testUnauthorizedRefreshesOnceAndRepeats() async throws {
        let server = FakeServer()
        let client = makeClient(server)
        _ = try await client.freshAccessToken()
        let seen = TokenLog()
        let call: @Sendable (String) async throws -> String = { token in
            seen.add(token)
            if token == "access-1" { throw UploadError.http(401) }
            return token
        }
        async let a = client.withAccessToken(call)
        async let b = client.withAccessToken(call)
        let (ra, rb) = try await (a, b)
        XCTAssertEqual(ra, "access-2")
        XCTAssertEqual(rb, "access-2")
        XCTAssertEqual(server.refreshes, 2)
        XCTAssertEqual(seen.tokens.sorted(), ["access-1", "access-1", "access-2", "access-2"])
        await client.close()
    }

    /// A second 401 is final: no loop of refreshes.
    func testSecondUnauthorizedIsFinal() async throws {
        let server = FakeServer()
        let client = makeClient(server)
        _ = try await client.freshAccessToken()
        let seen = TokenLog()
        do {
            _ = try await client.withAccessToken { token -> Int in
                seen.add(token)
                throw UploadError.http(401)
            }
            XCTFail("expected 401")
        } catch UploadError.http(let code) {
            XCTAssertEqual(code, 401)
        }
        XCTAssertEqual(seen.tokens, ["access-1", "access-2"])
        XCTAssertEqual(server.refreshes, 2)
        await client.close()
    }
}

private final class TokenLog: @unchecked Sendable {
    private let lock = NSLock()
    private var _tokens: [String] = []
    var tokens: [String] { lock.withLock { _tokens } }
    func add(_ t: String) { lock.withLock { _tokens.append(t) } }
}
