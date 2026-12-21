import AuthenticationServices
import CordiceKit
import SwiftUI
import UIKit
import WebKit

// A bot's Mini App in a WKWebView (cordice-docs/bots.md §5). The bridge is the protocol of Telegram's
// telegram-web-app.js: the app calls `window.TelegramWebviewProxy.postEvent(eventType, eventData)`
// (here a user script hands it to the WKScriptMessageHandler of the same name), we answer with
// `window.Telegram.WebView.receiveEvent(eventType, eventData)`. Same events as Android
// `ui/bots/MiniApp.kt` and cordice-web/src/features/bots/MiniApp.tsx.

/// What the app's main / secondary button looks like (web_app_setup_main_button).
struct MiniAppButton: Equatable {
    var visible = false
    var active = true
    var text = ""
    var color: Color?
    var textColor: Color?
    var progress = false

    init() {}

    init(_ d: [String: Any]) {
        text = String(((d["text"] as? String) ?? "").trimmingCharacters(in: .whitespaces).prefix(64))
        visible = (d["is_visible"] as? Bool) == true && !text.isEmpty
        active = (d["is_active"] as? Bool) != false
        color = MiniAppBridge.color(d["color"])
        textColor = MiniAppBridge.color(d["text_color"])
        progress = (d["is_progress_visible"] as? Bool) == true
    }
}

struct MiniAppPopup: Identifiable {
    struct Button: Hashable {
        var id: String
        var type: String
        var text: String
    }

    let id = UUID()
    var title: String?
    var message: String
    var buttons: [Button]
}

/// Pure helpers of the bridge (mirror web bridge.ts).
enum MiniAppBridge {
    /// `#abc` / `#aabbcc` → a colour (nil for anything else).
    static func color(_ v: Any?) -> Color? {
        guard var s = (v as? String)?.trimmingCharacters(in: .whitespaces).lowercased(), s.hasPrefix("#") else { return nil }
        s.removeFirst()
        if s.count == 3 { s = s.map { "\($0)\($0)" }.joined() }
        guard s.count == 6, let n = UInt32(s, radix: 16) else { return nil }
        return Color(hex: n)
    }

    static func hex(_ c: Color, _ traits: UITraitCollection) -> String {
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(c).resolvedColor(with: traits).getRed(&r, green: &g, blue: &b, alpha: &a)
        return String(format: "#%02x%02x%02x", Int(round(r * 255)), Int(round(g * 255)), Int(round(b * 255)))
    }

    /// Telegram's theme parameters from the app's theme (the same keys as Android and web).
    static func themeParams(_ traits: UITraitCollection) -> [String: String] {
        let h = { (c: Color) in hex(c, traits) }
        return [
            "bg_color": h(Cd.n2), "secondary_bg_color": h(Cd.n1), "section_bg_color": h(Cd.n2),
            "header_bg_color": h(Cd.n2), "bottom_bar_bg_color": h(Cd.n2), "text_color": h(Cd.ink),
            "hint_color": h(Cd.inkFaint), "subtitle_text_color": h(Cd.inkFaint), "section_header_text_color": h(Cd.inkFaint),
            "link_color": h(Cd.accentInk), "accent_text_color": h(Cd.accentInk), "button_color": h(Cd.accent),
            "button_text_color": "#ffffff", "destructive_text_color": h(Cd.danger), "section_separator_color": h(Cd.n4),
        ]
    }

    static func json(_ v: Any) -> String {
        guard JSONSerialization.isValidJSONObject(v), let d = try? JSONSerialization.data(withJSONObject: v) else { return "{}" }
        return String(decoding: d, as: UTF8.self)
    }

