import AVFoundation
import CallKit
import Foundation
import UIKit

/// CallKit: the call lives in the system UI too — the green pill, the lock screen, the system
/// incoming-call screen (also when the app was not running: PushKit, `CallsVoIP`), mute from the
/// system UI, «Завершить» from anywhere.
///
/// The in-app buttons go through `CXCallController` transactions (so the system and the app stay in
/// step); every system action comes back here and is forwarded to `CallManager` via the closures.
/// When CallKit refuses a transaction (no CallKit in the region, a system error) the app performs
/// the action itself and activates the audio session itself (`onUnavailable`) — the call never
/// depends on CallKit.
///
/// Audio: CallKit owns the session while it manages a call. LiveKit runs with manual session control
/// (`CallsMedia.useManualAudioSession()`); its engine is allowed to run only between
/// `provider(_:didActivate:)` and `provider(_:didDeactivate:)`.
///
/// An incoming call's CallKit UUID is derived from the Cordice call id, so the VoIP push and
/// `UpdateCall` (whichever comes first) report the same call.
@MainActor
final class CallsKitBridge: NSObject, CXProviderDelegate {
    /// The system «Принять».
    var onAnswer: (() -> Void)?
    /// The system «Отклонить» / «Завершить».
    var onEnd: (() -> Void)?
    /// The system mute button.
    var onMute: ((Bool) -> Void)?
    /// CallKit refused the call: the app runs the audio session itself.
    var onUnavailable: (() -> Void)?
    /// The system activated the audio session for the call (ring-back can play, LiveKit runs).
    var onAudioActivated: (() -> Void)?

    private let provider: CXProvider
    private let controller = CXCallController()
    /// The one call CallKit knows about.
    private(set) var current: UUID?
    /// The Cordice call id of `current` (nil for a voice channel).
    private(set) var currentCallID: Int64?
    /// `current` was started by me (outgoing / joined a room), not reported as incoming.
    private var outgoing = false
    /// CallKit's audio session is active now.
    private(set) var audioActive = false

    override init() {
        let config = CXProviderConfiguration()
        config.supportsVideo = true
        config.maximumCallGroups = 1
        config.maximumCallsPerCallGroup = 1
        config.supportedHandleTypes = [.generic]
        config.includesCallsInRecents = false
        provider = CXProvider(configuration: config)
        super.init()
        // nil queue = the main queue: the delegate below runs on the main thread.
        provider.setDelegate(self, queue: nil)
    }

    /// The same UUID for the same Cordice call (VoIP push and UpdateCall agree on it).
    static func uuid(callID: Int64) -> UUID {
        var bytes = [UInt8](repeating: 0, count: 16)
        let v = UInt64(bitPattern: callID)
        for i in 0..<8 { bytes[8 + i] = UInt8((v >> (8 * UInt64(7 - i))) & 0xFF) }
        // A fixed prefix («cordice» call namespace) and the RFC 4122 version / variant bits.
        bytes[0] = 0xC0; bytes[1] = 0x4D; bytes[2] = 0x1C; bytes[3] = 0xE0
        bytes[6] = 0x40 | (bytes[6] & 0x0F)
        bytes[8] = 0x80 | (bytes[8] & 0x3F)
        return UUID(uuid: (bytes[0], bytes[1], bytes[2], bytes[3], bytes[4], bytes[5], bytes[6], bytes[7],
                           bytes[8], bytes[9], bytes[10], bytes[11], bytes[12], bytes[13], bytes[14], bytes[15]))
    }

    /// CallKit shows this call (ringing or going).
    func has(callID: Int64) -> Bool {
        current != nil && currentCallID == callID
    }

    // MARK: Reporting to the system

    /// Someone calls me. `completion` runs once CallKit took the report (PushKit waits for it).
    /// A call CallKit already shows is reported again with the same UUID (PushKit wants a report
    /// for every push; CallKit answers «already exists» and nothing changes).
    func reportIncoming(callID: Int64, title: String, video: Bool, completion: (() -> Void)? = nil) {
        let id = Self.uuid(callID: callID)
        if current == id {
            provider.reportNewIncomingCall(with: id, update: update(title: title, video: video)) { _ in
                Task { @MainActor in completion?() }
            }
            return
        }
        endCurrent(reason: .remoteEnded)
        current = id
        currentCallID = callID
        outgoing = false
        provider.reportNewIncomingCall(with: id, update: update(title: title, video: video)) { [weak self] error in
            Task { @MainActor in
                completion?()
                guard error != nil, let self, self.current == id else { return }
                // Do Not Disturb, blocked by the system…: the in-app screen still rings.
                self.current = nil
                self.currentCallID = nil
            }
        }
    }

