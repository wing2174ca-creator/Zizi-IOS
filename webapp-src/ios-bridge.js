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
   - 外部連結：原生在 decidePolicyFor 攔截非 ziziapp:// 連結，交系統開啟。
   - v192 聲音：原生 speak 按後備鏈選聲（粵語 zh-HK＞zh-TW＞zh-CN；國語
     zh-TW＞zh-CN＞zh-HK；再任何 zh 開頭聲音）；要求中文而裝置完全沒有中文
     聲音時，原生不硬讀，改呼叫 window.ZiziVoiceMissing(lang)。本檔只在
     網頁層未自訂此掛鉤時安裝預設提示（每 session 最多顯示一次，可關閉，
     不全屏、不阻擋操作）；網頁層自訂者以網頁層為準。
   - v192 聲音狀態查詢：window.ZiziNative.checkVoices(callback)，原生經
     window.__ziziVoiceCheckResult(cbId, status) 回呼；status 形狀：
     {hasChinese: bool, chosenFor: {"zh-HK": 語言代碼或 null, "zh-TW": ...,
     "zh-CN": ..., "en": ...}}。最近一次結果同時寫入 window.ZiziVoiceStatus。
     橋接載入時會自動查詢一次，家長頁可直接讀 ZiziVoiceStatus。
   - v193 擴充：checkVoices 的 status 新增 voices 欄位：裝置可用中文聲音
     清單 [{lang, name, quality}]（quality 為 "enhanced" 或 "default"）。
   - v193 朗讀測試：window.ZiziNative.voiceTest(callback)，原生以粵語測試句
     播放一次，經 window.__ziziVoiceTestResult(cbId, status) 回呼；status
     形狀：{result: "ok"|"nostart"|"toofast"|"novoice"|"cancelled",
     ms: 毫秒（如有）, voice: 實際所用聲音語言（如有）}。原生 7 秒未回應時
     橋接以 {result:"timeout"} 回呼，不會懸空。
   - v201 朗讀測試改為按語言：window.ZiziNative.voiceTest(callback, lang)，
     橋接發出 {type:"voiceTest", cbId, lang}；網頁層一次測試先後以
     "zh-HK"（粵語）與 "zh-TW"（國語）各呼叫一次，原生按 lang 分族選聲
     並用對應範例句。lang 缺省時原生按粵語處理（舊呼叫端兼容）。
   - v202 診斷回報改列實際聲音：checkVoices 的 status.chosenFor 各值
     改為 {"lang","name","id"} 物件（舊版只回語言代碼；網頁層兩種格式
     都接受）；status.voices 的 quality 新增 "premium" 一級；
     voiceTest 回呼 status 新增 voiceName（實際所用聲音名稱）。 */