    /// The address to load: the server's (with tgWebAppData) plus platform and theme, right after the server's parameters.
    static func launchURL(_ viewURL: String, theme: [String: String], platform: String = "ios") -> URL? {
        let enc = { (s: String) in s.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? s }
        let extra = "tgWebAppPlatform=\(enc(platform))&tgWebAppThemeParams=\(enc(json(theme)))"
        guard let hash = viewURL.firstIndex(of: "#") else { return URL(string: "\(viewURL)#\(extra)") }
        var parts = viewURL[viewURL.index(after: hash)...].split(separator: "&", omittingEmptySubsequences: false).map(String.init)
        guard let at = parts.firstIndex(where: { $0.range(of: "^tgWebApp[A-Za-z]+=", options: .regularExpression) == nil }) else {
            return URL(string: "\(viewURL)&\(extra)")
        }
        parts.insert(extra, at: at)
        return URL(string: String(viewURL[..<hash]) + "#" + parts.joined(separator: "&"))
    }

    /// Only web links may be opened for an app.
    static func safeLink(_ v: Any?) -> URL? {
        guard let s = v as? String, let u = URL(string: s), u.scheme == "https" || u.scheme == "http" else { return nil }
        return u
    }

    /// `web_app_open_auth_session` (Cordice, cordice-docs/bots.md §6) → the page and its callback scheme, when
    /// the page is https on the app's own origin (never a third site dressed up as the app) and the
    /// scheme is sane. Mirrors `authSessionOf` in web bridge.ts and Android MiniApp.kt.
    static func authSession(_ d: [String: Any], appURL: URL?) -> (url: URL, scheme: String)? {
        guard let s = d["url"] as? String, let u = URL(string: s), let app = appURL else { return nil }
        let local = u.host == "localhost" || u.host == "127.0.0.1"
        guard u.scheme == "https" || (local && u.scheme == "http") else { return nil }
        guard u.scheme == app.scheme, u.host == app.host, u.port == app.port else { return nil }
        guard let scheme = (d["callback_scheme"] as? String)?.lowercased(),
              scheme.range(of: "^[a-z][a-z0-9+.-]{1,31}$", options: .regularExpression) != nil,
              !["http", "https", "javascript", "data", "file", "cordice"].contains(scheme) else { return nil }
        return (u, scheme)
    }

    /// web_app_open_popup → a dialog (≤ 3 buttons, like Telegram), or nil if malformed.
    static func popup(_ d: [String: Any]) -> MiniAppPopup? {
        let message = String(((d["message"] as? String) ?? "").prefix(256))
        guard !message.isEmpty else { return nil }
        let raw = (d["buttons"] as? [[String: Any]]).flatMap { $0.isEmpty ? nil : $0 } ?? [["type": "close"]]
        let label = ["ok": "ОК", "close": "Закрыть", "cancel": "Отмена"]
        let buttons: [MiniAppPopup.Button] = raw.prefix(3).compactMap { x in
            let t = x["type"] as? String
            let type = ["default", "ok", "close", "cancel", "destructive"].contains(t ?? "") ? t! : "default"
            let given = ((x["text"] as? String) ?? "").trimmingCharacters(in: .whitespaces)
            let text = given.isEmpty ? (label[type] ?? "") : String(given.prefix(64))
            return text.isEmpty ? nil : MiniAppPopup.Button(id: x["id"] as? String ?? "", type: type, text: text)
        }
        guard !buttons.isEmpty else { return nil }
        let title = (d["title"] as? String).map { String($0.prefix(64)) }
        return MiniAppPopup(title: title?.isEmpty == false ? title : nil, message: message, buttons: buttons)
    }
}

/// The page side of the bridge: defines `window.TelegramWebviewProxy` before the app's scripts run.
private let proxyScript = """
window.TelegramWebviewProxy = {
  postEvent: function (eventType, eventData) {
    window.webkit.messageHandlers.TelegramWebviewProxy.postMessage({ eventType: String(eventType), eventData: eventData === undefined ? null : eventData });
  }
};
"""

