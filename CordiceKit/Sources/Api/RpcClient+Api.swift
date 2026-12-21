import Foundation

/// Typed wrappers for every method the app uses (parity with Android `core/Api.kt`).
/// Field names follow SwiftProtobuf's rules: `user_id` → `userID`, `user_ids` → `userIds`.
public extension RpcClient {
    // MARK: auth.*

    /// `captchaToken`: Cloudflare Turnstile, when the server asks for it (`field == "captcha_token"`).
    /// `acceptedTermsVersion`: the consent checkbox was ticked on this screen (e-mail sign-up,
    /// cordice-docs/auth-and-regions.md §2.5) — kept with the attempt, so registration asks no second time.
    /// `deviceName`: shown on the code page («кто запросил вход»).
    func requestCode(
        destination: String, captchaToken: String? = nil, acceptedTermsVersion: String? = nil, deviceName: String? = nil,
        logoutTokens: [String] = []
    ) async throws -> Cordice_V1_SentCode {
        var r = Cordice_V1_RequestCodeRequest()
        r.destination = destination.trimmingCharacters(in: .whitespacesAndNewlines)
        if let captchaToken { r.captchaToken = captchaToken }
        if let acceptedTermsVersion { r.acceptedTermsVersion = acceptedTermsVersion }
        if let deviceName { r.deviceName = deviceName }
        // Layer 24: one of these signs this account in without a code (`SentCode.authorization`).
        r.logoutTokens = logoutTokens
        return try await call(.requestCode, r)
    }

    /// Layer 24: the same code by the next channel of the cascade (`SentCode.nextChannel`).
    func resendCode(challengeID: Int64, deviceName: String?) async throws -> Cordice_V1_SentCode {
        var r = Cordice_V1_ResendCodeRequest()
        r.challengeID = challengeID
        if let deviceName { r.deviceName = deviceName }
        return try await call(.resendCode, r)
    }

    /// Countries for the phone field: masks from the server's libphonenumber; send the last `hash`.
    func countries(hash: UInt32 = 0) async throws -> Cordice_V1_CountriesList {
        var r = Cordice_V1_GetCountriesListRequest()
        r.langCode = "ru"
        r.hash = hash
        return try await call(.getCountriesList, r)
    }

    /// The IP's country: only the phone field's default, never the account's region.
    func nearestCountry() async throws -> String {
        let n: Cordice_V1_NearestCountry = try await call(.getNearestCountry, Cordice_V1_GetNearestCountryRequest())
        return n.country
    }

    /// «Это вы?» about a new sign-in: yes confirms, no ends it.
    func confirmSession(_ id: Int64, confirmed: Bool) async throws {
        var r = Cordice_V1_ConfirmSessionRequest()
        r.sessionID = id
        r.confirmed = confirmed
        _ = try await call(.confirmSession, r, as: Cordice_V1_Empty.self)
    }

    /// A login code from «Cordice» was screenshotted: every open code stops working.
    func invalidateSignInCodes() async throws {
        _ = try await call(.invalidateSignInCodes, Cordice_V1_InvalidateSignInCodesRequest(), as: Cordice_V1_Empty.self)
    }

    /// No authenticator and no backup codes: a 7-day wait, then off ("waiting" | "done").
    func resetTwoFactor() async throws -> Cordice_V1_TwoFactorReset {
        try await call(.resetTwoFactor, Cordice_V1_ResetTwoFactorRequest())
    }

    func declineTwoFactorReset() async throws {
        _ = try await call(.declineTwoFactorReset, Cordice_V1_DeclineTwoFactorResetRequest(), as: Cordice_V1_Empty.self)
    }

    func verify(challengeID: Int64, code: String, device: Cordice_V1_DeviceInfo) async throws -> Cordice_V1_Authorization {
        var r = Cordice_V1_VerifyRequest()
        r.challengeID = challengeID
        r.code = code.trimmingCharacters(in: .whitespaces)
        r.device = device
        return try await call(.verify, r)
    }

    /// `acceptedTermsVersion`: the version of the documents the person accepted with the
    /// sign-up checkbox (`CordiceLegal.termsVersion`); the server refuses an empty one.
    func register(registrationToken: String, displayName: String, username: String, device: Cordice_V1_DeviceInfo,
                  acceptedTermsVersion: String = CordiceLegal.termsVersion) async throws -> Cordice_V1_Authorization {
        var r = Cordice_V1_RegisterRequest()
        r.registrationToken = registrationToken
        r.displayName = displayName.trimmingCharacters(in: .whitespaces)
        r.username = Self.bare(username)
        r.device = device
        r.acceptedTermsVersion = acceptedTermsVersion
        return try await call(.register, r)
    }

    func checkUsername(_ username: String, displayName: String?) async throws -> Cordice_V1_UsernameCheck {
        var r = Cordice_V1_CheckUsernameRequest()
        r.username = Self.bare(username)
        if let displayName, !displayName.isEmpty { r.displayName = displayName }
        return try await call(.checkUsername, r)
    }

    func logout() async throws {
        // Layer 24: LoggedOut may carry a future auth token (RpcClient keeps it, see afterCall).
        _ = try await call(.logout, Cordice_V1_LogoutRequest(), as: Cordice_V1_LoggedOut.self)
    }

    /// Second sign-in step: 6 digits from the authenticator app or a backup code.
    func checkTwoFactor(ticket: String, code: String) async throws -> Cordice_V1_Authorization {
        var r = Cordice_V1_CheckTwoFactorRequest()
        r.ticket = ticket
        r.code = code.trimmingCharacters(in: .whitespaces)
        return try await call(.checkTwoFactor, r)
    }

    /// Sign-in by QR on this (new) device: show `url` as a QR, then poll `checkLoginToken`.
    func createLoginToken(device: Cordice_V1_DeviceInfo) async throws -> Cordice_V1_LoginToken {
        var r = Cordice_V1_CreateLoginTokenRequest()
        r.device = device
        return try await call(.createLoginToken, r)
    }

    /// `state`: "pending" | "accepted" | "expired". Accepted binds the session (see `afterCall`).
    func checkLoginToken(_ token: String) async throws -> Cordice_V1_LoginTokenStatus {
        var r = Cordice_V1_CheckLoginTokenRequest()
        r.token = token
        return try await call(.checkLoginToken, r)
    }

    // MARK: account.* — sign-in by QR from this device, 2FA

    /// This (signed-in) device scanned someone's sign-in QR: who asks.
    func loginTokenInfo(_ token: String) async throws -> Cordice_V1_LoginTokenInfo {
        var r = Cordice_V1_LoginTokenRef()
        r.token = token
        return try await call(.getLoginToken, r)
    }

    func acceptLoginToken(_ token: String) async throws {
        var r = Cordice_V1_LoginTokenRef()
        r.token = token
        _ = try await call(.acceptLoginToken, r, as: Cordice_V1_Empty.self)
    }

    func twoFactor() async throws -> Cordice_V1_TwoFactorStatus {
        try await call(.getTwoFactor, Cordice_V1_GetTwoFactorRequest())
    }

    func setupTotp() async throws -> Cordice_V1_TotpSetup {
        try await call(.setupTotp, Cordice_V1_SetupTotpRequest())
    }

    /// Returns the backup codes (shown once).
    func enableTotp(code: String) async throws -> [String] {
        try await call(.enableTotp, Self.codeRequest(code), as: Cordice_V1_BackupCodes.self).codes
    }

    func disableTwoFactor(code: String) async throws {
        _ = try await call(.disableTwoFactor, Self.codeRequest(code), as: Cordice_V1_Empty.self)
    }

    func regenerateBackupCodes(code: String) async throws -> [String] {
        try await call(.regenerateBackupCodes, Self.codeRequest(code), as: Cordice_V1_BackupCodes.self).codes
    }

    // MARK: account.* — profile, sessions, privacy, notifications, deletion

