import CordiceKit
import Foundation
import Observation

/// The end-to-end keys of the room I am in (cordice-docs/security/calls-e2ee.md, `cordice-call-v1`):
/// a fresh X25519 pair per room connection, the leader's epochs (`CallKeyEngine`, pure and
/// tested in CordiceKit), the 250 ms batching, sending shares, and every new key handed to
/// LiveKit (`onKey`). The UI reads `epoch` and `emoji` (the lock in the call screens).
@MainActor
@Observable
final class CallKeys {
    /// The epoch in use; nil before the first key («Обмен ключами…»).
    private(set) var epoch: UInt32?
    /// The 4 emoji people compare for this epoch.
    private(set) var emoji: [String] = []

    /// A new epoch key for LiveKit: the passphrase and its key ring slot.
    @ObservationIgnored var onKey: ((_ passphrase: String, _ index: Int32) -> Void)?

    @ObservationIgnored private let connection: Connection
    @ObservationIgnored private var engine: CallKeyEngine?
    @ObservationIgnored private(set) var conversationID: Int64?
    @ObservationIgnored private var batch: Task<Void, Never>?
    @ObservationIgnored private var expiry: Task<Void, Never>?

    init(connection: Connection) {
        self.connection = connection
    }

    /// A new room connection: a new key pair (the private key never leaves this object).
    /// Returns the public key for `voice.publishCallKey`.
    func start(conversationID: Int64, room: String, myUserID: Int64) -> Data {
        stop()
        let name = room.isEmpty ? CallKeyEngine.roomName(conversationID: conversationID) : room
        let engine = CallKeyEngine(room: name, myUserID: myUserID, privateKey: CallCrypto.newKeyPair())
        self.engine = engine
        self.conversationID = conversationID
        return engine.myPubkey
    }

    /// My public key in the current room (published again after a reconnect).
    var pubkey: Data? { engine?.myPubkey }

    /// Left the room: the keys are forgotten.
    func stop() {
        batch?.cancel()
        batch = nil
        expiry?.cancel()
        expiry = nil
        engine = nil
        conversationID = nil
        epoch = nil
        emoji = []
    }

    // MARK: Inputs (CallManager routes them here)

    /// The voice states of my room changed (or were loaded).
    func setMembers(_ states: [Cordice_V1_VoiceState]) {
        guard engine != nil else { return }
        let members = states.compactMap { CallMember($0) }
        if let key = engine?.setMembers(members, now: Date()) { install(key) }
        scheduleBatch()
        scheduleExpiry()
    }

    /// `UpdateCallKeyShare`.
    func receive(_ u: Cordice_V1_UpdateCallKeyShare) {
        guard engine != nil, u.conversationID == conversationID else { return }
        switch engine?.receive(CallShareIn(u), now: Date()) {
        case .accepted(let key)?:
            install(key)
        case .buffered?:
            scheduleExpiry()
        default:
            break
        }
    }

    /// `UpdateCallRekey`: someone is out — the leader starts a random epoch.
    func rekey(_ u: Cordice_V1_UpdateCallRekey) {
        guard engine != nil, u.conversationID == conversationID else { return }
        if engine?.rekey(userID: u.userID) == true { scheduleBatch() }
    }

    // MARK: Data messages

    /// Seals a data message with the current epoch (nil before the first key: not sent).
    func sealData(_ payload: Data) -> Data? {
        engine?.sealData(payload)
    }

    /// Opens a data message; nil (dropped) for anything that is not a valid packet of a known epoch.
    func openData(_ packet: Data, identity: String) -> Data? {
        engine?.openData(packet, identity: identity)
    }

    // MARK: Private

    /// Changes are collected for 250 ms and handled as one epoch.
    private func scheduleBatch() {
        guard batch == nil else { return }
        batch = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(CallKeyEngine.batchDelay * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.batch = nil
            self.runLeader()
        }
    }

    private func runLeader() {
        guard let conversationID, let next = engine?.leaderStep() else { return }
        install(next.epoch)
        guard !next.shares.isEmpty else { return }
        let client = connection.client
        let epoch = next.epoch.epoch
        Task { [weak self] in
            // Not idempotent on the wire, so the RPC layer does not replay it: a few tries here
            // while this epoch is still the one in use (a stale share is dropped by everyone).
            for attempt in 0..<3 {
                do {
                    try await client.sendKeyShares(conversationID: conversationID, epoch: epoch, shares: next.shares)
                    return
                } catch {
                    guard attempt < 2 else { return }
                    try? await Task.sleep(nanoseconds: 1_000_000_000)
                    guard let self, self.conversationID == conversationID, self.epoch == epoch else { return }
                }
            }
        }
    }

    /// Early shares that never matched the leader are dropped after 3 s.
    private func scheduleExpiry() {
        guard engine?.hasPending == true, expiry == nil else { return }
        expiry = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(CallKeyEngine.pendingLifetime * 1_000_000_000))
            guard !Task.isCancelled, let self else { return }
            self.expiry = nil
            self.engine?.expirePending(now: Date())
            self.scheduleExpiry()
        }
    }

    private func install(_ key: CallEpochKey) {
        guard let room = engine?.room else { return }
        epoch = key.epoch
        emoji = key.emoji
        onKey?(CallCrypto.livekitPassphrase(key.key, room: room, epoch: key.epoch), CallCrypto.keyIndex(epoch: key.epoch))
    }
}
