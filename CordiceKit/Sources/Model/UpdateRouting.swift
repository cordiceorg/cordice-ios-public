import Foundation

public extension Cordice_V1_Update {
    /// The conversation (DM, group or server channel) a chat-level update is about.
    var conversationID: Int64? {
        switch kind {
        case .newMessage(let u)?: return u.message.conversationIDValue
        case .editMessage(let u)?: return u.message.conversationIDValue
        case .deleteMessage(let u)?: return u.conversationID
        case .reaction(let u)?: return u.conversationID
        case .messageReactions(let u)?: return u.conversationID
        case .readHistory(let u)?: return u.conversationID
        case .readOutbox(let u)?: return u.conversationID
        case .userTyping(let u)?: return u.conversationID
        case .newConversation(let u)?: return u.conversationID
        case .historyCleared(let u)?: return u.conversationID
        case .pinnedMessage(let u)?: return u.conversationID
        default: return nil
        }
    }

    /// Server structure changed (channels, categories, my membership, the server itself).
    var changesServerStructure: Bool {
        switch kind {
        case .channel?, .channelDelete?, .category?, .categoryDelete?, .server?, .serverDelete?, .serverMembership?:
            return true
        default:
            return false
        }
    }
}

public extension Cordice_V1_Message {
    var conversationIDValue: Int64? {
        switch kind {
        case .regular(let m)?: return m.conversationID
        case .service(let m)?: return m.conversationID
        case .empty(let m)?: return m.conversationID
        case nil: return nil
        }
    }

    var idValue: Int64? {
        switch kind {
        case .regular(let m)?: return m.id
        case .service(let m)?: return m.id
        case .empty(let m)?: return m.id
        case nil: return nil
        }
    }
}

/// «печатает…», «записывает голосовое…», «отправляет файл…».
public func typingVerb(_ action: Cordice_V1_TypingAction) -> String {
    switch action {
    case .recordVoice: return "записывает голосовое…"
    case .upload: return "отправляет файл…"
    default: return "печатает…"
    }
}
