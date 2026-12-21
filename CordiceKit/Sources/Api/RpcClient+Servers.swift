import Foundation

/// Server administration calls the typed API did not wrap yet (categories, invites with a
/// channel, roles with display flags).
public extension RpcClient {
    func updateCategory(serverID: Int64, categoryID: Int64, name: String? = nil, position: Int32? = nil) async throws -> Cordice_V1_Category {
        var r = Cordice_V1_UpdateCategoryRequest()
        r.serverID = serverID
        r.categoryID = categoryID
        if let name { r.name = name }
        if let position { r.position = position }
        return try await call(.updateCategory, r)
    }

    func deleteCategory(serverID: Int64, categoryID: Int64) async throws {
        var r = Cordice_V1_DeleteCategoryRequest()
        r.serverID = serverID
        r.categoryID = categoryID
        _ = try await call(.deleteCategory, r, as: Cordice_V1_Empty.self)
    }

    /// `maxAgeSec` 0 = never expires, `maxUses` 0 = no limit.
    func createInvite(serverID: Int64, channelID: Int64?, maxAgeSec: UInt32, maxUses: Int32, temporary: Bool) async throws -> Cordice_V1_Invite {
        var r = Cordice_V1_CreateInviteRequest()
        r.serverID = serverID
        if let channelID { r.channelID = channelID }
        r.maxAgeSec = maxAgeSec
        r.maxUses = maxUses
        r.temporary = temporary
        return try await call(.invitesCreate, r)
    }

    func createRole(serverID: Int64, name: String, color: Int32?, hoist: Bool, mentionable: Bool, permissions: UInt64?) async throws -> Cordice_V1_Role {
        var r = Cordice_V1_CreateRoleRequest()
        r.serverID = serverID
        r.name = name
        if let color { r.color = color }
        r.hoist = hoist
        r.mentionable = mentionable
        if let permissions { r.permissions = permissions }
        return try await call(.createRole, r)
    }
}
