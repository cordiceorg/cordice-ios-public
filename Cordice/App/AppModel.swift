import CordiceKit
import Foundation
import Observation
import SwiftUI
import UIKit

/// The four tabs of the dock (Чаты · Звонки · Контакты · Я): navigation only — search lives at
/// the top of «Чаты». The order is the person's (Внешний вид → «Порядок вкладок»).
enum MainTab: String, Hashable, CaseIterable {
    case chats
    case calls
    case contacts
    case me

    var title: String {
        switch self {
        case .chats: return "Чаты"
        case .calls: return "Звонки"
        case .contacts: return "Контакты"
        // The dock shows no caption for it (my avatar only); rows and VoiceOver say «Профиль».
        case .me: return "Профиль"
        }
    }

    var symbol: String {
        switch self {
        case .chats: return "bubble.left.and.bubble.right.fill"
        case .calls: return "phone.fill"
        case .contacts: return "person.2.fill"
        case .me: return "person.crop.circle.fill"
        }
    }

    /// The Phosphor glyph (the web's icon set) — the capsule dock and the dock preview.
    var ph: String {
        switch self {
        case .chats: return "chat-circle"
        case .calls: return "phone"
        case .contacts: return "users"
        case .me: return "user"
        }
    }

    /// The saved order: unknown names dropped, missing tabs appended (Android `dockTabs`).
    static func order(_ saved: [String]) -> [MainTab] {
        var known: [MainTab] = []
        for name in saved {
            if let t = MainTab(rawValue: name), !known.contains(t) { known.append(t) }
        }
        return known + allCases.filter { !known.contains($0) }
    }
}

/// How «Я» looks in the tab bar: «Аватар» · «Иконка» — never with a caption.
/// `avatarLabel` stays only so a saved value still reads; it looks like `avatar`.
enum ProfileTabMode: String, CaseIterable, Identifiable {
    case avatar
    case avatarLabel
    case iconLabel

    var id: String { rawValue }

    var title: String {
        switch self {
        case .avatar, .avatarLabel: return "Аватар"
        case .iconLabel: return "Иконка"
        }
    }

    /// What «Внешний вид → Вкладка профиля» offers.
    static let choices: [ProfileTabMode] = [.avatar, .iconLabel]
}

/// The look of the dock (Внешний вид → «Нижняя панель»).
/// • `capsule` — our own: a floating dark-glass capsule of icons without captions, the active tab on a
///   soft pill inside it (Instagram iOS 2025). The default.
/// • `system` — the iOS 26 tab bar: Liquid Glass with captions, minimises while a list scrolls down
///   (what the app had before; kept as a choice).
enum DockStyle: String, CaseIterable, Identifiable {
    case capsule
    case system

    var id: String { rawValue }

    var title: String {
        switch self {
        case .capsule: return "Капсула"
        case .system: return "Системная"
        }
    }

    var subtitle: String {
        switch self {
        case .capsule: return "Плавающая, только иконки"
        case .system: return "Liquid Glass с подписями"
        }
    }
}

/// Every pushed screen. Each tab has its own NavigationStack of these
/// (`AppRouteView` maps a route to its screen).
enum AppRoute: Hashable {
    case chat(ChatRoute)
    case thread(conversationID: Int64, rootID: Int64)
    case chatMedia(conversationID: Int64)
    case server(Int64)
    case serverSettings(Int64)
    case group(Int64)
    /// A person; `conversationID` = the DM it was opened from, if any.
    case user(Int64, conversationID: Int64?)
    case settings(SettingsPage)
    case newGroup
    case newServer
    case discover
    /// «Ко мне»: mentions, replies and reactions from groups and servers (the bell in «Чаты»).
    case mentions
    /// Layer 25: the archived chats («Архив» on top of «Все»).
    case archive
}

extension Notification.Name {
    /// Layer 25 `UpdateSettingsChanged`: `userInfo["kind"]` — privacy, notify, folders, dialogs,
    /// sessions, profile, account.
    static let cordiceSettingsChanged = Notification.Name("cordice.settingsChanged")
}

