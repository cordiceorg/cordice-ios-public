import AVFoundation
import CordiceKit
import SwiftUI
import UIKit

// Account security (Android `ui/settings/Security.kt`): two-step verification with an
// authenticator app and backup codes; the sign-in QR scanner (used only from «Устройства») and confirming it.

// MARK: - Two-step verification

struct MeTwoFactorPage: View {
    private enum Ask: Identifiable {
        case off
        case codes
        var id: Int { self == .off ? 0 : 1 }
    }

    @Environment(AppModel.self) private var app
    @Environment(\.openURL) private var openURL
    @State private var status: Cordice_V1_TwoFactorStatus?
    @State private var loadError: String?
    @State private var setup: Cordice_V1_TotpSetup?
    @State private var codes: [String]?
    @State private var code = ""
    @State private var error: String?
    @State private var busy = false
    @State private var ask: Ask?
    @State private var askCode = ""
    var body: some View {
        List {
            Section {
                VStack(spacing: 8) {
                    Mascot(name: "cool", size: 110)
                    Text("Даже если кто-то узнает код из СМС, без второго шага он не войдёт.")
                        .font(.cdSubhead)
                        .foregroundStyle(Cd.inkMuted)
                        .multilineTextAlignment(.center)
                }
                .frame(maxWidth: .infinity)
            }
            .listRowBackground(Color.clear)

            if let codes {
                backupCodes(codes)
            } else if let setup {
                setupSteps(setup)
            } else if let status {
                statusSection(status)
            } else if let loadError {
                Section {
                    Text(loadError).foregroundStyle(Cd.inkFaint)
                }
                .meRow()
            } else {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
                    .meRow()
            }
        }
        .meListStyle()
        .navigationTitle("Двухэтапная защита")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .alert(
            ask == .off ? "Отключить защиту" : "Новые резервные коды",
            isPresented: Binding(get: { ask != nil }, set: { if !$0 { ask = nil } }),
            presenting: ask
        ) { what in
            TextField("000000", text: $askCode)
                .keyboardType(what == .off ? .asciiCapable : .numberPad)
                .textContentType(.oneTimeCode)
            Button(what == .off ? "Отключить" : "Получить коды", role: what == .off ? .destructive : nil) {
                confirmAsk(what)
            }
            Button("Отмена", role: .cancel) {}
        } message: { what in
            Text(what == .off ? "Введи код из приложения или резервный код" : "Старые коды перестанут работать. Введи код из приложения.")
        }
    }

    @ViewBuilder
    private func statusSection(_ x: Cordice_V1_TwoFactorStatus) -> some View {
        Section {
            HStack(spacing: 12) {
                MeIconTile(symbol: x.enabled ? "checkmark.shield.fill" : "shield.slash.fill", color: x.enabled ? MeTile.green : MeTile.gray)
                VStack(alignment: .leading, spacing: 2) {
                    Text(x.enabled ? "Включена" : "Выключена").foregroundStyle(Cd.ink)
                    Text(x.enabled
                         ? "Приложение-аутентификатор · резервных кодов: \(x.backupCodesLeft)"
                         : "Код из приложения при входе на новом устройстве")
                        .font(.cdFootnote)
                        .foregroundStyle(Cd.inkFaint)
                }
            }
        } footer: {
            if let error { Text(error).foregroundStyle(Cd.danger) }
        }
        .meRow()

        Section {
            if !x.enabled {
                Button { startSetup() } label: {
                    HStack {
                        Text("Включить").foregroundStyle(Cd.accentInk)
                        Spacer()
                        if busy { ProgressView() }
                    }
                }
                .disabled(busy)
            } else {
                Button {
                    askCode = ""
                    ask = .codes
                } label: {
                    MeRowLabel(title: "Новые резервные коды", symbol: "arrow.clockwise", tint: MeTile.blue)
                }
                Button { startSetup() } label: {
                    MeRowLabel(title: "Сменить приложение", symbol: "iphone.gen3", tint: MeTile.violet)
                }
                Button(role: .destructive) {
                    askCode = ""
                    ask = .off
                } label: {
                    Text("Отключить").foregroundStyle(Cd.danger)
                }
            }
        }
        .meRow()

        // Layer 24: no app and no backup codes — a reset after a 7-day wait (Telegram's resetPassword).
        if x.enabled {
            Section {
                if !x.hasResetAtMs {
                    Button { reset() } label: {
                        MeRowLabel(title: "Нет доступа к приложению и кодам", symbol: "clock.arrow.circlepath", tint: MeTile.gray,
                                   subtitle: "Сбросим защиту через 7 дней — неделя, чтобы отменить, если это не ты")
                    }
                } else if Date(ms: x.resetAtMs) <= Date() {
                    Button(role: .destructive) { reset() } label: {
                        Text("Выключить защиту — неделя прошла").foregroundStyle(Cd.danger)
                    }
                } else {
                    Button { declineReset() } label: {
                        MeRowLabel(title: "Отменить сброс", symbol: "xmark.circle", tint: MeTile.blue,
                                   subtitle: "Защиту можно будет выключить \(MeFormat.when(x.resetAtMs))")
                    }
                }
            }
            .meRow()
        }
    }

