import Combine
import CryptoKit
import Foundation
import LocalAuthentication
import Observation
import Security
import SwiftUI
import UIKit

/// «Код-пароль»: a 4-digit PIN that locks the app on this iPhone,
/// Face ID / Touch ID instead of typing it, and how soon the app locks after leaving it. Lives only
/// on the device: the PIN as a salted SHA-256 in the Keychain (`PasscodeVault`), the switches in
/// UserDefaults. Signing out removes it.
///
/// While the app is in the background (and in the app switcher) a cover hides its content; on
/// return the lock screen shows if the PIN is set and the auto-lock time has passed (on a cold
/// start — always). Both are drawn in a window above everything, sheets and calls included.
@MainActor
@Observable
final class PasscodeLock {
    static let shared = PasscodeLock()

    enum Shield {
        case none
        /// The app switcher's snapshot: no content, no keypad.
        case cover
        case locked
    }

    /// Auto-lock choices, seconds.
    static let autoLockChoices: [(Int, String)] = [
        (60, "Через 1 минуту"), (5 * 60, "Через 5 минут"), (60 * 60, "Через 1 час"), (5 * 60 * 60, "Через 5 часов"),
    ]
    static let pinLength = 4
    /// Every `maxAttempts` wrong PINs the keypad rests, longer each time (the last one repeats). The count survives a
    /// restart: killing the app doesn't reset it (a 4-digit PIN must not be guessable in hours — OWASP MASVS-AUTH).
    static let maxAttempts = 5
    static let cooldowns: [TimeInterval] = [30, 60, 5 * 60, 15 * 60, 60 * 60]

    private(set) var isSet: Bool
    private(set) var shield: Shield = .none
    /// The keypad rests after too many wrong PINs.
    private(set) var blockedUntil: Date?

    var biometrics: Bool {
        didSet { UserDefaults.standard.set(biometrics, forKey: Self.biometricsKey) }
    }

    var autoLock: Int {
        didSet { UserDefaults.standard.set(autoLock, forKey: Self.autoLockKey) }
    }

    /// «Забыл код?» on the lock screen: sign out (set by `AppModel`).
    @ObservationIgnored var onForgot: (() -> Void)?

    @ObservationIgnored private var backgroundAt: Date?
    @ObservationIgnored private var failures = 0
    @ObservationIgnored private var window: UIWindow?
    /// The app's own window, given the keyboard back when the shield goes.
    @ObservationIgnored private weak var previousKey: UIWindow?
    @ObservationIgnored private var coldStart = true

    private static let biometricsKey = "cordice.passcode.biometrics"
    private static let autoLockKey = "cordice.passcode.autoLock"
    private static let failuresKey = "cordice.passcode.failures"
    private static let restsKey = "cordice.passcode.rests"
    private static let blockedKey = "cordice.passcode.blockedUntil"

    private init() {
        isSet = PasscodeVault.load() != nil
        biometrics = UserDefaults.standard.object(forKey: Self.biometricsKey) as? Bool ?? true
        let saved = UserDefaults.standard.integer(forKey: Self.autoLockKey)
        autoLock = Self.autoLockChoices.contains(where: { $0.0 == saved }) ? saved : 60
        failures = UserDefaults.standard.integer(forKey: Self.failuresKey)
        let until = UserDefaults.standard.double(forKey: Self.blockedKey)
        blockedUntil = until > 0 ? Date(timeIntervalSince1970: until) : nil
    }

    /// The wrong-PIN count and rest, kept across launches.
    private func saveAttempts(rests: Int? = nil) {
        let d = UserDefaults.standard
        d.set(failures, forKey: Self.failuresKey)
        if let rests { d.set(rests, forKey: Self.restsKey) }
        if let blockedUntil { d.set(blockedUntil.timeIntervalSince1970, forKey: Self.blockedKey) } else { d.removeObject(forKey: Self.blockedKey) }
    }

    // MARK: PIN

