import CordiceKit
import CryptoKit
import Foundation
import Security

/// This phone's E2EE vault (cordice-docs/security/e2ee-chats.md §4), like Android's `E2eeStore`: the MLS state and the
/// opened messages in Application Support (excluded from backups, complete-until-first-unlock protection), every file
/// sealed with AES-256-GCM under a key that lives in the Keychain of this device only — copying the app's files or a
/// backup gives nothing.
final class E2eeVaultStore: E2eeVault, @unchecked Sendable {
    private let dir: URL
    private let plainDir: URL
    private let extraDir: URL
    private let oldDir: URL
    private let account: String
    private let lock = NSLock()
    private static let service = "org.cordice.app.e2ee"

    init(userID: Int64) {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        dir = base.appendingPathComponent("e2ee/\(userID)", isDirectory: true)
        plainDir = dir.appendingPathComponent("plain", isDirectory: true)
        extraDir = dir.appendingPathComponent("extra", isDirectory: true)
        oldDir = dir.appendingPathComponent("old", isDirectory: true)
        account = "e2ee-\(userID)"
        for d in [dir, plainDir, extraDir, oldDir] {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true, attributes: [
                .protectionKey: FileProtectionType.completeUntilFirstUserAuthentication,
            ])
        }
        var root = base.appendingPathComponent("e2ee", isDirectory: true)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
    }

    // MARK: The sealing key (Keychain, this device only)

    private lazy var key: SymmetricKey = loadOrMakeKey()

    private var keyQuery: [String: Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: Self.service, kSecAttrAccount as String: account]
    }

    private func loadOrMakeKey() -> SymmetricKey {
        var q = keyQuery
        q[kSecReturnData as String] = true
        q[kSecMatchLimit as String] = kSecMatchLimitOne
        var item: CFTypeRef?
        if SecItemCopyMatching(q as CFDictionary, &item) == errSecSuccess, let d = item as? Data, d.count == 32 {
            return SymmetricKey(data: d)
        }
        let k = SymmetricKey(size: .bits256)
        var add = keyQuery
        add[kSecValueData as String] = k.withUnsafeBytes { Data($0) }
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemDelete(keyQuery as CFDictionary)
        SecItemAdd(add as CFDictionary, nil)
        return k
    }

    private func seal(_ plain: Data, aad: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        return try? AES.GCM.seal(plain, using: key, authenticating: Data(aad.utf8)).combined
    }

    private func open(_ sealed: Data, aad: String) -> Data? {
        lock.lock(); defer { lock.unlock() }
        guard let box = try? AES.GCM.SealedBox(combined: sealed) else { return nil }
        return try? AES.GCM.open(box, using: key, authenticating: Data(aad.utf8))
    }

    private func write(_ url: URL, _ data: Data?) {
        guard let data else { return }
        try? data.write(to: url, options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
    }

    private func readSealed(_ url: URL, aad: String) -> Data? {
        guard let d = try? Data(contentsOf: url) else { return nil }
        return open(d, aad: aad)
    }

    // MARK: E2eeVault

    func loadState() -> Data? { readSealed(dir.appendingPathComponent("state.bin"), aad: "state") }

    func saveState(_ snapshot: Data) { write(dir.appendingPathComponent("state.bin"), seal(snapshot, aad: "state")) }

    private func plainName(_ conv: Int64, _ msg: Int64) -> String { "\(conv)_\(msg)" }

    func loadPlain(conversationID: Int64, messageID: Int64) -> String? {
        let name = plainName(conversationID, messageID)
        return readSealed(plainDir.appendingPathComponent(name), aad: name).map { String(decoding: $0, as: UTF8.self) }
    }

    func savePlain(conversationID: Int64, messageID: Int64, json: String) {
        let name = plainName(conversationID, messageID)
        write(plainDir.appendingPathComponent(name), seal(Data(json.utf8), aad: name))
    }

    func allPlain(conversationID: Int64?) -> [(Int64, Int64, String)] {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: plainDir.path)) ?? []
        return names.compactMap { name in
            let parts = name.split(separator: "_")
            guard parts.count == 2, let c = Int64(parts[0]), let m = Int64(parts[1]) else { return nil }
            if let conversationID, c != conversationID { return nil }
            guard let d = readSealed(plainDir.appendingPathComponent(name), aad: name) else { return nil }
            return (c, m, String(decoding: d, as: UTF8.self))
        }
    }

    /// Extra keys are short ASCII (`r12`, `rm34`, `sx<base64>`): the file name hides the base64's `/` and `+`.
    private func extraName(_ conv: Int64, _ key: String) -> String {
        "\(conv)_" + key.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: "+", with: ".")
    }

    func loadExtra(conversationID: Int64, key: String) -> String? {
        let name = extraName(conversationID, key)
        guard let d = readSealed(extraDir.appendingPathComponent(name), aad: name) else { return nil }
        let s = String(decoding: d, as: UTF8.self)
        return s.isEmpty ? nil : s
    }

    func saveExtra(conversationID: Int64, key: String, json: String) {
        let name = extraName(conversationID, key)
        write(extraDir.appendingPathComponent(name), seal(Data(json.utf8), aad: name))
    }

    private var renewedURL: URL { dir.appendingPathComponent("renewed.json") }

    private func renewed() -> [String: Int64] {
        guard let d = try? Data(contentsOf: renewedURL) else { return [:] }
        return (try? JSONDecoder().decode([String: Int64].self, from: d)) ?? [:]
    }

    func renewedAt(conversationID: Int64) -> Int64? { renewed()[String(conversationID)] }

    func setRenewedAt(conversationID: Int64, atMs: Int64) {
        lock.lock(); defer { lock.unlock() }
        var all = renewed()
        all[String(conversationID)] = atMs
        write(renewedURL, try? JSONEncoder().encode(all))
    }

    // The old state of a personal chat whose group was made anew: `<conv>` sealed, `<conv>.at` its time.
    func loadOldState(conversationID: Int64) -> Data? {
        let name = "\(conversationID)"
        guard let at = (try? String(contentsOf: oldDir.appendingPathComponent(name + ".at"), encoding: .utf8)).flatMap({ Int64($0) }),
              Int64(Date().timeIntervalSince1970 * 1000) - at < E2ee.oldStateMs else { return nil }
        return readSealed(oldDir.appendingPathComponent(name), aad: "old" + name)
    }

    func saveOldState(conversationID: Int64, snapshot: Data, renew: Bool) {
        let name = "\(conversationID)"
        write(oldDir.appendingPathComponent(name), seal(snapshot, aad: "old" + name))
        let atURL = oldDir.appendingPathComponent(name + ".at")
        if renew || !FileManager.default.fileExists(atPath: atURL.path) {
            write(atURL, Data(String(Int64(Date().timeIntervalSince1970 * 1000)).utf8))
        }
    }

    func dropOldStates() {
        let names = (try? FileManager.default.contentsOfDirectory(atPath: oldDir.path)) ?? []
        let now = Int64(Date().timeIntervalSince1970 * 1000)
        for name in names where name.hasSuffix(".at") {
            let conv = String(name.dropLast(3))
            let at = (try? String(contentsOf: oldDir.appendingPathComponent(name), encoding: .utf8)).flatMap { Int64($0) } ?? 0
            if now - at >= E2ee.oldStateMs {
                try? FileManager.default.removeItem(at: oldDir.appendingPathComponent(conv))
                try? FileManager.default.removeItem(at: oldDir.appendingPathComponent(name))
            }
        }
    }

    private var changedURL: URL { dir.appendingPathComponent("changed-keys.json") }

    func loadChangedKeys() -> [Int64: [Int64]] {
        guard let d = try? Data(contentsOf: changedURL), let raw = try? JSONDecoder().decode([String: [Int64]].self, from: d) else { return [:] }
        var out: [Int64: [Int64]] = [:]
        for (k, v) in raw { if let c = Int64(k) { out[c] = v } }
        return out
    }

    func saveChangedKeys(_ byChat: [Int64: [Int64]]) {
        var raw: [String: [Int64]] = [:]
        for (k, v) in byChat { raw[String(k)] = v }
        write(changedURL, try? JSONEncoder().encode(raw))
    }

    /// Signed out: the files go, and so does the Keychain key that sealed them (a copy made earlier opens nothing).
    func wipe() {
        try? FileManager.default.removeItem(at: dir)
        SecItemDelete(keyQuery as CFDictionary)
    }
}
