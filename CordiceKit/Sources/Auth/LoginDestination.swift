import Foundation

/// What the user typed on the login screen: a phone number or an e-mail.
///
/// The server accepts `+998 90 123 45 67`, 9 digits for Uzbekistan, or an e-mail
/// (proto `RequestCodeRequest.destination`); we send a normalized value so the
/// resend and the «код отправлен на …» text are stable.
public enum LoginDestination: Equatable, Sendable {
    /// E.164: `+998901234567`.
    case phone(String)
    /// Trimmed, lowercased.
    case email(String)

    public init?(_ raw: String) {
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        if trimmed.contains("@") {
            let email = trimmed.lowercased()
            guard Self.looksLikeEmail(email) else { return nil }
            self = .email(email)
            return
        }
        guard let phone = Self.normalizePhone(trimmed) else { return nil }
        self = .phone(phone)
    }

    /// The value sent in `auth.requestCode`.
    public var wireValue: String {
        switch self {
        case .phone(let p): return p
        case .email(let e): return e
        }
    }

    public var isEmail: Bool {
        if case .email = self { return true }
        return false
    }

    /// For people: `+998 90 123 45 67`, other countries as `+<digits>`, e-mail as is.
    public var display: String {
        switch self {
        case .email(let e):
            return e
        case .phone(let p):
            let digits = String(p.dropFirst())
            guard digits.hasPrefix("998"), digits.count == 12 else { return p }
            let d = Array(digits)
            let part = { (from: Int, to: Int) in String(d[from..<to]) }
            return "+998 \(part(3, 5)) \(part(5, 8)) \(part(8, 10)) \(part(10, 12))"
        }
    }

    static func normalizePhone(_ s: String) -> String? {
        let allowed = CharacterSet(charactersIn: "0123456789+()-. ")
        guard s.unicodeScalars.allSatisfy(allowed.contains) else { return nil }
        let plus = s.hasPrefix("+")
        var digits = s.filter(\.isASCIIDigit)
        if !plus && digits.hasPrefix("00") { digits.removeFirst(2) }
        let international = plus || s.hasPrefix("00")
        if !international {
            // Uzbekistan is the default country: 9 local digits.
            if digits.count == 9 { digits = "998" + digits }
        }
        guard (10...15).contains(digits.count) else { return nil }
        return "+" + digits
    }

    static func looksLikeEmail(_ s: String) -> Bool {
        let parts = s.split(separator: "@", omittingEmptySubsequences: false)
        guard parts.count == 2, !parts[0].isEmpty, !s.contains(where: \.isWhitespace) else { return false }
        let domain = parts[1]
        guard let dot = domain.lastIndex(of: "."), dot != domain.startIndex else { return false }
        return domain.distance(from: dot, to: domain.endIndex) > 2
    }
}

private extension Character {
    var isASCIIDigit: Bool { isASCII && isNumber }
}

/// `@username` rules of the registration screen (same as the web form).
public enum UsernameRules {
    public static let maxLength = 24

    /// Lowercase latin letters, digits, `.` and `_`.
    public static func sanitize(_ s: String) -> String {
        String(s.lowercased().filter { ch in
            ch.isASCII && (ch.isLetter || ch.isNumber || ch == "." || ch == "_")
        }.prefix(maxLength))
    }

    private static let translit: [Character: String] = [
        "а": "a", "б": "b", "в": "v", "г": "g", "д": "d", "е": "e", "ё": "e", "ж": "zh", "з": "z",
        "и": "i", "й": "y", "к": "k", "л": "l", "м": "m", "н": "n", "о": "o", "п": "p", "р": "r",
        "с": "s", "т": "t", "у": "u", "ф": "f", "х": "h", "ц": "ts", "ч": "ch", "ш": "sh", "щ": "sch",
        "ъ": "", "ы": "y", "ь": "", "э": "e", "ю": "yu", "я": "ya",
    ]

    /// A suggestion from the display name: «Алина Ким» → `alina.kim`.
    public static func slug(fromName name: String) -> String {
        let latin = name.lowercased().map { translit[$0] ?? String($0) }.joined()
        let dotted = latin.trimmingCharacters(in: .whitespaces)
            .split(whereSeparator: { $0.isWhitespace })
            .joined(separator: ".")
        return sanitize(dotted)
    }
}