/// «Я» pages (Android `settings/{page}`).
enum SettingsPage: String, Hashable, CaseIterable {
    case profile
    case edit
    case username
    case emojiAvatar
    /// «Приватность»: security, who sees and who may, 18+, permissions, «Удалить аккаунт».
    case privacy
    case blocked
    case devices
    case twoFactor
    /// «Код-пароль»: PIN + Face ID + auto-lock on this iPhone.
    case passcode
    /// Layer 25: «Папки с чатами».
    case folders
    /// Layer 25: «Язык» (only when more than one translation is complete).
    case language
    /// «Экономия заряда»: what plays by itself.
    case energy
    case notifications
    case notificationsServers
    case quietHours
    case appearance
    /// «Порядок вкладок».
    case dock
    case data
    /// «Голосовые и кружки»: how the app's player behaves.
    case player
    /// Layer 14: «Стикеры и эмодзи» — installed sets, search, my own sets.
    case stickers
    case about
    /// «Правовая информация»: the documents on cordice.org, «Лицензии».
    case legal
    case licenses
    case permissions
    case help
    case delete
}

/// App state: the session, the RPC event loop, the stores and navigation.
@MainActor
@Observable
final class AppModel {
    enum Phase {
        case signedOut
        case signedIn
    }

    struct Toast: Equatable, Identifiable {
        let id = UUID()
        var text: String
        var symbol = "checkmark.circle.fill"
        var isError = false
    }

    private(set) var phase: Phase
    private(set) var me: Profile?
    private(set) var meUser: Cordice_V1_User?
    private(set) var connectionState: ConnectionState = .idle
    /// A banner for problems the user should know about (session ended, update needed).
    var notice: String?
    /// E2EE: this device waits for another device of the account to confirm it (the chats say so).
    var e2eeNeedsLink = false
    /// A link code scanned on this (old) device: «Это вы на этом устройстве?».
    var e2eeGrantCode: String?
    var toast: Toast?
    var appearance: AppearancePreference = AppSettings.appearance {
        didSet { AppSettings.appearance = appearance }
    }
    /// Bumped when the accent / AMOLED / bubble settings change: the root re-renders.
    var appearanceRevision = 0
    /// The dock: tab order and the look of «Я» (persisted).
    var dockOrder: [MainTab] = MainTab.order(AppSettings.dockOrder) {
        didSet { AppSettings.dockOrder = dockOrder.map(\.rawValue) }
    }
    var profileTabMode: ProfileTabMode = ProfileTabMode(rawValue: AppSettings.profileTab) ?? .avatar {
        didSet { AppSettings.profileTab = profileTabMode.rawValue }
    }
    var dockStyle: DockStyle = DockStyle(rawValue: AppSettings.dockStyle) ?? .capsule {
        didSet { AppSettings.dockStyle = dockStyle.rawValue }
    }

    // Navigation.
    var tab: MainTab = .chats
    var chatsPath: [AppRoute] = []
    var callsPath: [AppRoute] = []
    var contactsPath: [AppRoute] = []
    var mePath: [AppRoute] = []

    // Global overlays.
    /// «Создать»: new chat / group / server / story.
    var showCreate = false
    /// Stories of this person full screen.
    var storyViewerUser: Int64?
    var showStoryComposer = false
    /// Layer 10: someone signed in to my account elsewhere — «Новый вход — это ты?».
    var newSession: Cordice_V1_UpdateNewSession?
    /// A sign-in QR scanned on this device, waiting for «Подтвердить вход».
    var loginToken: String?
    /// An invite link opened or typed, waiting for «Вступить» (server name, members).
    var pendingInvite: Cordice_V1_InvitePreview?
    /// Layer 12: the bot's Mini App open now (opening another replaces it).
    var miniApp: MiniAppRequest?
    /// A Mini App opened for the first time, waiting for «Открыть».
    var miniAppNotice: MiniAppRequest?
    /// Layer 14: a sticker set opened by a link (`crdc.xyz/addstickers/<name>`).
    var stickerSetLink: StickerSetItem?
    /// A GIF pack opened by a link (`crdc.xyz/addgifs/<name>`).
    var gifPackLink: Cordice_V1_GifPack?
    /// The legal documents changed since I accepted them: the version the blocking consent
    /// screen accepts (`account.getTerms` → `needs_acceptance`).
    var termsToAccept: String?

