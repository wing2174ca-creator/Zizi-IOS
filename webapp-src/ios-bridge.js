/* 《字字有故事》iOS 原生橋接（網頁層）— 只存在於 iOS 包。
   通道：window.webkit.messageHandlers.ziziBridge.postMessage({type, ...})
   原生 -> 網頁：原生以 evaluateJavaScript 呼叫 window.ZiziNativeReceive(obj)
   呼叫約定全文見 App/README-橋接約定.md。要點：
   - 原生驗證 StoreKit 交易後呼叫 ZiziNativeReceive({type:"unlockState", unlocked:true})
     本檔把狀態寫入 localStorage（鍵見 ios-config.js）並派發
     CustomEvent("zizi-unlock-changed", {detail:{unlocked}})；
     付費牆模組應監聽此事件／讀該鍵，不要自行查 StoreKit。
   - 列印：window.ZiziNativePrint() 通知原生開 UIPrintInteractionController
     列印目前 WKWebView 視圖；網頁版 window.print() 路徑不變。
   - 外部連結：原生在 decidePolicyFor 攔截非 ziziapp:// 連結，交系統開啟。 */
(function () {
  "use strict";
  var cfg = window.ZIZI_IOS_CONFIG || {};
  var KEY = cfg.unlockStorageKey || "zizi_ios_unlocked_v1";
  function post(msg) {
    try { window.webkit.messageHandlers.ziziBridge.postMessage(msg); } catch (e) {}
  }
  window.ZiziNative = {
    isIOSApp: true,
    isUnlocked: function () { try { return localStorage.getItem(KEY) === "1"; } catch (e) { return false; } },
    requestPurchase: function () { post({ type: "purchase" }); },
    requestRestore: function () { post({ type: "restore" }); },
    printPage: function () { post({ type: "print" }); },
    speak: function (text, lang) { post({ type: "speak", text: String(text || ""), lang: String(lang || "") }); },
    stopSpeak: function () { post({ type: "speakStop" }); }
  };
  window.ZiziNativePrint = window.ZiziNative.printPage;
  window.ZiziNativeReceive = function (msg) {
    if (!msg || !msg.type) return;
    if (msg.type === "unlockState") {
      try { localStorage.setItem(KEY, msg.unlocked ? "1" : "0"); } catch (e) {}
      try { document.dispatchEvent(new CustomEvent("zizi-unlock-changed", { detail: { unlocked: !!msg.unlocked } })); } catch (e) {}
    }
    if (msg.type === "nativeReady") { post({ type: "queryUnlockState" }); }
  };
  post({ type: "webReady" });
})();
