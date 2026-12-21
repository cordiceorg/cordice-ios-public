import CryptoKit
import Foundation

/// A participant of an encrypted call: a voice state of the room that carries `call_pubkey`.
public struct CallMember: Equatable, Sendable {
    public var userID: Int64
    public var joinedAtMs: Int64
    /// The ephemeral X25519 public key of the device in the call (32 bytes).
    public var pubkey: Data

    public init(userID: Int64, joinedAtMs: Int64, pubkey: Data) {
        self.userID = userID
        self.joinedAtMs = joinedAtMs
        self.pubkey = pubkey
    }

    /// nil while the person has not published a key (not a participant yet).
    public init?(_ state: Cordice_V1_VoiceState) {
        guard state.hasCallPubkey, state.callPubkey.count == 32 else { return nil }
        self.init(userID: state.userID, joinedAtMs: state.joinedAtMs, pubkey: state.callPubkey)
    }
}

/// A key share addressed to me (`UpdateCallKeyShare`).
public struct CallShareIn: Equatable, Sendable {
    public var epoch: UInt32
    public var fromUserID: Int64
    public var senderPubkey: Data
    public var recipientPubkey: Data
    public var blob: Data

    public init(epoch: UInt32, fromUserID: Int64, senderPubkey: Data, recipientPubkey: Data, blob: Data) {
        self.epoch = epoch
        self.fromUserID = fromUserID
        self.senderPubkey = senderPubkey
        self.recipientPubkey = recipientPubkey
        self.blob = blob
    }

    public init(_ u: Cordice_V1_UpdateCallKeyShare) {
        self.init(epoch: u.epoch, fromUserID: u.fromUserID, senderPubkey: u.senderPubkey, recipientPubkey: u.recipientPubkey, blob: u.blob)
    }
}

/// A share the leader sends (`CallKeyShare` in `voice.sendKeyShares`).
public struct CallShareOut: Equatable, Sendable {
    public var userID: Int64
    public var recipientPubkey: Data
    public var blob: Data
}

/// The key the call uses now, with the emoji people compare.
public struct CallEpochKey: Equatable, Sendable {
    public var epoch: UInt32
    public var key: Data
    public var emoji: [String]
}

/// What the leader does at the end of a batch: a new epoch and its shares (empty when alone).
public struct CallKeyDistribution: Equatable, Sendable {
    public var epoch: CallEpochKey
    public var shares: [CallShareOut]
    /// A new random key (first key, someone left, a new leader); otherwise `ratchet(K_e)`.
    public var fresh: Bool
}

public enum CallShareResult: Equatable, Sendable {
    case accepted(CallEpochKey)
    /// Not from the leader I see (yet): kept for up to `CallKeyEngine.pendingLifetime` and
    /// checked again when the voice states change.
    case buffered
    case rejected
}

/// The key leader state machine of `cordice-call-v1` (spec §2–3), without timers or I/O:
/// the app feeds it the room's voice states, incoming shares and rekeys, runs `leaderStep()`
/// 250 ms after a change, and installs whatever key comes out (`current`) into LiveKit.
public struct CallKeyEngine {
    /// Early shares wait this long for the voice state that makes their sender the leader.
    public static let pendingLifetime: TimeInterval = 3
    /// Membership changes are batched for this long before the leader acts.
    public static let batchDelay: TimeInterval = 0.25

    public let room: String
    public let myUserID: Int64
    public let myPubkey: Data
    private let privateKey: Curve25519.KeyAgreement.PrivateKey
    private let makeKey: () -> Data
    private let makeNonce: () -> Data

