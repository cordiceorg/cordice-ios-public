import Foundation

/// Conversations this device has seen end-to-end encrypted. iOS cannot encrypt yet, so nothing
/// goes into them: `RpcClient` refuses the call, and checks again right before the request leaves.
/// The mark is never taken back, whatever the server says about the chat later.
///
/// One file per account (`Application Support/Cordice/sealed/<user id>.json`), written atomically,
/// erased at sign-out. A file that is there but cannot be read closes every chat of that account.
public final class SealedConversations: @unchecked Sendable {
    /// Replaced only by tests.
    public static var shared = SealedConversations(directory: defaultDirectory)

    private let lock = NSLock()
    private let directory: URL
    private var account: Int64?
    private var ids: Set<Int64> = []
    /// The account's file is there but unreadable: every chat counts as sealed until sign-out.
    private var unreadable = false

    public init(directory: URL) {
        self.directory = directory
    }

    static var defaultDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? FileManager.default.temporaryDirectory
        return base.appendingPathComponent("Cordice/sealed", isDirectory: true)
    }

    /// The signed-in account: loads its marks. Marks made before the account was known join them.
    public func use(account next: Int64?) {
        lock.withLock {
            guard next != account else { return }
            let early = account == nil ? ids : []
            account = next
            ids = early
            unreadable = false
            guard let next, next > 0 else { return }
            let url = file(next)
            if FileManager.default.fileExists(atPath: url.path) {
                if let data = try? Data(contentsOf: url), let list = try? JSONDecoder().decode([Int64].self, from: data) {
                    ids.formUnion(list)
                } else {
                    unreadable = true
                    return
                }
            }
            if !early.isEmpty { write() }
        }
    }

    public func contains(_ id: Int64) -> Bool {
        lock.withLock { unreadable || ids.contains(id) }
    }

    public func seal(_ id: Int64) {
        guard id > 0 else { return }
        lock.withLock {
            guard ids.insert(id).inserted else { return }
            write()
        }
    }

    /// Sign-out: the account's marks go with it.
    public func erase() {
        lock.withLock {
            if let account { try? FileManager.default.removeItem(at: file(account)) }
            account = nil
            ids = []
            unreadable = false
        }
    }

    private func file(_ account: Int64) -> URL {
        directory.appendingPathComponent("\(account).json")
    }

    /// Under `lock`. Atomic: a crash leaves the old file or the new one, never half of it.
    private func write() {
        guard let account, !unreadable else { return }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let data = try JSONEncoder().encode(ids.sorted())
            #if os(iOS)
            try data.write(to: file(account), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
            #else
            try data.write(to: file(account), options: .atomic)
            #endif
        } catch {
            // Kept in memory for this launch; the next mark tries the file again.
        }
    }

    /// Shown instead of the message field and as the error of a refused call.
    public static var readOnlyText: String {
        String(
            localized: "chat.composer.e2eeReadOnly",
            defaultValue: "Этот чат зашифрован. Писать в него с iPhone пока нельзя",
            bundle: .main,
            comment: "Instead of the message field in an end-to-end encrypted chat: the iPhone app cannot encrypt yet"
        )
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
