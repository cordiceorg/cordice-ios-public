import CordiceKit
import Foundation
import Observation
import UIKit

/// Sign-in and sign-up over RPC, as on the board «MF-Start» (Android `AuthViewModel`):
/// intro → number (country picker) or e-mail → code in cells → (new account) name and photo →
/// @username → account; or two-step verification; or sign-in by QR from another device.
/// Errors that block sign-in get their own screens (too many attempts, blocked, sign-up by invitation only).
///
/// A successful verify / register / checkTwoFactor / accepted QR binds the connection inside
/// `RpcClient`; it emits the credentials and `AppModel` switches to the main screen.
@MainActor
@Observable
final class AuthFlow {
    enum Step: Hashable {
        case code
        case name
        case username
        case twoFactor(ticket: String)
        case qr
        case stop(AuthStop)
    }

    /// The code's check, told by the cells (OtpCells): checking → right / wrong.
    enum CodeState: Equatable {
        case typing
        case checking
        case wrong
        case right
    }

    // Navigation (pushed on top of the intro / number screen).
    var path: [Step] = [] {
        didSet { if !path.contains(.code) { resetCode() } }
    }

    /// The three intro slides were seen once — later launches open the number screen.
    private(set) var introSeen = UserDefaults.standard.bool(forKey: AuthFlow.introKey)

    /// Sign-in by phone number: off until numbers can be confirmed — e-mail only.
    static let phoneSignIn = false

    // Number / e-mail. Kept across «изменить» so the number is still there.
    var emailMode = !AuthFlow.phoneSignIn
    var country: AuthCountry = AuthCountry.all[0]
    /// The phone field's countries: the built-in few until the server's full list arrives (layer 24).
    private(set) var countries: [AuthCountry] = AuthCountry.all
    var phoneDigits = ""
    var email = ""

    // Code.
    private(set) var code = ""
    private(set) var codeState: CodeState = .typing
    private(set) var codeMessage: String?
    /// A wrong code was just shown: the empty cells keep a red rim until the next digit.
    private(set) var codeBad = false
    /// When the last check started (the cells run their letters at least `OtpTiming.minRun`).
    private var checkStarted = Date()
    private(set) var sent: Cordice_V1_SentCode?
    private(set) var sentDestination = ""
    private(set) var resendAvailableAt = Date()

    // Sign-up.
    var firstName = ""
    var lastName = ""
    /// The photo picked on the name step (JPEG, already scaled); uploaded once the account exists.
    var photo: Data?
    /// «Мне есть 16 лет, я принимаю …»: off by default, no account without it. E-mail: on the
    /// address screen (before the code, cordice-docs/auth-and-regions.md §2.5); a phone: on the name step.
    var termsAccepted = false
    /// The consent went with the code request: the name step does not ask again.
    private(set) var consentSent = false
    private(set) var registrationToken: String?
    private(set) var registrationExpiresAt: Date?
    private(set) var suggestions: [String] = []

    // Two-step verification.
    private(set) var twoFactorError: String?

    // QR.
    private(set) var qrToken: Cordice_V1_LoginToken?
    private(set) var qrExpiresAt = Date()
    private(set) var qrError: String?

    // Common.
    private(set) var busy = false
    var error: String?
    /// A server complaint about the number / address itself → «Неверный номер».
    var badDestination: String?
    /// A short confirmation for the global toast («Код отправлен по SMS»).
    var toast: String?
    /// Bumped on every error / success, for haptics.
    private(set) var errorTick = 0
    private(set) var successTick = 0

    /// Turnstile is showing (the server asked for it): the page to load.
    var captchaURL: URL?
    private var captchaWait: CheckedContinuation<String?, Never>?
    private var captchaFailed = false

    private let connection: Connection
    private static let introKey = "cordice.introSeen"

    init(connection: Connection) {
        self.connection = connection
    }

    // MARK: Intro

    func introDone() {
        UserDefaults.standard.set(true, forKey: Self.introKey)
        introSeen = true
    }

    // MARK: Number / e-mail

    /// The value sent in `auth.requestCode`: `+998901234567` or the e-mail.
    var destinationValue: String {
        emailMode ? email.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() : "+\(country.dial)\(phoneDigits)"
    }

    /// The address is complete (and, for e-mail, the consent box is ticked).
    var canRequestCode: Bool { destinationValid && (!emailMode || termsAccepted) }

