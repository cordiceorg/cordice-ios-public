import Foundation

/// Where a device keeps its MLS state and the opened messages (the app: files sealed with a key in the Keychain).
/// MLS opens each message once, so the plaintext is kept here.
public protocol E2eeVault: AnyObject, Sendable {
    func loadState() -> Data?
    func saveState(_ snapshot: Data)
    func loadPlain(conversationID: Int64, messageID: Int64) -> String?
    func savePlain(conversationID: Int64, messageID: Int64, json: String)
    /// Every opened message (of one chat, or all): `(conversation, message, json)` — local search.
    func allPlain(conversationID: Int64?) -> [(Int64, Int64, String)]
    /// Reaction sets (§3.2): opened ones under `r<id>`, my own under `rm<message>`; waiting sealed messages `sx<cx>`.
    func loadExtra(conversationID: Int64, key: String) -> String?
    func saveExtra(conversationID: Int64, key: String, json: String)
    /// When this device last renewed its keys in a chat's group (a time, nothing secret); nil — never noted.
    func renewedAt(conversationID: Int64) -> Int64?
    func setRenewedAt(conversationID: Int64, atMs: Int64)
    /// The MLS state a personal chat had before its group was made anew (for messages still on their way).
    func loadOldState(conversationID: Int64) -> Data?
    /// Keeps it for `E2ee.oldStateMs`; `renew` false — the same keys after opening a message: their time goes on.
    func saveOldState(conversationID: Int64, snapshot: Data, renew: Bool)
    func dropOldStates()
    /// Chat → people whose changed account key I haven't looked at yet (ids only).
    func loadChangedKeys() -> [Int64: [Int64]]
    func saveChangedKeys(_ byChat: [Int64: [Int64]])
    /// Signed out: the MLS state, the opened messages and the sealing key are deleted.
    func wipe()
}

/// What the engine asks of the server.
public protocol E2eeServer: Sendable {
    func e2eeConversation(_ id: Int64) async throws -> Cordice_V1_Conversation
    func e2eeKeyPackageCount() async throws -> Int64
    func e2eeUploadKeyPackages(suite: Int32, packages: [Data], lastResort: Data?) async throws
    func e2eeClaimKeyPackages(userID: Int64, deviceIDs: [Int64]) async throws -> [Cordice_V1_ClaimedKeyPackage]
    func e2eeDevices(userID: Int64) async throws -> [Int64]
    func e2eeSendMls(conversationID: Int64, kind: Cordice_V1_MlsKind, epoch: Int64?, toDevices: [Int64], payload: Data) async throws
    func e2eeFetchMls(limit: UInt32) async throws -> [Cordice_V1_MlsMessage]
    func e2eeAckMls(upTo: Int64) async throws
    /// Whether the connection is up: a chat the server refuses to describe while it is, is one nobody may be added for.
    func e2eeOnline() async -> Bool
}

/// An encrypted reaction set as the server delivers it (Message.e2ee_reactions).
public struct E2eeSealedReaction: Sendable {
    public let userID: Int64
    public let id: Int64
    public let ciphertext: Data
    public let senderDeviceID: Int64

    public init(userID: Int64, id: Int64, ciphertext: Data, senderDeviceID: Int64) {
        self.userID = userID
        self.id = id
        self.ciphertext = ciphertext
        self.senderDeviceID = senderDeviceID
    }
}

/// A lock for async code: one holder at a time, the others wait in order (Android's `Mutex`).
final class AsyncLock: @unchecked Sendable {
    private let guardLock = NSLock()
    private var locked = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    func lock() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            guardLock.lock()
            if !locked {
                locked = true
                guardLock.unlock()
                c.resume()
            } else {
                waiters.append(c)
                guardLock.unlock()
            }
        }
    }

    func unlock() {
        guardLock.lock()
        if waiters.isEmpty {
            locked = false
            guardLock.unlock()
        } else {
            let next = waiters.removeFirst()
            guardLock.unlock()
            next.resume()
        }
    }

    func withLock<T>(_ body: () async throws -> T) async rethrows -> T {
        await lock()
        defer { unlock() }
        return try await body()
    }
}

/// A value behind a plain lock (read from the main thread by the bubble mapper).
final class Locked<T>: @unchecked Sendable {
    private let l = NSLock()
    private var v: T
    init(_ v: T) { self.v = v }
    func get() -> T { l.lock(); defer { l.unlock() }; return v }
    func set(_ new: T) { l.lock(); v = new; l.unlock() }
    @discardableResult func update<R>(_ f: (inout T) -> R) -> R { l.lock(); defer { l.unlock() }; return f(&v) }
}

/// End-to-end encryption of personal chats and small groups on this device (cordice-docs/security/e2ee-chats.md), the
/// same protocol as the web (`features/e2ee/engine.ts`) and Android (`core/e2ee/E2ee.kt`): one device = one MLS leaf,
/// each encrypted chat has one group bound to it by the core and carrying its rules. A personal chat's group is made by
/// whoever writes first; a group's only by its owner's device, as its first admin.
///
/// The server is not trusted, and the core decides what is safe: it refuses (`MlsError.Rejected`) a Welcome or Commit
/// bringing in a device of someone outside the chat, a person the group's rules didn't let its sender add, a device its
/// account didn't confirm, a KeyPackage that isn't the device the server says it is, a message from another chat or
/// under another author. A refused thing is never retried and its content never shown.
public final class E2ee: @unchecked Sendable {
    public let userID: Int64
    public let deviceID: Int64
    private let api: E2eeServer
    private let vault: E2eeVault
    private let clock: @Sendable () -> Int64

