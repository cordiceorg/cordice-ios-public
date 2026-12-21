import Foundation

/// Search filters the chat-list search needs (Android `searchEverywhere` with the quick filters).
public extension RpcClient {
    /// `messages.search` over everything I can read (layer 10) with the filters the server knows:
    /// a media kind, @mentions of me, links, pinned messages.
    func searchEverywhere(
        _ query: String?, mediaKind: Cordice_V1_SearchMediaKind = .unspecified,
        hasMention: Bool, hasLink: Bool = false, pinned: Bool = false, limit: UInt32 = 40
    ) async throws -> Cordice_V1_MessageSearchResult {
        var r = Cordice_V1_SearchMessagesRequest()
        r.everywhere = true
        if let query, !query.trimmingCharacters(in: .whitespaces).isEmpty { r.query = query.trimmingCharacters(in: .whitespaces) }
        r.mediaKind = mediaKind
        r.hasMention_p = hasMention
        r.hasLink_p = hasLink
        r.pinned = pinned
        r.limit = limit
        return try await call(.searchMessages, r)
    }
}