    private func reset() {
        let client = app.connection.client
        Task {
            do {
                let r = try await client.resetTwoFactor()
                app.showToast(r.state == "done" ? "Защита выключена" : "Сброс запрошен")
                await load()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    private func declineReset() {
        let client = app.connection.client
        Task {
            do {
                try await client.declineTwoFactorReset()
                app.showToast("Сброс отменён")
                await load()
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }

    @ViewBuilder
    private func setupSteps(_ s: Cordice_V1_TotpSetup) -> some View {
        Section("1. Добавь Cordice в приложение") {
            VStack(spacing: 12) {
                QRCodeView(text: s.uri)
                    .frame(width: 200, height: 200)
                Button {
                    meCopy(s.secret, app: app, toast: "Ключ скопирован")
                } label: {
                    Text(Self.grouped(s.secret))
                        .font(.system(.callout, design: .monospaced))
                        .foregroundStyle(Cd.ink)
                        .multilineTextAlignment(.center)
                }
                .buttonStyle(.plain)
                HStack(spacing: 20) {
                    Button("Скопировать ключ") { meCopy(s.secret, app: app, toast: "Ключ скопирован") }
                    if let url = URL(string: s.uri) {
                        Button("Открыть в приложении") { openURL(url) }
                    }
                }
                .buttonStyle(.borderless)
                .font(.cdSubhead.weight(.semibold))
                .foregroundStyle(Cd.accentInk)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 6)
        }
        .meRow()

        Section {
            TextField("000000", text: $code)
                .keyboardType(.numberPad)
                .textContentType(.oneTimeCode)
                .font(.onest(22, .semibold, relativeTo: .title2))
                .multilineTextAlignment(.center)
                .onChange(of: code) { _, v in
                    let digits = String(v.filter(\.isNumber).prefix(6))
                    if digits != v { code = digits }
                    error = nil
                }
        } header: {
            Text("2. Введи код из приложения")
        } footer: {
            if let error { Text(error).foregroundStyle(Cd.danger) }
        }
        .meRow()

        Section {
            Button { enable() } label: {
                HStack {
                    Text("Включить").foregroundStyle(Cd.accentInk)
                    Spacer()
                    if busy { ProgressView() }
                }
            }
            .disabled(code.count != 6 || busy)
            Button("Отмена") {
                setup = nil
                code = ""
                error = nil
            }
            .foregroundStyle(Cd.inkMuted)
        }
        .meRow()
    }

    @ViewBuilder
    private func backupCodes(_ list: [String]) -> some View {
        Section {
            LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                ForEach(list, id: \.self) { c in
                    Text(c)
                        .font(.system(.body, design: .monospaced))
                        .foregroundStyle(Cd.ink)
                        .textSelection(.enabled)
                }
            }
            .padding(.vertical, 6)
        } header: {
            Text("Резервные коды")
        } footer: {
            Text("Сохрани их где-нибудь надёжно: каждый код работает один раз, если телефона с приложением не окажется под рукой. Больше мы их не покажем.")
        }
        .meRow()

        Section {
            Button("Скопировать коды") { meCopy(list.joined(separator: "\n"), app: app, toast: "Коды скопированы") }
                .foregroundStyle(Cd.accentInk)
            ShareLink(item: list.joined(separator: "\n")) {
                Text("Сохранить…").foregroundStyle(Cd.accentInk)
            }
            Button("Готово") {
                codes = nil
                setup = nil
                Task { await load() }
            }
            .fontWeight(.semibold)
            .foregroundStyle(Cd.accentInk)
        }
        .meRow()
    }

    private static func grouped(_ secret: String) -> String {
        var out = ""
        for (i, ch) in secret.enumerated() {
            if i > 0 && i % 4 == 0 { out.append(" ") }
            out.append(ch)
        }
        return out
    }

    private func load() async {
        let client = app.connection.client
        do {
            status = try await client.twoFactor()
            loadError = nil
        } catch {
            loadError = userMessage(for: error)
        }
    }

    private func startSetup() {
        busy = true
        error = nil
        let client = app.connection.client
        Task {
            do {
                setup = try await client.setupTotp()
                code = ""
            } catch {
                self.error = userMessage(for: error)
            }
            busy = false
        }
    }

    private func enable() {
        guard code.count == 6 else { return }
        busy = true
        let client = app.connection.client
        let value = code
        Task {
            do {
                let list = try await client.enableTotp(code: value)
                code = ""
                if list.isEmpty {
                    setup = nil
                    await load()
                    app.showToast("Двухэтапная защита включена")
                } else {
                    codes = list
                }
            } catch {
                self.error = userMessage(for: error)
            }
            busy = false
        }
    }

    private func confirmAsk(_ what: Ask) {
        let value = askCode.trimmingCharacters(in: .whitespaces)
        guard value.count >= 6 else {
            app.showToast("Нужен код из 6 цифр", error: true)
            return
        }
        let client = app.connection.client
        Task {
            do {
                switch what {
                case .off:
                    try await client.disableTwoFactor(code: value)
                    app.showToast("Двухэтапная защита отключена")
                    await load()
                case .codes:
                    codes = try await client.regenerateBackupCodes(code: value)
                }
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
    }
}

// MARK: - Sign-in QR scanner

/// Full-screen camera for a QR: a sign-in code (`cordice://login?token=…` / `…?token=cdq_…`) goes to
/// `app.loginToken`, which shows «Войти на этом компьютере?»; a Cordice link (profile, invite,
/// server) goes to `onLink`, or to `app.handle(url:)` once the cover is gone.
struct MeLoginScannerView: View {
    var prompt = "Наведи на QR-код. Открой Cordice на компьютере или в браузере — там будет код"
    /// A Cordice link was scanned (called after the cover starts closing).
    var onLink: ((URL) -> Void)? = nil
    /// A sign-in code was scanned: close whatever sheet is under the camera.
    var onLogin: (() -> Void)? = nil

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    @State private var access: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var handled = false

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if access == .authorized {
                MeQRCameraView { text in handle(text) }
                    .ignoresSafeArea()
                RoundedRectangle(cornerRadius: 28, style: .continuous)
                    .stroke(.white.opacity(0.9), lineWidth: 3)
                    .frame(width: 250, height: 250)
                    .accessibilityHidden(true)
            } else if access == .denied || access == .restricted {
                VStack(spacing: 14) {
                    Image(systemName: "camera.fill")
                        .font(.system(size: 40))
                        .foregroundStyle(.white.opacity(0.8))
                    Text("Нет доступа к камере")
                        .font(.cdTitle3)
                        .foregroundStyle(.white)
                    Text("Разреши Cordice камеру в настройках, чтобы сканировать QR-коды.")
                        .font(.cdSubhead)
                        .foregroundStyle(.white.opacity(0.7))
                        .multilineTextAlignment(.center)
                    Button("Открыть настройки") {
                        if let url = URL(string: UIApplication.openSettingsURLString) { openURL(url) }
                    }
                    .buttonStyle(.glassProminent)
                    .tint(Cd.accent)
                }
                .padding(32)
            } else {
                ProgressView().tint(.white)
            }
            VStack {
                HStack {
                    Spacer()
                    GlassIconButton(symbol: "xmark", label: "Закрыть", foreground: .white) { dismiss() }
                }
                .padding(.horizontal, 16)
                Spacer()
                Text(prompt)
                    .font(.cdHeadline)
                    .foregroundStyle(.white)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 18)
                    .padding(.vertical, 12)
                    .cdGlassCapsule()
                    .padding(.bottom, 32)
            }
        }
        .task {
            if access == .notDetermined {
                let ok = await AVCaptureDevice.requestAccess(for: .video)
                access = ok ? .authorized : .denied
            }
        }
        .sensoryFeedback(.success, trigger: handled)
    }

    private func handle(_ text: String) {
        guard !handled else { return }
        if E2eeLinkCode.looksLike(text) {
            // A new device of mine asks to be confirmed for encrypted chats.
            handled = true
            dismiss()
            onLogin?()
            Task {
                try? await Task.sleep(nanoseconds: 600_000_000)
                app.e2eeGrantCode = text
            }
        } else if let token = Self.token(from: text) {
            handled = true
            dismiss()
            onLogin?()
            Task {
                // Let the cover go away before the root shows the confirmation sheet.
                try? await Task.sleep(nanoseconds: 600_000_000)
                app.loginToken = token
            }
        } else if let url = Self.cordiceURL(from: text) {
            handled = true
            dismiss()
            if let onLink {
                onLink(url)
                return
            }
            Task {
                try? await Task.sleep(nanoseconds: 600_000_000)
                app.handle(url: url)
            }
        } else {
            app.showToast("Это не QR-код Cordice", error: true)
        }
    }

    /// A Cordice link (`crdc.xyz/alina`, `crdc.xyz/+code`, `cordice.org/@alina`, `cordice://…`, the
    /// personal-address domain), with `https://` added when the QR has no scheme.
    static func cordiceURL(from text: String) -> URL? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard CordiceLinks.path(of: t) != nil else { return nil }
        return URL(string: t.contains("://") ? t : "https://\(t)")
    }

    /// `token` from the login URL, or a bare `cdq_…` token.
    static func token(from text: String) -> String? {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if let comps = URLComponents(string: t),
           let token = comps.queryItems?.first(where: { $0.name == "token" })?.value, !token.isEmpty {
            return token
        }
        return t.hasPrefix("cdq_") ? t : nil
    }
}

/// AVCaptureSession preview that reports the first QR it sees.
private struct MeQRCameraView: UIViewRepresentable {
    var onCode: (String) -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onCode: onCode)
    }