    private let lock = AsyncLock()
    private let deviceBox = Locked<MlsDevice?>(nil)
    private var device: MlsDevice? {
        get { deviceBox.get() }
        set { deviceBox.set(newValue) }
    }
    private let checked = Locked<[Int64: Int64]>([:])
    private let plain = Locked<[String: E2eePayload]>([:])
    private let reactionSets = Locked<[String: [Int64: [String]]]>([:])
    private struct Held {
        let conv: Int64, msg: Int64, author: Int64
        let ciphertext: Data
        let commitment: Data?
        let tag: Data?
        let atMs: Int64
        var cx: String { e2eeFingerprint(ciphertext) }
    }
    private let pending = Locked<[String: Held]>([:])
    private let changed: Locked<[Int64: [Int64]]>
    private let waiting = Locked(false)
    private var linkSecret: Data?
    private var linkQR: Data?
    private var background: Task<Void, Never>?

    /// A held-back message opened (its Welcome came later): the app updates the bubble.
    public var onOpened: (@Sendable (Int64, Int64, E2eePayload) -> Void)?
    /// What changed in a chat's group, as MLS authenticated it (system messages, a changed account key).
    public var onChanges: (@Sendable (Int64, [MlsChange]) -> Void)?
    /// Chat → people whose account key changed there and whose warning I haven't closed.
    public var onChangedKeys: (@Sendable ([Int64: [Int64]]) -> Void)?
    /// This device got its account key from an old device: it can read and write now.
    public var onLinked: (@Sendable () -> Void)?
    /// This device waits for an old device of the account to confirm it (or for `startOver`).
    public var onLinkState: (@Sendable (Bool) -> Void)?

    public static let oldStateMs: Int64 = 7 * 86_400_000
    private static let keep: Int64 = 30
    private static let low: Int64 = 10
    private static let shareTries = 20
    private static let shareEveryNs: UInt64 = 3_000_000_000
    private static let selfUpdateEveryMs: Int64 = 7 * 24 * 3_600_000