    func getMe() async throws -> Cordice_V1_Me {
        try await call(.getMe, Cordice_V1_GetMeRequest())
    }

    /// `nameplateID` / `tagServerID`: layer 15, 0 takes the nameplate / tag off.
    func updateProfile(
        displayName: String? = nil, username: String? = nil, bio: String? = nil, avatarColor: Int32? = nil,
        nameplateID: Int64? = nil, tagServerID: Int64? = nil
    ) async throws -> Cordice_V1_User {
        var r = Cordice_V1_UpdateProfileRequest()
        if let displayName { r.displayName = displayName }
        if let username { r.username = Self.bare(username) }
        if let bio { r.bio = bio }
        if let avatarColor { r.avatarColor = avatarColor }
        if let nameplateID { r.nameplateID = nameplateID }
        if let tagServerID { r.tagServerID = tagServerID }
        return try await call(.updateProfile, r)
    }

    /// Layer 15: the nameplates one can wear (`account.getNameplates`).
    func nameplates() async throws -> [Cordice_V1_Nameplate] {
        try await call(.getNameplates, Cordice_V1_GetNameplatesRequest(), as: Cordice_V1_NameplateList.self).nameplates
    }

    func updateStatus(_ status: Cordice_V1_PresenceStatus) async throws {
        var r = Cordice_V1_UpdateStatusRequest()
        r.status = status
        _ = try await call(.updateStatus, r, as: Cordice_V1_Empty.self)
    }

    func setCustomStatus(emoji: String?, text: String?, expiresAtMs: Int64? = nil) async throws {
        var r = Cordice_V1_SetCustomStatusRequest()
        if let emoji, !emoji.isEmpty { r.emoji = emoji }
        if let text, !text.trimmingCharacters(in: .whitespaces).isEmpty { r.text = text }
        if let expiresAtMs { r.expiresAtMs = expiresAtMs }
        _ = try await call(.setCustomStatus, r, as: Cordice_V1_Empty.self)
    }

    func sessions() async throws -> [Cordice_V1_Session] {
        try await call(.getSessions, Cordice_V1_GetSessionsRequest(), as: Cordice_V1_SessionList.self).sessions
    }

    func resetSession(_ id: Int64) async throws {
        var r = Cordice_V1_ResetSessionRequest()
        r.sessionID = id
        _ = try await call(.resetSession, r, as: Cordice_V1_Empty.self)
    }

    func resetOtherSessions() async throws {
        _ = try await call(.resetOtherSessions, Cordice_V1_ResetOtherSessionsRequest(), as: Cordice_V1_ResetSessionsResult.self)
    }

    func privacy() async throws -> Cordice_V1_PrivacySettings {
        try await call(.getPrivacy, Cordice_V1_GetPrivacyRequest())
    }

    func setPrivacy(_ p: Cordice_V1_PrivacySettings) async throws -> Cordice_V1_PrivacySettings {
        try await call(.setPrivacy, p)
    }

    func notifySettings() async throws -> Cordice_V1_NotifySettings {
        try await call(.getNotifySettings, Cordice_V1_GetNotifySettingsRequest())
    }

    func setNotifySettings(_ n: Cordice_V1_NotifySettings) async throws -> Cordice_V1_NotifySettings {
        try await call(.updateNotifySettings, n)
    }

    func setChatNotify(conversationID: Int64, level: Cordice_V1_NotifyLevel, mutedUntilMs: Int64? = nil) async throws {
        var r = Cordice_V1_SetChatNotifyRequest()
        r.conversationID = conversationID
        r.level = level
        if let mutedUntilMs { r.mutedUntilMs = mutedUntilMs }
        _ = try await call(.setChatNotify, r, as: Cordice_V1_Empty.self)
    }

    func setServerNotify(serverID: Int64, level: Cordice_V1_NotifyLevel? = nil, mutedUntilMs: Int64? = nil) async throws {
        var r = Cordice_V1_SetServerNotifyRequest()
        r.serverID = serverID
        if let level { r.level = level }
        if let mutedUntilMs { r.mutedUntilMs = mutedUntilMs }
        _ = try await call(.setServerNotify, r, as: Cordice_V1_Empty.self)
    }

    func notifyOverrides() async throws -> [Cordice_V1_NotifyOverride] {
        try await call(.getNotifyOverrides, Cordice_V1_GetNotifyOverridesRequest(), as: Cordice_V1_NotifyOverrideList.self).overrides
    }

    func deletionState() async throws -> Cordice_V1_AccountDeletionState {
        try await call(.getDeletion, Cordice_V1_GetDeletionRequest())
    }

    /// Which version of the legal documents is in force and whether I accepted it
    /// (`needsAcceptance` → the consent screen again).
    func termsStatus() async throws -> Cordice_V1_TermsStatus {
        try await call(.getTerms, Cordice_V1_GetTermsRequest())
    }

    @discardableResult
    func acceptTerms(version: String) async throws -> Cordice_V1_TermsStatus {
        var r = Cordice_V1_AcceptTermsRequest()
        r.version = version
        return try await call(.acceptTerms, r)
    }

    func requestDeletionCode() async throws -> Cordice_V1_ActionCodeSent {
        try await call(.requestDeletionCode, Cordice_V1_RequestDeletionCodeRequest())
    }

    func scheduleDeletion(challengeID: Int64, code: String) async throws -> Cordice_V1_AccountDeletion {
        var r = Cordice_V1_ScheduleDeletionRequest()
        r.challengeID = challengeID
        r.code = code
        return try await call(.scheduleDeletion, r)
    }

    func cancelDeletion() async throws {
        _ = try await call(.cancelDeletion, Cordice_V1_CancelDeletionRequest(), as: Cordice_V1_Empty.self)
    }

    /// Changing the phone / e-mail, step 1: the new value. The answer says where the next code went
    /// (`step` = old — the current value, new — the new one, done).
    func startIdentityChange(destination: String) async throws -> Cordice_V1_IdentityChange {
        var r = Cordice_V1_StartIdentityChangeRequest()
        r.destination = destination
        return try await call(.startIdentityChange, r)
    }

    /// The code from the current phone / e-mail.
    func confirmOldIdentity(changeID: Int64, code: String) async throws -> Cordice_V1_IdentityChange {
        var r = Cordice_V1_ConfirmIdentityRequest()
        r.changeID = changeID
        r.code = code
        return try await call(.confirmOldIdentity, r)
    }

    /// The code from the new phone / e-mail; `step` = done when it is saved.
    func confirmNewIdentity(changeID: Int64, code: String) async throws -> Cordice_V1_IdentityChange {
        var r = Cordice_V1_ConfirmIdentityRequest()
        r.changeID = changeID
        r.code = code
        return try await call(.confirmNewIdentity, r)
    }

    func registerAPNs(token: String, sandbox: Bool) async throws {
        try await registerPush(kind: .apns, token: token, sandbox: sandbox)
    }

    /// `.apns` (alerts) or `.apnsVoip` (PushKit: only ringing calls, CallKit rings at once).
    func registerPush(kind: Cordice_V1_PushKind, token: String, sandbox: Bool) async throws {
        var r = Cordice_V1_RegisterPushRequest()
        r.kind = kind
        r.endpoint = token
        r.sandbox = sandbox
        _ = try await call(.registerPush, r, as: Cordice_V1_Empty.self)
    }

    func unregisterPush(token: String) async throws {
        var r = Cordice_V1_UnregisterPushRequest()
        r.endpoint = token
        _ = try await call(.unregisterPush, r, as: Cordice_V1_Empty.self, timeout: 5)
    }

    // MARK: users.*

    func getUser(_ id: Int64) async throws -> Cordice_V1_User {
        var r = Cordice_V1_GetUserRequest()
        r.userID = id
        return try await call(.getUser, r)
    }

