import SwiftUI

/// «Двухэтапная защита»: 6 digits from the authenticator app, or a backup code «xxxx-xxxx».
struct AuthTwoFactorView: View {
    var flow: AuthFlow
    let ticket: String
    @State private var backup = false
    @State private var code = ""
    @FocusState private var focused: Bool

    private var ok: Bool {
        backup ? code.filter { $0.isLetter || $0.isNumber }.count >= 8 : code.count == 6
    }

    var body: some View {
        AuthPage(alignment: .center) {
            AuthIconTile(symbol: "lock.fill")
                .padding(.top, 8)
            Text("Двухэтапная защита")
                .font(.onest(26, .bold, relativeTo: .largeTitle))
                .foregroundStyle(Cd.ink)
                .multilineTextAlignment(.center)
                .padding(.top, 16)
                .accessibilityAddTraits(.isHeader)
            Text(backup
                 ? "Введите один из резервных кодов — каждый работает один раз."
                 : "Вы включили дополнительную защиту. Введите 6 цифр из приложения-аутентификатора.")
                .font(.onest(14.5, relativeTo: .callout))
                .foregroundStyle(Cd.inkMuted)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.top, 8)
                .fixedSize(horizontal: false, vertical: true)

            VStack(alignment: .leading, spacing: 0) {
                AuthFieldLabel(text: backup ? "Резервный код" : "Код из приложения")
                field
                if let error = flow.twoFactorError ?? flow.error {
                    Text(error)
                        .font(.onest(13.5, relativeTo: .footnote))
                        .foregroundStyle(Cd.danger)
                        .padding(.top, 8)
                        .padding(.leading, 4)
                }
            }
            .padding(.top, 22)

            AuthLinkButton(title: backup ? "Ввести код из приложения" : "Нет доступа к приложению? Резервный код") {
                backup.toggle()
                code = ""
                flow.clearTwoFactorError()
                focused = true
            }
            .padding(.top, 14)
        } bottom: {
            PrimaryButton(title: "Войти", isLoading: flow.busy, isEnabled: ok) { submit() }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            focused = true
        }
    }

    @ViewBuilder
    private var field: some View {
        if backup {
            TextField("", text: Binding(get: { code }, set: { set($0) }), prompt: Text("xxxx-xxxx").foregroundStyle(Cd.inkFaint))
                .font(.onest(19, .semibold, relativeTo: .title3))
                .foregroundStyle(Cd.ink)
                .keyboardType(.asciiCapable)
                .textInputAutocapitalization(.never)
                .autocorrectionDisabled()
                .submitLabel(.go)
                .focused($focused)
                .onSubmit { if ok { submit() } }
                .accessibilityLabel("Резервный код")
                .authInput(focused: focused, error: flow.twoFactorError != nil, height: 54)
        } else {
            TextField("", text: Binding(get: { code }, set: { set($0) }), prompt: Text("000000").foregroundStyle(Cd.inkFaint))
                .font(.onest(22, .semibold, relativeTo: .title2))
                .tracking(4)
                .monospacedDigit()
                .foregroundStyle(Cd.ink)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .focused($focused)
                .accessibilityLabel("Код из приложения, 6 цифр")
                .authInput(focused: focused, error: flow.twoFactorError != nil, height: 54)
        }
    }

    private func set(_ value: String) {
        if flow.twoFactorError != nil { flow.clearTwoFactorError() }
        if backup {
            code = String(value.prefix(12))
        } else {
            code = String(value.filter(\.isASCIIDigitChar).prefix(6))
            if code.count == 6 { submit() }
        }
    }

    private func submit() {
        guard ok, !flow.busy else { return }
        flow.checkTwoFactor(ticket: ticket, code: code)
    }
}