    func set(pin: String) {
        var salt = Data(count: 16)
        let ok = salt.withUnsafeMutableBytes { SecRandomCopyBytes(kSecRandomDefault, 16, $0.baseAddress!) }
        if ok != errSecSuccess { salt = Data(UUID().uuidString.utf8) }
        PasscodeVault.save(salt: salt, hash: Self.hash(pin, salt: salt))
        isSet = true
        failures = 0
        blockedUntil = nil
        saveAttempts(rests: 0)
    }

    func check(_ pin: String) -> Bool {
        guard let stored = PasscodeVault.load() else { return false }
        return Self.hash(pin, salt: stored.salt) == stored.hash
    }

    /// Turns the passcode off (from settings after the current PIN, or on sign-out).
    func clear() {
        PasscodeVault.save(salt: nil, hash: nil)
        isSet = false
        failures = 0
        blockedUntil = nil
        saveAttempts(rests: 0)
        setShield(.none)
    }

    private static func hash(_ pin: String, salt: Data) -> Data {
        var data = salt
        data.append(Data(pin.utf8))
        return Data(SHA256.hash(data: data))
    }

    // MARK: Lock screen

    /// A PIN typed on the lock screen. Wrong ones count; after `maxAttempts` the keypad rests.
    func tryUnlock(_ pin: String) -> Bool {
        if let until = blockedUntil, until > Date() { return false }
        if check(pin) {
            failures = 0
            blockedUntil = nil
            saveAttempts(rests: 0)
            setShield(.none)
            return true
        }
        failures += 1
        if failures % Self.maxAttempts == 0 {
            let rests = UserDefaults.standard.integer(forKey: Self.restsKey)
            blockedUntil = Date().addingTimeInterval(Self.cooldowns[min(rests, Self.cooldowns.count - 1)])
            saveAttempts(rests: rests + 1)
        } else {
            saveAttempts()
        }
        return false
    }

    /// Face ID / Touch ID, if it is on and the device has it.
    func unlockWithBiometrics() async {
        guard isSet, biometrics, shield == .locked, Self.biometryKind != nil else { return }
        let context = LAContext()
        context.localizedFallbackTitle = "Ввести код"
        do {
            let ok = try await context.evaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, localizedReason: "Разблокировать Cordice")
            if ok {
                failures = 0
                setShield(.none)
            }
        } catch {
            // Cancelled or failed: the keypad stays.
        }
    }

    /// «Face ID», «Touch ID», «Optic ID», or nil when the device has none (or it is not enrolled).
    static var biometryKind: String? {
        let context = LAContext()
        guard context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: nil) else { return nil }
        switch context.biometryType {
        case .faceID: return "Face ID"
        case .touchID: return "Touch ID"
        case .opticID: return "Optic ID"
        default: return nil
        }
    }

    func forgot() {
        onForgot?()
    }

    // MARK: Scene

    func sceneDidEnterBackground() {
        guard isSet else { return }
        backgroundAt = Date()
        if shield == .none { setShield(.cover) }
    }

    func sceneBecameActive() {
        guard isSet else {
            setShield(.none)
            return
        }
        if coldStart {
            coldStart = false
            setShield(.locked)
            return
        }
        if shield == .locked { return }
        if let at = backgroundAt, Date().timeIntervalSince(at) >= TimeInterval(autoLock) {
            setShield(.locked)
        } else {
            setShield(.none)
        }
        backgroundAt = nil
    }

    private func setShield(_ s: Shield) {
        shield = s
        if s == .none {
            window?.isHidden = true
            window = nil
            previousKey?.makeKey()
            previousKey = nil
            return
        }
        if window == nil {
            guard let scene = UIApplication.shared.connectedScenes
                .compactMap({ $0 as? UIWindowScene })
                .first(where: { $0.activationState != .unattached }) else { return }
            previousKey = scene.keyWindow
            let w = UIWindow(windowScene: scene)
            w.windowLevel = .alert + 1
            let host = UIHostingController(rootView: PasscodeShieldView(lock: self))
            host.view.backgroundColor = .clear
            w.rootViewController = host
            w.overrideUserInterfaceStyle = AppSettings.appearance.interfaceStyle
            window = w
        }
        window?.makeKeyAndVisible()
    }
}

