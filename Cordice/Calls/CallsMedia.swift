import AVFoundation
import LiveKit
import SwiftUI
import UIKit

// The media side of calls and voice rooms: one LiveKit room at a time.
//
// This file is the only place that touches the LiveKit SDK (2.x). It deliberately does not import
// CordiceKit, so LiveKit's own `ConnectionState` / `Room` names never clash with ours; the rest of
// the app sees plain user ids (`CallsPeer`) and `CallsVideoView`.
//
// Flow (same as web `features/voice/rtc.ts` and Android `CallManager.kt`): the server mints a
// token (`voice.getToken`) → `Room.connect(url:token:)` → microphone (and camera) on → the caller
// reports `voice.join`. LiveKit identity = the Cordice user id as a string.
//
// Every room is end-to-end encrypted (cordice-docs/security/calls-e2ee.md, `cordice-call-v1`): the room is
// created with E2EE already on (a shared-key `BaseKeyProvider`), so nothing leaves the device
// before the first epoch key arrives (`discardFrameWhenCryptorNotReady`) and nothing is ever sent
// in the clear. The keys come from `CallKeys` through `setKey(passphrase:index:)`. Needs LiveKit
// Swift 2.19+: the first version that moves live senders to a new key index (`setCurrentKeyIndex`).

/// One person in the room.
struct CallsPeer: Identifiable, Equatable {
    var userID: Int64
    var isMe: Bool
    var speaking: Bool
    /// A camera track is published and not muted.
    var hasVideo: Bool

    var id: Int64 { userID }
}

@MainActor
final class CallsMedia {
    /// The room went away by itself (network lost for good, removed by the server…). `theirs`:
    /// removed by the server, the room deleted, or I joined from another device (same identity) —
    /// my place in voice is not mine to clear, so the app leaves without `voice.leave`.
    var onDisconnected: ((_ theirs: Bool) -> Void)?
    /// Participants / speakers / tracks changed — refresh the peers.
    var onChange: (() -> Void)?
    /// LiveKit lost the media connection and is getting it back (true), or got it back (false).
    var onReconnecting: ((Bool) -> Void)?
    /// A data message from someone in the room (still sealed: `CallKeys.openData` decides),
    /// with the sender's identity.
    var onData: ((_ packet: Data, _ identity: String) -> Void)?

    // MARK: Audio session (LiveKit 2.x manual control)
    //
    // Assumes LiveKit Swift SDK 2.x with `AudioManager.shared.audioSession.isAutomaticConfigurationEnabled`
    // and `AudioManager.shared.setEngineAvailability(_:)` (`AudioEngineAvailability.default / .none`),
    // the SDK's documented CallKit integration (2.7+; project.yml resolves the newest 2.x). With
    // CallKit the system activates the session: the engine may run only between
    // `provider(_:didActivate:)` and `provider(_:didDeactivate:)`.

    /// Once at start: the app sets the category itself, the engine waits for an active session.
    nonisolated static func useManualAudioSession() {
        AudioManager.shared.audioSession.isAutomaticConfigurationEnabled = false
        try? AudioManager.shared.setEngineAvailability(.none)
    }

    /// The session is active (CallKit's didActivate, or activated by the app without CallKit).
    nonisolated static func audioSessionActivated() {
        try? AudioManager.shared.setEngineAvailability(.default)
    }

    /// The session went away (CallKit's didDeactivate, or the end of a call without CallKit).
    nonisolated static func audioSessionDeactivated() {
        try? AudioManager.shared.setEngineAvailability(.none)
    }

    private var room: Room?
    private var observer: CallsRoomObserver?
    /// The frame encryption keys of the current room (shared-key mode, one ring per room).
    private var keyProvider: BaseKeyProvider?
    private var deafened = false

    var isConnected: Bool { room != nil }

    /// Connects to the room and turns the microphone / camera on.
    func connect(url: String, token: String, microphone: Bool, camera: Bool) async throws {
        await disconnect()
        deafened = false
        let observer = CallsRoomObserver()
        let keyProvider = Self.makeKeyProvider()
        let room = Room(delegate: observer, roomOptions: RoomOptions(e2eeOptions: E2EEOptions(keyProvider: keyProvider)))
        let key = ObjectIdentifier(room)
        observer.events = { [weak self] event in
            Task { @MainActor in self?.handle(event, from: key) }
        }
        self.room = room
        self.observer = observer
        self.keyProvider = keyProvider
        try await room.connect(url: url, token: token)
        guard self.room === room else {
            await room.disconnect()
            throw CancellationError()
        }
        if microphone { _ = try? await room.localParticipant.setMicrophone(enabled: true) }
        if camera { _ = try? await room.localParticipant.setCamera(enabled: true) }
    }