/// The Mini App open now, as a sheet (medium height; «expand» makes it full).
struct MiniAppSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.openURL) private var openURL
    let spec: MiniAppRequest

    @State private var model = MiniAppModel()
    @State private var detent: PresentationDetent = .fraction(0.78)

    private var popupShown: Binding<Bool> {
        Binding<Bool>(
            get: { model.popup != nil },
            set: { shown in if !shown { model.answerPopup(nil) } }
        )
    }

    var body: some View {
        dialogs
    }

    private var behaviour: some View {
        content
            .background(Cd.n2)
            .presentationDetents([.fraction(0.78), .large], selection: $detent)
            .presentationDragIndicator(.visible)
            .interactiveDismissDisabled(model.confirmClose)
            .task { await model.load(spec, app: app, traits: UITraitCollection.current) }
            .onChange(of: model.expanded) { _, now in if now { detent = .large } }
            .onChange(of: detent) { _, now in model.expanded = now == .large }
            .onChange(of: model.closeRequested) { _, now in if now { dismiss() } }
            .onChange(of: model.openLink) { _, link in
                if let link { openURL(link); model.openLink = nil }
            }
            .sensoryFeedback(.impact(weight: .light), trigger: model.haptic)
    }

    private var dialogs: some View {
        behaviour
            .alert(
                model.popup?.title ?? spec.title,
                isPresented: popupShown,
                presenting: model.popup
            ) { p in
                ForEach(p.buttons, id: \.self) { b in
                    Button(b.text, role: popupRole(b.type)) {
                        model.answerPopup(b.id)
                    }
                }
            } message: { p in
                Text(p.message)
            }
            .confirmationDialog(
                "Разрешить «\(spec.title)» прочитать буфер обмена?",
                isPresented: Binding(get: { model.clipboardRequest != nil }, set: { if !$0 { model.answerClipboard(allow: false) } }),
                titleVisibility: .visible
            ) {
                Button("Разрешить") { model.answerClipboard(allow: true) }
                Button("Не разрешать", role: .cancel) { model.answerClipboard(allow: false) }
            } message: {
                Text("Мини-приложение получит текст, который вы скопировали.")
            }
            .confirmationDialog("Закрыть мини-приложение?", isPresented: $model.asking, titleVisibility: .visible) {
                Button("Закрыть", role: .destructive) { dismiss() }
                Button("Остаться", role: .cancel) {}
            } message: {
                Text("Несохранённые изменения могут пропасть.")
            }
    }

    private var content: some View {
        VStack(spacing: 0) {
            header
            ZStack {
                if let error = model.error {
                    ContentUnavailableView {
                        Label("Не открылось", systemImage: "exclamationmark.triangle")
                    } description: {
                        Text(error)
                    }
                } else if let url = model.url {
                    MiniAppWebView(url: url, reloads: model.reloads, model: model)
                        .opacity(model.ready ? 1 : 0)
                        // The page's size changed (expand, rotation): tell the app.
                        .onGeometryChange(for: CGSize.self) { $0.size } action: { _ in
                            if model.ready { model.viewport() }
                        }
                }
                if model.error == nil && !model.ready {
                    ProgressView().tint(Cd.accent)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Cd.n2)
            if model.main.visible || model.second.visible {
                HStack(spacing: 8) {
                    if model.second.visible { appButton(model.second, primary: false) { model.post("secondary_button_pressed") } }
                    if model.main.visible { appButton(model.main, primary: true) { model.post("main_button_pressed") } }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 10)
                .background(Cd.n2)
            }
        }
    }

    private var header: some View {
        HStack(spacing: 10) {
            Button {
                if model.back { model.post("back_button_pressed") } else { close() }
            } label: {
                Image(systemName: model.back ? "chevron.left" : "xmark")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Cd.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(model.back ? "Назад" : "Закрыть")
            if let u = app.users.user(spec.botID) {
                Avatar(user: u, size: 30)
            }
            let official = app.bots.profiles[spec.botID]?.official == true
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 4) {
                    emojiText(spec.title, font: .onest(15.5, .semibold, relativeTo: .headline), size: 15.5)
                        .foregroundStyle(Cd.ink)
                        .lineLimit(1)
                    // The «официальный» mark (set by Cordice staff): a partner service.
                    if official {
                        Image(systemName: "checkmark.seal.fill")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(Cd.accent)
                            .accessibilityLabel("Официальный бот")
                    }
                }
                Text(official ? "сервис партнёра" : "мини-приложение")
                    .font(.cdCaption)
                    .foregroundStyle(Cd.inkFaint)
            }
            Spacer(minLength: 0)
            Menu {
                if model.settings {
                    Button { model.post("settings_button_pressed") } label: { Label("Настройки", systemImage: "gearshape") }
                }
                Button { model.reload() } label: { Label("Перезагрузить", systemImage: "arrow.clockwise") }
                Button(role: .destructive) { dismiss() } label: { Label("Закрыть", systemImage: "xmark") }
            } label: {
                Image(systemName: "ellipsis")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundStyle(Cd.ink)
                    .frame(width: 44, height: 44)
                    .contentShape(Circle())
            }
            .accessibilityLabel("Ещё")
        }
        .padding(.horizontal, 8)
        .padding(.top, 12)
        .padding(.bottom, 4)
        .background(model.header ?? Cd.n2)
    }

    private func appButton(_ b: MiniAppButton, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            ZStack {
                if b.progress {
                    ProgressView().tint(b.textColor ?? (primary ? .white : Cd.ink))
                } else {
                    emojiText(b.text, font: .onest(15.5, .semibold, relativeTo: .headline), size: 15.5)
                        .lineLimit(1)
                }
            }
            .foregroundStyle(b.textColor ?? (primary ? .white : Cd.ink))
            .frame(maxWidth: .infinity, minHeight: 48)
            .background(b.color ?? (primary ? Cd.accent : Cd.n4), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        }
        .buttonStyle(.plain)
        .disabled(!b.active || b.progress)
        .opacity(b.active ? 1 : 0.5)
    }

    private func close() {
        if model.confirmClose { model.asking = true } else { dismiss() }
    }
}

