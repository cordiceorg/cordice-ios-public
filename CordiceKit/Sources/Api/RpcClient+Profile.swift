import Foundation

/// Calls the server screens need beyond the typed API: a private channel visible to chosen roles.
public extension RpcClient {
    func createChannel(serverID: Int64, name: String, type: Cordice_V1_ChannelType, categoryID: Int64?, isPrivate: Bool, roleIDs: [Int64]) async throws -> Cordice_V1_Channel {
        var r = Cordice_V1_CreateChannelRequest()
        r.serverID = serverID
        r.name = name
        r.type = type
        if let categoryID { r.categoryID = categoryID }
        r.`private` = isPrivate
        r.roleIds = roleIDs
        return try await call(.createChannel, r)
    }
}
