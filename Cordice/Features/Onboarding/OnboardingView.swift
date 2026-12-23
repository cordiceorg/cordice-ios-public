import Contacts
import CordiceKit
import CryptoKit
import SwiftUI
import UserNotifications

/// After a new account is created (board «MF-Start · Регистрация и разрешения», Android
/// `SetupFlow`): find friends from the address book — our explanation first, then the system
/// prompt — and add them; then notifications, also explained first. Shown while
/// `OnboardingState.shared.pending`; every way out finishes it.
struct OnboardingView: View {
    @Environment(AppModel.self) private var app
    @State private var step: Step = .friends
    @State private var found: [Cordice_V1_User] = []

    private enum Step: Hashable {
        case friends
        case found
        case notifications
    }

    var body: some View {
        NavigationStack {
            Group {
                switch step {
                case .friends:
                    OnboardingFriendsAsk(onFound: { users in
                        found = users
                        if users.isEmpty { afterFriends() } else { go(.found) }
                    }, onSkip: afterFriends)
                case .found:
                    OnboardingFriendsFound(users: found, onDone: afterFriends)
                case .notifications:
                    OnboardingNotificationsAsk(onDone: finish)
                }
            }
            .transition(.asymmetric(insertion: .move(edge: .trailing).combined(with: .opacity), removal: .opacity))
        }
        .tint(Cd.accent)
    }

    private func go(_ next: Step) {
        withAnimation(.smooth(duration: 0.32)) { step = next }
    }

    private func afterFriends() {
        Task {
            let status = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus
            if status == .notDetermined { go(.notifications) } else { finish() }
        }
    }

    private func finish() {
        withAnimation(.smooth(duration: 0.32)) { OnboardingState.shared.finish() }
    }
}

// MARK: - Friends

private struct OnboardingFriendsAsk: View {
    var onFound: ([Cordice_V1_User]) -> Void
    var onSkip: () -> Void
    @Environment(AppModel.self) private var app
    @State private var busy = false
    @State private var error: String?
    @State private var errorTick = 0

    var body: some View {
        OnboardingAskPage(
            progress: 3, mascot: "think", title: "Найдём ваших друзей",
            text: "Cordice проверит, кто из вашей адресной книги уже здесь. Мы отправляем не сами контакты, а хэши номеров и почты. Сервер ищет совпадения и сразу забывает хэши. Найдём только тех, кто разрешил находить себя по номеру или почте.",
            primary: "Разрешить доступ", secondary: "Не сейчас", busy: busy, error: error,
            onPrimary: find, onSecondary: onSkip
        )
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button("Позже", action: onSkip)
            }
        }
        .sensoryFeedback(.error, trigger: errorTick)
    }

    private func find() {
        guard !busy else { return }
        busy = true
        error = nil
        let client = app.connection.client
        Task {
            defer { busy = false }
            let store = CNContactStore()
            var status = CNContactStore.authorizationStatus(for: .contacts)
            if status == .notDetermined {
                _ = try? await store.requestAccess(for: .contacts)
                status = CNContactStore.authorizationStatus(for: .contacts)
            }
            guard OnboardingAddressBook.canRead(status) else {
                onSkip()
                return
            }
            do {
                let hashes = try await Task.detached(priority: .userInitiated) { try OnboardingAddressBook.digests() }.value
                var users: [Cordice_V1_User] = []
                var seen = Set<Int64>()
                var start = 0
                while start < hashes.count {
                    let chunk = Array(hashes[start..<min(start + 500, hashes.count)])
                    start += 500
                    let imported = try await client.importContacts(hashes: chunk)
                    for u in imported.users where u.id != app.connection.myUserID && !seen.contains(u.id) {
                        seen.insert(u.id)
                        users.append(u)
                    }
                }
                for u in users { app.users.remember(u) }
                onFound(users)
            } catch {
                self.error = userMessage(for: error)
                errorTick += 1
            }
        }
    }
}

private struct OnboardingFriendsFound: View {
    var users: [Cordice_V1_User]
    var onDone: () -> Void
    @Environment(AppModel.self) private var app
    @State private var sent: Set<Int64> = []
    @State private var sentTick = 0

