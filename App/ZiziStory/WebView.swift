import SwiftUI
import WebKit
import AVFoundation

/// v209：隱藏列印 WebView 專用導航代理（與主 WebView 的 Coordinator 分開，
/// 避免主畫面的導航回呼被列印工作觸發）。
private final class PrintJobDelegate: NSObject, WKNavigationDelegate {
    var onFinish: (() -> Void)?
    var onFail: (() -> Void)?
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) { onFinish?() }
    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { onFail?() }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) { onFail?() }
    func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { onFail?() }
}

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

    final class Coordinator: NSObject, WKNavigationDelegate, WKScriptMessageHandler, AVSpeechSynthesizerDelegate, UIPrintInteractionControllerDelegate {
        let store: StoreKitManager
        weak var webView: WKWebView?
        private let synthesizer = AVSpeechSynthesizer()
        // v208：列印控制器改為每次新建實例（不用 .shared 單例，避免其狀態
        // 污染與 completionHandler 在取消時不觸發），由本屬性持有至對話框
        // 關閉、printDone 送出後才釋放；printDoneSent 保證雙路徑只送一次。
        private var printController: UIPrintInteractionController?
        private var printDoneSent = false
        // v209：PDF 列印工作狀態（隱藏 WebView 產生 PDF 後以 PDF 資料列印）。
        private var docParts: [Int: String] = [:]
        private var docExpected = -1
        private var docTotal = -1
        private var pdfWebView: WKWebView?
        private var pdfDelegate: PrintJobDelegate?
        private var pdfController: UIPrintInteractionController?
        private var pdfPrintActive = false
        private var pdfJobId = 0
        private var pdfJobDone = false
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
            case "printDocStart": handlePrintDocStart(body)
            case "printDocChunk": handlePrintDocChunk(body)
            case "printDocEnd": handlePrintDocEnd()
            case "speak": speak(text: body["text"] as? String ?? "", lang: body["lang"] as? String ?? "")
            case "speakStop": synthesizer.stopSpeaking(at: .immediate)
            case "checkVoices": handleCheckVoices(cbId: body["cbId"] as? Int ?? 0)
            case "voiceTest": handleVoiceTest(cbId: body["cbId"] as? Int ?? 0, lang: body["lang"] as? String ?? "")
            default: break
            }
        }

        private func presentPrint() {
            guard let webView else { return }
            // v208：建置 19 真機證實 v206 修法仍失敗。Claude 二次審查定案：
            // (H1) viewPrintFormatter 令 WebContent 命中測試樹停在列印版面
            // 模式，只有重新載入能重建（網頁層 printDone 改為無條件重載）；
            // (H2) .shared 控制器的 completionHandler 在取消時可能不觸發。
            // 本版改為：每次新建控制器實例、設 delegate，completionHandler
            // 與 delegate 關閉回呼雙路徑送 printDone（sendPrintDone 去重）。
            let controller = UIPrintInteractionController()
            controller.delegate = self
            controller.printFormatter = webView.viewPrintFormatter()
            printController = controller
            printDoneSent = false
            controller.present(animated: true) { [weak self] _, _, _ in
                self?.sendPrintDone()
            }
        }

        func printInteractionControllerDidDismissPrintOptions(_ printInteractionController: UIPrintInteractionController) {
            if pdfPrintActive {
                pdfPrintActive = false
                finishPdfJob(job: pdfJobId, error: nil)
            } else {
                sendPrintDone()
            }
        }

        // MARK: v209 列印文件 → PDF → 列印（方案 D3）
        // 網頁層把 #v2print 連樣式組成獨立 HTML，經橋接分段傳入；本端在
        // 隱藏 WKWebView 載入、以 UIPrintPageRenderer＋其 viewPrintFormatter
        // 逐頁繪成真分頁 PDF（createPDF 不分頁，不可用），再以 PDF 資料
        // 開列印對話框。主 WebView 全程不進入列印模式。
        private func handlePrintDocStart(_ body: [String: Any]) {
            docParts = [:]
            docExpected = body["chunks"] as? Int ?? -1
            docTotal = body["total"] as? Int ?? -1
        }

        private func handlePrintDocChunk(_ body: [String: Any]) {
            guard let i = body["i"] as? Int, let s = body["s"] as? String else { return }
            docParts[i] = s
        }

        private func handlePrintDocEnd() {
            guard docExpected >= 0, docParts.count == docExpected else { sendPrintDocError("incomplete"); return }
            var html = ""
            if docTotal > 0 { html.reserveCapacity(docTotal) }
            for i in 0..<docExpected { html += docParts[i] ?? "" }
            docParts = [:]
            if docTotal >= 0 && html.count != docTotal { sendPrintDocError("length"); return }
            startPdfJob(html: html)
        }

        private func startPdfJob(html: String) {
            guard let mainWebView = webView, let host = mainWebView.superview else { sendPrintDocError("noview"); return }
            pdfWebView?.removeFromSuperview()
            pdfWebView = nil
            pdfDelegate = nil
            pdfJobId += 1
            let job = pdfJobId
            pdfJobDone = false
            pdfPrintActive = false
            let wv = WKWebView(frame: CGRect(x: -1400, y: 0, width: 595, height: 842), configuration: WKWebViewConfiguration())
            wv.isUserInteractionEnabled = false
            let dlg = PrintJobDelegate()
            dlg.onFinish = { [weak self] in self?.pdfContentLoaded(job: job) }
            dlg.onFail = { [weak self] in self?.finishPdfJob(job: job, error: "load") }
            wv.navigationDelegate = dlg
            host.addSubview(wv)
            pdfWebView = wv
            pdfDelegate = dlg
            wv.loadHTMLString(html, baseURL: nil)
            // 看門狗：90 秒內未進入列印對話框（即未產生 PDF）視為失敗；
            // 已進入對話框者由關閉回呼收尾，不在此誤殺。
            DispatchQueue.main.asyncAfter(deadline: .now() + 90) { [weak self] in
                guard let self, self.pdfController == nil else { return }
                self.finishPdfJob(job: job, error: "timeout")
            }
        }

        private func pdfContentLoaded(job: Int) {
            guard job == pdfJobId, !pdfJobDone, pdfWebView != nil else { return }
            pollPdfReady(job: job, tries: 0)
        }

        private func pollPdfReady(job: Int, tries: Int) {
            guard job == pdfJobId, !pdfJobDone, let wv = pdfWebView else { return }
            let js = "document.readyState + '|' + Array.prototype.every.call(document.images, function(i){ return i.complete; })"
            wv.evaluateJavaScript(js) { [weak self] result, _ in
                guard let self, job == self.pdfJobId, !self.pdfJobDone else { return }
                if (result as? String) == "complete|true" || tries >= 40 {
                    self.makePdf(job: job)
                } else {
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { [weak self] in
                        self?.pollPdfReady(job: job, tries: tries + 1)
                    }
                }
            }
        }

        private func makePdf(job: Int) {
            guard job == pdfJobId, !pdfJobDone, let wv = pdfWebView else { return }
            // v209 定案（Claude 全包審查，2026-12-25）：createPDF 不分頁——
            // rect 只是裁切矩形、不設 rect 則一頁到底，兩者都不是真分頁。
            // 正確做法：UIPrintPageRenderer 載入隱藏 WebView 的
            // viewPrintFormatter，逐頁繪入 PDF 上下文，是唯一使用 WebKit
            // 真分頁渲染器的路徑（尊重 @page／@media print／格線）。
            // 分頁解碼在隱藏 WebView 的獨立程序進行，記憶體只與列印文件
            // 成比例；主 WebView 的程序不會再被列印拖垮。
            let renderer = UIPrintPageRenderer()
            renderer.addPrintFormatter(wv.viewPrintFormatter(), startingAtPageAt: 0)
            let paperRect = CGRect(x: 0, y: 0, width: 595.28, height: 841.89)
            let printableRect = paperRect.insetBy(dx: 34.02, dy: 34.02)
            renderer.setValue(NSValue(cgRect: paperRect), forKey: "paperRect")
            renderer.setValue(NSValue(cgRect: printableRect), forKey: "printableRect")
            let pages = renderer.numberOfPages
            guard pages > 0 else { finishPdfJob(job: job, error: "pages"); return }
            let data = NSMutableData()
            UIGraphicsBeginPDFContextToData(data, paperRect, nil)
            if let ctx = UIGraphicsGetCurrentContext() {
                for i in 0..<pages {
                    UIGraphicsBeginPDFPage()
                    renderer.drawPage(at: i, in: ctx.boundingBoxOfClipPath)
                }
            }
            UIGraphicsEndPDFContext()
            presentPdfPrint(job: job, data: data as Data)
        }

        private func presentPdfPrint(job: Int, data: Data) {
            guard job == pdfJobId, !pdfJobDone else { return }
            let controller = UIPrintInteractionController()
            controller.delegate = self
            controller.printingItem = data
            pdfController = controller
            pdfPrintActive = true
            controller.present(animated: true) { [weak self] _, _, _ in
                guard let self, self.pdfPrintActive else { return }
                self.pdfPrintActive = false
                self.finishPdfJob(job: job, error: nil)
            }
        }

        private func finishPdfJob(job: Int, error: String?) {
            guard job == pdfJobId, !pdfJobDone else { return }
            pdfJobDone = true
            pdfWebView?.removeFromSuperview()
            pdfWebView = nil
            pdfDelegate = nil
            pdfController = nil
            pdfPrintActive = false
            if let error {
                sendPrintDocError(error)
            } else {
                let js = "window.ZiziNativeReceive && window.ZiziNativeReceive({type:'printDocDone'});"
                webView?.evaluateJavaScript(js)
            }
        }

        private func sendPrintDocError(_ message: String) {
            let js = "window.ZiziNativeReceive && window.ZiziNativeReceive({type:'printDocError', message:'\(message)'});"
            webView?.evaluateJavaScript(js)
        }

        private func sendPrintDone() {
            if printDoneSent { return }
            printDoneSent = true
            // 延遲 0.3 秒，待對話框關閉動畫完成才觸碰 WebView；先要求重排，
            // 再經橋接通知網頁層還原並重新載入；控制器延遲 1 秒才釋放，
            // 避免拆卸與回呼競速。
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
                guard let self, let webView = self.webView else { return }
                webView.setNeedsLayout()
                webView.layoutIfNeeded()
                let js = "window.ZiziNativeReceive && window.ZiziNativeReceive({type:'printDone'});"
                webView.evaluateJavaScript(js)
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) { [weak self] in
                    self?.printController = nil
                }
            }
        }

        /// 原生朗讀後備：網頁層 speechSynthesis 在 WKWebView 可用時優先；
        /// 若真機驗證發現粵語／國語聲音不可用，網頁層改呼叫此橋接。
        /// v201 選聲（見 pickVoice）：按每次請求的語言分族選聲，粵語族與國語族
        /// 嚴格分開、絕不互相借聲；族內無聲時不用另一族聲音硬讀，改呼叫網頁層
        /// window.ZiziVoiceMissing(lang) 顯示缺聲提示（節流由網頁／橋接層負責）。
        /// （v192 的跨族後備鏈 zh-HK＞zh-TW＞zh-CN 等已由 v201 取代。）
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
        private var trkVoiceName: String?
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
                    "result": kind, "ms": ms, "voice": trkVoiceLang ?? NSNull(),
                    "voiceName": trkVoiceName ?? NSNull()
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
                    "result": "ok", "ms": total, "voice": trkVoiceLang ?? NSNull(),
                    "voiceName": trkVoiceName ?? NSNull()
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

        /// 家長頁「朗讀測試」（v201 改為按請求語言）：網頁層一次測試會先後以
        /// 粵語（lang=zh-HK）與國語（lang=zh-TW）各請求一次，本函數按 payload
        /// 的 lang 選聲並用對應範例句（粵語口語句／國語書面句），不再寫死粵語
        /// （v193 版本恆以 zh-HK 粵語句測試，國語一邊從未被測到）。結果經
        /// delegate 追蹤回報（ok／nostart／toofast，連實際所用聲音）；選不到
        /// 該語言族聲音時即時回報 novoice 並觸發缺聲掛鉤。
        private func handleVoiceTest(cbId: Int, lang: String) {
            ensureAudioSession()
            let req = lang.trimmingCharacters(in: .whitespaces).lowercased()
            let isMandarin = voiceFamily(of: req) == "cmn"
            let effLang = req.isEmpty ? "zh-HK" : lang
            guard let voice = pickVoice(for: isMandarin ? "zh-tw" : "zh-hk") else {
                sendVoiceTestResult(cbId: cbId, status: ["result": "novoice"])
                notifyVoiceMissing(lang: effLang)
                return
            }
            // v202：國語測試句改繁體（舊版為簡體；全應用程式繁體原則）
            let utterance = AVSpeechUtterance(string: isMandarin ? "你好，這是朗讀測試。" : "你好，呢個係朗讀測試。")
            utterance.voice = voice
            trkVoiceLang = voice.language
            trkVoiceName = voice.name
            beginTracking(isChinese: true, lang: effLang, testCbId: cbId)
            synthesizer.speak(utterance)
        }

        private func isChineseLang(_ req: String) -> Bool {
            return req.hasPrefix("zh") || req.hasPrefix("yue") || req.hasPrefix("cmn")
        }

        // MARK: v201 選聲（根因修復：不依賴 AVSpeechSynthesisVoice(language:)）
        /// 根因（2026-12-21 太太 iPhone 真機定案）：裝置同時有粵語 Sinji
        /// （yue-HK）與國語 Meijia（zh-TW）／Tingting（zh-CN），但國語請求恆出
        /// 粵語。舊 pickVoice 有兩個結構缺陷：
        /// (1) 逐級查找全靠 AVSpeechSynthesisVoice(language:) 便利初始化器，
        ///     而此 API 有 Apple 已知缺陷（開發者論壇 FB9225882：許多情況下
        ///     回傳錯誤聲音；Mozilla／Chromium 均因此繞用它）——它回傳甚麼，
        ///     舊程式照單全收，從未核對回傳聲音的語言是否符合請求；
        /// (2) 查找全數落空時的兜底把全部中文聲音混成一池取第一個（或首個
        ///     .enhanced），speechVoices() 順序在該裝置以 yue-HK Sinji 為首，
        ///     於是任何中文請求最終都可落到粵語——跨語借聲。
        /// 兩條路徑都令 zh-TW 請求以 yue-HK 結案，與真機症狀完全吻合（粵語
        /// 請求則「剛好正確」，故表面正常）。
        /// v201 改法：選聲邏輯抽成純函數 selectVoice，只信任 speechVoices()
        /// 列舉結果，逐把聲音以正規化標籤（小寫、底線轉連字號）自行配對：
        /// 先精確語言（yue-HK 與 zh-HK 視為同碼），再同族其他地區（國語族
        /// 固定次序 zh-TW → zh-CN，不依賴清單順序）；同碼內 .enhanced 優先。
        /// 粵語族（yue／zh-HK）與國語族（zh-TW／zh-CN／cmn）嚴格分開，族內
        /// 無聲回傳 nil（呼叫端觸發缺聲掛鉤），絕不跨族。英文維持精確＞同系。
        /// 每次選聲以 NSLog 記錄原始請求、配對結果與聲音 identifier，供
        /// 建置 15 真機以診斷紀錄定案。
        /// v202 改進（Claude 覆核 v201 後經主代理接納的五點）：(1) 同碼池內
        /// 改明確排名——先品質三級（premium＞enhanced＞default），其次一般
        /// 聲音系列（com.apple.voice.*）優先於 eloquence／speech.synthesis
        /// 系列，同分才取清單先出現者；舊版只取首個 enhanced 否則取首位，
        /// 而 speechVoices() 順序不保證穩定，可能選到 Eddy 而非 Meijia。
        /// (2) VoiceSnapshot 品質改三級數值 qualityRank（舊 isEnhanced 漏了
        /// iOS 16 起的 .premium）。(3) 既定次序落空後加同族最後後備：同族
        /// 任何聲音（例如只有 yue-CN 時請求 zh-HK），仍然絕不跨族。
        /// (4) checkVoices 的 chosenFor 改回 {lang, name, id}，家長頁可一眼
        /// 分辨實際選中的是 Meijia 還是 Eddy；朗讀測試結果亦附 voiceName。
        /// (5) 國語測試句改繁體。另：voiceFamily 對 zh-Hant-HK 等帶書體碼
        /// 會判入國語族（非 zh-hk 開頭），目前真機標籤皆為 zh-HK／yue-HK、
        /// 不受影響，v202 只記錄此邊緣情況、不改行為。
        /// 選聲純邏輯另有獨立抽取檔 App/VoiceSelectTest/VoiceSelect.swift
        /// （連 main.swift 案例測試）供 swiftc 驗證；兩處邏輯必須同步修改。
        struct VoiceSnapshot {
            let language: String
            let identifier: String
            /// v202 品質三級：premium=2、enhanced=1、default=0。
            let qualityRank: Int
        }

        static func normalizedLang(_ s: String) -> String {
            return s.lowercased().replacingOccurrences(of: "_", with: "-")
        }

        static func voiceFamily(of normalized: String) -> String {
            if normalized.hasPrefix("yue") || normalized.hasPrefix("zh-hk") { return "yue" }
            if normalized.hasPrefix("zh") || normalized.hasPrefix("cmn") { return "cmn" }
            if normalized.hasPrefix("en") { return "en" }
            return "other"
        }

        /// v202 聲音系列排名：一般系統聲音（com.apple.voice.*，如 Meijia、
        /// Tingting、Sinji）優先；identifier 含 eloquence 或
        /// speech.synthesis.voice 的系列（Eddy、Flo、Grandma、Grandpa 等，
        /// 風格特殊）排最後。回傳值大者優先。
        static func seriesRank(of identifier: String) -> Int {
            let id = identifier.lowercased()
            if id.contains("eloquence") || id.contains("speech.synthesis.voice") { return 0 }
            return 1
        }

        private func voiceFamily(of req: String) -> String {
            return Coordinator.voiceFamily(of: Coordinator.normalizedLang(req))
        }

        /// 純邏輯選聲（可獨立測試）：在 voices 中按請求語言選一，不合族不選。
        static func selectVoice(reqRaw: String, voices: [VoiceSnapshot]) -> VoiceSnapshot? {
            let req = normalizedLang(reqRaw.trimmingCharacters(in: .whitespaces))
            if req.isEmpty { return nil }
            let fam = voiceFamily(of: req)
            if fam == "other" { return nil }
            func codeOf(_ v: VoiceSnapshot) -> String { normalizedLang(v.language) }
            func sameCode(_ a: String, _ b: String) -> Bool {
                if a == b { return true }
                // 粵語在 iOS 上以 yue-HK 標示、請求多用 zh-HK：視為同碼
                let yueCodes: Set<String> = ["yue-hk", "zh-hk"]
                return yueCodes.contains(a) && yueCodes.contains(b)
            }
            func pick(from pool: [VoiceSnapshot]) -> VoiceSnapshot? {
                // v202 明確排名（不只取清單首位）：先品質三級，其次一般
                // 系列優先於 eloquence／合成系列，同分取清單先出現者
                // （offset 小者勝）。
                return pool.enumerated().max { a, b in
                    if a.element.qualityRank != b.element.qualityRank {
                        return a.element.qualityRank < b.element.qualityRank
                    }
                    let sa = seriesRank(of: a.element.identifier)
                    let sb = seriesRank(of: b.element.identifier)
                    if sa != sb { return sa < sb }
                    return a.offset > b.offset
                }?.element
            }
            // 1) 精確語言
            let exact = voices.filter { voiceFamily(of: codeOf($0)) == fam && sameCode(codeOf($0), req) }
            if let v = pick(from: exact) { return v }
            // 2) 同族其他地區，次序寫死不依賴清單順序；請求帶地區／書體提示
            // （-cn／hans 或 -tw／hant）時該地區先行，否則國語族預設 zh-TW 先行
            let order: [String]
            switch fam {
            case "cmn":
                if req.hasSuffix("-cn") || req.contains("hans") { order = ["zh-cn", "zh-tw"] }
                else { order = ["zh-tw", "zh-cn"] }
            case "yue": order = ["yue-hk", "zh-hk"]
            default: order = []
            }
            for code in order {
                let pool = voices.filter { voiceFamily(of: codeOf($0)) == fam && sameCode(codeOf($0), code) }
                if let v = pick(from: pool) { return v }
            }
            // 3) v202 同族最後後備：既定次序全部落空時取同族任何聲音
            // （例如裝置只有 yue-CN 粵語聲音、請求 zh-HK），仍然絕不跨族；
            // 英文族原有的「同系任取」亦由此步涵蓋。
            let famPool = voices.filter { voiceFamily(of: codeOf($0)) == fam }
            if let v = pick(from: famPool) { return v }
            return nil
        }

        private func pickVoice(for req: String) -> AVSpeechSynthesisVoice? {
            let all = AVSpeechSynthesisVoice.speechVoices()
            let snaps = all.map {
                VoiceSnapshot(language: $0.language, identifier: $0.identifier,
                              qualityRank: $0.quality == .premium ? 2
                                           : ($0.quality == .enhanced ? 1 : 0))
            }
            guard let sel = Coordinator.selectVoice(reqRaw: req, voices: snaps),
                  let voice = all.first(where: { $0.identifier == sel.identifier }) else {
                NSLog("[ZiziVoice] pick req=%@ -> none", req)
                return nil
            }
            NSLog("[ZiziVoice] pick req=%@ -> %@ (%@)", req, voice.language, voice.identifier)
            return voice
        }

        /// 通知網頁層：要求中文朗讀但裝置沒有任何中文聲音。
        private func notifyVoiceMissing(lang: String) {
            let safe = lang.filter { $0.isLetter || $0.isNumber || $0 == "-" }
            let js = "window.ZiziVoiceMissing && window.ZiziVoiceMissing('\(safe.isEmpty ? "zh-HK" : safe)');"
            webView?.evaluateJavaScript(js)
        }

        /// 聲音狀態查詢（家長頁「朗讀聲音檢查」用）：回傳裝置是否有中文聲音，
        /// 以及 zh-HK／zh-TW／zh-CN／en 各自實際會選到的聲音（v202 起回
        /// {lang, name, id} 物件，舊版只回語言碼；nil 表示該語言無任何可用
        /// 聲音）。結果經 evaluateJavaScript 呼叫橋接的
        /// window.__ziziVoiceCheckResult(cbId, status) 回傳。
        private func handleCheckVoices(cbId: Int) {
            func chosenVal(_ l: String) -> Any {
                if let c = pickVoice(for: l.lowercased()) {
                    return ["lang": c.language, "name": c.name, "id": c.identifier]
                }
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
                     "quality": v.quality == .premium ? "premium"
                                : (v.quality == .enhanced ? "enhanced" : "default")]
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