/// The state of one open Mini App and the events from the page.
@MainActor
@Observable
final class MiniAppModel {
    var url: URL?
    var error: String?
    var ready = false
    var expanded = false
    var reloads = 0
    var main = MiniAppButton()
    var second = MiniAppButton()
    var back = false
    var settings = false
    var confirmClose = false
    var asking = false
    /// A pending «read the clipboard» request (its `req_id`), waiting for the person's answer.
    var clipboardRequest: Any??
    var popup: MiniAppPopup?
    var header: Color?
    var closeRequested = false
    var openLink: URL?
    var haptic = 0

    @ObservationIgnored weak var web: WKWebView?
    @ObservationIgnored private var spec: MiniAppRequest?
    @ObservationIgnored private var launch: WebViewLaunch?
    @ObservationIgnored private var theme: [String: String] = [:]
    @ObservationIgnored private weak var app: AppModel?
    /// The open auth session (one at a time), kept alive until it finishes.
    @ObservationIgnored private var authSession: MiniAppAuthSession?

    func load(_ spec: MiniAppRequest, app: AppModel, traits: UITraitCollection) async {
        self.spec = spec
        self.app = app
        theme = MiniAppBridge.themeParams(traits)
        do {
            let l = try await app.bots.webView(spec)
            launch = l
            url = MiniAppBridge.launchURL(l.url, theme: theme)
            if url == nil { error = "Неверный адрес приложения" }
        } catch {
            self.error = userMessage(for: error)
        }
    }

    func reload() {
        ready = false
        main = MiniAppButton()
        second = MiniAppButton()
        reloads += 1
    }

    func answerClipboard(allow: Bool) {
        guard let pending = clipboardRequest else { return }
        clipboardRequest = nil
        var out: [String: Any] = ["req_id": pending ?? NSNull()]
        if allow, let text = UIPasteboard.general.string { out["data"] = text }
        post("clipboard_text_received", out)
    }

    func post(_ type: String, _ data: [String: Any] = [:]) {
        let js = "window.Telegram&&window.Telegram.WebView&&window.Telegram.WebView.receiveEvent(\(MiniAppBridge.json([type]).dropFirst().dropLast()),\(MiniAppBridge.json(data)))"
        web?.evaluateJavaScript(js, completionHandler: nil)
    }

    func viewport() {
        guard let web else { return }
        post("viewport_changed", ["height": Int(web.bounds.height), "width": Int(web.bounds.width), "is_expanded": expanded, "is_state_stable": true])
    }

    func answerPopup(_ id: String?) {
        guard popup != nil else { return }
        popup = nil
        post("popup_closed", (id ?? "").isEmpty ? [:] : ["button_id": id!])
    }