    var destinationValid: Bool {
        if emailMode {
            guard let d = LoginDestination(email) else { return false }
            return d.isEmail
        }
        return phoneDigits.count >= country.digits && LoginDestination(destinationValue) != nil
    }

    /// Typing / autofill / paste into the number field: digits only; a pasted full number with
    /// the country code («+998 90 …») loses the code.
    func setPhone(_ raw: String) {
        var digits = raw.filter(\.isASCIIDigitChar)
        let international = raw.trimmingCharacters(in: .whitespaces).hasPrefix("+")
        if international,
           let other = AuthCountry.all.first(where: { digits.hasPrefix($0.dial) && digits.count - $0.dial.count == $0.digits }),
           other.dial != country.dial {
            country = other
        }
        if international || digits.count > country.digits,
           digits.hasPrefix(country.dial), digits.count - country.dial.count >= country.digits {
            digits.removeFirst(country.dial.count)
        }
        phoneDigits = String(digits.prefix(country.digits + 3))
    }

    /// help.getCountriesList (masks from the server's libphonenumber) and help.getNearestCountry (the
    /// default by IP — a hint only; the account's region is the server's decision).
    func loadCountries() async {
        if let l = try? await connection.client.countries() {
            let list = l.countries.filter { !$0.hidden && $0.hasPattern }.map {
                AuthCountry(iso: $0.iso2, name: $0.name, dial: $0.callingCode, mask: $0.pattern.replacingOccurrences(of: "X", with: "0"))
            }
            if !list.isEmpty {
                countries = list
                if let same = list.first(where: { $0.iso == country.iso }) { country = same }
            }
        }
        if phoneDigits.isEmpty, let iso = try? await connection.client.nearestCountry(),
           let near = countries.first(where: { $0.iso == iso }) {
            country = near
        }
    }

    func pick(_ country: AuthCountry) {
        self.country = country
        phoneDigits = String(phoneDigits.prefix(country.digits + 3))
    }

    func requestCode() {
        guard canRequestCode, !busy else { return }
        let destination = destinationValue
        let email = emailMode
        let consent = email && termsAccepted
        run {
            do {
                guard let sent = try await self.sendCode(destination, consent: consent) else { return }
                self.consentSent = consent
                // A future auth token signed in without a code (RpcClient keeps the session) — or the
                // second step is next.
                if sent.hasAuthorization {
                    if case .twoFactorRequired(let t)? = sent.authorization.kind { self.path.append(.twoFactor(ticket: t.ticket)) }
                    return
                }
                self.accept(sent, destination: destination)
                self.resetCode()
                if self.path.last != .code { self.path.append(.code) }
            } catch let e as RpcError {
                if let stop = self.stop(for: e, email: email) {
                    self.path.append(.stop(stop))
                } else if e.field == "destination" {
                    self.badDestination = e.message
                    self.errorTick += 1
                } else {
                    throw e
                }
            }
        }
    }

    func resend() {
        guard !busy, !sentDestination.isEmpty else { return }
        let destination = sentDestination
        let email = sentToEmail
        run {
            do {
                // The cascade: the same code by the next channel; when none is left — a new code.
                let next: Cordice_V1_SentCode?
                if let prev = self.sent, prev.hasNextChannel {
                    next = try await self.connection.client.resendCode(challengeID: prev.challengeID, deviceName: DeviceDescription.deviceInfo.name)
                } else {
                    next = try await self.sendCode(destination, consent: self.consentSent)
                }
                guard let sent = next else { return }
                self.accept(sent, destination: destination)
                self.resetCode()
                switch sent.deliveredVia {
                case "email": self.toast = "Письмо отправлено"
                case "sms": self.toast = "Код отправлен по SMS"
                case "app": self.toast = "Код отправлен в чат «Cordice»"
                default: self.toast = email ? "Код отправлен на почту" : "Код отправлен по SMS"
                }
            } catch let e as RpcError {
                guard let stop = self.stop(for: e, email: email) else { throw e }
                self.path.append(.stop(stop))
            }
        }
    }