    var body: some View {
        List {
            Section {
                VStack(spacing: 10) {
                    HStack(spacing: -8) {
                        ForEach(users.prefix(4), id: \.id) { u in
                            Avatar(user: UserInfo(u), size: 40)
                                .padding(2)
                                .background(Cd.n1, in: Circle())
                        }
                    }
                    Text("\(users.count) \(RuFormat.plural(users.count, "друг", "друга", "друзей")) уже здесь")
                        .font(.onest(19, .bold, relativeTo: .title3))
                        .foregroundStyle(Cd.ink)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
                .listRowBackground(Color.clear)
                .accessibilityElement(children: .combine)
            }
            Section {
                ForEach(users, id: \.id) { u in
                    row(u)
                }
            }
        }
        .listStyle(.insetGrouped)
        .scrollContentBackground(.hidden)
        .background(Cd.n1.ignoresSafeArea())
        .navigationTitle("Друзья в Cordice")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button("Готово", action: onDone)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                PrimaryButton(title: "Добавить всех", isEnabled: users.contains { !sent.contains($0.id) }) {
                    for u in users { add(u) }
                }
                // «Позвать остальных»: my profile link through the system share sheet.
                ShareLink(item: inviteText) {
                    Text("Позвать остальных")
                        .font(.onest(17, .semibold, relativeTo: .headline))
                        .foregroundStyle(Cd.ink)
                        .frame(maxWidth: .infinity, minHeight: 52)
                }
                .buttonStyle(.glass)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
        }
        .sensoryFeedback(.success, trigger: sentTick)
    }

    private var inviteText: String {
        let name = app.meUser?.username ?? ""
        let link = name.isEmpty ? "https://app.cordice.org" : CordiceLinks.profileURL(name)
        return "Я в Cordice — пишите сюда: \(link)"
    }