private extension AppearancePreference {
    var interfaceStyle: UIUserInterfaceStyle {
        switch self {
        case .light: return .light
        case .dark: return .dark
        case .system: return .unspecified
        }
    }
}

/// The PIN's salt and hash in the Keychain (this device only).
enum PasscodeVault {
    private static let service = "org.cordice.app.passcode"
    private static let account = "pin"

    static func load() -> (salt: Data, hash: Data)? {
        var query = baseQuery
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
              data.count > 32 else { return nil }
        return (data.prefix(data.count - 32), data.suffix(32))
    }

    /// nil removes it.
    static func save(salt: Data?, hash: Data?) {
        guard let salt, let hash, hash.count == 32 else {
            SecItemDelete(baseQuery as CFDictionary)
            return
        }
        let attributes: [String: Any] = [
            kSecValueData as String: salt + hash,
            kSecAttrAccessible as String: kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly,
        ]
        if SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary) == errSecItemNotFound {
            var add = baseQuery
            add.merge(attributes) { _, new in new }
            SecItemAdd(add as CFDictionary, nil)
        }
    }

    private static var baseQuery: [String: Any] {
        [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
        ]
    }
}

// MARK: - Views

/// What the shield window shows: a plain cover in the app switcher, the keypad when locked.
private struct PasscodeShieldView: View {
    @Bindable var lock: PasscodeLock

    var body: some View {
        ZStack {
            Cd.n1.ignoresSafeArea()
            if lock.shield == .locked {
                PasscodeLockScreen(lock: lock)
                    .transition(.opacity)
            } else {
                Mascot(name: "happy", size: 96)
            }
        }
        .animation(Cd.Motion.base, value: lock.shield == .locked)
    }
}

private struct PasscodeLockScreen: View {
    @Bindable var lock: PasscodeLock
    @State private var error: String?
    @State private var confirmForgot = false
    @State private var now = Date()

    private let tick = Timer.publish(every: 1, on: .main, in: .common).autoconnect()

    var body: some View {
        PasscodePad(
            title: "Введите код-пароль",
            error: blockedText ?? error,
            disabled: blockedText != nil,
            biometry: lock.biometrics ? PasscodeLock.biometryKind : nil,
            onBiometry: { Task { await lock.unlockWithBiometrics() } },
            footer: AnyView(
                Button("Забыл код?") { confirmForgot = true }
                    .font(.cdSubhead.weight(.semibold))
                    .foregroundStyle(Cd.accentInk)
            )
        ) { pin in
            if lock.tryUnlock(pin) {
                error = nil
                return true
            }
            error = "Неверный код"
            return false
        }
        .task { await lock.unlockWithBiometrics() }
        .onReceive(tick) { now = $0 }
        .alert("Забыл код-пароль?", isPresented: $confirmForgot) {
            Button("Выйти из аккаунта", role: .destructive) { lock.forgot() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Код хранится только на этом iPhone, восстановить его нельзя. Выйдите из аккаунта и войдите снова по номеру или почте — чаты останутся в облаке.")
        }
    }

    private var blockedText: String? {
        guard let until = lock.blockedUntil, until > now else { return nil }
        let left = Int(until.timeIntervalSince(now).rounded(.up))
        return "Слишком много попыток. Подождите \(left) с"
    }
}

/// Dots and a numeric keypad. `onComplete` gets the PIN when all digits are in and returns whether
/// it was accepted (a refused PIN shakes the dots and clears).
struct PasscodePad: View {
    var title: String
    var error: String? = nil
    var disabled = false
    var biometry: String? = nil
    var onBiometry: () -> Void = {}
    var footer: AnyView? = nil
    var onComplete: (String) -> Bool

