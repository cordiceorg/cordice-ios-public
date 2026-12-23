import CordiceKit
import SwiftUI

/// The code from SMS / e-mail / the «Cordice» chat: cells that tell the check by motion (OtpCells: the plate,
/// running letters, «ГОТОВО» / «ОШИБКА»), auto-submit when complete, SMS autofill, resend timer.
struct AuthCodeView: View {
    var flow: AuthFlow
    @FocusState private var focused: Bool

    private var sms: Bool { !flow.sentToEmail }
    private var inApp: Bool { flow.sent?.inApp ?? false }
    private var externalSkipped: Bool { flow.sent?.externalSkipped ?? false }
    /// The letter has no code, only a button to the page that shows it (cordice-docs/auth-and-regions.md §2.1).
    private var linkSent: Bool { !sms && (flow.sent?.linkSent ?? false) }

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            let left = Int(ceil(flow.resendAvailableAt.timeIntervalSince(context.date)))
            AuthPage(alignment: .center) {
                AuthIconTile(symbol: inApp ? "bubble.left.and.text.bubble.right.fill" : (sms ? "message.fill" : "envelope.fill"))
                    .padding(.top, 8)
                Text(inApp ? "Код из Cordice" : (sms ? "Код по SMS" : (linkSent ? "Проверьте почту" : "Код на почту")))
                    .font(.onest(26, .bold, relativeTo: .largeTitle))
                    .foregroundStyle(Cd.ink)
                    .padding(.top, 16)
                    .accessibilityAddTraits(.isHeader)
                sentLine
                    .padding(.top, 8)

                cells
                    .padding(.top, 22)

                status(left: left)
                    .padding(.top, 14)
                    .animation(Cd.Motion.base, value: flow.codeState)

                if flow.busy && flow.codeState == .typing {
                    ProgressView()
                        .tint(Cd.accent)
                        .padding(.top, 14)
                }
                if let error = flow.error {
                    AuthErrorLine(text: error, centered: true)
                }
            } bottom: {
                if left <= 0 || flow.codeState == .wrong || flow.codeBad {
                    PrimaryButton(
                        title: left > 0
                            ? "\(nextLabel) через \(authClock(left))"
                            : nextLabel,
                        isLoading: flow.busy && flow.codeState != .typing,
                        isEnabled: left <= 0
                    ) {
                        flow.resend()
                    }
                }
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .task {
            try? await Task.sleep(nanoseconds: 350_000_000)
            focused = true
        }
    }

    /// The cascade's next channel (layer 24), or the same one again.
    private var nextLabel: String {
        switch flow.sent?.hasNextChannel == true ? flow.sent?.nextChannel : nil {
        case "email": return "Отправить на почту"
        case "sms": return "Отправить SMS"
        default: return sms ? "Отправить SMS ещё раз" : "Отправить письмо ещё раз"
        }
    }

    /// Where the code went, then «+998 … · изменить» on its own line.
    private var sentLine: some View {
        let lead: String
        if inApp && externalSkipped {
            lead = "Отправили в чат «Cordice» на устройстве, где вы уже вошли."
        } else if inApp {
            lead = "Отправили в чат «Cordice» на устройстве, где вы уже вошли, и \(sms ? "в SMS" : "на почту")."
        } else {
            lead = sms
                ? "Отправили SMS на номер"
                : (linkSent
                    ? "Откройте письмо и нажмите «Получить код» — код появится на странице. Введите его здесь. Письмо отправили на"
                    : "Отправили письмо на почту")
        }
        let target = flow.sentTo
        return VStack(spacing: 2) {
            Text(lead)
                .font(.onest(14.5, relativeTo: .callout))
                .foregroundStyle(Cd.inkMuted)
                .multilineTextAlignment(.center)
                .lineSpacing(3)
                .fixedSize(horizontal: false, vertical: true)
            Button {
                flow.path.removeAll()
            } label: {
                Text(authRich([
                    AuthRun(target, weight: .bold, color: Cd.ink),
                    AuthRun(" · "),
                    AuthRun("изменить", weight: .semibold, color: Cd.accentInk),
                ], size: 14.5))
                    .font(.onest(14.5, relativeTo: .callout))
                    .foregroundStyle(Cd.inkMuted)
                    .multilineTextAlignment(.center)
                    .padding(4)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(target)
            .accessibilityHint("Изменить \(sms ? "номер" : "адрес")")
        }
    }

    private var cells: some View {
        return ZStack {
            OtpCells(
                value: flow.code,
                phase: otpPhase,
                length: flow.codeLength,
                bad: flow.codeBad,
                focused: focused,
                cellWidth: flow.codeLength > 6 ? 38 : 46
            ) { ok in
                if !ok { flow.afterWrongCode() }
            }
            // One invisible field drives the cells and takes the SMS / Mail autofill and paste.
            TextField("", text: Binding(get: { flow.code }, set: { flow.typeCode($0) }))
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .focused($focused)
                .foregroundStyle(.clear)
                .tint(.clear)
                .accessibilityLabel("Код из \(flow.codeLength) цифр")
                .accessibilityValue(flow.code.isEmpty ? "пусто" : flow.code.map(String.init).joined(separator: " "))
        }
        .fixedSize()
        .contentShape(Rectangle())
        .onTapGesture { focused = true }
    }

    private var otpPhase: OtpPhase {
        switch flow.codeState {
        case .typing: .typing
        case .checking: .checking
        case .right: .ok
        case .wrong: .bad
        }
    }

    @ViewBuilder
    private func status(left: Int) -> some View {
        if let message = flow.codeMessage, flow.codeState == .right {
            Label(message, systemImage: "checkmark")
                .font(.onest(14, .semibold, relativeTo: .subheadline))
                .foregroundStyle(Cd.success)
                .transition(.opacity)
        } else if let message = flow.codeMessage {
            Text(message)
                .font(.onest(14, .semibold, relativeTo: .subheadline))
                .foregroundStyle(Cd.danger)
                .multilineTextAlignment(.center)
                .transition(.opacity)
        } else if left > 0 {
            Text(authRich([
                AuthRun("Отправить ещё раз через "),
                AuthRun(authClock(left), weight: .bold, color: Cd.ink),
            ], size: 14))
                .font(.onest(14, relativeTo: .subheadline))
                .foregroundStyle(Cd.inkMuted)
                .monospacedDigit()
        }
    }
}
