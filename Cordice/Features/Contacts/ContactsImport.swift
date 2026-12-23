import Contacts
import CordiceKit
import CryptoKit
import SwiftUI
import UIKit

/// «Друзья из контактов» (Android setup «Найдём ваших друзей» → «N друзей уже здесь»).
/// Runs only when tapped: asks for Contacts, hashes E.164 phones and lowercase e-mails with
/// SHA-256 on the phone and sends only the hashes.
struct ContactsImportSheet: View {
    private enum Phase {
        case ask
        case working
        case found([Cordice_V1_User])
        case denied
        case failed(String)
    }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var phase: Phase = .ask
    @State private var sent: Set<Int64> = []

    var body: some View {
        NavigationStack {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Cd.n1)
                .navigationTitle("Друзья из контактов")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Закрыть") { dismiss() }
                    }
                }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch phase {
        case .ask:
            intro(busy: false)
        case .working:
            intro(busy: true)
        case .denied:
            VStack(spacing: 16) {
                EmptyStateView(
                    mascot: "think", title: "Нет доступа к контактам",
                    message: "Разрешите Cordice контакты в настройках iOS. Мы отправляем не сами контакты, а хэши номеров и почты."
                )
                PrimaryButton(title: "Открыть настройки") {
                    if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
            }
        case .failed(let text):
            VStack(spacing: 16) {
                EmptyStateView(mascot: "dizzy", title: "Не получилось", message: text)
                PrimaryButton(title: "Попробовать снова") { run() }
                    .padding(.horizontal, 20)
                    .padding(.bottom, 20)
            }
        case .found(let users):
            if users.isEmpty {
                EmptyStateView(
                    mascot: "calm", title: "Пока никого",
                    message: "Из ваших контактов в Cordice ещё никого нет. Пригласите их — ссылка во вкладке «Контакты».",
                    actionTitle: "Готово", action: { dismiss() }
                )
            } else {
                foundList(users)
            }
        }
    }

    private func intro(busy: Bool) -> some View {
        VStack(spacing: 14) {
            Spacer(minLength: 0)
            Mascot(name: "think", size: 140)
            Text("Найдём ваших друзей")
                .font(.cdTitle)
                .foregroundStyle(Cd.ink)
            Text("Cordice проверит, кто из вашей адресной книги уже здесь. Мы отправляем не сами контакты, а хэши номеров и почты. Сервер ищет совпадения и сразу забывает хэши. Найдём только тех, кто разрешил находить себя по номеру или почте.")
                .font(.cdSubhead)
                .foregroundStyle(Cd.inkMuted)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            Spacer(minLength: 0)
            PrimaryButton(title: "Найти друзей", isLoading: busy) { run() }
                .padding(.horizontal, 20)
                .padding(.bottom, 20)
        }
    }

    private func foundList(_ users: [Cordice_V1_User]) -> some View {
        let addable = users.filter { canAdd($0.id) }
        return List {
            Section {
                VStack(spacing: 10) {
                    HStack(spacing: -8) {
                        ForEach(users.prefix(4), id: \.id) { u in
                            Avatar(user: UserInfo(u), size: 36)
                                .padding(2)
                                .background(Cd.n1, in: Circle())
                        }
                    }
                    Text("\(users.count) \(RuFormat.plural(users.count, "друг", "друга", "друзей")) уже здесь")
                        .font(.cdTitle2)
                        .foregroundStyle(Cd.ink)
                    PrimaryButton(title: "Добавить всех", isEnabled: !addable.isEmpty) {
                        for u in addable { send(u.id) }
                    }
                }
                .frame(maxWidth: .infinity)
            }
            .listRowBackground(Color.clear)

            Section {
                ForEach(users, id: \.id) { u in
                    let info = UserInfo(u)
                    HStack(spacing: 12) {
                        Avatar(user: info, size: 42)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(info.name).font(.cdHeadline).foregroundStyle(Cd.ink).lineLimit(1)
                            if !info.handle.isEmpty {
                                Text(info.handle).font(.cdFootnote).foregroundStyle(Cd.inkFaint).lineLimit(1)
                            }
                        }
                        Spacer(minLength: 4)
                        if app.contacts.isFriend(u.id) {
                            Text("В друзьях").font(.cdFootnote.weight(.semibold)).foregroundStyle(Cd.success)
                        } else if sent.contains(u.id) || app.contacts.outgoingRequest(to: u.id) != nil {
                            Text("Заявка отправлена").font(.cdFootnote).foregroundStyle(Cd.inkFaint)
                        } else {
                            Button("Добавить") { send(u.id) }
                                .font(.cdSubhead.weight(.semibold))
                                .buttonStyle(.borderedProminent)
                                .tint(Cd.accent)
                        }
                    }
                }
            }
            .meRow()
        }
        .meListStyle()
    }

    private func canAdd(_ id: Int64) -> Bool {
        !app.contacts.isFriend(id) && !sent.contains(id) && app.contacts.outgoingRequest(to: id) == nil
    }

    private func run() {
        phase = .working
        Task {
            let store = CNContactStore()
            let status = CNContactStore.authorizationStatus(for: .contacts)
            var allowed = status == .authorized || status == .limited
            if status == .notDetermined {
                allowed = (try? await store.requestAccess(for: .contacts)) ?? false
            }
            guard allowed else {
                phase = .denied
                return
            }
            do {
                let digests = try await Task.detached(priority: .userInitiated) { try ContactsDigests.make() }.value
                let users = try await app.contacts.importAddressBook(digests)
                phase = .found(users)
            } catch {
                phase = .failed(userMessage(for: error))
            }
        }
    }

    private func send(_ id: Int64) {
        guard canAdd(id) else { return }
        sent.insert(id)
        Task {
            do {
                try await app.contacts.sendRequest(id)
            } catch {
                sent.remove(id)
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

/// The address book as SHA-256 digests (never the raw values).
enum ContactsDigests {
    static func make() throws -> [Data] {
        let store = CNContactStore()
        let keys: [CNKeyDescriptor] = [
            CNContactPhoneNumbersKey as CNKeyDescriptor,
            CNContactEmailAddressesKey as CNKeyDescriptor,
        ]
        let request = CNContactFetchRequest(keysToFetch: keys)
        var values: [String] = []
        var seen: Set<String> = []
        try store.enumerateContacts(with: request) { contact, _ in
            for phone in contact.phoneNumbers {
                if let e164 = normalizePhone(phone.value.stringValue), seen.insert(e164).inserted { values.append(e164) }
            }
            for mail in contact.emailAddresses {
                let v = (mail.value as String).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if v.contains("@"), seen.insert(v).inserted { values.append(v) }
            }
        }
        return values.map { Data(SHA256.hash(data: Data($0.utf8))) }
    }

    /// «+998 90 123-45-67», «90 123 45 67» (Uzbekistan by default), «8 912 …» (Russia) → E.164
    /// (same rules as Android `normalizePhone`).
    static func normalizePhone(_ raw: String) -> String? {
        let digits = raw.filter(\.isNumber).filter(\.isASCII)
        let plus = raw.trimmingCharacters(in: .whitespaces).hasPrefix("+")
        if plus && digits.count >= 8 { return "+" + digits }
        if digits.count == 9 { return "+998" + digits }
        if digits.count == 12 && digits.hasPrefix("998") { return "+" + digits }
        if digits.count == 11 && digits.hasPrefix("8") { return "+7" + digits.dropFirst() }
        if digits.count == 11 && digits.hasPrefix("7") { return "+" + digits }
        return nil
    }
}
