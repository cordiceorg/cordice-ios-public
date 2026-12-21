import Foundation
import UIKit
import UserNotifications

/// APNs: permission, the device token, and handing it to the server
/// (`account.registerPush{kind: APNS}`), see AppModel.
@MainActor
final class PushRegistrar {
    private static let tokenKey = "cordice.apnsToken"

    /// Hex device token (the form the server expects).
    private(set) var deviceToken: String? = UserDefaults.standard.string(forKey: tokenKey)
    var onToken: ((String) -> Void)?

    /// Development builds talk to the APNs sandbox.
    static var sandbox: Bool {
        #if DEBUG
        return true
        #else
        return false
        #endif
    }

    /// Asks once (after sign-in); registers with APNs whenever allowed.
    func requestAuthorization() async {
        #if DEBUG
        if DemoMode.isOn { return } // screenshots: no system prompt over the screen
        #endif
        let center = UNUserNotificationCenter.current()
        let settings = await center.notificationSettings()
        var allowed = settings.authorizationStatus == .authorized || settings.authorizationStatus == .provisional
        if settings.authorizationStatus == .notDetermined {
            allowed = (try? await center.requestAuthorization(options: [.alert, .badge, .sound])) ?? false
        }
        if allowed { UIApplication.shared.registerForRemoteNotifications() }
    }

    func didRegister(deviceToken data: Data) {
        let hex = data.map { String(format: "%02x", $0) }.joined()
        deviceToken = hex
        UserDefaults.standard.set(hex, forKey: Self.tokenKey)
        onToken?(hex)
    }
}