    func disconnect() async {
        keyProvider = nil
        guard let r = room else { return }
        room = nil
        observer = nil
        await r.disconnect()
    }

    // MARK: End-to-end encryption

    /// The same parameters on web, Android and iOS (spec §5): shared key, ratchet salt
    /// `LKFrameEncryptionKey`, window 8, never give up on a sender, a ring of 16 keys, and no
    /// frames out or in before a key is set.
    private static func makeKeyProvider() -> BaseKeyProvider {
        BaseKeyProvider(options: KeyProviderOptions(
            sharedKey: true,
            ratchetSalt: Data("LKFrameEncryptionKey".utf8),
            ratchetWindowSize: 8,
            failureTolerance: -1,
            keyRingSize: 16,
            discardFrameWhenCryptorNotReady: true
        ))
    }

    /// The key of a new epoch: into ring slot `index` (epoch mod 16), and from now on the key my
    /// frames are encrypted with. Frames of the previous epoch still decrypt from their slot.
    func setKey(passphrase: String, index: Int32) {
        guard let keyProvider else { return }
        keyProvider.setKey(key: passphrase, participantId: nil, index: index)
        keyProvider.setCurrentKeyIndex(index)
    }

    /// Sends an already sealed data message (`CallKeys.sealData`) to everyone in the room.
    func publish(sealed packet: Data, reliable: Bool = true) async throws {
        guard let room else { return }
        try await room.localParticipant.publish(data: packet, options: DataPublishOptions(reliable: reliable))
    }

    func setMicrophone(_ on: Bool) async {
        guard let room else { return }
        _ = try? await room.localParticipant.setMicrophone(enabled: on)
    }

    func setCamera(_ on: Bool) async throws {
        guard let room else { return }
        _ = try await room.localParticipant.setCamera(enabled: on)
    }

    /// Front ↔ back camera.
    func flipCamera() async {
        guard let room else { return }
        let publication = room.localParticipant.trackPublications.values.first { $0.kind == .video && $0.source == .camera }
        guard let track = publication?.track as? LocalVideoTrack,
              let capturer = track.capturer as? CameraCapturer else { return }
        _ = try? await capturer.switchCameraPosition()
    }

    /// «Звук выключен»: stop receiving everyone's audio.
    func setDeafened(_ deaf: Bool) async {
        deafened = deaf
        await applyDeafen()
    }

    private func applyDeafen() async {
        guard let room else { return }
        for p in room.remoteParticipants.values {
            for publication in p.trackPublications.values where publication.kind == .audio {
                if let remote = publication as? RemoteTrackPublication {
                    try? await remote.set(enabled: !deafened)
                }
            }
        }
    }

    /// Me first, then everyone else in the order they are known.
    func peers(myID: Int64) -> [CallsPeer] {
        guard let room else { return [] }
        let local = room.localParticipant
        var out = [CallsPeer(userID: myID, isMe: true, speaking: local.isSpeaking, hasVideo: Self.cameraTrack(local) != nil)]
        var others: [CallsPeer] = []
        for p in room.remoteParticipants.values {
            guard let raw = p.identity?.stringValue, let id = Int64(raw), id != myID else { continue }
            others.append(CallsPeer(userID: id, isMe: false, speaking: p.isSpeaking, hasVideo: Self.cameraTrack(p) != nil))
        }
        out.append(contentsOf: others.sorted { $0.userID < $1.userID })
        return out
    }

    /// The camera of a person (or mine), if it is on.
    func videoTrack(userID: Int64, isMe: Bool) -> VideoTrack? {
        guard let room else { return nil }
        if isMe { return Self.cameraTrack(room.localParticipant) }
        for p in room.remoteParticipants.values where p.identity?.stringValue == String(userID) {
            return Self.cameraTrack(p)
        }
        return nil
    }