    /// Participants by user id (only voice states with a published key).
    public private(set) var members: [Int64: CallMember] = [:]
    /// The key in use (nil before the first one: «Обмен ключами…»).
    public private(set) var current: CallEpochKey?
    /// Keys of the last 16 epochs, for data messages still in flight.
    public private(set) var keys: [UInt32: Data] = [:]
    /// The highest epoch I ever held (a new leader continues from here).
    public private(set) var maxKnownEpoch: UInt32 = 0
    /// Who got the key of the epoch I distributed as the leader (user → key). nil: I did not
    /// distribute the current epoch (a follower, or a leader that just took over).
    private var distributedTo: [Int64: Data]?
    /// Someone left (`UpdateCallRekey`): the next epoch must be random, not a ratchet.
    private var needsFresh = false
    private var pending: [(share: CallShareIn, until: Date)] = []
    /// A sender: a person with one call key (a reconnect with a new key starts over).
    private struct Sender: Hashable {
        let userID: Int64
        let pubkey: Data
    }
    /// The last epoch accepted from each sender (spec §3, rule 3).
    private var acceptedFrom: [Sender: UInt32] = [:]

    public init(
        room: String, myUserID: Int64, privateKey: Curve25519.KeyAgreement.PrivateKey,
        makeKey: @escaping () -> Data = CallCrypto.randomKey,
        makeNonce: @escaping () -> Data = CallCrypto.randomNonce
    ) {
        self.room = room
        self.myUserID = myUserID
        self.privateKey = privateKey
        self.myPubkey = privateKey.publicKey.rawRepresentation
        self.makeKey = makeKey
        self.makeNonce = makeNonce
    }

    /// The LiveKit room name of a conversation (`VoiceToken.room`).
    public static func roomName(conversationID: Int64) -> String { "conv_\(conversationID)" }

    /// The participant with the smallest `(joined_at_ms, user_id)`.
    public static func leader(of members: [CallMember]) -> CallMember? {
        members.min { ($0.joinedAtMs, $0.userID) < ($1.joinedAtMs, $1.userID) }
    }

    public var leader: CallMember? { Self.leader(of: Array(members.values)) }

    /// I am the leader, and the server has my current key (not one from a previous connection).
    public var isLeader: Bool {
        guard let l = leader else { return false }
        return l.userID == myUserID && l.pubkey == myPubkey
    }

    // MARK: Inputs

    /// The room's participants changed (voice states). Rechecks early shares; returns a key
    /// accepted from them, if any.
    public mutating func setMembers(_ list: [CallMember], now: Date) -> CallEpochKey? {
        var next: [Int64: CallMember] = [:]
        for m in list where m.pubkey.count == 32 { next[m.userID] = m }
        members = next
        if !isLeader { distributedTo = nil }
        return recheckPending(now: now)
    }

    /// `UpdateCallRekey`: `userID` is out of the call (left, kicked, banned, lost CONNECT).
    /// Returns whether the leader has something to do.
    @discardableResult
    public mutating func rekey(userID: Int64) -> Bool {
        let known = members[userID] != nil || distributedTo?[userID] != nil
        guard known, userID != myUserID else { return false }
        members[userID] = nil
        needsFresh = true
        return true
    }

    /// A share addressed to me arrived.
    public mutating func receive(_ share: CallShareIn, now: Date) -> CallShareResult {
        guard share.recipientPubkey == myPubkey else { return .rejected }
        // Newer than anything this sender gave me before (a replay is refused). Not compared with
        // the current epoch: a new leader's epoch may equal the one of a leader I saw briefly.
        guard share.epoch > (acceptedFrom[Sender(userID: share.fromUserID, pubkey: share.senderPubkey)] ?? 0) else { return .rejected }
        guard let l = leader, l.userID != myUserID, l.userID == share.fromUserID, l.pubkey == share.senderPubkey else {
            pending.removeAll { $0.until <= now }
            if pending.count >= 32 { pending.removeFirst() }
            pending.append((share, now.addingTimeInterval(Self.pendingLifetime)))
            return .buffered
        }
        guard let key = try? CallCrypto.unwrapShare(
            blob: share.blob, recipient: privateKey, recipientUser: myUserID,
            senderPub: share.senderPubkey, senderUser: share.fromUserID, room: room, epoch: share.epoch
        ) else { return .rejected }
        distributedTo = nil
        acceptedFrom[Sender(userID: share.fromUserID, pubkey: share.senderPubkey)] = share.epoch
        return .accepted(install(epoch: share.epoch, key: key))
    }

