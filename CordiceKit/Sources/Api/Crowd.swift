import Foundation

// Crowd testing (cordice-docs/crowd-testing.md): «Сообщить о проблеме» → `POST /api/v1/problem-reports`
// (a ticket in the helpdesk's «Баги»), automatic crash reports → `POST /api/v1/crashes`. Both go to
// our own server only.

/// Masks what must not leave the phone in a log or a crash report: e-mails, phone numbers, tokens
/// and keys (long key-like words, whatever follows «Bearer»), codes after «code» / «код» / «otp» /
/// «pin» / «password». The same rules as the server's (problem_reports::mask), which masks again.
public enum CrowdMask {
    private static let separators: Set<Character> = ["\"", "'", ",", ";", "(", ")", "[", "]", "{", "}", "<", ">", "=", "&", "?", "|", "`"]
    private static let codeWords = ["code", "код", "otp", "pin", "password", "пароль", "passcode"]

    public static func line(_ line: String) -> String {
        var out = ""
        var word = ""
        var prev = ""
        func flush() {
            guard !word.isEmpty else { return }
            out += maskWord(word, prev: prev, before: out)
            prev = word
            word = ""
        }
        for c in line {
            if c.isWhitespace || separators.contains(c) {
                flush()
                out.append(c)
            } else {
                word.append(c)
            }
        }
        flush()
        return out
    }

    public static func text(_ text: String) -> String {
        text.split(separator: "\n", omittingEmptySubsequences: false).map { line(String($0)) }.joined(separator: "\n")
    }

    private static func isASCIILetter(_ c: Character) -> Bool { c.isASCII && c.isLetter }

    private static func maskWord(_ word: String, prev: String, before: String) -> String {
        var trimmed = word
        while let last = trimmed.last, ".:!".contains(last) { trimmed.removeLast() }
        let tail = String(word.dropFirst(trimmed.count))
        if let at = trimmed.firstIndex(of: "@"), at != trimmed.startIndex {
            let local = trimmed[..<at]
            let domain = trimmed[trimmed.index(after: at)...]
            if local.allSatisfy({ $0.isLetter || $0.isNumber || "._%+-".contains($0) }),
               domain.allSatisfy({ $0.isLetter || $0.isNumber || ".-".contains($0) }),
               domain.contains("."), !domain.hasPrefix("."), !domain.hasSuffix(".") {
                return "[email]" + tail
            }
        }
        let digits = trimmed.filter(\.isNumber).count
        if !trimmed.isEmpty, trimmed.allSatisfy({ $0.isNumber || $0 == "+" || $0 == "-" }), (9...15).contains(digits) {
            return "[phone]" + tail
        }
        if prev.lowercased() == "bearer" { return "[token]" + tail }
        if looksLikeSecret(trimmed) { return "[token]" + tail }
        if (4...8).contains(trimmed.count), trimmed.allSatisfy({ $0.isASCII && $0.isNumber }) {
            let context = String(before.suffix(24)).lowercased()
            if codeWords.contains(where: { context.contains($0) }) { return "[code]" + tail }
        }
        return word
    }

    private static func looksLikeSecret(_ w: String) -> Bool {
        guard w.count >= 24, w.allSatisfy({ ($0.isASCII && ($0.isLetter || $0.isNumber)) || "-_.+/~".contains($0) }) else { return false }
        let digits = w.filter { $0.isASCII && $0.isNumber }.count
        let letters = w.filter(isASCIILetter).count
        // Dotted names and paths (org.cordice.Chat, /var/mobile/…) are not secrets.
        let dotted = w.split(whereSeparator: { $0 == "." || $0 == "/" }).allSatisfy { p in p.allSatisfy { isASCIILetter($0) || $0 == "_" || $0 == "$" } }
        return digits >= 2 && letters >= 2 && !dotted
    }
}

extension RestClient {
    /// `POST /api/v1/problem-reports` (signed in): returns the ticket number.
    public func problemReport(_ body: [String: Any], accessToken: String) async throws -> Int64 {
        let data = try JSONSerialization.data(withJSONObject: body)
        let json = try await postJSON("/api/v1/problem-reports", data, accessToken)
        return (json["ticket_number"] as? NSNumber)?.int64Value ?? 0
    }

    /// `POST /api/v1/crashes` (anonymous). The HTTP status: 2xx — taken, 4xx — never will be.
    public func crashReport(_ body: Data) async throws -> Int {
        var request = URLRequest(url: origin.appendingPathComponent("api/v1/crashes"))
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = body
        let (_, response) = try await URLSession.shared.data(for: request)
        return (response as? HTTPURLResponse)?.statusCode ?? 0
    }

    private func postJSON(_ path: String, _ body: Data, _ token: String) async throws -> [String: Any] {
        var request = URLRequest(url: origin.appendingPathComponent(String(path.dropFirst())))
        request.httpMethod = "POST"
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.timeoutInterval = 60
        let (data, response) = try await URLSession.shared.upload(for: request, from: body)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(code) else {
            if code == 401 { throw UploadError.http(401) }
            if let message = (json["error"] as? [String: Any])?["message"] as? String, !message.isEmpty {
                throw UploadError.server(message)
            }
            throw UploadError.server(code == 429 ? "Слишком много сообщений — попробуйте позже" : "Не получилось отправить (\(code))")
        }
        return json
    }
}
