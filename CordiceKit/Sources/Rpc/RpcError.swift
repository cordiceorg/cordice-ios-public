import Foundation

/// A failed RPC call: Telegram-style numeric class + stable SCREAMING_SNAKE type
/// (`FLOOD_WAIT`, `INPUT_INVALID`, `AUTH_TOKEN_INVALID`…). `message` comes from the
/// server in Russian and is safe to show (see cordice-server/docs/rpc.md §7).
public struct RpcError: Error, LocalizedError, Equatable, Sendable {
    /// Error types produced by the client itself (never sent by the server).
    public enum ClientType {
        public static let timeout = "CLIENT_TIMEOUT"
        /// The connection dropped while a non-idempotent call was in flight: it may or
        /// may not have run (`messages.send` carries a nonce to reconcile).
        public static let connectionLost = "CONNECTION_LOST"
        public static let closed = "CLIENT_CLOSED"
        public static let badResponse = "BAD_RESPONSE"
        /// The chat is end-to-end encrypted and this client cannot encrypt yet (`SealedConversations`).
        public static let sealed = "E2EE_READ_ONLY"
    }

    public var code: Int32
    public var type: String
    public var message: String
    public var field: String?
    public var retryAfterMs: UInt32?
    public var method: String

    public init(code: Int32, type: String, message: String, field: String? = nil, retryAfterMs: UInt32? = nil, method: String) {
        self.code = code
        self.type = type
        self.message = message
        self.field = field
        self.retryAfterMs = retryAfterMs
        self.method = method
    }

    public init(wire e: Cordice_V1_RpcError, method: String) {
        self.init(
            code: e.code,
            type: e.type,
            message: e.message,
            field: e.hasField ? e.field : nil,
            retryAfterMs: e.hasRetryAfterMs ? e.retryAfterMs : nil,
            method: method
        )
    }

    static func client(_ method: String, _ type: String, _ message: String) -> RpcError {
        RpcError(code: 0, type: type, message: message, method: method)
    }

    /// FLOOD_WAIT or a temporary outage: retrying after `retryAfterMs` may succeed.
    public var isRetryable: Bool { type == "FLOOD_WAIT" || code == 503 }

    /// The access token / session was rejected (AUTH_TOKEN_INVALID, SESSION_REVOKED…).
    public var isAuthFailure: Bool { code == 401 }

    /// No network or the server did not answer — not the server refusing the request.
    public var isConnectivity: Bool {
        code == 0 && (type == ClientType.timeout || type == ClientType.connectionLost || type == ClientType.closed)
    }

    /// This app is too old for what was asked (CLIENT_UPGRADE_REQUIRED, 426) — e.g. a call
    /// without end-to-end encryption. The server's message says what to do.
    public var isUpgradeRequired: Bool { type == "CLIENT_UPGRADE_REQUIRED" || code == 426 }

    /// Anti-abuse (cordice-docs/security/anti-abuse.md): new strangers for today are used up; contacts are fine.
    public var isPeerFlood: Bool { type == "PEER_FLOOD" }

    /// Limited after spam reports: only contacts and people who wrote first («Настройки → Конфиденциальность»).
    public var isAccountLimited: Bool { type == "ACCOUNT_LIMITED" }

    /// PEER_FLOOD: the server's text plus when a new stranger can be written to (not seconds).
    public static func peerFloodText(_ message: String, retryAfterMs: UInt32?) -> String {
        let seconds = Int(retryAfterMs ?? 0) / 1000
        guard seconds > 0 else { return message }
        let total = max(1, (seconds + 59) / 60)
        let h = total / 60, m = total % 60
        let wait = h > 0 ? "\(h) ч" + (m > 0 ? " \(m) мин" : "") : "\(m) мин"
        return "\(message). Новая переписка с незнакомым человеком — через \(wait)"
    }

    public var errorDescription: String? {
        if message.isEmpty && isUpgradeRequired { return "Обновите Cordice, чтобы продолжить" }
        if isPeerFlood { return Self.peerFloodText(message, retryAfterMs: retryAfterMs) }
        return message.isEmpty ? type : message
    }
}

/// Human text for any error thrown by the data layer.
public func userMessage(for error: Error) -> String {
    if let e = error as? RpcError {
        if e.isConnectivity { return "Нет связи с сервером" }
        return e.errorDescription ?? "Что-то пошло не так"
    }
    if error is CancellationError { return "Отменено" }
    // No network: say so rather than «что-то пошло не так».
    if error is URLError { return "Нет связи с сервером" }
    // Uploads and REST calls say what went wrong (`UploadError`).
    if let e = error as? LocalizedError, let text = e.errorDescription, !text.isEmpty { return text }
    return "Что-то пошло не так"
}

public extension Notification.Name {
    /// Layer 21: the server answered AGE_RESTRICTED / AGE_RESTRICTED_HIDDEN (`userInfo["type"]`, `["message"]`).
    static let cordiceAgeGate = Notification.Name("cordice.ageGate")
}