    /// `auth.requestCode`; when the server wants Turnstile, shows it and asks again with the
    /// token. `nil`: the user closed the check.
    private func sendCode(_ destination: String, consent: Bool) async throws -> Cordice_V1_SentCode? {
        let terms = consent ? CordiceLegal.termsVersion : nil
        let device = DeviceDescription.deviceInfo.name
        do {
            return try await connection.client.requestCode(
                destination: destination, acceptedTermsVersion: terms, deviceName: device, logoutTokens: FutureTokenVault.load()
            )
        } catch let e as RpcError where e.field == "captcha_token" {
            let dark = UITraitCollection.current.userInterfaceStyle == .dark
            guard let url = Captcha.url(rpc: AppSettings.serverURL, dark: dark) else { throw e }
            captchaFailed = false
            let token: String? = await withCheckedContinuation { c in
                captchaWait = c
                captchaURL = url
            }
            guard let token else {
                if captchaFailed {
                    throw RpcError(code: 400, type: "VALIDATION_FAILED",
                                   message: "Проверка Cloudflare не пройдена. Попробуйте ещё раз.",
                                   field: "captcha_token", method: "auth.requestCode")
                }
                return nil
            }
            return try await connection.client.requestCode(
                destination: destination, captchaToken: token, acceptedTermsVersion: terms, deviceName: device,
                logoutTokens: FutureTokenVault.load()
            )
        }
    }

    /// The Turnstile page answered (a token or an error code), or the user closed it (`nil, nil`).
    func captchaResult(token: String?, error: String?) {
        captchaFailed = token == nil && error != nil
        captchaURL = nil
        captchaWait?.resume(returning: token)
        captchaWait = nil
    }

    private func accept(_ sent: Cordice_V1_SentCode, destination: String) {
        self.sent = sent
        sentDestination = destination
        // Layer 24: the pause before the next channel of the cascade.
        let wait = sent.timeoutSec > 0 ? sent.timeoutSec : sent.resendAfterSec
        resendAvailableAt = Date().addingTimeInterval(TimeInterval(max(0, wait)))
    }

    // MARK: Code

    var codeLength: Int {
        let n = Int(sent?.codeLength ?? 6)
        return (4...8).contains(n) ? n : 6
    }

    var sentToEmail: Bool {
        if let sent, !sent.deliveredVia.isEmpty { return sent.deliveredVia != "sms" }
        if let sent, sent.channel != .unspecified { return sent.channel == .email }
        return sentDestination.contains("@")
    }

    /// «+998 90 123 45 67» or the masked address from the server.
    var sentTo: String {
        if let sent, !sent.destinationMasked.isEmpty { return sent.destinationMasked }
        return LoginDestination(sentDestination)?.display ?? sentDestination
    }

    func typeCode(_ raw: String) {
        guard !busy, codeState == .typing else { return }
        code = String(raw.filter(\.isASCIIDigitChar).prefix(codeLength))
        if codeBad {
            codeBad = false
            codeMessage = nil
        }
        if code.count == codeLength { verify() }
    }

    /// The cells have shown «ОШИБКА» and parted again: start over.
    func afterWrongCode() {
        code = ""
        codeBad = true
        codeState = .typing
    }

    /// The server signed us in while the code screen checks: how long to keep it so «ГОТОВО» is seen (AppModel
    /// waits this long before showing the app); nil when no code check is on screen.
    func signInHold() -> TimeInterval? {
        guard codeState == .checking || codeState == .right else { return nil }
        codeState = .right
        codeMessage = "Код подтверждён"
        return OtpTiming.okShown(sinceCheck: Date().timeIntervalSince(checkStarted), length: codeLength)
    }

    private func resetCode() {
        code = ""
        codeState = .typing
        codeMessage = nil
        codeBad = false
    }

    private func verify() {
        guard let sent else { return }
        let code = self.code
        let email = sentToEmail
        codeState = .checking
        checkStarted = Date()
        run {
            do {
                let auth = try await self.connection.client.verify(challengeID: sent.challengeID, code: code, device: DeviceDescription.deviceInfo)
                let shown = OtpTiming.okShown(sinceCheck: Date().timeIntervalSince(self.checkStarted), length: self.codeLength)
                self.codeState = .right
                self.codeMessage = "Код подтверждён"
                self.successTick += 1
                switch auth.kind {
                case .success?:
                    break // RpcClient keeps the session; AppModel takes it from here.
                case .signUpRequired(let s)?:
                    self.registrationToken = s.registrationToken
                    self.registrationExpiresAt = Date().addingTimeInterval(TimeInterval(max(60, s.expiresInSec)))
                    self.suggestions = s.suggestions
                    try? await Task.sleep(nanoseconds: UInt64(shown * 1e9))
                    self.path.append(.name)
                case .twoFactorRequired(let t)?:
                    try? await Task.sleep(nanoseconds: UInt64(shown * 1e9))
                    self.path.append(.twoFactor(ticket: t.ticket))
                case nil:
                    self.codeState = .wrong
                    self.codeMessage = "Сервер ответил непонятно — попробуйте ещё раз"
                    self.errorTick += 1
                }
            } catch let e as RpcError {
                if let stop = self.stop(for: e, email: email) {
                    self.codeState = .typing
                    self.path.append(.stop(stop))
                } else if e.field == "code" {
                    self.codeState = .wrong
                    self.codeMessage = e.message
                    self.errorTick += 1
                } else {
                    self.codeState = .typing
                    throw e
                }
            } catch {
                self.codeState = .typing
                throw error
            }
        }
    }

