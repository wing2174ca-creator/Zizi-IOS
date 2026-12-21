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
- 描述檔：`Deaths999_AppStore.mobileprovision`（App Store 類型、
  對應 `ca.deaths999.app`、名稱 `Deaths999 AppStore`、到期
  2027-12-19）原檔同為二進制，以 base64 分段檔存放於
  `Deaths999/tools/profile/`（`profile.json` 清單＋`profile.b64.NN`），
  建置前由 `Deaths999/tools/restore_profile.py` 還原至倉庫根目錄並
  核對 SHA-256；流程的圖示還原步驟亦會順帶執行此還原。
- 方向：iPhone 只支援橫向（LandscapeLeft／Right）；iPad 四方向
  （上載驗證 90474 的既定做法）。

## 建置前置（已齊備，2026-12-20）

1. 描述檔已由 Wing 建立並下載（名稱 `Deaths999 AppStore`、對應
   `ca.deaths999.app`、App Store 類型、到期 2027-12-19），以 base64
   分段檔入庫（見上），建置時自動還原至倉庫根目錄。
2. 流程檔已於 2026-12-20 經 GitHub 網頁介面放入
   `.github/workflows/ios-testflight-deaths999.yml`（流程檔不能經
   連接器推送；其步驟與本目錄原稿一致，描述檔還原經圖示還原步驟
   順帶完成）。
3. 兩項齊備：在 Actions 頁手動觸發流程，建置號由 1 起遞增。