    func makeUIView(context: Context) -> MeCameraPreview {
        let view = MeCameraPreview()
        view.previewLayer.videoGravity = .resizeAspectFill
        context.coordinator.start(on: view)
        return view
    }

    func updateUIView(_ uiView: MeCameraPreview, context: Context) {
        context.coordinator.onCode = onCode
    }

    static func dismantleUIView(_ uiView: MeCameraPreview, coordinator: Coordinator) {
        coordinator.stop()
    }

    final class Coordinator: NSObject, AVCaptureMetadataOutputObjectsDelegate {
        var onCode: (String) -> Void
        private let session = AVCaptureSession()
        private var lastValue: String?

        init(onCode: @escaping (String) -> Void) {
            self.onCode = onCode
        }

        func start(on view: MeCameraPreview) {
            view.previewLayer.session = session
            guard let device = AVCaptureDevice.default(for: .video),
                  let input = try? AVCaptureDeviceInput(device: device),
                  session.canAddInput(input)
            else { return }
            session.beginConfiguration()
            session.addInput(input)
            let output = AVCaptureMetadataOutput()
            if session.canAddOutput(output) {
                session.addOutput(output)
                output.setMetadataObjectsDelegate(self, queue: .main)
                if output.availableMetadataObjectTypes.contains(.qr) {
                    output.metadataObjectTypes = [.qr]
                }
            }
            session.commitConfiguration()
            let s = session
            DispatchQueue.global(qos: .userInitiated).async { s.startRunning() }
        }

