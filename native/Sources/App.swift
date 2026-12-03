import SwiftUI
import UIKit
import WebKit

private let bgColor = Color(red: 0.043, green: 0.051, blue: 0.063)

@main
struct CheryApp: App {
    var body: some Scene {
        WindowGroup {
            ContentView().preferredColorScheme(.dark)
        }
    }
}

struct ContentView: View {
    @State private var controller = WebController()

    var body: some View {
        WebViewContainer(webView: controller.webView)
            .background(bgColor)
            .ignoresSafeArea(.keyboard, edges: .bottom)
    }
}

struct WebViewContainer: UIViewRepresentable {
    let webView: WKWebView

    func makeUIView(context: Context) -> WKWebView {
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}
}

final class WebController: NSObject, WKScriptMessageHandler {
    let webView: WKWebView

    override init() {
        let config = WKWebViewConfiguration()
        config.allowsInlineMediaPlayback = true
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()

        config.userContentController.add(self, name: "chery")
        webView.isOpaque = false
        webView.backgroundColor = UIColor(red: 0.043, green: 0.051, blue: 0.063, alpha: 1)
        webView.scrollView.backgroundColor = UIColor(red: 0.043, green: 0.051, blue: 0.063, alpha: 1)
        webView.scrollView.bounces = false

        if let url = Bundle.main.url(forResource: "controller", withExtension: "html") {
            webView.loadFileURL(url, allowingReadAccessTo: url.deletingLastPathComponent())
        }
    }

    func userContentController(_ controller: WKUserContentController, didReceive message: WKScriptMessage) {
        guard let body = message.body as? [String: Any],
              let action = body["action"] as? String else { return }
        let id = (body["id"] as? NSNumber)?.intValue ?? 0
        let param = body["param"] as? [String: Any]

        Task { @MainActor in
            var payload: [String: Any]
            do {
                var data: Any
                switch action {
                case "status":
                    data = try await CarAPI.shared.status(force: (param?["force"] as? Bool) ?? false)
                case "door":
                    data = try await CarAPI.shared.door(unlock: (param?["action"] as? String) == "unlock")
                case "engine":
                    data = try await CarAPI.shared.engine(start: (param?["action"] as? String) == "start")
                default:
                    throw CarError.text("未知操作")
                }
                payload = ["ok": true, "data": data]
            } catch {
                payload = ["ok": false, "error": error.localizedDescription]
            }
            let json = (try? JSONSerialization.data(withJSONObject: payload))
                .flatMap { String(data: $0, encoding: .utf8) } ?? "{\"ok\":false}"
            self.webView.evaluateJavaScript("window.__onReply(\(id), \(json))")
        }
    }
}