    func userByUsername(_ username: String) async throws -> Cordice_V1_User {
        var r = Cordice_V1_GetByUsernameRequest()
        r.username = Self.bare(username)
        return try await call(.getByUsername, r)
    }

    /// At most 100 ids per call; larger lists go out in chunks.
    func presence(_ userIDs: [Int64]) async throws -> [Cordice_V1_UserPresence] {
        var out: [Cordice_V1_UserPresence] = []
        let ids = Array(Set(userIDs))
        for start in stride(from: 0, to: ids.count, by: 100) {
            var r = Cordice_V1_GetPresenceRequest()
            r.userIds = Array(ids[start..<min(ids.count, start + 100)])
            out += try await call(.getPresence, r, as: Cordice_V1_PresenceList.self).presence
        }
        return out
    }

    /// People by the start of their @username or name (≥ 2 characters), contacts first.
    func searchUsers(_ query: String, limit: UInt32 = 20) async throws -> [Cordice_V1_User] {
        var r = Cordice_V1_SearchUsersRequest()
        r.query = Self.bare(query)
        r.limit = limit
        return try await call(.searchUsers, r, as: Cordice_V1_UserList.self).users
    }

    // MARK: contacts.*

    func contacts() async throws -> [Cordice_V1_Contact] {
        try await call(.getContacts, Cordice_V1_GetContactsRequest(), as: Cordice_V1_ContactList.self).contacts
    }

    func friendRequests() async throws -> Cordice_V1_FriendRequests {
        try await call(.getFriendRequests, Cordice_V1_GetFriendRequestsRequest())
    }

    /// Address-book discovery: SHA-256 of E.164 phones / lowercase e-mails (never the raw values).
    func importContacts(hashes: [Data]) async throws -> Cordice_V1_ImportedContacts {
        var r = Cordice_V1_ImportContactsRequest()
        r.hashes = hashes
        return try await call(.importContacts, r)
    }

    func addContact(_ userID: Int64) async throws {
        var r = Cordice_V1_AddContactRequest()
        r.userID = userID
        _ = try await call(.addContact, r, as: Cordice_V1_Empty.self)
    }

    func deleteContacts(_ userIDs: [Int64]) async throws {
        var r = Cordice_V1_DeleteContactsRequest()
        r.userIds = userIDs
        _ = try await call(.deleteContacts, r, as: Cordice_V1_Empty.self)
    }

    func setFavorite(_ userID: Int64, _ favorite: Bool) async throws {
        var r = Cordice_V1_SetFavoriteRequest()
        r.userID = userID
        r.favorite = favorite
        _ = try await call(.setFavorite, r, as: Cordice_V1_Empty.self)
    }

    func mutualFriends(_ userID: Int64) async throws -> [Cordice_V1_User] {
        var r = Cordice_V1_GetMutualFriendsRequest()
        r.userID = userID
        return try await call(.getMutualFriends, r, as: Cordice_V1_UserList.self).users
    }

    func sendFriendRequest(_ userID: Int64) async throws {
        var r = Cordice_V1_SendFriendRequestRequest()
        r.userID = userID
        _ = try await call(.sendFriendRequest, r, as: Cordice_V1_FriendRequest.self)
    }

    func acceptFriendRequest(_ id: Int64) async throws {
        _ = try await call(.acceptFriendRequest, Self.friendAction(id), as: Cordice_V1_FriendRequest.self)
    }

    func declineFriendRequest(_ id: Int64) async throws {
        _ = try await call(.declineFriendRequest, Self.friendAction(id), as: Cordice_V1_FriendRequest.self)
    }

    func cancelFriendRequest(_ id: Int64) async throws {
        _ = try await call(.cancelFriendRequest, Self.friendAction(id), as: Cordice_V1_FriendRequest.self)
    }

    func removeFriend(_ userID: Int64) async throws {
        var r = Cordice_V1_RemoveFriendRequest()
        r.userID = userID
        _ = try await call(.removeFriend, r, as: Cordice_V1_Empty.self)
    }

    func blocked() async throws -> [Cordice_V1_User] {
        try await call(.getBlocked, Cordice_V1_GetBlockedRequest(), as: Cordice_V1_UserList.self).users
    }

    func block(_ userID: Int64) async throws {
        var r = Cordice_V1_BlockRequest()
        r.userID = userID
        _ = try await call(.contactsBlock, r, as: Cordice_V1_Empty.self)
    }

    func unblock(_ userID: Int64) async throws {
        var r = Cordice_V1_BlockRequest()
        r.userID = userID
        _ = try await call(.contactsUnblock, r, as: Cordice_V1_Empty.self)
    }

    // MARK: conversations.*

    func getConversations(before: Int64? = nil, limit: UInt32 = 100) async throws -> Cordice_V1_ConversationList {
        var r = Cordice_V1_GetConversationsRequest()
        if let before { r.before = before }
        r.limit = limit
        return try await call(.getConversations, r)
    }

    func getConversation(_ id: Int64) async throws -> Cordice_V1_Conversation {
        var r = Cordice_V1_GetConversationRequest()
        r.conversationID = id
        return try await call(.getConversation, r)
    }

    func createDm(userID: Int64) async throws -> Cordice_V1_Conversation {
        var r = Cordice_V1_CreateDmRequest()
        r.userID = userID
        return try await call(.createDm, r)
    }

    /// A plain (not end-to-end encrypted) group: no MLS on mobile yet.
    func createGroup(title: String, memberIDs: [Int64]) async throws -> Cordice_V1_Conversation {
        var r = Cordice_V1_CreateGroupRequest()
        r.title = title
        r.memberIds = memberIDs
        r.e2Ee = false
        return try await call(.createGroup, r)
    }

    func editGroup(conversationID: Int64, title: String? = nil, about: String? = nil) async throws -> Cordice_V1_Conversation {
        var r = Cordice_V1_EditGroupRequest()
        r.conversationID = conversationID
        if let title { r.title = title }
        if let about { r.about = about }
        return try await call(.editGroup, r)
    }

    func addGroupMembers(conversationID: Int64, userIDs: [Int64]) async throws {
        var r = Cordice_V1_AddGroupMembersRequest()
        r.conversationID = conversationID
        r.userIds = userIDs
        _ = try await call(.addGroupMembers, r, as: Cordice_V1_Conversation.self)
    }

    func removeGroupMember(conversationID: Int64, userID: Int64) async throws {
        var r = Cordice_V1_RemoveGroupMemberRequest()
        r.conversationID = conversationID
        r.userID = userID
        _ = try await call(.removeGroupMember, r, as: Cordice_V1_Conversation.self)
    }

    func setGroupAdmin(conversationID: Int64, userID: Int64, admin: Bool) async throws {
        var r = Cordice_V1_SetGroupAdminRequest()
        r.conversationID = conversationID
        r.userID = userID
        r.admin = admin
        _ = try await call(.setGroupAdmin, r, as: Cordice_V1_Conversation.self)
    }

    func leaveGroup(conversationID: Int64) async throws {
        var r = Cordice_V1_LeaveGroupRequest()
        r.conversationID = conversationID
        _ = try await call(.leaveGroup, r, as: Cordice_V1_Empty.self)
    }

    func clearHistory(conversationID: Int64, forEveryone: Bool) async throws {
        var r = Cordice_V1_ClearHistoryRequest()
        r.conversationID = conversationID
        r.forEveryone = forEveryone
        _ = try await call(.clearHistory, r, as: Cordice_V1_Empty.self)
    }

    func setNoForwards(conversationID: Int64, enabled: Bool) async throws {
        var r = Cordice_V1_SetNoForwardsRequest()
        r.conversationID = conversationID
        r.enabled = enabled
        _ = try await call(.setNoForwards, r, as: Cordice_V1_Conversation.self)
    }