        func stop() {
            let s = session
            DispatchQueue.global(qos: .userInitiated).async { s.stopRunning() }
        }

        func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
            guard let object = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
                  let value = object.stringValue, value != lastValue
            else { return }
            lastValue = value
            onCode(value)
        }
    }
}

final class MeCameraPreview: UIView {
    override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }

    var previewLayer: AVCaptureVideoPreviewLayer {
        // swiftlint:disable:next force_cast
        layer as! AVCaptureVideoPreviewLayer
    }
}

// MARK: - Confirm a sign-in

/// «Войти на этом компьютере?»: who asks (device, city, IP), the scam warning, then «Войти».
struct LoginConfirmSheet: View {
    let token: String

    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State private var info: Cordice_V1_LoginTokenInfo?
    @State private var failure: String?
    @State private var busy = false
    @State private var done: String?
    @State private var succeeded = false

    var body: some View {
        VStack(spacing: 0) {
            Image(systemName: "laptopcomputer.and.iphone")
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
            } else if let info {
                Text("Войти на этом компьютере?")
                    .font(.cdTitle2)
                    .foregroundStyle(Cd.ink)
                    .padding(.top, 14)
                Text(place(info))
                    .font(.cdCallout)
                    .foregroundStyle(Cd.inkMuted)
                    .multilineTextAlignment(.center)
                    .padding(.top, 4)
                Text("Подтверждай, только если QR-код на твоём экране. Мошенники присылают такие коды под видом «проверки».")
                    .font(.cdFootnote)
                    .foregroundStyle(Cd.inkMuted)
                    .multilineTextAlignment(.center)
                    .padding(.top, 10)
                Spacer(minLength: 16)
                VStack(spacing: 8) {
                    PrimaryButton(title: "Войти", isLoading: busy) { accept() }
                    SecondaryButton(title: "Отмена") { dismiss() }
                }
            } else {
                ProgressView()
                    .padding(.top, 28)
                Spacer(minLength: 16)
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 20)
        .frame(maxWidth: .infinity)
        .sensoryFeedback(.success, trigger: succeeded)
        .task(id: token) {
            let client = app.connection.client
            do {
                info = try await client.loginTokenInfo(token)
            } catch {
                failure = Self.message(error)
            }
        }
    }

    private func place(_ x: Cordice_V1_LoginTokenInfo) -> String {
        var parts: [String] = []
        if !x.deviceName.isEmpty { parts.append(x.deviceName) }
        if x.hasCity, !x.city.isEmpty { parts.append(x.city) }
        if x.hasIp, !x.ip.isEmpty { parts.append(x.ip) }
        return parts.isEmpty ? "Новое устройство" : parts.joined(separator: " · ")
    }

    private func accept() {
        busy = true
        let client = app.connection.client
        Task {
            do {
                try await client.acceptLoginToken(token)
                done = "Готово — вход подтверждён"
                succeeded = true
            } catch {
                done = Self.message(error)
            }
            busy = false
        }
    }

    private static func message(_ error: Error) -> String {
        let text = userMessage(for: error)
        return text == "Что-то пошло не так" ? "Код устарел — обнови его на том устройстве" : text
    }
}
