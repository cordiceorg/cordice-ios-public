import CordiceKit
import Observation
import SwiftUI

// Phone and e-mail of the account: shown in «Изменить
// профиль» and «Приватность → Почта для входа», changed with codes from both the current and the
// new value (`account.startIdentityChange` → `confirmOldIdentity` → `confirmNewIdentity`).

/// My sign-in identities, loaded with `account.getMe`.
@MainActor
@Observable
final class MeIdentities {
    var list: [Cordice_V1_Identity]?
    var failed = false
    /// Layer 25: my birthday (with the year) and whether others see the year.
    var birthday: Cordice_V1_Birthday?
    var birthdayHideYear = false

    func load(_ app: AppModel) async {
        do {
            let me = try await app.connection.client.getMe()
            apply(me)
            app.setMe(me.user)
            failed = false
        } catch {
            if list == nil { failed = true }
        }
    }

    func apply(_ me: Cordice_V1_Me) {
        list = me.identities
        birthday = me.hasBirthday ? me.birthday : nil
        birthdayHideYear = me.birthdayHideYear
    }

    var phone: String? { list?.first(where: { $0.kind == .phone })?.value }
    var email: String? { list?.first(where: { $0.kind == .email })?.value }

    /// «al•••@mail.ru».
    static func maskedEmail(_ v: String) -> String {
        guard let at = v.firstIndex(of: "@") else { return v }
        return String(v[..<at].prefix(2)) + "•••@" + String(v[v.index(after: at)...])
    }
}

/// «Номер телефона» / «Почта»: new value → code from the current one (if there is one) → code from
/// the new one → done. After a change the other sessions can be ended right here.
struct MeIdentityChangePage: View {
    let kind: Cordice_V1_ContactKind
    /// The current value, nil when the account has none of this kind yet.
    let current: String?
    var onDone: () -> Void = {}

    private enum Step: Equatable {
        case enter
        case oldCode
        case newCode
        case done
    }

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var step: Step = .enter
    @State private var value = ""
    @State private var code = ""
    @State private var change: Cordice_V1_IdentityChange?
    @State private var error: String?
    @State private var busy = false
    @State private var confirmEnd = false
    @FocusState private var focused: Bool

    private var isEmail: Bool { kind == .email }

    /// What goes to the server: an e-mail lowercased, a phone as E.164 (9 digits = Uzbekistan).
    private var destination: String? {
        guard let d = LoginDestination(value) else { return nil }
        return d.isEmail == isEmail ? d.wireValue : nil
    }

    private var isSame: Bool {
        guard let destination, let current else { return false }
        return destination == (LoginDestination(current)?.wireValue ?? current)
    }

