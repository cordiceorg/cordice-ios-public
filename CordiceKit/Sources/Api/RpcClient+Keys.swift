import Foundation

/// `keys.*`: what the E2EE engine asks of the server (Android `Api.kt`, the E2EE part).
extension RpcClient: E2eeServer {
    public func e2eeConversation(_ id: Int64) async throws -> Cordice_V1_Conversation {
        try await getConversation(id)
    }

    public func e2eeKeyPackageCount() async throws -> Int64 {
        let r: Cordice_V1_KeyPackageCount = try await call(.getKeyPackageCount, Cordice_V1_GetKeyPackageCountRequest())
        return r.available
    }

    /// `suite`: the core's cipher suite (the post-quantum one, 0x0052).
    public func e2eeUploadKeyPackages(suite: Int32, packages: [Data], lastResort: Data?) async throws {
        var r = Cordice_V1_UploadKeyPackagesRequest()
        r.keyPackages = packages.map { p in
            var k = Cordice_V1_KeyPackage()
            k.cipherSuite = suite
            k.data = p
            return k
        }
        if let lastResort {
            var k = Cordice_V1_KeyPackage()
            k.cipherSuite = suite
            k.data = lastResort
            r.lastResort = k
        }
        let _: Cordice_V1_KeyPackageCount = try await call(.uploadKeyPackages, r)
    }

    public func e2eeClaimKeyPackages(userID: Int64, deviceIDs: [Int64]) async throws -> [Cordice_V1_ClaimedKeyPackage] {
        var r = Cordice_V1_ClaimKeyPackagesRequest()
        r.userID = userID
        r.deviceIds = deviceIDs
        let out: Cordice_V1_ClaimedKeyPackages = try await call(.claimKeyPackages, r)
        return out.keyPackages
    }

    public func e2eeDevices(userID: Int64) async throws -> [Int64] {
        var r = Cordice_V1_GetDevicesRequest()
        r.userID = userID
        let out: Cordice_V1_DeviceList = try await call(.getDevices, r)
        return out.deviceIds
    }

    /// One payload for every listed device (the server stores it once).
    public func e2eeSendMls(conversationID: Int64, kind: Cordice_V1_MlsKind, epoch: Int64?, toDevices: [Int64], payload: Data) async throws {
        var r = Cordice_V1_SendMlsRequest()
        r.conversationID = conversationID
        r.kind = kind
        if let epoch { r.epoch = epoch }
        r.payload = payload
        r.deviceIds = toDevices
        let _: Cordice_V1_Empty = try await call(.sendMls, r)
    }

    public func e2eeFetchMls(limit: UInt32) async throws -> [Cordice_V1_MlsMessage] {
        var r = Cordice_V1_FetchMlsRequest()
        r.limit = limit
        let out: Cordice_V1_MlsMessageList = try await call(.fetchMls, r)
        return out.messages
    }

    public func e2eeAckMls(upTo: Int64) async throws {
        var r = Cordice_V1_AckMlsRequest()
        r.upTo = upTo
        let _: Cordice_V1_AckMlsResult = try await call(.ackMls, r)
    }

    public func e2eeOnline() async -> Bool { state == .ready }
}

public extension RpcClient {
    /// An E2EE message: the server gets only MLS ciphertext, the franking commitment and the ids of the encrypted files.
    func sendEncrypted(
        conversationID: Int64, ciphertext: Data, epoch: Int64, frankingCommitment: Data, nonce: String,
        fileIDs: [Int64] = [], silent: Bool = false
    ) async throws -> Cordice_V1_Message {
        var r = Cordice_V1_SendMessageRequest()
        r.conversationID = conversationID
        r.ciphertext = ciphertext
        r.epoch = epoch
        r.frankingCommitment = frankingCommitment
        r.nonce = nonce
        r.encryptedFileIds = fileIDs
        r.silent = silent
        return try await call(.send, r)
    }

    /// An edit of an E2EE message (§3.2): the new ciphertext replaces the old one, the franking tag is renewed.
    func editEncrypted(conversationID: Int64, messageID: Int64, ciphertext: Data, epoch: Int64, frankingCommitment: Data) async throws -> Cordice_V1_Message {
        var r = Cordice_V1_EditMessageRequest()
        r.conversationID = conversationID
        r.messageID = messageID
        r.ciphertext = ciphertext
        r.epoch = epoch
        r.frankingCommitment = frankingCommitment
        return try await call(.edit, r)
    }
}
