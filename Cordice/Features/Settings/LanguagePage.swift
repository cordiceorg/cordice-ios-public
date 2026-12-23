import CordiceKit
import SwiftUI

/// The interface language (layer 25, `account.setLanguage`): saved on the account (the server writes
/// service messages and e-mails in it) and applied to this app after a restart. Only languages whose
/// translation of the app is complete are offered; until there are two, «Я» has no «Язык» row.
enum MeLanguage {
    /// Code and its own name. Add a language here only together with its full translation
    /// (Text literals are localization keys; the strings files come with the translation).
    static let complete: [(code: String, name: String)] = [
        ("ru", "Русский"),
    ]

    static var offered: Bool { complete.count > 1 }

    /// What the app shows now: the first of iOS's preferred languages that we have, else Russian.
    static var current: String {
        let preferred = (UserDefaults.standard.stringArray(forKey: "AppleLanguages") ?? Locale.preferredLanguages)
            .map { String($0.prefix(2)) }
        return preferred.first { code in complete.contains { $0.code == code } } ?? "ru"
    }

    static func name(_ code: String) -> String {
        complete.first { $0.code == code }?.name ?? code
    }
}

struct MeLanguagePage: View {
    @Environment(AppModel.self) private var app
    @State private var selected = MeLanguage.current
    @State private var busy = false
    @State private var restart = false

    var body: some View {
        List {
            Section {
                ForEach(MeLanguage.complete, id: \.code) { lang in
                    MeCheckRow(title: lang.name, selected: selected == lang.code) { set(lang.code) }
                }
            } footer: {
                Text("Язык сохранится в аккаунте: на нём придут письма и служебные сообщения. Приложение переключится после перезапуска.")
            }
            .meRow()
        }
        .meListStyle()
        .disabled(busy)
        .navigationTitle("Язык")
        .navigationBarTitleDisplayMode(.inline)
        .alert("Перезапустите Cordice", isPresented: $restart) {
            Button("Понятно", role: .cancel) {}
        } message: {
            Text("Закройте приложение и откройте снова — интерфейс будет на новом языке.")
        }
    }

    private func set(_ code: String) {
        guard code != selected else { return }
        let before = selected
        selected = code
        busy = true
        let client = app.connection.client
        Task {
            do {
                let me = try await client.setLanguage(code)
                app.setMe(me.user)
                UserDefaults.standard.set([code], forKey: "AppleLanguages")
                restart = true
            } catch {
                selected = before
                app.showToast("Не удалось сохранить", error: true)
            }
            busy = false
        }
    }
}
