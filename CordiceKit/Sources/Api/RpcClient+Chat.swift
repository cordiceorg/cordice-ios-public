import Foundation

/// Chat-screen extras not covered by `RpcClient+Api.swift`: shared media of one conversation
/// (`messages.search` with a media kind / link filter, like Android `SharedMedia`).
public extension RpcClient {
    /// Photos+videos, files, voice / music or links of one conversation, newest first.
    /// Page with `offsetID` = the previous result's `nextOffsetID`.
    func chatMediaSearch(
        conversationID: Int64,
        mediaKind: Cordice_V1_SearchMediaKind = .unspecified,
        hasLink: Bool = false,
        offsetID: Int64? = nil,
        limit: UInt32 = 60
    ) async throws -> Cordice_V1_MessageSearchResult {
        var r = Cordice_V1_SearchMessagesRequest()
        r.conversationID = conversationID
        r.mediaKind = mediaKind
        r.hasLink_p = hasLink
        if mediaKind != .unspecified { r.hasFile_p = true }
        if let offsetID { r.offsetID = offsetID }
        r.limit = limit
        return try await call(.searchMessages, r)
    }
}
