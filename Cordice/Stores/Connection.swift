import CordiceKit
import Foundation

/// The current RPC client (replaced when the server address changes or on sign-out)
/// and who I am. Shared by the stores so they always talk to the live client.
@MainActor
final class Connection {
    private(set) var client: RpcClient
    var myUserID: Int64?
    var myUsername: String?
    /// End-to-end encryption of personal chats and small groups, once this device's MLS state is up (AppModel).
    var e2ee: E2ee?

    init(credentials: Credentials?) {
        client = Self.makeClient(credentials: credentials)
        myUserID = credentials?.userID
    }

    /// Closes the old client and starts a fresh one (no pts, no queued calls).
    func replace(credentials: Credentials?) {
        let old = client
        Task { await old.close() }
        client = Self.makeClient(credentials: credentials)
        myUserID = credentials?.userID
    }

    private static func makeClient(credentials: Credentials?) -> RpcClient {
        #if DEBUG
        if DemoMode.isOn {
            return DemoMode.makeClient(
                options: RpcOptions(url: AppSettings.serverURL, client: DeviceDescription.clientInfo),
                credentials: credentials
            )
        }
        #endif
        // The default server also has a way in through Cloudflare; a server of one's own has only its address.
        let isDefault = AppSettings.serverURL.absoluteString == AppSettings.defaultServerURL
        let pool = EndpointPool(fallbacks: isDefault ? AppSettings.fallbackServerURLs.compactMap(URL.init(string:)) : [])
        let proxy = AppSettings.proxy
        return RpcClient(
            options: RpcOptions(url: AppSettings.serverURL, client: DeviceDescription.clientInfo),
            credentials: credentials,
            transport: { url in WebSocketTransport(url: pool.pick(url), proxy: proxy, pool: pool) }
        )
    }
}
