import SwiftUI
import WebKit

/// WKWebView 包裝：自訂 scheme 載入本地包、外部連結攔截、
/// WebContent 進程終止後自動重載。測試版不設任何 JS 橋接、
/// 收費或廣告代碼。
struct WebView: UIViewRepresentable {
    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> WKWebView {
        let config = WKWebViewConfiguration()
        // 持久化：用預設（持久）資料儲存，遊戲進度、星星、成就與
        // 玩家檔案留在 App 資料目錄，不用 nonPersistent。
        config.websiteDataStore = .default()
        config.allowsInlineMediaPlayback = true
        config.setURLSchemeHandler(
            WebSchemeHandler(webappFolder: WebSchemeHandler.webappFolderURL ?? Bundle.main.bundleURL),
            forURLScheme: AppConfig.webScheme)

        let webView = WKWebView(frame: .zero, configuration: config)
        webView.navigationDelegate = context.coordinator
        webView.scrollView.contentInsetAdjustmentBehavior = .never
        webView.scrollView.bounces = false
        webView.isOpaque = false
        webView.backgroundColor = .black
        context.coordinator.webView = webView
        webView.load(URLRequest(url: AppConfig.startURL)) // 離線啟動：全本地，無網絡依賴
        return webView
    }

    func updateUIView(_ uiView: WKWebView, context: Context) {}

    final class Coordinator: NSObject, WKNavigationDelegate {
        weak var webView: WKWebView?

        // MARK: WebContent 進程終止後重載
        /// 記憶體壓力下 WebContent 進程被系統終止會留下一片白屏；
        /// 記錄並重新載入起始頁，避免用家以為程式損壞。
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            NSLog("[Deaths999] WebContent process terminated; reloading start page")
            webView.load(URLRequest(url: AppConfig.startURL))
        }

        // MARK: 外部連結：非 deaths999 scheme 的 http/https 交系統（Safari）開啟，頁面不離開 App 內容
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
