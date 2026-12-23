import Foundation
import SwiftProtobuf

/// Cordice RPC client: one WebSocket, binary Protobuf frames (cordice-server/docs/rpc.md).
/// Mirrors the reference web client (cordice-web/src/api/client.ts):
///
/// - connects with reconnect + exponential backoff with full jitter;
/// - `rpc.initConnection` (layer negotiation, LAYER_INVALID → retry with the server's
///   max layer) and `auth.importAuthorization` on every connection, before queued
///   calls are released; a rejected token is refreshed with `auth.refresh`;
/// - request/response correlation by id, per-call timeouts, cancellation;
/// - calls issued together are sent as one `Container`;
/// - updates are acknowledged and applied in pts order; gaps and reconnects trigger
///   `updates.getDifference` (`channels.getDifference` / `servers.getDifference` for
///   channel and server logs);
/// - FLOOD_WAIT / 503 on idempotent methods are retried after `retry_after_ms`.
public actor RpcClient {
    public nonisolated let events: AsyncStream<RpcEvent>
    private let sink: AsyncStream<RpcEvent>.Continuation
    private let options: RpcOptions
    private let makeTransport: TransportFactory

    public private(set) var state: ConnectionState = .idle
    public private(set) var config: Cordice_V1_ConnectionConfig?
    public private(set) var credentials: Credentials?
    public private(set) var isAuthorized = false

    /// The RPC endpoint (its host also serves REST uploads: avatars, group photos).
    public nonisolated var url: URL { options.url }
    private var layer = SchemaLayer.client

    private var transport: RpcTransport?
    private var socketOpen = false
    private var generation = 0
    private var pingTask: Task<Void, Never>?
    private var reconnectTask: Task<Void, Never>?
    private var attempt = 0
    private var lastReceived: TimeInterval = 0
    private var pingID: UInt64 = 0
    private var stopped = false

    private var lastWireID: UInt64 = 0
    private var nextKey = 0
    private var calls: [Int: PendingCall] = [:]
    private var inflight: [UInt64: Int] = [:]
    private var waiting: [Int] = []
    private var outbox: [Cordice_V1_RpcFrame] = []
    private var acks: [UInt64] = []
    private var flushScheduled = false

    private var trackers: [PtsScope: PtsTracker<TrackedUpdate>] = [:]
    /// When this client got its access token (nil: loaded from the keychain, age unknown).
    private var tokenIssuedAt: Date?
    /// When the server says it stops working (`access_expires_at_ms`), if it said.
    private var tokenExpiresAt: Date?
    /// One `auth.refresh` at a time: two at once would race over the refresh token.
    private var refreshTask: Task<Void, Error>?
    private var syncing: Set<PtsScope> = []
    private var gapTimers: [PtsScope: Task<Void, Never>] = [:]

    public init(options: RpcOptions, credentials: Credentials?, transport: @escaping TransportFactory = { WebSocketTransport(url: $0) }) {
        self.options = options
        self.credentials = credentials
        self.makeTransport = transport
        let (stream, continuation) = AsyncStream.makeStream(of: RpcEvent.self)
        events = stream
        sink = continuation
    }

    // MARK: - Public API

    /// Starts connecting (idempotent). Calls made before are queued.
    public func connect() {
        guard !stopped, transport == nil, reconnectTask == nil else { return }
        open()
    }

    /// The app came to the foreground: skip the backoff wait, or probe a connection
    /// the OS may have killed while suspended.
    public func wake() {
        guard !stopped else { return }
        if transport == nil {
            reconnectTask?.cancel()
            reconnectTask = nil
            attempt = 0
            if credentials != nil || !waiting.isEmpty { open() }
        } else if state == .ready {
            enqueuePing()
        }
    }

    /// Closes for good: pending calls fail, no reconnect.
    public func close() {
        guard !stopped else { return }
        stopped = true
        reconnectTask?.cancel()
        reconnectTask = nil
        pingTask?.cancel()
        gapTimers.values.forEach { $0.cancel() }
        gapTimers = [:]
        let t = transport
        transport = nil
        socketOpen = false
        t?.close(code: 1000)
        for key in Array(calls.keys) {
            let method = calls[key]?.method ?? ""
            settle(key, .failure(RpcError.client(method, RpcError.ClientType.closed, "Клиент закрыт")))
        }
        setState(.closed)
        sink.finish()
    }

    /// Calls `method` and decodes its result.
    public func call<Response: SwiftProtobuf.Message>(
        _ method: RpcMethod,
        _ request: some SwiftProtobuf.Message,
        as _: Response.Type = Response.self,
        timeout: TimeInterval? = nil
    ) async throws -> Response {
        // iOS cannot encrypt yet: nothing goes into an end-to-end encrypted chat as plain text.
        if let target = SealedConversations.target(of: request), SealedConversations.shared.contains(target) {
            throw RpcError.client(method.rawValue, RpcError.ClientType.sealed, "Этот чат защищён сквозным шифрованием. На iPhone писать в него пока нельзя")
        }
        let payload: Data = try request.serializedBytes()
        let data: Data
        do {
            data = try await perform(method.rawValue, payload, retryable: method.isRetryable, internal: false, timeout: timeout)
        } catch let e as RpcError {
            // Layer 21: an «18+» space — the app asks «мне есть 18» or says where to allow it (not on iOS).
            if e.type == "AGE_RESTRICTED" || e.type == "AGE_RESTRICTED_HIDDEN" {
                NotificationCenter.default.post(name: .cordiceAgeGate, object: nil, userInfo: ["type": e.type, "message": e.message])
            }
            throw e
        }
        return try decode(Response.self, data, method: method.rawValue)
    }

    // MARK: - Calls

    private final class PendingCall {
        let key: Int
        let method: String
        let payload: Data
        let retryable: Bool
        /// Handshake calls bypass the "ready" gate and are never replayed.
        let isInternal: Bool
        var attempts = 0
        var wireID: UInt64 = 0
        var continuation: CheckedContinuation<Data, Error>?
        var timer: Task<Void, Never>?

        init(key: Int, method: String, payload: Data, retryable: Bool, isInternal: Bool) {
            self.key = key
            self.method = method
            self.payload = payload
            self.retryable = retryable
            self.isInternal = isInternal
        }
    }

    private func decode<Response: SwiftProtobuf.Message>(_: Response.Type, _ data: Data, method: String) throws -> Response {
        do {
            return try Response(serializedBytes: data)
        } catch {
            throw RpcError.client(method, RpcError.ClientType.badResponse, "Некорректный ответ сервера")
        }
    }

    private func internalCall<Response: SwiftProtobuf.Message>(
        _ method: RpcMethod,
        _ request: some SwiftProtobuf.Message,
        as _: Response.Type = Response.self
    ) async throws -> Response {
        let payload: Data = try request.serializedBytes()
        let data = try await perform(method.rawValue, payload, retryable: false, internal: true, timeout: nil)
        return try decode(Response.self, data, method: method.rawValue)
    }

    private func perform(_ method: String, _ payload: Data, retryable: Bool, internal: Bool, timeout: TimeInterval?) async throws -> Data {
        if stopped { throw RpcError.client(method, RpcError.ClientType.closed, "Клиент закрыт") }
        try Task.checkCancellation()
        nextKey += 1
        let key = nextKey
        let seconds = timeout ?? options.requestTimeout
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Data, Error>) in
                let call = PendingCall(key: key, method: method, payload: payload, retryable: retryable, isInternal: `internal`)
                call.continuation = continuation
                calls[key] = call
                call.timer = Task { [weak self] in
                    do { try await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) } catch { return }
                    await self?.settle(key, .failure(RpcError.client(method, RpcError.ClientType.timeout, "Сервер не ответил вовремя")))
                }
                if `internal` || state == .ready {
                    dispatch(key)
                } else {
                    waiting.append(key)
                    if state == .idle { open() }
                }
            }
        } onCancel: {
            Task { await self.settle(key, .failure(CancellationError())) }
        }
    }

    private func settle(_ key: Int, _ result: Result<Data, Error>) {
        guard let call = calls.removeValue(forKey: key) else { return }
        call.timer?.cancel()
        if call.wireID != 0 { inflight[call.wireID] = nil }
        waiting.removeAll { $0 == key }
        call.continuation?.resume(with: result)
        call.continuation = nil
    }

    /// Assigns a fresh request id (ids strictly increase) and queues the frame.
    private func dispatch(_ key: Int) {
        guard let call = calls[key] else { return }
        if !call.isInternal && (!socketOpen || state != .ready) {
            if !waiting.contains(key) { waiting.append(key) }
            return
        }
        // A handshake call on a dead socket: its timeout fails it.
        guard socketOpen else { return }
        lastWireID += 1
        call.wireID = lastWireID
        call.attempts += 1
        inflight[lastWireID] = key
        var request = Cordice_V1_RpcRequest()
        request.id = lastWireID
        request.method = call.method
        request.payload = call.payload
        var frame = Cordice_V1_RpcFrame()
        frame.request = request
        outbox.append(frame)
        scheduleFlush()
    }

    /// Everything queued in this actor turn goes out together (a Container if > 1).
    private func scheduleFlush() {
        guard !flushScheduled else { return }
        flushScheduled = true
        Task { await self.flush() }
    }

    private func flush() {
        flushScheduled = false
        var frames = outbox
        outbox = []
        if !acks.isEmpty {
            var ack = Cordice_V1_Ack()
            ack.ids = acks
            acks = []
            var frame = Cordice_V1_RpcFrame()
            frame.ack = ack
            frames.append(frame)
        }
        guard let transport, socketOpen, !frames.isEmpty else { return }
        let threshold = Int(config?.compressionThresholdBytes ?? 0)
        for frame in FrameCodec.pack(frames) {
            do {
                transport.send(try FrameCodec.encode(frame, threshold: threshold))
            } catch {
                transport.close(code: 4002)
                return
            }
        }
    }

    private func onResponse(_ response: Cordice_V1_RpcResponse) {
        guard let key = inflight.removeValue(forKey: response.id), let call = calls[key] else { return }
        call.wireID = 0
        switch response.outcome {
        case .result(let data)?:
            afterCall(call.method, data)
            settle(key, .success(data))
        case .error(let wire)?:
            let error = RpcError(wire: wire, method: call.method)
            if error.isRetryable, !call.isInternal, call.retryable, call.attempts <= options.maxRetries {
                let wait = Double(error.retryAfterMs ?? 1000) / 1000
                Task { [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
                    await self?.dispatch(key)
                }
                return
            }
            settle(key, .failure(error))
        case nil:
            settle(key, .failure(RpcError.client(call.method, RpcError.ClientType.badResponse, "Пустой ответ сервера")))
        }
    }

    /// Tracks authorization and pts from auth results the app requested.
    private func afterCall(_ method: String, _ data: Data) {
        switch RpcMethod(rawValue: method) {
        case .verify?, .register?, .refresh?, .checkTwoFactor?:
            if let auth = try? Cordice_V1_Authorization(serializedBytes: data), case .success(let success)? = auth.kind {
                applySuccess(success)
            }
        case .requestCode?, .resendCode?:
            // Layer 24: a future auth token signed in without a code.
            if let sent = try? Cordice_V1_SentCode(serializedBytes: data), sent.hasAuthorization,
               case .success(let success)? = sent.authorization.kind {
                applySuccess(success)
            }
        case .checkLoginToken?:
            // Signed in by QR from another device: the status carries the session.
            if let status = try? Cordice_V1_LoginTokenStatus(serializedBytes: data), status.state == "accepted",
               status.hasAuthorization, case .success(let success)? = status.authorization.kind {
                applySuccess(success)
            }
        case .logout?:
            if let out = try? Cordice_V1_LoggedOut(serializedBytes: data), out.hasFutureAuthToken {
                sink.yield(.futureAuthToken(out.futureAuthToken))
            }
            dropSession()
        default:
            break
        }
    }

    // MARK: - Session

    private func applySuccess(_ s: Cordice_V1_AuthorizationSuccess) {
        let refresh = s.hasRefreshToken ? s.refreshToken : credentials?.refreshToken
        let switchedUser = credentials?.userID != s.user.id
        credentials = Credentials(accessToken: s.accessToken, refreshToken: refresh, userID: s.user.id)
        tokenIssuedAt = Date()
        tokenExpiresAt = s.accessExpiresAtMs > 0 ? Date(timeIntervalSince1970: TimeInterval(s.accessExpiresAtMs) / 1000) : nil
        if switchedUser { resetTrackers() }
        sink.yield(.credentials(credentials))
        if s.hasFutureAuthToken { sink.yield(.futureAuthToken(s.futureAuthToken)) }
        onAuthorized(user: s.user, pts: s.pts)
    }

    private func onAuthorized(user: Cordice_V1_User, pts: Int64) {
        isAuthorized = true
        sink.yield(.authorized(user))
        if let tracker = trackers[.account] {
            if tracker.pts < pts { Task { await self.sync(.account) } }
        } else {
            trackers[.account] = PtsTracker(pts: pts)
        }
    }

    /// Logout or a lost session: forget tokens and every pts sequence.
    private func dropSession() {
        isAuthorized = false
        credentials = nil
        resetTrackers()
        sink.yield(.credentials(nil))
    }

    private func resetTrackers() {
        trackers = [:]
        gapTimers.values.forEach { $0.cancel() }
        gapTimers = [:]
    }

    private func authorize() async throws {
        guard let creds = credentials else { return }
        do {
            var request = Cordice_V1_ImportAuthorizationRequest()
            request.accessToken = creds.accessToken
            let result = try await internalCall(.importAuthorization, request, as: Cordice_V1_AuthorizedConnection.self)
            onAuthorized(user: result.user, pts: result.pts)
        } catch let error as RpcError where error.isAuthFailure {
            try await refreshSession()
        }
    }

    /// An access token for REST calls (photos, stickers, passkeys). The socket keeps working long after
    /// the token's term (an hour on the server), so it is refreshed first when it ends within 5 minutes by
    /// the server's `access_expires_at_ms`; without that, when older than 45 minutes or of unknown age.
    public func freshAccessToken() async throws -> String {
        if tokenIsStale(now: Date()) { try await refreshSession() }
        guard let token = credentials?.accessToken, !token.isEmpty else {
            throw RpcError.client(RpcMethod.refresh.rawValue, "AUTH_REQUIRED", "Войдите в аккаунт ещё раз")
        }
        return token
    }

    func tokenIsStale(now: Date) -> Bool {
        if let end = tokenExpiresAt { return now > end.addingTimeInterval(-5 * 60) }
        if let start = tokenIssuedAt { return now.timeIntervalSince(start) > 45 * 60 }
        return true
    }

    /// A REST call with a fresh token. On 401 (the phone slept, the server cut the term) the token is
    /// refreshed once and the call repeated; a second 401 is final. Calls rejected together share one refresh.
    public func withAccessToken<T>(_ call: @Sendable (String) async throws -> T) async throws -> T {
        let token = try await freshAccessToken()
        do {
            return try await call(token)
        } catch UploadError.http(401) {
            // Someone else may have refreshed while this call was on the way: then just use the new token.
            if credentials?.accessToken == token { try await refreshSession() }
            guard let next = credentials?.accessToken, !next.isEmpty, next != token else { throw UploadError.http(401) }
            return try await call(next)
        }
    }

    private func refreshSession() async throws {
        if let running = refreshTask { return try await running.value }
        let task = Task { try await self.performRefresh() }
        refreshTask = task
        defer { refreshTask = nil }
        try await task.value
    }

    private func performRefresh() async throws {
        guard let token = credentials?.refreshToken, !token.isEmpty else {
            loseSession()
            return
        }
        var request = Cordice_V1_RefreshRequest()
        request.refreshToken = token
        do {
            // A successful auth.refresh binds this connection to the session as well.
            let auth = try await internalCall(.refresh, request, as: Cordice_V1_Authorization.self)
            guard case .success(let success)? = auth.kind else {
                loseSession()
                return
            }
            applySuccess(success)
        } catch let e as RpcError where (400..<500).contains(e.code) {
            loseSession()
        }
    }

    private func loseSession() {
        dropSession()
        sink.yield(.authLost)
    }

    // MARK: - Connection

    private func setState(_ next: ConnectionState) {
        guard state != next else { return }
        state = next
        sink.yield(.state(next))
    }

    private func open() {
        guard !stopped, transport == nil else { return }
        setState(attempt == 0 ? .connecting : .reconnecting)
        generation += 1
        let gen = generation
        let t = makeTransport(options.url)
        transport = t
        Task { [weak self] in
            for await event in t.events {
                await self?.onTransport(event, generation: gen)
            }
            await self?.onTransport(.closed(code: 1006), generation: gen)
        }
        t.start()
    }

    private func onTransport(_ event: TransportEvent, generation gen: Int) {
        guard gen == generation, transport != nil else { return }
        switch event {
        case .opened:
            socketOpen = true
            lastReceived = PtsClock.now()
            // Not awaited here: the handshake needs this loop to keep reading responses.
            Task { await self.handshake(generation: gen) }
        case .message(let data):
            lastReceived = PtsClock.now()
            do {
                onFrame(try FrameCodec.decode(data))
            } catch {
                transport?.close(code: 4002)
            }
        case .closed:
            onDisconnect()
        }
    }

    private func handshake(generation gen: Int) async {
        setState(.initializing)
        do {
            let cfg = try await initConnection()
            guard gen == generation else { return }
            config = cfg
            // How profile links look on this server (empty from older servers → the default).
            CordiceLinks.serverTemplate = cfg.profileLink
            startPing(generation: gen)
            let hadPts = trackers[.account] != nil
            try await authorize()
            guard gen == generation else { return }
            attempt = 0
            setState(.ready)
            let queued = waiting
            waiting = []
            for key in queued { dispatch(key) }
            if isAuthorized {
                // Catch up on what was missed while disconnected (a fresh login starts
                // at the server's current pts and has nothing to catch up on).
                for scope in trackers.keys where scope != .account || hadPts {
                    Task { await self.sync(scope) }
                }
            }
        } catch let error as RpcError where error.type == "LAYER_INVALID" {
            sink.yield(.fatal(error))
            close()
        } catch {
            guard gen == generation else { return }
            transport?.close(code: 4000)
        }
    }

    private func initConnection() async throws -> Cordice_V1_ConnectionConfig {
        while true {
            var request = Cordice_V1_InitConnectionRequest()
            request.layer = layer
            request.appName = options.client.appName
            request.appVersion = options.client.appVersion
            request.platform = .ios
            request.deviceModel = options.client.deviceModel
            request.systemVersion = options.client.systemVersion
            request.langCode = options.client.langCode
            do {
                return try await internalCall(.initConnection, request, as: Cordice_V1_ConnectionConfig.self)
            } catch let error as RpcError {
                // An older server: speak its highest layer (repeating initConnection is allowed).
                guard let fallback = SchemaLayer.fallback(after: error, current: layer) else { throw error }
                layer = fallback
            }
        }
    }

    private func onDisconnect() {
        transport = nil
        socketOpen = false
        config = nil
        isAuthorized = false
        pingTask?.cancel()
        pingTask = nil
        gapTimers.values.forEach { $0.cancel() }
        gapTimers = [:]
        // Idempotent calls are replayed after reconnect; others may or may not have run.
        let lost = inflight
        inflight = [:]
        for key in lost.values {
            guard let call = calls[key] else { continue }
            call.wireID = 0
            if call.isInternal || !call.retryable {
                settle(key, .failure(RpcError.client(call.method, RpcError.ClientType.connectionLost, "Соединение потеряно")))
            } else if !waiting.contains(key) {
                waiting.append(key)
            }
        }
        outbox = []
        acks = []
        if stopped {
            setState(.closed)
            return
        }
        // Signed out and nothing to send: stay idle until the next call.
        if credentials == nil && waiting.isEmpty {
            attempt = 0
            setState(.idle)
            return
        }
        scheduleReconnect()
    }

    private func scheduleReconnect() {
        guard !stopped, reconnectTask == nil else { return }
        setState(.reconnecting)
        let cap = min(options.backoffMax, options.backoffBase * pow(2, Double(min(attempt, 16))))
        let delay = Double.random(in: 0...max(cap, 0.001))
        attempt += 1
        reconnectTask = Task { [weak self] in
            do { try await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) } catch { return }
            await self?.reconnectFired()
        }
    }

    private func reconnectFired() {
        reconnectTask = nil
        open()
    }

    private func startPing(generation gen: Int) {
        pingTask?.cancel()
        let interval = max(5, Double(config?.pingIntervalMs ?? 30_000) / 1000)
        lastReceived = PtsClock.now()
        pingTask = Task { [weak self] in
            while true {
                do { try await Task.sleep(nanoseconds: UInt64(interval * 1_000_000_000)) } catch { return }
                guard let self, await self.pingTick(generation: gen, interval: interval) else { return }
            }
        }
    }

    private func pingTick(generation gen: Int, interval: TimeInterval) -> Bool {
        guard gen == generation, let transport else { return false }
        if PtsClock.now() - lastReceived > interval * 2 + 5 {
            transport.close(code: 4009) // reconnects
            return false
        }
        enqueuePing()
        return true
    }

    private func enqueuePing() {
        pingID += 1
        var ping = Cordice_V1_Ping()
        ping.pingID = pingID
        var frame = Cordice_V1_RpcFrame()
        frame.ping = ping
        outbox.append(frame)
        scheduleFlush()
    }

    // MARK: - Inbound

    private func onFrame(_ frame: Cordice_V1_RpcFrame) {
        for item in FrameCodec.items(frame) {
            switch item.kind {
            case .response(let response)?:
                onResponse(response)
            case .update(let update)?:
                onUpdate(update)
            default:
                break // pong, acks: nothing to do
            }
        }
    }

    private func onUpdate(_ frame: Cordice_V1_UpdateFrame) {
        acks.append(frame.seq)
        scheduleFlush()
        guard frame.hasUpdate else { return }
        let channelID = frame.hasChannelID ? frame.channelID : nil
        let serverID = frame.hasServerID ? frame.serverID : nil
        if frame.pts == 0 || frame.ptsCount == 0 {
            sink.yield(.update(frame.update, UpdateMeta(pts: 0, channelID: channelID, serverID: serverID, fromDifference: false)))
            return
        }
        // Server-structure updates carry server_id; channel messages carry channel_id;
        // everything else is in the account sequence.
        let scope: PtsScope = serverID.map(PtsScope.server) ?? channelID.map(PtsScope.channel) ?? .account
        // First update of a channel / server log: take it as the baseline.
        var tracker = trackers[scope] ?? PtsTracker(pts: frame.pts - Int64(frame.ptsCount))
        let tracked = TrackedUpdate(update: frame.update, pts: frame.pts, channelID: channelID, serverID: serverID)
        let ready = tracker.push(pts: frame.pts, count: frame.ptsCount, item: tracked)
        let hasGap = tracker.hasGap
        trackers[scope] = tracker
        for t in ready { sink.yield(.update(t.update, t.meta(fromDifference: false))) }
        if hasGap && gapTimers[scope] == nil {
            gapTimers[scope] = Task { [weak self] in
                do { try await Task.sleep(nanoseconds: UInt64(PtsTracker<TrackedUpdate>.gapWait * 1_000_000_000)) } catch { return }
                await self?.gapTimerFired(scope)
            }
        }
    }

    private func gapTimerFired(_ scope: PtsScope) async {
        gapTimers[scope] = nil
        guard trackers[scope]?.needsDifference() == true else { return }
        await sync(scope)
    }

    // MARK: - Difference

    private func sync(_ scope: PtsScope) async {
        guard isAuthorized, !syncing.contains(scope) else { return }
        syncing.insert(scope)
        defer { syncing.remove(scope) }
        do {
            for _ in 0..<1000 {
                guard let from = trackers[scope]?.pts else { return }
                let difference = try await fetchDifference(scope, from: from)
                // The tracker may have moved while we waited: apply to the current one.
                guard var tracker = trackers[scope] else { return }
                let more = apply(difference, to: &tracker, scope: scope)
                trackers[scope] = tracker
                if !more { break }
            }
        } catch {
            // Retried on the next gap or reconnect.
        }
    }

    private func fetchDifference(_ scope: PtsScope, from pts: Int64) async throws -> Cordice_V1_Difference {
        switch scope {
        case .account:
            var request = Cordice_V1_GetDifferenceRequest()
            request.pts = pts
            return try await call(.getDifference, request, as: Cordice_V1_Difference.self)
        case .channel(let id):
            var request = Cordice_V1_GetChannelDifferenceRequest()
            request.channelID = id
            request.pts = pts
            return try await call(.channelDifference, request, as: Cordice_V1_ChannelDifference.self).difference
        case .server(let id):
            var request = Cordice_V1_GetServerDifferenceRequest()
            request.serverID = id
            request.pts = pts
            return try await call(.serverDifference, request, as: Cordice_V1_ServerDifference.self).difference
        }
    }

    /// Applies one Difference page; returns true if more pages follow.
    private func apply(_ difference: Cordice_V1_Difference, to tracker: inout PtsTracker<TrackedUpdate>, scope: PtsScope) -> Bool {
        let channelID = scope.channelID
        let serverID = scope.serverID
        let emit = { (updates: [Cordice_V1_PtsUpdate]) in
            for u in updates where u.hasUpdate {
                self.sink.yield(.update(u.update, UpdateMeta(pts: u.pts, channelID: channelID, serverID: serverID, fromDifference: true)))
            }
        }
        let flushBuffered = { (buffered: [TrackedUpdate]) in
            for t in buffered { self.sink.yield(.update(t.update, t.meta(fromDifference: false))) }
        }
        switch difference.kind {
        case .empty(let d)?:
            flushBuffered(tracker.reset(to: d.pts))
            return false
        case .slice(let d)?:
            emit(d.updates)
            flushBuffered(tracker.reset(to: d.pts))
            return true
        case .complete(let d)?:
            emit(d.updates)
            flushBuffered(tracker.reset(to: d.pts))
            return false
        case .tooLong(let d)?:
            sink.yield(.tooLong(channelID: channelID, serverID: serverID))
            tracker = PtsTracker(pts: d.pts)
            return false
        case nil:
            return false
        }
    }
}

/// Which pts sequence an update belongs to: the account, a server channel or a server.
enum PtsScope: Hashable, Sendable {
    case account
    case channel(Int64)
    case server(Int64)

    var channelID: Int64? {
        if case .channel(let id) = self { return id }
        return nil
    }

    var serverID: Int64? {
        if case .server(let id) = self { return id }
        return nil
    }
}

struct TrackedUpdate: Sendable {
    var update: Cordice_V1_Update
    var pts: Int64
    var channelID: Int64?
    var serverID: Int64?

    func meta(fromDifference: Bool) -> UpdateMeta {
        UpdateMeta(pts: pts, channelID: channelID, serverID: serverID, fromDifference: fromDifference)
    }
}
