import CordiceKit
import SwiftUI
import UIKit

// «Сообщить о проблеме» (cordice-docs/crowd-testing.md): Помощь → «Сообщить о проблеме» or a shake. The
// screen is captured before the form opens (the person can remove it); the form sends the text,
// the screenshot, «можно связаться», version, iOS, device, server and the last 200 masked log lines
// to `POST /api/v1/problem-reports` — a ticket in the helpdesk's «Баги».

struct ProblemDraft: Identifiable {
    let id = UUID()
    var screenshot: UIImage?
}

@MainActor @Observable
final class ProblemReportCenter {
    static let shared = ProblemReportCenter()
    var draft: ProblemDraft?

    /// Captures the key window as it is now, then opens the form.
    func open() {
        guard draft == nil else { return }
        draft = ProblemDraft(screenshot: Self.captureKeyWindow())
    }

    private static func captureKeyWindow() -> UIImage? {
        let window = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }
        guard let window, window.bounds.width > 0 else { return nil }
        return UIGraphicsImageRenderer(bounds: window.bounds).image { _ in
            window.drawHierarchy(in: window.bounds, afterScreenUpdates: false)
        }
    }

    /// The request body (the person's words + what the app knows about itself).
    nonisolated static func body(text: String, screenshot: UIImage?, contactOK: Bool, server: String, log: String) -> [String: Any] {
        var b: [String: Any] = [
            "text": text,
            "contact_ok": contactOK,
            "platform": "ios",
            "app_version": CrashReporter.appVersion,
            "build": CrashReporter.build,
            "os": CrashReporter.os,
            "device": CrashReporter.model,
            "server": server,
            "log": log,
        ]
        if let jpeg = screenshot.flatMap(Self.jpeg) { b["screenshot"] = jpeg.base64EncodedString() }
        return b
    }

    /// JPEG, longest side at most 1600 px.
    nonisolated private static func jpeg(_ image: UIImage) -> Data? {
        let longest = max(image.size.width * image.scale, image.size.height * image.scale)
        let scale = min(1, 1600 / max(longest, 1))
        let size = CGSize(width: image.size.width * image.scale * scale, height: image.size.height * image.scale * scale)
        let format = UIGraphicsImageRendererFormat()
        format.scale = 1
        let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in image.draw(in: CGRect(origin: .zero, size: size)) }
        return resized.jpegData(compressionQuality: 0.82)
    }
}

extension Notification.Name {
    /// The device was shaken (UIWindow below): «Сообщить о проблеме» if that is on.
    static let cordiceShake = Notification.Name("cordice.shake")
}

extension UIWindow {
    override open func motionEnded(_ motion: UIEvent.EventSubtype, with event: UIEvent?) {
        if motion == .motionShake { NotificationCenter.default.post(name: .cordiceShake, object: nil) }
        super.motionEnded(motion, with: event)
    }
}

/// The form, as a sheet over whatever is on screen.
struct ProblemReportView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @State var draft: ProblemDraft
    @State private var text = ""
    @State private var contact = true
    @State private var sending = false
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Например: после звонка пропал звук", text: $text, axis: .vertical)
                        .lineLimit(4...10)
                        .font(.cdBody)
                } header: {
                    Text("Что случилось")
                } footer: {
                    Text("Что делали, что ждали, что увидели — как можно подробнее.")
                }
                Section("Снимок экрана") {
                    if let shot = draft.screenshot {
                        Image(uiImage: shot)
                            .resizable()
                            .scaledToFit()
                            .frame(maxHeight: 260)
                            .frame(maxWidth: .infinity)
                            .clipShape(RoundedRectangle(cornerRadius: 12))
                        Button("Убрать снимок", systemImage: "xmark", role: .destructive) { draft.screenshot = nil }
                    } else {
                        Text("Без снимка. Чтобы приложить экран, закройте это окно, откройте нужный экран и встряхните телефон.")
                            .font(.cdSubhead)
                            .foregroundStyle(Cd.inkFaint)
                    }
                }
                Section {
                    Toggle("Можно связаться со мной", isOn: $contact)
                } footer: {
                    Text("Вместе с сообщением уйдут версия приложения, iOS, модель телефона, адрес сервера и последние строки журнала приложения — без переписки; почта, номера, коды и токены в журнале скрыты.")
                }
                if let error {
                    Section { Text(error).foregroundStyle(Cd.danger) }
                }
            }
            .navigationTitle("Сообщить о проблеме")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }.disabled(sending)
                }
                ToolbarItem(placement: .confirmationAction) {
                    if sending {
                        ProgressView()
                    } else {
                        Button("Отправить") { Task { await send() } }
                            .disabled(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                }
            }
        }
        .interactiveDismissDisabled(sending)
    }

    private func send() async {
        sending = true
        error = nil
        defer { sending = false }
        let client = app.connection.client
        let token: String
        do {
            token = try await client.freshAccessToken()
        } catch {
            self.error = "Войдите в аккаунт, чтобы отправить сообщение"
            return
        }
        let words = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let shot = draft.screenshot
        let server = AppSettings.serverURLString
        let contactOK = contact
        do {
            // The log and the JPEG are built off the main thread.
            let body = await Task.detached(priority: .userInitiated) {
                ProblemReportCenter.body(text: words, screenshot: shot, contactOK: contactOK, server: server, log: AppLog.tail())
            }.value
            let number = try await RestClient(rpcURL: client.url).problemReport(body, accessToken: token)
            dismiss()
            app.showToast(number > 0 ? "Спасибо! Обращение №\(number) отправлено" : "Спасибо! Сообщение отправлено")
        } catch {
            self.error = userMessage(for: error)
        }
    }
}
