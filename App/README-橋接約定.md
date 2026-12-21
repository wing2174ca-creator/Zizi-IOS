# 原生 ↔ 網頁橋接約定（ziziBridge）

通道：`window.webkit.messageHandlers.ziziBridge.postMessage({type, ...})`（網頁→原生）
原生→網頁：`WKWebView.evaluateJavaScript` 呼叫 `window.ZiziNativeReceive(obj)`
（實作在 webapp-src/ios-bridge.js）。

## 網頁 → 原生訊息
| type | 參數 | 原生行為 |
|---|---|---|
| webReady | — | 網頁載入完成；原生回推目前解鎖狀態 |
| queryUnlockState | — | 同上 |
| purchase | — | StoreKitManager.purchase() |
| restore | — | StoreKitManager.restore()（AppStore.sync 後重查權益） |
| print | — | UIPrintInteractionController 列印目前 WebView 視圖（viewPrintFormatter） |
| speak | text, lang | AVSpeechSynthesizer 後備朗讀（真機驗證確認 WKWebView 內 speechSynthesis 靜默失敗，v189 起網頁層中央朗讀 SPK272 偵測橋接存在即改用此通道） |
| speakStop | — | 停止原生朗讀（stopSpeaking .immediate）；v189 新增，網頁層停止呼叫經 ZiziNative.stopSpeak() 或直接 postMessage 轉發 |
| checkVoices | cbId: Int | v192 新增：查聲音狀態，經 evaluateJavaScript 呼叫 `window.__ziziVoiceCheckResult(cbId, status)` 回傳（見下節） |

## 原生 → 網頁訊息
| type | 參數 | 網頁行為 |
|---|---|---|
| unlockState | unlocked: Bool | ios-bridge.js 把 "1"/"0" 寫入 localStorage 鍵 `zizi_ios_unlocked_v1`（鍵名見 ios-config.js 的 unlockStorageKey），並派發 `CustomEvent("zizi-unlock-changed", {detail:{unlocked}})` |

## v192 朗讀後備鏈與聲音狀態查詢

原生 speak 選聲次序（WebView.swift `pickVoice`）：精確語言 → 後備鏈
（廣東話 zh-HK＞zh-TW＞zh-CN；國語 zh-TW＞zh-CN＞zh-HK）→ 任何 zh 開頭的
可用聲音（以 `AVSpeechSynthesisVoice.speechVoices()` 比對 language 前綴，
大小寫不敏感）；英文為 en 精確＞任何 en＞系統預設。選到聲音才指派
`utterance.voice`。要求中文而裝置連一個中文聲音都沒有時，原生不讀出聲，
改以 evaluateJavaScript 呼叫 `window.ZiziVoiceMissing(lang)`；提示的預設
實作在 ios-bridge.js（每 session 最多一次、可關閉、不全屏），網頁層若
自訂同名掛鉤則以網頁層為準（橋接只在未定義時安裝預設）。

網頁層查詢介面：`window.ZiziNative.checkVoices(callback)`。橋接發出
`{type:"checkVoices", cbId}`，原生回呼 `window.__ziziVoiceCheckResult(cbId, status)`，
status 形狀：`{hasChinese: Bool, chosenFor: {"zh-HK": 語言代碼或 null,
"zh-TW": ..., "zh-CN": ..., "en": ...}}`（chosenFor 為該語言經後備鏈實際
會選到的聲音語言）。橋接同時把最近結果寫入 `window.ZiziVoiceStatus`，
並於載入時自動查詢一次；原生 3 秒未回應時 callback 收到目前
ZiziVoiceStatus 或 null，呼叫方應退回網頁層 getVoices() 檢查。

## v193 音訊工作階段、朗讀測試與進程終止重載

音訊工作階段：原生於首次朗讀（speak／voiceTest）前設定
`AVAudioSession` 為 `.playback`／`.spokenAudio`（options `.duckOthers`）
並 `setActive(true)`，令系統朗讀不受 iPhone 側邊靜音開關靜音（以往未
設定，預設類別會被靜音掣靜音；網頁 `<audio>` 真人錄音不受影響）。

後備鏈選聲補充：以 `speechVoices()` 掃描同系聲音池時，`quality` 為
`.enhanced` 者優先；其餘選聲次序與 v192 相同（語言政策不變）。

## v201 選聲重寫與雙語朗讀測試（取代 v192 跨族後備鏈）

選聲根因（太太 iPhone 真機定案）：舊 `pickVoice` 逐級依賴
`AVSpeechSynthesisVoice(language:)`（Apple 已知缺陷 FB9225882，可回傳
錯誤聲音）且從不核對回傳聲音的語言；全數落空時又把全部中文聲音混池
取首位（該裝置清單首位為 yue-HK Sinji），令 zh-TW 請求恆落粵語。
v201 改為純函數 `selectVoice`：只用 `speechVoices()` 列舉結果，逐把
聲音以正規化標籤（小寫、底線轉連字號）配對——精確語言（yue-HK 與
zh-HK 同碼）→ 同族其他地區（國語族固定 zh-TW → zh-CN、帶 -cn／hans
提示時 zh-CN 先行；同碼內 `.enhanced` 優先）。粵語族（yue／zh-HK）
與國語族（zh-TW／zh-CN／cmn）嚴格分開、絕不互借；族內無聲回傳 nil，
`speak` 隨即觸發 `ZiziVoiceMissing`，不靜默改用另一族。每次選聲以
NSLog `[ZiziVoice] pick req=… -> …` 記錄請求與最終聲音 identifier。
`checkVoices` 的 `chosenFor` 改按此分族選聲回報。