    func handle(_ type: String, _ d: [String: Any]) {
        switch type {
        case "web_app_ready":
            ready = true
        case "web_app_expand":
            expanded = true
        case "web_app_close":
            closeRequested = true
        case "web_app_request_theme":
            post("theme_changed", ["theme_params": theme])
        case "web_app_request_viewport":
            viewport()
        case "web_app_setup_main_button":
            main = MiniAppButton(d)
        case "web_app_setup_secondary_button":
            second = MiniAppButton(d)
        case "web_app_setup_back_button":
            back = (d["is_visible"] as? Bool) == true
        case "web_app_setup_settings_button":
            settings = (d["is_visible"] as? Bool) == true
        case "web_app_setup_closing_behavior":
            confirmClose = (d["need_confirmation"] as? Bool) == true
        case "web_app_set_header_color":
            if let c = MiniAppBridge.color(d["color"]) {
                header = c
            } else if d["color_key"] as? String == "secondary_bg_color" {
                header = Cd.n1
            } else if d["color_key"] as? String == "bg_color" {
                header = Cd.n2
            }
        case "web_app_open_popup":
            if let p = MiniAppBridge.popup(d) { popup = p }
        case "web_app_open_link":
            if let u = MiniAppBridge.safeLink(d["url"]) { openLink = u }
        case "web_app_open_tg_link":
            // `t.me` paths map onto Cordice short links (crdc.xyz/<bot>?startapp=…).
            if let path = d["path_full"] as? String, path.hasPrefix("/"), let u = URL(string: "https://crdc.xyz\(path)") { openLink = u }
        case "web_app_data_send":
            sendData(d["data"] as? String ?? "")
        case "web_app_read_text_from_clipboard":
            // The page gets the clipboard only after the person allows it (App Store 5.1.2).
            clipboardRequest = .some(d["req_id"] ?? NSNull())
        case "web_app_trigger_haptic_feedback":
            haptic += 1
        case "web_app_request_phone":
            post("phone_requested", ["status": "cancelled"])
        case "web_app_request_write_access":
            // In a chat with the bot it may already write to the person.
            post("write_access_requested", ["status": spec?.conversationID != nil ? "allowed" : "cancelled"])
        case "web_app_open_auth_session":
            openAuthSession(d)
        case "web_app_invoke_custom_method":
            post("custom_method_invoked", ["req_id": d["req_id"] ?? NSNull(), "error": "UNSUPPORTED"])
        default:
            // Not supported here (fullscreen, biometry, inline queries…): ignored, like an old client.
            break
        }
    }

    /// openAuthSession: WKWebView can't create or use a passkey of someone else's domain without
    /// the app's associated-domains entitlement, so the app's own page opens in an
    /// ASWebAuthenticationSession (Safari's context: iCloud Keychain passkeys of the app's domain).
    /// The page finishes on `<callback_scheme>://…`; that address goes back to the app as
    /// `auth_session_closed { req_id, status: ok, url }`.
    private func openAuthSession(_ d: [String: Any]) {
        guard let req = d["req_id"] as? String, !req.isEmpty, req.count <= 64 else { return }
        guard let a = MiniAppBridge.authSession(d, appURL: web?.url) else {
            post("auth_session_closed", ["req_id": req, "status": "failed", "error": "URL_INVALID"])
            return
        }
        guard authSession == nil else {
            post("auth_session_closed", ["req_id": req, "status": "failed", "error": "BUSY"])
            return
        }
        let session = MiniAppAuthSession()
        authSession = session
        let started = session.start(url: a.url, scheme: a.scheme) { [weak self] result in
            Task { @MainActor in
                guard let self else { return }
                self.authSession = nil
                switch result {
                case .success(let url):
                    self.post("auth_session_closed", ["req_id": req, "status": "ok", "url": url.absoluteString])
                case .failure(let error):
                    let cancelled = (error as? ASWebAuthenticationSessionError)?.code == .canceledLogin
                    self.post("auth_session_closed", cancelled
                        ? ["req_id": req, "status": "cancelled"]
                        : ["req_id": req, "status": "failed", "error": "AUTH_SESSION"])
                }
            }
        }
        if !started {
            authSession = nil
            post("auth_session_closed", ["req_id": req, "status": "failed", "error": "UNSUPPORTED"])
        }
    }