    let connection: Connection
    let users: UserDirectory
    let chats: ChatsStore
    let servers: ServersStore
    let activity: ActivityStore
    let calls: CallManager
    let stories: StoriesStore
    let contacts: ContactsStore
    let bots: BotsStore
    let stickers: StickersStore
    /// Layer 25: chat folders (`folders.*`).
    let folders: FoldersStore
    let push = PushRegistrar()
    private(set) var auth: AuthFlow

    @ObservationIgnored private var openChats: [Int64: [ObjectIdentifier: ChatStore]] = [:]
    @ObservationIgnored private var eventsTask: Task<Void, Never>?
    @ObservationIgnored private var registeredPushToken: String?
    @ObservationIgnored private var toastTask: Task<Void, Never>?
    /// `account.getTerms` was asked in this signed-in session.
    @ObservationIgnored private var termsChecked = false

    init() {
        var credentials = CredentialVault.load()
        #if DEBUG
        if DemoMode.isOn { credentials = DemoMode.credentials }
        #endif
        let connection = Connection(credentials: credentials)
        self.connection = connection
        users = UserDirectory(connection: connection)
        chats = ChatsStore(connection: connection, users: users)
        servers = ServersStore(connection: connection)
        activity = ActivityStore(connection: connection, users: users)
        calls = CallManager(connection: connection, users: users)
        stories = StoriesStore(connection: connection, users: users)
        contacts = ContactsStore(connection: connection, users: users)
        bots = BotsStore(connection: connection)
        stickers = StickersStore(connection: connection)
        folders = FoldersStore(connection: connection)
        auth = AuthFlow(connection: connection)
        phase = credentials == nil ? .signedOut : .signedIn
        me = credentials == nil ? nil : AppSettings.cachedMe
        connection.myUsername = me?.username
        push.onToken = { [weak self] _ in self?.registerPushIfPossible() }
        // «Забыл код?» on the passcode screen: sign out (that also removes the passcode).
        PasscodeLock.shared.onForgot = { [weak self] in
            Task { await self?.signOut() }
        }
        // The app's voice / video message player: the live client, and an open chat's messages
        // for «Подряд».
        MediaPlayer.shared.clientProvider = { connection.client }
        MediaPlayer.shared.messagesProvider = { [weak self] id in
            guard let stores = self?.openChats[id]?.values else { return [] }
            return (stores.first(where: { !$0.isThread }) ?? stores.first)?.visibleMessages ?? []
        }
        listen()
        if credentials != nil {
            let client = connection.client
            Task { await client.connect() }
        }
        #if DEBUG
        DemoMode.apply(to: self)
        #endif
    }

    // MARK: RPC events

    private func listen() {
        eventsTask?.cancel()
        let client = connection.client
        eventsTask = Task { @MainActor [weak self] in
            for await event in client.events {
                guard let self, self.connection.client === client else { return }
                self.handle(event)
            }
        }
    }

    private func enterSignedIn(wasSignedOut: Bool) {
        phase = .signedIn
        if wasSignedOut { auth = AuthFlow(connection: connection) }
        onAuthorized()
    }

