import Foundation
import Observation

/// Unsent text of each chat (and thread), kept on this device until it is sent or erased: as in
/// Telegram, leaving a chat keeps what was typed, and the chat list shows «Черновик:». Not synced
/// between devices (the server has no drafts). Erased on sign-out.
@MainActor
@Observable
final class DraftsStore {
    private(set) var texts: [String: String]

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private let storageKey = "cordice.drafts"

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        texts = defaults.dictionary(forKey: storageKey) as? [String: String] ?? [:]
    }

    /// The chat list: drafts of the chats themselves, not of their threads.
    func text(_ conversationID: Int64, thread: Int64? = nil) -> String? {
        texts[Self.key(conversationID, thread: thread)]
    }

    /// Blank text erases the draft.
    func set(_ text: String, for conversationID: Int64, thread: Int64? = nil) {
        let key = Self.key(conversationID, thread: thread)
        let blank = text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        if blank {
            guard texts[key] != nil else { return }
            texts[key] = nil
        } else {
            guard texts[key] != text else { return }
            texts[key] = text
        }
        defaults.set(texts, forKey: storageKey)
    }

    func reset() {
        texts = [:]
        defaults.removeObject(forKey: storageKey)
    }

    private static func key(_ conversationID: Int64, thread: Int64?) -> String {
        thread.map { "\(conversationID):\($0)" } ?? "\(conversationID)"
    }
}