朗讀測試介面（v201）：`window.ZiziNative.voiceTest(callback, lang)`。
橋接發出 `{type:"voiceTest", cbId, lang}`；網頁層一次測試先後傳
`"zh-HK"`（粵語範例句「你好，呢個係朗讀測試。」）與 `"zh-TW"`（國語
書面範例句「你好，这是朗读测试。」）各一次，原生按 lang 分族選聲，
回呼形狀與 v193 相同（status.voice 為該次實際所用聲音語言）。lang
缺省時原生按粵語處理（舊呼叫端兼容）。

## v202 選聲排名與診斷回報（Claude 覆核 v201 後的改進）

同碼池內排名改明確化，不再只取清單首位（`speechVoices()` 順序不
保證穩定）：先比品質三級——`VoiceSnapshot.qualityRank`（premium=2、
enhanced=1、default=0；取代舊 `isEnhanced` 兩級制，其漏了 iOS 16 起
的 `.premium`）；同級再比聲音系列——一般 `com.apple.voice.*`（Meijia、
Tingting、Sinji）優先，identifier 含 `eloquence` 或
`speech.synthesis.voice` 者（Eddy、Flo、Grandma、Grandpa 等）排最後；
再同分才取清單先出現者。選聲步驟另加第 3 步「同族最後後備」：既定
次序落空後取同族任何聲音（例如只有 yue-CN 時請求 zh-HK），仍然絕
不跨族。

診斷回報改列實際聲音：`checkVoices` 的 `chosenFor` 各值改為
`{"lang": ..., "name": ..., "id": ...}` 物件（舊版只回語言代碼），
家長頁「朗讀聲音檢查」可直接顯示選中的是 Meijia 還是 Eddy；status
的 `voices` 清單 `quality` 新增 `"premium"` 一級。`voiceTest` 回呼
status 新增 `voiceName`（實際所用聲音名稱，ok／nostart／toofast 時
有）。國語測試句改繁體「你好，這是朗讀測試。」（外殼與網頁層同批；
v201 節所引簡體句為舊版原文）。

選聲純邏輯另有獨立抽取檔 `App/VoiceSelectTest/VoiceSelect.swift`
（連 `main.swift` 案例測試），不依賴 UIKit／AVFoundation，可在雲端
流程以 `swiftc VoiceSelect.swift main.swift -o voicetest &&
./voicetest` 直接驗證；該檔未加入 Xcode target（pbxproj 手寫維護），
App 運行的是 WebView.swift 內同一邏輯，兩處必須同步修改。

靜默失敗偵測：Coordinator 以 `AVSpeechSynthesizerDelegate` 追蹤每次
朗讀——`didStart` 未在約 2 秒內出現，或 `didFinish` 在開始後 150ms
內到達，視為靜默失敗；一般朗讀若要求中文，呼叫既有
`window.ZiziVoiceMissing(lang)`（節流在網頁／橋接層）；朗讀測試則
按下述介面回報。

朗讀測試介面：`window.ZiziNative.voiceTest(callback)`。橋接發出
`{type:"voiceTest", cbId}`，原生以粵語測試句「你好，呢個係朗讀測試。」
播放一次（經 pickVoice 選聲），經
`window.__ziziVoiceTestResult(cbId, status)` 回呼，status 形狀：
`{result: "ok"|"nostart"|"toofast"|"novoice"|"cancelled",
ms: 總毫秒（ok／nostart／toofast 時有）, voice: 實際所用聲音語言
（ok／toofast 時有）}`。完全無後備鏈可用聲音時即時回 `novoice` 並
同時觸發 ZiziVoiceMissing；橋接 7 秒未收到回呼時以
`{result:"timeout"}` 回呼 callback，不會懸空。

checkVoices 擴充：status 新增 `voices` 欄位，為裝置可用中文聲音
清單 `[{lang, name, quality}]`（quality 為 `"enhanced"` 或
`"default"`），供家長頁逐項列出；其餘欄位與 v192 相同。

WebContent 進程終止：Coordinator 實作
`webViewWebContentProcessDidTerminate`，記錄（NSLog）並重新載入
起始頁，避免進程被系統終止後留下白屏。

## 解鎖狀態的唯一真相
StoreKit 交易由原生端驗證（StoreKit 2 VerificationResult.verified、
productID 相符、非消耗型、未撤銷）後才算解鎖；網頁層只讀 localStorage
鍵與事件，不自行判斷交易。付費牆模組整合時：以 `window.ZiziNative.isUnlocked()`
作初值、監聽 `zizi-unlock-changed` 更新，並以 `ZiziNative.requestPurchase()` /
`requestRestore()` 觸發購買／恢復，不要在網頁層另建購買流程。

## 持久化
WKWebView 使用 `WKWebsiteDataStore.default()`（持久型）：localStorage／
IndexedDB（進度、兒童檔案、家長錄音）存於 App 資料目錄，語義與網頁版一致；
現行 JSON 備份匯出／匯入格式不變。家長錄音的額外佔用屬用戶產生資料，不在包大小內。

## 家人共享
非消耗型 App 內購買的家人共享屬 App Store Connect 產品設定
（建立產品時開啟 Family Sharing），程式碼與權益（entitlement）無需特別設定；
外殼以 Transaction.currentEntitlements 判斷，家人共享取得的交易同樣會被驗證。
