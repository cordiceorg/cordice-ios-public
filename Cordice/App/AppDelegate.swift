import CordiceKit
import UIKit
import UserNotifications

/// UIKit hooks SwiftUI does not cover: the APNs token, notification taps and actions
/// («Ответить», «Прочитано»), the silent «прочитано на другом устройстве» push.
@MainActor
final class AppDelegate: NSObject, UIApplicationDelegate, UNUserNotificationCenterDelegate {
    private(set) lazy var model = AppModel()

    func application(_ application: UIApplication, didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil) -> Bool {
        // First: crashes from here on are saved and sent on the next start (cordice-docs/crowd-testing.md).
        CrashReporter.shared.install()
        CrashReporter.shared.sendPending(rpcURL: AppSettings.serverURL)
        UNUserNotificationCenter.current().delegate = self
        // «Ответить» / «Прочитано» on message notifications (the extension sets the category).
        UNUserNotificationCenter.current().setNotificationCategories(PushCategory.all)
        // PushKit right at launch: a VoIP push that woke the app is delivered once the registry
        // exists, and it must reach CallKit at once.
        model.calls.registerVoIP()
        return true
    }

    func application(_ application: UIApplication, didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data) {
        model.push.didRegister(deviceToken: deviceToken)
    }

    func application(_ application: UIApplication, didFailToRegisterForRemoteNotificationsWithError error: Error) {
        // No push on the simulator / without the entitlement: the app works without it.
    }

    /// Background pushes (`content-available`): `t: read` — the chat was read on another device,
    /// its notifications go and the badge follows. Alerts never come here (they have no
    /// `content-available`), the extension handles them.
    func application(
        _ application: UIApplication,
        didReceiveRemoteNotification userInfo: [AnyHashable: Any],
        fetchCompletionHandler completionHandler: @escaping (UIBackgroundFetchResult) -> Void
    ) {
        guard let payload = PushPayload(userInfo: userInfo), payload.kind == .read else {
            completionHandler(.noData)
            return
        }
        model.applyRead(push: payload) { completionHandler(.newData) }
    }

    // MARK: UNUserNotificationCenterDelegate

    /// In the foreground: no banner for the chat that is already open.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        let payload = PushPayload(userInfo: notification.request.content.userInfo)
        Task { @MainActor in
            if let payload, payload.kind == .callEnd {
                // The call stopped ringing (answered elsewhere / declined / over): nothing to show.
                self.model.calls.callStoppedRinging(conversationID: payload.conversationID, callID: payload.callID)
                Self.removeRinging(conversationID: payload.conversationID)
                completionHandler([])
            } else if let payload, payload.kind == .call, self.model.calls.incoming != nil {
                // The in-app / CallKit screen rings already.
                completionHandler([])
            } else if let id = payload?.conversationID, self.model.isChatOpen(id) {
                completionHandler([])
            } else {
                completionHandler([.banner, .list, .sound])
            }
        }
    }

    /// Delivered «Входящий звонок» notifications of that chat (same rule as the extension).
    nonisolated static func removeRinging(conversationID: Int64?) {
        let center = UNUserNotificationCenter.current()
        center.getDeliveredNotifications { list in
            let ids = list.filter { n in
                guard let p = PushPayload(userInfo: n.request.content.userInfo), p.kind == .call else { return false }
                return conversationID == nil || p.conversationID == conversationID
            }.map(\.request.identifier)
            if !ids.isEmpty { center.removeDeliveredNotifications(withIdentifiers: ids) }
        }
    }

    /// A tap opens the chat (`c`; `g` = the server of a channel). «Ответить» sends the typed text and
    /// reads the chat, «Прочитано» reads it — both without opening the app (see PushActions.swift).
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        let payload = PushPayload(userInfo: response.notification.request.content.userInfo)
        let action = response.actionIdentifier
        let text = (response as? UNTextInputNotificationResponse)?.userText ?? ""
        Task { @MainActor in
            if let payload {
                switch action {
                case PushCategory.replyAction:
                    await self.model.reply(toPush: payload, text: text)
                case PushCategory.readAction:
                    await self.model.markRead(push: payload)
                default:
                    self.model.open(push: payload)
                }
            }
            completionHandler()
        }
    }
}
