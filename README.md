# 《字字有故事》iOS 自包含版工程

## 結構
```
ios/
├── webapp/            自包含網頁包（306.1 MiB / 256 檔，由 tools/build_webapp.py 組裝；不入 Git，見 .gitignore）
├── webapp-src/        iOS 專用注入檔母本（ios-config.js、ios-bridge.js），組裝時複製入 webapp/
├── webapp-manifest.json  組裝清單（每檔大小＋SHA-256；不入 Git）
├── tools/build_webapp.py 組裝腳本（只讀來源目錄，寫入 webapp/；來源／目的地可以環境變數 ZIZI_SRC／ZIZI_DST／ZIZI_ICON_SRC 覆寫）
├── tools/restore_icon.py 把 App 圖示 PNG 由 icon-1024.json（base64 包）還原（PNG 為二進制檔，不經文字推送管道）
├── App/
│   ├── ZiziStory.xcodeproj/   Xcode 專案（含共用 scheme ZiziStory）
│   └── ZiziStory/             Swift 外殼原始碼＋Assets（App Icon 1024 單一尺寸組）
└── .github/workflows/ios-verify.yml  無簽署編譯驗證流程
```

## 本地檔案載入方案：自訂 URL scheme（已選定）
外殼以 `WKURLSchemeHandler` 把包內 `webapp/` 以 `ziziapp://app/<檔名>` 提供。
- 選它的理由：網頁程式全部以相對路徑 `fetch('xxx.json')` 抓 205 個懶載入包
  （普查 §4b／§6.1，28 個載入器檔案）——相對路徑在自訂 scheme 下原樣解析，
  載入器零改寫；回應由外殼附 `Access-Control-Allow-Origin: *`，fetch 不受同源阻擋。
- 否決本機 HTTP 服務方案：要在裝置上開埠、引第三方或自寫 HTTP 服務、處理
  埠衝突／背景存活／ATS 例外，風險與維護成本都更高，且無額外好處。
- 否決 file:// 方案：WKWebView 對 file:// 的 fetch 受同源限制，普查已指出不可直接沿用。
- 啟動：`WKWebView` 直接載入 `ziziapp://app/index.html`，全程離線、無網絡依賴，
  亦符合 Apple「主要功能自包含、不可運行時下載程式碼」的要求。

## 與網頁版的差異（只在 webapp/ 複本內，網站原檔不動）
1. 移除 `<link rel="manifest">` 與 v176 服務程式註冊 `<script>` 整段
   （index.html 內其餘提及 manifest 的字串屬應用程式內更新日誌文字，非參照，未刪）。
2. 不打包：sw.js、manifest.webmanifest、.nojekyll、.well-known/assetlinks.json、
   12 個過期包（普查 §5）、全部 .bak。
3. 加入三個圖示檔 icon-192/512/maskable-512（取自 files/app-icon/）。
4. 注入 ios-config.js（付費牆設定）與 ios-bridge.js（原生橋接），見下。
5. 保留 privacy.html 於包內（商店私隱網址仍沿用現有網站頁面，兩者並存）。

## 付費牆設定注入點（待整合）
- `webapp-src/ios-config.js`：`window.ZIZI_IOS_CONFIG = { paywallEnabled: true,
  productId: "ca.zizistory.app.unlock.full.PLACEHOLDER", priceCAD: 19.99, ... }`。
- iOS 包預設「開啟」；網頁版沒有此檔，維持現行全開預設，不受影響。
- 付費牆模組已隨網站 v188 推送（網站版開關預設關閉，體驗不變）；
  iOS 包經 `ZIZI_IOS_CONFIG` 預設開啟，解鎖狀態經 `zizi-unlock-changed`
  事件與原生橋接同步（見 App/README-橋接約定.md）。網站內容更新後只需
  重跑 build_webapp.py 重新組裝，不必改外殼。

## 建置
- 本機（需 Mac＋Xcode）：先 `python3 tools/build_webapp.py` 組裝 webapp，
  再開 App/ZiziStory.xcodeproj 建置。
- CI 驗證：.github/workflows/ios-verify.yml（macos-14、無簽署、泛型目的地）。
  本工程已推入獨立倉庫 wing2174ca-creator/Zizi-iOS（以 ios/ 為倉庫根）。
  CI 運行時會先克隆公開的網站倉庫 wing2174ca-creator/Zizi，以
  tools/build_webapp.py 在建置機上組裝真實的自包含 webapp（約 306 MB，
  不入 Git），還原 App 圖示後再編譯；證明「外殼＋真實內容包可編譯」，
  但仍不是正式出廠包（未簽署、未經真機驗證）。
