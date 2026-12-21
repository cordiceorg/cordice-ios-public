import CordiceKit
import SwiftUI

/// Signed out: intro (first launch) → number / e-mail → code → (new account) name → username;
/// or two-step verification; or QR from another device. One NavigationStack — the system back
/// button and swipe step back; `AuthFlow.path` is the state.
struct LoginFlowView: View {
    @Bindable var flow: AuthFlow
    @Environment(AppModel.self) private var app
    @State private var showServer = false

    var body: some View {
        NavigationStack(path: $flow.path) {
            Group {
                if flow.introSeen {
                    AuthDestinationView(flow: flow, showServer: $showServer)
                        .transition(.move(edge: .trailing).combined(with: .opacity))
                } else {
                    AuthIntroView(flow: flow)
                        .transition(.opacity)
                }
            }
            .navigationDestination(for: AuthFlow.Step.self) { step in
                switch step {
                case .code: AuthCodeView(flow: flow)
                case .name: AuthNameView(flow: flow)
                case .username: AuthUsernameView(flow: flow)
                case .twoFactor(let ticket): AuthTwoFactorView(flow: flow, ticket: ticket)
                case .qr: AuthQRView(flow: flow)
                case .stop(let stop): AuthStopView(flow: flow, stop: stop)
                }
            }
        }
        .tint(Cd.accent)
        .sensoryFeedback(.error, trigger: flow.errorTick)
        .sensoryFeedback(.success, trigger: flow.successTick)
        .sheet(item: Binding(
            get: { flow.captchaURL.map(CaptchaPage.init) },
            set: { if $0 == nil, flow.captchaURL != nil { flow.captchaResult(token: nil, error: nil) } }
        )) { page in
            CaptchaSheet(url: page.url) { token, error in flow.captchaResult(token: token, error: error) }
                .presentationDetents([.medium])
                .interactiveDismissDisabled(false)
        }
        .sheet(isPresented: $showServer) {
            ServerAddressSheet()
                .presentationDetents([.medium, .large])
        }
        .alert(
            flow.emailMode ? "Неверная почта" : "Неверный номер",
            isPresented: Binding(get: { flow.badDestination != nil }, set: { if !$0 { flow.badDestination = nil } })
        ) {
            Button("Исправить", role: .cancel) {}
        } message: {
            Text(flow.badDestination ?? "")
        }
        .onChange(of: flow.toast) { _, text in
            guard let text else { return }
            app.showToast(text, symbol: "paperplane.fill")
            flow.toast = nil
        }
    }
}

/// The Turnstile page as a sheet item.
private struct CaptchaPage: Identifiable {
    let url: URL
    var id: String { url.absoluteString }
}
