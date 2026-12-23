import SwiftUI

/// «Войти по QR-коду»: this device shows a code, a signed-in one scans it in
/// «Я → Устройства → Подключить устройство». The code renews itself; polling stops when the
/// screen goes away.
struct AuthQRView: View {
    var flow: AuthFlow

    private let steps = [
        "Откройте Cordice на телефоне, где вы уже вошли",
        "«Я» → «Устройства» → «Подключить устройство»",
        "Наведите камеру на этот код",
    ]

    var body: some View {
        AuthPage(alignment: .center) {
            Text("Войти по QR-коду")
                .font(.onest(26, .bold, relativeTo: .largeTitle))
                .foregroundStyle(Cd.ink)
                .accessibilityAddTraits(.isHeader)
                .padding(.top, 8)

            ZStack {
                RoundedRectangle(cornerRadius: 24, style: .continuous)
                    .fill(.white)
                if let token = flow.qrToken {
                    QRCodeView(text: token.url)
                        .id(token.token)
                        .transition(.opacity)
                        .accessibilityLabel("QR-код для входа")
                } else {
                    ProgressView()
                        .controlSize(.large)
                        .tint(Cd.accent)
                        .accessibilityLabel("Готовим код")
                }
            }
            .frame(width: 240, height: 240)
            .animation(Cd.Motion.panel, value: flow.qrToken?.token)
            .padding(.top, 18)

            VStack(alignment: .leading, spacing: 8) {
                ForEach(steps.indices, id: \.self) { i in
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text("\(i + 1).")
                            .foregroundStyle(Cd.inkMuted)
                            .frame(width: 22, alignment: .leading)
                        Text(steps[i])
                            .foregroundStyle(Cd.ink)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .font(.onest(15, relativeTo: .body))
                    .accessibilityElement(children: .combine)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 20)

            TimelineView(.periodic(from: .now, by: 1)) { context in
                Group {
                    if let error = flow.qrError {
                        Text(error).foregroundStyle(Cd.danger)
                    } else if flow.qrToken == nil {
                        Text("Готовим код…").foregroundStyle(Cd.inkFaint)
                    } else {
                        Text("Код обновится через \(authClock(Int(flow.qrExpiresAt.timeIntervalSince(context.date).rounded(.up))))")
                            .foregroundStyle(Cd.inkFaint)
                            .monospacedDigit()
                    }
                }
                .font(.onest(13.5, relativeTo: .footnote))
                .multilineTextAlignment(.center)
            }
            .padding(.top, 14)

            AuthLinkButton(title: AuthFlow.phoneSignIn ? "Войти по номеру" : "Войти по почте") {
                flow.emailMode = !AuthFlow.phoneSignIn || flow.emailMode
                flow.path.removeAll()
            }
                .padding(.top, 8)
        }
        .navigationBarTitleDisplayMode(.inline)
        .task { await flow.runQRLogin() }
    }
}