    // MARK: Two-step verification

    /// 6 digits from the authenticator app, or a backup code «xxxx-xxxx».
    func checkTwoFactor(ticket: String, code: String) {
        guard !busy else { return }
        twoFactorError = nil
        run {
            do {
                let auth = try await self.connection.client.checkTwoFactor(ticket: ticket, code: code)
                if case .success? = auth.kind {
                    self.successTick += 1
                } else {
                    self.twoFactorError = "Не получилось войти — попробуйте ещё раз"
                    self.errorTick += 1
                }
            } catch let e as RpcError where !e.isConnectivity {
                if e.type == "FLOOD_WAIT" {
                    self.path.append(.stop(AuthStop(kind: .tooMany, text: e.message, email: false)))
                } else {
                    self.twoFactorError = e.message
                    self.errorTick += 1
                }
            }
        }
    }

    func clearTwoFactorError() {
        twoFactorError = nil
    }

    // MARK: Sign-up

    var fullName: String {
        [firstName, lastName].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.joined(separator: " ")
    }

    func nameDone() {
        guard !firstName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, termsAccepted else { return }
        path.append(.username)
    }

    func checkUsername(_ username: String) async -> Cordice_V1_UsernameCheck? {
        try? await connection.client.checkUsername(username, displayName: fullName)
    }

    func register(username: String) {
        guard !busy, termsAccepted else { return }
        guard let token = registrationToken, (registrationExpiresAt ?? .distantFuture) > Date() else {
            error = "Время на регистрацию вышло — войдите заново"
            errorTick += 1
            return
        }
        let username = UsernameRules.sanitize(username)
        let name = fullName.isEmpty ? username : fullName
        let photo = self.photo
        let client = connection.client
        run {
            // The setup screens (friends, notifications) follow the new account.
            OnboardingState.shared.begin()
            do {
                let auth = try await client.register(
                    registrationToken: token, displayName: name, username: username, device: DeviceDescription.deviceInfo,
                    acceptedTermsVersion: CordiceLegal.termsVersion
                )
                guard case .success(let s)? = auth.kind else {
                    OnboardingState.shared.finish()
                    self.error = "Не получилось создать учётную запись"
                    self.errorTick += 1
                    return
                }
                self.successTick += 1
                if let photo {
                    // The account exists now: the photo goes up with its fresh token.
                    try? await RestClient(rpcURL: client.url).putPicture(cover: false, data: photo, contentType: "image/jpeg", accessToken: s.accessToken)
                }
            } catch {
                OnboardingState.shared.finish()
                throw error
            }
        }
    }

    // MARK: QR

    /// «Войти по QR-коду»: this device shows a code, a signed-in one scans it in «Я → Устройства».
    /// The code is renewed by itself; the server is asked every 2 s. Runs until cancelled.
    func runQRLogin() async {
        qrToken = nil
        qrError = nil
        let client = connection.client
        while !Task.isCancelled {
            let token: Cordice_V1_LoginToken
            do {
                token = try await client.createLoginToken(device: DeviceDescription.deviceInfo)
            } catch {
                if Task.isCancelled { return }
                qrError = userMessage(for: error)
                try? await Task.sleep(nanoseconds: 3_000_000_000)
                continue
            }
            qrError = nil
            qrToken = token
            qrExpiresAt = Date().addingTimeInterval(TimeInterval(max(10, token.expiresInSec)))
            while !Task.isCancelled, Date() < qrExpiresAt {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                if Task.isCancelled { return }
                guard let status = try? await client.checkLoginToken(token.token) else { continue }
                switch status.state {
                case "accepted":
                    // RpcClient applies a session; AppModel switches to the main screen.
                    if status.hasAuthorization, case .twoFactorRequired(let t)? = status.authorization.kind {
                        path.append(.twoFactor(ticket: t.ticket))
                    } else {
                        successTick += 1
                    }
                    return
                case "expired":
                    qrExpiresAt = Date()
                default:
                    break
                }
            }
        }
    }