    /// Layer 11: auto-delete (`ttlSeconds`, 0 — off) and/or history for new members (groups).
    @discardableResult
    func setChatOptions(conversationID: Int64, messageTTL: Int? = nil, historyForNew: Bool? = nil) async throws -> Cordice_V1_Conversation {
        var r = Cordice_V1_SetChatOptionsRequest()
        r.conversationID = conversationID
        if let messageTTL { r.messageTtlSeconds = Int32(messageTTL) }
        if let historyForNew { r.historyForNew = historyForNew }
        return try await call(.setChatOptions, r, as: Cordice_V1_Conversation.self)
    }

    func readHistory(conversationID: Int64, maxID: Int64) async throws {
        var r = Cordice_V1_ReadHistoryRequest()
        r.conversationID = conversationID
        r.maxID = maxID
        _ = try await call(.readHistory, r, as: Cordice_V1_ReadState.self)
    }

    func setTyping(conversationID: Int64, action: Cordice_V1_TypingAction = .typing) async throws {
        var r = Cordice_V1_SetTypingRequest()
        r.conversationID = conversationID
        r.action = action
        _ = try await call(.setTyping, r, as: Cordice_V1_Empty.self)
    }

    /// «Избранное»: the DM with myself.
    func savedMessages(myUserID: Int64) async throws -> Cordice_V1_Conversation {
        try await createDm(userID: myUserID)
    }

    // MARK: messages.*

    /// A page of history, oldest → newest; the newest page without `before`. With
    /// `threadRootID` — that thread's replies.
    func getHistory(conversationID: Int64, before: Int64? = nil, around: Int64? = nil, threadRootID: Int64? = nil, limit: UInt32 = 50) async throws -> Cordice_V1_MessagePage {
        var r = Cordice_V1_GetHistoryRequest()
        r.conversationID = conversationID
        if let before { r.before = before }
        if let around { r.around = around }
        if let threadRootID { r.threadRootID = threadRootID }
        r.limit = limit
        return try await call(.getHistory, r)
    }

    func sendMessage(conversationID: Int64, body: String, replyToID: Int64?, nonce: String) async throws -> Cordice_V1_Message {
        try await send(conversationID: conversationID, body: body, nonce: nonce, replyToID: replyToID)
    }

    /// Everything `messages.send` takes: text, structured content (poll), media, «без звука»,
    /// a thread, a story reply. `nonce` makes a retry safe (the server answers with the same message).
    func send(
        conversationID: Int64,
        body: String? = nil,
        contentJSON: String? = nil,
        media: Cordice_V1_InputMedia? = nil,
        nonce: String,
        replyToID: Int64? = nil,
        silent: Bool = false,
        threadRootID: Int64? = nil,
        storyReply: Cordice_V1_StoryRef? = nil,
        extraReplyIDs: [Int64] = []
    ) async throws -> Cordice_V1_Message {
        var r = Cordice_V1_SendMessageRequest()
        r.conversationID = conversationID
        if let body, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { r.body = body }
        if let contentJSON { r.contentJson = contentJSON }
        if let media { r.media = media }
        r.nonce = nonce
        if let replyToID, replyToID > 0 {
            r.replyToID = replyToID
            // Layer 19: the other messages answered at once.
            r.extraReplyIds = extraReplyIDs.filter { $0 > 0 }
        }
        r.silent = silent
        if let threadRootID { r.threadRootID = threadRootID }
        if let storyReply { r.storyReply = storyReply }
        return try await call(.send, r)
    }

    /// Layer 20: 2–10 photos and videos in one message.
    func sendAlbum(conversationID: Int64, items: [Cordice_V1_InputMedia], caption: String?, nonce: String, replyToID: Int64?) async throws -> Cordice_V1_Message {
        var r = Cordice_V1_SendMessageRequest()
        r.conversationID = conversationID
        r.album = items
        if let caption, !caption.isEmpty { r.body = caption }
        r.nonce = nonce
        if let replyToID, replyToID > 0 { r.replyToID = replyToID }
        return try await call(.send, r)
    }

    /// Layer 20: the album from now on (kept photos by file id, new uploads) and its caption.
    func editAlbum(conversationID: Int64, messageID: Int64, items: [Cordice_V1_InputMedia], caption: String) async throws -> Cordice_V1_Message {
        var r = Cordice_V1_EditMessageRequest()
        r.conversationID = conversationID
        r.messageID = messageID
        r.body = caption
        r.album = items
        r.setAlbum = true
        return try await call(.edit, r)
    }

    func editMessage(conversationID: Int64, messageID: Int64, body: String) async throws -> Cordice_V1_Message {
        var r = Cordice_V1_EditMessageRequest()
        r.conversationID = conversationID
        r.messageID = messageID
        r.body = body
        return try await call(.edit, r)
    }

    func deleteMessage(conversationID: Int64, messageID: Int64, forEveryone: Bool) async throws {
        var r = Cordice_V1_DeleteMessageRequest()
        r.conversationID = conversationID
        r.messageID = messageID
        r.scope = forEveryone ? .all : .me
        _ = try await call(.delete, r, as: Cordice_V1_Empty.self)
    }

    func react(conversationID: Int64, messageID: Int64, emoji: String, remove: Bool) async throws {
        var r = Cordice_V1_ReactRequest()
        r.conversationID = conversationID
        r.messageID = messageID
        r.emoji = emoji
        r.remove = remove
        _ = try await call(.react, r, as: Cordice_V1_Empty.self)
    }

    /// Who reacted to a message, newest first.
    func reactions(conversationID: Int64, messageID: Int64, emoji: String? = nil) async throws -> [Cordice_V1_ReactionUser] {
        var r = Cordice_V1_GetReactionsRequest()
        r.conversationID = conversationID
        r.messageID = messageID
        if let emoji { r.emoji = emoji }
        return try await call(.getReactions, r, as: Cordice_V1_ReactionUserList.self).reactions
    }

    func pin(conversationID: Int64, messageID: Int64, unpin: Bool = false) async throws {
        var r = Cordice_V1_PinMessageRequest()
        r.conversationID = conversationID
        r.messageID = messageID
        r.unpin = unpin
        _ = try await call(.messagesPin, r, as: Cordice_V1_Empty.self)
    }

    /// Layer 18: my important-posts rule of a muted chat (empty = none).
    func importantRule(conversationID: Int64) async throws -> ImportantRule {
        var r = Cordice_V1_GetImportantRuleRequest()
        r.conversationID = conversationID
        let rule = try await call(.getImportantRule, r, as: Cordice_V1_ImportantRule.self)
        return ImportantRule(keywords: rule.keywords, kinds: rule.kinds)
    }

    /// An empty rule removes it.
    func setImportantRule(conversationID: Int64, _ rule: ImportantRule) async throws {
        var r = Cordice_V1_ImportantRule()
        r.conversationID = conversationID
        r.keywords = rule.keywords
        r.kinds = rule.kinds
        _ = try await call(.setImportantRule, r, as: Cordice_V1_Empty.self)
    }

    /// Unread posts that matched the rule, oldest first.
    func importantIDs(conversationID: Int64) async throws -> [Int64] {
        var r = Cordice_V1_GetImportantIdsRequest()
        r.conversationID = conversationID
        return try await call(.getImportantIds, r, as: Cordice_V1_ImportantIds.self).messageIds
    }

    /// Layer 17: a voice or video message as text; the first ask starts the job (`.pending` until it's done).
    func voiceTranscript(conversationID: Int64, messageID: Int64) async throws -> Cordice_V1_VoiceTranscript {
        var r = Cordice_V1_VoiceMessageRef()
        r.conversationID = conversationID
        r.messageID = messageID
        return try await call(.getVoiceTranscript, r, as: Cordice_V1_VoiceTranscript.self)
    }

    func voiceSummary(conversationID: Int64, messageID: Int64) async throws -> Cordice_V1_VoiceSummary {
        var r = Cordice_V1_VoiceMessageRef()
        r.conversationID = conversationID
        r.messageID = messageID
        return try await call(.getVoiceSummary, r, as: Cordice_V1_VoiceSummary.self)
    }