    @State private var pin = ""
    @State private var shake: CGFloat = 0

    var body: some View {
        VStack(spacing: 0) {
            Spacer(minLength: 24)
            Image(systemName: "lock.fill")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(Cd.accentInk)
                .frame(width: 60, height: 60)
                .background(Cd.accentSoft, in: Circle())
            Text(title)
                .font(.cdTitle3)
                .foregroundStyle(Cd.ink)
                .padding(.top, 14)
            HStack(spacing: 18) {
                ForEach(0..<PasscodeLock.pinLength, id: \.self) { i in
                    Circle()
                        .fill(i < pin.count ? Cd.ink : Color.clear)
                        .overlay(Circle().stroke(Cd.inkFaint, lineWidth: 1.5))
                        .frame(width: 14, height: 14)
                }
            }
            .offset(x: shake)
            .padding(.top, 20)
            .accessibilityElement()
            .accessibilityLabel("Введено цифр: \(pin.count) из \(PasscodeLock.pinLength)")
            Text(error ?? " ")
                .font(.cdFootnote)
                .foregroundStyle(Cd.danger)
                .multilineTextAlignment(.center)
                .padding(.top, 14)
                .padding(.horizontal, 24)
            Spacer(minLength: 16)
            keypad
                .disabled(disabled)
                .opacity(disabled ? 0.4 : 1)
            if let footer {
                footer.padding(.top, 18)
            }
            Spacer(minLength: 24)
        }
        .frame(maxWidth: .infinity)
        .sensoryFeedback(.error, trigger: shake) { _, now in now != 0 }
    }

    private var keypad: some View {
        let rows = [["1", "2", "3"], ["4", "5", "6"], ["7", "8", "9"]]
        return VStack(spacing: 14) {
            ForEach(rows, id: \.self) { row in
                HStack(spacing: 24) {
                    ForEach(row, id: \.self) { key($0) }
                }
            }
            HStack(spacing: 24) {
                if let biometry {
                    Button(action: onBiometry) {
                        Image(systemName: biometry == "Touch ID" ? "touchid" : (biometry == "Optic ID" ? "opticid" : "faceid"))
                            .font(.system(size: 26, weight: .regular))
                            .foregroundStyle(Cd.ink)
                            .frame(width: 76, height: 76)
                    }
                    .accessibilityLabel(biometry)
                } else {
                    Color.clear.frame(width: 76, height: 76)
                }
                key("0")
                Button {
                    if !pin.isEmpty { pin.removeLast() }
                } label: {
                    Image(systemName: "delete.left")
                        .font(.system(size: 22, weight: .regular))
                        .foregroundStyle(Cd.ink)
                        .frame(width: 76, height: 76)
                }
                .accessibilityLabel("Стереть")
                .opacity(pin.isEmpty ? 0 : 1)
            }
        }
        .buttonStyle(.plain)
    }

    private func key(_ digit: String) -> some View {
        Button {
            guard pin.count < PasscodeLock.pinLength else { return }
            pin.append(digit)
            if pin.count == PasscodeLock.pinLength {
                let value = pin
                Task { @MainActor in
                    // Let the last dot fill before the answer.
                    try? await Task.sleep(nanoseconds: 120_000_000)
                    if !onComplete(value) {
                        withAnimation(.spring(response: 0.18, dampingFraction: 0.2)) { shake = 12 }
                        try? await Task.sleep(nanoseconds: 160_000_000)
                        withAnimation(.spring(response: 0.2, dampingFraction: 0.6)) { shake = 0 }
                    }
                    pin = ""
                }
            }
        } label: {
            Text(digit)
                .font(.onest(30, .regular, relativeTo: .title))
                .foregroundStyle(Cd.ink)
                .frame(width: 76, height: 76)
                .background(Cd.n3, in: Circle())
        }
    }
}
