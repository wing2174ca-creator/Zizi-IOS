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
            case "checkVoices": handleCheckVoices(cbId: body["cbId"] as? Int ?? 0)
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
        /// v192 後備鏈（Wing 2026-12-20 批准：程式不可靜默失敗）：選聲次序為
        /// 精確語言 → 後備鏈（廣東話 zh-HK＞zh-TW＞zh-CN；國語 zh-TW＞zh-CN＞zh-HK）
        /// → 任何 zh 開頭的可用聲音；英文為 en 精確＞任何 en＞系統預設。
        /// 要求中文而裝置連一個中文聲音都沒有時，不用英文預設聲音硬讀
        /// （讀中文等於無聲兼誤導），改呼叫網頁層 window.ZiziVoiceMissing(lang)
        /// 顯示缺聲提示；提示每 session 最多一次的節流由網頁／橋接層負責。
        private func speak(text: String, lang: String) {
            guard !text.isEmpty else { return }
            let utterance = AVSpeechUtterance(string: text)
            let req = lang.trimmingCharacters(in: .whitespaces).lowercased()
            if req.isEmpty {
                synthesizer.speak(utterance)
                return
            }
            if let voice = pickVoice(for: req) {
                utterance.voice = voice
                synthesizer.speak(utterance)
                return
            }
            if isChineseLang(req) {
                notifyVoiceMissing(lang: lang)
                return
            }
            synthesizer.speak(utterance)
        }

        private func isChineseLang(_ req: String) -> Bool {
            return req.hasPrefix("zh") || req.hasPrefix("yue") || req.hasPrefix("cmn")
        }

        /// 逐級選聲：精確語言 → 後備鏈 → 任何同系（zh／en）開頭的可用聲音。
        /// 全程大小寫不敏感；選到聲音才回傳，否則回傳 nil。
        private func pickVoice(for req: String) -> AVSpeechSynthesisVoice? {
            var candidates: [String] = [req]
            if req.hasPrefix("zh-hk") || req.hasPrefix("yue") {
                candidates += ["zh-HK", "zh-TW", "zh-CN"]
            } else if req.hasPrefix("zh-tw") {
                candidates += ["zh-TW", "zh-CN", "zh-HK"]
            } else if req.hasPrefix("zh-cn") || req.hasPrefix("zh-hans") {
                candidates += ["zh-CN", "zh-TW", "zh-HK"]
            } else if req.hasPrefix("zh") || req.hasPrefix("cmn") {
                candidates += ["zh-TW", "zh-CN", "zh-HK"]
            }
            var seen = Set<String>()
            for c in candidates {
                let key = c.lowercased()
                if seen.contains(key) { continue }
                seen.insert(key)
                if let v = AVSpeechSynthesisVoice(language: c) { return v }
            }
            let voices = AVSpeechSynthesisVoice.speechVoices()
            if isChineseLang(req) {
                if let v = voices.first(where: { isChineseLang($0.language.lowercased()) }) { return v }
            } else if req.hasPrefix("en") {
                if let v = voices.first(where: { $0.language.lowercased().hasPrefix("en") }) { return v }
            }
            return nil
        }

        /// 通知網頁層：要求中文朗讀但裝置沒有任何中文聲音。
        private func notifyVoiceMissing(lang: String) {
            let safe = lang.filter { $0.isLetter || $0.isNumber || $0 == "-" }
            let js = "window.ZiziVoiceMissing && window.ZiziVoiceMissing('\(safe.isEmpty ? "zh-HK" : safe)');"
            webView?.evaluateJavaScript(js)
        }

        /// 聲音狀態查詢（家長頁「朗讀聲音檢查」用）：回傳裝置是否有中文聲音，
        /// 以及 zh-HK／zh-TW／zh-CN／en 各自經後備鏈實際會選到的聲音語言
        /// （nil 表示該語言無任何可用聲音）。結果經 evaluateJavaScript 呼叫
        /// 橋接的 window.__ziziVoiceCheckResult(cbId, status) 回傳。
        private func handleCheckVoices(cbId: Int) {
            func chosenVal(_ l: String) -> Any {
                if let c = pickVoice(for: l.lowercased()) { return c.language }
                return NSNull()
            }
            let hasChinese = AVSpeechSynthesisVoice.speechVoices().contains {
                isChineseLang($0.language.lowercased())
            }
            let status: [String: Any] = [
                "hasChinese": hasChinese,
                "chosenFor": [
                    "zh-HK": chosenVal("zh-HK"),
                    "zh-TW": chosenVal("zh-TW"),
                    "zh-CN": chosenVal("zh-CN"),
                    "en": chosenVal("en")
                ]
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: status),
                  let json = String(data: data, encoding: .utf8) else { return }
            let js = "window.__ziziVoiceCheckResult && window.__ziziVoiceCheckResult(\(cbId), \(json));"
            webView?.evaluateJavaScript(js)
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
