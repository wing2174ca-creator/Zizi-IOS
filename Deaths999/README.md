# 《999種死法》iOS 外殼（TestFlight 測試版）

與《字字有故事》共用同一倉庫（Zizi-iOS），以便共用倉庫層級的 Actions
加密設定與同一張團隊發佈憑證（方案 B 手動簽署，做法見字字
hidden_files/ios-signing-runbook.md）。

## 結構

- `Deaths999/Deaths999.xcodeproj`、`Deaths999/Deaths999/`：WKWebView 外殼
  （SwiftUI；自訂 scheme `deaths999://app/` 載入包內遊戲；無 JS 橋接、
  無收費、無廣告代碼）。
- `deaths999-webapp/index.html`（倉庫根目錄）：遊戲本體，單一自包含
  HTML（素材全數內嵌），即公開試玩連結的現行版本原樣入包；
  `FORMAL_MODE = false`——正式版模式關閉：無付費牆、無廣告、
  測試解鎖開關保留。
- 圖示：`Assets.xcassets/AppIcon.appiconset/` 內只有 base64 分段檔與
  `icon-1024.json` 清單（二進制 PNG 不能經文字推送），建置前由
  `Deaths999/tools/restore_icon.py` 還原並核對 SHA-256。
- 方向：iPhone 只支援橫向（LandscapeLeft／Right）；iPad 四方向
  （上載驗證 90474 的既定做法）。

## 待辦（建置前）

1. 描述檔 `Deaths999_AppStore.mobileprovision`（App Store 類型，
   對應 `ca.deaths999.app`，名稱須為 `Deaths999 AppStore`）須由 Wing
   在開發者網站建立並下載，再放到倉庫根目錄（非秘密檔案）。
2. 流程檔 `Deaths999/ios-testflight-deaths999.yml` 須經 GitHub 網頁
   介面放入 `.github/workflows/ios-testflight-deaths999.yml`
   （流程檔不能經連接器推送）。
3. 兩項齊備後，在 Actions 頁手動觸發流程，建置號由 1 起遞增。
