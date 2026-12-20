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
