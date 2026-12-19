import SwiftUI
import WebKit
import AVFoundation

/// WKWebView 包裝：自訂 scheme 載入本地包、JS 橋接（ziziBridge）、
/// 外部連結攔截、列印、原生朗讀（後備）。
struct WebView: UIViewRepresentable {
    @ObservedObject var store: StoreKitManager

    func makeCoordinator() -> Coordinator { Coordinator(store: store) }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // 持久化：用預設（持久）資料儲存，localStorage／IndexedDB 進度、
        // 兒童檔案與家長錄音留在 App 資料目錄，不用 nonPersistent。
        config.websiteDataStore = .default()
        config.setURLSchemeHandler(
            WebSchemeHandler(webappFolder: WebSchemeHandler.webappFolderURL ?? Bundle.main.bundleURL),
            forURLScheme: AppConfig.webScheme)
        let controller = WKUserContentController()
        controller.add(context.coordinator, name: "ziziBridge")
        config.userContentController = controller

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        context.coordinator.webView = webView
        store.onUnlockStateChanged = { [weak coordinator = context.coordinator] unlocked in
            coordinator?.pushUnlockState(unlocked)
        }
        webView.load(URLRequest(url: AppConfig.startURL)) // 離線啟動：全本地，無網絡依賴
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler {
        let store: StoreKitManager
        weak var webView: WKWebView?
        private let synthesizer = AVSpeechSynthesizer()
        init(store: StoreKitManager) { self.store = store }

        // MARK: 原生 -> 網頁：寫入已解鎖狀態（約定見 README-橋接約定.md）
        func pushUnlockState(_ unlocked: Bool) {
            let js = "window.ZiziNativeReceive && window.ZiziNativeReceive({type:'unlockState', unlocked:\(unlocked)});"
            webView?.evaluateJavaScript(js)
        }

        // MARK: 網頁 -> 原生
        func userContentController(_ userContentController: WKUserContentController,
                                   didReceive message: WKScriptMessage) {
            guard let body = message.body as? [String: Any],
                  let type = body["type"] as? String else { return }
            switch type {
            case "purchase": Task { await store.purchase() }
            case "restore": Task { await store.restore() }
            case "queryUnlockState", "webReady": pushUnlockState(store.isUnlocked)
            case "print": presentPrint()
            case "speak": speak(text: body["text"] as? String ?? "", lang: body["lang"] as? String ?? "")
            case "speakStop": synthesizer.stopSpeaking(at: .immediate)
            default: break
            }
        }

        private func presentPrint() {
            guard let webView else { return }
            let controller = UIPrintInteractionController.shared
            controller.printFormatter = webView.viewPrintFormatter()
            controller.present(animated: true)
        }

        /// 原生朗讀後備：網頁層 speechSynthesis 在 WKWebView 可用時優先；
        /// 若真機驗證發現粵語／國語聲音不可用，網頁層改呼叫此橋接。
        private func speak(text: String, lang: String) {
            guard !text.isEmpty else { return }
            let utterance = AVSpeechUtterance(string: text)
            if !lang.isEmpty { utterance.voice = AVSpeechSynthesisVoice(language: lang) }
            synthesizer.speak(utterance)
        }

        // MARK: 外部連結：非 ziziapp scheme 一律交系統（Safari）開啟，頁面不離開 App 內容
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction,
                     decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            if let url = navigationAction.request.url,
               let scheme = url.scheme, scheme != AppConfig.webScheme {
                if scheme == "http" || scheme == "https" {
                    UIApplication.shared.open(url)
                    decisionHandler(.cancel); return
                }
            }
            decisionHandler(.allow)
        }
    }
}