    func pinned(conversationID: Int64) async throws -> [Cordice_V1_Message] {
        var r = Cordice_V1_GetPinnedRequest()
        r.conversationID = conversationID
        return try await call(.messagesGetPinned, r, as: Cordice_V1_MessagePage.self).messages
    }

    /// Forwards `ids` (sent in id order); `dropAuthor` hides «переслано от».
    /// `albumIndex`: layer 20, only this photo of an album (one message).
    func forward(from: Int64, ids: [Int64], to: Int64, dropAuthor: Bool = false, albumIndex: Int? = nil) async throws {
        var r = Cordice_V1_ForwardMessagesRequest()
        r.fromConversationID = from
        r.messageIds = ids.sorted()
        r.toConversationID = to
        r.dropAuthor = dropAuthor
        if let albumIndex { r.albumIndex = Int32(albumIndex) }
        _ = try await call(.messagesForward, r, as: Cordice_V1_MessageList.self)
    }

    /// `messages.search` in one chat (`conversationID`) or across a server (`serverID`).
    func searchMessages(
        conversationID: Int64? = nil, serverID: Int64? = nil, query: String? = nil,
        hasMention: Bool = false, hasFile: Bool = false, hasLink: Bool = false,
        fromUserID: Int64? = nil, offsetID: Int64? = nil, limit: UInt32 = 25
    ) async throws -> Cordice_V1_MessageSearchResult {
        var r = Cordice_V1_SearchMessagesRequest()
        if let conversationID { r.conversationID = conversationID }
        if let serverID { r.serverID = serverID }
        if let query, !query.trimmingCharacters(in: .whitespaces).isEmpty { r.query = query }
        r.hasMention_p = hasMention
        r.hasFile_p = hasFile
        r.hasLink_p = hasLink
        if let fromUserID { r.fromUserID = fromUserID }
        if let offsetID { r.offsetID = offsetID }
        r.limit = limit
        return try await call(.searchMessages, r)
    }

    /// Messages in every chat and readable channel, optionally of one media kind (and one author:
    /// «Недавно отправленные файлы» of the attach sheet).
    func searchEverywhere(_ query: String?, mediaKind: Cordice_V1_SearchMediaKind = .unspecified, fromUserID: Int64? = nil, limit: UInt32 = 30) async throws -> Cordice_V1_MessageSearchResult {
        var r = Cordice_V1_SearchMessagesRequest()
        r.everywhere = true
        if let fromUserID { r.fromUserID = fromUserID }
        if let query, !query.trimmingCharacters(in: .whitespaces).isEmpty { r.query = query.trimmingCharacters(in: .whitespaces) }
        r.mediaKind = mediaKind
        r.limit = limit
        return try await call(.searchMessages, r)
    }

    func schedule(conversationID: Int64, body: String?, sendAtMs: Int64, replyToID: Int64? = nil, silent: Bool = false, contentJSON: String? = nil) async throws -> Cordice_V1_ScheduledMessage {
        var r = Cordice_V1_ScheduleMessageRequest()
        r.conversationID = conversationID
        if let body, !body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { r.body = body }
        if let contentJSON { r.contentJson = contentJSON }
        if let replyToID { r.replyToID = replyToID }
        r.silent = silent
        r.sendAtMs = sendAtMs
        return try await call(.messagesSchedule, r)
    }

    func scheduled(conversationID: Int64) async throws -> [Cordice_V1_ScheduledMessage] {
        var r = Cordice_V1_GetScheduledRequest()
        r.conversationID = conversationID
        return try await call(.getScheduled, r, as: Cordice_V1_ScheduledMessageList.self).messages
    }

    func editScheduled(id: Int64, body: String? = nil, sendAtMs: Int64? = nil) async throws -> Cordice_V1_ScheduledMessage {
        var r = Cordice_V1_EditScheduledRequest()
        r.id = id
        if let body { r.body = body }
        if let sendAtMs { r.sendAtMs = sendAtMs }
        return try await call(.editScheduled, r)
    }

    func deleteScheduled(_ ids: [Int64]) async throws {
        var r = Cordice_V1_DeleteScheduledRequest()
        r.ids = ids
        _ = try await call(.deleteScheduled, r, as: Cordice_V1_Empty.self)
    }

    func sendScheduledNow(_ id: Int64) async throws {
        var r = Cordice_V1_SendScheduledNowRequest()
        r.id = id
        _ = try await call(.sendScheduledNow, r, as: Cordice_V1_Message.self)
    }

    func setReminder(conversationID: Int64, messageID: Int64, atMs: Int64, note: String? = nil) async throws -> Cordice_V1_Reminder {
        var r = Cordice_V1_SetReminderRequest()
        r.conversationID = conversationID
        r.messageID = messageID
        r.remindAtMs = atMs
        if let note, !note.trimmingCharacters(in: .whitespaces).isEmpty { r.note = note }
        return try await call(.setReminder, r)
    }

    func reminders() async throws -> [Cordice_V1_Reminder] {
        try await call(.getReminders, Cordice_V1_GetRemindersRequest(), as: Cordice_V1_ReminderList.self).reminders
    }

    func deleteReminder(_ id: Int64) async throws {
        var r = Cordice_V1_DeleteReminderRequest()
        r.id = id
        _ = try await call(.deleteReminder, r, as: Cordice_V1_Empty.self)
    }

    func votePoll(conversationID: Int64, messageID: Int64, options: [Int32]) async throws -> Cordice_V1_Message {
        var r = Cordice_V1_VotePollRequest()
        r.conversationID = conversationID
        r.messageID = messageID
        r.options = options
        return try await call(.votePoll, r)
    }

    func closePoll(conversationID: Int64, messageID: Int64) async throws -> Cordice_V1_Message {
        var r = Cordice_V1_ClosePollRequest()
        r.conversationID = conversationID
        r.messageID = messageID
        return try await call(.closePoll, r)
    }

    func pollVoters(conversationID: Int64, messageID: Int64, option: Int32) async throws -> [Cordice_V1_User] {
        var r = Cordice_V1_GetPollVotersRequest()
        r.conversationID = conversationID
        r.messageID = messageID
        r.option = option
        return try await call(.getPollVoters, r, as: Cordice_V1_UserList.self).users
    }

    /// «Ко мне»: mentions, replies and reactions to my messages across everything.
    func inbox(beforeMs: Int64? = nil, limit: UInt32 = 50) async throws -> Cordice_V1_Inbox {
        var r = Cordice_V1_GetInboxRequest()
        if let beforeMs { r.beforeMs = beforeMs }
        r.limit = limit
        return try await call(.getInbox, r)
    }

    func markInboxRead() async throws {
        _ = try await call(.markInboxRead, Cordice_V1_MarkInboxReadRequest(), as: Cordice_V1_Empty.self)
    }

    func threads(conversationID: Int64, archived: Bool = false) async throws -> [Cordice_V1_Message] {
        var r = Cordice_V1_GetThreadsRequest()
        r.conversationID = conversationID
        r.archived = archived
        return try await call(.getThreads, r, as: Cordice_V1_MessageList.self).messages
    }

    func startThread(conversationID: Int64, messageID: Int64, title: String) async throws -> Cordice_V1_Message {
        var r = Cordice_V1_StartThreadRequest()
        r.conversationID = conversationID
        r.messageID = messageID
        r.title = title
        return try await call(.startThread, r)
    }

    func editThread(conversationID: Int64, rootID: Int64, title: String? = nil, archived: Bool? = nil) async throws -> Cordice_V1_Message {
        var r = Cordice_V1_EditThreadRequest()
        r.conversationID = conversationID
        r.rootID = rootID
        if let title { r.title = title }
        if let archived { r.archived = archived }
        return try await call(.editThread, r)
    }

    // MARK: moderation.*

