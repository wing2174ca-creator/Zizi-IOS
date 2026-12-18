/* 《字字有故事》iOS 打包設定 — 只存在於 iOS 包，網頁版沒有此檔、預設不變。
   付費牆整合點（待整合）：付費牆實作應讀取 window.ZIZI_IOS_CONFIG，
   不要在各模組硬寫常數。
     paywallEnabled : iOS 包預設 true（開啟）。網頁版無此設定 = 維持現行全開。
     productId      : StoreKit 一次解鎖產品識別碼（2026-12-18 已於 App Store Connect 建立；
                      App Store Connect 建立；建立後必須與
                      App/ZiziStory/StoreKitManager.swift 的
                      UnlockProduct.id 同步改為正式值。
     priceCAD       : 已拍板一次解鎖價 CA$19.99（僅供顯示／文件對照，
                      實際價格以 App Store Connect 設定為準）。 */
window.ZIZI_IOS_CONFIG = {
  platform: "ios",
  paywallEnabled: true,
  productId: "ca.zizistory.app.fullunlock",
  priceCAD: 19.99,
  unlockStorageKey: "zizi_ios_unlocked_v1"
};
window.ZIZI_PAYWALL_ENABLED = true;
