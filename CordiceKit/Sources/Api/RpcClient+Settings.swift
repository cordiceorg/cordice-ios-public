import Foundation

/// Layer 25: settings like Telegram — privacy exceptions, notifications
/// by chat type and their reset, session and account TTL, birthday, language, chat folders
/// (`folders.*`) and the chat list's pins and archive (`dialogs.*`).
public extension RpcClient {
    // MARK: account.*

    /// Replaces both exception lists of one rule; returns all privacy settings with the exceptions.
    func setPrivacyExceptions(rule: Cordice_V1_PrivacyRule, allow: [Int64], deny: [Int64]) async throws -> Cordice_V1_PrivacySettings {
        var r = Cordice_V1_SetPrivacyExceptionsRequest()
        r.rule = rule
        r.allowIds = allow
        r.denyIds = deny
        return try await call(.setPrivacyExceptions, r)
    }

    /// «Сбросить все уведомления»: chat types on with text, every own level removed (quiet hours stay).
    func resetNotifySettings() async throws -> Cordice_V1_NotifySettings {
        try await call(.resetNotifySettings, Cordice_V1_ResetNotifySettingsRequest())
    }

    /// Removes a chat's own notification level (layer 25): it follows its type again.
    func clearChatNotify(conversationID: Int64) async throws {
        var r = Cordice_V1_SetChatNotifyRequest()
        r.conversationID = conversationID
        r.useDefault = true
        _ = try await call(.setChatNotify, r, as: Cordice_V1_Empty.self)
    }

    /// Chats / servers with their own notification level: `dm`, `group`, `broadcast`, `server`, `all`.
    func notifyOverrides(scope: String) async throws -> [Cordice_V1_NotifyOverride] {
        var r = Cordice_V1_GetNotifyOverridesRequest()
        r.scope = scope
        return try await call(.getNotifyOverrides, r, as: Cordice_V1_NotifyOverrideList.self).overrides
    }

    /// Sessions with `session_ttl_days` (0 from older servers).
    func sessionList() async throws -> Cordice_V1_SessionList {
        try await call(.getSessions, Cordice_V1_GetSessionsRequest())
    }

    /// «Автоматически завершать сеансы»: 7, 30, 90 or 180 days.
    func setSessionTtl(days: Int32) async throws {
        var r = Cordice_V1_SetSessionTtlRequest()
        r.days = days
        _ = try await call(.setSessionTtl, r, as: Cordice_V1_Empty.self)
    }

    /// My birthday (nil removes it); `hideYear` — others see only the day and month.
    func setBirthday(_ birthday: Cordice_V1_Birthday?, hideYear: Bool) async throws -> Cordice_V1_Me {
        var r = Cordice_V1_SetBirthdayRequest()
        if let birthday { r.birthday = birthday }
        r.hideYear = hideYear
        return try await call(.setBirthday, r)
    }

    /// «Удалить аккаунт, если меня нет»: months (1, 3, 6, 12).
    func accountTtl() async throws -> Int32 {
        try await call(.getAccountTtl, Cordice_V1_GetAccountTtlRequest(), as: Cordice_V1_AccountTtl.self).months
    }

    @discardableResult
    func setAccountTtl(months: Int32) async throws -> Int32 {
        var r = Cordice_V1_AccountTtl()
        r.months = months
        return try await call(.setAccountTtl, r, as: Cordice_V1_AccountTtl.self).months
    }

    /// The interface language (ru, en, uz).
    @discardableResult
    func setLanguage(_ code: String) async throws -> Cordice_V1_Me {
        var r = Cordice_V1_SetLanguageRequest()
        r.langCode = code
        return try await call(.setLanguage, r)
    }

    /// «Мне есть 18» with the birthday (layer 25: without one saved the server asks for it).
    func confirmAdult(birthday: Cordice_V1_Birthday) async throws -> Cordice_V1_ContentSettings {
        var r = Cordice_V1_ConfirmAdultRequest()
        r.birthday = birthday
        return try await call(.confirmAdult, r)
    }

    // MARK: folders.*

    func folders() async throws -> [Cordice_V1_ChatFolder] {
        try await call(.get, Cordice_V1_GetFoldersRequest(), as: Cordice_V1_ChatFolderList.self).folders
    }

    /// Creates (id 0) or replaces a folder.
    func saveFolder(_ folder: Cordice_V1_ChatFolder) async throws -> Cordice_V1_ChatFolder {
        try await call(.foldersSave, folder)
    }

    func deleteFolder(_ id: Int64) async throws {
        var r = Cordice_V1_DeleteFolderRequest()
        r.id = id
        _ = try await call(.foldersDelete, r, as: Cordice_V1_Empty.self)
    }

    func reorderFolders(_ ids: [Int64]) async throws -> [Cordice_V1_ChatFolder] {
        var r = Cordice_V1_ReorderFoldersRequest()
        r.ids = ids
        return try await call(.foldersReorder, r, as: Cordice_V1_ChatFolderList.self).folders
    }

    func suggestedFolders() async throws -> [Cordice_V1_SuggestedFolder] {
        try await call(.getSuggested, Cordice_V1_GetSuggestedFoldersRequest(), as: Cordice_V1_SuggestedFolderList.self).folders
    }

    // MARK: dialogs.*

    func setDialogPinned(conversationID: Int64, pinned: Bool) async throws {
        var r = Cordice_V1_SetDialogPinnedRequest()
        r.conversationID = conversationID
        r.pinned = pinned
        _ = try await call(.setPinned, r, as: Cordice_V1_Empty.self)
    }

    func reorderPinnedDialogs(_ ids: [Int64], archived: Bool = false) async throws {
        var r = Cordice_V1_ReorderPinnedDialogsRequest()
        r.conversationIds = ids
        r.archived = archived
        _ = try await call(.reorderPinned, r, as: Cordice_V1_Empty.self)
    }

    func setDialogsArchived(_ ids: [Int64], archived: Bool) async throws {
        var r = Cordice_V1_SetDialogsArchivedRequest()
        r.conversationIds = ids
        r.archived = archived
        _ = try await call(.setArchived, r, as: Cordice_V1_Empty.self)
    }

    func pinnedDialogs(archived: Bool = false) async throws -> Cordice_V1_ConversationList {
        var r = Cordice_V1_GetPinnedDialogsRequest()
        r.archived = archived
        return try await call(.dialogsGetPinned, r)
    }
}
