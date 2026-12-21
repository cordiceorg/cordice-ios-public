import SwiftUI
import WebKit

// Cloudflare Turnstile before a login code is sent. Turnstile has no native SDK: Cloudflare's
// documented way for apps is a WebView that loads a real HTTPS page from our own domain
// (developers.cloudflare.com/turnstile/get-started/mobile-implementation/). The server serves
// that page at /api/v1/auth/captcha; it posts `{token}` or `{error}` to the
// `cordiceCaptcha` message handler. The WKWebView follows Cloudflare's requirements:
// JavaScript on, the default (persistent) website data store, the user agent left as it is.

enum Captcha {
    /// The server's Turnstile page next to its RPC endpoint:
    /// `wss://gw.cordice.org/rpc` → `https://gw.cordice.org/api/v1/auth/captcha`.
    static func url(rpc: URL, dark: Bool) -> URL? {
        guard var c = URLComponents(url: rpc, resolvingAgainstBaseURL: false) else { return nil }
        switch c.scheme {
        case "wss", "https": c.scheme = "https"
        case "ws", "http": c.scheme = "http" // a local development server
        default: return nil
        }
        c.path = "/api/v1/auth/captcha"
        c.queryItems = [URLQueryItem(name: "theme", value: dark ? "dark" : "light")]
        c.fragment = nil
        return c.url
    }
}

struct CaptchaSheet: View {
    let url: URL
    /// A token, or `nil` with an error code; `nil, nil` = closed by the user.
    let onResult: (String?, String?) -> Void

    var body: some View {
        NavigationStack {
            VStack(spacing: 12) {
                CaptchaWebView(url: url, onResult: onResult)
                    .frame(height: 300)
                Text("Проверку проводит Cloudflare: это защищает от массовых регистраций и рассылки SMS ботами.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal)
                Spacer(minLength: 0)
            }
            .navigationTitle("Проверка")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { onResult(nil, nil) }
                }
            }
        }
    }
}

private struct CaptchaWebView: UIViewRepresentable {
    let url: URL
    let onResult: (String?, String?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(host: url.host, onResult: onResult) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .default() // cookies and storage persist, as Turnstile needs
        config.defaultWebpagePreferences.allowsContentJavaScript = true
        config.userContentController.add(WeakHandler(context.coordinator), name: "cordiceCaptcha")
        let web = WKWebView(frame: .zero, configuration: config)
        web.navigationDelegate = context.coordinator
        web.isOpaque = false
        web.backgroundColor = .clear
        web.load(URLRequest(url: url))
        return web
    }

    func updateUIView(_: WKWebView, context _: Context) {}

    static func dismantleUIView(_ web: WKWebView, coordinator _: Coordinator) {
        web.configuration.userContentController.removeScriptMessageHandler(forName: "cordiceCaptcha")
    }

    final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate {
        let host: String?
        let onResult: (String?, String?) -> Void
        private var done = false

        init(host: String?, onResult: @escaping (String?, String?) -> Void) {
            self.host = host
            self.onResult = onResult
        }

        func userContentController(_: WKUserContentController, didReceive message: WKScriptMessage) {
            // Only our own page, in the main frame, may answer.
            guard !done, message.frameInfo.isMainFrame, message.frameInfo.request.url?.host == host,
                  let body = message.body as? [String: Any] else { return }
            if let token = body["token"] as? String, !token.isEmpty, token.count <= 2048 {
                done = true
                onResult(token, nil)
            } else if let error = body["error"] as? String {
                done = true
                onResult(nil, String(error.prefix(64)))
            }
        }

        // Our page and Cloudflare's challenge frames stay inside; other links open in Safari.
        func webView(_: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let leaves = action.targetFrame == nil || (action.targetFrame?.isMainFrame == true && action.request.url?.host != host)
            guard leaves, let u = action.request.url, ["http", "https"].contains(u.scheme ?? "") else {
                decisionHandler(leaves ? .cancel : .allow)
                return
            }
            decisionHandler(.cancel)
            UIApplication.shared.open(u)
        }
    }
}

/// `WKUserContentController` keeps its handlers strongly: this breaks the cycle.
private final class WeakHandler: NSObject, WKScriptMessageHandler {
    weak var target: WKScriptMessageHandler?
    init(_ target: WKScriptMessageHandler) { self.target = target }
    func userContentController(_ c: WKUserContentController, didReceive message: WKScriptMessage) {
        target?.userContentController(c, didReceive: message)
    }
}