    /// Reports a person (or one of their messages) to Cordice staff.
    func report(reason: Cordice_V1_ReportReason, userID: Int64? = nil, conversationID: Int64? = nil, messageID: Int64? = nil, serverID: Int64? = nil, details: String? = nil) async throws {
        var r = Cordice_V1_ReportRequest()
        if let messageID, let conversationID {
            var t = Cordice_V1_ReportTargetMessage()
            t.conversationID = conversationID
            t.messageID = messageID
            r.message = t
        } else if let userID {
            var t = Cordice_V1_ReportTargetUser()
            t.userID = userID
            r.user = t
        } else if let serverID {
            var t = Cordice_V1_ReportTargetServer()
            t.serverID = serverID
            r.server = t
        } else if let conversationID {
            // Layer 21: a whole group, broadcast or server channel.
            var t = Cordice_V1_ReportTargetConversation()
            t.conversationID = conversationID
            r.conversation = t
        }
        r.reason = reason
        if let details, !details.trimmingCharacters(in: .whitespaces).isEmpty { r.details = details }
        _ = try await call(.moderationReport, r, as: Cordice_V1_AbuseReport.self)
    }

    // MARK: content.* (layer 21)

    func contentSettings() async throws -> Cordice_V1_ContentSettings {
        try await call(.getSettings, Cordice_V1_GetContentSettingsRequest())
    }

    /// «Мне есть 18»: kept on the account. (Showing «18+» spaces in this app is turned on only on the
    /// web or desktop: `content.setSettings` from iOS is refused — App Store 1.2.)
    func confirmAdult() async throws -> Cordice_V1_ContentSettings {
        try await call(.confirmAdult, Cordice_V1_ConfirmAdultRequest())
    }

    /// Owners mark a server or a channel / group / broadcast «18+».
    func setAgeRestricted(_ on: Bool, serverID: Int64? = nil, conversationID: Int64? = nil) async throws {
        var r = Cordice_V1_SetAgeRestrictedRequest()
        if let serverID { r.serverID = serverID } else if let conversationID { r.conversationID = conversationID }
        r.ageRestricted = on
        _ = try await call(.setAgeRestricted, r, as: Cordice_V1_Empty.self)
    }

    // MARK: upload.*

    func initUpload(_ r: Cordice_V1_InitUploadRequest) async throws -> Cordice_V1_UploadSession {
        try await call(.initUpload, r)
    }

    func partURLs(fileID: Int64, parts: [(index: UInt32, sha256: Data)]) async throws -> [Cordice_V1_PresignedPart] {
        try await partURLs(fileID: fileID, checksums: parts.map { p in
            var c = Cordice_V1_PartChecksum()
            c.index = p.index
            c.sha256 = p.sha256
            return c
        })
    }

    /// Streaming uploads: a checksum may carry the length of a short last part (`size`).
    func partURLs(fileID: Int64, checksums: [Cordice_V1_PartChecksum]) async throws -> [Cordice_V1_PresignedPart] {
        var r = Cordice_V1_GetPartUrlsRequest()
        r.fileID = fileID
        r.parts = checksums
        return try await call(.getPartUrls, r, as: Cordice_V1_PartUrls.self).parts
    }

    /// Which parts storage really holds (`stored`): what a resumed upload must still send.
    func uploadStatus(fileID: Int64) async throws -> Cordice_V1_UploadStatus {
        var r = Cordice_V1_GetUploadStatusRequest()
        r.fileID = fileID
        return try await call(.getUploadStatus, r)
    }

    /// `size`: streaming uploads — the final size.
    func completeUpload(fileID: Int64, digests: [Data], size: Int64? = nil) async throws -> Cordice_V1_UploadedFile {
        var r = Cordice_V1_CompleteUploadRequest()
        r.fileID = fileID
        r.partSha256 = digests
        if let size { r.size = size }
        return try await call(.completeUpload, r)
    }

    /// A short-lived download URL for a file reference.
    func fileURL(fileID: Int64, reference: Data) async throws -> URL? {
        try await fileLink(fileID: fileID, reference: reference).url
    }

    /// A short-lived download URL for a file or (layer 22) one of its server-made copies
    /// (`variant` "m" / "x" / "y" / "w" / "q480" / "q720", same reference). `variant` in the result
    /// is what the server actually returns: nil = the original (also from a server that does not
    /// know variants), so compare it before using the bytes as the copy asked for.
    func fileLink(fileID: Int64, reference: Data, variant: String? = nil) async throws -> (url: URL?, variant: String?) {
        var r = Cordice_V1_GetFileRequest()
        r.fileID = fileID
        r.fileReference = reference
        r.partCount = 0
        if let variant { r.variant = variant }
        let d = try await call(.getFile, r, as: Cordice_V1_FileDownload.self)
        let url = d.hasURL ? URL(string: d.url) : nil
        return (url, d.hasVariant && !d.variant.isEmpty ? d.variant : nil)
    }

    // MARK: servers.* / channels.* / roles.*

    func getServers() async throws -> [Cordice_V1_Server] {
        try await call(.getServers, Cordice_V1_GetServersRequest(), as: Cordice_V1_ServerList.self).servers
    }

    func getServer(_ id: Int64) async throws -> Cordice_V1_ServerFull {
        var r = Cordice_V1_GetServerRequest()
        r.serverID = id
        return try await call(.getServer, r)
    }

    func createServer(name: String, template: Cordice_V1_ServerTemplate = .blank, isPublic: Bool = false, color: Int32? = nil) async throws -> Cordice_V1_ServerFull {
        var r = Cordice_V1_CreateServerRequest()
        r.name = name
        r.template = template
        r.isPublic = isPublic
        if let color { r.avatarColor = color }
        return try await call(.createServer, r)
    }

    /// `tag` / `tagBadge`: layer 15, empty strings remove the tag.
    func updateServer(
        _ id: Int64, name: String? = nil, description: String? = nil, color: Int32? = nil, isPublic: Bool? = nil,
        tag: String? = nil, tagBadge: String? = nil
    ) async throws -> Cordice_V1_Server {
        var r = Cordice_V1_UpdateServerRequest()
        r.serverID = id
        if let name { r.name = name }
        if let description { r.description_p = description }
        if let color { r.avatarColor = color }
        if let isPublic { r.isPublic = isPublic }
        if let tag { r.tag = tag }
        if let tagBadge { r.tagBadge = tagBadge }
        return try await call(.updateServer, r)
    }

    func deleteServer(_ id: Int64) async throws {
        var r = Cordice_V1_DeleteServerRequest()
        r.serverID = id
        _ = try await call(.deleteServer, r, as: Cordice_V1_Empty.self)
    }

    func transferOwnership(serverID: Int64, to userID: Int64) async throws {
        var r = Cordice_V1_TransferOwnershipRequest()
        r.serverID = serverID
        r.userID = userID
        _ = try await call(.transferOwnership, r, as: Cordice_V1_Server.self)
    }

    func searchPublicServers(_ query: String?, limit: UInt32 = 20) async throws -> [Cordice_V1_ServerPreview] {
        var r = Cordice_V1_SearchPublicServersRequest()
        if let query, !query.trimmingCharacters(in: .whitespaces).isEmpty { r.query = query.trimmingCharacters(in: .whitespaces) }
        r.limit = limit
        return try await call(.searchPublic, r, as: Cordice_V1_ServerPreviewList.self).servers
    }

    func joinPublicServer(_ id: Int64) async throws -> Cordice_V1_Server {
        var r = Cordice_V1_GetServerRequest()
        r.serverID = id
        return try await call(.joinPublic, r)
    }

    func setNickname(serverID: Int64, userID: Int64, nick: String?) async throws {
        var r = Cordice_V1_SetNicknameRequest()
        r.serverID = serverID
        r.userID = userID
        if let nick, !nick.trimmingCharacters(in: .whitespaces).isEmpty { r.nick = nick }
        _ = try await call(.setNickname, r, as: Cordice_V1_ServerMember.self)
    }

