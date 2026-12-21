import SwiftUI

/// Sign-in can't go on: too many attempts, a blocked account, sign-up by invitation only. Offers the other
/// way in (number ↔ e-mail) or another number / address.
struct AuthStopView: View {
    var flow: AuthFlow
    let stop: AuthStop

    private var art: String {
        switch stop.kind {
        case .tooMany: return "sleep"
        case .disabled: return "dizzy"
        case .alpha: return "think"
        }
    }

    private var title: String {
        switch stop.kind {
        case .tooMany: return "Слишком много попыток"
        case .disabled: return stop.email ? "Почта заблокирована" : "Номер заблокирован"
        case .alpha: return "Пока по приглашениям"
        }
    }

    var body: some View {
        AuthPage(alignment: .center) {
            AuthMascot(name: art, size: 190)
                .padding(.top, 22)
            Text(title)
                .font(.onest(24, .bold, relativeTo: .largeTitle))
                .foregroundStyle(Cd.ink)
                .multilineTextAlignment(.center)
                .padding(.top, 14)
                .accessibilityAddTraits(.isHeader)
            Text(stop.text)
                .font(.cdCallout)
                .foregroundStyle(Cd.inkMuted)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .padding(.top, 10)
                .fixedSize(horizontal: false, vertical: true)

            VStack(spacing: 0) {
                if stop.kind == .disabled {
                    row(
                        symbol: "arrow.uturn.backward",
                        title: stop.email ? "Войти с другой почтой" : "Войти с другим номером",
                        tile: Cd.accent
                    ) { flow.restart(email: stop.email) }
                } else {
                    row(symbol: "qrcode", title: "Войти по QR с другого устройства", tile: Cd.accent) {
                        flow.error = nil
                        flow.path = [.qr]
                    }
                    if AuthFlow.phoneSignIn || !stop.email {
                        divider
                        row(
                            symbol: stop.email ? "phone.fill" : "envelope.fill",
                            title: stop.email ? "Войти по номеру телефона" : "Войти через почту",
                            tile: Color(hex: 0x3B82F6)
                        ) { flow.restart(email: !stop.email) }
                    }
                    if stop.kind == .alpha {
                        divider
                        row(
                            symbol: "arrow.uturn.backward",
                            title: stop.email ? "Ввести другую почту" : "Ввести другой номер",
                            tile: Cd.n5
                        ) { flow.restart(email: stop.email) }
                    }
                }
            }
            .background(Cd.n3, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .padding(.top, 24)
        }
        .navigationBarTitleDisplayMode(.inline)
    }

    private var divider: some View {
        Divider()
            .overlay(Cd.line)
            .padding(.leading, 58)
    }

    private func row(symbol: String, title: String, tile: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 14) {
                Image(systemName: symbol)
                    .font(.system(size: 15, weight: .semibold))
                    .foregroundStyle(.white)
                    .frame(width: 32, height: 32)
                    .background(tile, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                    .accessibilityHidden(true)
                Text(title)
                    .font(.onest(15.5, .medium, relativeTo: .body))
                    .foregroundStyle(Cd.ink)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.system(size: 14, weight: .semibold))
                    .foregroundStyle(Cd.inkFaint)
                    .accessibilityHidden(true)
            }
            .padding(12)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