    /// PushKit delivered a call that is already over (or unreadable): it must still be reported —
    /// then it is ended at once.
    func reportEndedAtOnce(callID: Int64?, title: String, completion: @escaping () -> Void) {
        let id = callID.map(Self.uuid(callID:)) ?? UUID()
        provider.reportNewIncomingCall(with: id, update: update(title: title, video: false)) { [weak self] _ in
            Task { @MainActor in
                self?.provider.reportCall(with: id, endedAt: Date(), reason: .remoteEnded)
                completion()
            }
        }
    }

    /// I call / join a room: the system shows it as an outgoing call.
    func startOutgoing(callID: Int64?, title: String, video: Bool) {
        endCurrent(reason: .remoteEnded)
        let id = UUID()
        current = id
        currentCallID = callID
        outgoing = true
        let action = CXStartCallAction(call: id, handle: CXHandle(type: .generic, value: title))
        action.isVideo = video
        controller.request(CXTransaction(action: action)) { [weak self] error in
            guard error != nil else { return }
            Task { @MainActor in
                guard let self, self.current == id else { return }
                self.current = nil
                self.currentCallID = nil
                self.onUnavailable?()
            }
        }
    }

    /// The call I made / joined is connected (answered, or the room is up).
    func reportConnected() {
        guard let id = current, outgoing else { return }
        provider.reportOutgoingCall(with: id, connectedAt: Date())
    }

    func updateTitle(_ title: String, video: Bool) {
        guard let id = current else { return }
        provider.reportCall(with: id, updated: update(title: title, video: video))
    }

    /// The call ended without the system asking (the other side, the server, an error).
    func endCurrent(reason: CXCallEndedReason) {
        guard let id = current else { return }
        current = nil
        currentCallID = nil
        provider.reportCall(with: id, endedAt: Date(), reason: reason)
    }

    /// Ends the CallKit call of that Cordice call, if it is the one shown.
    func end(callID: Int64, reason: CXCallEndedReason) {
        guard has(callID: callID) else { return }
        endCurrent(reason: reason)
    }

    // MARK: In-app buttons → CallKit (with a fallback)

    func requestAnswer(fallback: @escaping () -> Void) {
        guard let id = current else { return fallback() }
        request(CXAnswerCallAction(call: id), fallback: fallback)
    }

    func requestEnd(fallback: @escaping () -> Void) {
        guard let id = current else { return fallback() }
        request(CXEndCallAction(call: id), fallback: fallback)
    }

    func requestMute(_ muted: Bool, fallback: @escaping () -> Void) {
        guard let id = current else { return fallback() }
        request(CXSetMutedCallAction(call: id, muted: muted), fallback: fallback)
    }

    private func request(_ action: CXCallAction, fallback: @escaping () -> Void) {
        controller.request(CXTransaction(action: action)) { error in
            guard error != nil else { return }
            Task { @MainActor in fallback() }
        }
    }

    private func update(title: String, video: Bool) -> CXCallUpdate {
        let u = CXCallUpdate()
        u.remoteHandle = CXHandle(type: .generic, value: title)
        u.localizedCallerName = title
        u.hasVideo = video
        u.supportsHolding = false
        u.supportsGrouping = false
        u.supportsUngrouping = false
        u.supportsDTMF = false
        return u
    }

    // MARK: CXProviderDelegate (main queue)

    nonisolated func providerDidReset(_ provider: CXProvider) {
        MainActor.assumeIsolated {
            if current != nil {
                current = nil
                currentCallID = nil
                onEnd?()
            }
        }
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXStartCallAction) {
        MainActor.assumeIsolated {
            provider.reportOutgoingCall(with: action.callUUID, startedConnectingAt: nil)
        }
        action.fulfill()
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXAnswerCallAction) {
        MainActor.assumeIsolated {
            onAnswer?()
        }
        action.fulfill()
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXEndCallAction) {
        MainActor.assumeIsolated {
            if current == action.callUUID {
                current = nil
                currentCallID = nil
                onEnd?()
            }
        }
        action.fulfill()
    }

    nonisolated func provider(_ provider: CXProvider, perform action: CXSetMutedCallAction) {
        MainActor.assumeIsolated {
            if current == action.callUUID { onMute?(action.isMuted) }
        }
        action.fulfill()
    }

    /// The system activated the session for the call: LiveKit's audio engine may run now.
    nonisolated func provider(_ provider: CXProvider, didActivate audioSession: AVAudioSession) {
        CallsMedia.audioSessionActivated()
        MainActor.assumeIsolated {
            audioActive = true
            onAudioActivated?()
        }
    }

    /// The call is over for the system (it deactivated the session itself — no setActive(false) here).
    nonisolated func provider(_ provider: CXProvider, didDeactivate audioSession: AVAudioSession) {
        CallsMedia.audioSessionDeactivated()
        MainActor.assumeIsolated {
            audioActive = false
        }
    }
}
