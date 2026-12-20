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

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler, AVSpeechSynthesizerDelegate {
        let store: StoreKitManager
        weak var webView: WKWebView?
        private let synthesizer = AVSpeechSynthesizer()
        init(store: StoreKitManager) {
            self.store = store
            super.init()
            // delegate 為弱引用：synthesizer 由本 Coordinator 持有（屬性），
            // Coordinator 又由 WKUserContentController 與 Representable context
            // 持有，生命週期覆蓋整個 WebView 存續期，朗讀期間不會被釋放。
            synthesizer.delegate = self
        }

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
            case "voiceTest": handleVoiceTest(cbId: body["cbId"] as? Int ?? 0)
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
            ensureAudioSession()
            let utterance = AVSpeechUtterance(string: text)
            let req = lang.trimmingCharacters(in: .whitespaces).lowercased()
            if req.isEmpty {
                beginTracking(isChinese: false, lang: lang, testCbId: nil)
                synthesizer.speak(utterance)
                return
            }
            if let voice = pickVoice(for: req) {
                utterance.voice = voice
                beginTracking(isChinese: isChineseLang(req), lang: lang, testCbId: nil)
                synthesizer.speak(utterance)
                return
            }
            if isChineseLang(req) {
                notifyVoiceMissing(lang: lang)
                return
            }
            beginTracking(isChinese: false, lang: lang, testCbId: nil)
            synthesizer.speak(utterance)
        }

        // MARK: v193 音訊工作階段（Claude 機制①：靜音開關）
        /// 外殼以往從未設定 AVAudioSession，預設類別（ambient／soloAmbient）
        /// 會被 iPhone 側邊靜音開關靜音——真人錄音經網頁 <audio> 播放不受
        /// 影響，系統朗讀卻無聲，與 Mona 的症狀完全吻合。首次朗讀前設定
        /// .playback／.spokenAudio 並啟用，令原生朗讀不受靜音開關影響。
        private var audioSessionReady = false
        private func ensureAudioSession() {
            guard !audioSessionReady else { return }
            audioSessionReady = true
            let session = AVAudioSession.sharedInstance()
            try? session.setCategory(.playback, mode: .spokenAudio, options: [.duckOthers])
            try? session.setActive(true)
        }

        // MARK: v193 靜默失敗偵測（AVSpeechSynthesizerDelegate）
        /// 追蹤最近一次朗讀：didStart 未在約 2 秒內出現，或 didFinish 在
        /// didStart 後 150ms 內到達，視為靜默失敗。一般朗讀若要求中文，
        /// 呼叫既有 ZiziVoiceMissing 掛鉤（節流在網頁／橋接層，不雙重彈出）；
        /// 朗讀測試則經 __ziziVoiceTestResult 回報結果予家長頁。
        private var trkStart: Date?
        private var trkSpeechStart: Date?
        private var trkDidStart = false
        private var trkFinished = false
        private var trkIsChinese = false
        private var trkLang = ""
        private var trkVoiceLang: String?
        private var trkTestCbId: Int?
        private var trkWatchdog: DispatchWorkItem?

        private func beginTracking(isChinese: Bool, lang: String, testCbId: Int?) {
            trkWatchdog?.cancel()
            trkStart = Date()
            trkSpeechStart = nil
            trkDidStart = false
            trkFinished = false
            trkIsChinese = isChinese
            trkLang = lang
            trkTestCbId = testCbId
            let wd = DispatchWorkItem { [weak self] in
                guard let self, !self.trkFinished, !self.trkDidStart else { return }
                self.finishSilentFailure(kind: "nostart")
            }
            trkWatchdog = wd
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.0, execute: wd)
        }

        private func finishSilentFailure(kind: String) {
            if trkFinished { return }
            trkFinished = true
            trkWatchdog?.cancel()
            let ms = trkStart.map { Int(Date().timeIntervalSince($0) * 1000) } ?? 0
            if let cbId = trkTestCbId {
                trkTestCbId = nil
                sendVoiceTestResult(cbId: cbId, status: [
                    "result": kind, "ms": ms, "voice": trkVoiceLang ?? NSNull()
                ])
            }
            if trkIsChinese { notifyVoiceMissing(lang: trkLang) }
        }

        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didStart utterance: AVSpeechUtterance) {
            trkDidStart = true
            trkSpeechStart = Date()
        }

        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didFinish utterance: AVSpeechUtterance) {
            if trkFinished { return }
            let base = trkSpeechStart ?? trkStart ?? Date()
            let dur = Date().timeIntervalSince(base)
            let total = trkStart.map { Int(Date().timeIntervalSince($0) * 1000) } ?? 0
            if !trkDidStart || dur < 0.15 {
                // 未曾開始便結束，或開始後極快結束：疑似靜默失敗
                finishSilentFailure(kind: trkDidStart ? "toofast" : "nostart")
                return
            }
            trkFinished = true
            trkWatchdog?.cancel()
            if let cbId = trkTestCbId {
                trkTestCbId = nil
                sendVoiceTestResult(cbId: cbId, status: [
                    "result": "ok", "ms": total, "voice": trkVoiceLang ?? NSNull()
                ])
            }
        }

        func speechSynthesizer(_ synthesizer: AVSpeechSynthesizer, didCancel utterance: AVSpeechUtterance) {
            if trkFinished { return }
            trkFinished = true
            trkWatchdog?.cancel()
            if let cbId = trkTestCbId {
                trkTestCbId = nil
                sendVoiceTestResult(cbId: cbId, status: ["result": "cancelled"])
            }
        }

        private func sendVoiceTestResult(cbId: Int, status: [String: Any]) {
            guard let data = try? JSONSerialization.data(withJSONObject: status),
                  let json = String(data: data, encoding: .utf8) else { return }
            let js = "window.__ziziVoiceTestResult && window.__ziziVoiceTestResult(\(cbId), \(json));"
            webView?.evaluateJavaScript(js)
        }

        /// 家長頁「朗讀測試」：以粵語測試句播放一次，結果經 delegate 追蹤
        /// 回報（ok／nostart／toofast）；完全無粵語後備鏈可用聲音時即時
        /// 回報 novoice。測試句同時令家長可親耳判讀。
        private func handleVoiceTest(cbId: Int) {
            ensureAudioSession()
            guard let voice = pickVoice(for: "zh-hk") else {
                sendVoiceTestResult(cbId: cbId, status: ["result": "novoice"])
                notifyVoiceMissing(lang: "zh-HK")
                return
            }
            let utterance = AVSpeechUtterance(string: "你好，呢個係朗讀測試。")
            utterance.voice = voice
            trkVoiceLang = voice.language
            beginTracking(isChinese: true, lang: "zh-HK", testCbId: cbId)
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
            // v193：同系聲音池內以 quality .enhanced 優先（Claude 建議：
            // speechVoices() 順序不保證品質）。
            if isChineseLang(req) {
                let pool = voices.filter { isChineseLang($0.language.lowercased()) }
                if let v = pool.first(where: { $0.quality == .enhanced }) ?? pool.first { return v }
            } else if req.hasPrefix("en") {
                let pool = voices.filter { $0.language.lowercased().hasPrefix("en") }
                if let v = pool.first(where: { $0.quality == .enhanced }) ?? pool.first { return v }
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
            // v193：附裝置可用中文聲音清單（語言／名稱／品質），供家長頁
            // 「朗讀聲音檢查」逐項列出，測試員截圖即可判讀。
            let zhVoices: [[String: Any]] = AVSpeechSynthesisVoice.speechVoices()
                .filter { isChineseLang($0.language.lowercased()) }
                .map { v -> [String: Any] in
                    ["lang": v.language, "name": v.name,
                     "quality": v.quality == .enhanced ? "enhanced" : "default"]
                }
            let status: [String: Any] = [
                "hasChinese": hasChinese,
                "chosenFor": [
                    "zh-HK": chosenVal("zh-HK"),
                    "zh-TW": chosenVal("zh-TW"),
                    "zh-CN": chosenVal("zh-CN"),
                    "en": chosenVal("en")
                ],
                "voices": zhVoices
            ]
            guard let data = try? JSONSerialization.data(withJSONObject: status),
                  let json = String(data: data, encoding: .utf8) else { return }
            let js = "window.__ziziVoiceCheckResult && window.__ziziVoiceCheckResult(\(cbId), \(json));"
            webView?.evaluateJavaScript(js)
        }

        // MARK: v193 WebContent 進程終止後重載（Claude 機制④對策）
        /// 記憶體壓力下 WebContent 進程被系統終止會留下一片白屏（連固定
        /// 元素亦消失）；記錄並重新載入起始頁，避免用家以為程式損壞。
        /// 現行外殼設定現況（查證 2026-12-20）：scrollView
        /// .contentInsetAdjustmentBehavior = .never（makeUIView 明設）；
        /// webView.backgroundColor 未明設（系統預設）；WebView 直接作
        /// SwiftUI 橋接視圖，無額外改尺寸容器。無證據顯示該等設定與現行
        /// 症狀有關，故不改動。
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) {
            NSLog("[ZiziStory] WebContent process terminated; reloading start page")
            webView.load(URLRequest(url: AppConfig.startURL))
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
