import Foundation

/// Conversations this device has seen end-to-end encrypted. iOS cannot encrypt yet, so nothing
/// goes into them (`RpcClient` refuses the call). The mark is never taken back on this device,
/// whatever the server says about the chat later.
public final class SealedConversations: @unchecked Sendable {
    public static let shared = SealedConversations()

    private let lock = NSLock()
    private let defaults: UserDefaults
    private let key = "cordice.sealedConversations"
    private var ids: Set<Int64>

    public init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        ids = Set((defaults.array(forKey: key) as? [NSNumber] ?? []).map(\.int64Value))
    }

    public func contains(_ id: Int64) -> Bool {
        lock.withLock { ids.contains(id) }
    }

    public func seal(_ id: Int64) {
        guard id > 0 else { return }
        lock.withLock {
            guard ids.insert(id).inserted else { return }
            defaults.set(ids.map { NSNumber(value: $0) }, forKey: key)
        }
    }

    /// The conversation a call would put content into: a message, an edit, a reaction, a vote,
    /// a thread title, a forward, a scheduled message or an upload. Nil for every other call.
    static func target(of request: Any) -> Int64? {
        switch request {
        case let r as Cordice_V1_SendMessageRequest: return r.conversationID
        case let r as Cordice_V1_EditMessageRequest: return r.conversationID
        case let r as Cordice_V1_ReactRequest: return r.conversationID
        case let r as Cordice_V1_ForwardMessagesRequest: return r.toConversationID
        case let r as Cordice_V1_ScheduleMessageRequest: return r.conversationID
        case let r as Cordice_V1_VotePollRequest: return r.conversationID
        case let r as Cordice_V1_StartThreadRequest: return r.conversationID
        case let r as Cordice_V1_InitUploadRequest: return r.encrypted ? nil : r.conversationID
        default: return nil
        }
    }
}