    var body: some View {
        List {
            switch step {
            case .enter: enterSection
            case .oldCode: codeSection(to: change?.hasOldMasked == true ? change!.oldMasked : (current ?? ""), old: true)
            case .newCode: codeSection(to: change?.newMasked ?? value, old: false)
            case .done: doneSection
            }
        }
        .meListStyle()
        .animation(Cd.Motion.panel, value: step)
        .navigationTitle(isEmail ? "Почта" : "Номер телефона")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                if busy {
                    ProgressView()
                } else if step == .enter {
                    Button("Далее") { start() }
                        .disabled(destination == nil || isSame)
                } else if step == .oldCode || step == .newCode {
                    Button("Далее") { confirm() }
                        .disabled(code.count < 4)
                }
            }
        }
        .onAppear { focused = true }
        .confirmationDialog("Завершить другие сеансы?", isPresented: $confirmEnd, titleVisibility: .visible) {
            Button("Завершить", role: .destructive) { endOthers() }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Выйдете везде, кроме этого телефона.")
        }
    }

    // MARK: Steps

    @ViewBuilder
    private var enterSection: some View {
        if let current {
            Section {
                MeValueLabel(title: "Сейчас", value: isEmail ? current : MeFormat.phone(current))
            }
            .meRow()
        }
        Section {
            TextField(isEmail ? "Новая почта" : "Новый номер, +998 …", text: $value)
                .keyboardType(isEmail ? .emailAddress : .phonePad)
                .textContentType(isEmail ? .emailAddress : .telephoneNumber)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .focused($focused)
                .submitLabel(.next)
                .onSubmit { if destination != nil && !isSame { start() } }
                .onChange(of: value) { _, _ in error = nil }
        } header: {
            Text(isEmail ? "Новая почта" : "Новый номер")
        } footer: {
            if let error {
                Text(error).foregroundStyle(Cd.danger)
            } else if isSame {
                Text(isEmail ? "Это ваша текущая почта." : "Это ваш текущий номер.")
            } else if current != nil {
                Text("Сначала пришлём код на текущий \(isEmail ? "адрес" : "номер"), потом — на новый. Так никто не сменит его без вас.")
            } else {
                Text("Пришлём код на \(isEmail ? "эту почту" : "этот номер"). По нему тоже можно будет входить.")
            }
        }
        .meRow()
    }

    private func codeSection(to: String, old: Bool) -> some View {
        Section {
            TextField("Код", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .font(.onest(22, .semibold, relativeTo: .title2))
                .multilineTextAlignment(.center)
                .focused($focused)
                .onChange(of: code) { _, v in
                    let digits = String(v.filter(\.isNumber).prefix(8))
                    if digits != v { code = digits }
                    error = nil
                }
        } header: {
            Text(old ? "Код с текущего \(isEmail ? "адреса" : "номера")" : "Код с нового \(isEmail ? "адреса" : "номера")")
        } footer: {
            if let error {
                Text(error).foregroundStyle(Cd.danger)
            } else {
                Text("Отправили на \(to). Шаг \(old ? 2 : (current == nil ? 2 : 3)) из \(current == nil ? 2 : 3).")
            }
        }
        .meRow()
    }

    @ViewBuilder
    private var doneSection: some View {
        Section {
            VStack(spacing: 10) {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 44, weight: .semibold))
                    .foregroundStyle(Cd.success)
                Text(isEmail ? "Почта изменена" : "Номер изменён")
                    .font(.cdTitle3)
                    .foregroundStyle(Cd.ink)
                Text("Теперь коды для входа приходят на \(change?.newMasked ?? value). На старый \(isEmail ? "адрес" : "номер") отправили уведомление о смене.")
                    .font(.cdSubhead)
                    .foregroundStyle(Cd.inkMuted)
                    .multilineTextAlignment(.center)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        }
        .listRowBackground(Color.clear)

        if let n = change?.otherSessions, n > 0 {
            Section {
                Button(role: .destructive) { confirmEnd = true } label: {
                    Text("Завершить другие сеансы (\(n))").foregroundStyle(Cd.danger)
                }
            } footer: {
                Text("Если вы меняете \(isEmail ? "почту" : "номер"), потому что кто-то вошёл в аккаунт, — завершите все остальные сеансы.")
            }
            .meRow()
        }

        Section {
            Button("Готово") { dismiss() }
                .foregroundStyle(Cd.accentInk)
        }
        .meRow()
    }

    // MARK: Actions

    private func start() {
        guard let destination, !isSame else { return }
        busy = true
        let client = app.connection.client
        Task {
            do {
                let c = try await client.startIdentityChange(destination: destination)
                apply(c)
            } catch {
                self.error = userMessage(for: error)
            }
            busy = false
        }
    }

    private func confirm() {
        guard let change, code.count >= 4 else { return }
        busy = true
        let client = app.connection.client
        let value = code
        let old = step == .oldCode
        Task {
            do {
                let c = old
                    ? try await client.confirmOldIdentity(changeID: change.changeID, code: value)
                    : try await client.confirmNewIdentity(changeID: change.changeID, code: value)
                apply(c)
            } catch {
                self.error = userMessage(for: error)
            }
            busy = false
        }
    }

    private func apply(_ c: Cordice_V1_IdentityChange) {
        change = c
        code = ""
        error = nil
        switch c.step {
        case "old": step = .oldCode
        case "new": step = .newCode
        case "done":
            step = .done
            onDone()
        default:
            error = "Что-то пошло не так — попробуйте ещё раз"
        }
    }

    private func endOthers() {
        let client = app.connection.client
        Task {
            do {
                try await client.resetOtherSessions()
                app.showToast("Другие сеансы завершены")
                change?.otherSessions = 0
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}