    public init(api: E2eeServer, vault: E2eeVault, userID: Int64, deviceID: Int64, clock: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }) {
        self.api = api
        self.vault = vault
        self.userID = userID
        self.deviceID = deviceID
        self.clock = clock
        changed = Locked(vault.loadChangedKeys())
    }

    /// Why the core can't be used, or nil when it works.
    public static var libraryWorks: Bool { cipherSuite() != 0 }

    public var needsLink: Bool { waiting.get() }
    public var changedKeys: [Int64: [Int64]] { changed.get() }
    public var isStarted: Bool { device != nil }

    private func setNeedsLink(_ v: Bool) {
        if !v { linkQR = nil }
        waiting.set(v)
        onLinkState?(v)
    }

    private var me: MlsMember { MlsMember(userId: userID, deviceId: deviceID) }
    private func hasGroup(_ conv: Int64) -> Bool { (try? device?.hasGroup(conversationId: conv)) == true }
    private func save() { if let d = device, let s = try? d.snapshot() { vault.saveState(s) } }
    private static func key(_ conv: Int64, _ msg: Int64) -> String { "\(conv):\(msg)" }
    private static func log(_ s: String) { NSLog("cordice e2ee: %@", s) }

    /// A payload already opened on this device (synchronous: the bubble mapper).
    public func plainOf(_ conv: Int64, _ msg: Int64) -> E2eePayload? {
        let k = Self.key(conv, msg)
        if let p = plain.get()[k] { return p }
        guard let json = vault.loadPlain(conversationID: conv, messageID: msg), let p = E2eePayload.parse(json) else { return nil }
        plain.update { $0[k] = p }
        return p
    }

    public func start() async throws {
        try await lock.withLock {
            if device == nil {
                // Damaged, another device id, or the state of an older core: a new identity.
                var restored: MlsDevice?
                if let s = vault.loadState(), let d = try? MlsDevice.restore(snapshot: s), let m = try? d.me(),
                   m.userId == userID, m.deviceId == deviceID {
                    restored = d
                }
                // Other devices of this account are in encrypted chats already: one of them has to confirm this one.
                if restored == nil, try await api.e2eeDevices(userID: userID).contains(where: { $0 != deviceID }) {
                    setNeedsLink(true)
                    return
                }
                let fresh = restored == nil
                device = try restored ?? MlsDevice.create(userId: userID, deviceId: deviceID)
                vault.dropOldStates()
                try await topUp(fresh: fresh)
                save()
            }
            try await applyHandshakes()
            retryPending()
        }
    }

    /// The QR code this (new) device shows until an old device of the account scans it.
    public func requestLink() async throws -> Data {
        try await lock.withLock {
            if let q = linkQR { return q }
            let r = try linkRequest(userId: userID, deviceId: deviceID)
            linkSecret = r.secret
            linkQR = r.qr
            return r.qr
        }
    }

    /// While the code is on screen: picks up the account key if an old device has sent it.
    public func checkLink() async throws -> Bool {
        try await lock.withLock {
            try await pollLink()
            return !needsLink
        }
    }

    /// The devices of my account that are in encrypted chats, this one included.
    public func linkedDevices() async throws -> [Int64] {
        var all = try await api.e2eeDevices(userID: userID)
        if device != nil && !all.contains(deviceID) { all.append(deviceID) }
        return all
    }

    /// On an old device, once the user confirmed «Это я»: seals this account's key for the device whose QR code was
    /// scanned. Throws `MlsError.Rejected` for a code of another account's device.
    @discardableResult
    public func grantLink(_ qr: Data) async throws -> MlsMember {
        let linked: MlsMember = try await lock.withLock {
            guard let d = device else { throw E2eeNotStarted() }
            let g = try d.linkGrant(qr: qr)
            // No epoch: a link is outside any group.
            try await api.e2eeSendMls(conversationID: 0, kind: .link, epoch: nil, toDevices: [g.device.deviceId], payload: g.sealed)
            return g.device
        }
        background = Task { [weak self] in await self?.shareGroups(linked) }
        return linked
    }

    /// The device just linked gets the keys of the groups this one is in, without waiting for someone to write there.
    private func shareGroups(_ linked: MlsMember) async {
        for i in 0..<Self.shareTries {
            if i > 0 { try? await Task.sleep(nanoseconds: Self.shareEveryNs) }
            if Task.isCancelled { return }
            guard let d = device else { return }
            let left = ((try? d.conversations()) ?? []).filter { conv in
                kindOf(conv) == "group" && !(((try? d.members(conversationId: conv)) ?? []).contains(linked))
            }
            if left.isEmpty { return }
            for conv in left {
                await lock.withLock {
                    guard hasGroup(conv) else { return }
                    checked.update { $0[conv] = nil }
                    do { try await reconcile(conv) } catch { Self.log("devices check failed in \(conv): \(error)") }
                }
            }
        }
    }

    /// Lost every other device: a new account key (contacts are told the key changed; the old history stays behind).
    public func startOver() async throws {
        try await lock.withLock {
            if device != nil { return }
            device = try MlsDevice.create(userId: userID, deviceId: deviceID)
            setNeedsLink(false)
            linkSecret = nil
            try await topUp(fresh: true)
            save()
        }
    }

    private func pollLink() async throws {
        guard let secret = linkSecret, needsLink else { return }
        for m in try await api.e2eeFetchMls(limit: 100) where m.kind == .link {
            let d: MlsDevice
            do {
                d = try MlsDevice.fromLink(userId: userID, deviceId: deviceID, secret: secret, sealed: m.payload)
            } catch {
                Self.log("link refused: \(error)")
                continue
            }
            device = d
            setNeedsLink(false)
            linkSecret = nil
            try await api.e2eeAckMls(upTo: m.id)
            try await topUp(fresh: true)
            save()
            onLinked?()
            return
        }
    }

    private func topUp(fresh: Bool) async throws {
        guard let d = device else { return }
        let have = try await api.e2eeKeyPackageCount()
        if !fresh && have >= Self.low { return }
        let n = UInt32(max(0, fresh ? Self.keep : Self.keep - have))
        // A last-resort package marks a new identity: the server drops the old identity's packages left.
        let packages = try d.keyPackages(n: n)
        let lastResort: Data? = fresh ? try d.lastResortKeyPackage() : nil
        try await api.e2eeUploadKeyPackages(suite: cipherSuite(), packages: packages, lastResort: lastResort)
    }

    /// Handshake messages wait for this device (the `mlsMessage` update rang).
    public func sync() async {
        await lock.withLock {
            do {
                try await pollLink()
                try await applyHandshakes()
            } catch {
                Self.log("sync: \(error)")
            }
            retryPending()
            try? await topUp(fresh: false)
        }
    }

    private func applyHandshakes() async throws {
        if device == nil { return }
        while true {
            let list = try await api.e2eeFetchMls(limit: 100)
            guard let last = list.last else { break }
            // The chat's members as this phone knows them: the core refuses a handshake bringing in anyone else. Not
            // knowing them (offline) throws out of here without acknowledging.
            var members: [Int64: [Int64]] = [:]
            for m in list {
                if !m.hasConversationID || m.kind == .link { continue }
                let conv = m.conversationID
                let allowed: [Int64]
                if let a = members[conv] { allowed = a } else { allowed = try await memberUsers(conv); members[conv] = allowed }
                guard let d = device else { return }
                do {
                    switch m.kind {
                    case .welcome:
                        let r = try d.join(conversationId: conv, welcome: m.payload, allowedUsers: allowed)
                        var changes: [MlsChange]?
                        if case .joined(let applied) = r { changes = applied.changes } else { changes = try await adopt(conv, welcome: m.payload, allowed: allowed) }
                        if let changes {
                            note(conv, changes)
                            vault.setRenewedAt(conversationID: conv, atMs: clock())
                        }
                    case .commit:
                        let r = try d.processHandshake(conversationId: conv, message: m.payload, allowedUsers: allowed)
                        if r.removedMe { try? d.forget(conversationId: conv) }
                        note(conv, r.changes)
                    default:
                        break // standalone proposals: the core accepts none
                    }
                } catch let e as MlsError {
                    if case .Rejected = e { Self.log("handshake refused in \(conv): \(e)") } else { Self.log("handshake skipped in \(conv): \(e)") }
                }
            }
            save()
            try await api.e2eeAckMls(upTo: last.id)
            if list.count < 100 { break }
        }
    }

    /// A Welcome to a personal chat this device already has keys for: someone in it made the chat's group anew. Tried on
    /// a copy of the state, so a refusal leaves the chat as it was; the old keys are kept a while. → what changed, or nil.
    private func adopt(_ conv: Int64, welcome: Data, allowed: [Int64]) async throws -> [MlsChange]? {
        guard let d = device, kindOf(conv) == "personal" else { return nil }
        let before = try d.members(conversationId: conv)
        let mineIsNew = try d.epoch(conversationId: conv) <= 1
        let snapshot = try d.snapshot()
        let renewed = try MlsDevice.restore(snapshot: snapshot)
        try renewed.forget(conversationId: conv)
        guard case .joined(let r) = try renewed.join(conversationId: conv, welcome: welcome, allowedUsers: allowed) else { return nil }
        let maker: MlsMember? = r.changes.compactMap { c -> MlsMember? in
            if case .added(let by, let dev, _) = c, dev == me { return by }
            return nil
        }.first
        guard let maker else { return nil }
        let ok: Bool
        if !before.contains(maker) {
            ok = try await api.e2eeDevices(userID: maker.userId).contains(maker.deviceId)
        } else {
            ok = mineIsNew && r.epoch > 1
        }
        guard ok, device === d else { return nil }
        vault.saveOldState(conversationID: conv, snapshot: snapshot, renew: true)
        device = renewed
        return r.changes
    }

    /// Opens a message with the keys a chat had before its group was made anew; nil — they don't fit either.
    private func decryptOld(_ conv: Int64, _ ciphertext: Data, _ author: Int64) -> MlsDecrypted? {
        guard let snapshot = vault.loadOldState(conversationID: conv), let old = try? MlsDevice.restore(snapshot: snapshot),
              let r = try? old.decrypt(conversationId: conv, ciphertext: ciphertext, expectedSenderUser: author) else { return nil }
        if let s = try? old.snapshot() { vault.saveOldState(conversationID: conv, snapshot: s, renew: false) }
        return r
    }

    private func note(_ conv: Int64, _ changes: [MlsChange]) {
        let people = changes.compactMap { c -> Int64? in if case .accountChanged(let u) = c { return u }; return nil }
        if !people.isEmpty {
            changeKeys { all in
                var list = all[conv] ?? []
                for p in people where !list.contains(p) { list.append(p) }
                var out = all
                out[conv] = list
                return out
            }
        }
        if !changes.isEmpty { onChanges?(conv, changes) }
    }

    /// I closed the warning about this person's changed key.
    public func keyChangeSeen(conversationID conv: Int64, user: Int64) {
        changeKeys { all in
            var out = all
            let left = (all[conv] ?? []).filter { $0 != user }
            out[conv] = left.isEmpty ? nil : left
            return out
        }
    }

    private func changeKeys(_ f: ([Int64: [Int64]]) -> [Int64: [Int64]]) {
        let now = changed.update { v -> [Int64: [Int64]] in v = f(v); return v }
        vault.saveChangedKeys(now)
        onChangedKeys?(now)
    }

    private func retryPending() {
        for (k, h) in pending.get() where hasGroup(h.conv) {
            pending.update { $0[k] = nil }
            if let p = openNow(h, kept: nil) { onOpened?(h.conv, h.msg, p) }
        }
    }

    private struct ChatInfo {
        let users: [Int64]
        let personal: Bool
        let peer: Int64?
        let owner: Int64?
        let title: String
        let started: Bool
    }

    private func memberUsers(_ conv: Int64) async throws -> [Int64] { try await chatInfo(conv).users }

    private func chatInfo(_ conv: Int64) async throws -> ChatInfo {
        let c: Cordice_V1_Conversation
        do {
            c = try await api.e2eeConversation(conv)
        } catch let e as RpcError {
            // Connected and still refused (I left, it is gone): nobody may be added for it.
            if await api.e2eeOnline(), !e.isAuthFailure, !e.isConnectivity { return ChatInfo(users: [], personal: true, peer: nil, owner: nil, title: "", started: true) }
            throw e
        }
        let peer = c.hasPeerUser ? c.peerUser.id : nil
        var users: [Int64] = [userID]
        if let peer, !users.contains(peer) { users.append(peer) }
        for m in c.members where m.hasUser && !users.contains(m.user.id) { users.append(m.user.id) }
        return ChatInfo(
            users: users, personal: c.kind != .group, peer: peer, owner: c.hasOwnerID ? c.ownerID : nil,
            title: c.hasTitle ? c.title : "", started: c.hasLastMessageID
        )
    }

    /// KeyPackages claimed for devices, named as the server says whose they are (the core checks that).
    private func claim(_ user: Int64, devices: [Int64] = []) async throws -> [(Int64, MlsClaimed)] {
        let d = device
        var mine: Data?
        if user == userID { mine = try d?.accountFingerprint() }
        return try await api.e2eeClaimKeyPackages(userID: user, deviceIDs: devices)
            .filter { !(user == userID && $0.deviceID == deviceID) }
            // A device of mine under another account key is from before I started over: it stays out until linked again.
            .filter { kp in
                guard let mine, let d else { return true }
                return (try? d.keyPackageAccount(keyPackage: kp.data)) == mine
            }
            .map { ($0.deviceID, MlsClaimed(device: MlsMember(userId: user, deviceId: $0.deviceID), keyPackage: $0.data)) }
    }

    private func sendCommit(_ conv: Int64, _ devices: [MlsMember], _ c: MlsCommit) async throws {
        let to = devices.filter { $0 != me }.map(\.deviceId)
        if !to.isEmpty { try await api.e2eeSendMls(conversationID: conv, kind: .commit, epoch: Int64(c.epoch), toDevices: to, payload: c.commit) }
    }

    private func sendWelcome(_ conv: Int64, _ kps: [(Int64, MlsClaimed)], _ c: MlsCommit) async throws {
        if let w = c.welcome { try await api.e2eeSendMls(conversationID: conv, kind: .welcome, epoch: Int64(c.epoch), toDevices: kps.map { $0.0 }, payload: w) }
    }

    private func ensureGroup(_ conv: Int64) async throws {
        if device == nil {
            if needsLink { throw E2eeNeedsLink() }
            throw E2eeNotStarted()
        }
        if hasGroup(conv) {
            // Best effort: a failed check must not stop the message.
            do { try await reconcile(conv) } catch { Self.log("devices check failed: \(error)") }
            do { try await maybeSelfUpdate(conv) } catch { Self.log("key renewal failed: \(error)") }
            if hasGroup(conv) { return }
        }
        // The Welcome may be waiting on the server already.
        try await applyHandshakes()
        if hasGroup(conv) { return }
        guard let d = device else { throw E2eeNotStarted() }
        let chat = try await chatInfo(conv)
        // A group's keys come from its owner's device; anyone else waits for the Welcome.
        if !chat.personal && (chat.owner != userID || chat.started) { throw E2eeNotReady() }
        let state = chat.personal ? personalState(a: userID, b: chat.peer ?? userID) : newGroupState(creator: userID, title: chat.title)
        checked.update { $0[conv] = clock() }
        var kps: [(Int64, MlsClaimed)] = []
        for u in chat.users { kps += try await claim(u) }
        let c = try d.createGroup(conversationId: conv, claimedKps: kps.map { $0.1 }, allowedUsers: chat.users, stateJson: state)
        save()
        vault.setRenewedAt(conversationID: conv, atMs: clock())
        try await sendWelcome(conv, kps, c)
    }

    /// Multi-device: a new device of someone already in the group joins it, a signed-out device or the devices of
    /// someone who left leave it (at most once a minute per chat). Never brings a new person in.
    private func reconcile(_ conv: Int64) async throws {
        let now = clock()
        if now - (checked.get()[conv] ?? 0) < 60_000 { return }
        checked.update { $0[conv] = now }
        try await applyHandshakes()
        guard hasGroup(conv), let d = device else { return }
        let chat = try await chatInfo(conv)
        let allowed = chat.users
        var inGroup = try d.members(conversationId: conv)
        let present = Set(inGroup.map(\.userId))
        let keep = chat.personal ? allowed : allowed.filter { present.contains($0) }
        var want = Set<MlsMember>()
        for u in keep { for dev in try await api.e2eeDevices(userID: u) { want.insert(MlsMember(userId: u, deviceId: dev)) } }
        if want.isEmpty { return }
        want.insert(me)
        let gone = inGroup.filter { !want.contains($0) }
        if !gone.isEmpty {
            let c = try d.removeDevices(conversationId: conv, devices: gone)
            save()
            inGroup.removeAll { gone.contains($0) }
            try await sendCommit(conv, inGroup, c)
            note(conv, c.changes)
        }
        let missing = want.filter { !inGroup.contains($0) }
        if missing.isEmpty { return }
        var kps: [(Int64, MlsClaimed)] = []
        for (u, devs) in Dictionary(grouping: missing, by: \.userId) { kps += try await claim(u, devices: devs.map(\.deviceId)) }
        if kps.isEmpty { return }
        let c = try d.addDevices(conversationId: conv, claimedKps: kps.map { $0.1 }, allowedUsers: allowed)
        save()
        try await sendCommit(conv, inGroup, c)
        try await sendWelcome(conv, kps, c)
        note(conv, c.changes)
    }

    /// Brings people into an encrypted group right after the user added them on the server. Throws
    /// `MlsError.Rejected` when the group's rules don't let this account.
    public func addPeople(conversationID conv: Int64, users: [Int64]) async throws {
        try await lock.withLock {
            if device == nil { throw E2eeNotReady() }
            if !hasGroup(conv) { try await ensureGroup(conv) }
            guard let d = device else { throw E2eeNotReady() }
            let allowed = try await memberUsers(conv)
            let inGroup = try d.members(conversationId: conv)
            var kps: [(Int64, MlsClaimed)] = []
            for u in users { kps += try await claim(u) }
            if kps.isEmpty { return }
            let c = try d.addPeople(conversationId: conv, claimedKps: kps.map { $0.1 }, allowedUsers: allowed)
            save()
            try await sendCommit(conv, inGroup, c)
            try await sendWelcome(conv, kps, c)
            note(conv, c.changes)
        }
    }

    /// A new encrypted group: its owner's device makes the group's keys right away.
    public func createKeys(conversationID conv: Int64) async throws {
        try await lock.withLock { try await ensureGroup(conv) }
    }

    /// Whether this account may bring people into an encrypted group, by the group's own rules. nil — no keys yet.
    public func mayAddPeople(conversationID conv: Int64) -> Bool? {
        guard let s = stateOf(conv) else { return nil }
        guard s["kind"] as? String == "group" else { return false }
        let admins = (s["admins"] as? [Any])?.compactMap { $0 as? String } ?? []
        return s["add"] as? String == "everyone" || admins.contains(String(userID))
    }

    private func stateOf(_ conv: Int64) -> [String: Any]? { groupState(conversationID: conv).flatMap(E2eeJSON.object) }
    private func kindOf(_ conv: Int64) -> String? { stateOf(conv)?["kind"] as? String }

    /// The group's rules, title, description and avatar as its members' devices hold them (JSON; nil without a group).
    public func groupState(conversationID conv: Int64) -> String? { try? device?.groupState(conversationId: conv) }

    /// Post-compromise security: a week after this device's keys in the group were last renewed, it renews them.
    private func maybeSelfUpdate(_ conv: Int64) async throws {
        let now = clock()
        guard let last = vault.renewedAt(conversationID: conv) else { return vault.setRenewedAt(conversationID: conv, atMs: now) }
        if now - last < Self.selfUpdateEveryMs { return }
        guard let d = device else { return }
        let devices = try d.members(conversationId: conv)
        let c = try d.selfUpdate(conversationId: conv)
        save()
        try await sendCommit(conv, devices, c)
        vault.setRenewedAt(conversationID: conv, atMs: now)
    }

    /// The franking commitment travels beside the ciphertext (for the server) and inside its authenticated data.
    public struct Sealed: Sendable {
        public let ciphertext: Data
        public let epoch: Int64
        public let commitment: Data
        public let payload: E2eePayload
    }

    /// Encrypts a text (and its attachments, already uploaded encrypted) for a chat (what goes into `messages.send`).
    public func encrypt(conversationID conv: Int64, text: String, replyTo: Int64?, files: [E2eeFile] = [], forward: E2eeForward? = nil, contact: E2eeContact? = nil) async throws -> Sealed {
        try await seal(conv, E2eePayload(text: text, replyTo: replyTo, files: files, forward: forward, contact: contact))
    }

    /// Encrypts an edit (§3.2): the whole message again with the new text, naming the message it replaces.
    public func encryptEdit(conversationID conv: Int64, message: Int64, before: E2eePayload?, text: String) async throws -> Sealed {
        try await seal(conv, E2eePayload(text: text, replyTo: before?.replyTo, files: before?.files ?? [], edits: message, forward: before?.forward, contact: before?.contact))
    }

    private func seal(_ conv: Int64, _ base: E2eePayload) async throws -> Sealed {
        try await lock.withLock {
            if device == nil && needsLink { throw E2eeNeedsLink() }
            try await ensureGroup(conv)
            guard let d = device else { throw E2eeNotStarted() }
            let kf = frankingKey()
            let commitment = frankingCommitment(kf: kf, conversationId: conv, senderUserId: userID, text: base.text)
            var p = base
            p.kf = B64.enc(kf)
            let out = try d.encrypt(conversationId: conv, body: Data(p.wire().utf8), commitment: commitment)
            save()
            return Sealed(ciphertext: out.ciphertext, epoch: Int64(out.epoch), commitment: commitment, payload: p)
        }
    }

    /// Layer 26, «Отправить, когда будет в сети»: kept under its ciphertext's fingerprint until it comes back.
    public func keepScheduled(conversationID conv: Int64, _ sealed: Sealed) {
        var p = sealed.payload
        p.author = userID
        p.cx = e2eeFingerprint(sealed.ciphertext)
        vault.saveExtra(conversationID: conv, key: "sx" + e2eeFingerprint(sealed.ciphertext), json: p.stored())
    }

    public func scheduledPlain(conversationID conv: Int64, ciphertext: Data) -> E2eePayload? {
        vault.loadExtra(conversationID: conv, key: "sx" + e2eeFingerprint(ciphertext)).flatMap(E2eePayload.parse)
    }

    /// Encrypts my whole set of reactions on a message (§3.2). → ciphertext and epoch.
    public func encryptReactions(conversationID conv: Int64, message msg: Int64, emoji: [String]) async throws -> (Data, Int64) {
        try await lock.withLock {
            if device == nil && needsLink { throw E2eeNeedsLink() }
            try await ensureGroup(conv)
            guard let d = device else { throw E2eeNotStarted() }
            let set = Array(emoji.suffix(E2eeReactionSet.max))
            // Reactions carry no franking: an empty commitment.
            let out = try d.encrypt(conversationId: conv, body: Data(E2eeReactionSet.wire(message: msg, emoji: set).utf8), commitment: Data(count: 32))
            save()
            vault.saveExtra(conversationID: conv, key: "rm\(msg)", json: E2eeJSON.string(["s": set, "cx": e2eeFingerprint(out.ciphertext)]))
            return (out.ciphertext, Int64(out.epoch))
        }
    }

    public func forgetMyReactions(conversationID conv: Int64, message msg: Int64) {
        vault.saveExtra(conversationID: conv, key: "rm\(msg)", json: E2eeJSON.string(["s": [String]()]))
    }

    /// The opened reaction sets of a message: user → emoji (nil — not opened here).
    public func reactionsOf(conversationID conv: Int64, message msg: Int64) -> [Int64: [String]]? {
        reactionSets.get()[Self.key(conv, msg)]
    }

    public func openReactions(conversationID conv: Int64, message msg: Int64, entries: [E2eeSealedReaction]) async {
        await lock.withLock {
            var sets: [Int64: [String]] = [:]
            for r in entries { if let s = openReactionSet(conv, msg, r), !s.isEmpty { sets[r.userID] = s } }
            reactionSets.update { $0[Self.key(conv, msg)] = sets }
        }
    }

    private func emojiOf(_ json: String?) -> [String]? {
        guard let json, let o = E2eeJSON.object(json), let a = o["s"] as? [Any] else { return nil }
        return a.compactMap { $0 as? String }
    }

    private func openReactionSet(_ conv: Int64, _ msg: Int64, _ r: E2eeSealedReaction) -> [String]? {
        if let s = emojiOf(vault.loadExtra(conversationID: conv, key: "r\(r.id)")) { return s }
        let s: [String]
        if r.userID == userID && r.senderDeviceID == deviceID {
            // Sent from here: MLS doesn't open it; what I kept is the set, if it is this very ciphertext.
            let mine = vault.loadExtra(conversationID: conv, key: "rm\(msg)")
            let kept = emojiOf(mine)
            guard let mine, E2eeJSON.object(mine)?["cx"] as? String == e2eeFingerprint(r.ciphertext) else { return kept }
            guard let k = kept else { return nil }
            s = k
        } else {
            guard let d = device, hasGroup(conv) else { return nil }
            do {
                let opened = try d.decrypt(conversationId: conv, ciphertext: r.ciphertext, expectedSenderUser: r.userID)
                save()
                s = E2eeReactionSet.parse(String(decoding: opened.body, as: UTF8.self), message: msg) ?? []
            } catch MlsError.Rejected {
                Self.log("reaction \(conv)/\(msg) refused")
                s = []
            } catch {
                return nil
            }
        }
        vault.saveExtra(conversationID: conv, key: "r\(r.id)", json: E2eeJSON.string(["s": s]))
        return s
    }

    /// The safety number with the other person of a personal chat (nil until the chat's group exists here).
    public func safetyNumber(conversationID conv: Int64, peer: Int64) -> String? {
        try? device?.safetyNumber(conversationId: conv, a: userID, b: peer)
    }

    /// My message went: keep it (MLS doesn't let the sender open its own message).
    public func keepMine(conversationID conv: Int64, message msg: Int64, payload p: E2eePayload, atMs: Int64, ciphertext: Data? = nil) {
        var kept = p
        kept.author = userID
        kept.atMs = atMs
        kept.cx = ciphertext.map(e2eeFingerprint) ?? p.cx
        plain.update { $0[Self.key(conv, msg)] = kept }
        vault.savePlain(conversationID: conv, messageID: msg, json: kept.stored())
    }

    /// Opens an incoming message once (then from the vault); held back until its group's Welcome arrives.
    public func open(
        conversationID conv: Int64, message msg: Int64, author: Int64, ciphertext: Data, commitment: Data?, tag: Data?,
        atMs: Int64, edited: Bool = false
    ) async -> E2eePayload? {
        await lock.withLock {
            let h = Held(conv: conv, msg: msg, author: author, ciphertext: ciphertext, commitment: commitment, tag: tag, atMs: atMs)
            let kept = plainOf(conv, msg)
            if let kept, kept.cx.map({ $0 == h.cx }) ?? !edited { return kept }
            // My message that waited for the other person to come online: sent from here, so kept here.
            if author == userID, kept == nil, let p = scheduledPlain(conversationID: conv, ciphertext: ciphertext), p.cx == h.cx {
                keepMine(conversationID: conv, message: msg, payload: p, atMs: atMs, ciphertext: ciphertext)
                vault.saveExtra(conversationID: conv, key: "sx" + h.cx, json: "")
                return plainOf(conv, msg)
            }
            if device != nil && !hasGroup(conv) { try? await applyHandshakes() }
            if let p = openNow(h, kept: kept) { return p }
            if !hasGroup(conv) {
                pending.update { $0[Self.key(conv, msg)] = h }
                return nil
            }
            // The group is here but the message doesn't open: maybe a commit is still queued — catch up once.
            try? await applyHandshakes()
            if let p = openNow(h, kept: nil) { return p }
            return keepUnreadable(h, E2eeText.beforeSignIn)
        }
    }

    /// An encrypted message this device hasn't read in this version yet (a new one, or an edit).
    public func needsOpening(_ msg: Cordice_V1_Message) -> Bool {
        guard case .regular(let m)? = msg.kind, m.hasCiphertext, !m.hasBody, m.hasAuthorID else { return false }
        guard let k = plainOf(m.conversationID, m.id) else { return true }
        return !(k.cx.map { $0 == e2eeFingerprint(m.ciphertext) } ?? !m.hasEditedAtMs)
    }

    /// Opens the encrypted messages of a page (or of an update) before they are mapped: each opens once, then from the
    /// vault. `skipMine`: a live update of my own message — sent from here it can't be opened, `keepMine` keeps it.
    public func openAll(_ messages: [Cordice_V1_Message], skipMine: Bool = false) async {
        for msg in messages where needsOpening(msg) {
            guard case .regular(let m)? = msg.kind else { continue }
            if skipMine && m.authorID == userID { continue }
            _ = await open(
                conversationID: m.conversationID, message: m.id, author: m.authorID, ciphertext: m.ciphertext,
                commitment: m.hasFrankingCommitment ? m.frankingCommitment : nil, tag: m.hasFrankingTag ? m.frankingTag : nil,
                atMs: m.createdAtMs, edited: m.hasEditedAtMs
            )
        }
    }

    private func keepUnreadable(_ h: Held, _ text: String) -> E2eePayload {
        let p = E2eePayload(text: text, cx: h.cx, author: h.author, atMs: h.atMs, unreadable: true)
        plain.update { $0[Self.key(h.conv, h.msg)] = p }
        vault.savePlain(conversationID: h.conv, messageID: h.msg, json: p.stored())
        return p
    }

    private func openNow(_ h: Held, kept: E2eePayload?) -> E2eePayload? {
        func keepOld(_ refused: Bool) -> E2eePayload? {
            guard var k = kept else { return nil }
            if refused {
                k.cx = h.cx
                vault.savePlain(conversationID: h.conv, messageID: h.msg, json: k.stored())
            }
            plain.update { $0[Self.key(h.conv, h.msg)] = kept }
            return kept
        }
        guard let d = device else { return keepOld(false) }
        let opened: MlsDecrypted
        do {
            opened = try d.decrypt(conversationId: h.conv, ciphertext: h.ciphertext, expectedSenderUser: h.author)
        } catch MlsError.Rejected(let why) {
            Self.log("message \(h.conv)/\(h.msg) refused: \(why)")
            return kept != nil ? keepOld(true) : keepUnreadable(h, E2eeText.rejected)
        } catch {
            guard let old = decryptOld(h.conv, h.ciphertext, h.author) else { return keepOld(false) }
            opened = old
        }
        save()
        let parsed = E2eePayload.parse(String(decoding: opened.body, as: UTF8.self))
        // A replacement must be an edit of this very message; an edit must not be moved under another one.
        if let kept, !kept.unreadable, parsed?.edits != h.msg { return keepOld(true) }
        guard var p = parsed, p.edits == nil || p.edits == h.msg else { return keepUnreadable(h, E2eeText.rejected) }
        // Franking: the key inside must open the commitment the message carries, and the server must have delivered
        // that very commitment.
        let authentic: Bool = {
            guard let kfs = p.kf, let kf = B64.dec(kfs) else { return false }
            if let c = h.commitment, c != opened.commitment { return false }
            return frankingVerify(kf: kf, conversationId: h.conv, senderUserId: h.author, text: p.text, commitment: opened.commitment)
        }()
        if !authentic {
            p.text = E2eeText.altered
            p.files = []
            p.unreadable = true
        } else {
            p.commitment = B64.enc(opened.commitment)
            p.tag = h.tag.map(B64.enc)
        }
        p.author = h.author
        p.atMs = h.atMs
        p.cx = h.cx
        plain.update { $0[Self.key(h.conv, h.msg)] = p }
        vault.savePlain(conversationID: h.conv, messageID: h.msg, json: p.stored())
        return p
    }

    /// Signed out: nothing decrypted stays in memory, and the vault (state, messages, key) is deleted.
    public func wipe() {
        background?.cancel()
        plain.set([:])
        reactionSets.set([:])
        pending.set([:])
        device = nil
        changed.set([:])
        vault.wipe()
    }

    /// Local search (the server has only ciphertext): every word of the query starts a word of the text.
    public func search(conversationID conv: Int64?, query: String, limit: Int = 50) -> [(Int64, Int64, E2eePayload)] {
        let terms = Self.norm(query).split(whereSeparator: \.isWhitespace).map(String.init)
        if terms.isEmpty { return [] }
        return vault.allPlain(conversationID: conv)
            .compactMap { c, m, j in E2eePayload.parse(j).map { (c, m, $0) } }
            .filter { _, _, p in
                guard !p.unreadable else { return false }
                let words = Self.norm(p.text).split { !($0.isLetter || $0.isNumber) }.map(String.init)
                return terms.allSatisfy { t in words.contains { $0.hasPrefix(t) } }
            }
            .sorted { ($0.2.atMs ?? 0) > ($1.2.atMs ?? 0) }
            .prefix(limit)
            .map { $0 }
    }

    public static func norm(_ s: String) -> String { s.lowercased().replacingOccurrences(of: "ё", with: "е") }
}