    private func sendData(_ payload: String) {
        guard let spec, let app, launch?.canSendData == true, let conv = spec.conversationID, let button = spec.buttonText, !payload.isEmpty else { return }
        let bots = app.bots
        Task {
            do {
                try await bots.sendWebViewData(botID: spec.botID, conversationID: conv, buttonText: button, data: payload)
                app.showToast("Данные отправлены боту")
            } catch {
                app.showToast(userMessage(for: error), error: true)
            }
        }
        closeRequested = true
    }
}

/// The WKWebView with the bridge.
struct MiniAppWebView: UIViewRepresentable {
    let url: URL
    let reloads: Int
    let model: MiniAppModel

    func makeCoordinator() -> Coordinator { Coordinator(model: model) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        let content = WKUserContentController()
        content.addUserScript(WKUserScript(source: proxyScript, injectionTime: .atDocumentStart, forMainFrameOnly: true))
        content.add(context.coordinator, name: "TelegramWebviewProxy")
        config.userContentController = content
        config.allowsInlineMediaPlayback = true
        let web = WKWebView(frame: .zero, configuration: config)
        web.isOpaque = false
        web.backgroundColor = UIColor(Cd.n2)
        web.scrollView.backgroundColor = UIColor(Cd.n2)
        web.navigationDelegate = context.coordinator
        web.scrollView.contentInsetAdjustmentBehavior = .never
        model.web = web
        context.coordinator.loaded = reloads
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_ web: WKWebView, context: Context) {
        if context.coordinator.loaded != reloads {
            context.coordinator.loaded = reloads
            web.load(URLRequest(url: url))
        }
    }

    static func dismantleUIView(_ web: WKWebView, coordinator: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "TelegramWebviewProxy")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let model: MiniAppModel
        var loaded = 0

        init(model: MiniAppModel) { self.model = model }

        func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any], let type = body["eventType"] as? String else { return }
            // telegram-web-app.js passes eventData as a JSON string.
            var data: [String: Any] = [:]
            if let s = body["eventData"] as? String, let d = s.data(using: .utf8), let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                data = o
            } else if let o = body["eventData"] as? [String: Any] {
                data = o
            }
            let model = model
            Task { @MainActor in
                model.handle(type, data)
                if type == "web_app_ready" { model.viewport() }
            }
        }

        func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
            // Apps that never call ready() still show up.
            let model = model
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_500_000_000)
                model.ready = true
                model.viewport()
            }
        }

        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let scheme = action.request.url?.scheme ?? ""
            if scheme == "http" || scheme == "https" || scheme == "about" || scheme == "blob" || scheme == "data" {
                decisionHandler(.allow)
            } else {
                if let u = action.request.url { UIApplication.shared.open(u) }
                decisionHandler(.cancel)
            }
        }
    }
}

private func popupRole(_ type: String) -> ButtonRole? {
    if type == "destructive" { return .destructive }
    if type == "cancel" || type == "close" { return .cancel }
    return nil
}


/// One ASWebAuthenticationSession for a Mini App's openAuthSession, presented over the key window.
final class MiniAppAuthSession: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    /// Starts the session; false if the system refused to start it.
    func start(url: URL, scheme: String, completion: @escaping (Result<URL, Error>) -> Void) -> Bool {
        let s = ASWebAuthenticationSession(url: url, callbackURLScheme: scheme) { callback, error in
            if let callback {
                completion(.success(callback))
            } else {
                completion(.failure(error ?? ASWebAuthenticationSessionError(.canceledLogin)))
            }
        }
        s.presentationContextProvider = self
        // Not ephemeral: the person's Safari context (signed-in state, iCloud Keychain) is the point.
        s.prefersEphemeralWebBrowserSession = false
        session = s
        return s.start()
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
        return scenes.flatMap(\.windows).first(where: \.isKeyWindow) ?? scenes.first?.windows.first ?? ASPresentationAnchor()
    }
}