    private static func cameraTrack(_ p: Participant) -> VideoTrack? {
        for publication in p.trackPublications.values where publication.kind == .video && publication.source == .camera && !publication.isMuted {
            if let track = publication.track as? VideoTrack { return track }
        }
        return nil
    }

    private func handle(_ event: CallsRoomObserver.Event, from key: ObjectIdentifier) {
        guard let room, ObjectIdentifier(room) == key else { return }
        switch event {
        case .changed:
            onChange?()
        case .subscribed:
            if deafened { Task { await applyDeafen() } }
            onChange?()
        case .reconnecting:
            onReconnecting?(true)
        case .reconnected:
            onReconnecting?(false)
        case .data(let packet, let identity):
            onData?(packet, identity)
        case .disconnected(let theirs):
            self.room = nil
            observer = nil
            keyProvider = nil
            onDisconnected?(theirs)
        }
    }
}

/// LiveKit's delegate (called on its own queues) → main-actor events.
private final class CallsRoomObserver: NSObject, RoomDelegate {
    enum Event {
        case changed
        case subscribed
        case reconnecting
        case reconnected
        case data(Data, identity: String)
        case disconnected(theirs: Bool)
    }

    var events: ((Event) -> Void)?
    /// The last reconnecting state sent (both delegate paths below report it).
    private var reconnecting = false
    private let lock = NSLock()

    func room(_ room: Room, participantDidConnect participant: RemoteParticipant) {
        events?(.changed)
    }

    func room(_ room: Room, participantDidDisconnect participant: RemoteParticipant) {
        events?(.changed)
    }

    func room(_ room: Room, didUpdateSpeakingParticipants participants: [Participant]) {
        events?(.changed)
    }

    func room(_ room: Room, participant: RemoteParticipant, didSubscribeTrack publication: RemoteTrackPublication) {
        events?(.subscribed)
    }

    func room(_ room: Room, participant: RemoteParticipant, didUnsubscribeTrack publication: RemoteTrackPublication) {
        events?(.changed)
    }

    func room(_ room: Room, participant: Participant, trackPublication: TrackPublication, didUpdateIsMuted isMuted: Bool) {
        events?(.changed)
    }

    func room(_ room: Room, participant: RemoteParticipant?, didReceiveData data: Data, forTopic topic: String, encryptionType: EncryptionType) {
        // Only people in the room: a server broadcast has no participant and no key to check.
        guard let identity = participant?.identity?.stringValue else { return }
        events?(.data(data, identity: identity))
    }

    func roomIsReconnecting(_ room: Room) {
        setReconnecting(true)
    }

    func roomDidReconnect(_ room: Room) {
        setReconnecting(false)
    }

    func room(_ room: Room, didUpdateConnectionState connectionState: ConnectionState, from oldConnectionState: ConnectionState) {
        if connectionState == .reconnecting {
            setReconnecting(true)
        } else if connectionState == .connected, oldConnectionState == .reconnecting {
            setReconnecting(false)
        }
    }

    private func setReconnecting(_ on: Bool) {
        lock.lock()
        let changed = reconnecting != on
        reconnecting = on
        lock.unlock()
        if changed { events?(on ? .reconnecting : .reconnected) }
    }

    func room(_ room: Room, didDisconnectWithError error: LiveKitError?) {
        // Removed by the server, the room deleted, or my identity joined elsewhere.
        let theirs: Bool
        switch error?.type {
        case .participantRemoved?, .roomDeleted?, .duplicateIdentity?:
            theirs = true
        default:
            theirs = false
        }
        events?(.disconnected(theirs: theirs))
    }
}

/// A person's camera (or mine, mirrored) filling its frame.
struct CallsVideoView: UIViewRepresentable {
    let media: CallsMedia
    let userID: Int64
    let isMe: Bool

    func makeUIView(context: Context) -> VideoView {
        let view = VideoView()
        view.layoutMode = .fill
        view.mirrorMode = isMe ? .mirror : .off
        view.track = media.videoTrack(userID: userID, isMe: isMe)
        return view
    }

    func updateUIView(_ view: VideoView, context: Context) {
        let track = media.videoTrack(userID: userID, isMe: isMe)
        if (view.track as AnyObject?) !== (track as AnyObject?) {
            view.track = track
        }
    }

    static func dismantleUIView(_ view: VideoView, coordinator: ()) {
        view.track = nil
    }
}
