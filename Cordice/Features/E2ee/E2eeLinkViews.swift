import CordiceKit
import SwiftUI
import UIKit

/*
 * Confirming a new device for encrypted chats (cordice-docs/security/e2ee-chats.md §3.5), the same as the web and
 * Android: a new device of an account that has encrypted chats shows a code; an old device scans it («Устройства» →
 * «Подключить устройство», the QR scanner) and taps «Это я». Whoever lost every other device starts over instead.
 */

/// In place of the composer of an encrypted chat while this device isn't confirmed.
struct E2eeLinkBar: View {
    @State private var open = false

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "lock.fill")
                .font(.system(size: 20, weight: .semibold))
                .foregroundStyle(Cd.inkMuted)
            VStack(alignment: .leading, spacing: 2) {
                Text("Это устройство ещё не подтверждено")
                    .font(.cdHeadline)
                    .foregroundStyle(Cd.ink)
                Text("Зашифрованные чаты откроются здесь, когда другое ваше устройство его подтвердит.")
                    .font(.cdFootnote)
                    .foregroundStyle(Cd.inkMuted)
            }
            Spacer(minLength: 0)
            Button("Подтвердить") { open = true }
                .buttonStyle(.glassProminent)
                .tint(Cd.accent)
        }
        .padding(12)
        .background(Cd.n2, in: RoundedRectangle(cornerRadius: Cd.Radius.lg, style: .continuous))
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .sheet(isPresented: $open) {
            E2eeLinkThisDeviceSheet()
                .presentationDetents([.large])
        }
    }
}

/// The code this device shows, waiting for the old device; or starting over.
struct E2eeLinkThisDeviceSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var code: String?
    @State private var failed = false
    @State private var over = false
    @State private var busy = false
    @State private var startedOver = false

    var body: some View {
        ScrollView {
            VStack(spacing: 0) {
                if over { overView } else { codeView }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 24)
            .frame(maxWidth: .infinity)
        }
        .task {
            guard let e = app.connection.e2ee else { return failed = true }
            do { code = E2eeLinkCode.text(try await e.requestLink()) } catch { failed = true }
            // The old device's answer rings as an update; this catches it if the update was missed.
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                if (try? await e.checkLink()) == true { break }
            }
        }
        .onChange(of: app.e2eeNeedsLink) { _, waiting in
            guard !waiting else { return }
            app.showToast(startedOver ? "Новый ключ шифрования: собеседники увидят, что он изменился"
                : "Устройство подтверждено — зашифрованные чаты открываются и здесь")
            dismiss()
        }
    }

    @ViewBuilder private var codeView: some View {
        Text("Подтвердите это устройство")
            .font(.cdTitle2)
            .foregroundStyle(Cd.ink)
        Text("На другом своём устройстве с Cordice: Настройки → Устройства → «Подключить устройство», отсканируйте код и нажмите «Это я».")
            .font(.cdCallout)
            .foregroundStyle(Cd.inkMuted)
            .multilineTextAlignment(.center)
            .padding(.top, 6)
            .padding(.bottom, 16)
        if let code {
            QRCodeView(text: code)
                .frame(width: 240, height: 240)
                .accessibilityLabel("Код подключения этого устройства")
            Text("Ждём подтверждения…")
                .font(.cdFootnote)
                .foregroundStyle(Cd.inkMuted)
                .padding(.top, 10)
            Button {
                UIPasteboard.general.setItems([[UIPasteboard.typeAutomatic: code]], options: [
                    .expirationDate: Date().addingTimeInterval(60), .localOnly: true,
                ])
                app.showToast("Код скопирован — через минуту он сотрётся из буфера")
            } label: {
                HStack {
                    Text(code)
                        .font(.system(size: 12, design: .monospaced))
                        .foregroundStyle(Cd.ink)
                        .lineLimit(1)
                        .truncationMode(.middle)
                    Spacer(minLength: 8)
                    Text("Скопировать")
                        .font(.cdHeadline)
                        .foregroundStyle(Cd.accentInk)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Cd.n3, in: RoundedRectangle(cornerRadius: Cd.Radius.md, style: .continuous))
            }
            .buttonStyle(.plain)
            .padding(.top, 10)
            Text("Код открывает этому устройству ваши зашифрованные чаты: не отправляйте его через чаты и не показывайте другим. Он действует, пока приложение не перезапущено.")
                .font(.cdFootnote)
                .foregroundStyle(Cd.inkMuted)
                .multilineTextAlignment(.center)
                .padding(.top, 10)
                .padding(.bottom, 16)
        } else if failed {
            Text("Код не получился — закройте и откройте ещё раз")
                .font(.cdCallout)
                .foregroundStyle(Cd.danger)
                .padding(.bottom, 16)
        } else {
            ProgressView().padding(40)
        }
        SecondaryButton(title: "Других устройств нет") { over = true }
    }

    @ViewBuilder private var overView: some View {
        Text("Начать заново?")
            .font(.cdTitle2)
            .foregroundStyle(Cd.ink)
        Text("У этого устройства будет новый ключ шифрования. Делайте так, только если других устройств с Cordice у вас больше нет.\n\n• Собеседники увидят, что ваш код безопасности изменился.\n• Старые зашифрованные сообщения здесь не откроются.\n• Другие ваши устройства, если они всё-таки есть, перестанут получать новые сообщения, пока их не подтвердит это.")
            .font(.cdCallout)
            .foregroundStyle(Cd.inkMuted)
            .padding(.top, 10)
            .padding(.bottom, 16)
        VStack(spacing: 8) {
            PrimaryButton(title: "Начать заново", isLoading: busy) {
                guard let e = app.connection.e2ee else { return }
                busy = true
                startedOver = true
                Task {
                    do {
                        try await e.startOver()
                        app.e2eeNeedsLink = e.needsLink
                    } catch {
                        busy = false
                        startedOver = false
                        app.showToast("Не получилось начать заново — попробуйте ещё раз", error: true)
                    }
                }
            }
            SecondaryButton(title: "Назад") { over = false }
        }
    }
}

