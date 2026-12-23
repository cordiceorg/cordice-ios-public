import CordiceKit
import SwiftUI

// «Ключи доступа»: the passkeys of my account, made on the web or
// the desktop, listed over REST (`/api/v1/me/passkeys`) and removable here. Adding a key stays on
// the clients where signing in with one works (the iOS app has no passkey sign-in yet).

enum MePasskeys {
    @MainActor
    static func list(_ app: AppModel) async throws -> [PasskeyInfo] {
        let client = app.connection.client
        guard let token = await client.credentials?.accessToken else { throw UploadError.server("Нужно войти") }
        return try await RestClient(rpcURL: client.url).passkeys(accessToken: token)
    }

    @MainActor
    static func delete(_ id: String, _ app: AppModel) async throws {
        let client = app.connection.client
        guard let token = await client.credentials?.accessToken else { throw UploadError.server("Нужно войти") }
        try await RestClient(rpcURL: client.url).deletePasskey(id: id, accessToken: token)
    }

    /// The server's words, or a short line of our own (the generic upload texts talk about photos).
    static func message(_ error: Error) -> String {
        if case .server(let m)? = error as? UploadError { return m }
        if error is URLError { return "Нет связи с сервером" }
        return "Не получилось — попробуйте ещё раз"
    }
}

struct MePasskeysPage: View {
    /// The number of keys, for the row in «Приватность».
    var onCount: (Int) -> Void = { _ in }

    @Environment(AppModel.self) private var app
    @State private var keys: [PasskeyInfo]?
    @State private var failed = false
    @State private var removing: PasskeyInfo?

    var body: some View {
        List {
            Section {
                VStack(spacing: 8) {
                    Image(systemName: "person.badge.key.fill")
                        .font(.system(size: 30, weight: .semibold))
                        .foregroundStyle(Cd.accentInk)
                        .frame(width: 64, height: 64)
                        .background(Cd.accentSoft, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                    Text("Ключ доступа — вход по отпечатку, лицу или PIN устройства, без кода из СМС или почты.")
                        .font(.cdSubhead)
                        .foregroundStyle(Cd.inkMuted)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
            }
            .listRowBackground(Color.clear)

            if let keys {
                Section {
                    if keys.isEmpty {
                        Text("Ключей пока нет")
                            .foregroundStyle(Cd.inkFaint)
                    }
                    ForEach(keys) { key in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(key.name.isEmpty ? "Ключ доступа" : key.name)
                                .foregroundStyle(Cd.ink)
                                .lineLimit(1)
                            Text(subtitle(key))
                                .font(.cdFootnote)
                                .foregroundStyle(Cd.inkFaint)
                                .lineLimit(1)
                        }
                        .swipeActions {
                            Button("Удалить", role: .destructive) { removing = key }
                        }
                        .contextMenu {
                            Button("Удалить", systemImage: "trash", role: .destructive) { removing = key }
                        }
                    }
                } header: {
                    Text("Мои ключи")
                } footer: {
                    Text(keys.isEmpty
                         ? "Создать ключ можно в настройках веб-версии или Cordice для компьютера."
                         : "Смахните влево, чтобы удалить ключ. Новый ключ создаётся в веб-версии или в Cordice для компьютера.")
                }
                .meRow()
            } else if failed {
                Section {
                    MeRetryRow(title: "Мои ключи") { Task { await load() } }
                }
                .meRow()
            } else {
                Section { MeLoadingRow() }
                    .meRow()
            }
        }
        .meListStyle()
        .navigationTitle("Ключи доступа")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .confirmationDialog(
            "Удалить ключ «\(removing.map { $0.name.isEmpty ? "Ключ доступа" : $0.name } ?? "")»?",
            isPresented: Binding(get: { removing != nil }, set: { if !$0 { removing = nil } }),
            titleVisibility: .visible,
            presenting: removing
        ) { key in
            Button("Удалить", role: .destructive) { remove(key) }
            Button("Отмена", role: .cancel) {}
        } message: { _ in
            Text("Войти с ним больше не получится. Остальные способы входа останутся.")
        }
    }

    private func subtitle(_ key: PasskeyInfo) -> String {
        var parts: [String] = []
        if let c = key.createdAt { parts.append("Создан \(RuFormat.day(c).lowercased())") }
        if let u = key.lastUsedAt { parts.append("вход \(RuFormat.day(u).lowercased())") } else { parts.append("ещё не использовался") }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        do {
            let list = try await MePasskeys.list(app)
            keys = list
            failed = false
            onCount(list.count)
        } catch {
            if keys == nil { failed = true }
        }
    }

    private func remove(_ key: PasskeyInfo) {
        Task {
            do {
                try await MePasskeys.delete(key.id, app)
                keys?.removeAll { $0.id == key.id }
                onCount(keys?.count ?? 0)
                app.showToast("Ключ удалён")
            } catch {
                app.showToast(MePasskeys.message(error), error: true)
            }
        }
    }
}
