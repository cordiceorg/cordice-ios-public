import CordiceKit
import Foundation
import UIKit

/// Small preferences in UserDefaults (tokens live in the Keychain).
enum AppSettings {
    static let defaultServerURL = "wss://gw.cordice.org/rpc"

    private static let serverKey = "cordice.serverURL"
    private static let appearanceKey = "cordice.appearance"
    private static let meKey = "cordice.me"

    static var serverURL: URL {
        if let raw = UserDefaults.standard.string(forKey: serverKey), let url = validServerURL(raw) { return url }
        return URL(string: defaultServerURL)!
    }

    static var serverURLString: String {
        UserDefaults.standard.string(forKey: serverKey) ?? defaultServerURL
    }

    /// Saves a new address; nil or the default resets to production.
    static func setServerURL(_ raw: String?) {
        let trimmed = raw?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        if trimmed.isEmpty || trimmed == defaultServerURL {
            UserDefaults.standard.removeObject(forKey: serverKey)
        } else {
            UserDefaults.standard.set(trimmed, forKey: serverKey)
        }
    }

    /// The same server through Cloudflare: tried when gw.cordice.org doesn't answer (blocked, down).
    static let fallbackServerURLs = ["wss://app.cordice.org/rpc"]

    private static let proxyKey = "cordice.proxy"

    /// The proxy every connection goes through, or nil (Настройки → Данные и память → Прокси).
    /// Kind, host, port and login live in UserDefaults; the password lives in the Keychain
    /// (`ProxyPasswordVault`). A password left in UserDefaults by an older build moves over on read.
    static var proxy: NetworkProxy? {
        get {
            guard var d = UserDefaults.standard.dictionary(forKey: proxyKey),
                  let kind = (d["kind"] as? String).flatMap(NetworkProxy.Kind.init(rawValue:)),
                  let host = d["host"] as? String, !host.isEmpty, let port = d["port"] as? Int, (1...65535).contains(port) else { return nil }
            if let legacy = d["password"] as? String {
                if !legacy.isEmpty { ProxyPasswordVault.save(legacy) }
                d.removeValue(forKey: "password")
                UserDefaults.standard.set(d, forKey: proxyKey)
            }
            return NetworkProxy(kind: kind, host: host, port: port, user: d["user"] as? String ?? "", password: ProxyPasswordVault.load() ?? "")
        }
        set {
            guard let p = newValue else {
                UserDefaults.standard.removeObject(forKey: proxyKey)
                ProxyPasswordVault.save(nil)
                return
            }
            UserDefaults.standard.set(["kind": p.kind.rawValue, "host": p.host, "port": p.port, "user": p.user], forKey: proxyKey)
            ProxyPasswordVault.save(p.password.isEmpty ? nil : p.password)
        }
    }

    /// `ws://` or `wss://` with a host.
    static func validServerURL(_ raw: String) -> URL? {
        guard let url = URL(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              let scheme = url.scheme?.lowercased(), scheme == "ws" || scheme == "wss",
              let host = url.host, !host.isEmpty
        else { return nil }
        return url
    }

    static var appearance: AppearancePreference {
        get { UserDefaults.standard.string(forKey: appearanceKey).flatMap(AppearancePreference.init(rawValue:)) ?? .system }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: appearanceKey) }
    }

    private static let shakeKey = "cordice.shakeToReport"

    /// Shake the phone → «Сообщить о проблеме» (Помощь → the switch; on by default for testers).
    static var shakeToReport: Bool {
        get { UserDefaults.standard.object(forKey: shakeKey) as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: shakeKey) }
    }

    private static let dockOrderKey = "cordice.dockOrder"
    private static let profileTabKey = "cordice.profileTab"
    private static let dockStyleKey = "cordice.dockStyle"

    /// The tab order the person chose (Внешний вид → «Порядок вкладок»), as `MainTab` raw values.
    static var dockOrder: [String] {
        get { UserDefaults.standard.stringArray(forKey: dockOrderKey) ?? [] }
        set { UserDefaults.standard.set(newValue, forKey: dockOrderKey) }
    }

    /// How «Я» looks in the tab bar (Внешний вид → «Вкладка профиля»): `ProfileTabMode` raw value.
    static var profileTab: String {
        get { UserDefaults.standard.string(forKey: profileTabKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: profileTabKey) }
    }

    /// The look of the dock (Внешний вид → «Нижняя панель»): `DockStyle` raw value; empty — the default.
    static var dockStyle: String {
        get { UserDefaults.standard.string(forKey: dockStyleKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: dockStyleKey) }
    }

    /// The signed-in profile, so the app opens with a name before the connection is up.
    static var cachedMe: Profile? {
        get {
            guard let data = UserDefaults.standard.data(forKey: meKey) else { return nil }
            return try? JSONDecoder().decode(Profile.self, from: data)
        }
        set {
            if let newValue, let data = try? JSONEncoder().encode(newValue) {
                UserDefaults.standard.set(data, forKey: meKey)
            } else {
                UserDefaults.standard.removeObject(forKey: meKey)
            }
        }
    }
}

/// My account as the UI shows it.
struct Profile: Codable, Equatable {
    var id: Int64
    var name: String
    var username: String
    var palette: Int

    init(_ user: Cordice_V1_User) {
        let info = UserInfo(user)
        id = info.id
        name = info.name
        username = info.username
        palette = info.tone.palette
    }

    var initials: String { RuFormat.initials(name) }
}

@MainActor
enum DeviceDescription {
    static var clientInfo: ClientInfo {
        ClientInfo(
            appVersion: appVersion,
            deviceModel: modelName,
            systemVersion: "iOS \(UIDevice.current.systemVersion)",
            langCode: Locale.preferredLanguages.first.map { String($0.prefix(2)) } ?? "ru"
        )
    }

    /// `auth.verify` / `auth.register` device: shown in «Устройства» on other clients.
    static var deviceInfo: Cordice_V1_DeviceInfo {
        var d = Cordice_V1_DeviceInfo()
        // UIDevice.name is just «iPhone» since iOS 16 (without a special entitlement): the model id is more useful.
        d.name = "\(modelName) · Cordice для iOS"
        d.platform = .ios
        return d
    }

    static var appVersion: String {
        let info = Bundle.main.infoDictionary
        let version = info?["CFBundleShortVersionString"] as? String ?? "0"
        let build = info?["CFBundleVersion"] as? String ?? "0"
        return "\(version) (\(build))"
    }

    /// Hardware identifier, e.g. `iPhone16,1`.
    static var modelName: String {
        var info = utsname()
        uname(&info)
        let machine = withUnsafeBytes(of: &info.machine) { raw in
            String(decoding: raw.prefix(while: { $0 != 0 }), as: UTF8.self)
        }
        return machine.isEmpty ? UIDevice.current.model : machine
    }
}