/// On an old device, a scanned link code: which device of mine asks, then «Это я» gives it the account key.
struct E2eeLinkGrantSheet: View {
    let code: String

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var asking: (qr: Data, session: Cordice_V1_Session)?
    @State private var failure: String?
    @State private var busy = false
    @State private var done: String?

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "lock.fill")
                .font(.system(size: 28, weight: .semibold))
                .foregroundStyle(Cd.accentInk)
                .frame(width: 64, height: 64)
                .background(Cd.accentSoft, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
                .padding(.top, 28)
            if let done {
                Text(done)
                    .font(.cdTitle3)
                    .foregroundStyle(Cd.ink)
                    .multilineTextAlignment(.center)
                    .padding(.top, 16)
                Spacer(minLength: 16)
                PrimaryButton(title: "Готово") { dismiss() }
            } else if let failure {
                Text(failure)
                    .font(.cdCallout)
                    .foregroundStyle(Cd.danger)
                    .multilineTextAlignment(.center)
                    .padding(.top, 16)
                Spacer(minLength: 16)
                SecondaryButton(title: "Закрыть") { dismiss() }
            } else if let asking {
                Text("Это вы на этом устройстве?")
                    .font(.cdTitle2)
                    .foregroundStyle(Cd.ink)
                    .padding(.top, 14)
                Text(place(asking.session))
                    .font(.cdCallout)
                    .foregroundStyle(Cd.inkMuted)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
                Text("Оно будет читать и отправлять ваши зашифрованные сообщения — с этой минуты, без старых. Подтверждайте, только если это ваше устройство.")
                    .font(.cdFootnote)
                    .foregroundStyle(Cd.inkMuted)
                    .multilineTextAlignment(.center)
                    .padding(.top, 10)
                Spacer(minLength: 16)
                VStack(spacing: 8) {
                    PrimaryButton(title: "Это я", isLoading: busy) { grant(asking.qr, asking.session) }
                    SecondaryButton(title: "Это не я") { dismiss() }
                }
            } else {
                ProgressView().padding(.top, 28)
                Spacer(minLength: 16)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity)
        .task(id: code) { await check() }
    }

    private func place(_ s: Cordice_V1_Session) -> String {
        let name = s.deviceName.isEmpty ? "Устройство без названия" : s.deviceName
        let when = "вход " + Date(timeIntervalSince1970: TimeInterval(s.createdAtMs) / 1000).formatted(date: .abbreviated, time: .shortened)
        return [name, s.hasIpCity ? s.ipCity : nil, when].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private func check() async {
        guard let qr = E2eeLinkCode.parse(code) else { return failure = "Код не целиком — отсканируйте его ещё раз" }
        guard let e = app.connection.e2ee else { return failure = E2eeText.encryptionStarting }
        guard !e.needsLink else { return failure = "Это устройство само ещё не подтверждено: подтвердите сначала его" }
        let (user, device) = E2eeLinkCode.device(qr)
        guard user == e.userID else { return failure = "Это код устройства другого аккаунта" }
        guard device != e.deviceID else { return failure = "Это код этого же устройства" }
        do {
            guard let s = try await app.connection.client.sessions().first(where: { $0.deviceID == device }) else {
                return failure = "Такого устройства нет среди ваших сеансов — войдите на нём и откройте код ещё раз"
            }
            asking = (qr, s)
        } catch {
            failure = userMessage(for: error)
        }
    }

    private func grant(_ qr: Data, _ s: Cordice_V1_Session) {
        guard let e = app.connection.e2ee else { return }
        busy = true
        Task {
            do {
                try await e.grantLink(qr)
                done = "Готово — «\(s.deviceName.isEmpty ? "Устройство без названия" : s.deviceName)» подтверждено для зашифрованных чатов"
            } catch {
                done = "Код не подошёл — откройте его на новом устройстве ещё раз"
            }
            busy = false
        }
    }
}
