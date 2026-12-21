import Foundation

/// Tokens of the signed-in session (kept in the Keychain by the app).
public struct Credentials: Codable, Equatable, Sendable {
    public var accessToken: String
    public var refreshToken: String?
    public var userID: Int64

    public init(accessToken: String, refreshToken: String?, userID: Int64) {
        self.accessToken = accessToken
        self.refreshToken = refreshToken
        self.userID = userID
    }
}

public enum ConnectionState: Sendable, Equatable {
    case idle
    case connecting
    case initializing
    case ready
    case reconnecting
    case closed
}

public struct UpdateMeta: Sendable, Equatable {
    /// 0 for unsequenced updates (typing, presence…).
    public var pts: Int64
    /// Set for updates sequenced in a server channel's own log.
    public var channelID: Int64?
    /// Set for server-structure updates sequenced in the server's own log.
    public var serverID: Int64?
    /// Came from a getDifference call rather than a live push.
    public var fromDifference: Bool
}

public enum RpcEvent: Sendable {
    case state(ConnectionState)
    /// The connection is bound to the session (login, or importAuthorization on a reconnect).
    case authorized(Cordice_V1_User)
    /// New tokens to persist; nil = signed out (logout or the session was lost).
    case credentials(Credentials?)
    /// Layer 24: a future auth token to keep (up to 20) — signs in again without a code.
    case futureAuthToken(String)
    case update(Cordice_V1_Update, UpdateMeta)
    /// The gap is older than the server's log: reload the conversation list (account)
    /// or the channel's latest history.
    case tooLong(channelID: Int64?, serverID: Int64?)
    /// The stored session was rejected and could not be refreshed: sign in again.
    case authLost
    /// Unrecoverable protocol error (LAYER_INVALID without a usable fallback).
    case fatal(RpcError)
}

/// What the client says about itself in `rpc.initConnection`.
public struct ClientInfo: Sendable {
    public var appName: String
    public var appVersion: String
    public var deviceModel: String
    public var systemVersion: String
    public var langCode: String

    public init(appName: String = "cordice-ios", appVersion: String, deviceModel: String, systemVersion: String, langCode: String = "ru") {
        self.appName = appName
        self.appVersion = appVersion
        self.deviceModel = deviceModel
        self.systemVersion = systemVersion
        self.langCode = langCode
    }
}

public struct RpcOptions: Sendable {
    public var url: URL
    public var client: ClientInfo
    public var requestTimeout: TimeInterval = 20
    /// Reconnect backoff with full jitter: uniform in [0, min(max, base · 2^n)].
    public var backoffBase: TimeInterval = 0.5
    public var backoffMax: TimeInterval = 30
    /// Automatic retries of idempotent calls after FLOOD_WAIT / 503.
    public var maxRetries = 3

    public init(url: URL, client: ClientInfo) {
        self.url = url
        self.client = client
    }
}