(function () {
  "use strict";
  var cfg = window.ZIZI_IOS_CONFIG || {};
  var KEY = cfg.unlockStorageKey || "zizi_ios_unlocked_v1";
  function post(msg) {
    try { window.webkit.messageHandlers.ziziBridge.postMessage(msg); } catch (e) {}
  }

  /* ---------- v192 缺聲提示（預設實作；網頁層已自訂則不覆蓋） ---------- */
  if (!window.ZiziVoiceMissing) {
    window.ZiziVoiceMissing = function (lang) {
      var shown = false;
      try {
        shown = !!sessionStorage.getItem("v192vm");
        if (!shown) {
          sessionStorage.setItem("v192vm", "1");
          /* 與網頁層既有無聲橫額共用節流鍵，避免同一 session 重複彈出 */
          sessionStorage.setItem("v272vb", "1");
          sessionStorage.setItem("v265vb", "1");
        }
      } catch (e) {
        shown = !!window.__v192vmShown; window.__v192vmShown = true;
      }
      if (shown) return;
      try {
        if (document.getElementById("v192vb") || document.getElementById("v265vb")) return;
        if (!document.getElementById("v192vbsty")) {
          var st = document.createElement("style");
          st.id = "v192vbsty";
          st.textContent = "#v192vb{position:fixed;top:0;left:0;right:0;z-index:9961;background:#fff3cd;color:#664d03;border-bottom:2px solid #ffca2c;padding:calc(10px + env(safe-area-inset-top,0px)) 12px 10px;font-size:15px;line-height:1.45;display:flex;gap:10px;align-items:flex-start;box-shadow:0 2px 8px rgba(0,0,0,.18)}#v192vb .vb-t{flex:1}#v192vb button{flex:none;margin:0}";
          document.head.appendChild(st);
        }
        var d = document.createElement("div");
        d.id = "v192vb";
        d.innerHTML = '<div class="vb-t">🔇 此裝置尚未下載中文朗讀聲音，粵語／國語朗讀會無聲。請到「設定 → 輔助使用 → 朗讀內容 → 聲音 → 中文」下載粵語或國語聲音（免費，只需一次）。<br><span style="font-size:13px;opacity:.85">No Chinese read-aloud voice is downloaded on this device yet. Go to Settings → Accessibility → Spoken Content → Voices → Chinese and download a Cantonese or Mandarin voice (free, one time only).</span></div>';
        var btn = document.createElement("button");
        btn.className = "btn l";
        btn.setAttribute("aria-label", "close");
        btn.textContent = "✕";
        btn.onclick = function () { try { d.remove(); } catch (e) {} };
        d.appendChild(btn);
        document.body.appendChild(d);
      } catch (e) {}
    };
  }

  /* ---------- v192 聲音狀態查詢 ---------- */
  var vcCbs = {}, vcSeq = 0;
  window.__ziziVoiceCheckResult = function (cbId, status) {
    try { window.ZiziVoiceStatus = status; } catch (e) {}
    var cb = vcCbs[cbId];
    if (cb) {
      delete vcCbs[cbId];
      try { cb(status); } catch (e) {}
    }
  };
  function checkVoices(cb) {
    var id = ++vcSeq;
    window.ZiziNative._lastVoiceCheckId = id;
    if (typeof cb === "function") {
      vcCbs[id] = cb;
      setTimeout(function () {
        var c = vcCbs[id];
        if (c) { delete vcCbs[id]; try { c(window.ZiziVoiceStatus || null); } catch (e) {} }
      }, 3000);
    }
    post({ type: "checkVoices", cbId: id });
  }

  /* ---------- v193 朗讀測試 ---------- */
  var vtCbs = {}, vtSeq = 0;
  window.__ziziVoiceTestResult = function (cbId, status) {
    var cb = vtCbs[cbId];
    if (cb) {
      delete vtCbs[cbId];
      try { cb(status); } catch (e) {}
    }
  };
  function voiceTest(cb, lang) {
    var id = ++vtSeq;
    window.ZiziNative._lastVoiceTestId = id;
    if (typeof cb === "function") {
      vtCbs[id] = cb;
      setTimeout(function () {
        var c = vtCbs[id];
        if (c) { delete vtCbs[id]; try { c({ result: "timeout" }); } catch (e) {} }
      }, 7000);
    }
    post({ type: "voiceTest", cbId: id, lang: String(lang || "zh-HK") });
  }

  window.ZiziNative = {
    isIOSApp: true,
    isUnlocked: function () { try { return localStorage.getItem(KEY) === "1"; } catch (e) { return false; } },
    requestPurchase: function () { post({ type: "purchase" }); },
    requestRestore: function () { post({ type: "restore" }); },
    printPage: function () { post({ type: "print" }); },
    /* v209：把獨立列印文件（HTML 字串）分段交外殼，由外殼在隱藏
       WKWebView 產生 PDF 後列印；主 WebView 不進入列印模式。
       完成／失敗由原生回呼 printDocDone／printDocError。 */
    printDoc: function (html) {
      var s = String(html || "");
      var CH = 400000, n = Math.ceil(s.length / CH) || 1, i;
      post({ type: "printDocStart", chunks: n, total: s.length });
      for (i = 0; i < n; i++) post({ type: "printDocChunk", i: i, s: s.substr(i * CH, CH) });
      post({ type: "printDocEnd" });
    },
    speak: function (text, lang) { post({ type: "speak", text: String(text || ""), lang: String(lang || "") }); },
    stopSpeak: function () { post({ type: "speakStop" }); },
    checkVoices: checkVoices,
    voiceTest: voiceTest
  };
  window.ZiziNativePrint = window.ZiziNative.printPage;
  window.ZiziNativeReceive = function (msg) {
    if (!msg || !msg.type) return;
    if (msg.type === "unlockState") {
      try { localStorage.setItem(KEY, msg.unlocked ? "1" : "0"); } catch (e) {}
      try { document.dispatchEvent(new CustomEvent("zizi-unlock-changed", { detail: { unlocked: !!msg.unlocked } })); } catch (e) {}
    }
    if (msg.type === "printDone") {
      try { document.dispatchEvent(new CustomEvent("zizi-print-done", { detail: { completed: !!msg.completed } })); } catch (e) {}
    }
    if (msg.type === "printDocDone") {
      try { document.dispatchEvent(new CustomEvent("zizi-printdoc-done", { detail: {} })); } catch (e) {}
    }
    if (msg.type === "printDocError") {
      try { document.dispatchEvent(new CustomEvent("zizi-printdoc-error", { detail: { message: String(msg.message || "") } })); } catch (e) {}
    }
    if (msg.type === "nativeReady") { post({ type: "queryUnlockState" }); }
  };
  post({ type: "webReady" });
  /* 載入即查一次聲音狀態，寫入 window.ZiziVoiceStatus 供家長頁讀取 */
  try { checkVoices(function () {}); } catch (e) {}
})();