    /// Drops early shares that waited too long.
    public mutating func expirePending(now: Date) {
        pending.removeAll { $0.until <= now }
    }

    public var hasPending: Bool { !pending.isEmpty }

    // MARK: The leader

    /// The end of a batch: if I am the leader and the participants changed since my last epoch
    /// (or there is no key yet), a new epoch — ratchet when people only came, a random key when
    /// someone left or I just became the leader. nil when there is nothing to do.
    public mutating func leaderStep() -> CallKeyDistribution? {
        guard isLeader else {
            distributedTo = nil
            return nil
        }
        let now = members.mapValues(\.pubkey)
        let epoch: UInt32
        let key: Data
        var fresh = true
        if let sent = distributedTo, let cur = current, cur.epoch >= maxKnownEpoch {
            let someoneLeft = sent.keys.contains { now[$0] == nil }
            let someoneCame = now.contains { sent[$0.key] != $0.value }
            guard someoneLeft || someoneCame || needsFresh else { return nil }
            epoch = cur.epoch &+ 1
            if someoneLeft || needsFresh {
                key = makeKey()
            } else {
                key = CallCrypto.ratchet(cur.key, room: room, nextEpoch: epoch)
                fresh = false
            }
        } else {
            // The first key of the call, or I took over from a leader that left.
            epoch = maxKnownEpoch &+ 1
            key = makeKey()
        }
        needsFresh = false
        let shares: [CallShareOut] = members.values
            .filter { $0.userID != myUserID }
            .sorted { $0.userID < $1.userID }
            .compactMap { m in
                guard let blob = try? CallCrypto.wrapShare(
                    epochKey: key, sender: privateKey, senderUser: myUserID,
                    recipientPub: m.pubkey, recipientUser: m.userID, room: room, epoch: epoch, nonce: makeNonce()
                ) else { return nil }
                return CallShareOut(userID: m.userID, recipientPubkey: m.pubkey, blob: blob)
            }
        let installed = install(epoch: epoch, key: key)
        distributedTo = now
        return CallKeyDistribution(epoch: installed, shares: shares, fresh: fresh)
    }

    // MARK: Data messages

    /// Encrypts a data message with the current epoch (nil before the first key: nothing is sent).
    public func sealData(_ payload: Data) -> Data? {
        guard let cur = current else { return nil }
        return try? CallCrypto.sealData(payload, epochKey: cur.key, epoch: cur.epoch, room: room, identity: String(myUserID), nonce: makeNonce())
    }

    /// Opens a data message from `identity`; nil for anything that is not a valid `CDC1` packet
    /// of a known epoch (dropped, never shown as plaintext).
    public func openData(_ packet: Data, identity: String) -> Data? {
        try? CallCrypto.openData(packet, room: room, identity: identity) { keys[$0] }
    }

    // MARK: Private

    private mutating func install(epoch: UInt32, key: Data) -> CallEpochKey {
        var pubkeys = members.values.map(\.pubkey)
        pubkeys.append(myPubkey)
        let next = CallEpochKey(epoch: epoch, key: key, emoji: CallCrypto.sasEmoji(room: room, epoch: epoch, pubkeys: pubkeys))
        current = next
        keys[epoch] = key
        if keys.count > Int(CallCrypto.keyRingSize) {
            for old in keys.keys.sorted().prefix(keys.count - Int(CallCrypto.keyRingSize)) { keys[old] = nil }
        }
        maxKnownEpoch = max(maxKnownEpoch, epoch)
        return next
    }

    private mutating func recheckPending(now: Date) -> CallEpochKey? {
        pending.removeAll { $0.until <= now }
        guard !pending.isEmpty else { return nil }
        let waiting = pending.sorted { $0.share.epoch < $1.share.epoch }
        pending = []
        var accepted: CallEpochKey?
        for item in waiting {
            switch receive(item.share, now: now) {
            case .accepted(let k): accepted = k
            case .buffered:
                // `receive` re-buffered it with a fresh deadline: keep the original one.
                if let i = pending.lastIndex(where: { $0.share == item.share }) { pending[i].until = item.until }
            case .rejected: break
            }
        }
        return accepted
    }
}