    func channels(serverID: Int64) async throws -> Cordice_V1_ChannelList {
        var r = Cordice_V1_GetChannelsRequest()
        r.serverID = serverID
        return try await call(.getChannels, r)
    }

    func createChannel(serverID: Int64, name: String, type: Cordice_V1_ChannelType, categoryID: Int64? = nil, topic: String? = nil, isPrivate: Bool = false) async throws -> Cordice_V1_Channel {
        var r = Cordice_V1_CreateChannelRequest()
        r.serverID = serverID
        r.name = name
        r.type = type
        if let categoryID { r.categoryID = categoryID }
        if let topic, !topic.isEmpty { r.topic = topic }
        r.`private` = isPrivate
        return try await call(.createChannel, r)
    }

    func updateChannel(serverID: Int64, channelID: Int64, name: String? = nil, topic: String? = nil, slowmodeSeconds: Int32? = nil, categoryID: Int64? = nil) async throws -> Cordice_V1_Channel {
        var r = Cordice_V1_UpdateChannelRequest()
        r.serverID = serverID
        r.channelID = channelID
        if let name { r.name = name }
        if let topic { r.topic = topic }
        if let slowmodeSeconds { r.slowmodeSeconds = slowmodeSeconds }
        if let categoryID { r.categoryID = categoryID }
        return try await call(.updateChannel, r)
    }

    func deleteChannel(serverID: Int64, channelID: Int64) async throws {
        var r = Cordice_V1_DeleteChannelRequest()
        r.serverID = serverID
        r.channelID = channelID
        _ = try await call(.deleteChannel, r, as: Cordice_V1_Empty.self)
    }

    func createCategory(serverID: Int64, name: String) async throws -> Cordice_V1_Category {
        var r = Cordice_V1_CreateCategoryRequest()
        r.serverID = serverID
        r.name = name
        return try await call(.createCategory, r)
    }

    func roles(serverID: Int64) async throws -> [Cordice_V1_Role] {
        var r = Cordice_V1_GetRolesRequest()
        r.serverID = serverID
        return try await call(.getRoles, r, as: Cordice_V1_RoleList.self).roles
    }

    func createRole(serverID: Int64, name: String, color: Int32? = nil, color2: Int32? = nil, permissions: UInt64? = nil) async throws -> Cordice_V1_Role {
        var r = Cordice_V1_CreateRoleRequest()
        r.serverID = serverID
        r.name = name
        if let color { r.color = color }
        if let color2 { r.color2 = color2 }
        if let permissions { r.permissions = permissions }
        return try await call(.createRole, r)
    }

    /// `color2`: layer 15, the gradient's second colour (0 — back to one colour).
    func updateRole(
        serverID: Int64, roleID: Int64, name: String? = nil, color: Int32? = nil, color2: Int32? = nil,
        hoist: Bool? = nil, mentionable: Bool? = nil, permissions: UInt64? = nil
    ) async throws -> Cordice_V1_Role {
        var r = Cordice_V1_UpdateRoleRequest()
        r.serverID = serverID
        r.roleID = roleID
        if let name { r.name = name }
        if let color { r.color = color }
        if let color2 { r.color2 = color2 }
        if let hoist { r.hoist = hoist }
        if let mentionable { r.mentionable = mentionable }
        if let permissions { r.permissions = permissions }
        return try await call(.updateRole, r)
    }

    func deleteRole(serverID: Int64, roleID: Int64) async throws {
        var r = Cordice_V1_DeleteRoleRequest()
        r.serverID = serverID
        r.roleID = roleID
        _ = try await call(.deleteRole, r, as: Cordice_V1_Empty.self)
    }

    // MARK: members.* / invites.*

    func members(serverID: Int64, after: Int64? = nil, limit: UInt32 = 200) async throws -> Cordice_V1_ServerMemberList {
        var r = Cordice_V1_GetMembersRequest()
        r.serverID = serverID
        if let after { r.after = after }
        r.limit = limit
        return try await call(.getMembers, r)
    }

    func setMemberRole(serverID: Int64, userID: Int64, roleID: Int64, on: Bool) async throws {
        var r = Cordice_V1_MemberRoleRequest()
        r.serverID = serverID
        r.userID = userID
        r.roleID = roleID
        _ = try await call(on ? .addRole : .removeRole, r, as: Cordice_V1_Empty.self)
    }

    func kick(serverID: Int64, userID: Int64) async throws {
        var r = Cordice_V1_KickMemberRequest()
        r.serverID = serverID
        r.userID = userID
        _ = try await call(.membersKick, r, as: Cordice_V1_Empty.self)
    }

    func ban(serverID: Int64, userID: Int64, reason: String?) async throws {
        var r = Cordice_V1_BanMemberRequest()
        r.serverID = serverID
        r.userID = userID
        if let reason, !reason.trimmingCharacters(in: .whitespaces).isEmpty { r.reason = reason }
        _ = try await call(.membersBan, r, as: Cordice_V1_Empty.self)
    }

    func unban(serverID: Int64, userID: Int64) async throws {
        var r = Cordice_V1_UnbanMemberRequest()
        r.serverID = serverID
        r.userID = userID
        _ = try await call(.membersUnban, r, as: Cordice_V1_Empty.self)
    }

    func bans(serverID: Int64) async throws -> [Cordice_V1_ServerBan] {
        var r = Cordice_V1_GetBansRequest()
        r.serverID = serverID
        return try await call(.getBans, r, as: Cordice_V1_ServerBanList.self).bans
    }

    /// `untilMs` nil lifts the time-out.
    func timeout(serverID: Int64, userID: Int64, untilMs: Int64?) async throws -> Cordice_V1_ServerMember {
        var r = Cordice_V1_TimeoutMemberRequest()
        r.serverID = serverID
        r.userID = userID
        if let untilMs { r.untilMs = untilMs }
        return try await call(.membersTimeout, r)
    }

    func leaveServer(_ serverID: Int64) async throws {
        var r = Cordice_V1_LeaveServerRequest()
        r.serverID = serverID
        _ = try await call(.membersLeave, r, as: Cordice_V1_Empty.self)
    }

    func checkInvite(_ code: String) async throws -> Cordice_V1_InvitePreview {
        var r = Cordice_V1_CheckInviteRequest()
        r.code = code
        return try await call(.invitesCheck, r)
    }

    func acceptInvite(_ code: String) async throws -> Cordice_V1_Server {
        var r = Cordice_V1_AcceptInviteRequest()
        r.code = code
        return try await call(.invitesAccept, r)
    }

    func createInvite(serverID: Int64, maxAgeSec: UInt32? = 7 * 86400, maxUses: Int32? = nil) async throws -> Cordice_V1_Invite {
        var r = Cordice_V1_CreateInviteRequest()
        r.serverID = serverID
        if let maxAgeSec { r.maxAgeSec = maxAgeSec }
        if let maxUses { r.maxUses = maxUses }
        return try await call(.invitesCreate, r)
    }

    func invites(serverID: Int64) async throws -> [Cordice_V1_Invite] {
        var r = Cordice_V1_GetInvitesRequest()
        r.serverID = serverID
        return try await call(.getInvites, r, as: Cordice_V1_InviteList.self).invites
    }

    func revokeInvite(serverID: Int64, code: String) async throws {
        var r = Cordice_V1_RevokeInviteRequest()
        r.serverID = serverID
        r.code = code
        _ = try await call(.invitesRevoke, r, as: Cordice_V1_Empty.self)
    }

    /// A path from `CordiceLinks.path(of:)` — `alina`, `+code`, `i/code`, `news/42`, `m/code` —
    /// → what it points to.
    func resolveLink(_ path: String) async throws -> Cordice_V1_LinkTarget {
        var r = Cordice_V1_ResolveLinkRequest()
        r.path = path
        return try await call(.linksResolve, r)
    }