    // MARK: Stops

    /// Back to the number / e-mail screen in the given mode (from a stop screen).
    func restart(email: Bool) {
        error = nil
        emailMode = email || !AuthFlow.phoneSignIn
        path = []
    }

    private func stop(for e: RpcError, email: Bool) -> AuthStop? {
        if e.type == "FLOOD_WAIT" { return AuthStop(kind: .tooMany, text: Self.waitText(ms: Int(e.retryAfterMs ?? 0), email: email), email: email) }
        if e.type == "FORBIDDEN" {
            return AuthStop(kind: e.message.lowercased().contains("альф") ? .alpha : .disabled, text: e.message, email: email)
        }
        if e.field == "code", e.message.hasPrefix("Слишком много") { return AuthStop(kind: .tooMany, text: e.message, email: email) }
        return nil
    }

    private static func waitText(ms: Int, email: Bool) -> String {
        let minutes = max(1, (ms + 59_999) / 60_000)
        let t = minutes >= 60 ? "\(minutes / 60) ч \(minutes % 60) мин" : "\(minutes) мин"
        return "Чтобы защитить аккаунт, вход по \(email ? "этой почте" : "этому номеру") на паузе. Попробуйте через \(t)."
    }

    // MARK: Plumbing

    private func run(_ block: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        error = nil
        Task { @MainActor in
            defer { self.busy = false }
            do {
                try await block()
            } catch {
                self.error = userMessage(for: error)
                self.errorTick += 1
            }
        }
    }
}

/// A screen that stops sign-in: too many attempts, a blocked account, sign-up by invitation only.
struct AuthStop: Hashable {
    enum Kind: Hashable {
        case tooMany
        case disabled
        case alpha
    }

    var kind: Kind
    var text: String
    /// Whether it happened with an e-mail (the screen offers the other way in).
    var email: Bool
}

/// A country of the phone picker: ISO code, name, dial code and the national number mask.
struct AuthCountry: Hashable, Identifiable {
    let iso: String
    let name: String
    let dial: String
    let mask: String

    var id: String { iso }
    var digits: Int { mask.filter { $0 == "0" }.count }

    /// Digits laid over the mask: «90 123 45 6».
    func format(_ digits: String) -> String {
        var out = ""
        var it = digits.makeIterator()
        var pending = it.next()
        for m in mask {
            guard let d = pending else { break }
            if m == "0" {
                out.append(d)
                pending = it.next()
            } else {
                out.append(m)
            }
        }
        while let d = pending {
            out.append(d)
            pending = it.next()
        }
        return out
    }

    static let all: [AuthCountry] = [
        AuthCountry(iso: "UZ", name: "Узбекистан", dial: "998", mask: "00 000 00 00"),
        AuthCountry(iso: "KZ", name: "Казахстан", dial: "7", mask: "000 000 00 00"),
        AuthCountry(iso: "KG", name: "Кыргызстан", dial: "996", mask: "000 000 000"),
        AuthCountry(iso: "TJ", name: "Таджикистан", dial: "992", mask: "00 000 00 00"),
        AuthCountry(iso: "RU", name: "Россия", dial: "7", mask: "000 000 00 00"),
        AuthCountry(iso: "TR", name: "Турция", dial: "90", mask: "000 000 00 00"),
        AuthCountry(iso: "AE", name: "ОАЭ", dial: "971", mask: "00 000 0000"),
        AuthCountry(iso: "KR", name: "Южная Корея", dial: "82", mask: "00 0000 0000"),
        AuthCountry(iso: "TM", name: "Туркменистан", dial: "993", mask: "00 00 00 00"),
        AuthCountry(iso: "AZ", name: "Азербайджан", dial: "994", mask: "00 000 00 00"),
        AuthCountry(iso: "GE", name: "Грузия", dial: "995", mask: "000 00 00 00"),
        AuthCountry(iso: "US", name: "США", dial: "1", mask: "000 000 0000"),
        AuthCountry(iso: "GB", name: "Великобритания", dial: "44", mask: "0000 000000"),
        AuthCountry(iso: "DE", name: "Германия", dial: "49", mask: "000 00000000"),
    ]
}

extension Character {
    /// 0–9 only (not other scripts' digits).
    var isASCIIDigitChar: Bool { isASCII && isNumber }
}