    private func handle(_ event: RpcEvent) {
        switch event {
        case .state(let state):
            connectionState = state
        case .authorized(let user):
            setMe(user)
            let wasSignedOut = phase == .signedOut
            // Signed in by a code: the code screen shows «ГОТОВО» first (OtpCells), then the app.
            if wasSignedOut, let hold = auth.signInHold() {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(hold * 1e9))
                    guard let self, self.phase == .signedOut else { return }
                    self.enterSignedIn(wasSignedOut: true)
                }
            } else {
                enterSignedIn(wasSignedOut: wasSignedOut)
            }
        case .futureAuthToken(let token):
            FutureTokenVault.add(token)
        case .credentials(let credentials):
            CredentialVault.save(credentials)
            if credentials == nil && phase == .signedIn { finishSignOut() }
        case .update(let update, let meta):
            route(update, meta: meta)
        case .tooLong(let channelID, let serverID):
            if let channelID {
                for store in (openChats[channelID] ?? [:]).values { Task { await store.reloadLatest() } }
            } else if serverID != nil {
                Task { await servers.reload() }
            } else {
                Task { await chats.reload() }
                for store in openChats.values.flatMap(\.values) { Task { await store.reloadLatest() } }
            }
        case .authLost:
            notice = "Сеанс завершён — войди снова"
            finishSignOut()
        case .fatal(let error):
            notice = error.message.isEmpty ? "Обнови приложение: вышла новая версия Cordice" : error.message
        }
    }

    /// My profile changed (sign-in, edit, photo).
    func setMe(_ user: Cordice_V1_User) {
        let profile = Profile(user)
        me = profile
        meUser = user
        AppSettings.cachedMe = profile
        connection.myUserID = user.id
        connection.myUsername = user.username
        users.remember(user)
    }

    /// End-to-end encryption on this device: the engine for who I am now (made once per account and device, started
    /// on every connect — it catches up on handshakes that waited).
    private func startE2ee() {
        let client = connection.client
        Task { @MainActor [weak self] in
            guard let self, let me = self.connection.myUserID, let device = await client.deviceID, self.connection.client === client else { return }
            #if DEBUG
            if DemoMode.isOn { return }
            #endif
            let engine: E2ee
            if let cur = self.connection.e2ee, cur.userID == me, cur.deviceID == device {
                engine = cur
            } else {
                engine = E2ee(api: client, vault: E2eeVaultStore(userID: me), userID: me, deviceID: device)
                engine.onOpened = { conv, _, _ in
                    Task { @MainActor [weak self] in await self?.e2eeOpened(conv) }
                }
                engine.onLinkState = { waiting in
                    Task { @MainActor [weak self] in self?.e2eeNeedsLink = waiting }
                }
                engine.onLinked = {
                    Task { @MainActor [weak self] in
                        guard let self else { return }
                        for store in self.openChats.values.flatMap(\.values) { await store.reloadLatest() }
                    }
                }
                self.connection.e2ee = engine
                E2eeLookup.plain = { [weak engine] conv, msg in engine?.plainOf(conv, msg) }
            }
            do {
                try await engine.start()
            } catch {
                NSLog("cordice e2ee: start failed: %@", String(describing: error))
            }
            self.e2eeNeedsLink = engine.needsLink
        }
    }

    /// A message held back until its chat's keys came: the open chat reads it again, the list too.
    private func e2eeOpened(_ conversationID: Int64) async {
        for store in (openChats[conversationID] ?? [:]).values { await store.reloadLatest() }
        await chats.reload()
    }

    /// Every (re)connect: lists, then push registration.
    private func onAuthorized() {
        startE2ee()
        if !chats.loaded { Task { await chats.reload() } }
        Task { await servers.reload() }
        Task { await folders.load() }
        activity.onAuthorized()
        calls.onAuthorized()
        stories.onAuthorized()
        contacts.onAuthorized()
        checkTerms()
        Task {
            // The onboarding explains notifications first and asks itself.
            if !OnboardingState.shared.pending { await push.requestAuthorization() }
            registerPushIfPossible()
            calls.registerVoIP()
        }
    }

    /// Once per signed-in session: were the current documents accepted? Errors (an older server
    /// without `account.getTerms`, no connection) are ignored.
    private func checkTerms() {
        guard !termsChecked else { return }
        termsChecked = true
        let client = connection.client
        Task {
            guard let status = try? await client.termsStatus(), status.needsAcceptance,
                  phase == .signedIn, connection.client === client else { return }
            termsToAccept = status.currentVersion.isEmpty ? CordiceLegal.termsVersion : status.currentVersion
        }
    }

    /// «Продолжить» on the consent screen: closes it at once, `account.acceptTerms` in the
    /// background (a failure only means the screen comes back next time).
    func acceptTerms() {
        guard let version = termsToAccept else { return }
        termsToAccept = nil
        let client = connection.client
        Task { try? await client.acceptTerms(version: version) }
    }

    private func registerPushIfPossible() {
        guard phase == .signedIn, let token = push.deviceToken, token != registeredPushToken else { return }
        registeredPushToken = token
        let client = connection.client
        Task {
            do {
                try await client.registerAPNs(token: token, sandbox: PushRegistrar.sandbox)
            } catch {
                registeredPushToken = nil
            }
        }
    }

    private func route(_ update: Cordice_V1_Update, meta: UpdateMeta) {
        // E2EE: handshakes wait for this device; an encrypted message is opened before anything maps it.
        if case .mlsMessage? = update.kind, let e = connection.e2ee {
            Task { await e.sync() }
        }
        if let e = connection.e2ee, let wire = Self.encryptedMessage(update), e.needsOpening(wire) {
            Task { @MainActor [weak self] in
                await e.openAll([wire], skipMine: true)
                guard let self, self.connection.e2ee === e else { return }
                self.dispatch(update, meta: meta)
            }
            return
        }
        dispatch(update, meta: meta)
    }

    /// The encrypted message a new-message or edit update carries, if any.
    private static func encryptedMessage(_ update: Cordice_V1_Update) -> Cordice_V1_Message? {
        let m: Cordice_V1_Message
        switch update.kind {
        case .newMessage(let u)?: m = u.message
        case .editMessage(let u)?: m = u.message
        default: return nil
        }
        guard case .regular(let r)? = m.kind, r.hasCiphertext, !r.hasBody else { return nil }
        return m
    }

    private func dispatch(_ update: Cordice_V1_Update, meta: UpdateMeta) {
        users.apply(update)
        chats.apply(update, meta: meta)
        servers.apply(update, meta: meta)
        activity.apply(update)
        calls.apply(update, meta: meta)
        stories.apply(update)
        contacts.apply(update)
        bots.apply(update)
        if let id = update.conversationID, let stores = openChats[id] {
            for store in stores.values { store.apply(update) }
        } else if case .fileVariants? = update.kind {
            // Layer 22: names a file, not a chat — every open chat looks for it.
            for stores in openChats.values { for store in stores.values { store.apply(update) } }
        }
        if case .newSession(let s)? = update.kind, !s.deviceName.isEmpty { newSession = s }
        // Layer 25: one of my settings changed (here or on another device) — open screens re-read it.
        if case .settingsChanged(let s)? = update.kind {
            switch s.kind {
            case "folders": Task { await folders.load() }
            case "dialogs": Task { await chats.reload() }
            default: break
            }
            NotificationCenter.default.post(name: .cordiceSettingsChanged, object: nil, userInfo: ["kind": s.kind])
        }
    }

    // MARK: Open chats

    func makeChatStore(_ route: ChatRoute, threadRootID: Int64? = nil) -> ChatStore {
        ChatStore(route: route, threadRootID: threadRootID, connection: connection, users: users, chats: chats, servers: servers)
    }

    func attach(_ store: ChatStore) {
        openChats[store.route.conversationID, default: [:]][ObjectIdentifier(store)] = store
        // The chat is on screen: its notifications go, like in Telegram.
        if !store.isThread { DeliveredNotifications.removeMessages(conversationID: store.route.conversationID) }
    }

    func detach(_ store: ChatStore) {
        openChats[store.route.conversationID]?[ObjectIdentifier(store)] = nil
        if openChats[store.route.conversationID]?.isEmpty == true { openChats[store.route.conversationID] = nil }
    }

    func isChatOpen(_ conversationID: Int64) -> Bool {
        openChats[conversationID] != nil
    }

    /// A chat route for a conversation or channel id (push taps, search, activity).
    func route(for conversationID: Int64) -> ChatRoute {
        if let chat = chats.chat(conversationID) {
            return ChatRoute(conversationID: conversationID, title: chat.title, kind: chat.kind, serverID: nil)
        }
        if let found = servers.channel(conversationID) {
            return ChatRoute(conversationID: conversationID, title: "#\(found.channel.name)", kind: .channel, serverID: found.server.id)
        }
        return ChatRoute(conversationID: conversationID, title: "Чат", kind: .group, serverID: nil)
    }

    // MARK: Navigation

    /// The stack of the visible tab.
    var currentPath: [AppRoute] {
        get {
            switch tab {
            case .chats: return chatsPath
            case .calls: return callsPath
            case .contacts: return contactsPath
            case .me: return mePath
            }
        }
        set {
            switch tab {
            case .chats: chatsPath = newValue
            case .calls: callsPath = newValue
            case .contacts: contactsPath = newValue
            case .me: mePath = newValue
            }
        }
    }

    /// Pushes a screen on the visible tab.
    func push(_ route: AppRoute) {
        currentPath.append(route)
        // Breadcrumbs for crash reports: only the kind of screen — no ids, no titles (cordice-docs/crowd-testing.md).
        AppLog.crumb("screen:\(String(describing: route).split(separator: "(").first ?? "")")
    }

    /// Opens a chat from anywhere: a channel goes on top of its server.
    func open(_ route: ChatRoute) {
        if tab == .me { tab = .chats }
        if route.isChannel, let serverID = route.serverID {
            if case .server(serverID)? = currentPath.last {
                currentPath.append(.chat(route))
            } else {
                currentPath = [.server(serverID), .chat(route)]
            }
        } else {
            currentPath = [.chat(route)]
        }
    }

    func openChat(_ conversationID: Int64) {
        open(route(for: conversationID))
    }

    /// The player bar / the mini circle: that chat at that message. The chat already on top scrolls;
    /// otherwise it is pushed (a server channel on top of its server) and scrolls once loaded.
    func openTrack(_ t: PlayerTrack) {
        MediaPlayer.shared.jump = PlayerJump(conversationID: t.conversationID, messageID: t.messageID)
        if case .chat(let r)? = currentPath.last, r.conversationID == t.conversationID { return }
        let target = route(for: t.conversationID)
        if target.isChannel {
            open(target)
        } else {
            if tab == .me { tab = .chats }
            currentPath.append(.chat(target))
        }
    }

    /// The route on top of the visible tab is a settings page (the player hides there unless asked).
    var onSettingsPage: Bool {
        if case .settings? = currentPath.last { return true }
        return false
    }

    /// The visible tab shows a conversation (it has its own player bar under the header).
    var onChatScreen: Bool {
        switch currentPath.last {
        case .chat?, .thread?: return true
        default: return false
        }
    }

    /// The DM with a person (made if missing), then the chat.
    func openDM(with userID: Int64) {
        let client = connection.client
        Task {
            do {
                let c = try await client.createDm(userID: userID)
                await chats.reload()
                let title = c.hasPeerUser ? UserInfo(c.peerUser).name : "Чат"
                open(ChatRoute(conversationID: c.id, title: title, kind: .dm, serverID: nil))
            } catch {
                showToast(userMessage(for: error), error: true)
            }
        }
    }

    /// «Избранное»: the DM with myself.
    func openSaved() {
        guard let id = connection.myUserID else { return }
        openDM(with: id)
    }

    func openServer(_ id: Int64) {
        if tab == .me { tab = .chats }
        currentPath = [.server(id)]
    }

    func open(push payload: PushPayload) {
        guard phase == .signedIn, let id = payload.conversationID else { return }
        var target = route(for: id)
        if target.serverID == nil, let serverID = payload.serverID {
            target.kind = .channel
            target.serverID = serverID
        }
        open(target)
    }

    /// `cordice://…` and `https://crdc.xyz/…` (also `cordice.org/@user`, `app.cordice.org/i/…`, the
    /// personal-address domain) links: people, servers, invites, posts. `cordice://open?path=<path>` comes
    /// from «… в Cordice» on the crdc.xyz preview page. See `CordiceLinks`.
    func handle(url: URL) {
        guard let path = CordiceLinks.path(of: url.absoluteString) else { return }
        openLink(path: path)
    }

    /// A path for `links.resolve` (`alina`, `+code`, `i/code`, `news/42`, `m/code`, `addstickers/name`) → its screen. An
    /// invite to a server I'm not in asks first (`pendingInvite` → «Вступить»). A link the server
    /// doesn't know (a page of the site) opens `fallback` in the browser, if given.
    func openLink(path: String, fallback: URL? = nil) {
        guard phase == .signedIn else { return }
        let client = connection.client
        Task {
            do {
                let target = try await client.resolveLink(path)
                switch target.kind {
                case .user(let u)?:
                    users.remember(u)
                    push(.user(u.id, conversationID: nil))
                case .server(let s)?:
                    if s.joined { openServer(s.id) } else { tab = .chats; currentPath = [.discover] }
                case .channel(let c)?:
                    openChat(c.conversationID)
                case .post(let p)?:
                    openChat(p.conversationID)
                case .invite(let i)?:
                    if i.server.joined { openServer(i.server.id) } else { pendingInvite = i }
                case .stickerSet(let set)?:
                    stickerSetLink = StickerSetItem(set)
                case .gifPack(let pack)?:
                    gifPackLink = pack
                case .groupInvite?:
                    // A group invite link: no screen for it on iOS yet.
                    showToast("Приглашения в группы пока открываются в веб-версии")
                case nil:
                    break
                }
            } catch {
                if let fallback {
                    UIApplication.shared.open(fallback, options: [:], completionHandler: nil)
                } else {
                    showToast("Ссылка не открылась", error: true)
                }
            }
        }
    }

    /// An invite code typed or scanned anywhere (`CordiceLinks.inviteCode`) → the same confirmation.
    func openInvite(code: String) {
        openLink(path: "+\(code)")
    }

    /// «Вступить» in the invite confirmation.
    func join(invite: Cordice_V1_InvitePreview) {
        pendingInvite = nil
        let client = connection.client
        Task {
            do {
                let server = try await client.acceptInvite(invite.code)
                await servers.reload()
                openServer(server.id)
            } catch {
                showToast(CreateSheet.errorText(error), error: true)
            }
        }
    }

    // MARK: Toasts

    func showToast(_ text: String, symbol: String = "checkmark.circle.fill", error: Bool = false) {
        toast = Toast(text: text, symbol: error ? "exclamationmark.circle.fill" : symbol, isError: error)
        toastTask?.cancel()
        toastTask = Task {
            try? await Task.sleep(nanoseconds: 2_600_000_000)
            guard !Task.isCancelled else { return }
            toast = nil
        }
    }

    // MARK: Lifecycle

    func becameActive() {
        let client = connection.client
        Task { await client.wake() }
        // A microphone allowed in the Settings during a call is turned on.
        calls.recheckMic()
        // «Хранить медиа».
        MediaAutoDownload.shared.trimIfNeeded()
    }

    func signOut() async {
        let client = connection.client
        if let token = push.deviceToken { try? await client.unregisterPush(token: token) }
        await calls.unregisterVoIP()
        try? await client.logout()
        finishSignOut()
    }

    /// Local part of signing out (also after the session was lost elsewhere).
    private func finishSignOut() {
        guard phase == .signedIn else { return }
        phase = .signedOut
        // Nothing decrypted stays: the MLS state, the opened messages and their key go.
        connection.e2ee?.wipe()
        connection.e2ee = nil
        E2eeLookup.plain = nil
        e2eeNeedsLink = false
        e2eeGrantCode = nil
        me = nil
        meUser = nil
        AppSettings.cachedMe = nil
        CredentialVault.save(nil)
        PasscodeLock.shared.clear()
        registeredPushToken = nil
        MediaPlayer.shared.stop()
        chats.reset()
        servers.reset()
        activity.reset()
        calls.reset()
        stories.reset()
        contacts.reset()
        bots.reset()
        stickers.reset()
        folders.reset()
        users.reset()
        chatsPath = []
        callsPath = []
        contactsPath = []
        mePath = []
        tab = .chats
        openChats = [:]
        newSession = nil
        loginToken = nil
        pendingInvite = nil
        miniApp = nil
        miniAppNotice = nil
        stickerSetLink = nil
        gifPackLink = nil
        termsToAccept = nil
        termsChecked = false
        connection.replace(credentials: nil)
        connection.myUsername = nil
        auth = AuthFlow(connection: connection)
        listen()
    }

    /// A proxy turned on or off: before sign-in a fresh client goes through it at once; a signed-in
    /// session picks it up on the next launch (its stores hold the running client). Returns whether
    /// it applied now.
    @discardableResult
    func applyProxy(_ proxy: NetworkProxy?) -> Bool {
        AppSettings.proxy = proxy
        guard phase == .signedOut else { return false }
        connection.replace(credentials: nil)
        auth = AuthFlow(connection: connection)
        listen()
        return true
    }

    /// New server address (login screen): a fresh client for it.
    func changeServer(to raw: String?) {
        AppSettings.setServerURL(raw)
        guard phase == .signedOut else { return }
        connection.replace(credentials: nil)
        auth = AuthFlow(connection: connection)
        listen()
    }
}