    // MARK: calls.* / voice.*

    func startCall(conversationID: Int64, video: Bool) async throws -> Cordice_V1_Call {
        var r = Cordice_V1_StartCallRequest()
        r.conversationID = conversationID
        r.video = video
        return try await call(.callsStart, r)
    }

    func acceptCall(_ id: Int64) async throws -> Cordice_V1_Call {
        try await call(.callsAccept, Self.callID(id))
    }

    func declineCall(_ id: Int64) async throws -> Cordice_V1_Call {
        try await call(.callsDecline, Self.callID(id))
    }

    func hangupCall(_ id: Int64) async throws -> Cordice_V1_Call {
        try await call(.callsHangup, Self.callID(id))
    }

    func activeCalls() async throws -> [Cordice_V1_Call] {
        try await call(.getActive, Cordice_V1_GetActiveCallsRequest(), as: Cordice_V1_CallList.self).calls
    }

    /// All or missed only, newest first; `missedUnseen` for the tab badge.
    func callHistory(missedOnly: Bool = false, beforeMs: Int64? = nil, limit: UInt32 = 50) async throws -> Cordice_V1_CallHistory {
        var r = Cordice_V1_GetCallHistoryRequest()
        r.missedOnly = missedOnly
        if let beforeMs { r.beforeMs = beforeMs }
        r.limit = limit
        return try await call(.callsGetHistory, r)
    }

    func markCallHistorySeen() async throws {
        _ = try await call(.markHistorySeen, Cordice_V1_MarkCallHistorySeenRequest(), as: Cordice_V1_Empty.self)
    }

    /// Every call is end-to-end encrypted: the request says which protocol this client speaks
    /// (`cordice-call-v1`); without it the server answers CLIENT_UPGRADE_REQUIRED.
    func voiceToken(conversationID: Int64) async throws -> Cordice_V1_VoiceToken {
        var r = Cordice_V1_GetVoiceTokenRequest()
        r.conversationID = conversationID
        r.e2EeVersion = CallCrypto.version
        return try await call(.getToken, r)
    }

    /// Calls E2EE: my ephemeral X25519 key for the call I just joined (after `voice.join`).
    func publishCallKey(conversationID: Int64, pubkey: Data) async throws {
        var r = Cordice_V1_PublishCallKeyRequest()
        r.conversationID = conversationID
        r.pubkey = pubkey
        _ = try await call(.publishCallKey, r, as: Cordice_V1_Empty.self)
    }

    /// Calls E2EE: the key leader hands the key of `epoch` to the others, each wrapped for them.
    func sendKeyShares(conversationID: Int64, epoch: UInt32, shares: [CallShareOut]) async throws {
        var r = Cordice_V1_SendKeySharesRequest()
        r.conversationID = conversationID
        r.epoch = epoch
        r.shares = shares.map { s in
            var share = Cordice_V1_CallKeyShare()
            share.userID = s.userID
            share.recipientPubkey = s.recipientPubkey
            share.blob = s.blob
            return share
        }
        _ = try await call(.sendKeyShares, r, as: Cordice_V1_Empty.self)
    }

    func voiceJoin(conversationID: Int64, selfMute: Bool, selfDeaf: Bool) async throws -> Cordice_V1_VoiceState {
        var r = Cordice_V1_JoinVoiceRequest()
        r.conversationID = conversationID
        r.selfMute = selfMute
        r.selfDeaf = selfDeaf
        return try await call(.voiceJoin, r)
    }

    func voiceLeave() async throws {
        _ = try await call(.voiceLeave, Cordice_V1_LeaveVoiceRequest(), as: Cordice_V1_Empty.self)
    }

    func voiceUpdate(selfMute: Bool? = nil, selfDeaf: Bool? = nil, video: Bool? = nil, streaming: Bool? = nil) async throws {
        var r = Cordice_V1_UpdateVoiceStateRequest()
        if let selfMute { r.selfMute = selfMute }
        if let selfDeaf { r.selfDeaf = selfDeaf }
        if let video { r.video = video }
        if let streaming { r.streaming = streaming }
        _ = try await call(.updateState, r, as: Cordice_V1_VoiceState.self)
    }

    /// Who is in voice: a whole server, or one room / call.
    func voiceStates(serverID: Int64? = nil, conversationID: Int64? = nil) async throws -> [Cordice_V1_VoiceState] {
        var r = Cordice_V1_GetVoiceStatesRequest()
        if let serverID { r.serverID = serverID }
        if let conversationID { r.conversationID = conversationID }
        return try await call(.getStates, r, as: Cordice_V1_VoiceStateList.self).states
    }

    // MARK: stories.*

    func storiesFeed() async throws -> [Cordice_V1_UserStories] {
        try await call(.getFeed, Cordice_V1_GetStoriesFeedRequest(), as: Cordice_V1_StoriesFeed.self).users
    }

    func userStories(_ userID: Int64) async throws -> Cordice_V1_UserStories {
        var r = Cordice_V1_GetUserStoriesRequest()
        r.userID = userID
        return try await call(.getUserStories, r)
    }

    func postStory(media: Cordice_V1_InputMedia, caption: String?, audience: Cordice_V1_StoryAudience, periodHours: Int32 = 24, selected: [Int64] = []) async throws -> Cordice_V1_Story {
        var r = Cordice_V1_PostStoryRequest()
        r.media = media
        if let caption, !caption.trimmingCharacters(in: .whitespaces).isEmpty { r.caption = caption }
        r.audience = audience
        if audience == .selected { r.selectedUserIds = selected }
        r.periodHours = periodHours
        return try await call(.storiesPost, r)
    }

    func markStoriesViewed(_ ids: [Int64]) async throws {
        var r = Cordice_V1_MarkStoriesViewedRequest()
        r.storyIds = ids
        _ = try await call(.markViewed, r, as: Cordice_V1_Empty.self)
    }

    func storyViewers(_ storyID: Int64) async throws -> Cordice_V1_StoryViewerList {
        var r = Cordice_V1_GetStoryViewersRequest()
        r.storyID = storyID
        r.limit = 100
        return try await call(.getViewers, r)
    }

    func reactStory(_ storyID: Int64, emoji: String) async throws {
        var r = Cordice_V1_ReactStoryRequest()
        r.storyID = storyID
        r.emoji = emoji
        _ = try await call(.storiesReact, r, as: Cordice_V1_Empty.self)
    }

    func deleteStory(_ storyID: Int64) async throws {
        var r = Cordice_V1_DeleteStoryRequest()
        r.storyID = storyID
        _ = try await call(.storiesDelete, r, as: Cordice_V1_Empty.self)
    }

    /// A DM reply to a story (shown with the story as a quote).
    func replyToStory(conversationID: Int64, ownerID: Int64, storyID: Int64, text: String, nonce: String) async throws -> Cordice_V1_Message {
        var ref = Cordice_V1_StoryRef()
        ref.ownerID = ownerID
        ref.storyID = storyID
        return try await send(conversationID: conversationID, body: text, nonce: nonce, storyReply: ref)
    }

    // MARK: helpers

    private static func bare(_ username: String) -> String {
        let t = username.trimmingCharacters(in: .whitespaces)
        return t.hasPrefix("@") ? String(t.dropFirst()) : t
    }

    private static func codeRequest(_ code: String) -> Cordice_V1_TwoFactorCodeRequest {
        var r = Cordice_V1_TwoFactorCodeRequest()
        r.code = code.trimmingCharacters(in: .whitespaces)
        return r
    }

    private static func friendAction(_ id: Int64) -> Cordice_V1_FriendRequestAction {
        var r = Cordice_V1_FriendRequestAction()
        r.requestID = id
        return r
    }

    private static func callID(_ id: Int64) -> Cordice_V1_CallIdRequest {
        var r = Cordice_V1_CallIdRequest()
        r.callID = id
        return r
    }
}
