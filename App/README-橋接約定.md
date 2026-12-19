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

## 原生 → 網頁訊息
| type | 參數 | 網頁行為 |
|---|---|---|
| unlockState | unlocked: Bool | ios-bridge.js 把 "1"/"0" 寫入 localStorage 鍵 `zizi_ios_unlocked_v1`（鍵名見 ios-config.js 的 unlockStorageKey），並派發 `CustomEvent("zizi-unlock-changed", {detail:{unlocked}})` |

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
