import Foundation

/// Cordice links in one place (Android `org.cordice.core.Links`, web `data/links.ts`): building a
/// profile link from the server's template (`ConnectionConfig.profile_link` — `https://crdc.xyz/{username}`
/// today, `https://{username}.dice` with personal addresses later) and recognizing a Cordice link to
/// resolve it (`links.resolve`).
///
/// The template comes with every `rpc.initConnection` (`RpcClient` stores it here) and is kept in
/// UserDefaults, so links built before the first connection already use the server's form.
public enum CordiceLinks {
    public static let defaultTemplate = "https://crdc.xyz/{username}"
    /// Hosts whose links are Cordice's (besides the personal-address domain from the template).
    static let hosts: Set<String> = ["crdc.xyz", "cordice.org", "www.cordice.org", "app.cordice.org"]

    private static let storeKey = "cordice.links.profileTemplate"
    private static let lock = NSLock()
    private static var stored: String? = UserDefaults.standard.string(forKey: storeKey)

    /// The server's template (empty from older servers → the default).
    public static var serverTemplate: String? {
        get {
            lock.lock()
            defer { lock.unlock() }
            return stored
        }
        set {
            let value = newValue.flatMap { $0.contains("{username}") ? $0 : nil }
            lock.lock()
            stored = value
            lock.unlock()
            if let value {
                UserDefaults.standard.set(value, forKey: storeKey)
            } else {
                UserDefaults.standard.removeObject(forKey: storeKey)
            }
        }
    }

    static var template: String {
        if let t = serverTemplate, t.contains("{username}") { return t }
        return defaultTemplate
    }

    /// `https://crdc.xyz/alina` (or `https://alina.dice`); a leading `@` is dropped.
    public static func profileURL(_ username: String) -> String {
        let name = username.hasPrefix("@") ? String(username.dropFirst()) : username
        return template.replacingOccurrences(of: "{username}", with: name)
    }

    /// Without the scheme, for showing: `crdc.xyz/alina`.
    public static func profileLabel(_ username: String) -> String {
        withoutScheme(profileURL(username))
    }

    /// What goes before the name in an address field: `crdc.xyz/` (empty with personal addresses).
    public static func profilePrefix() -> String {
        let t = withoutScheme(template)
        guard let range = t.range(of: "{username}") else { return "" }
        return String(t[..<range.lowerBound])
    }

    /// `dice` for the template `https://{username}.dice`, otherwise nil.
    static var personalDomain: String? {
        for prefix in ["https://{username}.", "http://{username}."] where template.hasPrefix(prefix) {
            let domain = template.dropFirst(prefix.count).prefix { $0 != "/" }
            return domain.isEmpty ? nil : domain.lowercased()
        }
        return nil
    }

    /// A Cordice link → the path for `links.resolve` (`alina`, `+code`, `i/code`, `news/42`, `m/code`),
    /// or nil for anything else. Accepts `crdc.xyz/…`, `cordice.org/@alina`, `app.cordice.org/i/<code>`,
    /// `alina.dice/…` (with the personal-address template), with or without the scheme, and
    /// `cordice://<path>` from the app's own scheme.
    public static func path(of link: String) -> String? {
        let s = link.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        let hasScheme = s.range(of: "^[A-Za-z][A-Za-z0-9+.-]*://", options: .regularExpression) != nil
        guard let comps = URLComponents(string: hasScheme ? s : "https://" + s),
              let scheme = comps.scheme?.lowercased() else { return nil }
        let path = comps.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        if scheme == "cordice" {
            switch comps.host?.lowercased() {
            case "open"?:
                // «… в Cordice» on the crdc.xyz preview page: `cordice://open?path=%2BAbCdEf1234`.
                let value = comps.queryItems?.first(where: { $0.name == "path" })?.value ?? ""
                let p = value.trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
                guard !p.isEmpty, p.count <= 80 else { return nil }
                return stripAt(p)
            case "login"?:
                // A sign-in code (`cordice://login?token=…`), not a link to resolve.
                return nil
            default:
                break
            }
            // `cordice://alina`, `cordice://i/code`: the "host" is the first segment.
            let joined = [comps.host ?? "", path].filter { !$0.isEmpty }.joined(separator: "/")
            return joined.isEmpty ? nil : stripAt(joined)
        }
        guard scheme == "https" || scheme == "http", let host = comps.host?.lowercased(), !host.isEmpty else { return nil }
        if let personal = personalDomain, host.hasSuffix("." + personal) {
            let label = String(host.dropLast(personal.count + 1))
            guard !label.isEmpty, !label.contains(".") else { return nil }
            return path.isEmpty ? label : "\(label)/\(path)"
        }
        guard hosts.contains(host), !path.isEmpty else { return nil }
        return stripAt(path)
    }

    /// What a person typed or scanned as an invite → its code: `crdc.xyz/+code`, `+code`,
    /// `app.cordice.org/i/code/`, `https://…/i/code` or just `code`.
    public static func inviteCode(_ raw: String) -> String? {
        var s = path(of: raw) ?? raw.trimmingCharacters(in: .whitespacesAndNewlines)
        while s.hasSuffix("/") { s.removeLast() }
        if let slash = s.lastIndex(of: "/") { s = String(s[s.index(after: slash)...]) }
        if s.hasPrefix("+") { s.removeFirst() }
        guard !s.isEmpty, !s.contains(where: { $0.isWhitespace }) else { return nil }
        return s
    }

    private static func stripAt(_ path: String) -> String {
        path.hasPrefix("@") ? String(path.dropFirst()) : path
    }

    private static func withoutScheme(_ s: String) -> String {
        guard let range = s.range(of: "://") else { return s }
        return String(s[range.upperBound...])
    }
}

/// The legal documents (cordice.org/legal) and the version the sign-up checkbox accepts.
public enum CordiceLegal {
    /// Sent as `RegisterRequest.accepted_terms_version` and `account.acceptTerms` from the
    /// sign-up screen; bump it together with web / Android when the documents change.
    public static let termsVersion = "2026-11"

    public static let terms = URL(string: "https://cordice.org/legal/terms")!
    public static let communityGuidelines = URL(string: "https://cordice.org/legal/community-guidelines")!
    public static let consent = URL(string: "https://cordice.org/legal/consent")!
    public static let privacy = URL(string: "https://cordice.org/legal/privacy")!
}
