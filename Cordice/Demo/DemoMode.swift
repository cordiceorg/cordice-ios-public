#if DEBUG
import CordiceKit
import Foundation

/// Screenshots and UI checks without a server (Debug builds only). Launch arguments:
/// - `-cordiceDemo YES` — the sample account from `DemoData`, answered inside the app;
/// - `-demoSignedOut YES` — the sign-in screens instead; `-demoAuth code|name|username|twoFactor|qr|tooMany|disabled|alpha`;
/// - `-demoTab chats|calls|contacts|me`;
/// - `-demoRoute chat:1,user:1001` — screens pushed on that tab: `chat:<id>`, `user:<id>`, `group:<id>`,
///   `media:<id>`, `settings:<page>`, `archive`, `mentions`, `discover`, `newGroup`, `newServer`;
/// - `-demoOverlay create|storyComposer|notice|toast|newSession`.
/// Any `UserDefaults` key can be set the same way (`-cordice.setupPending YES` for the onboarding).
@MainActor
enum DemoMode {
    private static var defaults: UserDefaults { .standard }

    nonisolated static let isOn = UserDefaults.standard.bool(forKey: "cordiceDemo")

    static var signedOut: Bool { defaults.bool(forKey: "demoSignedOut") }

    /// The session the app starts with in demo mode.
    static var credentials: Credentials? {
        signedOut ? nil : Credentials(accessToken: "demo", refreshToken: "demo", userID: DemoData.meID)
    }

    static func makeClient(options: RpcOptions, credentials: Credentials?) -> RpcClient {
        RpcClient(options: options, credentials: credentials, transport: { _ in DemoTransport() })
    }

    /// Opens what the arguments ask for once the sample lists are in.
    static func apply(to app: AppModel) {
        guard isOn else { return }
        if signedOut {
            applyAuth(app.auth)
            return
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_500_000_000)
            if let tab = defaults.string(forKey: "demoTab").flatMap(MainTab.init(rawValue:)) {
                app.tab = tab
            }
            let routes = (defaults.string(forKey: "demoRoute") ?? "")
                .split(separator: ",")
                .compactMap { route(String($0), app: app) }
            if !routes.isEmpty { app.currentPath = routes }
            switch defaults.string(forKey: "demoOverlay") {
            case "create": app.showCreate = true
            case "storyComposer": app.showStoryComposer = true
            case "notice": app.notice = "Сеанс завершён — войди снова"
            case "toast": app.toast = AppModel.Toast(text: "Ссылка скопирована")
            default: break
            }
        }
    }

    private static func route(_ token: String, app: AppModel) -> AppRoute? {
        let parts = token.split(separator: ":", maxSplits: 1).map(String.init)
        let arg = parts.count > 1 ? parts[1] : ""
        let id = Int64(arg) ?? 0
        switch parts.first {
        case "chat": return .chat(app.route(for: id))
        case "user": return .user(id, conversationID: nil)
        case "group": return .group(id)
        case "media": return .chatMedia(conversationID: id)
        case "settings": return SettingsPage(rawValue: arg).map { .settings($0) }
        case "archive": return .archive
        case "mentions": return .mentions
        case "discover": return .discover
        case "newGroup": return .newGroup
        case "newServer": return .newServer
        default: return nil
        }
    }

    private static func applyAuth(_ flow: AuthFlow) {
        flow.email = "alina@example.com"
        switch defaults.string(forKey: "demoAuth") {
        case "code": flow.path = [.code]
        case "name": flow.path = [.code, .name]
        case "username": flow.path = [.code, .name, .username]
        case "twoFactor": flow.path = [.code, .twoFactor(ticket: "demo")]
        case "qr": flow.path = [.qr]
        case "tooMany": flow.path = [.stop(AuthStop(kind: .tooMany, text: "Слишком много попыток. Попробуйте через час.", email: true))]
        case "disabled": flow.path = [.stop(AuthStop(kind: .disabled, text: "Аккаунт заблокирован.", email: true))]
        case "alpha": flow.path = [.stop(AuthStop(kind: .alpha, text: "Регистрация пока по приглашениям.", email: true))]
        default: break
        }
    }
}
#endif
