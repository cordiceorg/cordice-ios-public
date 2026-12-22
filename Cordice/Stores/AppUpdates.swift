import Foundation
import UIKit

/// Is this app current? (cordice-docs/app-updates.md) iOS can't install updates by itself: the server's policy
/// (`GET /api/v1/updates?platform=ios&channel=appstore|testflight&version=1.4.2`, edited in the admin
/// panel) decides between a screen without «Позже» (`required`), a window with «Позже» (`recommended`,
/// again after `remind_hours`) and nothing; «Обновить» opens the App Store page. Asked at every start,
/// when the app comes back after a while, at sign-in and every `recheck_hours`.
@MainActor
@Observable
final class AppUpdates {
    static let shared = AppUpdates()

    struct Verdict: Decodable, Equatable {
        struct Latest: Decodable, Equatable {
            let version: String
            let name: String
            let notes: String
        }

        let status: String
        let latest: Latest?
        let requiredFrom: Date?
        let storeURL: String?
        let remindHours: Int
        let recheckHours: Int

        enum CodingKeys: String, CodingKey {
            case status, latest
            case requiredFrom = "required_from"
            case storeURL = "store_url"
            case remindHours = "remind_hours"
            case recheckHours = "recheck_hours"
        }
    }

    private(set) var verdict: Verdict?
    /// The «Доступна версия …» window is up.
    var prompt = false

    private static let verdictKey = "cordice.update.verdict"
    private static let snoozeKey = "cordice.update.snooze"
    private var checkedAt: Date?
    private var timer: Timer?

    private init() {
        // A required update stays required offline and before the first answer.
        if let data = UserDefaults.standard.data(forKey: Self.verdictKey),
           let v = try? Self.decoder.decode(Verdict.self, from: data), v.status == "required" {
            verdict = v
        }
    }

    var required: Bool { verdict?.status == "required" }

    /// This build: «1.4.2» (CFBundleShortVersionString), what the App Store knows it by.
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    }

    /// TestFlight builds carry a sandbox receipt.
    static var channel: String {
        Bundle.main.appStoreReceiptURL?.lastPathComponent == "sandboxReceipt" ? "testflight" : "appstore"
    }

    private static let decoder: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom { dec in
            let s = try dec.singleValueContainer().decode(String.self)
            let f = ISO8601DateFormatter()
            f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            if let date = f.date(from: s) { return date }
            f.formatOptions = [.withInternetDateTime]
            if let date = f.date(from: s) { return date }
            throw DecodingError.dataCorruptedError(in: try dec.singleValueContainer(), debugDescription: "date")
        }
        return d
    }()

    /// `/api/v1/updates` next to the server: production → the site (the gateway serves only RPC).
    private static func endpoint() -> URL? {
        let rpc = AppSettings.serverURL
        var c: URLComponents
        if rpc.absoluteString == AppSettings.defaultServerURL {
            c = URLComponents(string: "https://app.cordice.org")!
        } else {
            guard let parsed = URLComponents(url: rpc, resolvingAgainstBaseURL: false) else { return nil }
            c = parsed
            c.scheme = (c.scheme == "wss" || c.scheme == "https") ? "https" : "http"
        }
        c.path = "/api/v1/updates"
        c.queryItems = [
            URLQueryItem(name: "platform", value: "ios"),
            URLQueryItem(name: "channel", value: channel),
            URLQueryItem(name: "version", value: version),
        ]
        c.fragment = nil
        return c.url
    }

    /// Back on screen: ask unless the last answer is fresh.
    func checkIfDue() {
        if let at = checkedAt, Date().timeIntervalSince(at) < 30 * 60 { return }
        Task { await check() }
    }

    func check() async {
        #if DEBUG
        if DemoMode.isOn { return } // no server behind the sample account
        #endif
        guard let url = Self.endpoint() else { return }
        var req = URLRequest(url: url)
        req.cachePolicy = .reloadIgnoringLocalCacheData
        req.timeoutInterval = 15
        guard let (data, res) = try? await URLSession.shared.data(for: req),
              (res as? HTTPURLResponse)?.statusCode == 200,
              let v = try? Self.decoder.decode(Verdict.self, from: data) else { return } // offline: keep what we knew
        checkedAt = Date()
        verdict = v
        UserDefaults.standard.set(data, forKey: Self.verdictKey)
        prompt = shouldPrompt(v)
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: TimeInterval(max(1, v.recheckHours) * 3600), repeats: false) { _ in
            Task { @MainActor in await AppUpdates.shared.check() }
        }
    }

    private func shouldPrompt(_ v: Verdict) -> Bool {
        guard v.status == "recommended", let latest = v.latest else { return false }
        let s = UserDefaults.standard.dictionary(forKey: Self.snoozeKey)
        if s?["version"] as? String == latest.version, let until = s?["until"] as? Double, until > Date().timeIntervalSince1970 {
            return false
        }
        return true
    }

    /// «Позже»: for `remind_hours`, never past a coming deadline.
    func later() {
        prompt = false
        guard let v = verdict, let latest = v.latest else { return }
        var until = Date().addingTimeInterval(TimeInterval(max(1, v.remindHours) * 3600))
        if let deadline = v.requiredFrom, deadline > Date() { until = min(until, deadline) }
        UserDefaults.standard.set(["version": latest.version, "until": until.timeIntervalSince1970], forKey: Self.snoozeKey)
    }

    /// «Обновить»: the App Store page from the policy.
    func openStore() {
        guard let raw = verdict?.storeURL, let url = URL(string: raw) else { return }
        UIApplication.shared.open(url)
    }
}

#if DEBUG
extension AppUpdates {
    /// Demo mode (screenshots): «Обновите приложение» (required) or «Доступна версия …».
    func demo(required: Bool) {
        let json = """
        {"status": "\(required ? "required" : "recommended")", "latest": {"version": "0.3.0", "name": "Cordice 0.3", "notes": "Звонки стали стабильнее, новый вход по QR-коду."}, "remind_hours": 24, "recheck_hours": 6}
        """
        verdict = try? Self.decoder.decode(Verdict.self, from: Data(json.utf8))
        prompt = !required
    }
}
#endif