    private func row(_ u: Cordice_V1_User) -> some View {
        let info = UserInfo(u)
        let on = sent.contains(u.id)
        return HStack(spacing: 12) {
            Avatar(user: info, size: 42)
            VStack(alignment: .leading, spacing: 2) {
                Text(info.name)
                    .font(.onest(15.5, .semibold, relativeTo: .body))
                    .foregroundStyle(Cd.ink)
                    .lineLimit(1)
                if !info.handle.isEmpty {
                    Text(info.handle)
                        .font(.cdFootnote)
                        .foregroundStyle(Cd.inkFaint)
                        .lineLimit(1)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Button(on ? "Добавлен" : "Добавить") { add(u) }
                .font(.onest(13, .semibold, relativeTo: .footnote))
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .tint(on ? Cd.n4 : Cd.accent)
                .foregroundStyle(on ? Cd.inkMuted : .white)
                .disabled(on)
                .accessibilityLabel(on ? "Заявка отправлена \(info.name)" : "Добавить \(info.name)")
        }
        .listRowBackground(Cd.n2)
    }

    private func add(_ u: Cordice_V1_User) {
        guard !sent.contains(u.id) else { return }
        sent.insert(u.id)
        sentTick += 1
        let client = app.connection.client
        Task {
            do {
                try await client.sendFriendRequest(u.id)
            } catch {
                sent.remove(u.id)
            }
        }
    }
}

// MARK: - Notifications

private struct OnboardingNotificationsAsk: View {
    var onDone: () -> Void
    @Environment(AppModel.self) private var app
    @State private var busy = false

    var body: some View {
        OnboardingAskPage(
            progress: nil, mascot: "wave", title: "Не пропустите важное",
            text: "Сообщения от друзей, звонки и @упоминания. Ночью — тихо, это настраивается.",
            primary: "Включить уведомления", secondary: "Позже", busy: busy, error: nil,
            onPrimary: {
                busy = true
                Task {
                    // The system prompt; once allowed, APNs registration and the server follow.
                    await app.push.requestAuthorization()
                    busy = false
                    onDone()
                }
            },
            onSecondary: onDone
        ) {
            preview
        }
    }

    /// What a notification will look like.
    private var preview: some View {
        HStack(spacing: 12) {
            Image(systemName: "bubble.left.fill")
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(Cd.accent, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 2) {
                Text("Cordice")
                    .font(.onest(14.5, .bold, relativeTo: .subheadline))
                    .foregroundStyle(Cd.ink)
                Text("Так будут выглядеть новые сообщения")
                    .font(.onest(13.5, relativeTo: .subheadline))
                    .foregroundStyle(Cd.inkMuted)
                    .lineLimit(1)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            Text("сейчас")
                .font(.cdCaption)
                .foregroundStyle(Cd.inkFaint)
        }
        .padding(12)
        .background(Cd.n3, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .padding(.top, 22)
        .accessibilityHidden(true)
    }
}

// MARK: - Shared

/// Mascot, title, text, an optional extra, the primary button and a quiet «not now».
private struct OnboardingAskPage<Extra: View>: View {
    var progress: Int?
    var mascot: String
    var title: String
    var text: String
    var primary: String
    var secondary: String
    var busy: Bool
    var error: String?
    var onPrimary: () -> Void
    var onSecondary: () -> Void
    @ViewBuilder var extra: Extra

    var body: some View {
        AuthPage(alignment: .center) {
            if let progress {
                AuthProgress(step: progress)
            }
            Spacer(minLength: 24)
            AuthMascot(name: mascot, size: 200)
            Text(title)
                .font(.onest(25, .bold, relativeTo: .largeTitle))
                .foregroundStyle(Cd.ink)
                .multilineTextAlignment(.center)
                .padding(.top, 16)
                .accessibilityAddTraits(.isHeader)
            Text(text)
                .font(.cdCallout)
                .foregroundStyle(Cd.inkMuted)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.top, 10)
                .fixedSize(horizontal: false, vertical: true)
            extra
            if let error {
                AuthErrorLine(text: error, centered: true)
            }
        } bottom: {
            PrimaryButton(title: primary, isLoading: busy, action: onPrimary)
            AuthLinkButton(title: secondary, muted: true, action: onSecondary)
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}

extension OnboardingAskPage where Extra == EmptyView {
    init(
        progress: Int?, mascot: String, title: String, text: String, primary: String, secondary: String,
        busy: Bool, error: String?, onPrimary: @escaping () -> Void, onSecondary: @escaping () -> Void
    ) {
        self.init(
            progress: progress, mascot: mascot, title: title, text: text, primary: primary, secondary: secondary,
            busy: busy, error: error, onPrimary: onPrimary, onSecondary: onSecondary, extra: { EmptyView() }
        )
    }
}

/// SHA-256 of every phone (E.164) and e-mail (lowercase) in the address book — the server only
/// ever sees these digests (`contacts.import`).
private enum OnboardingAddressBook {
    static func canRead(_ status: CNAuthorizationStatus) -> Bool {
        if status == .authorized { return true }
        if #available(iOS 18.0, *), status == .limited { return true }
        return false
    }

    static func digests() throws -> [Data] {
        let store = CNContactStore()
        let keys: [CNKeyDescriptor] = [CNContactPhoneNumbersKey as CNKeyDescriptor, CNContactEmailAddressesKey as CNKeyDescriptor]
        let request = CNContactFetchRequest(keysToFetch: keys)
        var values: [String] = []
        var seen = Set<String>()
        try store.enumerateContacts(with: request) { contact, _ in
            for number in contact.phoneNumbers {
                if let e164 = normalizePhone(number.value.stringValue), seen.insert(e164).inserted { values.append(e164) }
            }
            for address in contact.emailAddresses {
                let email = (address.value as String).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if email.contains("@"), seen.insert(email).inserted { values.append(email) }
            }
        }
        return values.map { Data(SHA256.hash(data: Data($0.utf8))) }
    }

    /// «+998 90 123-45-67», «90 123 45 67» (Uzbekistan by default), «8 912 …» (Russia) → E.164.
    static func normalizePhone(_ raw: String) -> String? {
        let d = raw.filter { $0.isASCII && $0.isNumber }
        if raw.trimmingCharacters(in: .whitespaces).hasPrefix("+") && d.count >= 8 { return "+" + d }
        if d.count == 9 { return "+998" + d }
        if d.count == 12 && d.hasPrefix("998") { return "+" + d }
        if d.count == 11 && d.hasPrefix("8") { return "+7" + d.dropFirst() }
        if d.count == 11 && d.hasPrefix("7") { return "+" + d }
        return nil
    }
}
