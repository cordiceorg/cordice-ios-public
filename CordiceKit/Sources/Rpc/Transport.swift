import Foundation
import Network
import os

public enum TransportEvent: Sendable {
    case opened
    case message(Data)
    /// Always the last event of a transport.
    case closed(code: Int)
}

/// One WebSocket connection. A new transport is made for every (re)connect.
public protocol RpcTransport: AnyObject, Sendable {
    var events: AsyncStream<TransportEvent> { get }
    func start()
    func send(_ data: Data)
    func close(code: Int)
}

public typealias TransportFactory = @Sendable (URL) -> RpcTransport

/// A proxy every connection goes through (Настройки → Данные и память → Прокси): SOCKS5 or HTTP CONNECT.
public struct NetworkProxy: Sendable, Equatable {
    public enum Kind: String, Sendable { case socks, http }
    public var kind: Kind
    public var host: String
    public var port: Int
    public var user: String
    public var password: String

    public init(kind: Kind, host: String, port: Int, user: String = "", password: String = "") {
        self.kind = kind
        self.host = host
        self.port = port
        self.user = user
        self.password = password
    }

    /// Puts the proxy into a session's configuration.
    public func apply(to configuration: URLSessionConfiguration) {
        guard let port = NWEndpoint.Port(rawValue: UInt16(clamping: port)) else { return }
        let endpoint = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: port)
        var proxy = kind == .socks ? ProxyConfiguration(socksv5Proxy: endpoint) : ProxyConfiguration(httpCONNECTProxy: endpoint)
        if !user.isEmpty { proxy.applyCredential(username: user, password: password) }
        configuration.proxyConfigurations = [proxy]
    }
}

/// Other addresses of the same server, tried in turn when the main one doesn't answer (blocked, a dead
/// route); the one that worked is kept until it fails too.
public final class EndpointPool: @unchecked Sendable {
    private struct State { var fallbacks: [URL] = []; var good = 0; var tries = 0 }
    private let state = OSAllocatedUnfairLock(initialState: State())

    public init(fallbacks: [URL] = []) {
        state.withLock { $0.fallbacks = fallbacks }
    }

    /// The address to try now: every second failed try moves on (one blip doesn't switch servers).
    public func pick(_ primary: URL) -> URL {
        state.withLock { s in
            let all = [primary] + s.fallbacks
            s.tries += 1
            if s.tries > 2, all.count > 1 {
                s.good = (s.good + 1) % all.count
                s.tries = 1
            }
            return all[min(s.good, all.count - 1)]
        }
    }

    /// The connection opened: stay on this address.
    public func opened() {
        state.withLock { $0.tries = 0 }
    }
}

/// `URLSessionWebSocketTask` with the `cordice.rpc.v1` subprotocol, binary frames only.
public final class WebSocketTransport: NSObject, RpcTransport, URLSessionWebSocketDelegate, @unchecked Sendable {
    public static let subprotocol = "cordice.rpc.v1"

    public let events: AsyncStream<TransportEvent>
    private let sink: AsyncStream<TransportEvent>.Continuation
    private let finished = OSAllocatedUnfairLock(initialState: false)
    private var session: URLSession?
    private var task: URLSessionWebSocketTask?

    private let pool: EndpointPool?

    public init(url: URL, proxy: NetworkProxy? = nil, pool: EndpointPool? = nil) {
        self.pool = pool
        let (stream, continuation) = AsyncStream.makeStream(of: TransportEvent.self)
        events = stream
        sink = continuation
        super.init()
        let configuration = URLSessionConfiguration.default
        configuration.waitsForConnectivity = false
        configuration.timeoutIntervalForRequest = 15
        proxy?.apply(to: configuration)
        // The session retains its delegate until invalidated (see finish()).
        let session = URLSession(configuration: configuration, delegate: self, delegateQueue: nil)
        let task = session.webSocketTask(with: url, protocols: [Self.subprotocol])
        task.maximumMessageSize = FrameCodec.maxInboundFrame
        self.session = session
        self.task = task
    }

    public func start() {
        task?.resume()
        receive()
    }

    public func send(_ data: Data) {
        task?.send(.data(data)) { [weak self] error in
            if error != nil { self?.close(code: 1006) }
        }
    }

    public func close(code: Int) {
        let closeCode = URLSessionWebSocketTask.CloseCode(rawValue: code) ?? .normalClosure
        task?.cancel(with: closeCode, reason: nil)
        finish(code: code)
    }

    private func receive() {
        task?.receive { [weak self] result in
            guard let self else { return }
            switch result {
            case .success(.data(let data)):
                sink.yield(.message(data))
                receive()
            case .success:
                // Text frames are not part of the protocol (the server closes with 4002).
                close(code: 4002)
            case .failure:
                finish(code: task?.closeCode.rawValue ?? 1006)
            }
        }
    }

    private func finish(code: Int) {
        let first = finished.withLock { (done: inout Bool) -> Bool in
            if done { return false }
            done = true
            return true
        }
        guard first else { return }
        sink.yield(.closed(code: code))
        sink.finish()
        session?.invalidateAndCancel()
    }

    // MARK: URLSessionWebSocketDelegate

    public func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
        pool?.opened()
        sink.yield(.opened)
    }

    public func urlSession(
        _ session: URLSession,
        webSocketTask: URLSessionWebSocketTask,
        didCloseWith closeCode: URLSessionWebSocketTask.CloseCode,
        reason: Data?
    ) {
        finish(code: closeCode.rawValue)
    }

    public func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        finish(code: 1006)
    }
}
