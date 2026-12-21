import CordiceKit
import Foundation
import PushKit

/// A ringing call from a VoIP push (`p` = base64 JSON `{"t":"call","c":conv,"u":caller,"n":name,"i":callId,"v":video}`).
struct CallsVoIPCall: Equatable {
    var callID: Int64
    var conversationID: Int64
    var callerID: Int64
    var callerName: String?
    var video: Bool

    init?(payload: [AnyHashable: Any]) {
        guard let p = PushPayload(userInfo: payload), p.kind == .call,
              let callID = p.callID, let conversationID = p.conversationID else { return nil }
        self.callID = callID
        self.conversationID = conversationID
        callerID = p.callerID ?? 0
        callerName = p.senderName
        video = p.video
    }
}

/// PushKit (`.voIP`): the server sends only ringing calls to this token (`PUSH_KIND_APNS_VOIP`,
/// topic `<bundle>.voip`), so a call rings through CallKit also when the app is not running.
///
/// iOS rule: every VoIP push must be reported to CallKit (`reportNewIncomingCall`) before the
/// delegate method returns its completion — otherwise the system kills the app and, after a few
/// times, stops delivering VoIP pushes to it. `onIncoming` is called synchronously on the main
/// queue and must report (CallManager does, even for a call it already knows or that is over).
@MainActor
final class CallsVoIP: NSObject, PKPushRegistryDelegate {
    private static let tokenKey = "cordice.voipToken"

    /// Hex token (the form the server expects); kept to unregister on sign-out.
    private(set) var token: String? = UserDefaults.standard.string(forKey: tokenKey)
    var onToken: ((String) -> Void)?
    /// Report to CallKit, then call the completion (from CallKit's report callback).
    var onIncoming: ((CallsVoIPCall?, @escaping () -> Void) -> Void)?

    private var registry: PKPushRegistry?

    /// Creates the registry (as early as possible after launch: a push that woke the app is
    /// delivered once the registry exists). Idempotent.
    func start() {
        guard registry == nil else { return }
        let r = PKPushRegistry(queue: .main)
        r.delegate = self
        r.desiredPushTypes = [.voIP]
        registry = r
    }

    func forgetToken() {
        token = nil
        UserDefaults.standard.removeObject(forKey: Self.tokenKey)
    }

    // MARK: PKPushRegistryDelegate (main queue)

    nonisolated func pushRegistry(_ registry: PKPushRegistry, didUpdate pushCredentials: PKPushCredentials, for type: PKPushType) {
        guard type == .voIP else { return }
        let hex = pushCredentials.token.map { String(format: "%02x", $0) }.joined()
        MainActor.assumeIsolated {
            token = hex
            UserDefaults.standard.set(hex, forKey: Self.tokenKey)
            onToken?(hex)
        }
    }

    nonisolated func pushRegistry(_ registry: PKPushRegistry, didInvalidatePushTokenFor type: PKPushType) {
        guard type == .voIP else { return }
        MainActor.assumeIsolated { forgetToken() }
    }

    nonisolated func pushRegistry(
        _ registry: PKPushRegistry,
        didReceiveIncomingPushWith payload: PKPushPayload,
        for type: PKPushType,
        completion: @escaping () -> Void
    ) {
        guard type == .voIP else {
            completion()
            return
        }
        let call = CallsVoIPCall(payload: payload.dictionaryPayload)
        MainActor.assumeIsolated {
            if let onIncoming {
                onIncoming(call, completion)
            } else {
                completion()
            }
        }
    }
}
